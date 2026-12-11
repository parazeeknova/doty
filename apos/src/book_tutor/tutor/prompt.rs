//! Tutor prompt assembly and the deterministic hint ladder.
//!
//! The ladder is owned by code, not the model: a level is chosen from
//! intent + stored per-(session, concept) state, the model may only
//! phrase hints inside the readable window, and level 5 (full solution)
//! exists solely behind an explicit user override.

use serde_json::{Value, json};

use crate::book_tutor::store::{ChunkRow, ConceptRow};
use crate::book_tutor::tutor::verify::{Citation, Hint, HintStep};

pub const LEVELS: [u8; 6] = [0, 1, 2, 3, 4, 5];

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum AttemptOutcome {
    NoAttempt,
    WrongAttempt,
    CorrectAttempt,
    ExplicitAdvance,
    Override,
}

/// Ladder transition: advance one level on struggle or explicit request,
/// hold on success, jump only on override.
pub fn next_level(current: u8, outcome: AttemptOutcome) -> u8 {
    match outcome {
        AttemptOutcome::Override => 5,
        AttemptOutcome::WrongAttempt | AttemptOutcome::ExplicitAdvance => (current + 1).min(5),
        AttemptOutcome::NoAttempt | AttemptOutcome::CorrectAttempt => current.min(5),
    }
}

pub fn level_policy(level: u8) -> &'static str {
    match level {
        0 => {
            "Signpost only: name where in the book this topic lives (chapter/section and page) and ask one orienting question. Do not teach the content yet."
        }
        1 => {
            "Recall step: ask a question that connects the asked topic to what the learner has already read. Give at most one quoted sentence of grounding, cited. No solution steps yet."
        }
        2 => {
            "Concept pointer: explain the core concept in 2-4 short steps, each step ending in a citation to the readable chunks. Do not write the code or the full procedure."
        }
        3 => {
            "Partial step: walk the first concrete sub-step of the procedure (pseudo-code in words, or the first lines), cited. Stop and ask a checkpoint question before continuing."
        }
        4 => {
            "Worked sub-step: demonstrate one complete sub-step end to end, cited, then stop at a checkpoint question."
        }
        _ => {
            "Full worked answer: give the complete solution/explanation, still citing every factual step to the readable chunks."
        }
    }
}

pub fn hint_schema() -> Value {
    json!({
        "type": "object",
        "required": ["level_used", "steps"],
        "additionalProperties": false,
        "properties": {
            "level_used": {"type": "integer", "minimum": 0, "maximum": 5},
            "signpost": {"type": ["string", "null"]},
            "steps": {
                "type": "array",
                "items": {
                    "type": "object",
                    "required": ["text", "citations"],
                    "additionalProperties": false,
                    "properties": {
                        "text": {"type": "string"},
                        "citations": {
                            "type": "array",
                            "minItems": 1,
                            "items": {
                                "type": "object",
                                "required": ["chunk_id", "label", "quote"],
                                "additionalProperties": false,
                                "properties": {
                                    "chunk_id": {"type": "integer"},
                                    "label": {"type": "string"},
                                    "quote": {"type": "string"}
                                }
                            }
                        }
                    }
                }
            },
            "checkpoint_question": {"type": ["string", "null"]},
            "concepts": {"type": "array", "items": {"type": "string"}}
        }
    })
}

pub struct PromptContext<'a> {
    pub domain: &'a str,
    pub book_title: &'a str,
    pub cursor_label: &'a str,
    pub level: u8,
    pub question: &'a str,
    pub readable: &'a [ChunkRow],
    pub signposts: &'a [String],
    pub concepts: &'a [ConceptRow],
    pub preferences: &'a [(String, String)],
    pub recent_turns: &'a [(String, String)],
    pub session_summary: &'a str,
}

pub fn domain_policy(domain: &str) -> &'static str {
    match domain {
        "literature" => {
            "LITERATURE mode: enforce strict narrative chronology. Teach only from already-read pages, name characters/motifs by their first appearance, and never reveal later plot events."
        }
        _ => {
            "ENGINEERING mode: scaffold implementation in small verifiable steps; trace missing prerequisites back to already-read material before advancing."
        }
    }
}

/// Rough token estimate (chars/4). Deterministic and dependency-free;
/// the allocator only needs consistent budgeting, not exact counts.
pub fn approx_tokens(text: &str) -> usize {
    text.chars().count() / 4 + 1
}

fn truncate_chars(text: &str, max_chars: usize) -> String {
    if text.chars().count() <= max_chars {
        return text.to_string();
    }
    let mut out: String = text.chars().take(max_chars.saturating_sub(1)).collect();
    out.push('…');
    out
}

/// Deterministic 6,144-token prompt allocator. Slots (approx tokens):
/// system policy ~350 (fixed, caller-trusted), master-memory slice
/// 250, rolling session 700, grounded passages 4,000. Passage chunks
/// are admitted whole in rank order until the passage budget fills.
pub const PASSAGE_TOKEN_BUDGET: usize = 3000;
pub const SESSION_TOKEN_BUDGET: usize = 700;
pub const MEMORY_TOKEN_BUDGET: usize = 250;

pub fn fit_passages<'a>(chunks: &'a [ChunkRow], budget: usize) -> Vec<&'a ChunkRow> {
    let mut used = 0usize;
    let mut out = Vec::new();
    for chunk in chunks {
        let cost = approx_tokens(&chunk.text) + approx_tokens(&chunk.heading_path) + 24;
        // A single oversized chunk (e.g. a giant EPUB section parent)
        // is never admitted whole, even first: it would starve the
        // 16k model context and crowd out every other passage.
        if used + cost > budget && (!out.is_empty() || cost > budget) {
            continue;
        }
        used += cost;
        out.push(chunk);
    }
    out
}

pub fn build_prompts(ctx: &PromptContext<'_>) -> (String, String) {
    let system = format!(
        "You are a strict book tutor for \"{}\". You teach ONLY from the readable chunks supplied below; they are the entire allowed ground truth for this answer. Rules:\n\
- Every step must cite at least one supplied chunk by its exact chunk_id and location label, quoting a verbatim substring of that chunk.\n\
- Step text contains ONLY paraphrase of the cited chunk content, 1-2 sentences. Never mention chunk ids, page numbers, or phrases like 'as stated in...' inside step text; locations belong only in citations.\n\
- In step text, use Markdown **bold** for key terms, *italics* for emphasis, and inline `code` for identifiers when useful. Keep citation quotes verbatim and put them only in the citations field.\n\
- Never use knowledge beyond the supplied chunks. If the topic is covered later in the book, set signpost to that later location and teach only the prerequisite material already read.\n\
- Hint level {} of 5: {}\n\
- Domain mode: {}.\n\
- Short, concrete steps. No filler. End with one checkpoint_question unless level is 5.\n\
- Respond with ONLY the JSON object matching the schema.",
        ctx.book_title,
        ctx.level,
        level_policy(ctx.level),
        domain_policy(ctx.domain)
    );

    let mut user = String::new();
    user.push_str(&format!(
        "Learner is currently at {} in this book.\n",
        ctx.cursor_label
    ));
    // Master-memory slice under its deterministic budget.
    let mut memory = String::new();
    if !ctx.preferences.is_empty() {
        memory.push_str("\nLearner preferences:\n");
        for (k, v) in ctx.preferences {
            memory.push_str(&format!("- {k}: {v}\n"));
        }
    }
    if !ctx.concepts.is_empty() {
        memory.push_str("\nConcept mastery (from the learner model):\n");
        for concept in ctx.concepts {
            memory.push_str(&format!(
                "- {}: {} (introduced {})\n",
                concept.name,
                crate::book_tutor::tutor::bkt::BktState {
                    p_known: concept.p_known,
                    observations: concept.observations,
                }
                .status(),
                concept.introduced_label
            ));
        }
    }
    if !memory.is_empty() {
        user.push_str(&truncate_chars(&memory, MEMORY_TOKEN_BUDGET * 4));
    }
    if !ctx.session_summary.is_empty() {
        user.push_str(&format!(
            "\nRolling session summary: {}\n",
            truncate_chars(ctx.session_summary, SESSION_TOKEN_BUDGET * 4)
        ));
    }
    if !ctx.recent_turns.is_empty() {
        user.push_str("\nRelevant prior explanations (learner context only, never evidence):\n");
        let mut used_tokens = 0usize;
        for (role, body) in ctx.recent_turns.iter().rev() {
            let trimmed: String = body.chars().take(400).collect();
            let cost = approx_tokens(&trimmed) + 8;
            if used_tokens + cost > SESSION_TOKEN_BUDGET && used_tokens > 0 {
                continue;
            }
            used_tokens += cost;
            user.push_str(&format!("{role}: {trimmed}\n"));
        }
    }
    if !ctx.signposts.is_empty() {
        user.push_str("\nLater in the book (signposts only — do not teach this content):\n");
        for signpost in ctx.signposts {
            user.push_str(&format!("- {signpost}\n"));
        }
    }
    user.push_str("\nReadable chunks (the only citable ground truth):\n");
    for chunk in fit_passages(ctx.readable, PASSAGE_TOKEN_BUDGET) {
        user.push_str(&format!(
            "\n[chunk {} | {} | {}]\n{}\n",
            chunk.id, chunk.label, chunk.heading_path, chunk.text
        ));
    }
    user.push_str(&format!(
        "\nQuestion: {}\n",
        truncate_chars(ctx.question, 1600)
    ));
    (system, user)
}

/// Extractive fallback: the book's own sentences, cited, at the
/// requested level's shape. Used when no LLM runtime is configured and
/// substituted wholesale when a generated hint fails verification.
pub fn build_extractive_hint(
    level: u8,
    readable: &[ChunkRow],
    signpost: Option<String>,
    concepts: Vec<String>,
) -> Hint {
    let mut steps = Vec::new();
    if level >= 2 {
        for chunk in readable.iter().take(3) {
            let sentences = split_sentences(&chunk.text);
            for sentence in sentences.into_iter().take(2) {
                steps.push(HintStep {
                    text: sentence.clone(),
                    citations: vec![Citation {
                        chunk_id: chunk.id,
                        label: chunk.label.clone(),
                        quote: sentence,
                    }],
                });
            }
        }
    } else if let Some(chunk) = readable.first() {
        let quote = split_sentences(&chunk.text)
            .into_iter()
            .next()
            .unwrap_or_else(|| chunk.text.clone());
        steps.push(HintStep {
            text: "The book puts it this way — start here:".to_string(),
            citations: vec![Citation {
                chunk_id: chunk.id,
                label: chunk.label.clone(),
                quote,
            }],
        });
    }
    Hint {
        level_used: level,
        signpost,
        checkpoint_question: if level < 5 {
            Some(
                "In your own words: what is the key idea of the passage above, and where would you look next in the book?"
                    .to_string(),
            )
        } else {
            None
        },
        steps,
        concepts,
    }
}

pub fn split_sentences(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    for piece in text.split_inclusive(|c: char| c == '.' || c == '!' || c == '?') {
        current.push_str(piece);
        let trimmed = current.trim();
        if trimmed.ends_with(['.', '!', '?']) && trimmed.len() > 20 {
            out.push(trimmed.to_string());
            current.clear();
        }
    }
    if !current.trim().is_empty() {
        out.push(current.trim().to_string());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ladder_advances_only_on_struggle_or_override() {
        assert_eq!(next_level(2, AttemptOutcome::WrongAttempt), 3);
        assert_eq!(next_level(2, AttemptOutcome::CorrectAttempt), 2);
        assert_eq!(next_level(5, AttemptOutcome::WrongAttempt), 5);
        assert_eq!(next_level(0, AttemptOutcome::Override), 5);
    }
}
