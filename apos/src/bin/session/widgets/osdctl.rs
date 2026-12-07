use serde::Serialize;
use std::fs::{self, OpenOptions, TryLockError};
use std::io::{self, Read, Seek, Write};
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use apos::{find_kbd_backlight_device, quickshell_dir, run_cmd};

#[derive(Serialize)]
struct State {
    visible: bool,
    text: String,
    kind: String,
    timeout_ms: u64,
}

fn state_file() -> PathBuf {
    quickshell_dir().join("osd/state.json")
}

fn write_state_file(state: &State) {
    let path = state_file();
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    if let Ok(json_str) = serde_json::to_string(state) {
        let tmp_path = path.with_extension(format!("json.{}.tmp", std::process::id()));
        if fs::write(&tmp_path, json_str).is_ok() {
            let _ = fs::rename(&tmp_path, path);
        }
    }
}

fn write_state(text: &str, kind: &str, timeout_ms: u64) {
    let state = State {
        visible: true,
        text: text.to_string(),
        kind: kind.to_string(),
        timeout_ms,
    };
    write_state_file(&state);
}

fn clear_state() {
    let state = State {
        visible: false,
        text: "".to_string(),
        kind: "info".to_string(),
        timeout_ms: 1200,
    };
    write_state_file(&state);
}

fn brightness_value() -> String {
    let out = run_cmd("brightnessctl", &["-m"]).unwrap_or_default();
    let parts: Vec<&str> = out.split(',').collect();
    if parts.len() >= 4 {
        parts[3].trim().to_string()
    } else {
        "0%".to_string()
    }
}

fn set_brightness(direction: &str) {
    if direction == "up" {
        let _ = Command::new("brightnessctl")
            .args(["-e4", "-n2", "set", "5%+"])
            .output();
    } else {
        let _ = Command::new("brightnessctl")
            .args(["-e4", "-n2", "set", "5%-"])
            .output();
    }
    write_state(&format!("brightness {}", brightness_value()), "info", 1200);
}

fn kbd_brightness_value() -> String {
    let Some(dev) = find_kbd_backlight_device() else {
        return "0%".to_string();
    };
    let out = run_cmd("brightnessctl", &["-d", &dev, "-m"]).unwrap_or_default();
    let parts: Vec<&str> = out.split(',').collect();
    if parts.len() >= 4 {
        parts[3].trim().to_string()
    } else {
        "0%".to_string()
    }
}

fn set_kbd_brightness(direction: &str) {
    let Some(dev) = find_kbd_backlight_device() else {
        write_state("kbd brightness unavailable", "warn", 1200);
        return;
    };
    if direction == "up" {
        let _ = Command::new("brightnessctl")
            .args(["-d", &dev, "set", "1+"])
            .output();
    } else {
        let _ = Command::new("brightnessctl")
            .args(["-d", &dev, "set", "1-"])
            .output();
    }
    write_state(
        &format!("kbd brightness {}", kbd_brightness_value()),
        "info",
        1200,
    );
}

fn sink_volume() -> (i64, bool) {
    let out = run_cmd("wpctl", &["get-volume", "@DEFAULT_AUDIO_SINK@"]).unwrap_or_default();
    let muted = out.to_uppercase().contains("MUTED");
    let clean = out.replace(":", "");
    let parts: Vec<&str> = clean.split_whitespace().collect();
    let mut val = 0.0;
    if parts.len() >= 2
        && let Ok(parsed) = parts[1].parse::<f64>()
    {
        val = parsed;
    }
    (apos::pw_vol_to_ui((val * 100.0).round() as i64), muted)
}

fn source_volume() -> (i64, bool) {
    let out = run_cmd("wpctl", &["get-volume", "@DEFAULT_AUDIO_SOURCE@"]).unwrap_or_default();
    let muted = out.to_uppercase().contains("MUTED");
    let clean = out.replace(":", "");
    let parts: Vec<&str> = clean.split_whitespace().collect();
    let mut val = 0.0;
    if parts.len() >= 2
        && let Ok(parsed) = parts[1].parse::<f64>()
    {
        val = parsed;
    }
    ((val * 100.0).round() as i64, muted)
}

fn toggle_mute(microphone: bool) -> io::Result<()> {
    let (key, node, label) = if microphone {
        ("input", "@DEFAULT_AUDIO_SOURCE@", "mic")
    } else {
        ("output", "@DEFAULT_AUDIO_SINK@", "volume")
    };
    let directory = std::env::var_os("XDG_RUNTIME_DIR")
        .map(|runtime| PathBuf::from(runtime).join("apos"))
        .unwrap_or_else(apos::cache_dir);
    fs::create_dir_all(&directory)?;
    let mut state = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(directory.join(format!("mute-{key}")))?;
    match state.try_lock() {
        Ok(()) => {}
        Err(TryLockError::WouldBlock) => return Ok(()),
        Err(TryLockError::Error(error)) => return Err(error),
    }

    let mut previous = String::new();
    state.read_to_string(&mut previous)?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    if previous
        .trim()
        .parse::<u128>()
        .ok()
        .and_then(|last| now.checked_sub(last))
        .is_some_and(|elapsed| elapsed < 250)
    {
        return Ok(());
    }

    let output = Command::new("wpctl")
        .args(["set-mute", node, "toggle"])
        .output()?;
    if !output.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).trim().to_owned(),
        ));
    }
    state.set_len(0)?;
    state.rewind()?;
    writeln!(state, "{now}")?;

    let (percent, muted) = if microphone {
        source_volume()
    } else {
        sink_volume()
    };
    if muted {
        write_state(&format!("{label} muted"), "warn", 1200);
    } else {
        write_state(&format!("{label} {percent}%"), "info", 1200);
    }
    Ok(())
}

fn active_overdrive_state() -> Option<(String, String)> {
    let default_sink = run_cmd("pactl", &["get-default-sink"])?;
    let physical = default_sink
        .strip_prefix("apos.surround.")
        .unwrap_or(&default_sink);
    let meta = run_cmd("pw-metadata", &["-n", "apos-audio"])?;
    let active_key = format!("key:'active.{physical}'");
    for line in meta.lines() {
        if !line.contains(&active_key) {
            continue;
        }
        let marker = "value:'";
        let start = line.find(marker)? + marker.len();
        let rest = &line[start..];
        let end = rest.rfind("' type:'")?;
        let parsed: serde_json::Value = serde_json::from_str(&rest[..end]).ok()?;
        let tier = parsed["overdrive"].as_str().unwrap_or("off").to_string();
        return Some((physical.to_string(), tier));
    }
    None
}

fn set_overdrive(node: &str, tier: &str) {
    let key = format!("request-overdrive.{node}");
    let _ = Command::new("pw-metadata")
        .args(["-n", "apos-audio", "0", &key, tier, "Spa:String"])
        .output();
}

fn overdrive_bonus(tier: &str) -> i64 {
    match tier {
        "25" => 25,
        "50" => 50,
        _ => 0,
    }
}

fn set_volume(action: &str) {
    match action {
        "up" => {
            let (percent, _) = sink_volume();
            if percent >= 100
                && let Some((node, tier)) = active_overdrive_state()
            {
                let next = match tier.as_str() {
                    "off" => "25",
                    _ => "50",
                };
                if next != tier {
                    set_overdrive(&node, next);
                }
                write_state(
                    &format!("volume {}%", 100 + overdrive_bonus(next)),
                    "info",
                    1200,
                );
                return;
            }
            let has_apos = active_overdrive_state().is_some();
            let max_ui = if has_apos { 100 } else { 125 };
            let next_ui = (percent + 5).min(max_ui);
            let target_pw = format!("{}%", apos::ui_vol_to_pw(next_ui));
            let limit = if has_apos { "1" } else { "1.25" };
            let _ = Command::new("wpctl")
                .args([
                    "set-volume",
                    "-l",
                    limit,
                    "@DEFAULT_AUDIO_SINK@",
                    &target_pw,
                ])
                .output();
            let (new_percent, _) = sink_volume();
            let bonus = active_overdrive_state()
                .map(|(_, t)| overdrive_bonus(&t))
                .unwrap_or(0);
            write_state(&format!("volume {}%", new_percent + bonus), "info", 1200);
        }
        "down" => {
            let (percent, _) = sink_volume();
            if percent >= 100
                && let Some((node, tier)) = active_overdrive_state()
                && tier != "off"
            {
                let next = if tier == "50" { "25" } else { "off" };
                set_overdrive(&node, next);
                write_state(
                    &format!("volume {}%", 100 + overdrive_bonus(next)),
                    "info",
                    1200,
                );
                return;
            }
            let next_ui = (percent - 5).max(0);
            let target_pw = format!("{}%", apos::ui_vol_to_pw(next_ui));
            let _ = Command::new("wpctl")
                .args(["set-volume", "@DEFAULT_AUDIO_SINK@", &target_pw])
                .output();
            let (new_percent, _) = sink_volume();
            let bonus = active_overdrive_state()
                .map(|(_, t)| overdrive_bonus(&t))
                .unwrap_or(0);
            write_state(&format!("volume {}%", new_percent + bonus), "info", 1200);
        }
        "mute" | "mic-mute" => {
            if let Err(error) = toggle_mute(action == "mic-mute") {
                eprintln!("Mute toggle failed: {error}");
            }
        }
        "cycle-output" => {
            let helper = quickshell_dir().join("volume_popup/get_audio_status");
            if let Some(output) = run_cmd(&helper.to_string_lossy(), &["--cycle-output"]) {
                write_state(&format!("output: {output}"), "info", 1500);
            } else {
                write_state("could not switch audio output", "warn", 1500);
            }
        }
        _ => {}
    }
}

fn get_caps_state() -> bool {
    std::thread::sleep(std::time::Duration::from_millis(100));

    if let Ok(out) = Command::new("hyprctl").args(["devices", "-j"]).output() {
        let out_str = String::from_utf8_lossy(&out.stdout);
        if let Ok(devices) = serde_json::from_str::<serde_json::Value>(&out_str)
            && let Some(keyboards) = devices.get("keyboards").and_then(|v| v.as_array())
        {
            for kb in keyboards {
                if kb
                    .get("capsLock")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(false)
                {
                    return true;
                }
            }
        }
    }

    if let Ok(entries) = fs::read_dir("/sys/class/leds") {
        for entry in entries.flatten() {
            let path = entry.path();
            if let Some(name) = path.file_name().and_then(|n| n.to_str())
                && name.ends_with("::capslock")
                && let Ok(val) = fs::read_to_string(path.join("brightness"))
                && val.trim() != "0"
            {
                return true;
            }
        }
    }
    false
}

fn set_caps(state: &str) {
    let enabled = if state == "toggle" {
        get_caps_state()
    } else {
        state == "on"
    };
    write_state(
        &format!("caps {}", if enabled { "on" } else { "off" }),
        if enabled { "good" } else { "info" },
        1200,
    );
}

fn show_text(args: &[String]) {
    if args.is_empty() {
        return;
    }
    let mut text_parts = args.to_vec();
    let mut timeout = 1200;
    let mut kind = "info".to_string();

    if text_parts.len() >= 2
        && let Ok(parsed) = text_parts.last().unwrap().parse::<u64>()
    {
        timeout = parsed;
        text_parts.pop();
    }
    if text_parts.len() >= 2 {
        let last = text_parts.last().unwrap();
        if last == "info" || last == "good" || last == "warn" || last == "bad" {
            kind = last.to_string();
            text_parts.pop();
        }
    }
    write_state(&text_parts.join(" "), &kind, timeout);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 {
        return;
    }
    let command = &args[1];
    match command.as_str() {
        "brightness" if args.len() >= 3 => {
            set_brightness(&args[2]);
        }
        "kbdbrightness" if args.len() >= 3 => {
            set_kbd_brightness(&args[2]);
        }
        "volume" if args.len() >= 3 => {
            set_volume(&args[2]);
        }
        "caps" if args.len() >= 3 => {
            set_caps(&args[2]);
        }
        "show" => {
            show_text(&args[2..]);
        }
        "clear" => {
            clear_state();
        }
        _ => {}
    }
}
