use std::env;
use std::fs;
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use apos::state_file::atomic_write;
use apos::wallpaper::style::{self, Style};
use apos::wallpaper::{Revision, is_video, outline, supports_outline, thumbnail_cache};

#[derive(Clone, Copy, PartialEq)]
enum Action {
    Set,
    Preview,
    Commit,
    Restore,
    Refresh,
}

fn process_exists(name: &str) -> bool {
    Command::new("pgrep")
        .args(["-x", name])
        .stdout(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}

fn kill_mpvpaper() {
    if !Command::new("pkill")
        .args(["-x", "mpvpaper"])
        .status()
        .is_ok_and(|status| status.success())
    {
        return;
    }
    for _ in 0..20 {
        if !process_exists("mpvpaper") {
            return;
        }
        thread::sleep(Duration::from_millis(10));
    }
    let _ = Command::new("pkill")
        .args(["-KILL", "-x", "mpvpaper"])
        .status();
}

fn play_video(path: &Path) -> io::Result<()> {
    let mut options = String::from(
        "--loop --no-audio --hwdec=no --load-scripts=no --cache=no --demuxer-max-bytes=10M --vd-lavc-fast=yes --vd-lavc-skiploopfilter=all --vf=fps=30 --scale=bilinear --cscale=bilinear --dscale=bilinear --sws-scaler=fast-bilinear --correct-downscaling=no --linear-downscaling=no --sigmoid-upscaling=no --hdr-compute-peak=no --input-ipc-server=/tmp/mpvpaper-ipc",
    );
    if apos::read_trimmed(&apos::cache_dir().join("live_wallpaper_paused")).as_deref()
        == Some("true")
    {
        options.push_str(" --pause");
    }
    let log = fs::File::create("/tmp/mpvpaper_rust.log")?;
    kill_mpvpaper();
    Command::new("uwsm")
        .args(["app", "--", "mpvpaper", "-o", &options, "*"])
        .arg(path)
        .stdout(log.try_clone()?)
        .stderr(log)
        .spawn()?;
    Ok(())
}

fn awww_outputs() -> Option<String> {
    let output = Command::new("awww").arg("query").output().ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

fn ensure_awww() -> io::Result<String> {
    if let Some(outputs) = awww_outputs() {
        return Ok(outputs);
    }
    Command::new("uwsm")
        .args(["app", "--", "awww-daemon"])
        .spawn()?;
    for _ in 0..20 {
        thread::sleep(Duration::from_millis(50));
        if let Some(outputs) = awww_outputs() {
            return Ok(outputs);
        }
    }
    Err(io::Error::other("awww-daemon did not become ready"))
}

fn already_displayed(outputs: &str, path: &Path) -> bool {
    path.to_str().is_some_and(|path| {
        !outputs.trim().is_empty()
            && outputs.lines().all(|line| {
                line.split_once("currently displaying: image: ")
                    .is_some_and(|(_, displayed)| displayed == path)
            })
    })
}

fn video_layer_ready() -> bool {
    let Ok(output) = Command::new("hyprctl").args(["-j", "layers"]).output() else {
        return false;
    };
    if !output.status.success() {
        return false;
    }
    let Ok(layers) = serde_json::from_slice::<serde_json::Value>(&output.stdout) else {
        return false;
    };
    layers.as_object().is_some_and(|monitors| {
        !monitors.is_empty()
            && monitors.values().all(|monitor| {
                monitor["levels"]["0"].as_array().is_some_and(|surfaces| {
                    surfaces.iter().any(|surface| {
                        surface["namespace"] == "mpvpaper"
                            && surface["w"].as_u64().is_some_and(|width| width > 0)
                            && surface["h"].as_u64().is_some_and(|height| height > 0)
                    })
                })
            })
    })
}

fn wait_until_displayed(path: &Path, video: bool) -> io::Result<()> {
    let deadline = Instant::now() + Duration::from_secs(4);
    loop {
        let ready = if video {
            video_layer_ready()
        } else {
            awww_outputs().is_some_and(|outputs| already_displayed(&outputs, path))
        };
        if ready {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "wallpaper renderer did not present the restored wallpaper",
            ));
        }
        thread::sleep(Duration::from_millis(50));
    }
}

fn show_transition(
    path: &Path,
    field: &Path,
    outline: bool,
    preview: bool,
    superseded: &impl Fn() -> bool,
) -> io::Result<bool> {
    let config = apos::quickshell_dir().join("wallpaper_transition/shell.qml");
    if !config.is_file() || path.to_str().is_none() || field.to_str().is_none() {
        return Ok(false);
    }
    let mut renderer = Command::new("quickshell")
        .arg("--path")
        .arg(config)
        .env("APOS_WALLPAPER_IMAGE", path)
        .env("APOS_WALLPAPER_FIELD", field)
        .env("APOS_WALLPAPER_PREVIEW", if preview { "1" } else { "0" })
        .env(
            "APOS_WALLPAPER_MODE",
            if outline { "outline" } else { "colonies" },
        )
        .spawn()?;
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(status) = renderer.try_wait()? {
            return Ok(status.success());
        }
        if superseded() {
            let _ = renderer.kill();
            let _ = renderer.wait();
            return Err(io::Error::from(io::ErrorKind::Interrupted));
        }
        if Instant::now() >= deadline {
            let _ = renderer.kill();
            let _ = renderer.wait();
            return Ok(false);
        }
        thread::sleep(Duration::from_millis(20));
    }
}

fn show_image(
    source: &Path,
    path: &Path,
    action: Action,
    previous: &[u8],
    current: &[u8],
    superseded: &impl Fn() -> bool,
) -> io::Result<()> {
    let outputs = ensure_awww()?;
    let video_running = process_exists("mpvpaper");
    if previous == current && !video_running && already_displayed(&outputs, path) {
        return Ok(());
    }

    let animate = !matches!(action, Action::Restore | Action::Refresh);
    let same_source =
        previous.split(|&byte| byte == 0).next() == Some(source.as_os_str().as_bytes());
    let preview = action == Action::Preview;
    if animate && !same_source && supports_outline(source) {
        let cache = thumbnail_cache();
        let result = if let Some(field) = outline::cached_outline(&cache, source) {
            show_transition(path, &field, true, preview, superseded)
        } else if let Some(field) = outline::cached_colonies(&cache, source) {
            show_transition(path, &field, false, preview, superseded)
        } else {
            Ok(false)
        };
        match result {
            Ok(true) => {
                if video_running {
                    kill_mpvpaper();
                }
                return Ok(());
            }
            Ok(false) => {}
            Err(err) if err.kind() == io::ErrorKind::Interrupted => return Err(err),
            Err(err) => eprintln!("Wallpaper transition unavailable: {err}"),
        }
    }

    let mut command = Command::new("awww");
    command.arg("img").arg(path);
    if animate {
        command.args([
            "--transition-type",
            "fade",
            "--transition-duration",
            if same_source {
                "0.36"
            } else if preview {
                "0.24"
            } else {
                "0.45"
            },
        ]);
    } else {
        command.args(["--transition-type", "none"]);
    }
    if !command.status()?.success() {
        return Err(io::Error::other("awww could not set the wallpaper"));
    }
    if video_running {
        kill_mpvpaper();
    }
    Ok(())
}

fn run() -> io::Result<()> {
    let mut args = env::args_os().skip(1);
    let Some(first) = args.next() else {
        return Err(io::Error::other(
            "usage: set_wallpaper [--preview|--commit|--restore|--refresh] WALLPAPER [COLORSCHEME_MODE] [--style PALETTE STRENGTH]",
        ));
    };
    if first == "--styles" {
        println!("{}", serde_json::to_string(&style::catalog())?);
        return Ok(());
    }
    if first == "--grade-preview" {
        let input = args
            .next()
            .ok_or_else(|| io::Error::other("missing thumbnail path"))?;
        let options: Vec<_> = args.collect();
        let (_, style) = style::parse_options(&options)?;
        let output = style::preview(Path::new(&input), &style.unwrap_or_default())?;
        println!("{}", output.display());
        return Ok(());
    }
    let action = match first.to_str() {
        Some("--preview") => Action::Preview,
        Some("--commit") => Action::Commit,
        Some("--restore") => Action::Restore,
        Some("--refresh") => Action::Refresh,
        _ => Action::Set,
    };
    let source = if action == Action::Set {
        first
    } else {
        args.next()
            .ok_or_else(|| io::Error::other("missing wallpaper path"))?
    };
    let path = fs::canonicalize(source)?;
    if !path.is_file() {
        return Err(io::Error::other("wallpaper must be a file"));
    }
    let options: Vec<_> = args.collect();
    let (mode, requested_style) = style::parse_options(&options)?;

    let state = env::var_os("XDG_RUNTIME_DIR")
        .map(|dir| PathBuf::from(dir).join("apos"))
        .unwrap_or_else(apos::cache_dir);
    fs::create_dir_all(&state)?;

    // Only the most recent queued preview needs to run. A commit also
    // supersedes previews that haven't acquired the apply lock yet.
    let pending = state.join("wallpaper-request");
    let request = if action == Action::Refresh {
        None
    } else {
        let request = tempfile::NamedTempFile::new_in(&state)?;
        atomic_write(&pending, request.path().as_os_str().as_bytes())?;
        Some(request)
    };
    let lock = fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(state.join("wallpaper.lock"))?;
    let superseded = || {
        action == Action::Preview
            && request.as_ref().is_some_and(|request| {
                fs::read(&pending)
                    .is_ok_and(|latest| latest != request.path().as_os_str().as_bytes())
            })
    };
    if superseded() {
        return Ok(());
    }

    // Warm a saved still grade before taking the display lock. Browsing can
    // show the saved filter even on a cache miss, and newer requests can move on.
    let prepared_preview = if action == Action::Preview && supports_outline(&path) {
        let appearance = requested_style
            .clone()
            .map_or_else(|| style::saved(&path), Ok)?;
        let revision = Revision::read(&path)?;
        let display = style::render(&path, &appearance, false)?;
        Some((appearance, revision, display))
    } else {
        None
    };
    lock.lock()?;
    if superseded() {
        return Ok(());
    }

    let applied = state.join("wallpaper-applied");
    let previous = fs::read(&applied).unwrap_or_default();
    let path_bytes = path.as_os_str().as_bytes();
    if action == Action::Refresh && previous.split(|&byte| byte == 0).next() != Some(path_bytes) {
        return Ok(());
    }
    let saved_style = style::saved(&path)?;
    let appearance = requested_style.as_ref().unwrap_or(&saved_style);
    let display = if let Some((prepared_style, revision, display)) = prepared_preview
        && &prepared_style == appearance
        && Revision::read(&path)? == revision
    {
        display
    } else {
        // Animated wallpapers only reuse full grades during browsing.
        style::render(&path, appearance, action == Action::Preview)?
    };
    let mut current = path_bytes.to_vec();
    current.push(0);
    current.extend_from_slice(format!("{:?}", Revision::read(&display)?).as_bytes());
    current.push(0);
    current.extend_from_slice(display.as_os_str().as_bytes());
    let video = is_video(&display);
    if video {
        if previous != current || !process_exists("mpvpaper") {
            play_video(&display)?;
        }
    } else {
        if let Err(error) = show_image(&path, &display, action, &previous, &current, &superseded) {
            if action == Action::Preview && error.kind() == io::ErrorKind::Interrupted {
                return Ok(());
            }
            return Err(error);
        }
    }
    if action == Action::Restore {
        wait_until_displayed(&display, video)?;
    }
    atomic_write(&applied, &current)?;

    if action == Action::Commit {
        let mut theme = Command::new(apos::dotfiles_dir().join("modules/scripts/theme_switcher"));
        theme.arg("wallpaper").arg(&path);
        if let Some(mode) = mode {
            theme.arg(mode);
        }
        let Style { palette, strength } = appearance;
        theme.args(["--style", palette, &strength.to_string()]);
        if !theme.status()?.success() {
            return Err(io::Error::other(
                "theme_switcher failed to apply the wallpaper palette",
            ));
        }
        if requested_style.is_some() {
            style::remember(&path, appearance)?;
        }
        atomic_write(&apos::home_dir().join(".cache/last_wallpaper"), path_bytes)?;
    }
    Ok(())
}

fn main() {
    if let Err(err) = run() {
        eprintln!("set_wallpaper: {err}");
        std::process::exit(1);
    }
}
