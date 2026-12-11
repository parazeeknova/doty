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

/// Location label for prose: PDFs cite printed folios (`p. 101`);
/// EPUB anchors already carry their chapter/page name.
fn loc_label(book: &BookRow, label: &str) -> String {
    if book.format.eq_ignore_ascii_case("pdf") {
        format!("p. {label}")
    } else {
        label.to_string()
    }
}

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
            "- position: {} (ordinal {})\n",
            loc_label(book, &cursor_label),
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
                "| {} | {} | {:.2} | {} | {} | {} | {} |\n",
                concept.name,
                loc_label(book, &concept.introduced_label),
                state.p_known,
                state.status(),
                state.observations,
                concept.hints_needed,
                concept.misconception.as_deref().unwrap_or("-")
            ));
        }
        out.push('\n');
    }

    // reading pace from cursor events
    let cursor_events = store.cursor_events(book.id)?;
    if cursor_events.len() >= 2 {
        if let (Some((first_ts, first_ord)), Some((last_ts, last_ord))) =
            (cursor_events.first(), cursor_events.last())
        {
            let parse = |ts: &str| -> Option<i64> {
                let days_part = ts.get(..10)?;
                // days since epoch via civil-from-days inverse (Howard Hinnant)
                let (y, m, d) = (
                    days_part.get(..4)?.parse::<i64>().ok()?,
                    days_part.get(5..7)?.parse::<i64>().ok()?,
                    days_part.get(8..10)?.parse::<i64>().ok()?,
                );
                let hh = ts.get(11..13)?.parse::<i64>().ok()?;
                let mm = ts.get(14..16)?.parse::<i64>().ok()?;
                let y_adj = if m <= 2 { y - 1 } else { y };
                let era = if y_adj >= 0 { y_adj } else { y_adj - 399 } / 400;
                let yoe = y_adj - era * 400;
                let mp = (m + 9) % 12;
                let doy = (153 * mp + 2) / 5 + d - 1;
                let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
                let days = era * 146097 + doe - 719468;
                Some(days * 86400 + hh * 3600 + mm * 60)
            };
            if let (Some(start), Some(end)) = (parse(first_ts), parse(last_ts)) {
                let span_days = (end - start) as f64 / 86400.0;
                let moved = last_ord.saturating_sub(*first_ord) as f64;
                if span_days > 0.01 && moved > 0.0 {
                    out.push_str(&format!(
                        "## Reading pace\n\n- {:.1} anchors/day over {} cursor moves (anchor {} -> {})\n\n",
                        moved / span_days,
                        cursor_events.len(),
                        first_ord,
                        last_ord
                    ));
                }
            }
        }
    }

    // cross-book mastered concepts
    let elsewhere = store.mastered_elsewhere(book.id)?;
    if !elsewhere.is_empty() {
        out.push_str("## Mastered in other books\n\n");
        for (name, title, p_known) in &elsewhere {
            out.push_str(&format!(
                "- {name} (mastered, p={p_known:.2}) — also in {title}\n"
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
            .upsert_book("Some Book", "Author", "pdf", "/x.pdf", "hash1", true)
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

/// Study sheet export: mastery ledger + pinned citations + events.
pub fn render_study_notes(store: &Store, book: &BookRow) -> Result<String> {
    let params = BktParams::default();
    let concepts = store.book_concepts(book.id)?;
    let pins = store.all_pins_for_book(book.id)?;
    let events = store.recent_events(book.id, 40)?;
    let mut out = String::new();
    out.push_str(&format!("# Study notes — {}\n\n", book.title));
    if !book.author.is_empty() {
        out.push_str(&format!("by {}\n\n", book.author));
    }
    out.push_str("## Concept mastery\n\n");
    if concepts.is_empty() {
        out.push_str("- (none yet)\n\n");
    } else {
        for concept in &concepts {
            let state = BktState::from_stored(concept.p_known, concept.observations, &params);
            out.push_str(&format!(
                "- **{}** ({}) — {} ({:.2}), {} hints",
                concept.name,
                loc_label(book, &concept.introduced_label),
                state.status(),
                state.p_known,
                concept.hints_needed
            ));
            if let Some(note) = &concept.misconception {
                out.push_str(&format!("; misconception: {note}"));
            }
            out.push('\n');
        }
        out.push('\n');
    }
    out.push_str("## Pinned citations\n\n");
    if pins.is_empty() {
        out.push_str("- (none pinned)\n\n");
    } else {
        for (_id, _sid, label, quote, note) in &pins {
            out.push_str(&format!(
                "- [{label}] \"{}\" {}",
                quote.chars().take(160).collect::<String>(),
                note
            ));
            out.push('\n');
        }
        out.push('\n');
    }
    out.push_str("## Recent events\n\n");
    for (ts, kind, payload) in &events {
        out.push_str(&format!("- {ts} `{kind}` {payload}\n"));
    }
    Ok(out)
}
