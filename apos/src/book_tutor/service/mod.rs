//! Application composition: owns the store, lazily-built CPU model
//! sessions (embed / rerank / guard) and the tutor runtime, and runs
//! the ingest and ask pipelines. CPU sessions and the GPU runtime are
//! dropped after idle timeouts (the VRAM/RAM watchdog) and rebuilt on
//! next use; model files auto-download through the unified store.

pub type ProgressFn<'a> = &'a (dyn Fn(&str, serde_json::Value) + Send + Sync);

pub mod ask;
pub mod bench;
pub mod ingest;

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use anyhow::{Result, anyhow};
use serde_json::{Value, json};

use crate::book_tutor::config::BookPaths;
use crate::book_tutor::memory;
use crate::book_tutor::ml::embed::{Embedder, HashEmbedder, OrtEmbedder};
use crate::book_tutor::ml::guard::{ConstGuard, Guard, OrtGuard};
use crate::book_tutor::ml::rerank::{OrtReranker, OverlapReranker, Reranker};
use crate::book_tutor::models;
use crate::book_tutor::retrieve;
use crate::book_tutor::store::{BookRow, ChunkRow, Store, VectorEntry};
use crate::book_tutor::tutor::bkt::{BktParams, BktState};
use crate::book_tutor::tutor::verify::Hint;
use crate::book_tutor::tutor::{
    ExtractiveRuntime, LlamaServerRuntime, MistralRsRuntime, TutorRuntime,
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
    pub llama_cuda: bool,
    /// Run the 0.8B post-turn memory classifier after each ask (daemon).
    pub post_turn_llm: bool,
}

impl AppConfig {
    pub fn from_env(paths: BookPaths) -> Self {
        let env = |key: &str| std::env::var(key).ok();
        // Declarative config file (Nix-generated in /etc) supplies
        // defaults; environment variables override it for ad-hoc runs.
        let file_cfg = load_file_config();
        let runtime_name = env("APOS_BOOK_RUNTIME").or_else(|| {
            file_cfg
                .get("runtime")
                .and_then(serde_json::Value::as_str)
                .map(str::to_string)
        });
        let runtime = match runtime_name.as_deref() {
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
            idle_unload_secs: env("APOS_BOOK_IDLE_UNLOAD_SECS")
                .and_then(|v| v.parse().ok())
                .or_else(|| {
                    file_cfg
                        .get("idleUnloadSecs")
                        .and_then(serde_json::Value::as_u64)
                })
                .unwrap_or(300),
            cpu_idle_secs: parse_u64("APOS_BOOK_CPU_IDLE_SECS", 240),
            pdfium_lib: std::env::var_os("APOS_BOOK_PDFIUM_LIB").map(PathBuf::from),
            llama_server_bin: std::env::var_os("APOS_BOOK_LLAMA_SERVER").map(PathBuf::from),
            llama_cuda: env("APOS_BOOK_LLAMA_CUDA")
                .map(|value| value != "0")
                .or_else(|| file_cfg.get("llamaCuda").and_then(Value::as_bool))
                .unwrap_or(true),
            post_turn_llm: env("APOS_BOOK_POST_TURN_LLM").is_some_and(|v| v == "1")
                || file_cfg
                    .get("postTurnLlm")
                    .and_then(serde_json::Value::as_bool)
                    .unwrap_or(false),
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
            llama_cuda: false,
            post_turn_llm: false,
        }
    }
}

struct TutorSlot {
    runtime: Box<dyn TutorRuntime>,
    last_used: Instant,
}

pub(crate) struct GpuWork<'a> {
    app: &'a App,
    lease: MutexGuard<'a, Option<crate::gpu::Lease>>,
    request: Option<crate::gpu::Lease>,
}

impl Drop for GpuWork<'_> {
    fn drop(&mut self) {
        self.request.take();
        self.app.yield_gpu(&mut self.lease);
    }
}

pub struct App {
    cfg: AppConfig,
    store: Mutex<Store>,
    embedder: Mutex<Option<Box<dyn Embedder>>>,
    reranker: Mutex<Option<Box<dyn Reranker>>>,
    guard: Mutex<Option<Box<dyn Guard>>>,
    tutor: Mutex<TutorSlot>,
    router_runtime: Mutex<Option<crate::book_tutor::tutor::LlamaServerRuntime>>,
    vision_runtime: Mutex<Option<crate::book_tutor::tutor::MistralVisionRuntime>>,
    vectors_cache: Mutex<HashMap<i64, (i64, Arc<Vec<VectorEntry>>)>>,
    epub_reader: Mutex<Option<crate::book_tutor::extract::epub::Reader>>,
    gpu_lock: Mutex<Option<crate::gpu::Lease>>,
    gpu: crate::gpu::Coordinator,
    gpu_state: Mutex<String>,
    started_at: Instant,
    cpu_last_used: Mutex<Instant>,
}

#[derive(serde::Serialize)]
pub struct IngestReport {
    pub book: BookRow,
    pub anchors: usize,
    pub chunks: usize,
    pub parents: usize,
    pub concepts: usize,
    pub warnings: Vec<String>,
    pub seconds: f64,
}

#[derive(serde::Serialize)]
pub struct AskResult {
    pub session_id: i64,
    pub hint: Hint,
    pub rendered: String,
    pub level: u8,
    pub intent: String,
    pub source: String,
    pub rejected: Option<Vec<String>>,
    pub cursor_label: String,
    /// Best reranker score among readable hits (abstention signal).
    pub confidence: Option<f32>,
    /// True when confidence was too low to trust generation and the
    /// extractive path was forced.
    pub abstained: bool,
}

impl App {
    pub fn from_config(cfg: AppConfig) -> Result<Self> {
        cfg.paths.ensure_dirs()?;
        let store = Store::open(&cfg.paths.db_path())?;
        let runtime: Box<dyn TutorRuntime> = match cfg.runtime {
            RuntimeChoice::Extractive => Box::new(ExtractiveRuntime),
            RuntimeChoice::MistralRs => {
                Box::new(MistralRsRuntime::new(cfg.paths.models_dir.clone()))
            }
            RuntimeChoice::LlamaServer => Box::new(
                LlamaServerRuntime::new(
                    cfg.paths.models_dir.clone(),
                    cfg.llama_server_bin
                        .clone()
                        .unwrap_or_else(|| PathBuf::from("llama-server")),
                )
                .with_gpu(cfg.llama_cuda),
            ),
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
            vectors_cache: Mutex::new(HashMap::new()),
            epub_reader: Mutex::new(None),
            gpu_lock: Mutex::new(None),
            gpu: crate::gpu::Coordinator::for_current_user(),
            gpu_state: Mutex::new("cold".to_string()),
            started_at: Instant::now(),
            router_runtime: Mutex::new(None),
            vision_runtime: Mutex::new(None),
            cpu_last_used: Mutex::new(Instant::now()),
        })
    }

    pub fn config(&self) -> &AppConfig {
        &self.cfg
    }

    pub fn paths(&self) -> &BookPaths {
        &self.cfg.paths
    }

    pub fn set_gpu_state(&self, state: &str) {
        *self.gpu_state.lock().unwrap_or_else(|e| e.into_inner()) = state.to_string();
    }

    pub fn gpu_state(&self) -> String {
        self.gpu_state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    pub(crate) fn lock_gpu(&self) -> Result<GpuWork<'_>> {
        self.lock_gpu_for(self.tutor_uses_gpu())
    }

    fn tutor_uses_gpu(&self) -> bool {
        match self.cfg.runtime {
            RuntimeChoice::LlamaServer => self.cfg.llama_cuda,
            RuntimeChoice::MistralRs => cfg!(feature = "book-tutor-mistralrs-cuda"),
            RuntimeChoice::Extractive => false,
        }
    }

    fn lock_gpu_for(&self, uses_gpu: bool) -> Result<GpuWork<'_>> {
        let request = uses_gpu.then(|| self.gpu.request_tutor()).transpose()?;
        let mut lease = self.gpu_lock.lock().unwrap_or_else(|e| e.into_inner());
        if uses_gpu && lease.is_none() {
            let acquired = self.gpu.acquire_for_tutor()?;
            self.tutor
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .runtime
                .retain_gpu_lease(&acquired)?;
            *lease = Some(acquired);
        }
        Ok(GpuWork {
            app: self,
            lease,
            request,
        })
    }

    fn yield_gpu(&self, lease: &mut Option<crate::gpu::Lease>) {
        if lease.is_none() {
            return;
        }
        let tutor_waiting = self.gpu.another_tutor_needs_device().unwrap_or(false);
        let stash_waiting = self.gpu.stash_requested().unwrap_or(false)
            && !self.gpu.tutor_requested().unwrap_or(true);
        if tutor_waiting || stash_waiting {
            let slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
            slot.runtime.unload();
            *lease = None;
            self.set_gpu_state("cold");
            let waiting_for = if tutor_waiting {
                "Book Tutor"
            } else {
                "Wallpaper Stash"
            };
            tracing::info!(waiting_for, "released the idle GPU lease");
        }
    }

    pub(crate) fn yield_idle_gpu(&self) {
        if let Ok(mut lease) = self.gpu_lock.try_lock() {
            self.yield_gpu(&mut lease);
        }
    }

    /// Pre-load the tutor model (widget focus). Serialized with ask
    /// generation + concept extraction via the GPU slot lock.
    pub fn warm(&self) -> Result<String> {
        let _gpu = self.lock_gpu()?;
        self.set_gpu_state("warming");
        let result = {
            let mut slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
            let warmed = slot.runtime.warm();
            slot.last_used = Instant::now();
            warmed
        };
        match result {
            Ok(()) => {
                self.set_gpu_state("active");
                Ok(self.gpu_state())
            }
            Err(err) => {
                self.set_gpu_state("cold");
                Err(err)
            }
        }
    }

    pub fn daemon_status(&self) -> Value {
        let mut status = self.gpu_status();
        status["state"] = json!(self.gpu_state());
        status["uptime_secs"] = json!(self.started_at.elapsed().as_secs());
        status["socket"] = json!(self.cfg.paths.socket_path().to_string_lossy());
        status["socket_alias"] = json!(self.cfg.paths.socket_alias_path().to_string_lossy());
        status
    }

    fn touch_cpu(&self) {
        *self.cpu_last_used.lock().unwrap_or_else(|e| e.into_inner()) = Instant::now();
    }

    /// Drop idle GPU tutor and CPU sessions (watchdog). Safe to call
    /// from any request path; unload is a lock + kill/Destroy.
    pub fn maybe_unload_idle(&self) {
        let now = Instant::now();
        if self.cfg.idle_unload_secs > 0
            && let Ok(mut lease) = self.gpu_lock.try_lock()
        {
            let mut slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
            if slot.last_used.elapsed() > Duration::from_secs(self.cfg.idle_unload_secs) {
                let was_loaded = slot.runtime.status() != "stopped";
                slot.runtime.unload();
                *lease = None;
                slot.last_used = now;
                if was_loaded {
                    self.set_gpu_state("cold");
                    tracing::info!("gpu tutor unloaded after idle timeout (VRAM returned)");
                }
            }
        }
        if self.cfg.cpu_idle_secs > 0
            && now.saturating_duration_since(
                *self.cpu_last_used.lock().unwrap_or_else(|e| e.into_inner()),
            ) > Duration::from_secs(self.cfg.cpu_idle_secs)
        {
            *self.embedder.lock().unwrap_or_else(|e| e.into_inner()) = None;
            *self.reranker.lock().unwrap_or_else(|e| e.into_inner()) = None;
            *self.guard.lock().unwrap_or_else(|e| e.into_inner()) = None;
            if let Ok(mut router) = self.router_runtime.try_lock() {
                *router = None;
            }
        }
    }

    fn with_embedder<R>(&self, f: impl FnOnce(&mut dyn Embedder) -> Result<R>) -> Result<R> {
        self.touch_cpu();
        let mut slot = self.embedder.lock().unwrap_or_else(|e| e.into_inner());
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
        let mut slot = self.reranker.lock().unwrap_or_else(|e| e.into_inner());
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
        let mut slot = self.guard.lock().unwrap_or_else(|e| e.into_inner());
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
        self.store.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn refresh_memory(&self, book_id: i64) -> Result<()> {
        let store = self.store();
        let book = store.get_book(book_id)?;
        memory::write_master_memory(&store, &book, &self.cfg.paths.master_memory_path())?;
        Ok(())
    }

    // ---- ingest -------------------------------------------------------

    /// Dequantized child vectors for a book, cached across queries and
    /// invalidated on ingest. Falls back to a DB projection query.
    pub fn cached_vectors(&self, book_id: i64) -> Result<Arc<Vec<VectorEntry>>> {
        let store = self.store();
        let generation = store.embedding_generation(book_id)?;
        let mut cache = self.vectors_cache.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((cached_generation, vectors)) = cache.get(&book_id)
            && *cached_generation == generation
        {
            return Ok(vectors.clone());
        }
        let arc = Arc::new(store.child_vectors(book_id)?);
        cache.insert(book_id, (generation, arc.clone()));
        Ok(arc)
    }

    pub fn invalidate_vectors(&self, book_id: i64) {
        self.vectors_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&book_id);
    }

    pub fn search(&self, book_id: i64, query: &str, top_k: usize) -> Result<Vec<ChunkRow>> {
        self.maybe_unload_idle();
        let vectors = self.cached_vectors(book_id)?;
        let store = self.store();
        self.with_embedder(|embedder| {
            self.with_reranker(|reranker| {
                let scored = retrieve::hybrid_search_scored(
                    &store,
                    embedder,
                    reranker,
                    book_id,
                    query,
                    top_k,
                    Some(&vectors),
                    None,
                )?;
                Ok(scored.into_iter().map(|(c, _)| c).collect())
            })
        })
    }

    pub fn search_scored(
        &self,
        book_id: i64,
        query: &str,
        top_k: usize,
    ) -> Result<Vec<(ChunkRow, f32)>> {
        self.maybe_unload_idle();
        let vectors = self.cached_vectors(book_id)?;
        let store = self.store();
        self.with_embedder(|embedder| {
            self.with_reranker(|reranker| {
                retrieve::hybrid_search_scored(
                    &store,
                    embedder,
                    reranker,
                    book_id,
                    query,
                    top_k,
                    Some(&vectors),
                    None,
                )
            })
        })
    }
    pub fn extract_concepts(&self, book_id: i64) -> Result<usize> {
        let _gpu = self.lock_gpu()?;
        self.set_gpu_state("ingesting");
        let result = {
            let mut slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
            let result = self.extract_concepts_with(book_id, &*slot.runtime);
            slot.last_used = Instant::now();
            result
        };
        self.set_gpu_state("cold");
        result
    }

    /// Calibrate printed-page -> PDF-ordinal offset from one known
    /// pair (e.g. printed p.102 is PDF ordinal 114 -> offset +12).
    pub fn calibrate(&self, book_id: i64, printed: i64, ord: u64) -> Result<i64> {
        let offset = ord as i64 - printed;
        {
            let store = self.store();
            store.set_offset(book_id, offset)?;
            store.record_event(
                "book.calibrated",
                Some(book_id),
                None,
                &json!({"printed": printed, "ord": ord, "offset": offset, "source": "manual"})
                    .to_string(),
            )?;
        }
        self.refresh_memory(book_id)?;
        Ok(offset)
    }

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

    pub fn forget_mastery(&self, book_id: i64, concept: &str) -> Result<bool> {
        let found = {
            let store = self.store();
            store.get_book(book_id)?;
            store.forget_mastery(concept)?
        };
        if found {
            self.refresh_memory(book_id)?;
        }
        Ok(found)
    }

    pub fn review_queue(&self, book_id: i64) -> Result<Vec<(String, String)>> {
        self.store().due_reviews(book_id)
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
            if let Some(book_id) = book_id
                && !store
                    .book_concepts(book_id)?
                    .iter()
                    .any(|concept| concept.id == concept_id)
            {
                store.link_book_concept(book_id, concept_id, 0, "")?;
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
        let books = self.store().list_books(true);
        if let Ok(books) = books {
            if let Some(first) = books.first() {
                self.refresh_memory(first.id)?;
            }
        }
        Ok(())
    }

    pub fn post_turn_llm_enabled(&self) -> bool {
        self.cfg.post_turn_llm
    }

    /// Match a model-proposed concept name to the registry: exact
    /// (case-insensitive) first, then normalized containment in either
    /// direction after stripping chapter/section numbering prefixes.
    pub fn find_concept<'a>(
        names: &'a [(i64, String)],
        proposal: &str,
    ) -> Option<&'a (i64, String)> {
        let proposal = proposal.trim();
        if proposal.len() < 4 {
            return None;
        }
        if let Some(hit) = names.iter().find(|(_, n)| n.eq_ignore_ascii_case(proposal)) {
            return Some(hit);
        }
        let normalize = |text: &str| -> String {
            let lower = text.to_lowercase();
            let stripped = lower
                .trim()
                .trim_start_matches(|c: char| c.is_ascii_digit() || c == '.' || c == ' ')
                .trim_start_matches("chapter")
                .trim_start_matches(|c: char| {
                    c.is_ascii_digit() || c == '.' || c == ' ' || c == '-'
                })
                .trim()
                .to_string();
            stripped
        };
        let wanted = normalize(proposal);
        if wanted.len() < 4 {
            return None;
        }
        names.iter().find(|(_, n)| {
            let candidate = normalize(n);
            candidate == wanted || candidate.contains(&wanted) || wanted.contains(&candidate)
        })
    }

    /// Validated post-turn memory proposals from any runtime.
    /// Keep scoped suggestions in the event log for inspection.
    /// Checkpoint grades and explicit assessments own mastery updates.
    pub fn post_turn_update_with(
        &self,
        session_id: i64,
        book_id: i64,
        runtime: &dyn TutorRuntime,
    ) -> Result<usize> {
        let (recent, concept_names) = {
            let store = self.store();
            let cursor = store.get_book(book_id)?.current_ord;
            (
                store.recent_messages(session_id, 4)?,
                store
                    .book_concepts(book_id)?
                    .into_iter()
                    .filter(|concept| concept.introduced_ord <= cursor)
                    .map(|concept| (concept.id, concept.name))
                    .collect::<Vec<_>>(),
            )
        };
        if recent.is_empty() {
            return Ok(0);
        }
        let transcript: String = recent
            .iter()
            .map(|(role, body)| format!("{role}: {}", body.chars().take(300).collect::<String>()))
            .collect::<Vec<_>>()
            .join("\n");
        // Scope candidates to concepts the transcript actually touches
        // (plus the last hint's concepts): a 0.8B classifier given the
        // whole registry hallucinates unrelated transitions.
        let transcript_lower = transcript.to_lowercase();
        let mut known: Vec<String> = concept_names
            .iter()
            .filter(|(_, name)| {
                name.to_lowercase()
                    .split(|c: char| !c.is_alphanumeric())
                    .filter(|t| t.len() >= 5)
                    .any(|t| transcript_lower.contains(t))
            })
            .map(|(_, n)| n.clone())
            .collect();
        {
            let store = self.store();
            if let Ok(events) = store.recent_events(book_id, 5) {
                for (_ts, kind, payload) in &events {
                    if kind == "hint.given" {
                        if let Ok(value) = serde_json::from_str::<Value>(payload) {
                            if let Some(concepts) = value["concepts"].as_array() {
                                for concept in concepts {
                                    if let Some(name) = concept.as_str() {
                                        if concept_names
                                            .iter()
                                            .any(|(_, n)| n.eq_ignore_ascii_case(name))
                                            && !known.iter().any(|k| k.eq_ignore_ascii_case(name))
                                        {
                                            known.push(name.to_string());
                                        }
                                    }
                                }
                            }
                        }
                        break;
                    }
                }
            }
        }
        known.truncate(24);
        if known.is_empty() {
            return Ok(0);
        }
        let req = crate::book_tutor::tutor::GenRequest {
            system: "You maintain a learner model. Propose mastery transitions ONLY for concepts the learner addressed in their own words in the transcript. If the learner addressed none, return empty transitions. JSON only. Use concept names EXACTLY as listed.".to_string(),
            user: format!(
                "Known concepts:\n{}\n\nTranscript:\n{}\n\nFor each concept the learner addressed, output correct=true/false (null if unclear) and a short misconception note when wrong.",
                known.join(", "),
                transcript
            ),
            json_schema: json!({
                "type": "object", "required": ["transitions"], "additionalProperties": false,
                "properties": {"transitions": {"type": "array", "items": {
                    "type": "object", "required": ["concept"], "additionalProperties": false,
                    "properties": {
                        "concept": {"type": "string"},
                        "correct": {"type": ["boolean", "null"]},
                        "note": {"type": "string"}
                    }
                }}}
            }),
            fallback_json: "{\"transitions\":[]}".to_string(),
            temperature: 0.1,
        };
        let raw = runtime.generate(&req)?;
        tracing::debug!(
            raw = %raw.chars().take(600).collect::<String>(),
            "post-turn router raw output"
        );
        let Some(start) = raw.find('{') else {
            return Ok(0);
        };
        let Some(end) = raw.rfind('}') else {
            return Ok(0);
        };
        let Ok(parsed) = serde_json::from_str::<Value>(&raw[start..=end]) else {
            return Ok(0);
        };
        let Some(items) = parsed["transitions"].as_array() else {
            return Ok(0);
        };
        let mut proposals = Vec::new();
        let mut seen_concepts = std::collections::HashSet::new();
        for item in items {
            if proposals.len() == 3 {
                break;
            }
            let (Some(name), Some(correct)) = (item["concept"].as_str(), item["correct"].as_bool())
            else {
                continue;
            };
            let Some((concept_id, name)) = Self::find_concept(&concept_names, name) else {
                continue;
            };
            if !known.iter().any(|candidate| candidate == name)
                || !seen_concepts.insert(*concept_id)
            {
                continue;
            }
            proposals.push(json!({
                "concept_id": concept_id, "concept": name, "proposed_correct": correct,
                "note": item["note"].as_str().unwrap_or("").trim().chars().take(200).collect::<String>(),
            }));
        }
        if !proposals.is_empty() {
            self.store().record_event(
                "memory.proposed",
                Some(book_id),
                None,
                &json!({
                    "session_id": session_id, "source": runtime.name(), "proposals": proposals,
                })
                .to_string(),
            )?;
            self.refresh_memory(book_id)?;
        }
        Ok(proposals.len())
    }

    /// Record post-turn suggestions via the 0.8B CPU model.
    pub fn post_turn_llm_update(&self, session_id: i64, book_id: i64) -> Result<usize> {
        // NOTE: no GPU slot lock here — the router runs on CPU
        // (stage="router" forces 0 GPU layers) as a background task;
        // taking the GPU lock made post-turn block foreground
        // generation for tens of seconds (measured 66s ask).
        let mut slot = self
            .router_runtime
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if slot.is_none() {
            *slot = Some(crate::book_tutor::tutor::LlamaServerRuntime::new_for_stage(
                self.cfg.paths.models_dir.clone(),
                self.cfg
                    .llama_server_bin
                    .clone()
                    .unwrap_or_else(|| std::path::PathBuf::from("llama-server")),
                "router",
            ));
        }
        let runtime = slot.as_ref().unwrap();
        let applied = self.post_turn_update_with(session_id, book_id, runtime);
        if let Some(runtime) = slot.as_ref() {
            runtime.unload();
        }
        applied
    }

    fn figure_image_path(&self, book_hash: &str, ord: u64) -> Result<PathBuf> {
        let digest = book_hash.strip_prefix("blake3:").unwrap_or_default();
        anyhow::ensure!(
            digest.len() == 64 && digest.bytes().all(|b| b.is_ascii_hexdigit()),
            "invalid book hash"
        );
        Ok(self
            .cfg
            .paths
            .state_dir
            .join("pages")
            .join("v2")
            .join(digest)
            .join(format!("page-{ord}.jpg")))
    }

    /// Store a vision model's interpretation separately from book quotations.
    pub fn transcribe_figure(&self, book_id: i64, ord: u64) -> Result<String> {
        let book = self.store().get_book(book_id)?;
        anyhow::ensure!(
            self.store().figure_chunk(book_id, ord)?.is_some(),
            "no indexed figure on this page"
        );
        let image_path = self.figure_image_path(&book.content_hash, ord)?;
        anyhow::ensure!(
            image_path.is_file(),
            "no rendered figure for this book and page; reindex the book with --force"
        );
        let vision_uses_gpu = cfg!(feature = "book-tutor-mistralrs-cuda");
        let mut gpu = self.lock_gpu_for(vision_uses_gpu)?;
        if vision_uses_gpu {
            self.tutor
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .runtime
                .unload();
        }
        self.set_gpu_state("ingesting");
        let transcription = {
            let mut slot = self
                .vision_runtime
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if slot.is_none() {
                *slot = Some(crate::book_tutor::tutor::MistralVisionRuntime::new(
                    self.cfg.paths.models_dir.clone(),
                ));
            }
            let runtime = slot.as_ref().unwrap();
            let prompt = "Transcribe everything visible in this book page figure or diagram: all labels, annotations, table contents, axes, and the relationships the diagram shows. Use Markdown (tables as pipe tables). Do not invent values that are not visible.";
            let result = runtime.transcribe(&image_path, prompt);
            if let Some(runtime) = slot.as_ref() {
                runtime.unload();
            }
            result
        };
        self.set_gpu_state("cold");
        if vision_uses_gpu {
            *gpu.lease = None;
        }
        drop(gpu);
        let transcription = transcription?;
        // This interpretation is derived data. It must never become a book quote.
        self.store().record_event(
            "figure.transcribed",
            Some(book_id),
            None,
            &json!({"ord": ord, "interpretation": transcription}).to_string(),
        )?;
        Ok(transcription)
    }

    pub fn export_notes(&self, book_id: i64) -> Result<String> {
        let store = self.store();
        let book = store.get_book(book_id)?;
        crate::book_tutor::memory::render_study_notes(&store, &book)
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
            let slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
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
            "state": self.gpu_state(),
            "free_vram_mb": free_vram_mb(),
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
        self.store().list_books(false)
    }

    pub(crate) fn remove_missing_library_book(&self, book: &BookRow) -> Result<bool> {
        use std::fs::{self, OpenOptions, TryLockError};
        let Some(digest) = book
            .content_hash
            .strip_prefix("blake3:")
            .filter(|hash| hash.len() == 64 && hash.bytes().all(|byte| byte.is_ascii_hexdigit()))
        else {
            return Ok(false);
        };
        let directory = self.cfg.paths.state_dir.join("ingest-locks");
        fs::create_dir_all(&directory)?;
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(directory.join(digest))?;
        match lock.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => return Ok(false),
            Err(TryLockError::Error(error)) => return Err(error.into()),
        }
        if !fs::symlink_metadata(&book.source_path)
            .is_err_and(|error| error.kind() == std::io::ErrorKind::NotFound)
        {
            return Ok(false);
        }
        let removed = self.store().remove_book(book)?;
        if removed {
            self.invalidate_vectors(book.id);
            let pages = self
                .cfg
                .paths
                .state_dir
                .join("pages")
                .join("v2")
                .join(digest);
            if let Err(error) = fs::remove_dir_all(&pages)
                && error.kind() != std::io::ErrorKind::NotFound
            {
                tracing::warn!(%error, path = %pages.display(), "could not clear removed book's cached pages");
            }
        }
        Ok(removed)
    }

    pub(crate) fn refresh_library_memory(&self) -> Result<()> {
        let store = self.store();
        let active = store.list_books(true)?;
        let books = store.list_books(false)?;
        if let Some(book) = active.first().or_else(|| books.first()) {
            memory::write_master_memory(&store, book, &self.cfg.paths.master_memory_path())?;
        } else if let Err(error) = std::fs::remove_file(self.cfg.paths.master_memory_path())
            && error.kind() != std::io::ErrorKind::NotFound
        {
            return Err(error.into());
        }
        Ok(())
    }

    pub fn active_books(&self) -> Result<Vec<BookRow>> {
        self.store().list_books(true)
    }

    pub fn anchors(&self, book_id: i64) -> Result<Vec<(u64, String)>> {
        self.store().anchors(book_id)
    }

    /// Text blocks overlapping one reading position (`ord`): the page
    /// preview source for formats without page images (EPUB spine
    /// items, DjVu). Children preferred; parents only when no child
    /// overlaps. Blocks are in reading order.
    pub fn page_text(&self, book_id: i64, ord: u64) -> Result<Value> {
        let book = self.book(book_id)?;
        let anchors = self.anchors(book_id)?;
        let label = anchors
            .iter()
            .find(|(o, _)| *o == ord)
            .map(|(_, l)| l.clone())
            .unwrap_or_else(|| ord.to_string());
        let all = self.store().chunks_of_book(book_id, false)?;
        let mut blocks: Vec<&ChunkRow> = all
            .iter()
            .filter(|c| c.parent_id.is_some() && c.ord_start <= ord && ord <= c.ord_end)
            .collect();
        if blocks.is_empty() {
            blocks = all
                .iter()
                .filter(|c| c.ord_start <= ord && ord <= c.ord_end)
                .collect();
        }
        if blocks.is_empty() {
            // Front-matter spine items may hold no chunks; preview the
            // next readable blocks instead of an empty pane.
            blocks = all
                .iter()
                .filter(|c| c.parent_id.is_some() && c.ord_start >= ord)
                .take(8)
                .collect();
        }
        blocks.sort_by_key(|c| (c.ord_start, c.char_start));
        Ok(json!({
            "book_id": book_id,
            "title": book.title,
            "format": book.format,
            "ord": ord,
            "label": label,
            "blocks": blocks
                .iter()
                .map(|c| json!({
                    "chunk_id": c.id,
                    "kind": c.kind,
                    "heading_path": c.heading_path,
                    "label": c.label,
                    "ord_start": c.ord_start,
                    "ord_end": c.ord_end,
                    "char_start": c.char_start,
                    "text": c.text,
                }))
                .collect::<Vec<_>>(),
        }))
    }

    pub fn reader_page(&self, book_id: i64, ord: u64) -> Result<Value> {
        let book = self.book(book_id)?;
        if book.format == "epub" {
            let label = self
                .anchors(book_id)?
                .into_iter()
                .find_map(|(position, label)| (position == ord).then_some(label));
            if let Some(label) = label {
                match self.epub_page(&book, ord, &label) {
                    Ok(Some(html)) if !html.trim().is_empty() => {
                        return Ok(json!({ "html": html, "ord": ord, "label": label }));
                    }
                    Err(error) => {
                        tracing::warn!(book_id, %error, "EPUB preview is using indexed text")
                    }
                    _ => {}
                }
            }
        }
        self.page_text(book_id, ord)
    }

    fn epub_page(&self, book: &BookRow, ord: u64, label: &str) -> Result<Option<String>> {
        use crate::book_tutor::extract::epub::Reader;
        let path = std::path::Path::new(&book.source_path);
        let revision = crate::wallpaper::Revision::read(path)?;
        let mut cached = self.epub_reader.lock().unwrap_or_else(|e| e.into_inner());
        if cached
            .as_ref()
            .is_none_or(|reader| !reader.matches(path, revision))
        {
            *cached = Some(Reader::open(path, revision)?);
        }
        cached
            .as_mut()
            .unwrap()
            .page(ord, label, &self.paths().state_dir.join("reader-images"))
    }

    pub fn page_previews(&self, book_id: i64, ords: &[u64]) -> Result<Vec<(u64, String)>> {
        self.store().page_previews(book_id, ords)
    }

    pub fn reference_location(&self, book_id: i64, chunk_id: i64, quote: &str) -> Result<Value> {
        Ok(
            match self.store().reference_location(book_id, chunk_id, quote)? {
                Some((chunk_id, ord, label)) => {
                    json!({"chunk_id": chunk_id, "ord": ord, "label": label})
                }
                None => Value::Null,
            },
        )
    }

    pub fn concepts(&self, book_id: i64) -> Result<Vec<crate::book_tutor::store::ConceptRow>> {
        self.store().book_concepts(book_id)
    }

    /// All prerequisite edges (concept_id, prereq_id), global registry.
    pub fn concept_graph(&self) -> Vec<(i64, i64)> {
        self.store().concept_edges().unwrap_or_default()
    }

    pub fn sessions(&self, book_id: i64) -> Result<Vec<(i64, String, String)>> {
        self.store().list_sessions(book_id)
    }

    pub fn new_session(&self, book_id: i64, title: &str) -> Result<i64> {
        self.store().new_session(book_id, title)
    }

    pub fn delete_session(&self, book_id: i64, session_id: i64) -> Result<bool> {
        self.store().delete_session(book_id, session_id)
    }

    pub fn search_messages(
        &self,
        book_id: Option<i64>,
        query: &str,
    ) -> Result<Vec<(i64, i64, String, String, String)>> {
        self.store().search_messages(book_id, query, 25)
    }

    pub fn edit_message(&self, message_id: i64, body: &str) -> Result<()> {
        self.store().edit_message(message_id, body)
    }

    pub fn pin_citation(
        &self,
        session_id: i64,
        chunk_id: i64,
        quote: Option<&str>,
        note: &str,
    ) -> Result<i64> {
        let (label, resolved_quote) = {
            let store = self.store();
            let chunk = store.chunk(chunk_id)?;
            let quote = quote
                .map(str::to_string)
                .unwrap_or_else(|| chunk.text.chars().take(240).collect());
            (chunk.label.clone(), quote)
        };
        self.store()
            .pin_citation(session_id, chunk_id, &label, &resolved_quote, note)
    }

    pub fn unpin(&self, pin_id: i64) -> Result<()> {
        self.store().unpin(pin_id)
    }

    pub fn pins(&self, session_id: i64) -> Result<Vec<(i64, i64, String, String, String)>> {
        self.store().pins(session_id)
    }

    pub fn session_summary(&self, session_id: i64) -> Result<String> {
        self.store().session_summary(session_id)
    }

    pub fn branch_session(&self, session_id: i64, upto_message_id: Option<i64>) -> Result<i64> {
        self.store().branch_session(session_id, upto_message_id)
    }

    pub fn session_messages(
        &self,
        session_id: i64,
    ) -> Result<Vec<(String, String, String, Option<i64>)>> {
        self.store().session_messages(session_id)
    }
}

/// Declarative config (Nix-generated JSON): path from
/// APOS_BOOK_CONFIG, default /etc/apostrophe-tutor/config.json.
/// Missing/unparsable files yield an empty config (env defaults apply).
pub fn load_file_config() -> serde_json::Map<String, serde_json::Value> {
    let path = std::env::var_os("APOS_BOOK_CONFIG")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            // Flat /etc file (nested etc paths do not always activate
            // into the live farm); fall back to the user config dir.
            let etc = PathBuf::from("/etc/apostrophe-tutor.json");
            if etc.is_file() {
                return etc;
            }
            let home = std::env::var_os("HOME").map(PathBuf::from);
            match home {
                Some(home) => home.join(".config/apostrophe-tutor/config.json"),
                None => etc,
            }
        });
    let Ok(text) = std::fs::read_to_string(&path) else {
        return serde_json::Map::new();
    };
    serde_json::from_str::<serde_json::Value>(&text)
        .ok()
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default()
}

/// Free VRAM in MiB via nvidia-smi, None when unavailable.
pub fn free_vram_mb() -> Option<i64> {
    let out = std::process::Command::new("nvidia-smi")
        .args(["--query-gpu=memory.free", "--format=csv,noheader,nounits"])
        .output()
        .ok()?;
    String::from_utf8(out.stdout).ok()?.trim().parse().ok()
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
