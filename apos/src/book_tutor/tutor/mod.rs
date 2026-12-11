//! Tutor runtimes behind one trait.
//!
//! - `ExtractiveRuntime`: returns the prebuilt extractive hint (the
//!   book's own cited sentences). Always available, zero resources.
//! - `LlamaServerRuntime`: manages a `llama-server` child process with
//!   the Qwen3.5-4B GGUF from the unified model store (auto-downloaded
//!   on first use). Sleep = kill the child, which returns VRAM to 0.
//! - `MistralRsRuntime`: embedded mistral.rs (feature
//!   `book-tutor-mistralrs`); loads the same GGUF in-process and
//!   drops it on unload.
//!
//! Generation is deliberately non-streaming: the pipeline verifies the
//! complete hint (citations + guard) before anything reaches the user,
//! so there is never verified-after-the-fact streaming to retract.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, ensure};
use serde_json::{Value, json};

pub struct GenRequest {
    pub system: String,
    pub user: String,
    pub json_schema: Value,
    pub fallback_json: String,
    pub temperature: f32,
}

pub trait TutorRuntime: Send + Sync {
    fn generate(&self, req: &GenRequest) -> Result<String>;
    fn unload(&self) {}
    /// Pre-load the model without generating (widget focus pre-warm).
    fn warm(&self) -> Result<()> {
        Ok(())
    }
    fn status(&self) -> String {
        "stopped".to_string()
    }
    fn name(&self) -> &str;
}

pub struct ExtractiveRuntime;

impl TutorRuntime for ExtractiveRuntime {
    fn generate(&self, req: &GenRequest) -> Result<String> {
        Ok(req.fallback_json.clone())
    }
    fn name(&self) -> &str {
        "extractive"
    }
}

/// Embedded mistral.rs runtime (feature `book-tutor-mistralrs`).
/// Loads the Qwen3.5 GGUF from the unified model store in-process;
/// `unload` drops the model, returning VRAM/RAM to the OS. Without the
/// feature this type is an unavailable stub so `runtime=mistralrs`
/// fails loudly instead of silently falling back.
#[cfg(not(feature = "book-tutor-mistralrs"))]
pub struct MistralRsRuntime {
    #[allow(dead_code)]
    models_dir: PathBuf,
}

#[cfg(not(feature = "book-tutor-mistralrs"))]
impl MistralRsRuntime {
    pub fn new(models_dir: PathBuf) -> Self {
        Self { models_dir }
    }
}

#[cfg(not(feature = "book-tutor-mistralrs"))]
impl TutorRuntime for MistralRsRuntime {
    fn warm(&self) -> Result<()> {
        Err(anyhow!(
            "mistral.rs runtime is not compiled in; rebuild with --features book-tutor-mistralrs or use runtime=llama-server"
        ))
    }

    fn generate(&self, _req: &GenRequest) -> Result<String> {
        Err(anyhow!(
            "mistral.rs runtime is not compiled in; rebuild with --features book-tutor-mistralrs or use runtime=llama-server"
        ))
    }
    fn name(&self) -> &str {
        "mistralrs"
    }
}

#[cfg(feature = "book-tutor-mistralrs")]
pub struct MistralRsRuntime {
    models_dir: PathBuf,
    runtime: tokio::runtime::Runtime,
    model: Mutex<Option<mistralrs::Model>>,
}

#[cfg(feature = "book-tutor-mistralrs")]
impl MistralRsRuntime {
    pub fn new(models_dir: PathBuf) -> Self {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio runtime for mistral.rs");
        Self {
            models_dir,
            runtime,
            model: Mutex::new(None),
        }
    }

    fn ensure_loaded(&self) -> Result<()> {
        if self
            .model
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_some()
        {
            return Ok(());
        }
        crate::book_tutor::models::install(&self.models_dir, self.stage)?;
        let dir = self.models_dir.to_string_lossy().to_string();
        let file = crate::book_tutor::models::TUTOR_GGUF.to_string();
        // mistral.rs can panic (not error) on unsupported GGUF
        // architectures; never let that cross into the daemon.
        let model = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            self.runtime.block_on(async {
                mistralrs::GgufModelBuilder::new(dir, vec![file])
                    .with_paged_attn(
                        mistralrs::PagedAttentionMetaBuilder::default()
                            .build()
                            .map_err(|e| anyhow!("paged attention: {e}"))?,
                    )
                    .build()
                    .await
                    .map_err(|e| anyhow!("loading GGUF with mistral.rs: {e}"))
            })
        }))
        .map_err(|_| {
            anyhow!("mistral.rs panicked while loading the GGUF (unsupported architecture?)")
        })??;
        *self.model.lock().unwrap_or_else(|e| e.into_inner()) = Some(model);
        Ok(())
    }
}

#[cfg(feature = "book-tutor-mistralrs")]
impl TutorRuntime for MistralRsRuntime {
    fn warm(&self) -> Result<()> {
        self.ensure_loaded()
    }

    fn generate(&self, req: &GenRequest) -> Result<String> {
        self.ensure_loaded()?;
        let system = req.system.clone();
        let user = req.user.clone();
        let schema = req.json_schema.clone();
        let guard = self.model.lock().unwrap_or_else(|e| e.into_inner());
        let model = guard.as_ref().expect("model just loaded");
        let request = mistralrs::RequestBuilder::new()
            .enable_thinking(false)
            .set_constraint(mistralrs::Constraint::JsonSchema(schema))
            .set_sampler_temperature(req.temperature as f64)
            .set_sampler_max_len(2400)
            .add_message(mistralrs::TextMessageRole::System, system)
            .add_message(mistralrs::TextMessageRole::User, user);
        let response = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            self.runtime.block_on(model.send_chat_request(request))
        }))
        .map_err(|_| anyhow!("mistral.rs panicked during generation"))?
        .map_err(|e| anyhow!("mistral.rs generate: {e}"))?;
        let content = response.choices[0]
            .message
            .content
            .clone()
            .ok_or_else(|| anyhow!("mistral.rs returned no content"))?;
        Ok(content)
    }

    fn unload(&self) {
        let _ = self.model.lock().unwrap_or_else(|e| e.into_inner()).take();
    }

    fn status(&self) -> String {
        if self
            .model
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_some()
        {
            "loaded".to_string()
        } else {
            "stopped".to_string()
        }
    }

    fn name(&self) -> &str {
        "mistralrs"
    }
}

pub struct LlamaServerRuntime {
    models_dir: PathBuf,
    server_bin: PathBuf,
    port: u16,
    child: Mutex<Option<Child>>,
    /// models-store stage to load ("tutor" | "router").
    stage: &'static str,
}

impl LlamaServerRuntime {
    pub fn new(models_dir: PathBuf, server_bin: PathBuf) -> Self {
        let port = TcpListener::bind("127.0.0.1:0")
            .ok()
            .and_then(|listener| listener.local_addr().ok())
            .map(|addr| addr.port())
            .unwrap_or(18741);
        Self {
            models_dir,
            server_bin,
            port,
            child: Mutex::new(None),
            stage: "tutor",
        }
    }

    pub fn new_for_stage(models_dir: PathBuf, server_bin: PathBuf, stage: &'static str) -> Self {
        let mut runtime = Self::new(models_dir, server_bin);
        runtime.stage = stage;
        runtime
    }

    fn binary_exists(&self) -> bool {
        let bin = &self.server_bin;
        if bin.components().count() > 1 {
            return bin.is_file();
        }
        std::env::var_os("PATH")
            .map(|paths| std::env::split_paths(&paths).any(|dir| dir.join(bin).is_file()))
            .unwrap_or(false)
    }

    fn ensure_started(&self) -> Result<String> {
        {
            let mut guard = self.child.lock().unwrap_or_else(|e| e.into_inner());
            if guard.is_some() {
                let exited = matches!(guard.as_mut().unwrap().try_wait(), Ok(Some(_)));
                if !exited {
                    return Ok(format!("running port={}", self.port));
                }
                tracing::warn!("llama-server child exited; restarting");
                guard.take();
            }
        }
        // never download 2.7 GB of weights for a binary that is not there
        ensure!(
            self.binary_exists(),
            "llama-server binary '{}' not found (install llama-cpp, set APOS_BOOK_LLAMA_SERVER, or use runtime=extractive)",
            self.server_bin.display()
        );
        let paths = crate::book_tutor::models::install(&self.models_dir, self.stage)?;
        let model = paths
            .first()
            .ok_or_else(|| anyhow!("tutor model missing after install"))?
            .clone();
        let mut child = Command::new(&self.server_bin)
            .args([
                "-m",
                &model.to_string_lossy(),
                "--host",
                "127.0.0.1",
                "--port",
                &self.port.to_string(),
                "-c",
                if self.stage == "router" { "8192" } else { "16384" },
                "--n-gpu-layers",
                "99",
                "-np",
                "1",
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .with_context(|| {
                format!(
                    "spawning {} (install llama-cpp or set APOS_BOOK_LLAMA_SERVER / runtime=extractive)",
                    self.server_bin.display()
                )
            })?;
        // wait for /health
        let deadline = Instant::now() + Duration::from_secs(120);
        loop {
            match http_request("GET", self.port, "/health", None, 5) {
                Ok((200, _)) => break,
                _ => {
                    if Instant::now() > deadline {
                        let _ = child.kill();
                        return Err(anyhow!("llama-server did not become healthy in 120s"));
                    }
                    if let Ok(Some(status)) = child.try_wait() {
                        return Err(anyhow!("llama-server exited early: {status}"));
                    }
                    std::thread::sleep(Duration::from_millis(500));
                }
            }
        }
        *self.child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
        Ok(format!("running port={}", self.port))
    }
}

impl TutorRuntime for LlamaServerRuntime {
    fn warm(&self) -> Result<()> {
        self.ensure_started()?;
        Ok(())
    }

    fn generate(&self, req: &GenRequest) -> Result<String> {
        self.ensure_started()?;
        let body = json!({
            "model": "apos-book",
            "temperature": req.temperature,
            "max_tokens": 2400,
            "messages": [
                {"role": "system", "content": req.system},
                {"role": "user", "content": req.user},
            ],
            // Qwen3.5 thinks by default and would spend the whole budget
            // in reasoning_content; the grammar-constrained answer must
            // land directly in content.
            "chat_template_kwargs": {"enable_thinking": false},
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "hint", "schema": req.json_schema, "strict": true}
            }
        })
        .to_string();
        let (status, response) =
            http_request("POST", self.port, "/v1/chat/completions", Some(&body), 300)?;
        ensure!(
            status == 200,
            "llama-server returned HTTP {status}: {response:.300}"
        );
        let parsed: Value =
            serde_json::from_str(&response).context("parsing llama-server response")?;
        let content = parsed["choices"][0]["message"]["content"]
            .as_str()
            .ok_or_else(|| anyhow!("llama-server response has no message content"))?;
        Ok(content.to_string())
    }

    fn unload(&self) {
        if let Some(mut child) = self.child.lock().unwrap_or_else(|e| e.into_inner()).take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    fn status(&self) -> String {
        match self
            .child
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            Some(child) => format!("running pid={} port={}", child.id(), self.port),
            None => "stopped".to_string(),
        }
    }

    fn name(&self) -> &str {
        "llama-server"
    }
}

/// Minimal HTTP/1.1 client over std TCP (Connection: close semantics,
/// chunked decoding). Enough for a loopback inference server and unit
/// testable against a fake listener, with no extra dependency.
pub fn http_request(
    method: &str,
    port: u16,
    path: &str,
    body: Option<&str>,
    timeout_secs: u64,
) -> Result<(u16, String)> {
    let addr = ("127.0.0.1", port)
        .to_socket_addrs()?
        .next()
        .ok_or_else(|| anyhow!("cannot resolve 127.0.0.1:{port}"))?;
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_secs(10))?;
    stream.set_read_timeout(Some(Duration::from_secs(timeout_secs)))?;
    stream.set_write_timeout(Some(Duration::from_secs(30)))?;
    let mut request = format!(
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nAccept: application/json\r\n"
    );
    if let Some(body) = body {
        request.push_str(&format!(
            "Content-Type: application/json\r\nContent-Length: {}\r\n",
            body.len()
        ));
    }
    request.push_str("\r\n");
    if let Some(body) = body {
        request.push_str(body);
    }
    stream.write_all(request.as_bytes())?;
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw)?;
    let raw = String::from_utf8_lossy(&raw).to_string();
    let (head, body) = raw
        .split_once("\r\n\r\n")
        .ok_or_else(|| anyhow!("malformed HTTP response"))?;
    let status: u16 = head
        .split_whitespace()
        .nth(1)
        .ok_or_else(|| anyhow!("HTTP response has no status"))?
        .parse()
        .map_err(|_| anyhow!("HTTP status is not numeric"))?;
    let decoded = if head.to_lowercase().contains("transfer-encoding: chunked") {
        decode_chunked(body)
    } else {
        body.to_string()
    };
    Ok((status, decoded))
}

fn decode_chunked(body: &str) -> String {
    let mut out = String::new();
    let mut rest = body;
    loop {
        let Some(line_end) = rest.find("\r\n") else {
            break;
        };
        let size_str = rest[..line_end].trim();
        let Ok(size) = usize::from_str_radix(size_str, 16) else {
            break;
        };
        if size == 0 {
            break;
        }
        let start = line_end + 2;
        let end = (start + size).min(rest.len());
        out.push_str(&rest[start..end]);
        rest = &rest[(end + 2).min(rest.len())..];
    }
    out
}

pub fn free_model_path(dir: &Path) -> PathBuf {
    dir.join(crate::book_tutor::models::TUTOR_GGUF)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn http_client_decodes_chunked_responses() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = [0u8; 4096];
            let _ = stream.read(&mut buf);
            stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n")
                .unwrap();
        });
        let (status, body) = http_request("GET", port, "/health", None, 5).unwrap();
        server.join().unwrap();
        assert_eq!(status, 200);
        assert_eq!(body, "hello world");
    }

    #[test]
    fn extractive_runtime_returns_fallback() {
        let req = GenRequest {
            system: String::new(),
            user: String::new(),
            json_schema: json!({}),
            fallback_json: "{\"level_used\":1,\"steps\":[]}".to_string(),
            temperature: 0.2,
        };
        assert!(
            ExtractiveRuntime
                .generate(&req)
                .unwrap()
                .contains("level_used")
        );
    }
}

pub mod bkt;
pub mod prompt;
pub mod router;
pub mod verify;
