//! Dense embeddings.
//!
//! Production: EmbeddingGemma-300M (ONNX int8, official onnx-community
//! export) mean-pooled and Matryoshka-truncated to 512 dims. Tests and
//! model-less runs: a deterministic feature-hashing embedder behind the
//! same trait, so the whole pipeline is exercisable without downloads.

use anyhow::{Result, anyhow, ensure};
use ort::session::Session;
use ort::value::Tensor;
use tokenizers::{Tokenizer, TruncationParams};

use crate::book_tutor::ml::ort_session;

pub const EMBED_DIM: usize = 512;
const FULL_DIM: usize = 768;
const MAX_TOKENS: usize = 448;
const BATCH: usize = 32;

pub trait Embedder: Send + Sync {
    fn embed_query(&mut self, query: &str, _prompted: bool) -> Result<Vec<Vec<f32>>> {
        self.embed(&[query.to_owned()])
    }

    fn document_input(&self, heading: &str, text: &str) -> String {
        format!("{heading}\n{text}")
    }

    fn document_ranges(&self, _heading: &str, text: &str) -> Result<Vec<std::ops::Range<usize>>> {
        Ok(std::iter::once(0..text.len()).collect())
    }

    fn embed(&mut self, texts: &[String]) -> Result<Vec<Vec<f32>>>;
    fn dim(&self) -> usize {
        EMBED_DIM
    }
}

pub struct OrtEmbedder {
    session: Session,
    tokenizer: Tokenizer,
}

impl OrtEmbedder {
    pub fn load(dir: &std::path::Path) -> Result<Self> {
        crate::book_tutor::models::install(dir, "embed")?;
        crate::book_tutor::models::ensure_external_links(dir);
        let mut tokenizer =
            Tokenizer::from_file(dir.join(crate::book_tutor::models::EMBED_TOKENIZER))
                .map_err(|err| anyhow!(err))?;
        // padding is manual (batch-longest in embed()) so short chunks
        // never pay for MAX_TOKENS of compute
        tokenizer
            .with_truncation(Some(TruncationParams {
                max_length: MAX_TOKENS,
                ..Default::default()
            }))
            .map_err(|err| anyhow!(err))?;
        let threads = ort_session::default_threads();
        let session =
            ort_session::session(&dir.join(crate::book_tutor::models::EMBED_GRAPH), threads)?;
        Ok(Self { session, tokenizer })
    }
}

impl Embedder for OrtEmbedder {
    fn embed_query(&mut self, query: &str, prompted: bool) -> Result<Vec<Vec<f32>>> {
        if prompted {
            self.embed(&[format!("task: search result | query: {query}")])
        } else {
            self.embed(&[query.to_owned()])
        }
    }

    fn document_input(&self, heading: &str, text: &str) -> String {
        let heading: String = heading.chars().take(80).collect();
        let title = if heading.is_empty() { "none" } else { &heading };
        format!("title: {title} | text: {text}")
    }

    fn document_ranges(&self, heading: &str, text: &str) -> Result<Vec<std::ops::Range<usize>>> {
        let mut tokenizer = self.tokenizer.clone();
        tokenizer.with_truncation(None).map_err(|e| anyhow!(e))?;
        let prefix = tokenizer
            .encode(self.document_input(heading, ""), true)
            .map_err(|e| anyhow!(e))?;
        let body = tokenizer.encode(text, false).map_err(|e| anyhow!(e))?;
        let budget = MAX_TOKENS.saturating_sub(prefix.len() + 8).max(1);
        let mut start = 0;
        let mut ranges = Vec::new();
        for (offset, _) in body.get_offsets().iter().skip(budget).step_by(budget) {
            if *offset > start && text.is_char_boundary(*offset) {
                ranges.push(start..*offset);
                start = *offset;
            }
        }
        if start < text.len() {
            ranges.push(start..text.len());
        }
        Ok(ranges)
    }

    fn embed(&mut self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        let mut out = Vec::with_capacity(texts.len());
        for group in texts.chunks(BATCH) {
            let encoded = self
                .tokenizer
                .encode_batch(group.to_vec(), true)
                .map_err(|err| anyhow!(err))?;
            let batch_max = encoded
                .iter()
                .map(|item| item.get_ids().len())
                .max()
                .unwrap_or(1)
                .min(MAX_TOKENS);
            let mut ids = Vec::with_capacity(group.len() * batch_max);
            let mut mask = Vec::with_capacity(group.len() * batch_max);
            for item in &encoded {
                let len = item.get_ids().len().min(batch_max);
                ids.extend(item.get_ids().iter().take(len).map(|v| i64::from(*v)));
                mask.extend(
                    item.get_attention_mask()
                        .iter()
                        .take(len)
                        .map(|v| i64::from(*v)),
                );
                ids.resize(ids.len() + (batch_max - len), 0);
                mask.resize(mask.len() + (batch_max - len), 0);
            }
            let shape = [group.len(), batch_max];
            let inputs = ort::inputs![
                "input_ids" => Tensor::from_array((shape, ids))?,
                "attention_mask" => Tensor::from_array((shape, mask))?,
            ];
            let accepted =
                ort_session::accepted_inputs(&self.session, &["input_ids", "attention_mask"]);
            let inputs: Vec<_> = inputs
                .into_iter()
                .filter(|(key, _)| accepted.iter().any(|name| name == key.as_ref()))
                .collect();
            let outputs = self.session.run(inputs)?;
            let value = outputs
                .get("last_hidden_state")
                .ok_or_else(|| anyhow!("embedding export has no last_hidden_state output"))?;
            let (_, data) = value.try_extract_tensor::<f32>()?;
            ensure!(
                data.len() == group.len() * batch_max * FULL_DIM,
                "unexpected embedding tensor shape"
            );
            for (row, chunk) in data.chunks_exact(batch_max * FULL_DIM).enumerate() {
                let _ = row;
                let mut pooled = vec![0f32; FULL_DIM];
                let mut count = 0f32;
                for (t, frame) in chunk.chunks_exact(FULL_DIM).enumerate() {
                    // attention mask for this token position
                    let m = encoded[row]
                        .get_attention_mask()
                        .get(t)
                        .copied()
                        .unwrap_or(0);
                    if m == 0 {
                        continue;
                    }
                    count += 1.0;
                    for (p, v) in pooled.iter_mut().zip(frame.iter()) {
                        *p += v;
                    }
                }
                ensure!(count > 0.0, "empty embedding");
                let mut vector: Vec<f32> =
                    pooled.iter().map(|v| v / count).take(EMBED_DIM).collect();
                normalize(&mut vector);
                out.push(vector);
            }
        }
        Ok(out)
    }
}

pub fn normalize(vector: &mut [f32]) {
    let norm = vector.iter().map(|v| v * v).sum::<f32>().sqrt();
    if norm > 0.0 && norm.is_finite() {
        for v in vector.iter_mut() {
            *v /= norm;
        }
    }
}

/// Deterministic feature-hashing embedder (word + char-trigram hashing).
/// No model needed; semantic quality is low but retrieval plumbing,
/// tests and offline debugging work with zero downloads.
pub struct HashEmbedder {
    dim: usize,
}

impl Default for HashEmbedder {
    fn default() -> Self {
        Self { dim: EMBED_DIM }
    }
}

fn fnv1a(bytes: &[u8], seed: u64) -> u64 {
    let mut hash = 0xcbf2_9ce4_8422_2325u64 ^ seed;
    for &b in bytes {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

impl Embedder for HashEmbedder {
    fn embed(&mut self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        let mut out = Vec::with_capacity(texts.len());
        for text in texts {
            let mut vector = vec![0f32; self.dim];
            let lower = text.to_lowercase();
            let words: Vec<&str> = lower
                .split(|c: char| !c.is_alphanumeric())
                .filter(|w| w.len() >= 2)
                .collect();
            for word in &words {
                let h = fnv1a(word.as_bytes(), 0);
                let idx = (h % self.dim as u64) as usize;
                vector[idx] += if h >> 63 == 0 { 1.0 } else { -1.0 };
                for tri in word.as_bytes().windows(3) {
                    let h = fnv1a(tri, 1);
                    let idx = (h % self.dim as u64) as usize;
                    vector[idx] += 0.5 * if h >> 63 == 0 { 1.0 } else { -1.0 };
                }
            }
            normalize(&mut vector);
            out.push(vector);
        }
        Ok(out)
    }

    fn dim(&self) -> usize {
        self.dim
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hash_embedder_is_deterministic_and_normalized() {
        let mut embedder = HashEmbedder::default();
        let texts = vec![
            "the quick brown fox".to_string(),
            "the quick brown fox".to_string(),
        ];
        let vectors = embedder.embed(&texts).unwrap();
        assert_eq!(vectors[0], vectors[1]);
        assert_eq!(vectors[0].len(), EMBED_DIM);
        let norm = vectors[0].iter().map(|v| v * v).sum::<f32>().sqrt();
        assert!((norm - 1.0).abs() < 1e-5, "norm {norm}");
    }

    #[test]
    fn hash_embedder_separates_unrelated_text() {
        let mut embedder = HashEmbedder::default();
        let vectors = embedder
            .embed(&[
                "pointers to structures in c".to_string(),
                "cooking rice perfectly every time".to_string(),
            ])
            .unwrap();
        let dot: f32 = vectors[0].iter().zip(&vectors[1]).map(|(a, b)| a * b).sum();
        assert!(dot.abs() < 0.5, "unexpectedly similar: {dot}");
    }
}
