//! Self-benchmarks: embed / rerank / guard throughput, search latency,
//! and retrieval recall against chunk-derived queries (ground truth =
//! the source chunk). One process, models loaded once — the numbers
//! the CLI cold-start cannot give you.

use std::time::Instant;

use anyhow::Result;
use serde::Serialize;

use super::{App, EmbedderChoice, ModelChoice};

#[derive(Debug, Clone, Serialize)]
pub struct PhaseBench {
    pub items: usize,
    pub secs: f64,
    pub per_sec: f64,
}

#[derive(Debug, Clone, Serialize)]
pub struct BenchReport {
    pub book_id: i64,
    pub embedder: String,
    pub embed: PhaseBench,
    pub rerank: PhaseBench,
    pub guard: Option<PhaseBench>,
    pub guard_skipped: Option<String>,
    pub search_avg_ms: f64,
    pub recall_evaluated: usize,
    pub recall_at_5: f64,
    pub recall_at_10: f64,
}

impl App {
    pub fn bench(&self, book_id: i64, samples: usize) -> Result<BenchReport> {
        let _ = self.store().get_book(book_id)?;
        let children = self.store().chunks_of_book(book_id, true)?;
        anyhow::ensure!(!children.is_empty(), "book {book_id} has no child chunks");
        let n = samples.min(children.len()).max(1);
        // evenly spaced deterministic sample across the book
        let stride = (children.len() as f64 / n as f64).max(1.0);
        let picked: Vec<_> = (0..n)
            .map(|i| &children[((i as f64 * stride) as usize).min(children.len() - 1)])
            .collect();
        let texts: Vec<String> = picked
            .iter()
            .map(|c| {
                if c.heading_path.is_empty() {
                    c.text.clone()
                } else {
                    format!("{}\n{}", c.heading_path, c.text)
                }
            })
            .collect();

        let started = Instant::now();
        let embedder_name = format!("{:?}", self.cfg.embedder);
        self.with_embedder(|embedder| embedder.embed(&texts))?;
        let embed_secs = started.elapsed().as_secs_f64();
        let embed = PhaseBench {
            items: texts.len(),
            secs: embed_secs,
            per_sec: texts.len() as f64 / embed_secs.max(1e-9),
        };

        let started = Instant::now();
        self.with_reranker(|reranker| reranker.score("pointer address array", &texts))?;
        let rerank_secs = started.elapsed().as_secs_f64();
        let rerank = PhaseBench {
            items: texts.len(),
            secs: rerank_secs,
            per_sec: texts.len() as f64 / rerank_secs.max(1e-9),
        };

        let (guard, guard_skipped) = if self.cfg.guard != ModelChoice::Ort {
            (None, Some("guard disabled by config".to_string()))
        } else if matches!(self.cfg.embedder, EmbedderChoice::Hash) && false {
            (None, Some("unreachable".to_string()))
        } else {
            let pairs: Vec<(String, String)> = picked
                .iter()
                .take(16)
                .map(|c| {
                    let sentence = c
                        .text
                        .split_inclusive(|ch: char| ch == '.' || ch == '!' || ch == '?')
                        .next()
                        .unwrap_or(&c.text)
                        .trim()
                        .to_string();
                    (
                        crate::book_tutor::tutor::verify::windowed_source(&c.text, &sentence),
                        sentence,
                    )
                })
                .collect();
            let started = Instant::now();
            let count = pairs.len();
            self.with_guard(|guard| {
                let _ = guard.support_batch(&pairs)?;
                Ok(())
            })?;
            let secs = started.elapsed().as_secs_f64();
            (
                Some(PhaseBench {
                    items: count,
                    secs,
                    per_sec: count as f64 / secs.max(1e-9),
                }),
                None,
            )
        };

        // search latency: 3 runs of the same grounded query
        let probe = picked[0].heading_path.clone();
        let probe = if probe.is_empty() {
            picked[0].text.chars().take(40).collect::<String>()
        } else {
            probe
        };
        let mut total = 0f64;
        for _ in 0..3 {
            let t = Instant::now();
            let _ = self.search_scored(book_id, &probe, 5)?;
            total += t.elapsed().as_secs_f64();
        }
        let search_avg_ms = total / 3.0 * 1000.0;

        // recall: query derived from each sampled chunk; ground truth
        // is that chunk (top10), and any chunk from the same parent
        // section (top5 counts as a hit for section-level recall).
        let eval_n = n.min(16);
        let mut hit5 = 0usize;
        let mut hit10 = 0usize;
        for chunk in picked.iter().take(eval_n) {
            let tail = chunk
                .text
                .split_whitespace()
                .take(8)
                .collect::<Vec<_>>()
                .join(" ");
            let query = format!("{} {}", chunk.heading_path, tail);
            let hits = self.search_scored(book_id, &query, 10)?;
            let ids: Vec<i64> = hits.iter().map(|(c, _)| c.id).collect();
            if ids[..5.min(ids.len())].contains(&chunk.id)
                || hits[..5.min(hits.len())]
                    .iter()
                    .any(|(c, _)| c.parent_id == chunk.parent_id && chunk.parent_id.is_some())
            {
                hit5 += 1;
            }
            if ids.contains(&chunk.id) {
                hit10 += 1;
            }
        }

        Ok(BenchReport {
            book_id,
            embedder: embedder_name,
            embed,
            rerank,
            guard,
            guard_skipped,
            search_avg_ms,
            recall_evaluated: eval_n,
            recall_at_5: hit5 as f64 / eval_n.max(1) as f64,
            recall_at_10: hit10 as f64 / eval_n.max(1) as f64,
        })
    }
}
