use super::{Result, bytes, capture, text};
use serde::Deserialize;
use std::fmt::Write as _;
use std::fs::File;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

fn window_size(width: u32, height: u32, screen: (i32, i32)) -> (i32, i32) {
    let (screen_width, screen_height) = (f64::from(screen.0), f64::from(screen.1));
    if width == 0 || height == 0 {
        return (
            (screen_width * 0.65).round() as i32,
            (screen_height * 0.65).round() as i32,
        );
    }

    let max_width = (screen_width * 0.80).round();
    let max_height = (screen_height * 0.82).round();
    let (width, height) = (f64::from(width), f64::from(height));
    let fit = (max_width / width).min(max_height / height);
    let min_long_edge = 520.0_f64.min(max_width).min(max_height);
    let scale = fit.min((min_long_edge / width.max(height)).max(1.0));
    (
        (width * scale)
            .round()
            .clamp(160.0_f64.min(max_width), max_width) as i32,
        (height * scale)
            .round()
            .clamp(160.0_f64.min(max_height), max_height) as i32,
    )
}

fn lua_string(value: &str) -> String {
    let mut literal = String::from("\"");
    for byte in value.bytes() {
        match byte {
            b' '..=b'~' if byte != b'"' && byte != b'\\' => literal.push(char::from(byte)),
            _ => write!(literal, "\\{byte:03}").unwrap(),
        }
    }
    literal.push('"');
    literal
}

fn dispatch(expression: &str) -> Result {
    let response = text(Command::new("hyprctl").args(["dispatch", expression]))?;
    if response != "ok" {
        return Err(response.into());
    }
    Ok(())
}

#[derive(Deserialize)]
struct Client {
    class: String,
    mapped: bool,
}

pub(super) fn run(args: &[String]) -> Result {
    if let [action, path, screen_name] = args
        && action == "file"
    {
        return open_file(path, screen_name);
    }
    let [kind, path, width, height, screen_name] = args else {
        return Err(
            "Use view file FILE MONITOR or view image|recording FILE WIDTH HEIGHT MONITOR".into(),
        );
    };
    preview(kind, path, (width.parse()?, height.parse()?), screen_name)
}

fn image_dimensions(path: &Path) -> Option<(u32, u32)> {
    let output = text(
        Command::new("magick")
            .args([
                "identify",
                "-ping",
                "-limit",
                "time",
                "5",
                "-format",
                "%w %h %[orientation]",
                "-[0]",
            ])
            .stdin(File::open(path).ok()?)
            .stderr(Stdio::null()),
    )
    .ok()?;
    let mut fields = output.split_ascii_whitespace();
    let width = fields.next()?.parse().ok()?;
    let height = fields.next()?.parse().ok()?;
    match fields.next() {
        Some("LeftTop" | "RightTop" | "RightBottom" | "LeftBottom") => Some((height, width)),
        _ => Some((width, height)),
    }
}

fn open_file(path: &str, screen_name: &str) -> Result {
    let file = Path::new(path);
    if file.is_absolute()
        && file.is_file()
        && let Ok(mime) = text(Command::new("xdg-mime").args(["query", "filetype", path]))
        && mime.starts_with("image/")
        && text(Command::new("xdg-mime").args(["query", "default", &mime]))
            .is_ok_and(|application| application == "imv.desktop")
    {
        return preview(
            "image",
            path,
            image_dimensions(file).unwrap_or_default(),
            screen_name,
        );
    }
    Command::new("xdg-open").arg(path).spawn()?;
    Ok(())
}

fn preview(kind: &str, path: &str, dimensions: (u32, u32), screen_name: &str) -> Result {
    let file = Path::new(path);
    if !file.is_absolute() || !file.is_file() {
        return Err("Media preview requires an existing file with an absolute path".into());
    }
    let monitors = capture::monitors()?;
    let screen = monitors
        .iter()
        .find(|monitor| monitor.name == screen_name)
        .or_else(|| capture::focused(&monitors).ok())
        .or_else(|| monitors.first())
        .map(|monitor| monitor.rect())
        .map_or((1920, 1080), |rect| (rect.w.max(1), rect.h.max(1)));
    let (width, height) = window_size(dimensions.0, dimensions.1, screen);
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
    let app_id = format!("media-preview-{width}x{height}-{nonce:x}");
    let path = format!("'{}'", path.replace('\'', "'\\''"));
    let command = match kind {
        "image" => format!("imv -i {app_id} -W {width} -H {height} {path}"),
        "recording" => format!("mpv --wayland-app-id={app_id} --loop {path}"),
        _ => return Err("Media preview type must be image or recording".into()),
    };
    dispatch(&format!(
        "hl.dsp.exec_cmd({}, {{ float = true, size = {{ {width}, {height} }}, center = true }})",
        lua_string(&command)
    ))?;

    let selector = format!("\"class:^{app_id}$\"");
    for _ in 0..25 {
        std::thread::sleep(Duration::from_millis(40));
        let clients: Vec<Client> =
            serde_json::from_slice(&bytes(Command::new("hyprctl").args(["-j", "clients"]))?)?;
        if clients
            .iter()
            .any(|client| client.mapped && client.class == app_id)
        {
            dispatch(&format!(
                "hl.dsp.window.resize({{ x = {width}, y = {height}, relative = false, window = {selector} }})"
            ))?;
            dispatch(&format!("hl.dsp.window.center({{ window = {selector} }})"))?;
            break;
        }
    }
    Ok(())
}
