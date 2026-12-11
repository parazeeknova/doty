//! Ingest pipeline: extract -> chunk -> embed -> store, plus the
//! deterministic concept graph built from the heading tree and the
//! LLM-assisted concept extraction entry point.

use std::fs::{self, OpenOptions};
use std::path::Path;
use std::time::Instant;

use anyhow::{Result, ensure};
use serde_json::json;

use super::{App, IngestReport, ProgressFn};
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
        self.ingest_with(path, title, author, false)
    }

    pub fn ingest_with(
        &self,
        path: &Path,
        title: Option<&str>,
        author: Option<&str>,
        force: bool,
    ) -> Result<IngestReport> {
        self.ingest_with_progress(path, title, author, force, None)
    }

    pub fn ingest_with_progress(
        &self,
        path: &Path,
        title: Option<&str>,
        author: Option<&str>,
        force: bool,
        progress: Option<ProgressFn<'_>>,
    ) -> Result<IngestReport> {
        self.index_book(path, title, author, force, progress, false)
    }

    pub(crate) fn preload_book(&self, path: &Path) -> Result<IngestReport> {
        self.index_book(path, None, None, false, None, true)
    }

    fn index_book(
        &self,
        path: &Path,
        title: Option<&str>,
        author: Option<&str>,
        force: bool,
        progress: Option<ProgressFn<'_>>,
        background: bool,
    ) -> Result<IngestReport> {
        let emit = |stage: &str, data: serde_json::Value| {
            if let Some(f) = progress {
                f(stage, data);
            }
        };
        emit("extracting", serde_json::json!({}));
        self.maybe_unload_idle();
        let started = Instant::now();
        ensure!(path.is_file(), "book file not found: {}", path.display());
        let path = path.canonicalize()?;
        let digest = models::blake3_file(&path)?;
        let hash = format!("blake3:{digest}");
        // The daemon watcher, the interactive import RPC, and direct CLI
        // imports share the same content lock and recheck the index under it.
        let locks = self.cfg.paths.state_dir.join("ingest-locks");
        fs::create_dir_all(&locks)?;
        let lock = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(locks.join(digest.to_string()))?;
        lock.lock()?;
        let format = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default()
            .to_lowercase();
        // Dedup: same BLAKE3 identity already indexed -> return the
        // existing book without re-extracting or re-embedding.
        if !force {
            let existing_book = self.store().book_by_hash(&hash)?;
            if let Some(existing_id) = existing_book {
                let (anchor_count, chunk_count, parent_count) = self.store().counts(existing_id)?;
                if chunk_count > 0 {
                    let store = self.store();
                    let mut book = store.get_book(existing_id)?;
                    if !background || !Path::new(&book.source_path).is_file() {
                        store.update_book_source(
                            existing_id,
                            &path.to_string_lossy(),
                            !background,
                        )?;
                        book = store.get_book(existing_id)?;
                    }
                    let concepts = store.book_concepts(existing_id)?.len();
                    drop(store);
                    if !background {
                        self.refresh_memory(existing_id)?;
                    }
                    return Ok(IngestReport {
                        book,
                        anchors: anchor_count as usize,
                        chunks: chunk_count as usize,
                        parents: parent_count as usize,
                        concepts,
                        warnings: vec![
                            "already indexed (BLAKE3 dedup); pass --force to reindex".to_string(),
                        ],
                        seconds: started.elapsed().as_secs_f64(),
                    });
                }
            }
        }
        let extractor = extractor_for(
            &path,
            self.cfg.pdfium_lib.clone(),
            Some(
                self.cfg
                    .paths
                    .state_dir
                    .join("pages")
                    .join("v2")
                    .join(digest.to_string()),
            ),
        )?;
        let mut extracted = extractor.extract(&path)?;
        let text_pages: std::collections::HashSet<_> = extracted
            .blocks
            .iter()
            .filter(|block| {
                !matches!(
                    block.kind,
                    crate::book_tutor::extract::BlockKind::FigureCaption
                )
            })
            .map(|block| block.ord)
            .collect();
        let unresolved_figures = extracted
            .blocks
            .iter()
            .filter(|block| {
                matches!(
                    block.kind,
                    crate::book_tutor::extract::BlockKind::FigureCaption
                )
            })
            .count();
        let missing = extracted
            .anchors
            .iter()
            .filter(|anchor| !text_pages.contains(&anchor.ord))
            .count();
        if missing > 0 || unresolved_figures > 0 {
            extracted.warnings.push(format!(
                "Partial extraction: {missing} of {} locations have no indexed text; {unresolved_figures} detected figure pages require review.",
                extracted.anchors.len(),
            ));
        }
        ensure!(
            !extracted.blocks.is_empty(),
            "no text extracted from {} (warnings: {:?})",
            path.display(),
            extracted.warnings
        );

        let raw_drafts = chunks::chunk_book(&extracted);
        let (drafts, child_positions, child_texts) = self.with_embedder(|embedder| {
            let mut drafts = Vec::new();
            let mut parent_map = std::collections::HashMap::new();
            let mut positions = Vec::new();
            let mut texts = Vec::new();
            for (index, mut draft) in raw_drafts.into_iter().enumerate() {
                if draft.is_parent {
                    parent_map.insert(index, drafts.len());
                    drafts.push(draft);
                    continue;
                }
                draft.parent_index = draft
                    .parent_index
                    .and_then(|index| parent_map.get(&index).copied());
                for range in embedder.document_ranges(&draft.heading_path, &draft.text)? {
                    let mut piece = draft.clone();
                    piece.text = draft.text[range.clone()].to_owned();
                    piece.char_start = draft.char_start + range.start;
                    piece.char_end = draft.char_start + range.end;
                    positions.push(drafts.len());
                    texts.push(embedder.document_input(&piece.heading_path, &piece.text));
                    drafts.push(piece);
                }
            }
            Ok((drafts, positions, texts))
        })?;
        ensure!(!drafts.is_empty(), "chunking produced no chunks");
        let derived_title = title
            .map(str::to_string)
            .or_else(|| extracted.title.clone())
            .unwrap_or_else(|| {
                path.file_stem()
                    .map(|s| s.to_string_lossy().to_string())
                    .unwrap_or_else(|| "Untitled".to_string())
                    .replace(['-', '_'], " ")
            });
        let derived_author = author
            .map(str::to_string)
            .or_else(|| extracted.author.clone())
            .unwrap_or_default();
        let book_id = {
            let store = self.store();
            store.upsert_book(
                &derived_title,
                &derived_author,
                &format,
                &path.to_string_lossy(),
                &hash,
                !background,
            )?
        };

        // Job ledger: resumable progress per pipeline stage. Embedding
        // runs in batches so a crash mid-ingest leaves an accurate
        // done/total checkpoint instead of an opaque failure.
        let job_id = {
            let store = self.store();
            let job = store.start_ingest_job(book_id, &hash, &format)?;
            store.update_ingest_job(job, "embedding", 0, child_texts.len() as i64)?;
            store.set_domain(book_id, &detect_domain(&extracted))?;
            job
        };
        let mut embeddings: Vec<Option<Vec<f32>>> = vec![None; drafts.len()];
        let batch_size = if background { 16 } else { 64 };
        for (batch_start, batch) in child_texts.chunks(batch_size).enumerate() {
            let vectors = match self.with_embedder(|embedder| embedder.embed(batch)) {
                Ok(vectors) => vectors,
                Err(error) => {
                    let _ =
                        self.store()
                            .finish_ingest_job(job_id, "failed", Some(&error.to_string()));
                    return Err(error);
                }
            };
            for (offset_in_batch, vector) in vectors.into_iter().enumerate() {
                let position = child_positions[batch_start * batch_size + offset_in_batch];
                embeddings[position] = Some(vector);
            }
            let done = ((batch_start + 1) * batch_size).min(child_texts.len()) as i64;
            emit(
                "embedding",
                serde_json::json!({"done": done, "total": child_texts.len()}),
            );
            if let Err(err) =
                self.store()
                    .update_ingest_job(job_id, "embedding", done, child_texts.len() as i64)
            {
                tracing::warn!("ingest job progress update failed: {err:#}");
            }
        }
        {
            let store = self.store();
            emit("indexing", serde_json::json!({}));
            let _ = store.update_ingest_job(
                job_id,
                "indexing",
                child_texts.len() as i64,
                child_texts.len() as i64,
            );
        }

        if models::blake3_file(&path)? != digest {
            let message = "book changed while it was being indexed";
            let _ = self
                .store()
                .finish_ingest_job(job_id, "failed", Some(message));
            anyhow::bail!("{message}");
        }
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
            let prior_cursor = store.get_book(book_id)?.current_ord;
            if !anchors.iter().any(|(ord, _)| *ord == prior_cursor)
                && let Some((first_ord, _)) = anchors.first()
            {
                store.set_cursor(book_id, *first_ord)?;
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
        {
            let _ = self.store().finish_ingest_job(job_id, "done", None);
        }
        if !background {
            self.refresh_memory(book_id)?;
        }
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

/// Heuristic domain routing: code density + programming vocabulary vs
/// narrative markers. Stored per book, overridable via `pref`.
pub fn detect_domain(book: &crate::book_tutor::extract::ExtractedBook) -> &'static str {
    let mut total_chars = 0usize;
    let mut code_chars = 0usize;
    let mut eng_hits = 0usize;
    let mut lit_hits = 0usize;
    const ENG: &[&str] = &[
        "function",
        "variable",
        "algorithm",
        "program",
        "data",
        "memory",
        "pointer",
        "array",
        "compiler",
        "interface",
        "server",
        "database",
        "error",
        "return",
    ];
    const LIT: &[&str] = &[
        "said",
        "whispered",
        "heart",
        "night",
        "door",
        "eyes",
        "hands",
        "watched",
        "suddenly",
        "silence",
        "shadow",
        "morning",
    ];
    for block in &book.blocks {
        total_chars += block.text.len();
        if matches!(block.kind, crate::book_tutor::extract::BlockKind::Code) {
            code_chars += block.text.len();
        }
        let lower = block.text.to_lowercase();
        for word in ENG {
            if lower.contains(word) {
                eng_hits += 1;
            }
        }
        for word in LIT {
            if lower.contains(word) {
                lit_hits += 1;
            }
        }
    }
    let code_ratio = if total_chars > 0 {
        code_chars as f64 / total_chars as f64
    } else {
        0.0
    };
    if code_ratio > 0.03 || eng_hits + 20 > lit_hits {
        "engineering"
    } else {
        "literature"
    }
}
