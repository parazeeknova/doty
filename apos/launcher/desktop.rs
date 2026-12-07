use super::{Result, step};
use std::env;
use std::fs;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

fn query(program: &str, args: &[&str]) -> Result<String> {
    let output = Command::new("timeout")
        .args(["2s", program])
        .args(args)
        .output()
        .map_err(|err| format!("{program} could not run ({err})"))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).trim().into())
    } else {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let stdout = String::from_utf8_lossy(&output.stdout);
        let message = if stderr.trim().is_empty() {
            stdout.trim()
        } else {
            stderr.trim()
        };
        if message.is_empty() {
            Err(format!("{program} failed ({})", output.status))
        } else {
            Err(format!("{program} failed ({}): {message}", output.status))
        }
    }
}

fn session_ready() -> Result {
    let signature = env::var("HYPRLAND_INSTANCE_SIGNATURE")
        .map_err(|_| "Hyprland session is missing from this terminal's environment")?;
    let instances = query("hyprctl", &["instances"])?;
    let header = format!("instance {signature}:");
    let instance = instances
        .split("\n\n")
        .find(|instance| instance.trim_start().starts_with(&header))
        .ok_or("This terminal's Hyprland instance is gone. Log out and back in to start a fresh desktop session")?;
    let pid = instance
        .lines()
        .find_map(|line| line.trim().strip_prefix("pid: "))
        .and_then(|pid| pid.parse::<u32>().ok())
        .ok_or("Could not read the Hyprland instance's process ID")?;
    if fs::read(format!("/proc/{pid}/cmdline")).is_ok_and(|args| {
        args.split(|byte| *byte == 0)
            .any(|arg| arg == b"--safe-mode")
    }) {
        return Err("Hyprland is running in safe mode. Log out and back in to load the desktop configuration and plugins".into());
    }
    compositor()
}

fn compositor() -> Result {
    let version = query("hyprctl", &["version"])?;
    if !version.contains("Hyprland") {
        return Err("Hyprland did not answer its version probe".into());
    }
    Ok(())
}

fn bar_ipc(method: &str) -> Result<String> {
    query("quickshell", &["-c", "bar", "ipc", "call", "bar", method])
}

fn bar_list() -> Result<String> {
    query("quickshell", &["-c", "bar", "list"])
}

fn bar_disabled() -> bool {
    [
        "/tmp/quickshell_waybar_state",
        "/tmp/quickshell_widgets_state",
    ]
    .iter()
    .any(|path| fs::read_to_string(path).is_ok_and(|text| text.trim() == "false"))
}

fn bar_ready() -> Result<&'static str> {
    if bar_ipc("ping")? != "pong" {
        return Err("Bar IPC did not return pong".into());
    }
    match bar_ipc("desktopReady")?.as_str() {
        "hidden" => Ok("Bar IPC is ready (bar hidden)"),
        "ready" => {
            let layers = query("hyprctl", &["layers"])?;
            if layers.lines().any(|line| {
                line.contains("namespace: quickshell-bar,")
                    || line.contains("namespace: quickshell-bar-top,")
            }) {
                Ok("Bar IPC is ready and the bar is mapped")
            } else {
                Err("Bar IPC is ready, waiting for a mapped bar layer".into())
            }
        }
        _ => Err("Bar IPC is ready, waiting for screen and workspace data".into()),
    }
}

fn notifications_ready() -> Result {
    let owner = query(
        "busctl",
        &[
            "--user",
            "call",
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameHasOwner",
            "s",
            "org.freedesktop.Notifications",
        ],
    )?;
    if owner != "b true" {
        return Err("No notification server owns org.freedesktop.Notifications".into());
    }
    query(
        "busctl",
        &[
            "--user",
            "call",
            "org.freedesktop.Notifications",
            "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications",
            "GetServerInformation",
        ],
    )?;
    Ok(())
}

pub fn diagnose() -> Result {
    if env::var_os("WAYLAND_DISPLAY").is_none() {
        step("Skipping desktop probes outside the Wayland session");
        return Ok(());
    }
    session_ready().map_err(|err| format!("Compositor: {err}"))?;
    step("Hyprland compositor is responding");
    let config = query("hyprctl", &["configerrors"]).and_then(|errors| {
        if errors.is_empty() {
            Ok("Hyprland reports no configuration errors")
        } else {
            Err(errors)
        }
    });
    let bar = if bar_disabled() && bar_list().is_ok_and(|list| !list.contains("Process ID:")) {
        Ok("Bar is disabled")
    } else {
        bar_ready()
    };
    let notifications = notifications_ready().map(|()| "Notification server is responding");
    let mut healthy = true;
    for (name, check) in [
        ("Hyprland configuration", config),
        ("Bar", bar),
        ("Notifications", notifications),
    ] {
        match check {
            Ok(message) => step(message),
            Err(err) => {
                healthy = false;
                step(&format!("{name}: {err}"));
            }
        }
    }
    if healthy {
        Ok(())
    } else {
        Err("Desktop readiness check reported problems".into())
    }
}

pub fn restart_bar() -> Result {
    if env::var_os("WAYLAND_DISPLAY").is_none() {
        return Err("Run apos restart-bar from the target Wayland session".into());
    }
    compositor()?;
    let hidden = bar_ipc("desktopReady").as_deref() == Ok("hidden");
    if bar_list()?.contains("Process ID:") {
        step("Stopping the Quickshell bar");
        // Quickshell scopes this kill to the bar config on the current display.
        Command::new("timeout")
            .args(["10s", "quickshell", "-c", "bar", "kill"])
            .status()
            .map_err(|err| format!("Could not stop the bar ({err})"))?
            .success()
            .then_some(())
            .ok_or("Could not stop the bar")?;
    }

    step("Starting the Quickshell bar");
    let mut command = Command::new("uwsm");
    command.args(["app", "--", "env"]);
    if hidden {
        command.arg("APOS_BAR_START_HIDDEN=1");
    }
    let mut launcher = command
        .args(["quickshell", "--config", "bar", "--no-duplicate"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|err| format!("Could not launch the bar ({err})"))?;
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        if let Some(status) = launcher
            .try_wait()
            .map_err(|err| format!("Could not check the bar launcher ({err})"))?
            && !status.success()
        {
            return Err(format!("Bar launch failed ({status})"));
        }
        match bar_ready() {
            Ok(message) => {
                step(message);
                return Ok(());
            }
            Err(err) if Instant::now() >= deadline => {
                return Err(format!("Bar did not become ready ({err})"));
            }
            Err(_) => std::thread::sleep(Duration::from_millis(250)),
        }
    }
}
