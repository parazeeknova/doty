use super::*;
use serde::Deserialize;
use std::collections::HashSet;
use std::fmt;
use std::time::Duration;

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

impl Rect {
    pub fn area(self) -> i64 {
        i64::from(self.w) * i64::from(self.h)
    }

    fn contains(self, (x, y): (i32, i32)) -> bool {
        x >= self.x && x < self.x + self.w && y >= self.y && y < self.y + self.h
    }

    fn center(self) -> (i32, i32) {
        (self.x + self.w / 2, self.y + self.h / 2)
    }
}

impl fmt::Display for Rect {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{},{} {}x{}", self.x, self.y, self.w, self.h)
    }
}

impl std::str::FromStr for Rect {
    type Err = Box<dyn std::error::Error>;

    fn from_str(line: &str) -> Result<Self> {
        let (point, size) = line.split_once(' ').ok_or("Invalid region")?;
        let (x, y) = point.split_once(',').ok_or("Invalid region origin")?;
        let (w, h) = size.split_once('x').ok_or("Invalid region dimensions")?;
        let rect = Self {
            x: x.parse()?,
            y: y.parse()?,
            w: w.parse()?,
            h: h.parse()?,
        };
        if rect.w <= 0 || rect.h <= 0 {
            return Err("Region must have positive dimensions".into());
        }
        Ok(rect)
    }
}

#[derive(Deserialize)]
pub struct Monitor {
    pub name: String,
    width: f64,
    height: f64,
    scale: f64,
    transform: u8,
    x: i32,
    y: i32,
    pub focused: bool,
    #[serde(rename = "activeWorkspace")]
    active_workspace: Workspace,
    #[serde(rename = "specialWorkspace")]
    special_workspace: Option<Workspace>,
    #[serde(rename = "mirrorOf")]
    mirror_of: Option<String>,
    #[serde(rename = "refreshRate")]
    pub refresh_rate: f64,
}

impl Monitor {
    pub fn rect(&self) -> Rect {
        let (w, h) = if self.transform % 2 == 1 {
            (self.height, self.width)
        } else {
            (self.width, self.height)
        };
        Rect {
            x: self.x,
            y: self.y,
            w: (w / self.scale).round() as i32,
            h: (h / self.scale).round() as i32,
        }
    }
}

#[derive(Deserialize)]
struct Workspace {
    #[serde(default)]
    id: i64,
}

#[derive(Deserialize)]
struct Window {
    at: [i32; 2],
    size: [i32; 2],
    workspace: Workspace,
    hidden: bool,
    mapped: bool,
    #[serde(default)]
    pinned: bool,
}

pub fn monitors() -> Result<Vec<Monitor>> {
    let mut monitors: Vec<Monitor> =
        serde_json::from_slice(&bytes(Command::new("hyprctl").args(["-j", "monitors"]))?)?;
    monitors.retain(|monitor| {
        monitor
            .mirror_of
            .as_deref()
            .is_none_or(|name| name.is_empty() || name == "none")
    });
    Ok(monitors)
}

pub fn focused(monitors: &[Monitor]) -> Result<&Monitor> {
    monitors
        .iter()
        .find(|monitor| monitor.focused)
        .ok_or_else(|| "No focused monitor".into())
}

fn windows(monitors: &[Monitor]) -> Result<Vec<Rect>> {
    let windows: Vec<Window> =
        serde_json::from_slice(&bytes(Command::new("hyprctl").args(["-j", "clients"]))?)?;
    let workspaces: HashSet<_> = monitors
        .iter()
        .flat_map(|monitor| {
            std::iter::once(monitor.active_workspace.id).chain(
                monitor
                    .special_workspace
                    .iter()
                    .map(|workspace| workspace.id)
                    .filter(|id| *id != 0),
            )
        })
        .collect();
    let mut rects: Vec<_> = windows
        .into_iter()
        .filter(|window| {
            window.mapped
                && !window.hidden
                && (window.pinned || workspaces.contains(&window.workspace.id))
        })
        .filter(|window| window.size[0] > 0 && window.size[1] > 0)
        .map(|window| Rect {
            x: window.at[0],
            y: window.at[1],
            w: window.size[0],
            h: window.size[1],
        })
        .collect();
    rects.sort_by_key(|rect| (rect.y, rect.x, rect.w, rect.h));
    rects.dedup();
    Ok(rects)
}

fn at(rects: &[Rect], point: (i32, i32)) -> Option<Rect> {
    rects
        .iter()
        .copied()
        .filter(|rect| rect.contains(point))
        .min_by_key(|rect| rect.area())
}

fn cursor() -> Result<(i32, i32)> {
    let value: serde_json::Value =
        serde_json::from_slice(&bytes(Command::new("hyprctl").args(["-j", "cursorpos"]))?)?;
    Ok((
        value["x"].as_f64().ok_or("Missing cursor x")?.round() as i32,
        value["y"].as_f64().ok_or("Missing cursor y")?.round() as i32,
    ))
}

fn reachable(rect: Rect, rects: &[Rect]) -> Option<(i32, i32)> {
    [4, 3, 5, 2, 6, 1, 7]
        .into_iter()
        .flat_map(|x| {
            [4, 3, 5, 2, 6, 1, 7]
                .into_iter()
                .map(move |y| (rect.x + rect.w * x / 8, rect.y + rect.h * y / 8))
        })
        .find(|point| at(rects, *point) == Some(rect))
}

fn navigate(direction: &str, rects: &[Rect], point: (i32, i32)) -> Result {
    let candidates: Vec<_> = rects
        .iter()
        .copied()
        .filter_map(|rect| reachable(rect, rects).map(|point| (rect, point)))
        .collect();
    if candidates.is_empty() {
        return Ok(());
    }
    let current = at(rects, point);
    let index = candidates
        .iter()
        .position(|(rect, _)| Some(*rect) == current);
    let len = candidates.len();
    let target = match direction {
        "next" => candidates.get(index.map_or(0, |i| (i + 1) % len)),
        "prev" => candidates.get(index.map_or(len - 1, |i| (i + len - 1) % len)),
        _ => {
            let (x, y) = current.map_or(point, Rect::center);
            candidates
                .iter()
                .filter_map(|candidate| {
                    let (cx, cy) = candidate.0.center();
                    let (primary, cross) = match direction {
                        "left" => (x - cx, cy - y),
                        "right" => (cx - x, cy - y),
                        "up" => (y - cy, cx - x),
                        "down" => (cy - y, cx - x),
                        _ => return None,
                    };
                    (primary > 0).then_some((primary + 2 * cross.abs(), candidate))
                })
                .min_by_key(|(score, _)| *score)
                .map(|(_, candidate)| candidate)
        }
    };
    if let Some((_, (x, y))) = target {
        text(Command::new("hyprctl").arg("eval").arg(format!(
            "hl.dispatch(hl.dsp.cursor.move({{ x = {x}, y = {y} }}))"
        )))?;
    }
    Ok(())
}

pub struct Selection {
    pub rect: Rect,
    _freeze: Running,
    _lock: File,
}

pub fn pick(mode: &str) -> Result<Option<Selection>> {
    pick_until(mode, || false)
}

pub fn pick_until(mode: &str, cancelled: impl Fn() -> bool) -> Result<Option<Selection>> {
    let lock = lock("capture")?;
    lock.try_lock()
        .map_err(|_| "A capture picker is already open")?;
    let control = Control::bind("capture")?;
    let directory = runtime()?;
    match fs::remove_file(directory.join("capture-active")) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    let mut marker = tempfile::Builder::new()
        .prefix("capture-active")
        .rand_bytes(0)
        .tempfile_in(directory)?;
    writeln!(marker, "{}", std::process::id())?;
    let monitors = monitors()?;
    let rects = windows(&monitors)?;
    let outputs: Vec<_> = monitors.iter().map(Monitor::rect).collect();
    let mut freeze = Running(
        Command::new("hyprpicker")
            .args(["-r", "-z"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?,
    );
    std::thread::sleep(Duration::from_millis(120));
    if freeze.0.try_wait()?.is_some() {
        return Err("Could not freeze the screen with hyprpicker".into());
    }
    let mut picker = Command::new("slurp");
    picker.args(["-b", "#1d2021b0", "-c", "#d5c4a1ff", "-s", "#00000000"]);
    if mode == "window" {
        picker.arg("-r");
    }
    let mut picker = Running(
        picker
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?,
    );
    let mut stdin = picker.0.stdin.take().unwrap();
    for rect in rects.iter().chain(&outputs) {
        if let Err(error) = writeln!(stdin, "{rect}")
            && error.kind() != io::ErrorKind::BrokenPipe
        {
            return Err(error.into());
        }
    }
    drop(stdin);
    let rect = loop {
        if interrupted() || cancelled() {
            break None;
        }
        if let Some(message) = control.message() {
            match message.as_str() {
                "cancel" => break None,
                "screen" => break Some(focused(&monitors)?.rect()),
                "window" => {
                    let point = cursor()?;
                    break at(&rects, point)
                        .or_else(|| at(&outputs, point))
                        .or(Some(focused(&monitors)?.rect()));
                }
                direction => navigate(direction, &rects, cursor()?)?,
            }
        }
        if let Some(status) = picker.0.try_wait()? {
            if !status.success() {
                break None;
            }
            let mut stdout = String::new();
            use std::io::Read;
            picker
                .0
                .stdout
                .take()
                .unwrap()
                .read_to_string(&mut stdout)?;
            let selected: Rect = stdout.trim().parse()?;
            let point = (selected.x, selected.y);
            break Some(if mode != "window" && selected.area() < 20 {
                at(&rects, point)
                    .or_else(|| at(&outputs, point))
                    .unwrap_or(selected)
            } else {
                selected
            });
        }
        std::thread::sleep(Duration::from_millis(30));
    };
    drop(picker);
    Ok(rect.map(|rect| Selection {
        rect,
        _freeze: freeze,
        _lock: lock,
    }))
}

fn screenshot(mode: &str) -> Result<Option<Vec<u8>>> {
    if mode == "screen" {
        let monitors = monitors()?;
        let monitor = focused(&monitors)?;
        return bytes(Command::new("grim").args(["-o", &monitor.name, "-"])).map(Some);
    }
    let Some(selection) = pick(mode)? else {
        return Ok(None);
    };
    let image = bytes(Command::new("grim").args(["-g", &selection.rect.to_string(), "-"]))?;
    Ok(Some(image))
}

fn notify_screenshot(path: &Path) {
    let Ok(path) = path.canonicalize() else {
        notify("Screenshot saved", "Copied to clipboard");
        return;
    };
    let Some(path) = path.to_str() else {
        notify("Screenshot saved", "Copied to clipboard");
        return;
    };
    let actions = serde_json::json!([
        { "label": "Open image", "argv": ["xdg-open", path] },
        {
            "label": "Copy to clipboard",
            "argv": ["wabi-desktop", "clipboard", "paste-file", "--copy-only", path]
        }
    ]);
    send_notification(
        "Screenshot saved",
        "Copied to clipboard",
        "10000",
        &[
            format!("string:image-path:{path}"),
            format!("string:doty-actions:{actions}"),
        ],
    );
}

fn ocr(image: &[u8]) -> Result {
    let lang = std::env::var("WABI_OCR_LANGS").unwrap_or_else(|_| "eng".into());
    let result = with_input(
        Command::new("tesseract").args([
            "stdin",
            "stdout",
            "--dpi",
            "300",
            "--oem",
            "1",
            "--psm",
            "6",
            "-l",
            &lang,
            "-c",
            "preserve_interword_spaces=1",
        ]),
        image,
    )?;
    if !result.status.success() {
        return Err(format!(
            "Tesseract failed: {}",
            String::from_utf8_lossy(&result.stderr).trim()
        )
        .into());
    }
    let text = std::str::from_utf8(&result.stdout)?.trim_end();
    if text.trim().is_empty() {
        notify("OCR", "No text found");
        return Ok(());
    }
    copy(text.as_bytes(), "text/plain;charset=utf-8", false)?;
    wabi::media_db::add_ocr(&wabi::media_db::open()?, text)?;
    media_ping();
    notify("OCR", "Text copied to clipboard");
    Ok(())
}

fn qr(image: &[u8]) -> Result {
    let decoded = with_input(
        Command::new("zbarimg").args(["-q", "--raw", "-Sdisable", "-Sqrcode.enable", "-"]),
        image,
    )?;
    // ZBar appends exactly one record separator.
    let value = decoded
        .stdout
        .strip_suffix(b"\n")
        .unwrap_or(&decoded.stdout);
    if !decoded.status.success() || value.is_empty() {
        notify("QR code", "No QR code found");
        return Ok(());
    }
    copy(value, "text/plain;charset=utf-8", true)?;
    notify("QR code", "Copied to clipboard");
    Ok(())
}

pub fn run(args: &[String]) -> Result {
    let command = args.first().map(String::as_str).unwrap_or("region");
    let options = args.get(1..).unwrap_or_default();
    match (command, options) {
        ("picker", [action])
            if [
                "window", "screen", "next", "prev", "left", "right", "up", "down", "cancel",
            ]
            .contains(&action.as_str()) =>
        {
            send_control("capture", action)
        }
        ("color", []) => {
            let selected = Command::new("hyprpicker").arg("-n").output()?;
            let hex = std::str::from_utf8(&selected.stdout)?.trim();
            if !selected.status.success() || hex.is_empty() {
                return Ok(());
            }
            copy(hex.as_bytes(), "text/plain;charset=utf-8", false)?;
            wabi::media_db::add_color(&wabi::media_db::open()?, hex)?;
            media_ping();
            notify("Color", "Copied to clipboard");
            Ok(())
        }
        ("ocr", [path]) => ocr(&fs::read(path)?),
        ("ocr" | "qr", []) => {
            if let Some(image) = screenshot("region")? {
                if command == "ocr" {
                    ocr(&image)?;
                } else {
                    qr(&image)?;
                }
            }
            Ok(())
        }
        ("region" | "window" | "screen", options)
            if options.is_empty()
                || matches!(options, [flag] if flag == "--edit" || flag == "--copy-only") =>
        {
            let Some(image) = screenshot(command)? else {
                return Ok(());
            };
            if matches!(options, [flag] if flag == "--copy-only") {
                copy(&image, "image/png", false)?;
                notify("Screenshot", "Copied to clipboard");
                return Ok(());
            }
            let directory = media_dir("screenshot_dir", "Screenshots");
            fs::create_dir_all(&directory)?;
            let target = directory.join(filename("Screenshot", "png")?);
            let mut pending = tempfile::Builder::new()
                .suffix(".png")
                .tempfile_in(&directory)?;
            pending.write_all(&image)?;
            if matches!(options, [flag] if flag == "--edit") {
                let edited = tempfile::tempdir_in(&directory)?;
                let output = edited.path().join("edited.png");
                let status = Command::new("swappy")
                    .arg("-f")
                    .arg(pending.path())
                    .arg("-o")
                    .arg(&output)
                    .status()?;
                if !status.success() || !output.is_file() {
                    return Ok(());
                }
                let revised = fs::read(output)?;
                pending.as_file_mut().set_len(0)?;
                use std::io::{Seek, SeekFrom};
                pending.seek(SeekFrom::Start(0))?;
                pending.write_all(&revised)?;
            }
            pending.persist_noclobber(&target)?;
            register_asset("screenshot", &target)?;
            copy(&fs::read(&target)?, "image/png", false)?;
            notify_screenshot(&target);
            Ok(())
        }
        _ => Err("Use capture region, window, screen, ocr, qr, or color".into()),
    }
}
