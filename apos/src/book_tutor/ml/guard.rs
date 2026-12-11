//! Groundedness guard: scores whether a claim is supported by a source.
//!
//! Production: Horizon-Labs hallucination-guard-base (308M, official
//! quantized ONNX; labels UNSUPPORTED=0, SUPPORTED=1, source first and
//! claim second per its model card). Long sources are windowed and the
//! max support wins, matching the card's own recommendation. A constant
//! guard exists for tests and for explicit `guard=off` configurations.

use anyhow::{Result, anyhow};
use ort::session::Session;
use ort::value::Tensor;
use tokenizers::{EncodeInput, Tokenizer, TruncationParams};

use crate::book_tutor::ml::ort_session;

const MAX_TOKENS: usize = 1024;
const WINDOW_CHARS: usize = 2_400;
const WINDOW_OVERLAP: usize = 300;

pub trait Guard: Send + Sync {
    /// P(claim is supported by source), 0..=1.
    fn support(&mut self, source: &str, claim: &str) -> Result<f32>;
    /// Batched support: one ONNX run for all pairs (default loops).
    fn support_batch(&mut self, pairs: &[(String, String)]) -> Result<Vec<f32>> {
        let mut out = Vec::with_capacity(pairs.len());
        for (source, claim) in pairs {
            out.push(self.support(source, claim)?);
        }
        Ok(out)
    }
}

pub struct OrtGuard {
    session: Session,
    tokenizer: Tokenizer,
}

impl OrtGuard {
    pub fn load(dir: &std::path::Path) -> Result<Self> {
        crate::book_tutor::models::install(dir, "guard")?;
        let mut tokenizer =
            Tokenizer::from_file(dir.join(crate::book_tutor::models::GUARD_TOKENIZER))
                .map_err(|err| anyhow!(err))?;
        // no fixed padding: support_window uses the actual pair length
        tokenizer
            .with_truncation(Some(TruncationParams {
                max_length: MAX_TOKENS,
                ..Default::default()
            }))
            .map_err(|err| anyhow!(err))?;
        let session = ort_session::session(
            &dir.join(crate::book_tutor::models::GUARD_MODEL),
            ort_session::default_threads(),
        )?;
        Ok(Self { session, tokenizer })
    }

    fn support_window(&mut self, source: &str, claim: &str) -> Result<f32> {
        let encoded = self
            .tokenizer
            .encode(
                EncodeInput::Dual(source.to_string().into(), claim.to_string().into()),
                true,
            )
            .map_err(|err| anyhow!(err))?;
        let mut ids: Vec<i64> = encoded.get_ids().iter().map(|v| i64::from(*v)).collect();
        let mut mask: Vec<i64> = encoded
            .get_attention_mask()
            .iter()
            .map(|v| i64::from(*v))
            .collect();
        let mut types: Vec<i64> = encoded
            .get_type_ids()
            .iter()
            .map(|v| i64::from(*v))
            .collect();
        let len = ids.len().min(MAX_TOKENS).max(1);
        ids.truncate(len);
        mask.truncate(len);
        types.truncate(len);
        let shape = [1usize, len];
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
            .ok_or_else(|| anyhow!("guard export has no logits"))?;
        let (_, data) = value.try_extract_tensor::<f32>()?;
        anyhow::ensure!(data.len() >= 2, "guard logits malformed");
        let (a, b) = (data[0], data[1]);
        let m = a.max(b);
        let (ea, eb) = ((a - m).exp(), (b - m).exp());
        Ok(eb / (ea + eb))
    }
}

impl OrtGuard {
    /// One batched ONNX run for many (source, claim) pairs. Sources
    /// are truncated to the first WINDOW_CHARS by the caller pipeline
    /// (verify windows around the quote); pairs are padded to the
    /// batch-longest encoded length.
    fn support_batch_ort(&mut self, pairs: &[(String, String)]) -> Result<Vec<f32>> {
        if pairs.is_empty() {
            return Ok(Vec::new());
        }
        let mut scores = Vec::with_capacity(pairs.len());
        for group in pairs.chunks(16) {
            let inputs: Vec<tokenizers::EncodeInput> = group
                .iter()
                .map(|(source, claim)| {
                    tokenizers::EncodeInput::Dual(
                        source.to_string().into(),
                        claim.to_string().into(),
                    )
                })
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
                "input_ids" => ort::value::Tensor::from_array((shape, ids))?,
                "attention_mask" => ort::value::Tensor::from_array((shape, mask))?,
                "token_type_ids" => ort::value::Tensor::from_array((shape, types))?,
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
                .ok_or_else(|| anyhow!("guard export has no logits"))?;
            let (_, data) = value.try_extract_tensor::<f32>()?;
            anyhow::ensure!(data.len() >= group.len() * 2, "guard logits malformed");
            for row in data.chunks_exact(2) {
                let (a, b) = (row[0], row[1]);
                let m = a.max(b);
                let (ea, eb) = ((a - m).exp(), (b - m).exp());
                scores.push(eb / (ea + eb));
            }
        }
        Ok(scores)
    }
}

impl Guard for OrtGuard {
    fn support_batch(&mut self, pairs: &[(String, String)]) -> Result<Vec<f32>> {
        self.support_batch_ort(pairs)
    }

    fn support(&mut self, source: &str, claim: &str) -> Result<f32> {
        if source.chars().count() <= WINDOW_CHARS {
            return self.support_window(source, claim);
        }
        let source: Vec<char> = source.chars().collect();
        let mut best = 0.0f32;
        let mut start = 0usize;
        while start < source.len() {
            let end = (start + WINDOW_CHARS).min(source.len());
            let window: String = source[start..end].iter().collect();
            best = best.max(self.support_window(&window, claim)?);
            if end == source.len() {
                break;
            }
            start += WINDOW_CHARS - WINDOW_OVERLAP;
        }
        Ok(best)
    }
}

/// Constant-support guard for tests and deliberate opt-out.
pub struct ConstGuard(pub f32);

impl Guard for ConstGuard {
    fn support(&mut self, _source: &str, _claim: &str) -> Result<f32> {
        Ok(self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn const_guard_echoes_its_value() {
        assert_eq!(ConstGuard(0.42).support("src", "claim").unwrap(), 0.42);
    }
}
