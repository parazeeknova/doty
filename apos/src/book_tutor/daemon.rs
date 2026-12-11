//! Unix-socket JSON-RPC daemon (tokio).
//!
//! One JSON object per line in each direction:
//! request  `{"id":1,"method":"chat.ask","params":{...}}`
//! response `{"id":1,"result":{...}}` or `{"id":1,"error":{"message":...}}`
//!
//! Long operations (`chat.ask`, `book.ingest`, `book.activate`) accept `"stream": true`:
//! progress arrives as `{"id":..,"event":"progress","stage":"embedding",
//! "data":{...}}` lines followed by the single final response. Staged
//! tokens are never streamed unverified; progress is phase-level only.
//!
//! Sockets: `$XDG_RUNTIME_DIR/apostrophe-tutor.sock` (primary, 0600)
//! plus the legacy alias `apos-book.sock`. A background watchdog
//! unloads the GPU tutor after the idle timeout even when no requests
//! arrive, returning VRAM to the OS. Blocking model work runs on
//! `spawn_blocking` so one slow query never stalls the accept loop,
//! and a panicking dispatch becomes an error response, not a crash.

use std::io::{BufRead, BufReader, Write as _};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result, anyhow};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt};

use crate::book_tutor::service::{App, ProgressFn};

pub fn serve(app: Arc<App>) -> Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .context("building tokio runtime")?;
    runtime.block_on(run(app))
}

async fn bind_socket(path: &Path) -> Result<tokio::net::UnixListener> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if path.exists() {
        std::fs::remove_file(path)?;
    }
    let listener = tokio::net::UnixListener::bind(path)
        .with_context(|| format!("binding {}", path.display()))?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    Ok(listener)
}

async fn run(app: Arc<App>) -> Result<()> {
    let primary_path: PathBuf = app.paths().socket_path();
    let alias_path: PathBuf = app.paths().socket_alias_path();
    let primary = bind_socket(&primary_path).await?;
    let alias = if alias_path != primary_path {
        match bind_socket(&alias_path).await {
            Ok(listener) => Some(listener),
            Err(err) => {
                tracing::warn!("alias socket unavailable: {err:#}");
                None
            }
        }
    } else {
        None
    };
    tracing::info!(
        "listening on {} (alias {})",
        primary_path.display(),
        alias_path.display()
    );

    // GPU/CPU watchdog: proactive unload, not just on-next-request.
    {
        let watchdog_app = app.clone();
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(Duration::from_secs(10));
            loop {
                tick.tick().await;
                let a = watchdog_app.clone();
                let _ = tokio::task::spawn_blocking(move || a.maybe_unload_idle()).await;
            }
        });
    }
    {
        let watchdog_app = app.clone();
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(Duration::from_millis(500));
            loop {
                tick.tick().await;
                let app = watchdog_app.clone();
                let _ = tokio::task::spawn_blocking(move || app.yield_idle_gpu()).await;
            }
        });
    }

    crate::book_tutor::library::start(app.clone()).context("starting book library watcher")?;

    loop {
        tokio::select! {
            res = primary.accept() => {
                match res {
                    Ok((stream, _)) => {
                        let app = app.clone();
                        tokio::spawn(async move {
                            if let Err(err) = handle_connection(stream, app).await {
                                tracing::warn!("connection error: {err:#}");
                            }
                        });
                    }
                    Err(err) => tracing::warn!("accept error: {err}"),
                }
            }
            res = async { match &alias { Some(l) => l.accept().await, None => std::future::pending().await } } => {
                match res {
                    Ok((stream, _)) => {
                        let app = app.clone();
                        tokio::spawn(async move {
                            if let Err(err) = handle_connection(stream, app).await {
                                tracing::warn!("connection error: {err:#}");
                            }
                        });
                    }
                    Err(err) => tracing::warn!("alias accept error: {err}"),
                }
            }
        }
    }
}

async fn handle_connection(stream: tokio::net::UnixStream, app: Arc<App>) -> Result<()> {
    let (reader, mut writer) = stream.into_split();
    let mut lines = tokio::io::BufReader::new(reader).lines();
    while let Some(line) = lines.next_line().await? {
        if line.trim().is_empty() {
            continue;
        }
        let request: Value = match serde_json::from_str(&line) {
            Ok(value) => value,
            Err(err) => {
                write_json_line(
                    &mut writer,
                    &json!({"id": null, "error": {"message": format!("bad JSON: {err}")}}),
                )
                .await?;
                continue;
            }
        };
        let id = request.get("id").cloned().unwrap_or(Value::Null);
        let method = request
            .get("method")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        let params = request.get("params").cloned().unwrap_or(json!({}));
        let streaming = params
            .get("stream")
            .and_then(Value::as_bool)
            .unwrap_or(false)
            && matches!(
                method.as_str(),
                "chat.ask" | "book.ingest" | "book.activate"
            );

        if streaming {
            let (tx, mut rx) = tokio::sync::mpsc::channel::<Value>(64);
            let progress_tx = tx.clone();
            let app2 = app.clone();
            let method2 = method.clone();
            let params2 = params.clone();
            let id2 = id.clone();
            let mut join = tokio::task::spawn_blocking(move || {
                let progress = move |stage: &str, data: Value| {
                    let _ = progress_tx.blocking_send(
                        json!({"id": id2, "event": "progress", "stage": stage, "data": data}),
                    );
                };
                dispatch_progress(&app2, &method2, &params2, Some(&progress))
            });
            drop(tx);
            // definitely assigned before every break out of the loop
            let finished: Option<std::result::Result<Value, String>>;
            loop {
                tokio::select! {
                    maybe = rx.recv() => {
                        match maybe {
                            Some(event) => write_json_line(&mut writer, &event).await?,
                            None => {
                                // producer finished; fall through to join
                                match &mut join {
                                    j => match j.await {
                                        Ok(r) => { finished = Some(r); break; }
                                        Err(e) => { finished = Some(Err(format!("daemon task panicked: {e}"))); break; }
                                    }
                                }
                            }
                        }
                    }
                    res = &mut join => {
                        match res {
                            Ok(r) => finished = Some(r),
                            Err(e) => finished = Some(Err(format!("daemon task panicked: {e}"))),
                        }
                        break;
                    }
                }
            }
            let response = match finished {
                Some(Ok(result)) => json!({"id": id, "result": result}),
                Some(Err(message)) => json!({"id": id, "error": {"message": message}}),
                None => json!({"id": id, "error": {"message": "internal: no result"}}),
            };
            maybe_spawn_post_turn(&app, &method, &params, &response);
            write_json_line(&mut writer, &response).await?;
        } else {
            let app2 = app.clone();
            let method2 = method.clone();
            let params2 = params.clone();
            let joined = tokio::task::spawn_blocking(move || {
                dispatch_progress(&app2, &method2, &params2, None)
            })
            .await;
            let response = match joined {
                Ok(Ok(result)) => json!({"id": id, "result": result}),
                Ok(Err(message)) => json!({"id": id, "error": {"message": message}}),
                Err(e) => {
                    json!({"id": id, "error": {"message": format!("daemon task panicked: {e}")}})
                }
            };
            maybe_spawn_post_turn(&app, &method, &params, &response);
            write_json_line(&mut writer, &response).await?;
        }
    }
    Ok(())
}

/// After a chat.ask completes, fire the optional 0.8B post-turn memory
/// classifier on a blocking task. Fire-and-forget: failures are logged,
/// never surfaced to the answered request.
fn maybe_spawn_post_turn(app: &Arc<App>, method: &str, params: &Value, response: &Value) {
    if method != "chat.ask" || !app.post_turn_llm_enabled() {
        return;
    }
    let Some(session_id) = response["result"]["session_id"].as_i64() else {
        return;
    };
    let Some(book_id) = params.get("book_id").and_then(Value::as_i64) else {
        return;
    };
    let app = app.clone();
    tokio::spawn(async move {
        let joined =
            tokio::task::spawn_blocking(move || app.post_turn_llm_update(session_id, book_id))
                .await;
        match joined {
            Ok(Ok(applied)) => {
                tracing::info!("post-turn memory update applied {applied} transitions")
            }
            Ok(Err(err)) => tracing::warn!("post-turn memory update failed: {err:#}"),
            Err(e) => tracing::warn!("post-turn task panicked: {e}"),
        }
    });
}

type WriteHalf = tokio::net::unix::OwnedWriteHalf;

async fn write_json_line(writer: &mut WriteHalf, value: &Value) -> Result<()> {
    writer.write_all(value.to_string().as_bytes()).await?;
    writer.write_all(b"\n").await?;
    writer.flush().await?;
    Ok(())
}

fn param_i64(params: &Value, key: &str) -> Result<i64> {
    params
        .get(key)
        .and_then(Value::as_i64)
        .ok_or_else(|| anyhow!("missing integer param '{key}'"))
}

fn param_str<'a>(params: &'a Value, key: &str) -> Result<&'a str> {
    params
        .get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("missing string param '{key}'"))
}

fn opt_str<'a>(params: &'a Value, key: &str) -> Option<&'a str> {
    params.get(key).and_then(Value::as_str)
}

pub fn dispatch(app: &App, method: &str, params: &Value) -> std::result::Result<Value, String> {
    dispatch_progress(app, method, params, None)
}

pub fn dispatch_progress(
    app: &App,
    method: &str,
    params: &Value,
    progress: Option<ProgressFn<'_>>,
) -> std::result::Result<Value, String> {
    let run = |app: &App| -> Result<Value> {
        match method {
            "ping" => Ok(json!({
                "pong": true,
                "version": env!("CARGO_PKG_VERSION"),
            })),
            "books.list" => {
                let indexed = params.get("indexed").and_then(Value::as_bool) == Some(true);
                let books = if indexed {
                    app.books()?
                } else {
                    app.active_books()?
                };
                Ok(json!(
                    books
                        .iter()
                        .filter(|b| !indexed || b.anchor_count > 0 && b.chunk_count > 0)
                        .map(|b| json!({
                            "id": b.id, "title": b.title, "author": b.author,
                            "format": b.format, "current_ord": b.current_ord, "offset": b.offset, "domain": b.domain,
                            "anchors": b.anchor_count, "chunks": b.chunk_count, "source_path": b.source_path,
                        }))
                        .collect::<Vec<_>>()
                ))
            }
            "book.info" => {
                let book_id = param_i64(params, "book_id")?;
                let book = app.book(book_id)?;
                let anchors = app.anchors(book_id)?;
                Ok(json!({
                    "id": book.id, "title": book.title, "author": book.author,
                    "format": book.format, "source_path": book.source_path,
                    "current_ord": book.current_ord,
                    "anchors": anchors.iter().map(|(ord, label)| json!({"ord": ord, "label": label})).collect::<Vec<_>>(),
                }))
            }
            "book.page" => {
                let book_id = param_i64(params, "book_id")?;
                let ord = params
                    .get("ord")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| anyhow!("missing integer param 'ord'"))?;
                if params.get("rich").and_then(Value::as_bool) == Some(true) {
                    app.reader_page(book_id, ord)
                } else {
                    app.page_text(book_id, ord)
                }
            }
            "book.page_previews" => {
                let book_id = param_i64(params, "book_id")?;
                let ords = params
                    .get("ords")
                    .and_then(Value::as_array)
                    .filter(|ords| ords.len() <= 20)
                    .ok_or_else(|| anyhow!("ords must be an array of at most 20 page ordinals"))?
                    .iter()
                    .map(|ord| {
                        ord.as_u64()
                            .filter(|ord| *ord > 0 && i64::try_from(*ord).is_ok())
                            .ok_or_else(|| anyhow!("page ordinals must be positive integers"))
                    })
                    .collect::<Result<Vec<_>>>()?;
                let previews = app.page_previews(book_id, &ords)?;
                Ok(json!(
                    previews
                        .into_iter()
                        .map(|(ord, text)| json!({"ord": ord, "text": text}))
                        .collect::<Vec<_>>()
                ))
            }
            "book.reference" => app.reference_location(
                param_i64(params, "book_id")?,
                param_i64(params, "chunk_id")?,
                param_str(params, "quote")?,
            ),
            "book.ingest" | "book.activate" => {
                let path = Path::new(param_str(params, "path")?);
                let report = app.ingest_with_progress(
                    path,
                    opt_str(params, "title"),
                    opt_str(params, "author"),
                    params
                        .get("force")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                    progress,
                )?;
                Ok(json!({
                    "book_id": report.book.id, "title": report.book.title,
                    "anchors": report.anchors, "chunks": report.chunks,
                    "parents": report.parents, "concepts": report.concepts,
                    "warnings": report.warnings, "seconds": report.seconds,
                }))
            }
            "book.calibrate" => {
                let book_id = param_i64(params, "book_id")?;
                let printed = param_i64(params, "printed")?;
                let ord = params
                    .get("ord")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| anyhow!("missing integer param 'ord'"))?;
                let offset = app.calibrate(book_id, printed, ord)?;
                Ok(json!({"offset": offset}))
            }
            "cursor.set" => {
                let book_id = param_i64(params, "book_id")?;
                if let Some(ord) = params.get("ord").and_then(Value::as_u64) {
                    let label = app.set_cursor_ord(book_id, ord)?;
                    Ok(json!({"ord": ord, "label": label}))
                } else {
                    let label = param_str(params, "label")?;
                    let applied = app.set_cursor_by_label(book_id, label)?;
                    let (ord, _) = app.cursor(book_id)?;
                    Ok(json!({"ord": ord, "label": applied}))
                }
            }
            "cursor.get" => {
                let book_id = param_i64(params, "book_id")?;
                let (ord, label) = app.cursor(book_id)?;
                Ok(json!({"ord": ord, "label": label}))
            }
            "book.reviews" => {
                let book_id = param_i64(params, "book_id")?;
                Ok(json!(
                    app.review_queue(book_id)?
                        .into_iter()
                        .map(|(concept, label)| { json!({"concept": concept, "label": label}) })
                        .collect::<Vec<_>>()
                ))
            }
            "chat.ask" => {
                let book_id = param_i64(params, "book_id")?;
                let session_id = params.get("session_id").and_then(Value::as_i64);
                let message = param_str(params, "message")?;
                let level = if params.get("override").and_then(Value::as_bool) == Some(true) {
                    Some(5)
                } else {
                    params
                        .get("level")
                        .and_then(Value::as_u64)
                        .map(|v| v.min(4) as u8)
                };
                let runtime = opt_str(params, "runtime");
                let result =
                    app.ask_with_progress(book_id, session_id, message, level, runtime, progress)?;
                Ok(json!({
                    "session_id": result.session_id,
                    "level": result.level,
                    "intent": result.intent,
                    "source": result.source,
                    "cursor_label": result.cursor_label,
                    "rejected": result.rejected,
                    "confidence": result.confidence,
                    "abstained": result.abstained,
                    "rendered": result.rendered,
                    "hint": result.hint,
                }))
            }
            "search" => {
                let book_id = param_i64(params, "book_id")?;
                let query = param_str(params, "query")?;
                let top = params.get("top").and_then(Value::as_u64).unwrap_or(5) as usize;
                let hits = app.search(book_id, query, top)?;
                Ok(json!(
                    hits.iter()
                        .map(|c| json!({
                            "chunk_id": c.id, "label": c.label, "heading_path": c.heading_path,
                            "kind": c.kind, "ord_start": c.ord_start, "ord_end": c.ord_end, "chapter_idx": c.chapter_idx, "char_start": c.char_start, "char_end": c.char_end, "summary": c.summary,
                            "text": c.text,
                        }))
                        .collect::<Vec<_>>()
                ))
            }
            "chats.search" => {
                let query = param_str(params, "query")?;
                let book_id = params.get("book_id").and_then(Value::as_i64);
                let hits = app.search_messages(book_id, query)?;
                Ok(json!(
                    hits.iter()
                        .map(|(mid, sid, role, snippet, body)| json!({
                            "message_id": mid, "session_id": sid, "role": role,
                            "snippet": snippet, "body": body,
                        }))
                        .collect::<Vec<_>>()
                ))
            }
            "messages.edit" => {
                let message_id = param_i64(params, "message_id")?;
                let body = param_str(params, "body")?;
                app.edit_message(message_id, body)?;
                Ok(json!({"ok": true}))
            }
            "messages.pin" => {
                let session_id = param_i64(params, "session_id")?;
                let chunk_id = param_i64(params, "chunk_id")?;
                let pin_id = app.pin_citation(
                    session_id,
                    chunk_id,
                    opt_str(params, "quote"),
                    opt_str(params, "note").unwrap_or(""),
                )?;
                Ok(json!({"pin_id": pin_id}))
            }
            "messages.unpin" => {
                let pin_id = param_i64(params, "pin_id")?;
                app.unpin(pin_id)?;
                Ok(json!({"ok": true}))
            }
            "messages.pins" => {
                let session_id = param_i64(params, "session_id")?;
                let pins = app.pins(session_id)?;
                Ok(json!(
                    pins.iter()
                        .map(|(id, chunk_id, label, quote, note)| json!({
                            "pin_id": id, "chunk_id": chunk_id, "label": label,
                            "quote": quote, "note": note,
                        }))
                        .collect::<Vec<_>>()
                ))
            }
            "sessions.branch" => {
                let session_id = param_i64(params, "session_id")?;
                let upto = params.get("upto_message_id").and_then(Value::as_i64);
                let branch_id = app.branch_session(session_id, upto)?;
                Ok(json!({"session_id": branch_id}))
            }
            "sessions.list" => {
                let book_id = param_i64(params, "book_id")?;
                let sessions = app.sessions(book_id)?;
                Ok(json!(sessions
                    .iter()
                    .map(|(id, title, created)| json!({"id": id, "title": title, "created_at": created}))
                    .collect::<Vec<_>>()))
            }
            "sessions.new" => {
                let book_id = param_i64(params, "book_id")?;
                let title = opt_str(params, "title").unwrap_or("");
                let id = app.new_session(book_id, title)?;
                Ok(json!({"session_id": id}))
            }
            "sessions.delete" => {
                let book_id = param_i64(params, "book_id")?;
                let session_id = param_i64(params, "session_id")?;
                Ok(json!({"deleted": app.delete_session(book_id, session_id)?}))
            }
            "sessions.messages" => {
                let session_id = param_i64(params, "session_id")?;
                let messages = app.session_messages(session_id)?;
                Ok(json!(messages
                    .iter()
                    .map(|(role, body, citations_json, level)| {
                        let citations: Value =
                            serde_json::from_str(citations_json).unwrap_or_else(|_| json!([]));
                        json!({"role": role, "body": body, "level": level, "citations": citations})
                    })
                    .collect::<Vec<_>>()))
            }
            "memory.inspect" => {
                let book_id = param_i64(params, "book_id")?;
                let book = app.book(book_id)?;
                app.refresh_memory(book_id)?;
                let markdown =
                    std::fs::read_to_string(app.paths().master_memory_path()).unwrap_or_default();
                let concepts = app.concepts(book_id)?;
                Ok(json!({
                    "markdown": markdown,
                    "path": app.paths().master_memory_path().to_string_lossy(),
                    "state": {
                        "book": {
                            "id": book.id, "title": book.title, "author": book.author,
                            "format": book.format, "domain": book.domain,
                            "current_ord": book.current_ord, "offset": book.offset,
                        },
                        "preferences": app.prefs()?,
                        "concepts": concepts.iter().map(|c| json!({
                            "id": c.id, "name": c.name, "introduced_label": c.introduced_label,
                            "p_known": c.p_known, "observations": c.observations,
                            "hints_needed": c.hints_needed, "last_level": c.last_level,
                            "misconception": c.misconception,
                        })).collect::<Vec<_>>(),
                    }
                }))
            }
            "pref.set" => {
                let key = param_str(params, "key")?;
                let value = param_str(params, "value")?;
                app.set_pref(key, value)?;
                Ok(json!({"ok": true}))
            }
            "pref.list" => Ok(json!(app.prefs()?)),
            "mastery.assess" => {
                let concept = param_str(params, "concept")?;
                let correct = params
                    .get("correct")
                    .and_then(Value::as_bool)
                    .ok_or_else(|| anyhow!("missing bool param 'correct'"))?;
                let book_id = params.get("book_id").and_then(Value::as_i64);
                let (p_known, status) = app.assess(concept, correct, book_id)?;
                Ok(json!({"p_known": p_known, "status": status}))
            }
            "concepts.extract" => {
                let book_id = param_i64(params, "book_id")?;
                let added = app.extract_concepts(book_id)?;
                Ok(json!({"added": added}))
            }
            "concepts.list" => {
                let book_id = param_i64(params, "book_id")?;
                let concepts = app.concepts(book_id)?;
                let edges = app.concept_graph();
                let name_of: std::collections::HashMap<i64, String> =
                    concepts.iter().map(|c| (c.id, c.name.clone())).collect();
                let label_of: std::collections::HashMap<i64, String> = concepts
                    .iter()
                    .map(|c| (c.id, c.introduced_label.clone()))
                    .collect();
                Ok(json!(
                    concepts
                        .iter()
                        .map(|c| {
                            let prereqs: Vec<String> = edges
                                .iter()
                                .filter(|(concept, _)| *concept == c.id)
                                .filter_map(|(_, prereq)| name_of.get(prereq).cloned())
                                .collect();
                            let dependents: Vec<Value> = edges
                                .iter()
                                .filter(|(_, prereq)| *prereq == c.id)
                                .filter_map(|(concept, _)| {
                                    name_of.get(concept).map(|name| {
                                        json!({"name": name, "introduced_label": label_of.get(concept).cloned().unwrap_or_default()})
                                    })
                                })
                                .collect();
                            json!({
                                "id": c.id, "name": c.name, "introduced_ord": c.introduced_ord,
                                "introduced_label": c.introduced_label, "p_known": c.p_known,
                                "observations": c.observations,
                                "hints_needed": c.hints_needed, "last_level": c.last_level,
                                "misconception": c.misconception,
                                "prerequisites": prereqs,
                                "dependents": dependents,
                                "dependent_chapters": dependents.iter().filter_map(|d| d["introduced_label"].as_str().map(str::to_string)).collect::<Vec<_>>(),
                            })
                        })
                        .collect::<Vec<_>>()
                ))
            }
            "models.status" => {
                let statuses = app.models_status();
                Ok(json!(
                    statuses
                        .iter()
                        .map(|s| json!({
                            "stage": s.stage, "file": s.file, "present": s.present,
                            "verified": s.verified, "size": s.size,
                        }))
                        .collect::<Vec<_>>()
                ))
            }
            "models.download" => {
                let stage = opt_str(params, "stage").unwrap_or("all");
                app.download_models(stage)?;
                Ok(json!({"ok": true, "stage": stage}))
            }
            "figure.transcribe" => {
                let book_id = param_i64(params, "book_id")?;
                let ord = params
                    .get("ord")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| anyhow!("missing integer param 'ord'"))?;
                let text = app.transcribe_figure(book_id, ord)?;
                Ok(json!({"ord": ord, "text": text}))
            }
            "notes.export" => {
                let book_id = param_i64(params, "book_id")?;
                Ok(json!({"markdown": app.export_notes(book_id)?}))
            }
            "daemon.status" => Ok(app.daemon_status()),
            "daemon.warm" => {
                let state = app.warm()?;
                Ok(json!({"ok": true, "state": state}))
            }
            "gpu.status" => Ok(app.gpu_status()),
            _ => Err(anyhow!("unknown method '{method}'")),
        }
    };
    run(app).map_err(|err| format!("{err:#}"))
}

/// One-shot RPC client used by `apos-book rpc` (and later by Quickshell
/// through the CLI). Skips progress events, returns the final result.
pub fn rpc(socket: &Path, method: &str, params: Value) -> Result<Value> {
    let mut stream = UnixStream::connect(socket)
        .with_context(|| format!("connecting to {}", socket.display()))?;
    let request = json!({"id": 1, "method": method, "params": params});
    stream.write_all(request.to_string().as_bytes())?;
    stream.write_all(b"\n")?;
    stream.flush()?;
    let mut reader = BufReader::new(stream);
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 {
            return Err(anyhow!("daemon closed the connection without a response"));
        }
        let response: Value =
            serde_json::from_str(line.trim()).context("parsing daemon response")?;
        if response.get("event").is_some() {
            continue; // progress event; keep reading until the result
        }
        if let Some(err) = response.get("error") {
            return Err(anyhow!(
                "{}",
                err.get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("daemon error")
            ));
        }
        return Ok(response.get("result").cloned().unwrap_or(Value::Null));
    }
}
