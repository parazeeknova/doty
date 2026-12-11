//! Application composition: owns the store, lazily-built CPU model
//! sessions (embed / rerank / guard) and the tutor runtime, and runs
//! the ingest and ask pipelines. CPU sessions and the GPU runtime are
//! dropped after idle timeouts (the VRAM/RAM watchdog) and rebuilt on
//! next use; model files auto-download through the unified store.

pub mod ask;
pub mod bench;
pub mod ingest;

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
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
    vectors_cache: Mutex<HashMap<i64, Arc<Vec<VectorEntry>>>>,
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
            vectors_cache: Mutex::new(HashMap::new()),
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
        *self.cpu_last_used.lock().unwrap_or_else(|e| e.into_inner()) = Instant::now();
    }

    /// Drop idle GPU tutor and CPU sessions (watchdog). Safe to call
    /// from any request path; unload is a lock + kill/Destroy.
    pub fn maybe_unload_idle(&self) {
        let now = Instant::now();
        if self.cfg.idle_unload_secs > 0 {
            let mut slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
            if now.duration_since(slot.last_used) > Duration::from_secs(self.cfg.idle_unload_secs) {
                slot.runtime.unload();
                slot.last_used = now;
            }
        }
        if self.cfg.cpu_idle_secs > 0
            && now.duration_since(*self.cpu_last_used.lock().unwrap_or_else(|e| e.into_inner()))
                > Duration::from_secs(self.cfg.cpu_idle_secs)
        {
            *self.embedder.lock().unwrap_or_else(|e| e.into_inner()) = None;
            *self.reranker.lock().unwrap_or_else(|e| e.into_inner()) = None;
            *self.guard.lock().unwrap_or_else(|e| e.into_inner()) = None;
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
        if let Some(hit) = self
            .vectors_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&book_id)
        {
            return Ok(hit.clone());
        }
        let loaded = self.store().child_vectors(book_id)?;
        let arc = Arc::new(loaded);
        self.vectors_cache
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(book_id, arc.clone());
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
                )
            })
        })
    }
    pub fn extract_concepts(&self, book_id: i64) -> Result<usize> {
        let slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
        self.extract_concepts_with(book_id, &*slot.runtime)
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
        let books = self.store().list_books();
        if let Ok(books) = books {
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

    pub fn branch_session(&self, session_id: i64, upto_message_id: Option<i64>) -> Result<i64> {
        self.store().branch_session(session_id, upto_message_id)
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
