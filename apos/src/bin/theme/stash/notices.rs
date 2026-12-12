use std::env;
use std::fs;
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

use serde_json::json;

use crate::index::Published;

fn session_bus() -> Option<std::ffi::OsString> {
    if let Some(address) = env::var_os("DBUS_SESSION_BUS_ADDRESS").filter(|addr| !addr.is_empty()) {
        return Some(address);
    }
    // A service started at boot inherits no graphical-session environment.
    let uid = unsafe { libc::geteuid() };
    let socket = PathBuf::from(format!("/run/user/{uid}/bus"));
    socket
        .metadata()
        .ok()?
        .file_type()
        .is_socket()
        .then(|| format!("unix:path={}", socket.display()).into())
}

fn escaped(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn send(
    title: &str,
    body: &str,
    image: Option<&Path>,
    actions: &[(&str, &str, Option<i64>)],
    failed: bool,
) {
    let Some(bus) = session_bus() else { return };
    let Some(executable) = env::var_os("STASH_ACTION_COMMAND")
        .or_else(|| env::current_exe().ok().map(PathBuf::into_os_string))
    else {
        return;
    };
    let executable = executable.to_string_lossy();
    let actions: Vec<_> = actions
        .iter()
        .map(|(label, command, id)| {
            let mut argv = vec![executable.to_string(), command.to_string()];
            if let Some(id) = id {
                argv.push(id.to_string());
            }
            json!({"label": label, "argv": argv})
        })
        .collect();
    let mut hints = Vec::new();
    if !actions.is_empty() {
        hints.push(("apos-actions", "s", json!(actions).to_string()));
    }
    if let Some(path) = image.and_then(Path::to_str) {
        hints.push(("image-path", "s", path.to_owned()));
    }
    if failed {
        hints.push(("urgency", "y", "2".into()));
    }
    let status = Command::new("busctl")
        .env("DBUS_SESSION_BUS_ADDRESS", bus)
        .args([
            "--user",
            "--timeout=2",
            "--",
            "call",
            "org.freedesktop.Notifications",
            "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications",
            "Notify",
            "susssasa{sv}i",
            "Wallpaper Stash",
            "0",
            "image-x-generic",
            title,
            body,
            "0",
            &hints.len().to_string(),
        ])
        .args(
            hints
                .iter()
                .flat_map(|(key, ty, value)| [*key, *ty, value.as_str()]),
        )
        .arg(if failed { "15000" } else { "10000" })
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    if !status.is_ok_and(|status| status.success()) {
        eprintln!("Could not send desktop notification: {title}");
    }
}

fn thumbnail(id: i64, preview: &Path) -> Option<PathBuf> {
    let directory = apos::wallpaper::thumbnail_cache().join("stash-notices");
    fs::create_dir_all(&directory).ok()?;
    let path = directory.join(format!("{id}.jpg"));
    let status = crate::power::run(
        Command::new("magick")
            .args(["-limit", "thread", "1"])
            .arg(preview)
            .args(["-thumbnail", "384x256>", "-strip"])
            .arg(&path)
            .stdout(Stdio::null())
            .stderr(Stdio::null()),
        Duration::from_secs(10),
        "notification thumbnail",
    )
    .ok()?;
    if !status.success() {
        return None;
    }

    let mut files: Vec<_> = fs::read_dir(&directory)
        .ok()?
        .flatten()
        .filter(|file| {
            file.path() != path && file.path().extension().is_some_and(|ext| ext == "jpg")
        })
        .filter_map(|file| Some((file.metadata().ok()?.modified().ok()?, file.path())))
        .collect();
    files.sort_unstable_by(|a, b| b.0.cmp(&a.0));
    for (_, old) in files.into_iter().skip(59) {
        let _ = fs::remove_file(old);
    }
    Some(path)
}

fn location(path: &Path) -> String {
    let parent = path.parent().unwrap_or(path);
    match parent.strip_prefix(apos::home_dir()) {
        Ok(relative) => format!("~/{}", relative.display()),
        Err(_) => parent.display().to_string(),
    }
}

pub fn imported(item: &Published, preview: Option<&Path>) {
    if session_bus().is_none() {
        return;
    }
    let preview = if let Some(preview) = preview {
        thumbnail(item.id, preview)
    } else {
        tempfile::tempdir().ok().and_then(|temp| {
            let preview = temp.path().join("preview.png");
            crate::files::prepare(&item.destination, &preview).ok()?;
            thumbnail(item.id, &preview)
        })
    };
    let name = item
        .destination
        .file_name()
        .unwrap_or_default()
        .to_string_lossy();
    let label = if item.review {
        "Saved for review"
    } else {
        "Saved to"
    };
    let body = format!("{label} {}", escaped(&location(&item.destination)));
    let mut actions = vec![("Open folder", "open", Some(item.id))];
    if item.desktop {
        actions.push(("Copy to Apostrophe", "copy", Some(item.id)));
    }
    send(&name, &body, preview.as_deref(), &actions, false);
}

pub fn duplicates_trashed(count: usize) {
    send(
        "Exact wallpaper duplicates cleared",
        &format!("{count} exact duplicate(s) moved to desktop Trash."),
        None,
        &[("Open Stash", "open-stash", None)],
        false,
    );
}

pub fn batch(saved: usize, review: usize, duplicates: usize, trashed: usize) {
    let mut body = format!("{saved} images saved to the stash.");
    if review > 0 {
        body.push_str(&format!(" {review} need review."));
    }
    if duplicates > 0 {
        body.push_str(&format!(" {duplicates} duplicates kept separately."));
    }
    if trashed > 0 {
        body.push_str(&format!(" {trashed} exact duplicate(s) moved to Trash."));
    }
    send(
        "Wallpaper batch processed",
        &body,
        None,
        &[("Open Stash", "open-stash", None)],
        false,
    );
}

pub fn copied(id: i64, path: &Path) {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    send(
        "Copied to Apostrophe wallpapers",
        &format!("{}\nSaved to {}", escaped(&name), escaped(&location(path))),
        None,
        &[
            ("Open Apostrophe wallpapers", "open-dotfiles", None),
            ("Open stash folder", "open", Some(id)),
        ],
        false,
    );
}

pub fn failure(title: &str, message: &str, command: &str, id: Option<i64>) {
    let body = escaped(&message.chars().take(300).collect::<String>());
    send(title, &body, None, &[("Retry", command, id)], true);
}

pub fn wallhaven_failed(message: &str) {
    send(
        "Could not add Wallhaven wallpaper",
        &escaped(message),
        None,
        &[],
        true,
    );
}
