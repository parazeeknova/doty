//! Query routing: deterministic rules first.
//!
//! Intent classification and concept/page extraction are mostly lexical
//! work; a small LLM is only worth its cost for genuinely ambiguous
//! phrasing. The rules router resolves page references, matches known
//! concept names in the question, and buckets intent so the app can
//! pick a starting hint level and retrieval shape.

use regex::Regex;

#[derive(Debug, Clone, PartialEq)]
pub enum Intent {
    ConceptCheck,
    ImplementationHint,
    Summary,
    Locate,
    SpoilerRisk,
}

#[derive(Debug, Clone)]
pub struct Routing {
    pub intent: Intent,
    /// Concept registry ids matched in the question, longest names first.
    pub concept_ids: Vec<i64>,
    pub concept_names: Vec<String>,
    /// Printed label or page token the user named, if any.
    pub page_ref: Option<String>,
}

fn singular(word: &str) -> String {
    if let Some(stripped) = word.strip_suffix("ies") {
        format!("{stripped}y")
    } else if let Some(stripped) = word.strip_suffix('s') {
        stripped.to_string()
    } else {
        word.to_string()
    }
}

/// Does a concept heading match the query? Full-name substring plus
/// significant-token overlap ("Chapter 1 Pointers" ~ "what is a pointer?").
fn concept_matches(
    query_lower: &str,
    query_tokens: &std::collections::HashSet<String>,
    name: &str,
) -> bool {
    if name.len() < 3 {
        return false;
    }
    if query_lower.contains(&name.to_lowercase()) {
        return true;
    }
    const STOP: &[&str] = &[
        "chapter",
        "appendix",
        "introduction",
        "the",
        "and",
        "for",
        "with",
    ];
    name.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|t| t.len() >= 4 && !STOP.contains(t))
        .any(|t| query_tokens.contains(t) || query_tokens.contains(&singular(t)))
}

pub fn route(query: &str, concepts: &[(i64, String)]) -> Routing {
    let lower = query.to_lowercase();

    let page_ref = page_reference(query);

    let query_tokens: std::collections::HashSet<String> = lower
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(|w| singular(w).to_string())
        .collect();
    let mut concept_ids = Vec::new();
    let mut concept_names = Vec::new();
    for (id, name) in concepts {
        if concept_matches(&lower, &query_tokens, name) {
            concept_ids.push(*id);
            concept_names.push(name.clone());
        }
    }

    let intent = if contains_any(
        &lower,
        &["summarize", "summarise", "summary of", "tldr", "tl;dr"],
    ) {
        Intent::Summary
    } else if contains_any(
        &lower,
        &[
            "how do i",
            "how to implement",
            "how to write",
            "how to build",
            "how to create",
            "implement",
            "write code",
            "code for",
            "function to",
            "give me code",
            "show me code",
        ],
    ) {
        Intent::ImplementationHint
    } else if contains_any(
        &lower,
        &[
            "where does",
            "where in",
            "which page",
            "which chapter",
            "locate",
            "find in the book",
        ],
    ) {
        Intent::Locate
    } else {
        Intent::ConceptCheck
    };

    Routing {
        intent,
        concept_ids,
        concept_names,
        page_ref,
    }
}

fn contains_any(haystack: &str, needles: &[&str]) -> bool {
    needles.iter().any(|n| haystack.contains(n))
}

/// Extract a page/chapter reference the user explicitly named.
pub fn page_reference(query: &str) -> Option<String> {
    let patterns = [
        r"(?i)\bpage\s+(\d{1,4}|[ivxlcdm]{1,8})\b",
        r"(?i)\bp\.\s*(\d{1,4})\b",
        r"(?i)\bchapter\s+(\d{1,3})\b",
        r"(?i)^\s*(\d{1,4})\s*$",
    ];
    for pattern in patterns {
        if let Some(caps) = Regex::new(pattern).unwrap().captures(query) {
            return Some(caps[1].to_string());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn implementation_questions_route_to_hints() {
        let concepts = vec![(1, "pointer".to_string()), (2, "binary tree".to_string())];
        let r = route("how do i implement a binary tree traversal?", &concepts);
        assert_eq!(r.intent, Intent::ImplementationHint);
        assert_eq!(r.concept_ids, vec![2]);
    }

    #[test]
    fn page_references_are_extracted() {
        assert_eq!(
            page_reference("explain this on page 120").as_deref(),
            Some("120")
        );
        assert_eq!(page_reference("see p. 42").as_deref(), Some("42"));
        assert_eq!(page_reference("what is a pointer?"), None);
    }

    #[test]
    fn heading_names_match_by_significant_token() {
        let concepts = vec![(7, "Chapter 1 Pointers".to_string())];
        let r = route("what is a pointer?", &concepts);
        assert_eq!(r.concept_ids, vec![7]);
        let r2 = route("how do i cook rice?", &concepts);
        assert!(r2.concept_ids.is_empty(), "{r2:?}");
    }

    #[test]
    fn summary_and_locate_intents() {
        assert_eq!(route("summarize chapter 3", &[]).intent, Intent::Summary);
        assert_eq!(
            route("where does the book define hashing?", &[]).intent,
            Intent::Locate
        );
    }
}
