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
use crate::book_tutor::tutor::verify::{Citation, Hint, HintStep};

fn topic_terms(question: &str) -> Vec<String> {
    retrieve::tokenize_query(question)
        .into_iter()
        .filter(|term| {
            !matches!(
                term.as_str(),
                "hint"
                    | "first"
                    | "give"
                    | "many"
                    | "much"
                    | "must"
                    | "please"
                    | "only"
                    | "implement"
                    | "implementation"
                    | "function"
                    | "code"
                    | "rust"
                    | "build"
                    | "explain"
                    | "show"
                    | "tell"
                    | "try"
                    | "make"
                    | "step"
                    | "need"
                    | "why"
                    | "should"
                    | "would"
                    | "could"
                    | "happens"
                    | "next"
                    | "same"
                    | "again"
                    | "then"
            )
        })
        .map(|term| {
            term.strip_suffix('s')
                .filter(|stem| stem.len() >= 3)
                .unwrap_or(&term)
                .to_owned()
        })
        .collect()
}

fn topic_coverage(terms: &[String], passage: &str) -> usize {
    let passage = topic_terms(passage);
    terms.iter().filter(|term| passage.contains(term)).count()
}

fn contextual_followup(question: &str) -> bool {
    let lower = question.trim().to_lowercase();
    let lower = lower.trim_end_matches(['?', '.', '!']);
    matches!(
        lower,
        "why"
            | "how"
            | "what next"
            | "go on"
            | "what happens next"
            | "can you elaborate"
            | "can you explain that"
            | "what does that mean"
    ) || [
        "why is that",
        "what if it",
        "how does that",
        "how would that",
        "what about that",
    ]
    .iter()
    .any(|prefix| lower.starts_with(prefix))
}

fn expected_sentence(text: &str, terms: &[String], question: &str) -> Option<String> {
    let count_question = question.to_lowercase().contains("how many");
    prompt::split_sentences(text)
        .into_iter()
        .rev()
        .filter(|sentence| !sentence.trim().is_empty())
        .max_by_key(|sentence| {
            let counted = count_question
                && sentence.split(|c: char| !c.is_alphanumeric()).any(|word| {
                    matches!(
                        word.to_ascii_lowercase().as_str(),
                        "zero" | "one" | "two" | "three" | "four" | "five"
                    ) || (!word.is_empty() && word.bytes().all(|c| c.is_ascii_digit()))
                });
            let sentence_terms = topic_terms(sentence);
            let mut coverage = 0;
            let mut topic_weight = 0;
            for (index, term) in terms.iter().enumerate() {
                if sentence_terms.contains(term) {
                    coverage += 1;
                    topic_weight += terms.len() - index;
                }
            }
            (counted && coverage > 0, coverage, topic_weight)
        })
}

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
            topic: String,
            recent_turns: Vec<(String, String)>,
            book_hash: String,
            followup: bool,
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
            let pending = store.get_pending_checkpoint(session_id)?;
            let recent = store.recent_messages(session_id, 8)?;
            let followup = contextual_followup(question)
                || (pending.is_some() && !question.contains('?') && level_override.is_none());
            let topic = if followup {
                recent
                    .iter()
                    .rev()
                    .find(|(role, text)| {
                        role == "user"
                            && !contextual_followup(text)
                            && (text.contains('?')
                                || crate::book_tutor::tutor::router::route(text, &[]).intent
                                    == Intent::ImplementationHint)
                    })
                    .map_or(question, |(_, topic)| topic)
                    .to_owned()
            } else {
                question.to_owned()
            };
            let mut recent_turns = if followup {
                store.tutor_context(&book, session_id)?
            } else {
                Vec::new()
            };
            if followup && topic != question {
                recent_turns.insert(0, ("user".into(), topic.clone()));
            }
            let concepts: Vec<_> = store
                .book_concepts(book_id)?
                .into_iter()
                .filter(|concept| concept.introduced_ord <= book.current_ord)
                .map(|concept| (concept.id, concept.name))
                .collect();
            let mut routing = crate::book_tutor::tutor::router::route(&topic, &concepts);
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
                topic,
                recent_turns,
                book_hash: book.content_hash,
                followup,
            }
        };

        // A pending checkpoint from the previous hint grades this
        // message first (when it reads as an answer, not a question),
        // updating BKT + ladder before we pick this turn's level.
        let graded = if level_override.is_none() {
            self.grade_pending(phase1.session_id, book_id, question)?
        } else {
            false
        };
        let stored_level_now = if graded {
            let store = self.store();
            let key = phase1.routing.concept_ids.first().copied().unwrap_or(0);
            store
                .get_hint_level(phase1.session_id, key)?
                .map(|level| level.max(2))
                .or(Some(2))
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

        let terms = topic_terms(&phase1.topic);
        let search_query = if terms.is_empty() {
            phase1.topic.clone()
        } else {
            terms.join(" ")
        };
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
                        &search_query,
                        8,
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
                                &search_query,
                                3,
                                Some(&vectors),
                                Some((phase1.cursor_ord, false)),
                            )?
                            .into_iter()
                            .filter(|(chunk, score)| {
                                *score >= abstain_threshold
                                    && !terms.is_empty()
                                    && topic_coverage(
                                        &terms,
                                        &format!("{} {}", chunk.heading_path, chunk.text),
                                    ) * 4
                                        >= terms.len() * 3
                            }),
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
            let partitioned = retrieve::partition(phase1.cursor_ord, hits, phase1.is_pdf)?;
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
        // Task words are useful for choosing a teaching action. Only
        // subject words should count as evidence for a recall question.
        let recall_source = readable
            .iter()
            .filter_map(|chunk| {
                let coverage =
                    topic_coverage(&terms, &format!("{} {}", chunk.heading_path, chunk.text));
                let score = if terms.len() <= 3 {
                    coverage == terms.len()
                } else {
                    coverage * 4 >= terms.len() * 3
                };
                (!terms.is_empty() && score).then_some((chunk, coverage))
            })
            .max_by_key(|(_, coverage)| *coverage)
            .map(|(chunk, _)| chunk);
        let abstained = !extractive_requested
            && (confidence.is_none_or(|c| c < abstain_threshold)
                || (level <= 1 && recall_source.is_none()));

        let signpost = if phase1.domain == "literature" {
            None
        } else if phase1.spoiler {
            phase1
                .routing
                .page_ref
                .as_ref()
                .map(|label| format!("Revisit this at p. {label}."))
        } else {
            signposts.first().cloned()
        };
        let concept_names = phase1.routing.concept_names.clone();

        let figure_request = question.split(|c: char| !c.is_alphanumeric()).any(|word| {
            matches!(
                word.to_ascii_lowercase().as_str(),
                "figure" | "diagram" | "illustration"
            )
        });
        if !phase1.spoiler && figure_request {
            let store = self.store();
            let ord = phase1
                .routing
                .page_ref
                .as_deref()
                .map(|label| store.resolve_anchor(book_id, label))
                .transpose()?
                .flatten()
                .unwrap_or(phase1.cursor_ord);
            let figure = store.figure_chunk(book_id, ord)?;
            drop(store);
            if let Some(figure) = figure.filter(|chunk| chunk.ord_end <= phase1.cursor_ord)
                && self
                    .figure_image_path(&phase1.book_hash, ord)
                    .is_ok_and(|path| path.is_file())
            {
                let mut citation = Citation::new(&figure, String::new());
                citation.anchor_to(&phase1.book_hash, &figure);
                let mut hint = prompt::build_extractive_hint(0, &[], None, vec![]);
                hint.checkpoint_question = None;
                hint.steps.push(HintStep {
                    text: "Open the diagram on the referenced page. Follow one arrow or relationship and describe what changes from its starting point to its destination.".into(),
                    citations: vec![citation],
                });
                let rendered = crate::book_tutor::tutor::verify::render_hint(&hint, phase1.is_pdf);
                self.persist_turn(
                    phase1.session_id,
                    book_id,
                    question,
                    &hint,
                    &rendered,
                    0,
                    "figure-guide",
                    &phase1.routing,
                    None,
                    false,
                    None,
                )?;
                return Ok(AskResult {
                    session_id: phase1.session_id,
                    hint,
                    rendered,
                    level: 0,
                    intent: format!("{:?}", phase1.routing.intent),
                    source: "figure-guide".into(),
                    rejected: None,
                    cursor_label: phase1.cursor_label,
                    confidence,
                    abstained: false,
                });
            }
        }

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
                None,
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
            let mut hint = prompt::build_extractive_hint(level, &[], signpost, concept_names);
            let section = evidence
                .heading_path
                .rsplit('›')
                .next()
                .unwrap_or("")
                .trim();
            let location = if section.is_empty() {
                "the referenced passage".into()
            } else {
                format!("“{section}”")
            };
            let lower = phase1.topic.to_lowercase();
            let teaching_style = phase1
                .prefs
                .iter()
                .find(|(key, _)| key == "teaching_style")
                .map(|(_, style)| style.as_str());
            let guidance = if phase1.followup {
                format!(
                    "In {location}, what reason does the author give for the rule or detail you identified?"
                )
            } else if phase1.domain == "literature" {
                format!(
                    "In {location}, which detail in the passage would you use to support your interpretation?"
                )
            } else if lower.contains("how many") {
                format!(
                    "In {location}, look for the sentence that sets the required count. What condition is the count attached to?"
                )
            } else if phase1.routing.intent == Intent::ImplementationHint {
                format!(
                    "Before writing code, look at {location}. Which component acts first, and what condition should your function check?"
                )
            } else if teaching_style == Some("examples") {
                format!("Find an example in {location}. What changes if you alter one condition?")
            } else if teaching_style == Some("failure scenarios") {
                format!("Find a rule in {location}. What would go wrong if you left it out?")
            } else {
                format!(
                    "In {location}, how does the author define or demonstrate the idea you asked about?"
                )
            };
            let expected = expected_sentence(&evidence.text, &terms, &phase1.topic);
            let mut citation = Citation::new(evidence, String::new());
            citation.anchor_to(&phase1.book_hash, evidence);
            hint.steps.push(HintStep {
                text: format!("Revisit {location} for this step."),
                citations: vec![citation],
            });
            hint.checkpoint_question = Some(guidance);
            let rendered = crate::book_tutor::tutor::verify::render_hint(&hint, phase1.is_pdf);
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
                expected.as_deref(),
            )?;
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
                .relevant_explanations(book_id, phase1.cursor_ord, &phase1.topic)?;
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
            recent_turns: &phase1.recent_turns,
            prior_explanations: &prior_explanations,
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
        let (mut hint, mut source, mut rejected): (Hint, String, Option<Vec<String>>) =
            match generated {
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
                                if level == 2 {
                                    parsed.steps.retain(|step| !step.text.contains("```"));
                                }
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
        let needs_fallback = source != "llm" && !extractive_requested;
        if needs_fallback {
            hint.steps.clear();
            hint.checkpoint_question = None;
            // A level-two concept pointer can use one exact source sentence
            // when both passage and sentence independently match the topic.
            // Higher levels require a verified explanation.
            if level == 2
                && let Some(chunk) = recall_source.filter(|chunk| chunk.kind == "paragraph")
                && let Some(quote) = expected_sentence(&chunk.text, &terms, &phase1.topic)
                && (24..=280).contains(&quote.chars().count())
                && !quote.contains(['\n', '`'])
                && topic_coverage(&terms, &quote) >= 2
            {
                hint.steps.push(HintStep {
                    text: "Compare the conditions in this passage with the one in your question."
                        .into(),
                    citations: vec![Citation::new(chunk, quote)],
                });
                hint.checkpoint_question =
                    Some("Which part of this passage applies, and how would you use it?".into());
                source = "extractive-pointer".to_owned();
            }
        }
        let abstained = needs_fallback && hint.steps.is_empty();
        for citation in hint.steps.iter_mut().flat_map(|step| &mut step.citations) {
            if let Some(chunk) = readable.iter().find(|chunk| chunk.id == citation.chunk_id) {
                citation.anchor_to(&phase1.book_hash, chunk);
            }
        }
        let expected = hint
            .steps
            .iter()
            .flat_map(|step| &step.citations)
            .find(|citation| !citation.quote.is_empty())
            .and_then(|citation| expected_sentence(&citation.quote, &terms, &phase1.topic));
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
            expected.as_deref(),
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
        expected: Option<&str>,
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
        let citations: Vec<_> = hint
            .steps
            .iter()
            .flat_map(|step| step.citations.iter())
            .collect();
        let citations_json = serde_json::to_string(&citations)?;
        let message_id = store.add_message(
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
        chunk_ids.sort_unstable();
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
                expected.unwrap_or(""),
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
                "concepts": routing.concept_names, "session_id": session_id,
                "message_id": message_id,
                "evidence": citations.iter().filter_map(|citation| citation.anchor.as_ref()).collect::<Vec<_>>(),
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
        let Some(checkpoint) = self.store().get_pending_checkpoint(session_id)? else {
            return Ok(false);
        };
        let concept_ids = checkpoint.concept_ids;
        if answer.contains('?') || contextual_followup(answer) {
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
            for id in &checkpoint.chunk_ids {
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
        let expected = checkpoint.expected.trim();
        let expected_terms = topic_terms(expected);
        let overlap = topic_coverage(&expected_terms, answer);
        let question_overlap = topic_coverage(&topic_terms(&checkpoint.question), answer);
        let count_checkpoint = checkpoint.question.contains("required count");
        let numbers = |text: &str| -> Vec<String> {
            text.to_lowercase()
                .split(|c: char| !c.is_alphanumeric())
                .filter_map(|word| {
                    Some(
                        match word {
                            "zero" => "0",
                            "one" => "1",
                            "two" => "2",
                            "three" => "3",
                            "four" => "4",
                            "five" => "5",
                            word if !word.is_empty()
                                && word.bytes().all(|c| c.is_ascii_digit()) =>
                            {
                                word
                            }
                            _ => return None,
                        }
                        .to_owned(),
                    )
                })
                .collect()
        };
        let quantities = numbers(expected);
        let answer_quantities = numbers(answer);
        let count_matches = count_checkpoint
            && !quantities.is_empty()
            && answer_quantities
                .iter()
                .any(|value| quantities.contains(value));
        let relevant = count_matches
            || (count_checkpoint && !answer_quantities.is_empty())
            || overlap >= 2
            || (overlap >= 1 && question_overlap >= 1);
        if expected.is_empty()
            || !relevant
            || !chunks.iter().any(|chunk| {
                crate::book_tutor::tutor::verify::normalize_ws(&chunk.text)
                    .contains(&crate::book_tutor::tutor::verify::normalize_ws(expected))
            })
        {
            self.store().record_event(
                "checkpoint.ungraded",
                Some(book_id),
                concept_ids.first().copied(),
                &json!({"outcome": "insufficient_or_irrelevant"}).to_string(),
            )?;
            return Ok(false);
        }
        let support = self.with_guard(|guard| guard.support(expected, answer))?;
        let contradiction = count_checkpoint
            && !quantities.is_empty()
            && !answer_quantities.is_empty()
            && !count_matches;
        let outcome = if contradiction || support <= 0.35 {
            "incorrect"
        } else if (count_matches || overlap >= 2) && support >= 0.65 {
            "correct"
        } else {
            "partial_or_uncertain"
        };
        if outcome == "partial_or_uncertain" {
            self.store().record_event(
                "checkpoint.ungraded",
                Some(book_id),
                concept_ids.first().copied(),
                &json!({"outcome": outcome}).to_string(),
            )?;
            return Ok(false);
        }
        let correct = outcome == "correct";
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
                &json!({"session_id": session_id, "checkpoint": checkpoint.question,
                      "correct": correct, "outcome": outcome, "support": support,
                      "answer": answer.chars().take(200).collect::<String>()})
                .to_string(),
            )?;
            store.clear_pending_checkpoint(session_id)?;
        }
        Ok(true)
    }
}
