//! Cross-encoder reranking: BGE-reranker-v2-m3 (ONNX int8) in production,
//! a lexical-overlap scorer behind the same trait for tests/offline use.

use anyhow::{Result, anyhow};
use ort::session::Session;
use ort::value::Tensor;
use tokenizers::{EncodeInput, Tokenizer, TruncationParams};

use crate::book_tutor::ml::ort_session;

const MAX_TOKENS: usize = 320;

pub trait Reranker: Send + Sync {
    fn score(&mut self, query: &str, docs: &[String]) -> Result<Vec<f32>>;
}

pub struct OrtReranker {
    session: Session,
    tokenizer: Tokenizer,
}

impl OrtReranker {
    pub fn load(dir: &std::path::Path) -> Result<Self> {
        crate::book_tutor::models::install(dir, "rerank")?;
        let mut tokenizer =
            Tokenizer::from_file(dir.join(crate::book_tutor::models::RERANK_TOKENIZER))
                .map_err(|err| anyhow!(err))?;
        // padding is manual per batch (batch-longest) in score()
        tokenizer
            .with_truncation(Some(TruncationParams {
                max_length: MAX_TOKENS,
                ..Default::default()
            }))
            .map_err(|err| anyhow!(err))?;
        let session = ort_session::session(&dir.join(crate::book_tutor::models::RERANK_MODEL), 4)?;
        Ok(Self { session, tokenizer })
    }
}

fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + (-x).exp())
}

impl Reranker for OrtReranker {
    fn score(&mut self, query: &str, docs: &[String]) -> Result<Vec<f32>> {
        let mut scores = Vec::with_capacity(docs.len());
        for group in docs.chunks(16) {
            let inputs: Vec<EncodeInput> = group
                .iter()
                .map(|doc| EncodeInput::Dual(query.to_string().into(), doc.clone().into()))
                .collect();
            let encoded = self
                .tokenizer
                .encode_batch(inputs, true)
                .map_err(|err| anyhow!(err))?;
            let batch_max = encoded
                .iter()
                .map(|item| item.get_ids().len())
                .max()
                .unwrap_or(1)
                .min(MAX_TOKENS);
            let mut ids = Vec::with_capacity(group.len() * batch_max);
            let mut mask = Vec::with_capacity(group.len() * batch_max);
            let mut types = Vec::with_capacity(group.len() * batch_max);
            for item in &encoded {
                let len = item.get_ids().len().min(batch_max);
                ids.extend(item.get_ids().iter().take(len).map(|v| i64::from(*v)));
                mask.extend(
                    item.get_attention_mask()
                        .iter()
                        .take(len)
                        .map(|v| i64::from(*v)),
                );
                types.extend(item.get_type_ids().iter().take(len).map(|v| i64::from(*v)));
                for _ in len..batch_max {
                    ids.push(0);
                    mask.push(0);
                    types.push(0);
                }
            }
            let shape = [group.len(), batch_max];
            let inputs = ort::inputs![
                "input_ids" => Tensor::from_array((shape, ids))?,
                "attention_mask" => Tensor::from_array((shape, mask))?,
                "token_type_ids" => Tensor::from_array((shape, types))?,
            ];
            let accepted = ort_session::accepted_inputs(
                &self.session,
                &["input_ids", "attention_mask", "token_type_ids"],
            );
            let inputs: Vec<_> = inputs
                .into_iter()
                .filter(|(key, _)| accepted.iter().any(|name| name == key.as_ref()))
                .collect();
            let outputs = self.session.run(inputs)?;
            let value = outputs
                .get("logits")
                .ok_or_else(|| anyhow!("reranker export has no logits"))?;
            let (shape_out, data) = value.try_extract_tensor::<f32>()?;
            let cols = shape_out.last().copied().unwrap_or(1).max(1) as usize;
            for row in data.chunks_exact(cols.max(1)) {
                let score = if cols == 1 {
                    sigmoid(row[0])
                } else {
                    // two-class head: P(relevant) is index 1
                    let (a, b) = (row[0], row[1]);
                    let m = a.max(b);
                    let (ea, eb) = ((a - m).exp(), (b - m).exp());
                    eb / (ea + eb)
                };
                scores.push(score);
            }
        }
        Ok(scores)
    }
}

/// Lexical fallback scorer (token Jaccard against the query).
pub struct OverlapReranker;

fn query_terms(query: &str) -> std::collections::HashSet<String> {
    query
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| w.len() >= 2)
        .map(str::to_string)
        .collect()
}

impl Reranker for OverlapReranker {
    fn score(&mut self, query: &str, docs: &[String]) -> Result<Vec<f32>> {
        let terms = query_terms(query);
        if terms.is_empty() {
            return Ok(vec![0.0; docs.len()]);
        }
        Ok(docs
            .iter()
            .map(|doc| {
                let doc_terms = query_terms(doc);
                let hit = terms.intersection(&doc_terms).count() as f32;
                hit / terms.len() as f32
            })
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn overlap_reranker_ranks_matching_doc_first() {
        let mut reranker = OverlapReranker;
        let scores = reranker
            .score(
                "directed acyclic graph traversal",
                &[
                    "cooking rice and beans".to_string(),
                    "a directed acyclic graph can be traversed in topological order".to_string(),
                ],
            )
            .unwrap();
        assert!(scores[1] > scores[0], "{scores:?}");
    }
}
