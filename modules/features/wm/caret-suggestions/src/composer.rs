use std::{
    ffi::OsString,
    fs,
    io::{ErrorKind, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use anyhow::{Context, Result, ensure};

fn compose(initial: &str, single_line: bool) -> Result<Option<String>> {
    let config =
        std::env::var_os("DOTY_CARET_COMPOSER").context("Composer QML is not configured")?;
    let runtime = std::env::var_os("XDG_RUNTIME_DIR").context("Wayland runtime is unavailable")?;
    let directory = tempfile::Builder::new()
        .prefix("doty-compose-")
        .tempdir_in(runtime)?;
    let input = directory.path().join("input");
    let output = directory.path().join("output");
    fs::write(&input, initial)?;
    let quickshell =
        std::env::var_os("DOTY_CARET_QUICKSHELL").unwrap_or_else(|| "quickshell".into());
    let status = Command::new(quickshell)
        .arg("--path")
        .arg(config)
        .env("DOTY_COMPOSE_INPUT", input)
        .env("DOTY_COMPOSE_OUTPUT", &output)
        .env(
            "DOTY_COMPOSE_SINGLE_LINE",
            if single_line { "1" } else { "0" },
        )
        .env("QT_QPA_PLATFORM", "wayland")
        .env("QT_WAYLAND_TEXT_INPUT_PROTOCOL", "zwp_text_input_v3")
        .status()
        .context("Starting Quickshell composer")?;
    ensure!(status.success(), "Quickshell composer exited with {status}");
    match fs::read_to_string(output) {
        Ok(text) => Ok(Some(text)),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

pub fn edit(path: PathBuf) -> Result<()> {
    let original = fs::read_to_string(&path)?;
    if let Some(draft) = compose(&original, false)? {
        ensure!(
            fs::read_to_string(&path)? == original,
            "Prompt changed while the composer was open"
        );
        fs::write(path, draft)?;
    }
    Ok(())
}

fn pane_identity(socket: &Path, pane: &OsString) -> Result<String> {
    let output = Command::new("tmux")
        .arg("-S")
        .arg(socket)
        .args(["display-message", "-p", "-t"])
        .arg(pane)
        .arg("#{pane_id}:#{pane_pid}:#{pane_dead}:#{pane_in_mode}:#{pane_current_command}")
        .output()?;
    ensure!(
        output.status.success(),
        "The original tmux pane is unavailable"
    );
    let identity = String::from_utf8(output.stdout)?;
    let fields: Vec<_> = identity.trim().splitn(5, ':').collect();
    ensure!(
        fields.len() == 5 && fields[2] == "0" && fields[3] == "0",
        "The original tmux pane is unavailable for input"
    );
    Ok(identity)
}

pub fn tmux(socket: PathBuf, pane: OsString) -> Result<()> {
    let before = pane_identity(&socket, &pane)?;
    let Some(draft) = compose("", true)? else {
        return Ok(());
    };
    if draft.is_empty() {
        return Ok(());
    }
    ensure!(
        !draft.chars().any(char::is_control),
        "Use the CLI's external-editor shortcut for multiline prompts"
    );
    ensure!(
        pane_identity(&socket, &pane)? == before,
        "The tmux destination changed while the composer was open"
    );

    // A private buffer targets the original pane, independent of X/Wayland focus.
    let buffer = format!("doty-caret-{}", std::process::id());
    let mut child = Command::new("tmux")
        .arg("-S")
        .arg(&socket)
        .args([
            "load-buffer",
            "-b",
            &buffer,
            "-",
            ";",
            "paste-buffer",
            "-p",
            "-d",
            "-b",
            &buffer,
            "-t",
        ])
        .arg(pane)
        .stdin(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .take()
        .context("Opening tmux paste input")?
        .write_all(draft.as_bytes())?;
    ensure!(
        child.wait()?.success(),
        "Could not paste into the original tmux pane"
    );
    Ok(())
}
