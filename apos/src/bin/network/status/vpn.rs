use serde::Serialize;
use serde_json::Value;
use std::fs::{self, OpenOptions};
use std::io;
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

const TRANSITION_TIMEOUT: Duration = Duration::from_secs(18);

#[derive(Serialize)]
pub struct Status {
    warp_connected: bool,
    warp_state: &'static str,
    tailscale_connected: bool,
    tailscale_state: String,
    tailscale_ip: String,
}

impl Status {
    pub fn read() -> Self {
        let warp = Warp::read();
        let tailscale = Tailscale::read();
        Self {
            warp_connected: matches!(warp, Warp::Connected),
            warp_state: warp.state(),
            tailscale_connected: tailscale.state == "Running",
            tailscale_state: tailscale.state,
            tailscale_ip: tailscale.ip,
        }
    }
}

enum Warp {
    Unavailable,
    Unregistered,
    Disconnected,
    Connecting,
    Connected,
    Disconnecting,
    Unable,
}

impl Warp {
    fn read() -> Self {
        let Some(status) = apos::run_cmd("timeout", &["4s", "warp-cli", "--json", "status"])
            .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
        else {
            return Self::Unavailable;
        };

        if status["reason"].get("RegistrationMissing").is_some() {
            return Self::Unregistered;
        }
        match status["status"].as_str() {
            Some("Connected") => Self::Connected,
            Some("Connecting") => Self::Connecting,
            Some("Disconnecting") => Self::Disconnecting,
            Some("Disconnected") => Self::Disconnected,
            _ => Self::Unable,
        }
    }

    fn state(&self) -> &'static str {
        match self {
            Self::Unavailable => "unavailable",
            Self::Unregistered => "unregistered",
            Self::Disconnected => "disconnected",
            Self::Connecting => "connecting",
            Self::Connected => "connected",
            Self::Disconnecting => "disconnecting",
            Self::Unable => "unable",
        }
    }

    fn stopped(&self) -> bool {
        matches!(self, Self::Disconnected | Self::Unregistered)
    }

    fn requested(&self) -> bool {
        matches!(self, Self::Connecting | Self::Connected | Self::Unable)
    }
}

#[derive(Default)]
struct Tailscale {
    state: String,
    ip: String,
    auth_url: Option<String>,
}

impl Tailscale {
    fn read() -> Self {
        // An unauthenticated client may return a nonzero exit status with valid JSON.
        let Ok(output) = Command::new("timeout")
            .args(["4s", "tailscale", "status", "--json"])
            .output()
        else {
            return Self::default();
        };
        let Ok(status) = serde_json::from_slice::<Value>(&output.stdout) else {
            return Self::default();
        };
        Self {
            state: status["BackendState"]
                .as_str()
                .unwrap_or_default()
                .to_owned(),
            ip: status["Self"]["TailscaleIPs"][0]
                .as_str()
                .unwrap_or_default()
                .to_owned(),
            auth_url: status["AuthURL"]
                .as_str()
                .filter(|url| url.starts_with("https://") && !url.chars().any(char::is_whitespace))
                .map(str::to_owned),
        }
    }

    fn stopped(&self) -> bool {
        matches!(
            self.state.as_str(),
            "Stopped" | "NeedsLogin" | "NeedsMachineAuth" | "NoState"
        )
    }
}

fn wait_until(test: impl Fn() -> bool, error: &str) -> io::Result<()> {
    let end = Instant::now() + TRANSITION_TIMEOUT;
    loop {
        if test() {
            return Ok(());
        }
        if Instant::now() >= end {
            return Err(io::Error::other(error.to_owned()));
        }
        thread::sleep(Duration::from_millis(350));
    }
}

fn command(args: &[&str], failure: &str) -> io::Result<()> {
    let output = Command::new("timeout").args(args).output()?;
    if output.status.success() {
        Ok(())
    } else {
        // Tailscale can print private login links, so keep CLI output out of errors.
        Err(io::Error::other(failure.to_owned()))
    }
}

fn stop_warp() -> io::Result<()> {
    if Warp::read().stopped() {
        return Ok(());
    }
    command(
        &["8s", "warp-cli", "disconnect"],
        "WARP could not disconnect.",
    )?;
    wait_until(|| Warp::read().stopped(), "WARP did not disconnect.")
}

fn start_warp() -> io::Result<()> {
    if matches!(Warp::read(), Warp::Connected) {
        return Ok(());
    }
    command(&["8s", "warp-cli", "connect"], "WARP could not start.")?;
    wait_until(
        || matches!(Warp::read(), Warp::Connected),
        "WARP did not connect in time.",
    )
}

fn stop_tailscale() -> io::Result<()> {
    let status = Tailscale::read();
    if status.state == "Stopped" {
        return Ok(());
    }
    command(
        &["8s", "sudo", "-n", "tailscale", "down"],
        "Tailscale could not disconnect.",
    )?;
    wait_until(
        || Tailscale::read().stopped(),
        "Tailscale did not disconnect.",
    )
}

fn start_tailscale() -> io::Result<Option<String>> {
    if Tailscale::read().state == "Running" {
        return Ok(None);
    }
    let result = command(
        &["11s", "sudo", "-n", "tailscale", "up", "--timeout=8s"],
        "Tailscale could not connect.",
    );
    let status = Tailscale::read();
    match status.state.as_str() {
        "Running" => Ok(None),
        "NeedsLogin" => status.auth_url.map(Some).ok_or_else(|| {
            io::Error::other("Tailscale sign-in is required. No sign-in link is available yet.")
        }),
        "NeedsMachineAuth" => Err(io::Error::other(
            "Approve this device in your Tailscale admin console.",
        )),
        _ => result.and(Err(io::Error::other("Tailscale did not connect in time."))),
    }
}

pub fn switch(target: &str) -> io::Result<Option<String>> {
    let directory = apos::cache_dir();
    fs::create_dir_all(&directory)?;
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(directory.join("vpn-switch.lock"))?;
    lock.try_lock()
        .map_err(|_| io::Error::other("A VPN switch is already in progress."))?;

    let warp = Warp::read();
    match target {
        "warp" | "register-warp" => {
            if matches!(warp, Warp::Unregistered) {
                if target != "register-warp" {
                    return Err(io::Error::other("Register WARP before connecting."));
                }
                command(
                    &["18s", "warp-cli", "--accept-tos", "registration", "new"],
                    "WARP registration failed.",
                )?;
            }
            if matches!(warp, Warp::Unavailable) {
                return Err(io::Error::other("The WARP service is unavailable."));
            }
            stop_tailscale()?;
            if let Err(error) = start_warp() {
                stop_warp().map_err(|stop| io::Error::other(format!("{error} {stop}")))?;
                return match start_tailscale() {
                    Ok(Some(_)) => Err(io::Error::other(format!(
                        "{error} Sign in to restore Tailscale."
                    ))),
                    Ok(None) => Err(io::Error::other(format!("{error} Tailscale was restored."))),
                    Err(restore) => Err(io::Error::other(format!("{error} {restore}"))),
                };
            }
            Ok(None)
        }
        "tailscale" => {
            stop_warp()?;
            match start_tailscale() {
                Err(error) if warp.requested() && Tailscale::read().state != "NeedsMachineAuth" => {
                    stop_tailscale().map_err(|stop| io::Error::other(format!("{error} {stop}")))?;
                    match start_warp() {
                        Ok(()) => Err(io::Error::other(format!("{error} WARP was restored."))),
                        Err(restore) => Err(io::Error::other(format!("{error} {restore}"))),
                    }
                }
                result => result,
            }
        }
        _ => Err(io::Error::other("Unknown VPN selection.")),
    }
}
