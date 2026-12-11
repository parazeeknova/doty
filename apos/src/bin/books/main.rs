//! apos-book command line.
//!
//! Direct-library commands (ingest/search/ask/…) plus `serve` for the
//! Unix-socket daemon the Quickshell frontend will talk to, and `rpc`
//! as a one-shot client for that same protocol. Models download into
//! the unified store on first use; set APOS_BOOK_RUNTIME=extractive,
//! APOS_BOOK_EMBEDDER=hash, APOS_BOOK_RERANKER=overlap or
//! APOS_BOOK_GUARD=off to run with no downloads at all (tests/CI).

use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Arc;

use anyhow::{Result, anyhow, ensure};
use apos::book_tutor::config::BookPaths;
use apos::book_tutor::daemon;
use apos::book_tutor::models;
use apos::book_tutor::service::{App, AppConfig};
use serde_json::json;

fn main() -> ExitCode {
    match real_main() {
        Ok(()) => ExitCode::from(0),
        Err(err) => {
            eprintln!("apos-book: {err:#}");
            ExitCode::from(1)
        }
    }
}

fn open_app() -> Result<App> {
    let paths = BookPaths::from_env();
    App::from_config(AppConfig::from_env(paths))
}

fn usage() -> &'static str {
    "apos-book — local book tutor backend

Usage:
  apos-book serve                        run the JSON-RPC daemon ($XDG_RUNTIME_DIR/apos-book.sock)
  apos-book models [status|download <embed|rerank|guard|tutor|router|all>]
  apos-book ingest <path> [--title T] [--author A]
  apos-book books                        list books
  apos-book book <id>                    show book + anchors
  apos-book calibrate <id> <printed> <ord>  set printed->PDF offset from one known pair
  apos-book cursor <id> <label>          set reading position by printed label
  apos-book cursor <id> --ord <n>        set reading position by ordinal
  apos-book search <id> <query…> [--top N]
  apos-book ask <id> [flags] <question…> [--session N] [--level 0-5] [--override] [--runtime extractive|llama-server]
  apos-book sessions <id>                list sessions
  apos-book memory <id>                  render MASTER_MEMORY.md
  apos-book pref list | pref set <k> <v>
  apos-book assess <concept…> --correct|--wrong [--book N]
  apos-book forget-mastery <id> <concept…>
  apos-book review <id>                  list concepts due for review
  apos-book concepts <id>          [--json on books/search/ask]
  apos-book extract-concepts <id>  LLM concept extraction for a book
  apos-book bench <id> [--samples N] [--json]  throughput + recall self-benchmark
  apos-book gpu                          runtime + VRAM status
  apos-book rpc <method> '<json-params>' talk to a running daemon

Environment:
  APOS_BOOK_HOME           root override for data/state/runtime (tests)
  APOS_BOOK_RUNTIME        extractive | llama-server (default) | mistralrs
  APOS_BOOK_EMBEDDER       ort (default) | hash
  APOS_BOOK_RERANKER       ort (default) | overlap
  APOS_BOOK_GUARD          ort (default) | off
  APOS_BOOK_IDLE_UNLOAD_SECS  GPU sleep after idle seconds (default 300)
  APOS_BOOK_LLAMA_SERVER   path to llama-server binary
  APOS_BOOK_PDFIUM_LIB     path to libpdfium.so
  APOS_BOOK_ORT            path to libonnxruntime.so"
}

fn take_flag(args: &mut Vec<String>, flag: &str) -> Option<String> {
    let pos = args.iter().position(|a| a == flag)?;
    let value = args.get(pos + 1).cloned();
    if value.is_some() {
        args.remove(pos);
        args.remove(pos);
    } else {
        args.remove(pos);
    }
    value
}

fn take_switch(args: &mut Vec<String>, flag: &str) -> bool {
    if let Some(pos) = args.iter().position(|a| a == flag) {
        args.remove(pos);
        true
    } else {
        false
    }
}

fn real_main() -> Result<()> {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .with_writer(std::io::stderr)
        .try_init();
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || args[0] == "--help" || args[0] == "-h" || args[0] == "help" {
        println!("{}", usage());
        return Ok(());
    }
    let command = args.remove(0);
    match command.as_str() {
        "serve" => {
            let app = Arc::new(open_app()?);
            daemon::serve(app)
        }
        "models" => {
            let paths = BookPaths::from_env();
            paths.ensure_dirs()?;
            match args.first().map(String::as_str) {
                Some("download") => {
                    let stage = args.get(1).map(String::as_str).unwrap_or("all");
                    models::install_all(&paths.models_dir, stage)?;
                    println!("models ready in {}", paths.models_dir.display());
                }
                _ => {
                    for status in models::status(&paths.models_dir) {
                        let state = if status.verified {
                            "verified"
                        } else if status.present {
                            "present (unverified)"
                        } else {
                            "missing"
                        };
                        println!(
                            "{:<8} {:<32} {:>10}  {}",
                            status.stage,
                            status.file,
                            format!("{:.1} MB", status.size as f64 / 1_000_000.0),
                            state
                        );
                    }
                    println!("store: {}", paths.models_dir.display());
                }
            }
            Ok(())
        }
        "ingest" => {
            ensure!(!args.is_empty(), "ingest needs a path");
            let path = PathBuf::from(args.remove(0));
            let title = take_flag(&mut args, "--title");
            let author = take_flag(&mut args, "--author");
            let force = take_switch(&mut args, "--force");
            let app = open_app()?;
            let report = app.ingest_with(&path, title.as_deref(), author.as_deref(), force)?;
            println!("book #{}: {}", report.book.id, report.book.title);
            println!(
                "anchors={} chunks={} ({} sections) concepts={} in {:.1}s",
                report.anchors, report.chunks, report.parents, report.concepts, report.seconds
            );
            for warning in &report.warnings {
                println!("warning: {warning}");
            }
            Ok(())
        }
        "books" => {
            let json = take_switch(&mut args, "--json");
            let app = open_app()?;
            if json {
                println!("{}", serde_json::to_string_pretty(&app.books()?)?);
                return Ok(());
            }
            for book in app.books()? {
                let (ord, label) = app.cursor(book.id)?;
                println!(
                    "#{} {} — {} [{}] anchors={} chunks={} at p. {} (ord {})",
                    book.id,
                    book.title,
                    book.author,
                    book.format,
                    book.anchor_count,
                    book.chunk_count,
                    label,
                    ord
                );
            }
            Ok(())
        }
        "book" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            let book = app.book(id)?;
            println!("{} — {} [{}]", book.title, book.author, book.format);
            println!("source: {}", book.source_path);
            for (ord, label) in app.anchors(id)? {
                println!("  ord {ord:<6} {label}");
            }
            Ok(())
        }
        "calibrate" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let printed: i64 = args
                .get(1)
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("printed page required"))?;
            let ord: u64 = args
                .get(2)
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("pdf ordinal required"))?;
            let app = open_app()?;
            let offset = app.calibrate(id, printed, ord)?;
            println!("offset {offset:+} (printed {printed} = ord {ord})");
            Ok(())
        }
        "cursor" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            if let Some(ord) = take_flag(&mut args, "--ord").and_then(|v| v.parse::<u64>().ok()) {
                let label = app.set_cursor_ord(id, ord)?;
                println!("cursor: ord {ord} (p. {label})");
            } else {
                let label = args
                    .get(1)
                    .cloned()
                    .ok_or_else(|| anyhow!("cursor label required"))?;
                let applied = app.set_cursor_by_label(id, &label)?;
                println!("cursor: p. {applied}");
            }
            Ok(())
        }
        "search" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let top: usize = take_flag(&mut args, "--top")
                .and_then(|v| v.parse().ok())
                .unwrap_or(5);
            let json = take_switch(&mut args, "--json");
            let query = args[1..].join(" ");
            ensure!(!query.trim().is_empty(), "search query required");
            let app = open_app()?;
            let hits = app.search(id, &query, top)?;
            if json {
                let value: Vec<_> = hits
                    .iter()
                    .map(|c| {
                        serde_json::json!({
                            "chunk_id": c.id, "label": c.label, "heading_path": c.heading_path,
                            "kind": c.kind, "ord_start": c.ord_start, "ord_end": c.ord_end,
                            "text": c.text,
                        })
                    })
                    .collect();
                println!("{}", serde_json::to_string_pretty(&value)?);
                return Ok(());
            }
            for hit in hits {
                let snippet: String = hit.text.chars().take(180).collect();
                println!(
                    "[chunk {} p. {} · {}]\n{}\n",
                    hit.id,
                    hit.label,
                    hit.heading_path,
                    snippet.trim()
                );
            }
            Ok(())
        }
        "ask" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let session = take_flag(&mut args, "--session").and_then(|v| v.parse::<i64>().ok());
            let level = take_flag(&mut args, "--level").and_then(|v| v.parse::<u8>().ok());
            let runtime = take_flag(&mut args, "--runtime");
            let override_ = take_switch(&mut args, "--override");
            if take_switch(&mut args, "--show-me-anyway") {
                // alias for --override
            }
            let json = take_switch(&mut args, "--json");
            let question = args[1..].join(" ");
            ensure!(!question.trim().is_empty(), "question required");
            let app = open_app()?;
            let level = if override_ {
                Some(5)
            } else {
                level.map(|v| v.min(4))
            };
            let result = app.ask(id, session, &question, level, runtime.as_deref())?;
            if json {
                println!("{}", serde_json::to_string_pretty(&result)?);
                return Ok(());
            }
            println!("{}", result.rendered);
            eprintln!(
                "— level {} · {} · intent {} · session {} · cursor p. {}",
                result.level, result.source, result.intent, result.session_id, result.cursor_label
            );
            if let Some(reasons) = &result.rejected {
                eprintln!("note: unverified parts of the generated hint were dropped:");
                for reason in reasons {
                    eprintln!("  - {reason}");
                }
            }
            Ok(())
        }
        "search-chats" => {
            let json = take_switch(&mut args, "--json");
            let book_id = take_flag(&mut args, "--book").and_then(|v| v.parse::<i64>().ok());
            let query = args.join(" ");
            ensure!(!query.trim().is_empty(), "search query required");
            let app = open_app()?;
            let hits = app.search_messages(book_id, &query)?;
            if json {
                let value: Vec<_> = hits
                    .iter()
                    .map(|(mid, sid, role, snippet, _body)| {
                        serde_json::json!({"message_id": mid, "session_id": sid, "role": role, "snippet": snippet})
                    })
                    .collect();
                println!("{}", serde_json::to_string_pretty(&value)?);
            } else {
                for (mid, sid, role, snippet, _) in &hits {
                    println!("[msg {mid} · session {sid} · {role}] {snippet}");
                }
            }
            Ok(())
        }
        "edit-message" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("message id required"))?;
            let body = args[1..].join(" ");
            ensure!(!body.trim().is_empty(), "new body required");
            let app = open_app()?;
            app.edit_message(id, &body)?;
            println!("message {id} updated");
            Ok(())
        }
        "pin" => {
            let session_id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("session id required"))?;
            let chunk_id: i64 = args
                .get(1)
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("chunk id required"))?;
            let note = take_flag(&mut args, "--note").unwrap_or_default();
            let app = open_app()?;
            let pin_id = app.pin_citation(session_id, chunk_id, None, &note)?;
            println!("pin {pin_id} (session {session_id} · chunk {chunk_id})");
            Ok(())
        }
        "pins" => {
            let session_id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("session id required"))?;
            let app = open_app()?;
            for (id, chunk_id, label, quote, note) in app.pins(session_id)? {
                println!(
                    "#{id} chunk {chunk_id} p. {label} \"{}\" {}",
                    quote.chars().take(80).collect::<String>(),
                    note
                );
            }
            Ok(())
        }
        "unpin" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("pin id required"))?;
            let app = open_app()?;
            app.unpin(id)?;
            println!("pin {id} removed");
            Ok(())
        }
        "branch" => {
            let session_id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("session id required"))?;
            let upto = take_flag(&mut args, "--upto").and_then(|v| v.parse::<i64>().ok());
            let app = open_app()?;
            let branch_id = app.branch_session(session_id, upto)?;
            println!("branch session {branch_id} (from {session_id})");
            Ok(())
        }
        "transcribe-figure" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let ord: u64 = args
                .get(1)
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("page ord required"))?;
            let app = open_app()?;
            let text = app.transcribe_figure(id, ord)?;
            println!("{text}");
            Ok(())
        }
        "export-notes" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            let notes = app.export_notes(id)?;
            if let Some(out) = take_flag(&mut args, "--out") {
                std::fs::write(&out, &notes)?;
                println!("wrote {out}");
            } else {
                print!("{notes}");
            }
            Ok(())
        }
        "sessions" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            for (session_id, title, created) in app.sessions(id)? {
                println!("#{session_id} {created} {title}");
            }
            Ok(())
        }
        "memory" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            app.refresh_memory(id)?;
            print!(
                "{}",
                std::fs::read_to_string(app.paths().master_memory_path())?
            );
            Ok(())
        }
        "pref" => {
            let app = open_app()?;
            match args.first().map(String::as_str) {
                Some("set") => {
                    let key = args
                        .get(1)
                        .cloned()
                        .ok_or_else(|| anyhow!("pref key required"))?;
                    let value = args[2..].join(" ");
                    ensure!(!value.is_empty(), "pref value required");
                    app.set_pref(&key, &value)?;
                    println!("{key} = {value}");
                }
                _ => {
                    let prefs = app.prefs()?;
                    let mut keys: Vec<_> = prefs.keys().collect();
                    keys.sort();
                    for key in keys {
                        println!("{key} = {}", prefs[key]);
                    }
                }
            }
            Ok(())
        }
        "forget-mastery" => {
            let id = args
                .first()
                .ok_or_else(|| anyhow!("book ID required"))?
                .parse::<i64>()?;
            let concept = args[1..].join(" ");
            ensure!(!concept.trim().is_empty(), "concept name required");
            ensure!(
                open_app()?.forget_mastery(id, &concept)?,
                "unknown concept {concept}"
            );
            println!("Cleared learner mastery for {concept} across books.");
            Ok(())
        }
        "review" => {
            let id = args
                .first()
                .ok_or_else(|| anyhow!("book ID required"))?
                .parse::<i64>()?;
            let reviews = open_app()?.review_queue(id)?;
            if reviews.is_empty() {
                println!("No concepts are due for review.");
            }
            for (concept, label) in reviews {
                println!("{concept} [{label}]");
            }
            Ok(())
        }
        "assess" => {
            let correct = if take_switch(&mut args, "--correct") {
                true
            } else if take_switch(&mut args, "--wrong") {
                false
            } else {
                return Err(anyhow!("assess needs --correct or --wrong"));
            };
            let book_id = take_flag(&mut args, "--book").and_then(|v| v.parse::<i64>().ok());
            let concept = args.join(" ");
            ensure!(!concept.trim().is_empty(), "concept name required");
            let app = open_app()?;
            let (p_known, status) = app.assess(&concept, correct, book_id)?;
            println!("{concept}: p={p_known:.2} ({status})");
            Ok(())
        }
        "bench" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let json = take_switch(&mut args, "--json");
            let samples: usize = take_flag(&mut args, "--samples")
                .and_then(|v| v.parse().ok())
                .unwrap_or(64);
            let app = open_app()?;
            let report = app.bench(id, samples)?;
            if json {
                println!("{}", serde_json::to_string_pretty(&report)?);
            } else {
                println!("embedder: {}", report.embedder);
                println!(
                    "embed   {:>4} texts {:>7.1}s {:>8.1}/s",
                    report.embed.items, report.embed.secs, report.embed.per_sec
                );
                println!(
                    "rerank  {:>4} pairs {:>7.1}s {:>8.1}/s",
                    report.rerank.items, report.rerank.secs, report.rerank.per_sec
                );
                match &report.guard {
                    Some(g) => println!(
                        "guard   {:>4} pairs {:>7.1}s {:>8.1}/s",
                        g.items, g.secs, g.per_sec
                    ),
                    None => println!(
                        "guard   skipped ({})",
                        report.guard_skipped.as_deref().unwrap_or("")
                    ),
                }
                println!("search  avg {:.0} ms (top-5, warm)", report.search_avg_ms);
                println!(
                    "recall  @5 {:.2}  @10 {:.2}  ({} chunk-derived queries)",
                    report.recall_at_5, report.recall_at_10, report.recall_evaluated
                );
            }
            Ok(())
        }
        "extract-concepts" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            let added = app.extract_concepts(id)?;
            println!("added {added} concepts");
            Ok(())
        }
        "concepts" => {
            let id: i64 = args
                .first()
                .and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow!("book id required"))?;
            let app = open_app()?;
            let graph = app.concept_graph();
            let all = app.concepts(id)?;
            let name_of: std::collections::HashMap<i64, String> =
                all.iter().map(|c| (c.id, c.name.clone())).collect();
            for concept in &all {
                println!(
                    "p. {:<8} {:<40} p_known={:.2} obs={} hints={}",
                    concept.introduced_label,
                    concept.name,
                    concept.p_known,
                    concept.observations,
                    concept.hints_needed
                );
                let prereqs: Vec<String> = graph
                    .iter()
                    .filter(|(cid, _)| *cid == concept.id)
                    .filter_map(|(_, pid)| name_of.get(pid).cloned())
                    .collect();
                let unlocks: Vec<String> = graph
                    .iter()
                    .filter(|(_, pid)| *pid == concept.id)
                    .filter_map(|(cid, _)| name_of.get(cid).cloned())
                    .collect();
                if !prereqs.is_empty() {
                    println!("           requires: {}", prereqs.join(", "));
                }
                if !unlocks.is_empty() {
                    println!("           unlocks: {}", unlocks.join(", "));
                }
            }
            Ok(())
        }
        "gpu" => {
            let app = open_app()?;
            println!("{}", app.gpu_status());
            Ok(())
        }
        "rpc" => {
            let method = args
                .first()
                .cloned()
                .ok_or_else(|| anyhow!("rpc method required"))?;
            let params: serde_json::Value = args
                .get(1)
                .map(|s| serde_json::from_str(s))
                .transpose()?
                .unwrap_or_else(|| json!({}));
            let paths = BookPaths::from_env();
            let result = daemon::rpc(&paths.socket_path(), &method, params)?;
            println!("{}", serde_json::to_string_pretty(&result)?);
            Ok(())
        }
        other => Err(anyhow!("unknown command '{other}'\n\n{}", usage())),
    }
}
