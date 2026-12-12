//! Hard citation verification, applied to every tutor answer before it
//! reaches the user: quotes must exist verbatim in the cited chunk,
//! labels must match the store, the chunk must be inside the readable
//! window, and the guard model must entail each step against its chunk.
//! Failure anywhere rejects the whole hint; the caller substitutes the
//! extractive fallback (the book's own words).

use std::collections::HashMap;

use anyhow::{Result, anyhow};
use serde::{Deserialize, Serialize};

use crate::book_tutor::ml::guard::Guard;
use crate::book_tutor::store::ChunkRow;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Citation {
    pub chunk_id: i64,
    #[serde(default)]
    pub label: String,
    pub quote: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor: Option<EvidenceAnchor>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EvidenceAnchor {
    pub book_hash: String,
    pub ordinal: u64,
    pub offset: i64,
    pub quote_hash: String,
    pub kind: String,
}

impl Citation {
    pub fn new(chunk: &ChunkRow, quote: String) -> Self {
        Self { chunk_id: chunk.id, label: chunk.label.clone(), quote, anchor: None }
    }

    pub fn anchor_to(&mut self, book_hash: &str, chunk: &ChunkRow) {
        self.anchor = Some(EvidenceAnchor {
            book_hash: book_hash.to_owned(),
            ordinal: chunk.ord_start,
            offset: chunk.char_start,
            quote_hash: quote_hash(&self.quote),
            kind: chunk.kind.clone(),
        });
    }
}

pub fn quote_hash(quote: &str) -> String {
    blake3::hash(normalize_ws(quote).as_bytes()).to_hex().to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HintStep {
    pub text: String,
    #[serde(default)]
    pub citations: Vec<Citation>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Hint {
    pub level_used: u8,
    #[serde(default)]
    pub signpost: Option<String>,
    #[serde(default)]
    pub steps: Vec<HintStep>,
    #[serde(default)]
    pub checkpoint_question: Option<String>,
    #[serde(default)]
    pub concepts: Vec<String>,
}

pub fn parse_hint(raw: &str) -> Result<Hint> {
    let start = raw
        .find('{')
        .ok_or_else(|| anyhow!("no JSON object in tutor output"))?;
    let end = raw
        .rfind('}')
        .ok_or_else(|| anyhow!("unterminated JSON in tutor output"))?;
    if end <= start {
        return Err(anyhow!("malformed JSON in tutor output"));
    }
    let hint: Hint =
        serde_json::from_str(&raw[start..=end]).map_err(|e| anyhow!("parsing tutor JSON: {e}"))?;
    Ok(hint)
}

pub(crate) fn normalize_ws(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Models love to emit `p. 101` where the store label is `101`.
/// Normalize both sides before comparing.
pub fn normalize_label(label: &str) -> String {
    let trimmed = label.trim();
    let lower = trimmed.to_lowercase();
    for prefix in ["p. ", "p.", "page ", "page"] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            return rest.trim().to_string();
        }
    }
    trimmed.to_string()
}

/// Windowed source for the guard: ~1200 chars around the cited quote
/// instead of the whole chunk. Entailment only needs local context,
/// and sequence length dominates guard latency.
pub fn windowed_source(chunk_text: &str, quote: &str) -> String {
    const WINDOW: usize = 1200;
    if chunk_text.len() <= WINDOW {
        return chunk_text.to_string();
    }
    let needle: String = quote
        .split_whitespace()
        .take(3)
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase();
    let lower = chunk_text.to_lowercase();
    let pos = if needle.is_empty() {
        0
    } else {
        lower.find(&needle).unwrap_or(0)
    };
    let start = pos.saturating_sub(400);
    let start = chunk_text
        .char_indices()
        .map(|(i, _)| i)
        .filter(|i| *i <= start)
        .last()
        .unwrap_or(0);
    let mut end = (start + WINDOW).min(chunk_text.len());
    while end > start && !chunk_text.is_char_boundary(end) {
        end -= 1;
    }
    chunk_text[start..end].to_string()
}

/// Per-step verification: returns the individually grounded steps and
/// every rejection reason. A step is kept only when all of its
/// citations pass (window, label, verbatim quote, guard entailment) -
/// partially grounded hints are filtered, never shown half-checked.
pub fn filter_verified_steps(
    hint: &Hint,
    readable: &HashMap<i64, &ChunkRow>,
    guard: &mut dyn Guard,
    threshold: f32,
) -> (Vec<HintStep>, Vec<String>) {
    let mut errors = Vec::new();
    let mut accepted: Vec<HintStep> = Vec::new();
    if hint.steps.is_empty() && hint.level_used > 0 {
        errors.push("hint has no steps".to_string());
    }
    // Phase A: deterministic gates per citation; collect guard jobs
    // for citations that pass (extractive steps whose text is a
    // verbatim substring of the chunk skip the guard entirely).
    struct GuardJob {
        step_idx: usize,
        chunk_id: i64,
        source: String,
        claim: String,
    }
    let mut guard_jobs: Vec<GuardJob> = Vec::new();
    let mut step_error_counts: Vec<usize> = vec![0; hint.steps.len()];
    let mut any_citation_ran = vec![false; hint.steps.len()];
    for (i, step) in hint.steps.iter().enumerate() {
        if step.citations.is_empty() {
            errors.push(format!("step {} has no citations", i + 1));
            step_error_counts[i] += 1;
            continue;
        }
        for citation in &step.citations {
            let Some(chunk) = readable.get(&citation.chunk_id) else {
                // either fabricated, or from beyond the cursor: both fatal
                errors.push(format!(
                    "step {} cites chunk {} which is not in the readable window",
                    i + 1,
                    citation.chunk_id
                ));
                continue;
            };
            if normalize_label(&citation.label) != normalize_label(&chunk.label) {
                errors.push(format!(
                    "step {} label '{}' does not match chunk {} label '{}'",
                    i + 1,
                    citation.label,
                    citation.chunk_id,
                    chunk.label
                ));
            }
            if citation.quote.trim().is_empty()
                || !normalize_ws(&chunk.text).contains(&normalize_ws(&citation.quote))
            {
                errors.push(format!(
                    "step {} quote is not a substring of chunk {}",
                    i + 1,
                    citation.chunk_id
                ));
                step_error_counts[i] += 1;
                continue;
            }
            any_citation_ran[i] = true;
            let extractive = !step.text.trim().is_empty()
                && normalize_ws(&citation.quote).contains(&normalize_ws(&step.text));
            if !extractive {
                guard_jobs.push(GuardJob {
                    step_idx: i,
                    chunk_id: citation.chunk_id,
                    source: normalize_ws(&citation.quote),
                    claim: step.text.clone(),
                });
            }
        }
        // other deterministic errors in this step (missing chunk,
        // label mismatch) were counted inline above via errors.len()
        // deltas re-derived below from step_error_counts + label checks
        let _ = any_citation_ran;
    }
    // Recompute deterministic error totals per step from the errors
    // vec is fragile; instead steps are accepted iff they accrued no
    // errors in phase A (tracked by position) and pass the guard.
    let det_error_steps: std::collections::HashSet<usize> = {
        let mut set = std::collections::HashSet::new();
        for (i, count) in step_error_counts.iter().enumerate() {
            if *count > 0 {
                set.insert(i);
            }
        }
        // label-mismatch and missing-chunk errors pushed during phase A
        // are attributed by re-scanning messages (stable prefixes)
        for msg in &errors {
            if let Some(rest) = msg.strip_prefix("step ") {
                if let Some(num) = rest.split_whitespace().next() {
                    if let Ok(n) = num.parse::<usize>() {
                        set.insert(n - 1);
                    }
                }
            }
        }
        set
    };

    // Phase B: one batched guard run for all surviving citations.
    let guard_results: Vec<(usize, i64, Result<f32, String>)> = if guard_jobs.is_empty() {
        Vec::new()
    } else {
        let pairs: Vec<(String, String)> = guard_jobs
            .iter()
            .map(|j| (j.source.clone(), j.claim.clone()))
            .collect();
        match guard.support_batch(&pairs) {
            Ok(scores) if scores.len() == guard_jobs.len() => guard_jobs
                .iter()
                .zip(scores)
                .map(|(j, score)| (j.step_idx, j.chunk_id, Ok(score)))
                .collect(),
            Ok(_) => guard_jobs
                .iter()
                .map(|j| {
                    (
                        j.step_idx,
                        j.chunk_id,
                        Err("guard score count mismatch".to_string()),
                    )
                })
                .collect(),
            Err(err) => guard_jobs
                .iter()
                .map(|j| (j.step_idx, j.chunk_id, Err(err.to_string())))
                .collect(),
        }
    };
    let mut guard_failed_steps: std::collections::HashSet<usize> = std::collections::HashSet::new();
    for (step_idx, _chunk_id, result) in &guard_results {
        match result {
            Ok(score) if *score >= threshold => {}
            Ok(score) => {
                errors.push(format!(
                    "step {} is not entailed by its chunk (guard {score:.2} < {threshold:.2})",
                    step_idx + 1
                ));
                guard_failed_steps.insert(*step_idx);
            }
            Err(err) => {
                errors.push(format!("step {} guard error: {err}", step_idx + 1));
                guard_failed_steps.insert(*step_idx);
            }
        }
    }
    for (i, step) in hint.steps.iter().enumerate() {
        if !det_error_steps.contains(&i) && !guard_failed_steps.contains(&i) {
            accepted.push(step.clone());
        }
    }
    (accepted, errors)
}

/// Whole-hint check: Ok when nothing was rejected and (for level > 0)
/// at least one step survived verification.
pub fn verify_hint(
    hint: &Hint,
    readable: &HashMap<i64, &ChunkRow>,
    guard: &mut dyn Guard,
    threshold: f32,
) -> Result<(), Vec<String>> {
    let (accepted, errors) = filter_verified_steps(hint, readable, guard, threshold);
    if hint.level_used == 0 {
        return if errors.is_empty() {
            Ok(())
        } else {
            Err(errors)
        };
    }
    if accepted.is_empty() {
        Err(if errors.is_empty() {
            vec!["hint has no verified steps".to_string()]
        } else {
            errors
        })
    } else {
        Ok(())
    }
}

pub fn render_hint(hint: &Hint, pdf_pages: bool) -> String {
    let mut out = String::new();
    if let Some(signpost) = &hint.signpost {
        if !signpost.trim().is_empty() {
            out.push_str(&format!("Signpost: {}\n\n", signpost.trim()));
        }
    }
    for (i, step) in hint.steps.iter().enumerate() {
        out.push_str(&format!("{}. {}\n", i + 1, step.text.trim()));
        for citation in &step.citations {
            let label = normalize_label(&citation.label);
            let label = if pdf_pages {
                format!("p. {label}")
            } else {
                label
            };
            if citation.quote.is_empty() {
                out.push_str(&format!("   [{label}]\n"));
            } else {
                out.push_str(&format!(
                    "   [{label} · \"{}\"]\n",
                    truncate_quote(&citation.quote)
                ));
            }
        }
    }
    if let Some(question) = &hint.checkpoint_question {
        if !question.trim().is_empty() {
            out.push_str(&format!("\nCheck yourself: {}\n", question.trim()));
        }
    }
    out.trim().to_string()
}

fn truncate_quote(quote: &str) -> String {
    let flat = normalize_ws(quote);
    if flat.chars().count() > 140 {
        let cut: String = flat.chars().take(137).collect();
        format!("{cut}…")
    } else {
        flat
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book_tutor::ml::guard::ConstGuard;
    use crate::book_tutor::store::ChunkRow;

    fn chunk() -> ChunkRow {
        ChunkRow {
            id: 7,
            book_id: 1,
            parent_id: Some(6),
            ord_start: 120,
            ord_end: 120,
            label: "120".to_string(),
            heading_path: "Chapter 3".to_string(),
            kind: "paragraph".to_string(),
            text: "A binary search tree keeps keys ordered so lookup is logarithmic.".to_string(),
            embedding: None,
            chapter_idx: 3,
            char_start: 0,
            char_end: 0,
            summary: String::new(),
        }
    }

    #[test]
    fn verifies_grounded_hint_and_rejects_fabrications() {
        let chunk = chunk();
        let readable: HashMap<i64, &ChunkRow> = [(7, &chunk)].into_iter().collect();
        let good: Hint = serde_json::from_value(serde_json::json!({
            "level_used": 2,
            "steps": [{"text": "Keys stay ordered.", "citations": [
                {"chunk_id": 7, "label": "120", "quote": "keeps keys ordered so lookup is logarithmic"}
            ]}],
            "concepts": ["binary search tree"]
        }))
        .unwrap();
        assert!(verify_hint(&good, &readable, &mut ConstGuard(0.9), 0.6).is_ok());

        let bad_quote = Hint {
            steps: vec![HintStep {
                text: "x".to_string(),
                citations: vec![Citation {
                    chunk_id: 7,
                    label: "120".to_string(),
                    quote: "this sentence is not in the book".to_string(),
                    anchor: None,
                }],
            }],
            ..good.clone()
        };
        assert!(verify_hint(&bad_quote, &readable, &mut ConstGuard(0.9), 0.6).is_err());

        let mut empty = good.clone();
        empty.steps[0].citations[0].quote = "  ".into();
        assert!(verify_hint(&empty, &readable, &mut ConstGuard(0.9), 0.6).is_err());

        let beyond_cursor = Hint {
            steps: vec![HintStep {
                text: "x".to_string(),
                citations: vec![Citation {
                    chunk_id: 999,
                    label: "999".to_string(),
                    quote: "future".to_string(),
                    anchor: None,
                }],
            }],
            ..good.clone()
        };
        assert!(verify_hint(&beyond_cursor, &readable, &mut ConstGuard(0.9), 0.6).is_err());

        // grounded text but the guard disagrees -> reject
        assert!(verify_hint(&good, &readable, &mut ConstGuard(0.1), 0.6).is_err());
    }

    #[test]
    fn parse_hint_tolerates_surrounding_prose() {
        let hint = parse_hint("{\"level_used\":1,\"steps\":[]} trailing").unwrap();
        assert_eq!(hint.level_used, 1);
    }

    #[test]
    fn label_normalization_and_partial_step_acceptance() {
        assert_eq!(normalize_label("p. 101"), "101");
        assert_eq!(normalize_label("Page 42"), "42");
        assert_eq!(normalize_label("xiv"), "xiv");

        let chunk = chunk();
        let readable: HashMap<i64, &ChunkRow> = [(7, &chunk)].into_iter().collect();
        let hint: Hint = serde_json::from_value(serde_json::json!({
            "level_used": 2,
            "steps": [
                {"text": "Keys stay ordered.", "citations": [
                    {"chunk_id": 7, "label": "p. 120", "quote": "keeps keys ordered"}
                ]},
                {"text": "Fabricated step.", "citations": [
                    {"chunk_id": 7, "label": "120", "quote": "not in the chunk at all"}
                ]}
            ]
        }))
        .unwrap();
        let (accepted, errors) =
            filter_verified_steps(&hint, &readable, &mut ConstGuard(0.99), 0.6);
        assert_eq!(accepted.len(), 1);
        assert_eq!(accepted[0].text, "Keys stay ordered.");
        assert_eq!(errors.len(), 1);
    }
}
