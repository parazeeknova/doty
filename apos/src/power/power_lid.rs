use std::fs;
use std::io;
use std::os::unix::net::UnixDatagram;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::SyncSender;

use serde::{Deserialize, Serialize};

use crate::{atomic_write_json, read_json, read_trimmed};

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Monitor {
    name: String,
    disabled: bool,
    width: u32,
    height: u32,
    refresh_rate: f64,
    x: i32,
    y: i32,
    scale: f64,
    transform: u8,
}

impl Monitor {
    fn internal(&self) -> bool {
        // Connector names go into Hyprland Lua below.
        self.name
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'-')
            && ["eDP-", "LVDS-", "DSI-"]
                .iter()
                .any(|prefix| self.name.starts_with(prefix))
    }

    fn active_external(&self) -> bool {
        !self.disabled
            && !self.internal()
            && [
                "DP-",
                "HDMI-",
                "DVI-",
                "VGA-",
                "USB-",
                "DisplayPort-",
                "Unknown-",
            ]
            .iter()
            .any(|prefix| self.name.starts_with(prefix))
    }

    fn set_enabled(&self, enabled: bool) -> io::Result<()> {
        let command = if enabled {
            let (width, height) = if self.transform % 2 == 1 {
                (self.height, self.width)
            } else {
                (self.width, self.height)
            };
            format!(
                "hl.monitor({{ output = \"{}\", disabled = false, mode = \"{}x{}@{:.3}\", position = \"{}x{}\", scale = {:.3}, transform = {} }})",
                self.name,
                width,
                height,
                self.refresh_rate,
                self.x,
                self.y,
                self.scale,
                self.transform,
            )
        } else {
            format!(
                "hl.monitor({{ output = \"{}\", disabled = true }})",
                self.name
            )
        };
        let output = Command::new("timeout")
            .args(["2s", "hyprctl", "eval", &command])
            .output()?;
        let response = String::from_utf8_lossy(&output.stdout);
        if !output.status.success() || !response.trim().eq_ignore_ascii_case("ok") {
            return Err(io::Error::other(format!(
                "Could not update {}: {}",
                self.name,
                response.trim()
            )));
        }
        Ok(())
    }
}

pub fn lock_session() -> bool {
    let active = Command::new("timeout")
        .args([
            "2s",
            "loginctl",
            "show-seat",
            "seat0",
            "-p",
            "ActiveSession",
            "--value",
        ])
        .output();
    let Ok(active) = active else { return false };
    let session = String::from_utf8_lossy(&active.stdout);
    let session = session.trim();
    if !active.status.success() || session.is_empty() {
        return false;
    }
    let owner = Command::new("timeout")
        .args([
            "2s",
            "loginctl",
            "show-session",
            session,
            "-p",
            "User",
            "--value",
        ])
        .output();
    // geteuid takes no arguments and only reports the current process identity.
    let uid = unsafe { libc::geteuid() };
    if !owner.is_ok_and(|output| {
        output.status.success()
            && String::from_utf8_lossy(&output.stdout)
                .trim()
                .parse::<u32>()
                == Ok(uid)
    }) {
        return false;
    }
    Command::new("timeout")
        .args(["2s", "loginctl", "lock-session", session])
        .status()
        .is_ok_and(|status| status.success())
}

fn lid_closed() -> Option<bool> {
    let entries = fs::read_dir("/proc/acpi/button/lid").ok()?;
    entries.flatten().find_map(|entry| {
        let state = read_trimmed(&entry.path().join("state"))?;
        match state.split_whitespace().last()? {
            "closed" => Some(true),
            "open" => Some(false),
            _ => None,
        }
    })
}

fn socket_path() -> io::Result<PathBuf> {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(|path| PathBuf::from(path).join("apos-power-events.sock"))
        .ok_or_else(|| io::Error::other("XDG_RUNTIME_DIR is unavailable"))
}

pub fn wake() -> io::Result<()> {
    UnixDatagram::unbound()?
        .send_to(b"lid", socket_path()?)
        .map(|_| ())
}

pub fn listen(sender: SyncSender<()>) -> io::Result<()> {
    let path = socket_path()?;
    match fs::remove_file(&path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let socket = UnixDatagram::bind(path)?;
    std::thread::spawn(move || {
        let mut message = [0; 3];
        while socket.recv(&mut message).is_ok() {
            let _ = sender.try_send(());
        }
    });
    Ok(())
}

pub struct Lid {
    state_file: PathBuf,
    inhibitor: Option<Child>,
    needs_lock: bool,
}

impl Lid {
    pub fn new() -> Option<Self> {
        let instance = std::env::var("HYPRLAND_INSTANCE_SIGNATURE").ok()?;
        if !instance
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
        {
            return None;
        }
        let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR")?);
        Some(Self {
            state_file: runtime.join(format!("apos-clamshell-{instance}.json")),
            inhibitor: None,
            needs_lock: true,
        })
    }

    fn inhibit(&mut self, docked: bool) -> io::Result<()> {
        if self
            .inhibitor
            .as_mut()
            .is_some_and(|child| child.try_wait().ok().flatten().is_some())
        {
            self.inhibitor = None;
        }
        if docked && self.inhibitor.is_none() {
            self.inhibitor = Some(
                Command::new("systemd-inhibit")
                    .args([
                        "--what=handle-lid-switch",
                        "--mode=block",
                        "--who=Apostrophe",
                        "--why=An external display is active",
                        "cat",
                    ])
                    .stdin(Stdio::piped())
                    .stdout(Stdio::null())
                    .spawn()?,
            );
        } else if !docked {
            self.release_inhibitor();
        }
        Ok(())
    }

    fn release_inhibitor(&mut self) {
        if let Some(mut child) = self.inhibitor.take() {
            drop(child.stdin.take());
            let _ = child.wait();
        }
    }

    pub fn refresh(&mut self) -> io::Result<()> {
        let Some(closed) = lid_closed() else {
            return Ok(());
        };
        let result = Command::new("timeout")
            .args(["2s", "hyprctl", "-j", "monitors", "all"])
            .output()?;
        if !result.status.success() {
            return Ok(());
        }
        let monitors: Vec<Monitor> = serde_json::from_slice(&result.stdout)?;
        let docked = monitors.iter().any(Monitor::active_external);
        if closed && !docked {
            if self.needs_lock {
                self.needs_lock = !lock_session();
            }
        } else {
            self.needs_lock = true;
        }
        if docked {
            self.inhibit(true)?;
        }
        if closed && docked {
            if let Some(panel) = monitors
                .iter()
                .find(|monitor| monitor.internal() && !monitor.disabled)
            {
                atomic_write_json(&self.state_file, panel)?;
                panel.set_enabled(false)?;
            }
        } else {
            if let Some(panel) = read_json::<Monitor>(&self.state_file).filter(Monitor::internal) {
                if !monitors
                    .iter()
                    .any(|monitor| monitor.name == panel.name && !monitor.disabled)
                {
                    panel.set_enabled(true)?;
                }
                fs::remove_file(&self.state_file)?;
            }
            if !docked {
                self.inhibit(false)?;
            }
        }
        Ok(())
    }
}

impl Drop for Lid {
    fn drop(&mut self) {
        self.release_inhibitor();
    }
}
