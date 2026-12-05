use std::{
    io::{self, Read, Write},
    os::{
        fd::AsRawFd,
        unix::net::{UnixListener, UnixStream},
    },
    path::Path,
    process::{Child, Command},
    time::{Duration, Instant},
};

use anyhow::{Context, Result, ensure};
use serde::Serialize;

pub const WIDTH: i32 = 216;
pub const HEIGHT: i32 = 24;
const MAX_FRAME: usize = (WIDTH * HEIGHT * 4 * 16) as usize + 16;

#[derive(Clone, Debug, Default, Serialize)]
pub struct View {
    // JSON can preserve this counter exactly for millennia of typing.
    pub revision: u64,
    pub slots: [Option<String>; 3],
    pub selected: Option<usize>,
    pub scale: i32,
    pub width: i32,
    pub height: i32,
}

pub struct Pixels {
    pub revision: u64,
    pub width: i32,
    pub height: i32,
    pub bytes: Vec<u8>,
}

pub struct Renderer {
    _directory: tempfile::TempDir,
    child: Child,
    started: Instant,
    listener: UnixListener,
    stream: Option<UnixStream>,
    pending: Vec<u8>,
    output_pos: usize,
    next_view: Option<View>,
    received: Vec<u8>,
}

impl Renderer {
    pub fn start(config: &Path, imports: Option<&Path>) -> Result<Self> {
        let runtime = std::env::var_os("XDG_RUNTIME_DIR").context("XDG_RUNTIME_DIR is missing")?;
        let directory = tempfile::Builder::new()
            .prefix("doty-caret-")
            .tempdir_in(runtime)?;
        let socket = directory.path().join("render.sock");
        let listener = UnixListener::bind(&socket)?;
        listener.set_nonblocking(true)?;
        let mut command = Command::new(
            std::env::var_os("DOTY_CARET_QUICKSHELL").unwrap_or_else(|| "quickshell".into()),
        );
        command
            .args(["--path"])
            .arg(config)
            .env("DOTY_CARET_RENDER_SOCKET", socket)
            .env("QT_QUICK_BACKEND", "software")
            .env("QT_QPA_PLATFORM", "wayland");
        if let Some(imports) = imports {
            let mut paths = vec![imports.to_owned()];
            if let Some(existing) = std::env::var_os("QML_IMPORT_PATH") {
                paths.extend(std::env::split_paths(&existing));
            }
            command.env("QML_IMPORT_PATH", std::env::join_paths(paths)?);
        }
        let child = command
            .spawn()
            .context("Starting the Quickshell renderer")?;
        Ok(Self {
            _directory: directory,
            child,
            started: Instant::now(),
            listener,
            stream: None,
            pending: Vec::new(),
            output_pos: 0,
            next_view: None,
            received: Vec::new(),
        })
    }

    pub fn send(&mut self, view: View) {
        self.next_view = Some(view);
    }

    pub fn poll_fds(&self) -> [libc::pollfd; 2] {
        let wants_write = self.output_pos < self.pending.len() || self.next_view.is_some();
        [
            libc::pollfd {
                fd: self.listener.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: self.stream.as_ref().map_or(-1, AsRawFd::as_raw_fd),
                events: libc::POLLIN | if wants_write { libc::POLLOUT } else { 0 },
                revents: 0,
            },
        ]
    }

    pub fn step(&mut self) -> Result<Vec<Pixels>> {
        if let Some(status) = self.child.try_wait()? {
            anyhow::bail!("Quickshell renderer exited with {status}");
        }
        if self.stream.is_none() {
            ensure!(
                self.started.elapsed() < Duration::from_secs(10),
                "Quickshell renderer did not connect"
            );
            match self.listener.accept() {
                Ok((stream, _)) => {
                    stream.set_nonblocking(true)?;
                    self.stream = Some(stream);
                }
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(Vec::new()),
                Err(error) => return Err(error.into()),
            }
        }
        let stream = self.stream.as_mut().unwrap();
        if self.output_pos == self.pending.len()
            && let Some(view) = self.next_view.take()
        {
            self.pending = serde_json::to_vec(&view)?;
            self.pending.push(b'\n');
            self.output_pos = 0;
        }
        while self.output_pos < self.pending.len() {
            match stream.write(&self.pending[self.output_pos..]) {
                Ok(0) => anyhow::bail!("Quickshell renderer stopped reading"),
                Ok(n) => self.output_pos += n,
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                Err(error) => return Err(error.into()),
            }
        }
        let mut latest = Vec::new();
        let mut chunk = [0; 16_384];
        loop {
            match stream.read(&mut chunk) {
                Ok(0) => anyhow::bail!("Quickshell renderer disconnected"),
                Ok(n) => self.received.extend_from_slice(&chunk[..n]),
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                Err(error) => return Err(error.into()),
            }
            while self.received.len() >= 16 {
                let revision = u64::from_le_bytes(self.received[0..8].try_into()?);
                let width = i32::from_le_bytes(self.received[8..12].try_into()?);
                let height = i32::from_le_bytes(self.received[12..16].try_into()?);
                let scale = width / WIDTH;
                ensure!(
                    (1..=4).contains(&scale) && width == WIDTH * scale && height == HEIGHT * scale,
                    "Invalid Quickshell frame dimensions"
                );
                let end = 16 + (width * height * 4) as usize;
                if self.received.len() < end {
                    break;
                }
                latest.clear();
                latest.push(Pixels {
                    revision,
                    width,
                    height,
                    bytes: self.received[16..end].to_vec(),
                });
                self.received.drain(..end);
            }
            ensure!(
                self.received.len() < MAX_FRAME,
                "Quickshell frame exceeded its declared size"
            );
        }
        Ok(latest)
    }
}

impl Drop for Renderer {
    fn drop(&mut self) {
        if self.child.try_wait().ok().flatten().is_none() {
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
    }
}
