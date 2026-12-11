//! Unix-socket JSON-RPC daemon.
//!
//! One JSON object per line in each direction:
//! request  `{"id":1,"method":"chat.ask","params":{...}}`
//! response `{"id":1,"result":{...}}` or `{"id":1,"error":{"message":...}}`
//!
//! The socket lives in `$XDG_RUNTIME_DIR/apos-book.sock` (0600). The
//! Quickshell frontend (next milestone) and the `apos-book rpc`
//! subcommand both speak this protocol; the CLI otherwise talks to the
//! library directly.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use serde_json::{Value, json};

use crate::book_tutor::service::App;

pub fn serve(app: Arc<App>) -> Result<()> {
    let socket = app.paths().socket_path();
    if let Some(parent) = socket.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if socket.exists() {
        std::fs::remove_file(&socket)?;
    }
    let listener =
        UnixListener::bind(&socket).with_context(|| format!("binding {}", socket.display()))?;
    std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o600))?;
    tracing::info!("listening on {}", socket.display());
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                let app = app.clone();
                std::thread::spawn(move || {
                    if let Err(err) = handle_connection(stream, &app) {
                        tracing::warn!("connection error: {err:#}");
                    }
                });
            }
            Err(err) => tracing::warn!("accept error: {err}"),
        }
    }
    Ok(())
}

fn handle_connection(stream: UnixStream, app: &App) -> Result<()> {
    let mut writer = stream.try_clone()?;
    let reader = BufReader::new(stream);
    for line in reader.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let request: Value = match serde_json::from_str(&line) {
            Ok(value) => value,
            Err(err) => {
                write_response(
                    &mut writer,
                    json!({"id": null, "error": {"message": format!("bad JSON: {err}")}}),
                )?;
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
        let response = match dispatch(app, &method, &params) {
            Ok(result) => json!({"id": id, "result": result}),
            Err(message) => json!({"id": id, "error": {"message": message}}),
        };
        write_response(&mut writer, response)?;
    }
    Ok(())
}

fn write_response(writer: &mut impl Write, value: Value) -> Result<()> {
    writer.write_all(value.to_string().as_bytes())?;
    writer.write_all(b"\n")?;
    writer.flush()?;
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
    let run = |app: &App| -> Result<Value> {
        match method {
            "ping" => Ok(json!({
                "pong": true,
                "version": env!("CARGO_PKG_VERSION"),
            })),
            "books.list" => {
                let books = app.books()?;
                Ok(json!(
                    books
                        .iter()
                        .map(|b| json!({
                            "id": b.id, "title": b.title, "author": b.author,
                            "format": b.format, "current_ord": b.current_ord, "offset": b.offset, "domain": b.domain,
                            "anchors": b.anchor_count, "chunks": b.chunk_count,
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
            "book.ingest" => {
                let path = Path::new(param_str(params, "path")?);
                let report = app.ingest_with(
                    path,
                    opt_str(params, "title"),
                    opt_str(params, "author"),
                    params
                        .get("force")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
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
            "chat.ask" => {
                let book_id = param_i64(params, "book_id")?;
                let session_id = params.get("session_id").and_then(Value::as_i64);
                let message = param_str(params, "message")?;
                let level = params.get("level").and_then(Value::as_u64).map(|v| v as u8);
                let runtime = opt_str(params, "runtime");
                let result = app.ask(book_id, session_id, message, level, runtime)?;
                Ok(json!({
                    "session_id": result.session_id,
                    "level": result.level,
                    "intent": result.intent,
                    "source": result.source,
                    "cursor_label": result.cursor_label,
                    "rejected": result.rejected,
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
                            "kind": c.kind, "ord_start": c.ord_start, "ord_end": c.ord_end,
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
            "sessions.messages" => {
                let session_id = param_i64(params, "session_id")?;
                let messages = app.session_messages(session_id)?;
                Ok(json!(messages
                    .iter()
                    .map(|(role, body, level)| json!({"role": role, "body": body, "level": level}))
                    .collect::<Vec<_>>()))
            }
            "memory.inspect" => {
                let book_id = param_i64(params, "book_id")?;
                let store_book = app.book(book_id)?;
                let _ = store_book;
                app.refresh_memory(book_id)?;
                let markdown =
                    std::fs::read_to_string(app.paths().master_memory_path()).unwrap_or_default();
                Ok(
                    json!({"markdown": markdown, "path": app.paths().master_memory_path().to_string_lossy()}),
                )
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
                Ok(json!(
                    concepts
                        .iter()
                        .map(|c| json!({
                            "id": c.id, "name": c.name, "introduced_ord": c.introduced_ord,
                            "introduced_label": c.introduced_label, "p_known": c.p_known,
                            "observations": c.observations,
                        }))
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
            "gpu.status" => Ok(app.gpu_status()),
            _ => Err(anyhow!("unknown method '{method}'")),
        }
    };
    run(app).map_err(|err| format!("{err:#}"))
}

/// One-shot RPC client used by `apos-book rpc` (and later by Quickshell
/// through the CLI). Reads exactly one response line.
pub fn rpc(socket: &Path, method: &str, params: Value) -> Result<Value> {
    let mut stream = UnixStream::connect(socket)
        .with_context(|| format!("connecting to {}", socket.display()))?;
    let request = json!({"id": 1, "method": method, "params": params});
    stream.write_all(request.to_string().as_bytes())?;
    stream.write_all(b"\n")?;
    stream.flush()?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    use std::io::BufRead as _;
    reader.read_line(&mut line)?;
    let response: Value = serde_json::from_str(line.trim()).context("parsing daemon response")?;
    if let Some(err) = response.get("error") {
        return Err(anyhow!(
            "{}",
            err.get("message")
                .and_then(Value::as_str)
                .unwrap_or("daemon error")
        ));
    }
    Ok(response.get("result").cloned().unwrap_or(Value::Null))
}
