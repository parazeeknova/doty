//! Local book tutor: page-aware Socratic chat over locally indexed books.
//!
//! Pipeline: format extractors (PDF/EPUB/DjVu) -> structure-aware
//! chunks -> hybrid retrieval (FTS5 + vectors, reranked) -> a hard
//! spoiler partition at the reader's cursor -> hint ladder -> grammar
//! constrained generation -> citation/guard verification -> event
//! sourced memory (BKT mastery, preferences, MASTER_MEMORY.md).
//!
//! Layout: `extract` (parsers), `store` (SQLite), `ml` (ONNX models),
//! `retrieve` (hybrid search + partition), `tutor` (runtimes, prompt,
//! verification, learner model), `service` (App pipelines), `daemon`
//! (Unix-socket JSON-RPC), `models` (unified weight store), `config`
//! (XDG paths). The `apos-book` binary lives in `src/bin/books/`.

pub mod config;
pub mod daemon;
pub mod extract;
mod library;
pub mod memory;
pub mod ml;
pub mod models;
pub mod retrieve;
pub mod service;
pub mod store;
pub mod tutor;

pub use service::{App, AppConfig};
