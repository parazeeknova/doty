//! CPU ONNX micro-models (embeddings, reranker, groundedness guard),
//! each behind a trait with a dependency-free fallback for tests.

pub mod embed;
pub mod guard;
pub mod ort_session;
pub mod rerank;
