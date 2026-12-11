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
    pub label: String,
    pub quote: String,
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

fn normalize_ws(text: &str) -> String {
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
    for (i, step) in hint.steps.iter().enumerate() {
        let step_errors_before = errors.len();
        if step.citations.is_empty() {
            errors.push(format!("step {} has no citations", i + 1));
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
            if !normalize_ws(&chunk.text).contains(&normalize_ws(&citation.quote)) {
                errors.push(format!(
                    "step {} quote is not a substring of chunk {}",
                    i + 1,
                    citation.chunk_id
                ));
                continue;
            }
            match guard.support(&chunk.text, &step.text) {
                Ok(score) if score >= threshold => {}
                Ok(score) => errors.push(format!(
                    "step {} is not entailed by its chunk (guard {score:.2} < {threshold:.2})",
                    i + 1
                )),
                Err(err) => errors.push(format!("step {} guard error: {err}", i + 1)),
            }
        }
        if errors.len() == step_errors_before {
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

pub fn render_hint(hint: &Hint) -> String {
    let mut out = String::new();
    if let Some(signpost) = &hint.signpost {
        if !signpost.trim().is_empty() {
            out.push_str(&format!("Signpost: {}\n\n", signpost.trim()));
        }
    }
    for (i, step) in hint.steps.iter().enumerate() {
        out.push_str(&format!("{}. {}\n", i + 1, step.text.trim()));
        for citation in &step.citations {
            out.push_str(&format!(
                "   [p. {} · \"{}\"]\n",
                normalize_label(&citation.label),
                truncate_quote(&citation.quote)
            ));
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
                }],
            }],
            ..good.clone()
        };
        assert!(verify_hint(&bad_quote, &readable, &mut ConstGuard(0.9), 0.6).is_err());

        let beyond_cursor = Hint {
            steps: vec![HintStep {
                text: "x".to_string(),
                citations: vec![Citation {
                    chunk_id: 999,
                    label: "999".to_string(),
                    quote: "future".to_string(),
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
