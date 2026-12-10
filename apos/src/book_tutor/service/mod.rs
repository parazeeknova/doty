//! Application composition: owns the store, lazily-built CPU model
//! sessions (embed / rerank / guard) and the tutor runtime, and runs
//! the ingest and ask pipelines. CPU sessions and the GPU runtime are
//! dropped after idle timeouts (the VRAM/RAM watchdog) and rebuilt on
//! next use; model files auto-download through the unified store.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use anyhow::{Result, anyhow, ensure};
use serde_json::{Value, json};

use crate::book_tutor::config::BookPaths;
use crate::book_tutor::extract::{BlockKind, extractor_for};
use crate::book_tutor::memory;
use crate::book_tutor::ml::embed::{Embedder, HashEmbedder, OrtEmbedder};
use crate::book_tutor::ml::guard::{ConstGuard, Guard, OrtGuard};
use crate::book_tutor::ml::rerank::{OrtReranker, OverlapReranker, Reranker};
use crate::book_tutor::models;
use crate::book_tutor::retrieve;
use crate::book_tutor::store::chunks;
use crate::book_tutor::store::{BookRow, ChunkRow, Store};
use crate::book_tutor::tutor::bkt::{BktParams, BktState};
use crate::book_tutor::tutor::prompt;
use crate::book_tutor::tutor::router::{Intent, Routing};
use crate::book_tutor::tutor::verify::{Citation, Hint};
use crate::book_tutor::tutor::{
    ExtractiveRuntime, GenRequest, LlamaServerRuntime, MistralRsRuntime, TutorRuntime,
};

#[derive(Clone, PartialEq)]
pub enum RuntimeChoice {
    Extractive,
    LlamaServer,
    MistralRs,
}

#[derive(Debug, Clone, PartialEq)]
pub enum EmbedderChoice {
    Ort,
    Hash,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ModelChoice {
    Ort,
    Fallback,
    Off,
}

#[derive(Debug, Clone)]
pub struct AppConfig {
    pub paths: BookPaths,
    pub runtime: RuntimeChoice,
    pub embedder: EmbedderChoice,
    pub reranker: ModelChoice,
    pub guard: ModelChoice,
    pub guard_threshold: f32,
    /// GPU tutor unload after this many idle seconds (0 = never).
    pub idle_unload_secs: u64,
    /// CPU ONNX sessions drop after this idle period.
    pub cpu_idle_secs: u64,
    pub pdfium_lib: Option<PathBuf>,
    pub llama_server_bin: Option<PathBuf>,
}

impl AppConfig {
    pub fn from_env(paths: BookPaths) -> Self {
        let env = |key: &str| std::env::var(key).ok();
        let runtime = match env("APOS_BOOK_RUNTIME").as_deref() {
            Some("extractive") => RuntimeChoice::Extractive,
            Some("mistralrs") => RuntimeChoice::MistralRs,
            _ => RuntimeChoice::LlamaServer,
        };
        let embedder = match env("APOS_BOOK_EMBEDDER").as_deref() {
            Some("hash") => EmbedderChoice::Hash,
            _ => EmbedderChoice::Ort,
        };
        let reranker = match env("APOS_BOOK_RERANKER").as_deref() {
            Some("overlap") => ModelChoice::Fallback,
            _ => ModelChoice::Ort,
        };
        let guard = match env("APOS_BOOK_GUARD").as_deref() {
            Some("off") => ModelChoice::Off,
            _ => ModelChoice::Ort,
        };
        let parse_u64 =
            |key: &str, default: u64| env(key).and_then(|v| v.parse().ok()).unwrap_or(default);
        Self {
            paths,
            runtime,
            embedder,
            reranker,
            guard,
            guard_threshold: env("APOS_BOOK_GUARD_THRESHOLD")
                .and_then(|v| v.parse().ok())
                .unwrap_or(0.55),
            idle_unload_secs: parse_u64("APOS_BOOK_IDLE_UNLOAD_SECS", 300),
            cpu_idle_secs: parse_u64("APOS_BOOK_CPU_IDLE_SECS", 600),
            pdfium_lib: std::env::var_os("APOS_BOOK_PDFIUM_LIB").map(PathBuf::from),
            llama_server_bin: std::env::var_os("APOS_BOOK_LLAMA_SERVER").map(PathBuf::from),
        }
    }

    pub fn test_config(paths: BookPaths) -> Self {
        Self {
            paths,
            runtime: RuntimeChoice::Extractive,
            embedder: EmbedderChoice::Hash,
            reranker: ModelChoice::Fallback,
            guard: ModelChoice::Off,
            guard_threshold: 0.55,
            idle_unload_secs: 0,
            cpu_idle_secs: 0,
            pdfium_lib: None,
            llama_server_bin: None,
        }
    }
}

struct TutorSlot {
    runtime: Box<dyn TutorRuntime>,
    last_used: Instant,
}

pub struct App {
    cfg: AppConfig,
    store: Mutex<Store>,
    embedder: Mutex<Option<Box<dyn Embedder>>>,
    reranker: Mutex<Option<Box<dyn Reranker>>>,
    guard: Mutex<Option<Box<dyn Guard>>>,
    tutor: Mutex<TutorSlot>,
    cpu_last_used: Mutex<Instant>,
}

pub struct IngestReport {
    pub book: BookRow,
    pub anchors: usize,
    pub chunks: usize,
    pub parents: usize,
    pub concepts: usize,
    pub warnings: Vec<String>,
    pub seconds: f64,
}

pub struct AskResult {
    pub session_id: i64,
    pub hint: Hint,
    pub rendered: String,
    pub level: u8,
    pub intent: String,
    pub source: String,
    pub rejected: Option<Vec<String>>,
    pub cursor_label: String,
}

impl App {
    pub fn from_config(cfg: AppConfig) -> Result<Self> {
        cfg.paths.ensure_dirs()?;
        let store = Store::open(&cfg.paths.db_path())?;
        let runtime: Box<dyn TutorRuntime> = match cfg.runtime {
            RuntimeChoice::Extractive => Box::new(ExtractiveRuntime),
            RuntimeChoice::MistralRs => Box::new(MistralRsRuntime),
            RuntimeChoice::LlamaServer => Box::new(LlamaServerRuntime::new(
                cfg.paths.models_dir.clone(),
                cfg.llama_server_bin
                    .clone()
                    .unwrap_or_else(|| PathBuf::from("llama-server")),
            )),
        };
        Ok(Self {
            cfg,
            store: Mutex::new(store),
            embedder: Mutex::new(None),
            reranker: Mutex::new(None),
            guard: Mutex::new(None),
            tutor: Mutex::new(TutorSlot {
                runtime,
                last_used: Instant::now(),
            }),
            cpu_last_used: Mutex::new(Instant::now()),
        })
    }

    pub fn config(&self) -> &AppConfig {
        &self.cfg
    }

    pub fn paths(&self) -> &BookPaths {
        &self.cfg.paths
    }

    fn touch_cpu(&self) {
        *self.cpu_last_used.lock().unwrap() = Instant::now();
    }

    /// Drop idle GPU tutor and CPU sessions (watchdog). Safe to call
    /// from any request path; unload is a lock + kill/Destroy.
    pub fn maybe_unload_idle(&self) {
        let now = Instant::now();
        if self.cfg.idle_unload_secs > 0 {
            let mut slot = self.tutor.lock().unwrap();
            if now.duration_since(slot.last_used) > Duration::from_secs(self.cfg.idle_unload_secs) {
                slot.runtime.unload();
                slot.last_used = now;
            }
        }
        if self.cfg.cpu_idle_secs > 0
            && now.duration_since(*self.cpu_last_used.lock().unwrap())
                > Duration::from_secs(self.cfg.cpu_idle_secs)
        {
            *self.embedder.lock().unwrap() = None;
            *self.reranker.lock().unwrap() = None;
            *self.guard.lock().unwrap() = None;
        }
    }

    fn with_embedder<R>(&self, f: impl FnOnce(&mut dyn Embedder) -> Result<R>) -> Result<R> {
        self.touch_cpu();
        let mut slot = self.embedder.lock().unwrap();
        if slot.is_none() {
            let created: Box<dyn Embedder> = match self.cfg.embedder {
                EmbedderChoice::Hash => Box::new(HashEmbedder::default()),
                EmbedderChoice::Ort => Box::new(OrtEmbedder::load(&self.cfg.paths.models_dir)?),
            };
            *slot = Some(created);
        }
        f(slot.as_mut().unwrap().as_mut())
    }

    fn with_reranker<R>(&self, f: impl FnOnce(&mut dyn Reranker) -> Result<R>) -> Result<R> {
        self.touch_cpu();
        let mut slot = self.reranker.lock().unwrap();
        if slot.is_none() {
            let created: Box<dyn Reranker> = match self.cfg.reranker {
                ModelChoice::Ort => Box::new(OrtReranker::load(&self.cfg.paths.models_dir)?),
                _ => Box::new(OverlapReranker),
            };
            *slot = Some(created);
        }
        f(slot.as_mut().unwrap().as_mut())
    }

    fn with_guard<R>(&self, f: impl FnOnce(&mut dyn Guard) -> Result<R>) -> Result<R> {
        self.touch_cpu();
        let mut slot = self.guard.lock().unwrap();
        if slot.is_none() {
            let created: Box<dyn Guard> = match self.cfg.guard {
                ModelChoice::Ort => Box::new(OrtGuard::load(&self.cfg.paths.models_dir)?),
                // explicit opt-out: support is always 1.0 and verification
                // still enforces the deterministic gates (quote, label,
                // window). Recorded as a preference at startup by CLI.
                _ => Box::new(ConstGuard(1.0)),
            };
            *slot = Some(created);
        }
        f(slot.as_mut().unwrap().as_mut())
    }

    fn store(&self) -> std::sync::MutexGuard<'_, Store> {
        self.store.lock().unwrap()
    }

    pub fn refresh_memory(&self, book_id: i64) -> Result<()> {
        let store = self.store();
        let book = store.get_book(book_id)?;
        memory::write_master_memory(&store, &book, &self.cfg.paths.master_memory_path())?;
        Ok(())
    }

    // ---- ingest -------------------------------------------------------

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
            self.build_concepts(&store, book_id, &extracted)?
        };
        {
            let store = self.store();
            if let Some((first_ord, _)) = anchors.first() {
                let _ = store.set_cursor(book_id, *first_ord);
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

    pub fn search(&self, book_id: i64, query: &str, top_k: usize) -> Result<Vec<ChunkRow>> {
        self.maybe_unload_idle();
        let store = self.store();
        self.with_embedder(|embedder| {
            self.with_reranker(|reranker| {
                retrieve::hybrid_search(&store, embedder, reranker, book_id, query, top_k)
            })
        })
    }

    pub fn ask(
        &self,
        book_id: i64,
        session_id: Option<i64>,
        question: &str,
        level_override: Option<u8>,
        runtime_override: Option<&str>,
    ) -> Result<AskResult> {
        self.maybe_unload_idle();
        ensure!(!question.trim().is_empty(), "question is empty");

        // Phase 1: resolve book/session/routing under the store lock.
        struct Phase1 {
            session_id: i64,
            cursor_ord: u64,
            cursor_label: String,
            routing: Routing,
            spoiler: bool,
            prefs: Vec<(String, String)>,
            recent: Vec<(String, String)>,
            stored_level: Option<u8>,
            book_title: String,
        }
        let phase1 = {
            let store = self.store();
            let book = store.get_book(book_id)?;
            let session_id = match session_id {
                Some(id) => id,
                None => {
                    let title: String = question.chars().take(60).collect();
                    store.new_session(book_id, &title)?
                }
            };
            ensure!(
                store
                    .list_sessions(book_id)?
                    .iter()
                    .any(|(id, _, _)| *id == session_id)
                    || session_id == 0,
                "session {session_id} does not belong to book {book_id}"
            );
            let concepts = store.all_concept_names()?;
            let mut routing = crate::book_tutor::tutor::router::route(question, &concepts);
            let mut spoiler = false;
            if let Some(page_ref) = routing.page_ref.clone() {
                if let Some(ord) = store.resolve_anchor(book_id, &page_ref)? {
                    if ord > book.current_ord {
                        spoiler = true;
                    }
                }
            }
            if spoiler {
                routing.intent = Intent::SpoilerRisk;
            }
            let cursor_label = store
                .anchors(book_id)?
                .into_iter()
                .find(|(ord, _)| *ord == book.current_ord)
                .map(|(_, label)| label)
                .unwrap_or_else(|| book.current_ord.to_string());
            let prefs_map = store.prefs()?;
            let mut prefs: Vec<(String, String)> = prefs_map.into_iter().collect();
            prefs.sort();
            let concept_key = routing.concept_ids.first().copied().unwrap_or(0);
            let stored_level = store.get_hint_level(session_id, concept_key)?;
            Phase1 {
                session_id,
                cursor_ord: book.current_ord,
                cursor_label,
                routing,
                spoiler,
                prefs,
                recent: store.recent_messages(session_id, 4)?,
                stored_level,
                book_title: book.title,
            }
        };

        let level = level_override
            .unwrap_or_else(|| {
                phase1.stored_level.unwrap_or(match phase1.routing.intent {
                    Intent::ImplementationHint => 2,
                    Intent::Summary => 2,
                    _ => 1,
                })
            })
            .min(5);

        // Phase 2: retrieval + partition (embedder/reranker/store locks).
        let (readable, signposts) = {
            let store = self.store();
            let partitioned = self.with_embedder(|embedder| {
                self.with_reranker(|reranker| {
                    let hits =
                        retrieve::hybrid_search(&store, embedder, reranker, book_id, question, 5)?;
                    retrieve::partition(&store, book_id, phase1.cursor_ord, hits)
                })
            })?;
            (partitioned.readable, partitioned.horizon_signposts)
        };

        let signpost = signposts.first().cloned();
        let concept_names = phase1.routing.concept_names.clone();

        if readable.is_empty() {
            // Nothing readable matches: signpost-only answer, no model call.
            let hint = prompt::build_extractive_hint(0, &[], signpost.clone(), concept_names);
            let rendered = crate::book_tutor::tutor::verify::render_hint(&hint);
            self.persist_turn(
                phase1.session_id,
                book_id,
                question,
                &hint,
                &rendered,
                0,
                "extractive",
                &phase1.routing,
                None,
                phase1.spoiler,
            )?;
            return Ok(AskResult {
                session_id: phase1.session_id,
                hint,
                rendered,
                level: 0,
                intent: format!("{:?}", phase1.routing.intent),
                source: "extractive (signpost only)".to_string(),
                rejected: None,
                cursor_label: phase1.cursor_label,
            });
        }

        // Phase 3: prompt + generation + verification.
        let concepts_for_prompt = {
            let store = self.store();
            let mut rows = store.book_concepts(book_id)?;
            rows.retain(|c| {
                phase1.routing.concept_names.contains(&c.name)
                    || c.introduced_ord <= phase1.cursor_ord
            });
            rows.truncate(8);
            rows
        };
        let fallback = prompt::build_extractive_hint(
            level,
            &readable,
            signpost.clone(),
            concept_names.clone(),
        );
        let fallback_json = serde_json::to_string(&fallback)?;
        let (system, user) = prompt::build_prompts(&prompt::PromptContext {
            book_title: &phase1.book_title,
            cursor_label: &phase1.cursor_label,
            level,
            question,
            readable: &readable,
            signposts: &signposts,
            concepts: &concepts_for_prompt,
            preferences: &phase1.prefs,
            recent_turns: &phase1.recent,
        });

        enum Generated {
            Text(String),
            ExtractiveOnly,
        }
        let generated = match runtime_override {
            Some("extractive") => Generated::ExtractiveOnly,
            _ => {
                let mut slot = self.tutor.lock().unwrap();
                let req = GenRequest {
                    system: system.clone(),
                    user: user.clone(),
                    json_schema: prompt::hint_schema(),
                    fallback_json: fallback_json.clone(),
                };
                let result = slot.runtime.generate(&req);
                slot.last_used = Instant::now();
                match result {
                    Ok(text) => Generated::Text(text),
                    Err(_) => Generated::ExtractiveOnly,
                }
            }
        };

        let (mut hint, source, mut rejected): (Hint, String, Option<Vec<String>>) = match generated
        {
            Generated::ExtractiveOnly => (fallback.clone(), "extractive".to_string(), None),
            Generated::Text(text) => {
                // extractive runtime returns the fallback JSON verbatim
                let is_fallback = text.trim() == fallback_json.trim();
                match crate::book_tutor::tutor::verify::parse_hint(&text) {
                    Ok(mut parsed) => {
                        parsed.level_used = level;
                        let readable_map: HashMap<i64, &ChunkRow> =
                            readable.iter().map(|c| (c.id, c)).collect();
                        let filtered = self.with_guard(|guard| {
                            Ok(crate::book_tutor::tutor::verify::filter_verified_steps(
                                &parsed,
                                &readable_map,
                                guard,
                                self.cfg.guard_threshold,
                            ))
                        });
                        match filtered {
                            // keep individually verified steps; rejected
                            // steps are dropped and recorded, never shown
                            Ok((accepted, reasons)) if !accepted.is_empty() => {
                                parsed.steps = accepted;
                                (
                                    parsed,
                                    if is_fallback {
                                        "extractive".to_string()
                                    } else {
                                        "llm".to_string()
                                    },
                                    if reasons.is_empty() {
                                        None
                                    } else {
                                        Some(reasons)
                                    },
                                )
                            }
                            Ok((_, reasons)) => (
                                fallback.clone(),
                                "extractive-fallback".to_string(),
                                Some(reasons),
                            ),
                            Err(err) => (
                                fallback.clone(),
                                "extractive-fallback".to_string(),
                                Some(vec![format!("guard unavailable: {err}")]),
                            ),
                        }
                    }
                    Err(err) => {
                        eprintln!(
                            "apos-book: unparseable tutor output ({err}); raw head: {}",
                            text.chars()
                                .take(400)
                                .collect::<String>()
                                .replace('\n', " ")
                        );
                        (
                            fallback.clone(),
                            "extractive-fallback".to_string(),
                            Some(vec![format!("unparseable tutor output: {err}")]),
                        )
                    }
                }
            }
        };
        hint.level_used = level;
        let rendered = crate::book_tutor::tutor::verify::render_hint(&hint);
        if source == "extractive-fallback" {
            rejected.get_or_insert_with(Vec::new);
        }
        self.persist_turn(
            phase1.session_id,
            book_id,
            question,
            &hint,
            &rendered,
            level,
            &source,
            &phase1.routing,
            rejected.clone(),
            phase1.spoiler,
        )?;

        Ok(AskResult {
            session_id: phase1.session_id,
            hint: hint.clone(),
            rendered,
            level,
            intent: format!("{:?}", phase1.routing.intent),
            source,
            rejected,
            cursor_label: phase1.cursor_label,
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn persist_turn(
        &self,
        session_id: i64,
        book_id: i64,
        question: &str,
        hint: &Hint,
        rendered: &str,
        level: u8,
        source: &str,
        routing: &Routing,
        rejected: Option<Vec<String>>,
        spoiler: bool,
    ) -> Result<()> {
        let store = self.store();
        store.add_message(session_id, "user", question, "[]", None)?;
        let citations_json = serde_json::to_string(
            &hint
                .steps
                .iter()
                .flat_map(|s| s.citations.clone())
                .collect::<Vec<Citation>>(),
        )?;
        store.add_message(
            session_id,
            "assistant",
            rendered,
            &citations_json,
            Some(level as i64),
        )?;
        let concept_key = routing.concept_ids.first().copied().unwrap_or(0);
        store.set_hint_level(session_id, concept_key, level)?;
        if let Some(reasons) = &rejected {
            store.record_event(
                "hint.rejected",
                Some(book_id),
                routing.concept_ids.first().copied(),
                &json!({"reasons": reasons, "level": level}).to_string(),
            )?;
        }
        store.record_event(
            "hint.given",
            Some(book_id),
            routing.concept_ids.first().copied(),
            &json!({
                "level": level, "intent": format!("{:?}", routing.intent),
                "source": source, "spoiler_risk": spoiler,
                "concepts": routing.concept_names,
            })
            .to_string(),
        )?;
        drop(store);
        self.refresh_memory(book_id)
    }

    // ---- cursor / memory / mastery -------------------------------------

    pub fn set_cursor_by_label(&self, book_id: i64, label: &str) -> Result<String> {
        let ord = {
            let store = self.store();
            match store.resolve_anchor(book_id, label)? {
                Some(ord) => ord,
                None => {
                    return Err(anyhow!(
                        "no anchor labelled '{label}' in book {book_id} (try `apos-book book {book_id}` for the anchor list)"
                    ));
                }
            }
        };
        self.set_cursor_ord(book_id, ord)
    }

    pub fn set_cursor_ord(&self, book_id: i64, ord: u64) -> Result<String> {
        let label = {
            let store = self.store();
            store.set_cursor(book_id, ord)?
        };
        {
            let store = self.store();
            store.record_event(
                "cursor.moved",
                Some(book_id),
                None,
                &json!({"ord": ord, "label": label}).to_string(),
            )?;
        }
        self.refresh_memory(book_id)?;
        Ok(label)
    }

    pub fn cursor(&self, book_id: i64) -> Result<(u64, String)> {
        let store = self.store();
        let book = store.get_book(book_id)?;
        let label = store
            .anchors(book_id)?
            .into_iter()
            .find(|(ord, _)| *ord == book.current_ord)
            .map(|(_, label)| label)
            .unwrap_or_else(|| book.current_ord.to_string());
        Ok((book.current_ord, label))
    }

    pub fn assess(
        &self,
        concept_name: &str,
        correct: bool,
        book_id: Option<i64>,
    ) -> Result<(f64, String)> {
        let params = BktParams::default();
        let (p_known, status) = {
            let store = self.store();
            let concept_id = store.ensure_concept(concept_name)?;
            if let Some(book_id) = book_id {
                let _ = store.link_book_concept(book_id, concept_id, 0, "");
            }
            let (stored_p, observations) = store.get_bkt(concept_id)?;
            let mut state = BktState::from_stored(stored_p, observations, &params);
            state.observe(correct, &params);
            store.set_bkt(concept_id, state.p_known, state.observations)?;
            store.record_event(
                "mastery.assess",
                book_id,
                Some(concept_id),
                &json!({"concept": concept_name, "correct": correct, "p_known": state.p_known})
                    .to_string(),
            )?;
            (state.p_known, state.status().to_string())
        };
        if let Some(book_id) = book_id {
            self.refresh_memory(book_id)?;
        }
        Ok((p_known, status))
    }

    pub fn set_pref(&self, key: &str, value: &str) -> Result<()> {
        {
            let store = self.store();
            store.set_pref(key, value, "explicit")?;
            store.record_event(
                "preference.set",
                None,
                None,
                &json!({"key": key, "value": value}).to_string(),
            )?;
        }
        if let Ok(books) = self.store().list_books() {
            if let Some(first) = books.first() {
                self.refresh_memory(first.id)?;
            }
        }
        Ok(())
    }

    pub fn prefs(&self) -> Result<HashMap<String, String>> {
        self.store().prefs()
    }

    // ---- status ---------------------------------------------------------

    pub fn models_status(&self) -> Vec<models::ModelStatus> {
        models::status(&self.cfg.paths.models_dir)
    }

    pub fn download_models(&self, stage: &str) -> Result<()> {
        models::install_all(&self.cfg.paths.models_dir, stage)
    }

    pub fn gpu_status(&self) -> Value {
        self.maybe_unload_idle();
        let tutor_status = {
            let slot = self.tutor.lock().unwrap();
            format!("{}: {}", slot.runtime.name(), slot.runtime.status())
        };
        let nvidia = std::process::Command::new("nvidia-smi")
            .args([
                "--query-gpu=name,memory.used,memory.total",
                "--format=csv,noheader,nounits",
            ])
            .output()
            .ok()
            .and_then(|out| String::from_utf8(out.stdout).ok())
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        json!({
            "runtime": format!("{:?}", self.cfg.runtime),
            "tutor": tutor_status,
            "nvidia": nvidia,
            "models_dir": self.cfg.paths.models_dir.to_string_lossy(),
        })
    }

    pub fn book(&self, book_id: i64) -> Result<BookRow> {
        self.store().get_book(book_id)
    }

    pub fn books(&self) -> Result<Vec<BookRow>> {
        self.store().list_books()
    }

    pub fn anchors(&self, book_id: i64) -> Result<Vec<(u64, String)>> {
        self.store().anchors(book_id)
    }

    pub fn concepts(&self, book_id: i64) -> Result<Vec<crate::book_tutor::store::ConceptRow>> {
        self.store().book_concepts(book_id)
    }

    pub fn sessions(&self, book_id: i64) -> Result<Vec<(i64, String, String)>> {
        self.store().list_sessions(book_id)
    }

    pub fn new_session(&self, book_id: i64, title: &str) -> Result<i64> {
        self.store().new_session(book_id, title)
    }

    pub fn session_messages(&self, session_id: i64) -> Result<Vec<(String, String, Option<i64>)>> {
        self.store().session_messages(session_id)
    }
}

impl std::fmt::Debug for RuntimeChoice {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RuntimeChoice::Extractive => write!(f, "extractive"),
            RuntimeChoice::LlamaServer => write!(f, "llama-server"),
            RuntimeChoice::MistralRs => write!(f, "mistralrs"),
        }
    }
}
