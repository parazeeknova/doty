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
    /// Streaming generation: `on_token` receives deltas as they arrive.
    /// Default falls back to one-shot generate + a single chunk.
    /// Callers must treat streamed content as UNVERIFIED until the
    /// returned full text passes verify_hint.
    fn generate_streaming(
        &self,
        req: &GenRequest,
        on_token: &(dyn Fn(&str) + Send + Sync),
    ) -> Result<String> {
        let text = self.generate(req)?;
        on_token(&text);
        Ok(text)
    }
    fn unload(&self) {}
    fn retain_gpu_lease(&self, _lease: &crate::gpu::Lease) -> std::io::Result<()> {
        Ok(())
    }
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
        crate::book_tutor::models::install(&self.models_dir, "tutor")?;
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

/// Multimodal figure transcription via mistral.rs (GGUF + mmproj).
/// On-demand only: loads the vision tower for one page image.
#[cfg(not(feature = "book-tutor-mistralrs"))]
pub struct MistralVisionRuntime {
    #[allow(dead_code)]
    models_dir: PathBuf,
}

#[cfg(not(feature = "book-tutor-mistralrs"))]
impl MistralVisionRuntime {
    pub fn new(models_dir: PathBuf) -> Self {
        Self { models_dir }
    }
    pub fn transcribe(&self, _image: &Path, _prompt: &str) -> Result<String> {
        Err(anyhow!(
            "vision runtime is not compiled in; rebuild with --features book-tutor-mistralrs"
        ))
    }
    pub fn unload(&self) {}
}

#[cfg(feature = "book-tutor-mistralrs")]
pub struct MistralVisionRuntime {
    models_dir: PathBuf,
    runtime: tokio::runtime::Runtime,
    model: Mutex<Option<mistralrs::Model>>,
}

#[cfg(feature = "book-tutor-mistralrs")]
impl MistralVisionRuntime {
    pub fn new(models_dir: PathBuf) -> Self {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio runtime for mistral.rs vision");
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
        crate::book_tutor::models::install(&self.models_dir, "tutor")?;
        crate::book_tutor::models::install(&self.models_dir, "vision")?;
        let dir = self.models_dir.to_string_lossy().to_string();
        let file = crate::book_tutor::models::TUTOR_GGUF.to_string();
        let mmproj = crate::book_tutor::models::VISION_MMPROJ.to_string();
        let model = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            self.runtime.block_on(async {
                mistralrs::GgufModelBuilder::new(dir, vec![file])
                    .with_mmproj_files(vec![mmproj])
                    .build()
                    .await
                    .map_err(|e| anyhow!("loading multimodal GGUF: {e}"))
            })
        }))
        .map_err(|_| anyhow!("mistral.rs panicked loading the multimodal GGUF"))??;
        *self.model.lock().unwrap_or_else(|e| e.into_inner()) = Some(model);
        Ok(())
    }

    pub fn transcribe(&self, image_path: &Path, prompt: &str) -> Result<String> {
        self.ensure_loaded()?;
        let image = image::open(image_path)
            .map_err(|e| anyhow!("opening {}: {e}", image_path.display()))?;
        let guard = self.model.lock().unwrap_or_else(|e| e.into_inner());
        let model = guard.as_ref().expect("vision model just loaded");
        let messages = mistralrs::MultimodalMessages::new().add_image_message(
            mistralrs::TextMessageRole::User,
            prompt.to_string(),
            vec![image],
        );
        let request = mistralrs::RequestBuilder::from(messages)
            .enable_thinking(false)
            .set_sampler_max_len(1500);
        let response = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            self.runtime.block_on(model.send_chat_request(request))
        }))
        .map_err(|_| anyhow!("mistral.rs panicked during transcription"))?
        .map_err(|e| anyhow!("mistral.rs transcribe: {e}"))?;
        response.choices[0]
            .message
            .content
            .clone()
            .ok_or_else(|| anyhow!("vision model returned no content"))
    }

    pub fn unload(&self) {
        let _ = self.model.lock().unwrap_or_else(|e| e.into_inner()).take();
    }
}

const LLAMA_CONTEXT: usize = 8192;
const LLAMA_RESPONSE_RESERVE: usize = 1500;

pub struct LlamaServerRuntime {
    models_dir: PathBuf,
    server_bin: PathBuf,
    port: u16,
    child: Mutex<Option<Child>>,
    /// models-store stage to load ("tutor" | "router").
    stage: &'static str,
    gpu: bool,
    gpu_lease: Mutex<Option<crate::gpu::Lease>>,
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
            gpu: true,
            gpu_lease: Mutex::new(None),
        }
    }

    pub fn new_for_stage(models_dir: PathBuf, server_bin: PathBuf, stage: &'static str) -> Self {
        let mut runtime = Self::new(models_dir, server_bin);
        runtime.stage = stage;
        runtime.gpu = false;
        runtime
    }

    pub fn with_gpu(mut self, gpu: bool) -> Self {
        self.gpu = gpu;
        self
    }

    fn check_prompt_size(&self, messages: &Value) -> Result<()> {
        let request = json!({
            "messages": messages,
            "chat_template_kwargs": {"enable_thinking": false},
        })
        .to_string();
        let (status, response) =
            http_request("POST", self.port, "/apply-template", Some(&request), 10)?;
        ensure!(
            status == 200,
            "llama-server rejected the chat template (HTTP {status})"
        );
        let response: Value = serde_json::from_str(&response)?;
        let prompt = response["prompt"]
            .as_str()
            .ok_or_else(|| anyhow!("missing formatted prompt"))?;
        let request = json!({"content": prompt, "add_special": true}).to_string();
        let (status, response) = http_request("POST", self.port, "/tokenize", Some(&request), 10)?;
        ensure!(
            status == 200,
            "llama-server tokenizer returned HTTP {status}"
        );
        let response: Value = serde_json::from_str(&response)?;
        let count = response["tokens"]
            .as_array()
            .ok_or_else(|| anyhow!("missing prompt token IDs"))?
            .len();
        ensure!(
            count <= LLAMA_CONTEXT - LLAMA_RESPONSE_RESERVE,
            "formatted prompt exceeds the local context budget"
        );
        Ok(())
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
        let configured_model = (self.stage == "tutor")
            .then(|| std::env::var_os("APOS_BOOK_TUTOR_GGUF"))
            .flatten()
            .map(PathBuf::from);
        let model = if let Some(path) = configured_model {
            ensure!(
                path.is_absolute() && path.is_file(),
                "APOS_BOOK_TUTOR_GGUF must point to a local GGUF file"
            );
            path
        } else {
            crate::book_tutor::models::install(&self.models_dir, self.stage)?
                .into_iter()
                .next()
                .ok_or_else(|| anyhow!("model stage is empty"))?
        };
        let mut spawn_args: Vec<String> = vec![
            "-m".into(),
            model.to_string_lossy().into_owned(),
            "--host".into(),
            "127.0.0.1".into(),
            "--port".into(),
            self.port.to_string(),
            "-c".into(),
            LLAMA_CONTEXT.to_string(),
            "--n-gpu-layers".into(),
            if self.gpu { "99" } else { "0" }.into(),
            "-np".into(),
            "1".into(),
        ];
        if !self.gpu {
            spawn_args.extend(["--device".into(), "none".into()]);
        }
        if self.stage == "router" {
            // background classifier: stay off the foreground path's cores
            spawn_args.extend(["-t".into(), "4".into()]);
        }
        let mut command = Command::new(&self.server_bin);
        command
            .args(&spawn_args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        if let Some(lease) = self
            .gpu_lease
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            lease.inherit_in(&mut command)?;
        }
        let mut child = command.spawn().with_context(|| {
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
                        let _ = child.wait();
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

impl Drop for LlamaServerRuntime {
    fn drop(&mut self) {
        self.unload();
    }
}

impl TutorRuntime for LlamaServerRuntime {
    fn warm(&self) -> Result<()> {
        self.ensure_started()?;
        Ok(())
    }

    fn generate(&self, req: &GenRequest) -> Result<String> {
        self.ensure_started()?;
        let messages = json!([
            {"role": "system", "content": req.system},
            {"role": "user", "content": req.user},
        ]);
        self.check_prompt_size(&messages)?;
        let body = json!({
            "model": "apos-book",
            "temperature": req.temperature,
            "max_tokens": LLAMA_RESPONSE_RESERVE,
            "messages": messages,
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

    fn generate_streaming(
        &self,
        req: &GenRequest,
        on_token: &(dyn Fn(&str) + Send + Sync),
    ) -> Result<String> {
        self.ensure_started()?;
        let messages = json!([
            {"role": "system", "content": req.system},
            {"role": "user", "content": req.user},
        ]);
        self.check_prompt_size(&messages)?;
        let body = json!({
            "model": "apos-book",
            "temperature": req.temperature,
            "max_tokens": LLAMA_RESPONSE_RESERVE,
            "stream": true,
            "messages": messages,
            "chat_template_kwargs": {"enable_thinking": false},
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "hint", "schema": req.json_schema, "strict": true}
            }
        })
        .to_string();
        http_post_streaming(self.port, "/v1/chat/completions", &body, on_token)
    }

    fn unload(&self) {
        if let Some(mut child) = self.child.lock().unwrap_or_else(|e| e.into_inner()).take() {
            let _ = child.kill();
            let _ = child.wait();
        }
        self.gpu_lease
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
    }

    fn retain_gpu_lease(&self, lease: &crate::gpu::Lease) -> std::io::Result<()> {
        if self.gpu {
            *self.gpu_lease.lock().unwrap_or_else(|e| e.into_inner()) = Some(lease.try_clone()?);
        }
        Ok(())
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

/// Incremental HTTP chunked-transfer + SSE parser for token streaming.
/// Feed arbitrary socket byte chunks; complete `data:` payloads are
/// handed to `on_delta` as they reassemble.
pub struct SseChunkParser {
    state: u8, // 0=size line, 1=data, 2=crlf after data
    line: Vec<u8>,
    remaining: usize,
    chunked: bool,
    payload: Vec<u8>,
    crlf_seen: usize,
}

impl SseChunkParser {
    pub fn new(chunked: bool) -> Self {
        Self {
            state: 0,
            line: Vec::new(),
            remaining: 0,
            chunked,
            payload: Vec::new(),
            crlf_seen: 0,
        }
    }

    fn drain_lines(&mut self, on_delta: &dyn Fn(&str)) {
        while let Some(pos) = self.payload.iter().position(|b| *b == b'\n') {
            let line: Vec<u8> = self.payload.drain(..=pos).collect();
            let text = String::from_utf8_lossy(&line);
            let Some(rest) = text.trim_end_matches(['\r', '\n']).strip_prefix("data:") else {
                continue;
            };
            let rest = rest.trim();
            if rest == "[DONE]" || rest.is_empty() {
                continue;
            }
            if let Ok(value) = serde_json::from_str::<Value>(rest) {
                if let Some(delta) = value["choices"][0]["delta"]["content"].as_str() {
                    if !delta.is_empty() {
                        on_delta(delta);
                    }
                }
            }
        }
    }

    pub fn feed(&mut self, bytes: &[u8], on_delta: &dyn Fn(&str)) {
        if !self.chunked {
            self.payload.extend_from_slice(bytes);
            self.drain_lines(on_delta);
            return;
        }
        let mut i = 0usize;
        while i < bytes.len() {
            match self.state {
                0 => {
                    // size line until \n
                    while i < bytes.len() {
                        self.line.push(bytes[i]);
                        i += 1;
                        if self.line.last() == Some(&b'\n') {
                            break;
                        }
                    }
                    if self.line.last() == Some(&b'\n') {
                        let size_text = String::from_utf8_lossy(&self.line).trim().to_string();
                        let size_str = size_text.split(';').next().unwrap_or("0");
                        self.remaining = usize::from_str_radix(size_str.trim(), 16).unwrap_or(0);
                        self.line.clear();
                        self.state = if self.remaining == 0 { 3 } else { 1 };
                        if self.state == 3 {
                            return; // terminal chunk
                        }
                    }
                }
                1 => {
                    let take = self.remaining.min(bytes.len() - i);
                    self.payload.extend_from_slice(&bytes[i..i + take]);
                    i += take;
                    self.remaining -= take;
                    if self.remaining == 0 {
                        self.state = 2;
                    }
                    self.drain_lines(on_delta);
                }
                2 => {
                    // consume trailing CRLF after chunk data; the count
                    // persists across feed() calls (byte-at-a-time safe)
                    while i < bytes.len() && self.crlf_seen < 2 {
                        if bytes[i] == b'\r' || bytes[i] == b'\n' {
                            i += 1;
                            self.crlf_seen += 1;
                        } else {
                            break;
                        }
                    }
                    if self.crlf_seen >= 2 {
                        self.crlf_seen = 0;
                        self.state = 0;
                    } else {
                        break;
                    }
                }
                _ => return,
            }
        }
        self.drain_lines(on_delta);
    }
}

/// POST with SSE token streaming. Returns the accumulated content.
pub fn http_post_streaming(
    port: u16,
    path: &str,
    body: &str,
    on_delta: &(dyn Fn(&str) + Send + Sync),
) -> Result<String> {
    use std::io::BufRead as _;
    let addr = ("127.0.0.1", port)
        .to_socket_addrs()?
        .next()
        .ok_or_else(|| anyhow!("cannot resolve 127.0.0.1:{port}"))?;
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_secs(10))?;
    stream.set_read_timeout(Some(Duration::from_secs(300)))?;
    stream.set_write_timeout(Some(Duration::from_secs(30)))?;
    let request = format!(
        "POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nAccept: text/event-stream\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    stream.write_all(request.as_bytes())?;
    let mut reader = std::io::BufReader::new(stream);
    let mut status_line = String::new();
    reader.read_line(&mut status_line)?;
    let status: u16 = status_line
        .split_whitespace()
        .nth(1)
        .and_then(|v| v.parse().ok())
        .unwrap_or(0);
    let mut chunked = false;
    loop {
        let mut header = String::new();
        reader.read_line(&mut header)?;
        if header == "\r\n" || header.is_empty() {
            break;
        }
        if header.to_lowercase().contains("transfer-encoding: chunked") {
            chunked = true;
        }
    }
    if status != 200 {
        let mut rest = String::new();
        let _ = reader.read_to_string(&mut rest);
        return Err(anyhow!(
            "llama-server streaming returned HTTP {status}: {:.200}",
            rest
        ));
    }
    let mut parser = SseChunkParser::new(chunked);
    let mut full = String::new();
    let mut buf = [0u8; 8192];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let mut collected = String::new();
        {
            let collected_ref = std::sync::Mutex::new(&mut collected);
            parser.feed(&buf[..n], &|delta: &str| {
                collected_ref
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push_str(delta);
                on_delta(delta);
            });
        }
        full.push_str(&collected);
    }
    Ok(full)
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
    fn sse_parser_reassembles_split_chunks() {
        // one SSE event split across three HTTP chunks, fed byte-wise
        let payload =
            "data: {\"choices\":[{\"delta\":{\"content\":\"hello\"}}]}\n\ndata: [DONE]\n\n";
        let chunk1 = format!("{:x}\r\n{}\r\n", 20, &payload[..20]);
        let chunk2 = format!("{:x}\r\n{}\r\n", payload.len() - 20, &payload[20..]);
        let wire = format!("{chunk1}{chunk2}0\r\n\r\n");
        let mut parser = SseChunkParser::new(true);
        let got = std::sync::Mutex::new(String::new());
        for byte in wire.as_bytes() {
            parser.feed(&[*byte], &|delta| {
                got.lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push_str(delta)
            });
        }
        assert_eq!(got.into_inner().unwrap(), "hello");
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
