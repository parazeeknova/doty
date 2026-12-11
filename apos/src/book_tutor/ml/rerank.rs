//! Cross-encoder reranking: BGE-reranker-v2-m3 (ONNX int8) in production,
//! a lexical-overlap scorer behind the same trait for tests/offline use.

use anyhow::{Context, Result, anyhow};
use ort::session::Session;
use ort::value::Tensor;
use tokenizers::{EncodeInput, Tokenizer, TruncationParams};

use crate::book_tutor::ml::ort_session;

const MAX_TOKENS: usize = 224;

pub trait Reranker: Send + Sync {
    fn score(&mut self, query: &str, docs: &[String]) -> Result<Vec<f32>>;
    /// Confidence below this counts as abstention territory.
    fn abstain_below(&self) -> f32 {
        0.35
    }
}

pub struct OrtReranker {
    session: Session,
    tokenizer: Tokenizer,
    /// Ettin classification head, applied when the ONNX export has
    /// no logits output (encoder-only export + safetensors head).
    head: Option<EttinHead>,
}

pub struct EttinHead {
    w2: Vec<f32>, // [512, 512] row-major, no bias
    ln_w: Vec<f32>,
    ln_b: Vec<f32>,
    w4: Vec<f32>, // [512]
    b4: f32,
}

fn erf_approx(x: f32) -> f32 {
    // Abramowitz & Stegun 7.1.26 (|eps| < 1.5e-7)
    let sign = if x < 0.0 { -1.0 } else { 1.0 };
    let x = x.abs();
    let t = 1.0 / (1.0 + 0.3275911 * x);
    let y = 1.0
        - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t
            + 0.254829592)
            * t
            * (-x * x).exp();
    sign * y
}

fn gelu(x: f32) -> f32 {
    0.5 * x * (1.0 + erf_approx(x * std::f32::consts::FRAC_1_SQRT_2))
}

impl EttinHead {
    fn load(dir: &std::path::Path) -> Option<Self> {
        let h2 = read_safetensors(dir.join(crate::book_tutor::models::RERANK_HEAD2)).ok()?;
        let h3 = read_safetensors(dir.join(crate::book_tutor::models::RERANK_HEAD3)).ok()?;
        let h4 = read_safetensors(dir.join(crate::book_tutor::models::RERANK_HEAD4)).ok()?;
        Some(Self {
            w2: h2.get("linear.weight")?.clone(),
            ln_w: h3.get("norm.weight")?.clone(),
            ln_b: h3.get("norm.bias")?.clone(),
            w4: h4.get("linear.weight")?.clone(),
            b4: *h4.get("linear.bias")?.first()?,
        })
    }

    fn score_cls(&self, cls: &[f32]) -> f32 {
        let dim = 512usize;
        let mut hidden = vec![0f32; dim];
        for (j, out) in hidden.iter_mut().enumerate() {
            let row = &self.w2[j * dim..(j + 1) * dim];
            let mut acc = 0f32;
            for (w, x) in row.iter().zip(cls.iter()) {
                acc += w * x;
            }
            *out = gelu(acc);
        }
        let mean: f32 = hidden.iter().sum::<f32>() / dim as f32;
        let var: f32 = hidden.iter().map(|v| (v - mean) * (v - mean)).sum::<f32>() / dim as f32;
        let inv = 1.0 / (var + 1e-5).sqrt();
        let mut score = self.b4;
        for k in 0..dim {
            let normed = (hidden[k] - mean) * inv * self.ln_w[k] + self.ln_b[k];
            score += normed * self.w4[k];
        }
        sigmoid(score)
    }
}

/// Minimal safetensors reader for F32 tensors (header JSON + raw data).
fn read_safetensors(
    path: std::path::PathBuf,
) -> Result<std::collections::HashMap<String, Vec<f32>>> {
    let data = std::fs::read(&path)?;
    anyhow::ensure!(data.len() >= 8, "safetensors too small");
    let header_len = u64::from_le_bytes(data[..8].try_into().unwrap()) as usize;
    let header: serde_json::Value =
        serde_json::from_slice(&data[8..8 + header_len]).context("parsing safetensors header")?;
    let base = 8 + header_len;
    let mut out = std::collections::HashMap::new();
    for (name, spec) in header.as_object().cloned().unwrap_or_default() {
        if name == "__metadata__" {
            continue;
        }
        let dtype = spec["dtype"].as_str().unwrap_or("");
        anyhow::ensure!(dtype == "F32", "unsupported safetensors dtype {dtype}");
        let (start, end) = (
            spec["data_offsets"][0].as_u64().unwrap_or(0) as usize,
            spec["data_offsets"][1].as_u64().unwrap_or(0) as usize,
        );
        let bytes = &data[base + start..base + end];
        let values: Vec<f32> = bytes
            .chunks_exact(4)
            .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
            .collect();
        out.insert(name, values);
    }
    Ok(out)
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
        let session = ort_session::session(
            &dir.join(crate::book_tutor::models::RERANK_MODEL),
            ort_session::default_threads(),
        )?;
        let head = EttinHead::load(dir);
        Ok(Self {
            session,
            tokenizer,
            head,
        })
    }
}

fn sigmoid(x: f32) -> f32 {
    1.0 / (1.0 + (-x).exp())
}

impl Reranker for OrtReranker {
    // Ettin emits raw regression logits; sigmoid saturates, so
    // relevant hits sit near 1.0 and the abstention line moves up.
    fn abstain_below(&self) -> f32 {
        0.90
    }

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
            if self.head.is_none() {
                anyhow::ensure!(
                    outputs.get("logits").is_some(),
                    "reranker export has no logits and no Ettin head is loaded"
                );
            }
            if let Some(head) = &self.head {
                let value = outputs
                    .get("last_hidden_state")
                    .ok_or_else(|| anyhow!("reranker export has no last_hidden_state"))?;
                let (shape_out, data) = value.try_extract_tensor::<f32>()?;
                let hidden = shape_out.last().copied().unwrap_or(512) as usize;
                let seq = if shape_out.len() >= 2 {
                    shape_out[shape_out.len() - 2] as usize
                } else {
                    batch_max
                };
                anyhow::ensure!(hidden == 512, "unexpected Ettin hidden size {hidden}");
                for row in data.chunks_exact(seq * hidden) {
                    let cls = &row[..hidden];
                    scores.push(head.score_cls(cls));
                }
                continue;
            }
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
