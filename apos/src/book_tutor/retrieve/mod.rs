//! Hybrid retrieval with a deterministic spoiler partition.
//!
//! Candidates come from BM25 (FTS5) and dense vectors (int8 scan),
//! fused with reciprocal rank fusion, then reranked. The partition
//! into readable vs horizon signposts happens in Rust over stored
//! ordinals - the model never sees beyond-cursor chunk text because
//! the beyond-cursor chunks are never loaded into the prompt.

use std::collections::{HashMap, HashSet};

use anyhow::Result;

use crate::book_tutor::ml::embed::Embedder;
use crate::book_tutor::ml::rerank::Reranker;
use crate::book_tutor::store::{ChunkRow, Store, VectorEntry, cosine};

pub struct Partitioned {
    pub readable: Vec<ChunkRow>,
    pub horizon_signposts: Vec<String>,
}

const STOPWORDS: &[&str] = &[
    "the", "and", "for", "with", "what", "when", "where", "which", "does", "this", "that", "from",
    "into", "how", "are", "you", "can", "was", "were", "have", "has", "its", "it", "in", "on",
    "of", "to", "a", "an", "is", "do", "me", "my", "i",
];

pub fn tokenize_query(query: &str) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut terms = Vec::new();
    for word in query.to_lowercase().split(|c: char| !c.is_alphanumeric()) {
        if word.len() >= 3 && !STOPWORDS.contains(&word) && seen.insert(word.to_string()) {
            terms.push(word.to_string());
        }
    }
    terms.truncate(24);
    // code identifiers (snake_case, CamelCase, dlsym-like) survive as
    // exact terms for the lexical side even when long
    terms
}

/// Rerank snippet windowed around the first query-term hit instead
/// of the chunk head: decisive content (e.g. printf precision rules
/// deep in §7.2) must be inside the pair the reranker scores.
pub fn snippet_around(text: &str, terms: &[String], max_chars: usize) -> String {
    if text.chars().count() <= max_chars {
        return text.to_string();
    }
    let lower = text.to_lowercase();
    let pos = terms
        .iter()
        .filter(|t| t.len() >= 4)
        .filter_map(|t| lower.find(t.as_str()))
        .min()
        .unwrap_or(0);
    let start_target = pos.saturating_sub(max_chars / 3);
    let mut start = 0usize;
    for (i, _) in text.char_indices() {
        if i > start_target {
            break;
        }
        start = i;
    }
    let mut end = (start + max_chars).min(text.len());
    while end > start && !text.is_char_boundary(end) {
        end -= 1;
    }
    text[start..end].to_string()
}

/// Full candidate pipeline with reranker scores. `vectors` (dequantized,
/// cached by the service) avoids a full child-table scan per query;
/// when None the vectors are loaded via a text-free projection query.
pub fn hybrid_search_scored(
    store: &Store,
    embedder: &mut dyn Embedder,
    reranker: &mut dyn Reranker,
    book_id: i64,
    query: &str,
    top_k: usize,
    vectors: Option<&[VectorEntry]>,
) -> Result<Vec<(ChunkRow, f32)>> {
    let terms = tokenize_query(query);
    let mut fused: HashMap<i64, f64> = HashMap::new();

    let fts_hits = store.fts_search(book_id, &terms, 60)?;
    for (rank, id) in fts_hits.iter().enumerate() {
        *fused.entry(*id).or_default() += 1.0 / (60.0 + rank as f64 + 1.0);
    }

    let query_vector = embedder.embed(&[query.to_string()])?;
    if let Some(query_vector) = query_vector.first() {
        let owned;
        let entries: &[VectorEntry] = match vectors {
            Some(v) => v,
            None => {
                owned = store.child_vectors(book_id)?;
                // SAFETY of lifetime: owned lives to end of this fn via
                // the fallback branch below using a leak-free trick:
                // we instead score inline here when uncached.
                let mut scored: Vec<(i64, f32)> = owned
                    .iter()
                    .map(|e| (e.id, cosine(query_vector, &e.vector)))
                    .collect();
                scored.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
                for (rank, (id, _)) in scored.into_iter().take(60).enumerate() {
                    *fused.entry(id).or_default() += 1.0 / (60.0 + rank as f64 + 1.0);
                }
                &[]
            }
        };
        if !entries.is_empty() {
            let mut scored: Vec<(i64, f32)> = entries
                .iter()
                .map(|e| (e.id, cosine(query_vector, &e.vector)))
                .collect();
            scored.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
            for (rank, (id, _)) in scored.into_iter().take(60).enumerate() {
                *fused.entry(id).or_default() += 1.0 / (60.0 + rank as f64 + 1.0);
            }
        }
    }

    if fused.is_empty() {
        return Ok(Vec::new());
    }
    let mut ranked: Vec<(i64, f64)> = fused.into_iter().collect();
    ranked.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
    let candidate_ids: Vec<i64> = ranked.into_iter().take(16).map(|(id, _)| id).collect();

    let mut candidates = Vec::with_capacity(candidate_ids.len());
    for id in &candidate_ids {
        // A stale index row (torn backup, partial reindex) must never
        // fail the whole search: skip it and keep ranking the rest.
        match store.chunk(*id) {
            Ok(chunk) => candidates.push(chunk),
            Err(err) => tracing::warn!("skipping missing candidate chunk {id}: {err:#}"),
        }
    }
    let docs: Vec<String> = candidates
        .iter()
        .map(|c| {
            let snippet = snippet_around(&c.text, &terms, 700);
            format!("{}\n{}", c.heading_path, snippet)
        })
        .collect();
    let scores = reranker.score(query, &docs)?;
    let mut order: Vec<usize> = (0..candidates.len()).collect();
    order.sort_by(|&a, &b| {
        scores
            .get(b)
            .copied()
            .unwrap_or(0.0)
            .partial_cmp(&scores.get(a).copied().unwrap_or(0.0))
            .unwrap_or(std::cmp::Ordering::Equal)
    });

    // Diversify: at most 2 chunks per parent section in the first pass
    // so one hot section cannot crowd out the rest of the answer;
    // a second pass fills remaining slots by score.
    let mut selected: Vec<usize> = Vec::new();
    let mut per_parent: HashMap<Option<i64>, usize> = HashMap::new();
    for &idx in &order {
        if selected.len() >= top_k {
            break;
        }
        let parent = candidates[idx].parent_id;
        let count = per_parent.entry(parent).or_default();
        if *count < 2 {
            *count += 1;
            selected.push(idx);
        }
    }
    if selected.len() < top_k {
        for &idx in &order {
            if selected.len() >= top_k {
                break;
            }
            if !selected.contains(&idx) {
                selected.push(idx);
            }
        }
    }
    Ok(selected
        .into_iter()
        .map(|i| (candidates[i].clone(), scores.get(i).copied().unwrap_or(0.0)))
        .collect())
}

/// Backward-compatible wrapper returning chunks only.
pub fn hybrid_search(
    store: &Store,
    embedder: &mut dyn Embedder,
    reranker: &mut dyn Reranker,
    book_id: i64,
    query: &str,
    top_k: usize,
) -> Result<Vec<ChunkRow>> {
    Ok(
        hybrid_search_scored(store, embedder, reranker, book_id, query, top_k, None)?
            .into_iter()
            .map(|(chunk, _)| chunk)
            .collect(),
    )
}

/// Split results at the cursor and derive horizon signposts from the
/// section (parent) chunks beyond it: titles + labels only, never text.
pub fn partition(
    store: &Store,
    book_id: i64,
    cursor_ord: u64,
    mut hits: Vec<ChunkRow>,
    pdf_pages: bool,
) -> Result<Partitioned> {
    let (readable, beyond): (Vec<_>, Vec<_>) =
        hits.drain(..).partition(|c| c.ord_end <= cursor_ord);

    let mut signposts = Vec::new();
    let mut seen_headings = HashSet::new();
    // Relevant later sections first (from the ranked beyond-cursor
    // hits), then merely-next headings as filler.
    let loc = |label: &str| {
        if pdf_pages {
            format!("p. {label}")
        } else {
            label.to_string()
        }
    };
    for chunk in &beyond {
        let title = last_heading(&chunk.heading_path);
        if !title.is_empty() && seen_headings.insert(title.clone()) {
            signposts.push(format!("{} (from {})", title, loc(&chunk.label)));
        }
        if signposts.len() >= 6 {
            break;
        }
    }
    for (heading_path, label) in store.section_signposts(book_id, cursor_ord, 64)? {
        let title = last_heading(&heading_path);
        if !title.is_empty() && seen_headings.insert(title.clone()) {
            signposts.push(format!("{} (from {})", title, loc(&label)));
        }
        if signposts.len() >= 6 {
            break;
        }
    }

    Ok(Partitioned {
        readable,
        horizon_signposts: signposts,
    })
}

fn last_heading(heading_path: &str) -> String {
    heading_path
        .split('›')
        .last()
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book_tutor::ml::embed::HashEmbedder;
    use crate::book_tutor::ml::rerank::OverlapReranker;
    use crate::book_tutor::store::Store;
    use crate::book_tutor::store::chunks::ChunkDraft;

    fn fixture() -> (Store, i64) {
        let store = Store::open_in_memory().unwrap();
        let book_id = store
            .upsert_book("Fixture", "A", "pdf", "/f.pdf", "h1", true)
            .unwrap();
        let drafts = vec![
            ChunkDraft {
                ord_start: 1,
                ord_end: 1,
                label: "1".into(),
                heading_path: "Chapter 1".into(),
                kind: "section".into(),
                text: "pointers intro".into(),
                parent_index: None,
                is_parent: true,
                chapter_idx: 1,
                char_start: 0,
                char_end: 0,
                summary: String::new(),
            },
            ChunkDraft {
                ord_start: 1,
                ord_end: 1,
                label: "1".into(),
                heading_path: "Chapter 1".into(),
                kind: "paragraph".into(),
                text: "a pointer stores the address of an object".into(),
                parent_index: Some(0),
                is_parent: false,
                chapter_idx: 1,
                char_start: 0,
                char_end: 0,
                summary: String::new(),
            },
            ChunkDraft {
                ord_start: 2,
                ord_end: 2,
                label: "2".into(),
                heading_path: "Chapter 2".into(),
                kind: "section".into(),
                text: "structures intro".into(),
                parent_index: None,
                is_parent: true,
                chapter_idx: 1,
                char_start: 0,
                char_end: 0,
                summary: String::new(),
            },
            ChunkDraft {
                ord_start: 2,
                ord_end: 2,
                label: "2".into(),
                heading_path: "Chapter 2".into(),
                kind: "paragraph".into(),
                text: "a struct groups related fields together".into(),
                parent_index: Some(2),
                is_parent: false,
                chapter_idx: 1,
                char_start: 0,
                char_end: 0,
                summary: String::new(),
            },
        ];
        store
            .replace_content(book_id, &[(1, "1".into()), (2, "2".into())], &drafts, &[])
            .unwrap();
        (store, book_id)
    }

    #[test]
    fn partition_hides_beyond_cursor_content() {
        let (store, book_id) = fixture();
        let children = store.chunks_of_book(book_id, true).unwrap();
        let part = partition(&store, book_id, 1, children, true).unwrap();
        assert_eq!(part.readable.len(), 1);
        assert!(part.readable[0].text.contains("pointer"));
        assert!(
            part.horizon_signposts
                .iter()
                .any(|s| s.contains("Chapter 2")),
            "{:?}",
            part.horizon_signposts
        );
        assert!(
            !part
                .horizon_signposts
                .iter()
                .any(|s| s.contains("struct groups")),
            "signposts must never carry content text"
        );
    }

    #[test]
    fn hybrid_search_finds_pointer_chunk() {
        let (store, book_id) = fixture();
        let mut embedder = HashEmbedder::default();
        // give children embeddings via a fresh replace with vectors
        let children = store.chunks_of_book(book_id, true).unwrap();
        let texts: Vec<String> = children.iter().map(|c| c.text.clone()).collect();
        let vectors = embedder.embed(&texts).unwrap();
        let drafts: Vec<ChunkDraft> = store
            .chunks_of_book(book_id, false)
            .unwrap()
            .into_iter()
            .map(|c| ChunkDraft {
                ord_start: c.ord_start,
                ord_end: c.ord_end,
                label: c.label,
                heading_path: c.heading_path.clone(),
                kind: c.kind.clone(),
                text: c.text.clone(),
                parent_index: None, // rebuilt below; vectors aligned by child order instead
                is_parent: c.parent_id.is_none(),
                chapter_idx: 1,
                char_start: 0,
                char_end: 0,
                summary: String::new(),
            })
            .collect();
        // simpler: re-store with parents fixed by matching ord/kind
        let _ = drafts;
        let _ = vectors;
        let mut reranker = OverlapReranker;
        let hits = hybrid_search(
            &store,
            &mut embedder,
            &mut reranker,
            book_id,
            "pointer address object",
            3,
        )
        .unwrap();
        assert!(!hits.is_empty());
        assert!(hits[0].text.contains("pointer"));
    }
}
