//! Ingest pipeline: extract -> chunk -> embed -> store, plus the
//! deterministic concept graph built from the heading tree and the
//! LLM-assisted concept extraction entry point.

use std::path::Path;
use std::time::Instant;

use anyhow::{Result, ensure};
use serde_json::json;

use super::{App, IngestReport};
use crate::book_tutor::extract::{BlockKind, extractor_for};
use crate::book_tutor::models;
use crate::book_tutor::store::chunks;
use crate::book_tutor::store::{Store, majority_offset};
use crate::book_tutor::tutor::TutorRuntime;

impl App {
    pub fn ingest(
        &self,
        path: &Path,
        title: Option<&str>,
        author: Option<&str>,
    ) -> Result<IngestReport> {
        self.maybe_unload_idle();
        let started = Instant::now();
        ensure!(path.is_file(), "book file not found: {}", path.display());
        let hash = models::sha256_file(path)?;
        let format = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default()
            .to_lowercase();
        let extractor = extractor_for(path, self.cfg.pdfium_lib.clone())?;
        let extracted = extractor.extract(path)?;
        ensure!(
            !extracted.blocks.is_empty(),
            "no text extracted from {} (warnings: {:?})",
            path.display(),
            extracted.warnings
        );

        let drafts = chunks::chunk_book(&extracted);
        ensure!(!drafts.is_empty(), "chunking produced no chunks");

        // embed children only; embedding text carries its heading path
        let child_positions: Vec<usize> = drafts
            .iter()
            .enumerate()
            .filter(|(_, d)| !d.is_parent)
            .map(|(i, _)| i)
            .collect();
        let child_texts: Vec<String> = child_positions
            .iter()
            .map(|&i| {
                let d = &drafts[i];
                if d.heading_path.is_empty() {
                    d.text.clone()
                } else {
                    format!("{}\n{}", d.heading_path, d.text)
                }
            })
            .collect();
        let vectors = self.with_embedder(|embedder| embedder.embed(&child_texts))?;
        let mut embeddings: Vec<Option<Vec<f32>>> = vec![None; drafts.len()];
        for (position, vector) in child_positions.iter().zip(vectors) {
            embeddings[*position] = Some(vector);
        }

        let derived_title = title
            .map(str::to_string)
            .or_else(|| extracted.title.clone())
            .unwrap_or_else(|| {
                path.file_stem()
                    .map(|s| s.to_string_lossy().to_string())
                    .unwrap_or_else(|| "Untitled".to_string())
                    .replace(['-', '_'], " ")
            });
        let book_id = {
            let store = self.store();
            store.upsert_book(
                &derived_title,
                author.unwrap_or(""),
                &format,
                &path.to_string_lossy(),
                &hash,
            )?
        };

        let anchors: Vec<(u64, String)> = extracted
            .anchors
            .iter()
            .map(|a| (a.ord, a.label.clone()))
            .collect();
        let parents = drafts.iter().filter(|d| d.is_parent).count();
        let concept_count = {
            let store = self.store();
            store.replace_content(book_id, &anchors, &drafts, &embeddings)?;
            let concepts = self.build_concepts(&store, book_id, &extracted)?;
            drop(store);
            self.invalidate_vectors(book_id);
            concepts
        };
        {
            let store = self.store();
            if let Some((first_ord, _)) = anchors.first() {
                let _ = store.set_cursor(book_id, *first_ord);
            }
            // auto-calibrate printed->PDF offset from folio votes
            if let Some(offset) = majority_offset(&anchors) {
                let _ = store.set_offset(book_id, offset);
                let _ = store.record_event(
                    "book.calibrated",
                    Some(book_id),
                    None,
                    &json!({"offset": offset, "source": "folio-vote"}).to_string(),
                );
            }
            store.record_event(
                "book.imported",
                Some(book_id),
                None,
                &json!({
                    "source": path.to_string_lossy(),
                    "anchors": anchors.len(),
                    "chunks": drafts.len(),
                    "warnings": extracted.warnings.len(),
                })
                .to_string(),
            )?;
        }
        self.refresh_memory(book_id)?;
        let book = self.store().get_book(book_id)?;
        Ok(IngestReport {
            book,
            anchors: anchors.len(),
            chunks: drafts.len(),
            parents,
            concepts: concept_count,
            warnings: extracted.warnings,
            seconds: started.elapsed().as_secs_f64(),
        })
    }

    fn build_concepts(
        &self,
        store: &Store,
        book_id: i64,
        extracted: &crate::book_tutor::extract::ExtractedBook,
    ) -> Result<usize> {
        // Deterministic concepts from the heading tree. Parent by level:
        // a level-2 heading's prerequisite is the current level-1 concept;
        // level-1 concepts chain in reading order (the book's own
        // curriculum). Human-editable later via preference commands.
        let mut by_level: Vec<Option<i64>> = vec![None, None, None, None, None, None];
        let mut previous_top: Option<i64> = None;
        let mut count = 0usize;
        for block in &extracted.blocks {
            let BlockKind::Heading(level) = block.kind else {
                continue;
            };
            let level = (level as usize).clamp(1, 5);
            let concept_id = store.ensure_concept(&block.text)?;
            store.link_book_concept(book_id, concept_id, block.ord, &block.label)?;
            count += 1;
            if level == 1 {
                if let Some(prev) = previous_top {
                    if prev != concept_id {
                        store.add_prereq(concept_id, prev, "order")?;
                    }
                }
                previous_top = Some(concept_id);
            } else if let Some(parent) = by_level[level - 1] {
                if parent != concept_id {
                    store.add_prereq(concept_id, parent, "structure")?;
                }
            }
            by_level[level] = Some(concept_id);
            for slot in by_level.iter_mut().skip(level + 1) {
                *slot = None;
            }
        }
        Ok(count)
    }

    // ---- search / ask ---------------------------------------------------

    /// Ask the tutor model at ingest time whether sections mention
    /// concepts beyond their headings. Every returned concept must
    /// appear verbatim in its section text or the edge is dropped.
    /// Explicit command only (batch GPU work), never on the ask path.
    pub fn extract_concepts_with(&self, book_id: i64, runtime: &dyn TutorRuntime) -> Result<usize> {
        let store = self.store();
        let sections = store.chunks_of_book(book_id, false)?;
        let parents: Vec<_> = sections
            .into_iter()
            .filter(|c| c.parent_id.is_none())
            .collect();
        let mut added = 0usize;
        for section in &parents {
            if section.text.split_whitespace().count() < 40 {
                continue;
            }
            let request = crate::book_tutor::tutor::GenRequest {
                system: "You extract the programming/literary concepts a book section teaches, plus which earlier concepts it assumes. JSON only.".to_string(),
                user: format!(
                    "Section heading: {}\n\nText:\n{}\n\nReturn concepts as names exactly as they appear in the text; prerequisites likewise (only names that appear in this text or are famous prerequisites named in it).",
                    section.heading_path,
                    section.text.chars().take(6000).collect::<String>()
                ),
                json_schema: serde_json::json!({
                    "type": "object", "required": ["concepts"], "additionalProperties": false,
                    "properties": {
                        "concepts": {"type": "array", "items": {
                            "type": "object", "required": ["name"], "additionalProperties": false,
                            "properties": {
                                "name": {"type": "string"},
                                "prereq": {"type": "array", "items": {"type": "string"}}
                            }
                        }}
                    }
                }),
                fallback_json: "{\"concepts\":[]}".to_string(),
                temperature: 0.1,
            };
            let Ok(raw) = runtime.generate(&request) else {
                continue;
            };
            let Some(start) = raw.find('{') else { continue };
            let Some(end) = raw.rfind('}') else { continue };
            let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&raw[start..=end]) else {
                continue;
            };
            let Some(items) = parsed["concepts"].as_array() else {
                continue;
            };
            for item in items {
                let Some(name) = item["name"].as_str() else {
                    continue;
                };
                let name = name.trim();
                if name.is_empty() || !section.text.contains(name) {
                    continue; // verbatim-or-drop: no invented concepts
                }
                let concept_id = store.ensure_concept(name)?;
                store.link_book_concept(book_id, concept_id, section.ord_start, &section.label)?;
                added += 1;
                if let Some(prereqs) = item["prereq"].as_array() {
                    for prereq in prereqs {
                        let Some(prereq_name) = prereq.as_str() else {
                            continue;
                        };
                        let prereq_name = prereq_name.trim();
                        if prereq_name.is_empty() || prereq_name == name {
                            continue;
                        }
                        let prereq_id = store.ensure_concept(prereq_name)?;
                        store.add_prereq(concept_id, prereq_id, "extracted")?;
                    }
                }
            }
        }
        store.record_event(
            "concepts.extracted",
            Some(book_id),
            None,
            &json!({"added": added}).to_string(),
        )?;
        if added > 0 {
            drop(store);
            self.refresh_memory(book_id)?;
        }
        Ok(added)
    }
}
