//! Master memory: the deterministic, inspectable projection of the
//! event log. `MASTER_MEMORY.md` is regenerated from SQLite state
//! (cursor, BKT mastery, preferences, recent events) and can be read or
//! hand-edited by the user; explicit preference commands always win
//! over anything extracted automatically.

use std::collections::HashMap;
use std::path::Path;

use anyhow::Result;

use crate::book_tutor::store::{BookRow, ConceptRow, Store};
use crate::book_tutor::tutor::bkt::{BktParams, BktState};

pub fn render_master_memory(
    store: &Store,
    book: &BookRow,
    prefs: &HashMap<String, String>,
) -> Result<String> {
    let params = BktParams::default();
    let concepts: Vec<ConceptRow> = store.book_concepts(book.id)?;
    let events = store.recent_events(book.id, 30)?;

    let mut out = String::new();
    out.push_str("# Master memory — apos-book\n\n");
    out.push_str(&format!(
        "Generated from the local event log. Edit preferences with \
         `apos-book pref set <key> <value>`; this file reflects stored state.\n\n"
    ));
    out.push_str("## Active book\n\n");
    out.push_str(&format!(
        "- {} ({})\n- format: {}\n- position: {} (ordinal {})\n- anchors: {}, chunks: {}\n\n",
        book.title,
        book.author,
        book.format,
        book.current_ord,
        book.current_ord,
        book.anchor_count,
        book.chunk_count
    ));
    // fix the position label: store the anchor label for current_ord
    let anchors = store.anchors(book.id)?;
    let cursor_label = anchors
        .iter()
        .find(|(ord, _)| *ord == book.current_ord)
        .map(|(_, label)| label.clone())
        .unwrap_or_else(|| book.current_ord.to_string());
    out = out.replace(
        &format!(
            "- position: {} (ordinal {})\n",
            book.current_ord, book.current_ord
        ),
        &format!(
            "- position: p. {cursor_label} (ordinal {})\n",
            book.current_ord
        ),
    );

    out.push_str("## Learner preferences\n\n");
    if prefs.is_empty() {
        out.push_str("- (none recorded)\n\n");
    } else {
        let mut keys: Vec<_> = prefs.keys().collect();
        keys.sort();
        for key in keys {
            out.push_str(&format!("- `{key}` = {}\n", prefs[key]));
        }
        out.push('\n');
    }

    out.push_str("## Concept mastery (Bayesian Knowledge Tracing)\n\n");
    if concepts.is_empty() {
        out.push_str("- (no concepts registered yet)\n\n");
    } else {
        out.push_str("| concept | introduced | mastery | status | observations | hints | last misconception |\n");
        out.push_str("|---|---|---|---|---|---|---|\n");
        for concept in &concepts {
            let state = BktState::from_stored(concept.p_known, concept.observations, &params);
            out.push_str(&format!(
                "| {} | p. {} | {:.2} | {} | {} | {} | {} |\n",
                concept.name,
                concept.introduced_label,
                state.p_known,
                state.status(),
                state.observations,
                concept.hints_needed,
                concept.misconception.as_deref().unwrap_or("-")
            ));
        }
        out.push('\n');
    }

    out.push_str("## Recent events\n\n");
    if events.is_empty() {
        out.push_str("- (none)\n");
    } else {
        for (ts, kind, payload) in &events {
            out.push_str(&format!("- {ts} `{kind}` {payload}\n"));
        }
    }
    Ok(out)
}

pub fn write_master_memory(store: &Store, book: &BookRow, path: &Path) -> Result<String> {
    let prefs = store.prefs()?;
    let rendered = render_master_memory(store, book, &prefs)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = path.with_extension("md.tmp");
    std::fs::write(&tmp, &rendered)?;
    std::fs::rename(&tmp, path)?;
    Ok(rendered)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book_tutor::store::Store;

    #[test]
    fn master_memory_renders_state() {
        let store = Store::open_in_memory().unwrap();
        let book_id = store
            .upsert_book("Some Book", "Author", "pdf", "/x.pdf", "hash1")
            .unwrap();
        store
            .set_pref("hint_granularity", "small_steps", "explicit")
            .unwrap();
        let book = store.get_book(book_id).unwrap();
        let rendered = render_master_memory(&store, &book, &store.prefs().unwrap()).unwrap();
        assert!(rendered.contains("Some Book"));
        assert!(rendered.contains("hint_granularity"));
        assert!(rendered.contains("Concept mastery"));
        assert!(rendered.contains("Recent events"));
    }
}
