//! Ask pipeline: route -> retrieve -> spoiler partition -> ladder ->
//! generate -> verify (per-step) -> persist. Plus checkpoint grading:
//! a learner's reply to the previous hint's checkpoint question updates
//! BKT mastery and the ladder before the new question is answered.

use std::collections::HashMap;
use std::time::Instant;

use anyhow::{Result, ensure};
use serde_json::json;

use super::{App, AskResult, ProgressFn, free_vram_mb};
use crate::book_tutor::retrieve;
use crate::book_tutor::store::ChunkRow;
use crate::book_tutor::tutor::GenRequest;
use crate::book_tutor::tutor::bkt::{BktParams, BktState};
use crate::book_tutor::tutor::prompt;
use crate::book_tutor::tutor::router::{Intent, Routing};
use crate::book_tutor::tutor::verify::{Citation, Hint};

impl App {
    pub fn ask(
        &self,
        book_id: i64,
        session_id: Option<i64>,
        question: &str,
        level_override: Option<u8>,
        runtime_override: Option<&str>,
    ) -> Result<AskResult> {
        self.ask_with_progress(
            book_id,
            session_id,
            question,
            level_override,
            runtime_override,
            None,
        )
    }

    pub fn ask_with_progress(
        &self,
        book_id: i64,
        session_id: Option<i64>,
        question: &str,
        level_override: Option<u8>,
        runtime_override: Option<&str>,
        progress: Option<ProgressFn<'_>>,
    ) -> Result<AskResult> {
        let emit = |stage: &str, data: serde_json::Value| {
            if let Some(f) = progress {
                f(stage, data);
            }
        };
        emit("routing", serde_json::json!({}));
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
            stored_level: Option<u8>,
            book_title: String,
            domain: String,
            is_pdf: bool,
        }
        let phase1 = {
            let store = self.store();
            let book = store.get_book(book_id)?;
            let is_pdf = book.format.eq_ignore_ascii_case("pdf");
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
                stored_level,
                book_title: book.title,
                domain: book.domain,
                is_pdf,
            }
        };

        // A pending checkpoint from the previous hint grades this
        // message first (when it reads as an answer, not a question),
        // updating BKT + ladder before we pick this turn's level.
        let graded = self.grade_pending(phase1.session_id, book_id, question)?;
        let stored_level_now = if graded {
            let store = self.store();
            let key = phase1.routing.concept_ids.first().copied().unwrap_or(0);
            store.get_hint_level(phase1.session_id, key)?.or(Some(2))
        } else {
            phase1.stored_level
        };

        let level = level_override
            .unwrap_or_else(|| {
                stored_level_now.unwrap_or(match phase1.routing.intent {
                    Intent::ImplementationHint => 1,
                    Intent::Summary => 2,
                    _ => 1,
                })
            })
            .min(if level_override == Some(5) { 5 } else { 4 });

        emit("retrieving", serde_json::json!({}));
        // Phase 2: retrieval + partition (embedder/reranker/store locks).
        let vectors = self.cached_vectors(book_id)?;
        let mut abstain_threshold = 0.35f32;
        let (readable, signposts, confidence) = {
            let store = self.store();
            let scored = self.with_embedder(|embedder| {
                self.with_reranker(|reranker| {
                    abstain_threshold = reranker.abstain_below();
                    let mut scoped = retrieve::hybrid_search_scored(
                        &store,
                        embedder,
                        reranker,
                        book_id,
                        question,
                        5,
                        Some(&vectors),
                        Some((phase1.cursor_ord, true)),
                    )?;
                    if phase1.domain != "literature" {
                        scoped.extend(
                            retrieve::hybrid_search_scored(
                                &store,
                                embedder,
                                reranker,
                                book_id,
                                question,
                                3,
                                Some(&vectors),
                                Some((phase1.cursor_ord, false)),
                            )?
                            .into_iter()
                            .filter(|(_, score)| *score >= abstain_threshold),
                        );
                    }
                    Ok(scoped)
                })
            })?;
            let score_by_id: HashMap<i64, f32> =
                scored.iter().map(|(c, score)| (c.id, *score)).collect();
            let hits: Vec<ChunkRow> = scored
                .into_iter()
                .map(|(c, _)| c)
                .filter(|chunk| {
                    chunk.ord_start == chunk.ord_end
                        && chunk.kind != "figure"
                        && !chunk.text.contains("[figure/diagram on this page:")
                        && !chunk.text.contains("\nTranscription:\n")
                })
                .collect();
            let partitioned =
                retrieve::partition(&store, book_id, phase1.cursor_ord, hits, phase1.is_pdf)?;
            let confidence = partitioned
                .readable
                .iter()
                .filter_map(|c| score_by_id.get(&c.id))
                .copied()
                .fold(None::<f32>, |best, score| {
                    Some(best.map_or(score, |b: f32| b.max(score)))
                });
            (
                partitioned.readable,
                partitioned.horizon_signposts,
                confidence,
            )
        };
        let extractive_requested = runtime_override == Some("extractive")
            || self.cfg.runtime == super::RuntimeChoice::Extractive;
        // The reranker estimates relevance. For template hints, also require
        // enough of the requested topic to be visible in an actual passage.
        let recall_terms: Vec<_> = retrieve::tokenize_query(question)
            .into_iter()
            .filter(|term| !matches!(term.as_str(), "hint" | "give" | "many" | "must" | "please"))
            .collect();
        let recall_source = readable.iter().find(|chunk| {
            let text = format!("{} {}", chunk.heading_path, chunk.text).to_lowercase();
            let matches = recall_terms
                .iter()
                .filter(|term| text.contains(term.as_str()))
                .count();
            !recall_terms.is_empty() && matches * 5 >= recall_terms.len() * 3
        });
        let abstained = !extractive_requested
            && (confidence.is_none_or(|c| c < abstain_threshold)
                || (level <= 1 && recall_source.is_none()));

        let signpost = if phase1.domain == "literature" {
            None
        } else {
            signposts.first().cloned()
        };
        let concept_names = phase1.routing.concept_names.clone();

        if readable.is_empty() || phase1.spoiler || abstained {
            // Nothing readable matches: signpost-only answer, no model call.
            let mut hint = prompt::build_extractive_hint(0, &[], signpost.clone(), concept_names);
            hint.checkpoint_question = None;
            let rendered = if hint.signpost.is_some() {
                crate::book_tutor::tutor::verify::render_hint(&hint, phase1.is_pdf)
            } else {
                "I couldn’t find enough evidence in the pages you’ve read.".to_string()
            };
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
                confidence,
                abstained: true,
            });
        }

        if !extractive_requested
            && level <= 1
            && let Some(evidence) = recall_source
        {
            let location = if phase1.is_pdf {
                format!("p. {}", evidence.label)
            } else {
                evidence.label.clone()
            };
            let mut hint = prompt::build_extractive_hint(level, &[], signpost, concept_names);
            let guidance = if phase1.domain == "literature" {
                "Reread the passage and identify one detail that supports your interpretation. What does it suggest?"
            } else {
                "Reread the passage and identify the rule or constraint that applies. How would you use it in your first step?"
            };
            hint.checkpoint_question = Some(guidance.to_string());
            let rendered = format!("{guidance} [{location}]");
            self.persist_turn(
                phase1.session_id,
                book_id,
                question,
                &hint,
                &rendered,
                level,
                "guided-recall",
                &phase1.routing,
                None,
                phase1.spoiler,
            )?;
            if level == 1 {
                let store = self.store();
                let concepts = &phase1.routing.concept_ids;
                let key = concepts.first().copied().unwrap_or(0);
                store.set_hint_level(phase1.session_id, key, level)?;
                store.set_pending_checkpoint(
                    phase1.session_id,
                    &[key],
                    &[evidence.id],
                    guidance,
                )?;
            }
            return Ok(AskResult {
                session_id: phase1.session_id,
                hint,
                rendered,
                level,
                intent: format!("{:?}", phase1.routing.intent),
                source: "guided-recall".into(),
                rejected: None,
                cursor_label: phase1.cursor_label,
                confidence,
                abstained: false,
            });
        }

        // Phase 3: prompt + generation + verification.
        let concepts_for_prompt = {
            let store = self.store();
            let mut rows = store.book_concepts(book_id)?;
            rows.retain(|c| c.introduced_ord <= phase1.cursor_ord);
            let dependencies = store.concept_edges()?;
            rows.sort_by_key(|row| {
                let required = dependencies.iter().any(|(target, prerequisite)| {
                    *prerequisite == row.id && phase1.routing.concept_ids.contains(target)
                });
                let asked = phase1.routing.concept_ids.contains(&row.id);
                (!required, !asked, row.introduced_ord, row.id)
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
        let prior_explanations =
            self.store()
                .relevant_explanations(book_id, phase1.cursor_ord, question)?;
        let (system, user) = prompt::build_prompts(&prompt::PromptContext {
            domain: &phase1.domain,
            book_title: &phase1.book_title,
            cursor_label: &phase1.cursor_label,
            level,
            question,
            readable: &readable,
            signposts: &[],
            concepts: &concepts_for_prompt,
            preferences: &phase1.prefs,
            recent_turns: &prior_explanations,
            session_summary: "",
        });

        emit("generating", serde_json::json!({"level": level}));
        enum Generated {
            Text(String),
            ExtractiveOnly,
        }
        let generated = match runtime_override {
            Some("extractive") => Generated::ExtractiveOnly,
            _ => {
                let generate = || -> Result<String> {
                    let _priority = self
                        .tutor_uses_gpu()
                        .then(|| self.gpu.request_tutor())
                        .transpose()?;
                    let _gpu_guard = self.lock_gpu()?;
                    let mut slot = self.tutor.lock().unwrap_or_else(|e| e.into_inner());
                    let required_vram = std::env::var("APOS_BOOK_MIN_FREE_VRAM_MIB")
                        .ok()
                        .and_then(|value| value.parse::<i64>().ok())
                        .unwrap_or(3900);
                    anyhow::ensure!(
                        !self.tutor_uses_gpu()
                            || slot.runtime.status() != "stopped"
                            || !free_vram_mb().is_some_and(|free| free < required_vram),
                        "free VRAM below {required_vram} MiB"
                    );
                    self.set_gpu_state("warming");
                    let req = GenRequest {
                        system: system.clone(),
                        user: user.clone(),
                        json_schema: prompt::hint_schema(),
                        fallback_json: fallback_json.clone(),
                        temperature: 0.2,
                    };
                    let result = slot.runtime.generate(&req);
                    slot.last_used = Instant::now();
                    self.set_gpu_state(if result.is_ok() { "active" } else { "cold" });
                    result
                };
                match generate() {
                    Ok(text) => Generated::Text(text),
                    Err(error) => {
                        tracing::warn!(%error, "generation failed; using extractive fallback");
                        Generated::ExtractiveOnly
                    }
                }
            }
        };

        emit("verifying", serde_json::json!({}));
        let (mut hint, source, mut rejected): (Hint, String, Option<Vec<String>>) = match generated
        {
            Generated::ExtractiveOnly => (
                fallback.clone(),
                if abstained {
                    "extractive (low confidence)".to_string()
                } else {
                    "extractive".to_string()
                },
                None,
            ),
            Generated::Text(text) => {
                // extractive runtime returns the fallback JSON verbatim
                let is_fallback = text.trim() == fallback_json.trim();
                match crate::book_tutor::tutor::verify::parse_hint(&text) {
                    Ok(mut parsed) => {
                        parsed.level_used = level;
                        if level < 5 {
                            parsed.steps.truncate(if level == 2 { 2 } else { 1 });
                        }
                        parsed.signpost = signpost.clone();
                        parsed.checkpoint_question = fallback.checkpoint_question.clone();
                        parsed.concepts = concept_names.clone();
                        for step in &mut parsed.steps {
                            for citation in &mut step.citations {
                                if let Some(chunk) =
                                    readable.iter().find(|c| c.id == citation.chunk_id)
                                {
                                    citation.label = chunk.label.clone();
                                }
                            }
                        }
                        let readable_map: HashMap<i64, &ChunkRow> =
                            prompt::fit_passages(&readable, prompt::PASSAGE_TOKEN_BUDGET)
                                .into_iter()
                                .map(|c| (c.id, c))
                                .collect();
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
                    Err(err) => (
                        fallback.clone(),
                        "extractive-fallback".to_string(),
                        Some(vec![format!("unparseable tutor output: {err}")]),
                    ),
                }
            }
        };
        hint.level_used = level;
        let abstained = !source.eq("llm")
            && runtime_override != Some("extractive")
            && self.cfg.runtime != super::RuntimeChoice::Extractive;
        if abstained {
            hint.steps.clear();
            hint.checkpoint_question = None;
        }
        let rendered = if hint.steps.is_empty() && hint.signpost.is_none() {
            "I couldn’t verify an answer from the pages you’ve read.".to_string()
        } else {
            crate::book_tutor::tutor::verify::render_hint(&hint, phase1.is_pdf)
        };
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
            confidence,
            abstained,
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
        {
            let topics: Vec<String> = store
                .recent_messages(session_id, 12)
                .unwrap_or_default()
                .into_iter()
                .filter(|(role, _)| role == "user")
                .map(|(_, body)| body.chars().take(100).collect::<String>())
                .collect();
            let summary = topics.join(" | ");
            let _ = store.set_session_summary(session_id, &summary);
        }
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
        if !hint.steps.is_empty() {
            store.set_hint_level(session_id, concept_key, level.min(4))?;
        }
        for concept_id in routing
            .concept_ids
            .iter()
            .filter(|_| !hint.steps.is_empty())
        {
            if *concept_id > 0 {
                let _ = store.record_hint_outcome(*concept_id, level, None);
            }
        }
        // arm the checkpoint for grading on the next user turn
        let mut pending_concepts = routing.concept_ids.clone();
        if pending_concepts.is_empty() {
            for name in &hint.concepts {
                if let Ok(id) = store.ensure_concept(name) {
                    pending_concepts.push(id);
                }
            }
            pending_concepts.truncate(3);
        }
        let mut chunk_ids: Vec<i64> = hint
            .steps
            .iter()
            .flat_map(|s| s.citations.iter().map(|c| c.chunk_id))
            .collect();
        chunk_ids.dedup();
        if level < 5
            && !chunk_ids.is_empty()
            && hint
                .checkpoint_question
                .as_deref()
                .is_some_and(|q| !q.trim().is_empty())
        {
            store.set_pending_checkpoint(
                session_id,
                &pending_concepts,
                &chunk_ids,
                hint.checkpoint_question.as_deref().unwrap_or(""),
            )?;
        } else {
            store.clear_pending_checkpoint(session_id)?;
        }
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

    /// Grade a pending checkpoint answer with the guard: entailment of
    /// the learner's own words by the cited chunk(s). A message that
    /// reads as a new question (contains '?') skips grading instead.
    /// Returns true when an observation was recorded.
    pub fn grade_pending(&self, session_id: i64, book_id: i64, answer: &str) -> Result<bool> {
        let Some((concept_ids, chunk_ids, _question)) =
            self.store().get_pending_checkpoint(session_id)?
        else {
            return Ok(false);
        };
        if answer.contains('?') {
            self.store().clear_pending_checkpoint(session_id)?;
            self.store().record_event(
                "checkpoint.skipped",
                Some(book_id),
                concept_ids.first().copied(),
                &json!({"reason": "new question instead of an answer"}).to_string(),
            )?;
            return Ok(false);
        }
        let chunks: Vec<ChunkRow> = {
            let store = self.store();
            let cursor = store.get_book(book_id)?.current_ord;
            let mut found = Vec::new();
            for id in &chunk_ids {
                if let Ok(chunk) = store.chunk(*id)
                    && chunk.book_id == book_id
                    && chunk.ord_end <= cursor
                {
                    found.push(chunk);
                }
            }
            found
        };
        if chunks.is_empty() {
            self.store().clear_pending_checkpoint(session_id)?;
            return Ok(false);
        }
        let support = self.with_guard(|guard| {
            let mut best = 0.0f32;
            for chunk in &chunks {
                best = best.max(guard.support(
                    &crate::book_tutor::tutor::verify::windowed_source(&chunk.text, answer),
                    answer,
                )?);
            }
            Ok(best)
        })?;
        let answer_terms = retrieve::tokenize_query(answer);
        let rubric_matches = chunks.iter().any(|chunk| {
            let text = chunk.text.to_lowercase();
            answer_terms
                .iter()
                .filter(|term| text.contains(term.as_str()))
                .take(2)
                .count()
                >= 2
        });
        let correct = support >= 0.65 && rubric_matches;
        let assessable = answer_terms.len() >= 2 && (support <= 0.35 || correct);
        if !assessable {
            return Ok(false);
        }
        let params = BktParams::default();
        {
            let store = self.store();
            for concept_id in &concept_ids {
                if *concept_id > 0 {
                    let (stored_p, observations) = store.get_bkt(*concept_id)?;
                    let mut state = BktState::from_stored(stored_p, observations, &params);
                    state.observe(correct, &params);
                    store.set_bkt(*concept_id, state.p_known, state.observations)?;
                    let misconception = if correct {
                        None
                    } else {
                        Some(answer.chars().take(200).collect::<String>())
                    };
                    let _ = store.record_hint_outcome(
                        *concept_id,
                        store.get_hint_level(session_id, *concept_id)?.unwrap_or(2),
                        misconception.as_deref(),
                    );
                }
                if !correct {
                    if let Some(level) = store.get_hint_level(session_id, *concept_id)? {
                        store.set_hint_level(
                            session_id,
                            *concept_id,
                            prompt::next_level(level, prompt::AttemptOutcome::WrongAttempt),
                        )?;
                    }
                }
            }
            store.record_event(
                "mastery.auto",
                Some(book_id),
                concept_ids.first().copied(),
                &json!({"correct": correct, "support": support, "answer": answer.chars().take(200).collect::<String>()})
                    .to_string(),
            )?;
            store.clear_pending_checkpoint(session_id)?;
        }
        Ok(true)
    }
}
