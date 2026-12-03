use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::io;
use std::path::PathBuf;
use std::process::Command;
use wabi::{parse_percent, print_json};

const CURRENT_PLAYER_FILE: &str = "/tmp/quickshell_current_media_player";

fn current_player_path() -> PathBuf {
    PathBuf::from(CURRENT_PLAYER_FILE)
}

fn load_current_player() -> Option<String> {
    fs::read_to_string(current_player_path())
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

#[allow(dead_code)]
fn save_current_player(name: &str) {
    let _ = fs::write(current_player_path(), name);
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct SinkInfo {
    index: serde_json::Value,
    target: String,
    name: String,
    description: String,
    volume: i64,
    muted: bool,
    available: bool,
    active: bool,
    is_bluetooth: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    route: Option<String>,
    sample_rate: String,
    icon: String,
}

#[derive(Default, Clone, Debug)]
struct NodeDspMeta {
    route: Option<String>,
    shared: bool,
}

#[derive(Default, Clone, Debug)]
struct DotyAudioMeta {
    jack_route: Option<String>,
    nodes: HashMap<String, NodeDspMeta>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct SourceInfo {
    index: serde_json::Value,
    name: String,
    description: String,
    volume: i64,
    muted: bool,
    active: bool,
    is_bluetooth: bool,
    icon: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct AppInfo {
    index: serde_json::Value,
    name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    site: Option<String>,
    volume: i64,
    muted: bool,
}

fn app_info(stream: &serde_json::Value) -> Option<AppInfo> {
    let properties = &stream["properties"];
    if is_internal_filter_node(stream) || properties["media.name"] == "pulsesink probe" {
        return None;
    }

    let property = |key: &str| {
        properties[key]
            .as_str()
            .map(str::trim)
            .filter(|value| !value.is_empty())
    };
    let app = property("application.name");
    let media = property("media.name");
    let browser = matches!(
        property("application.process.binary"),
        Some(
            "zen"
                | "zen-bin"
                | "firefox"
                | "firefox-bin"
                | "chromium"
                | "chrome"
                | "vivaldi"
                | "brave"
        )
    );
    let (site, label) = if browser {
        let title = media.unwrap_or_default();
        let service = title.rsplit_once(" | ").map_or(title, |(_, site)| site);
        if service.eq_ignore_ascii_case("YouTube Music") {
            (Some("youtube_music"), Some("YouTube Music"))
        } else if service.eq_ignore_ascii_case("YouTube") || title.ends_with(" - YouTube") {
            (Some("youtube"), Some("YouTube"))
        } else if service.eq_ignore_ascii_case("Reddit")
            || title.ends_with(" - Reddit")
            || title.rsplit_once(" : r/").is_some_and(|(_, subreddit)| {
                !subreddit.is_empty()
                    && subreddit
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
            })
        {
            (Some("reddit"), Some("Reddit"))
        } else {
            (None, None)
        }
    } else {
        (None, None)
    };
    let name = label.or(app).or(media).unwrap_or("Audio Stream");
    let title = media.filter(|value| {
        browser && !value.eq_ignore_ascii_case(name) && !value.eq_ignore_ascii_case("AudioStream")
    });

    Some(AppInfo {
        index: stream["index"].clone(),
        name: name.to_string(),
        title: title.map(str::to_string),
        site: site.map(str::to_string),
        volume: parse_volume(&stream["volume"]),
        muted: stream["mute"].as_bool().unwrap_or(false),
    })
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct Diagnostics {
    pipewire_version: String,
    sample_rate: String,
    output_desc: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct MediaInfo {
    player: String,
    title: String,
    artist: String,
    art_url: String,
    status: String,
    position: f64,
    length: f64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct MediaSource {
    name: String,
    status: String,
    title: String,
    artist: String,
}

#[derive(Serialize, Deserialize, Debug)]
struct AudioResult {
    default_sink: Option<SinkInfo>,
    default_source: Option<SourceInfo>,
    sinks: Vec<SinkInfo>,
    sources: Vec<SourceInfo>,
    apps: Vec<AppInfo>,
    diagnostics: Diagnostics,
    media: Option<MediaInfo>,
    media_sources: Vec<MediaSource>,
    current_media_source: Option<String>,
}

fn pactl_cmd() -> Command {
    if let Ok(output) = Command::new("pactl").arg("--version").output()
        && output.status.success()
    {
        return Command::new("pactl");
    }
    if std::path::Path::new("/run/current-system/sw/bin/pactl").exists() {
        return Command::new("/run/current-system/sw/bin/pactl");
    }
    Command::new("pactl")
}

fn get_pactl_json(category: &str) -> serde_json::Value {
    let Ok(output) = pactl_cmd().args(["-f", "json", "list", category]).output() else {
        return serde_json::Value::Array(Vec::new());
    };

    if !output.status.success() {
        return serde_json::Value::Array(Vec::new());
    }

    let out_str = String::from_utf8_lossy(&output.stdout);
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(&out_str) {
        if val.is_array() {
            return val;
        } else if val.is_object() {
            return serde_json::Value::Array(vec![val]);
        }
    }
    serde_json::Value::Array(Vec::new())
}

fn parse_volume(vol_obj: &serde_json::Value) -> i64 {
    if let Some(obj) = vol_obj.as_object() {
        for (_chan, val_dict) in obj {
            if let Some(val_str) = val_dict.get("value_percent").and_then(|v| v.as_str())
                && let Some(vol) = parse_percent(val_str)
            {
                return vol;
            }
        }
    }
    0
}

fn audio_command(program: &str, args: &[&str], timeout: &str) -> io::Result<String> {
    let output = Command::new("timeout")
        .env("LC_ALL", "C")
        .arg(timeout)
        .arg(program)
        .args(args)
        .output()?;
    if output.status.success() {
        return Ok(String::from_utf8_lossy(&output.stdout).trim().to_owned());
    }
    let error = String::from_utf8_lossy(&output.stderr);
    if error.trim().is_empty() {
        Err(io::Error::other(format!(
            "{program} did not complete the audio action."
        )))
    } else {
        Err(io::Error::other(error.trim().to_owned()))
    }
}

fn sink_available(sink: &serde_json::Value) -> bool {
    sink["ports"].as_array().is_none_or(|ports| {
        ports.is_empty()
            || ports
                .iter()
                .any(|port| port["availability"] != "not available")
    })
}

fn surround_target(node: &serde_json::Value) -> Option<&str> {
    node["properties"]["doty.surround.target"].as_str()
}

fn is_internal_filter_node(node: &serde_json::Value) -> bool {
    if surround_target(node).is_some() {
        return true;
    }
    let name = node["name"]
        .as_str()
        .or_else(|| node["properties"]["node.name"].as_str())
        .unwrap_or("");
    let media_name = node["properties"]["media.name"].as_str().unwrap_or("");
    name.starts_with("doty.")
        || name.starts_with("effect_")
        || media_name == "Dynamic Loudness EQ output"
        || media_name == "Surround playback output"
        || media_name == "Echo Cancellation Playback"
        || node["properties"]["filter.smart"]
            .as_str()
            .is_some_and(|v| v == "true")
}

fn physical_output<'a>(sinks: &'a [serde_json::Value], name: &'a str) -> &'a str {
    sinks
        .iter()
        .find(|sink| sink["name"] == name)
        .and_then(surround_target)
        .unwrap_or(name)
}

fn extract_quoted_field(line: &str, field: &str) -> Option<String> {
    let prefix = format!("{field}:'");
    let start = line.find(&prefix)? + prefix.len();
    let rest = &line[start..];
    let mut out = String::new();
    let mut chars = rest.chars();
    while let Some(ch) = chars.next() {
        match ch {
            '\'' => return Some(out),
            '\\' => out.push(chars.next()?),
            _ => out.push(ch),
        }
    }
    None
}

fn parse_doty_metadata(raw: &str) -> DotyAudioMeta {
    let mut meta = DotyAudioMeta::default();
    for line in raw.lines() {
        let Some(key) = extract_quoted_field(line, "key") else {
            continue;
        };
        let Some(value) = extract_quoted_field(line, "value") else {
            continue;
        };
        if key == "jack-route" {
            if value == "aux" || value == "speaker" {
                meta.jack_route = Some(value);
            }
        } else if let Some(node_name) = key.strip_prefix("active.")
            && let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&value)
        {
            meta.nodes.insert(
                node_name.to_string(),
                NodeDspMeta {
                    route: parsed["route"].as_str().map(str::to_owned),
                    shared: parsed["shared"].as_bool().unwrap_or(false),
                },
            );
        }
    }
    meta
}

fn query_doty_metadata() -> DotyAudioMeta {
    audio_command("pw-metadata", &["-n", "doty-audio"], "2s")
        .map(|raw| parse_doty_metadata(&raw))
        .unwrap_or_default()
}

fn is_onboard_cmedia(sink: &serde_json::Value, meta: &DotyAudioMeta) -> bool {
    let name = sink["name"].as_str().unwrap_or("");
    if meta.nodes.get(name).is_some_and(|n| n.shared) {
        return true;
    }
    let props = &sink["properties"];
    let vid = props["device.vendor.id"].as_str().unwrap_or("");
    let pid = props["device.product.id"].as_str().unwrap_or("");
    (vid.eq_ignore_ascii_case("0x0b05") && pid.eq_ignore_ascii_case("0x6205"))
        || name.contains("C-Media_R__Audio")
}

fn build_sink_entries(
    s: &serde_json::Value,
    default_sink_name: &str,
    meta: &DotyAudioMeta,
) -> Vec<SinkInfo> {
    let vol = wabi::pw_vol_to_ui(parse_volume(
        s.get("volume").unwrap_or(&serde_json::Value::Null),
    ));
    let props = s.get("properties").and_then(|p| p.as_object());
    let device_bus = props
        .and_then(|p| p.get("device.bus"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let is_bt = device_bus == "bluetooth";

    let sample_spec = s
        .get("sample_specification")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let mut sample_rate = "48kHz".to_string();
    if let Some(hz_pos) = sample_spec.find("Hz") {
        let prefix = &sample_spec[..hz_pos];
        let digits: String = prefix
            .chars()
            .rev()
            .take_while(|c| c.is_ascii_digit())
            .collect();
        let digits: String = digits.chars().rev().collect();
        if let Ok(hz) = digits.parse::<i64>() {
            sample_rate = format!("{}kHz", hz / 1000);
        }
    }

    let index = s.get("index").cloned().unwrap_or(serde_json::Value::Null);
    let name = s
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let description = s
        .get("description")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let muted = s.get("mute").and_then(|v| v.as_bool()).unwrap_or(false);
    let available = sink_available(s);
    let is_default = name == default_sink_name;

    if is_onboard_cmedia(s, meta) {
        let active_route = meta
            .nodes
            .get(&name)
            .and_then(|n| n.route.as_deref())
            .unwrap_or("speaker");
        let aux_attached = meta.jack_route.as_deref() == Some("aux");

        let make_entry = |route_id: &str, label: &str, icon: &str| SinkInfo {
            index: index.clone(),
            target: format!("{name}::{route_id}"),
            name: name.clone(),
            description: label.to_string(),
            volume: vol,
            muted,
            available,
            active: is_default && active_route == route_id,
            is_bluetooth: false,
            route: Some(route_id.to_string()),
            sample_rate: sample_rate.clone(),
            icon: icon.to_string(),
        };

        return if aux_attached {
            vec![
                make_entry("speaker", "System Speakers", "audio-speakers"),
                make_entry("aux", "Headphones (3.5mm)", "audio-headphones"),
            ]
        } else if active_route == "aux" {
            vec![make_entry("aux", "Headphones (3.5mm)", "audio-headphones")]
        } else {
            vec![make_entry("speaker", "System Speakers", "audio-speakers")]
        };
    }

    let active_port = s
        .get("active_port")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_lowercase();
    let is_usb = device_bus == "usb" || name.starts_with("alsa_output.usb-");
    let icon = if is_bt {
        "audio-headphones-bluetooth"
    } else if active_port.contains("headphone") || is_usb {
        "audio-headphones"
    } else {
        "audio-speakers"
    };

    vec![SinkInfo {
        index,
        target: name.clone(),
        name,
        description,
        volume: vol,
        muted,
        available,
        active: is_default,
        is_bluetooth: is_bt,
        route: None,
        sample_rate,
        icon: icon.to_string(),
    }]
}

fn select_output(requested: Option<&str>) -> io::Result<String> {
    let directory = wabi::cache_dir();
    fs::create_dir_all(&directory)?;
    let lock = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(directory.join("audio-output.lock"))?;
    lock.try_lock()
        .map_err(|_| io::Error::other("An audio output switch is already in progress."))?;

    let current = audio_command("pactl", &["get-default-sink"], "3s")?;
    let raw = audio_command("pactl", &["-f", "json", "list", "sinks"], "3s")?;
    let devices: Vec<serde_json::Value> = serde_json::from_str(&raw)?;
    let current = physical_output(&devices, &current);
    let meta = query_doty_metadata();
    let available = devices
        .iter()
        .filter(|sink| !is_internal_filter_node(sink))
        .filter(|sink| sink_available(sink))
        .flat_map(|sink| build_sink_entries(sink, current, &meta))
        .collect::<Vec<_>>();
    let selected = if let Some(req) = requested {
        available
            .iter()
            .find(|entry| entry.target == req || (entry.name == req && entry.active))
            .or_else(|| available.iter().find(|entry| entry.name == req))
    } else if available.is_empty() {
        None
    } else {
        let next = available
            .iter()
            .position(|entry| entry.active)
            .map_or(0, |index| (index + 1) % available.len());
        available.get(next)
    }
    .ok_or_else(|| io::Error::other("No available audio output."))?;

    if let Some(route) = selected.route.as_deref() {
        let key = format!("request-route.{}", selected.name);
        audio_command(
            "pw-metadata",
            &["-n", "doty-audio", "0", &key, route, "Spa:String"],
            "2s",
        )?;
    }

    if selected.name == current {
        return Ok(selected.description.clone());
    }

    let old_indices = devices
        .iter()
        .filter(|sink| sink["name"] == current || surround_target(sink) == Some(current))
        .filter_map(|sink| sink["index"].as_u64())
        .collect::<Vec<_>>();
    let raw = audio_command("pactl", &["-f", "json", "list", "sink-inputs"], "3s")?;
    let streams: Vec<serde_json::Value> = serde_json::from_str(&raw)?;
    audio_command("pactl", &["set-default-sink", &selected.name], "3s")?;
    let mut move_error = None;
    for stream in streams {
        let app = stream["properties"]["application.name"].as_str();
        if !is_internal_filter_node(&stream)
            && stream["sink"]
                .as_u64()
                .is_some_and(|index| old_indices.contains(&index))
            && app.is_some_and(|name| !name.is_empty() && name != "EasyEffects")
            && let Some(index) = stream["index"].as_u64()
            && let Err(error) = audio_command(
                "pactl",
                &["move-sink-input", &index.to_string(), &selected.name],
                "3s",
            )
        {
            move_error.get_or_insert(error);
        }
    }
    if let Some(error) = move_error {
        return Err(io::Error::other(format!(
            "Output changed. Could not move a stream: {error}"
        )));
    }
    Ok(selected.description.clone())
}

fn build_source_entry(s: &serde_json::Value, default_source_name: &str) -> Option<SourceInfo> {
    let name = s.get("name").and_then(|v| v.as_str()).unwrap_or("");
    if name.is_empty()
        || s.get("monitor_of_sink").is_some()
        || name.contains(".monitor")
        || is_internal_filter_node(s)
    {
        return None;
    }

    let props = &s["properties"];
    let device_api = props["device.api"].as_str().unwrap_or("");
    let vendor_id = props["device.vendor.id"].as_str().unwrap_or("");
    let product_id = props["device.product.id"].as_str().unwrap_or("");
    let is_bt = name.contains("bluez") || device_api == "bluez5";
    let is_onboard = (vendor_id.eq_ignore_ascii_case("0x0b05")
        && product_id.eq_ignore_ascii_case("0x6205"))
        || name.contains("ASUSTeK_COMPUTER_INC._C-Media_R__Audio");

    let raw_desc = s.get("description").and_then(|v| v.as_str()).unwrap_or("");
    let description = if is_onboard {
        "System Microphone".to_string()
    } else if raw_desc.is_empty() {
        name.to_string()
    } else {
        raw_desc.to_string()
    };

    let vol = parse_volume(s.get("volume").unwrap_or(&serde_json::Value::Null));
    let index = s.get("index").cloned().unwrap_or(serde_json::Value::Null);
    let muted = s.get("mute").and_then(|v| v.as_bool()).unwrap_or(false);
    let icon = if is_bt {
        "audio-input-microphone-bluetooth"
    } else {
        "audio-input-microphone"
    };

    Some(SourceInfo {
        index,
        name: name.to_string(),
        description,
        volume: vol,
        muted,
        active: name == default_source_name,
        is_bluetooth: is_bt,
        icon: icon.to_string(),
    })
}

fn select_input(requested: &str) -> io::Result<String> {
    let raw = audio_command("pactl", &["-f", "json", "list", "sources"], "3s")?;
    let devices: Vec<serde_json::Value> = serde_json::from_str(&raw)?;
    let selected = devices
        .iter()
        .filter_map(|src| build_source_entry(src, ""))
        .find(|entry| entry.name == requested)
        .ok_or_else(|| io::Error::other("No matching audio input."))?;

    audio_command("pactl", &["set-default-source", &selected.name], "3s")?;

    let raw_streams = audio_command("pactl", &["-f", "json", "list", "source-outputs"], "3s")?;
    let streams: Vec<serde_json::Value> = serde_json::from_str(&raw_streams)?;
    for stream in streams {
        let app = stream["properties"]["application.name"].as_str();
        if app.is_some_and(|name| !name.is_empty() && name != "EasyEffects")
            && let Some(index) = stream["index"].as_u64()
        {
            let _ = audio_command(
                "pactl",
                &["move-source-output", &index.to_string(), &selected.name],
                "3s",
            );
        }
    }

    Ok(selected.description)
}

fn restart_audio() -> io::Result<()> {
    audio_command(
        "systemctl",
        &[
            "--user",
            "restart",
            "pipewire.service",
            "pipewire-pulse.service",
            "wireplumber.service",
        ],
        "25s",
    )?;
    audio_command("wpctl", &["status"], "5s").map(|_| ())
}

fn main() {
    let args = std::env::args().collect::<Vec<_>>();
    let action = match args.as_slice() {
        [_, option] if option == "--cycle-output" => {
            Some(select_output(None).map(|description| println!("{description}")))
        }
        [_, option, name] if option == "--set-output" => {
            Some(select_output(Some(name)).map(|_| ()))
        }
        [_, option, name] if option == "--set-input" => Some(select_input(name).map(|_| ())),
        [_, option] if option == "--restart" => Some(restart_audio()),
        _ => None,
    };
    if let Some(result) = action {
        if let Err(error) = result {
            eprintln!("{error}");
            std::process::exit(1);
        }
        return;
    }

    let mut default_sink_name = String::new();
    let mut default_source_name = String::new();
    let mut pipewire_version = "Running".to_string();

    if let Ok(output) = pactl_cmd().arg("info").output()
        && output.status.success()
    {
        let out_str = String::from_utf8_lossy(&output.stdout);
        for line in out_str.lines() {
            if let Some(suffix) = line.strip_prefix("Default Sink:") {
                default_sink_name = suffix.trim().to_string();
            } else if let Some(suffix) = line.strip_prefix("Default Source:") {
                default_source_name = suffix.trim().to_string();
            } else if let Some(suffix) = line.strip_prefix("Server Name:") {
                let server_name = suffix.trim();
                if let Some(ver) = server_name.find('(').and_then(|start| {
                    server_name.find(')').and_then(|end| {
                        if end > start {
                            Some(server_name[start + 1..end].to_string())
                        } else {
                            None
                        }
                    })
                }) {
                    pipewire_version = ver;
                }
            }
        }
    }

    // Process Sinks
    let sinks_raw = get_pactl_json("sinks");
    let doty_meta = query_doty_metadata();
    let mut sinks = Vec::new();
    let mut default_sink = None;

    if let Some(sinks_arr) = sinks_raw.as_array() {
        let default_sink_name = physical_output(sinks_arr, &default_sink_name);
        for s in sinks_arr {
            if is_internal_filter_node(s) {
                continue;
            }
            for sink_info in build_sink_entries(s, default_sink_name, &doty_meta) {
                if sink_info.active {
                    default_sink = Some(sink_info.clone());
                }
                sinks.push(sink_info);
            }
        }
    }

    // Process Sources
    let sources_raw = get_pactl_json("sources");
    let mut sources = Vec::new();
    let mut default_source = None;

    if let Some(sources_arr) = sources_raw.as_array() {
        for s in sources_arr {
            if let Some(source_info) = build_source_entry(s, &default_source_name) {
                if source_info.active {
                    default_source = Some(source_info.clone());
                }
                sources.push(source_info);
            }
        }
    }

    // Process Apps
    let apps_raw = get_pactl_json("sink-inputs");
    let apps = apps_raw
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(app_info)
        .collect();

    // Fallbacks
    if default_sink.is_none() && !sinks.is_empty() {
        default_sink = Some(sinks[0].clone());
    }
    if default_source.is_none() && !sources.is_empty() {
        default_source = Some(sources[0].clone());
    }

    let diag_sr = default_sink
        .as_ref()
        .map(|s| s.sample_rate.clone())
        .unwrap_or_else(|| "48kHz".to_string());
    let mut diag_desc = default_sink
        .as_ref()
        .map(|s| s.description.clone())
        .unwrap_or_else(|| "Unknown".to_string());
    diag_desc = diag_desc.replace("Analog Stereo", "").trim().to_string();

    let media_sources = get_all_media_sources();
    let current_player = resolve_current_player(&media_sources);
    let media = get_media_info_for(current_player.as_deref());

    let result = AudioResult {
        default_sink,
        default_source,
        sinks,
        sources,
        apps,
        diagnostics: Diagnostics {
            pipewire_version,
            sample_rate: diag_sr,
            output_desc: diag_desc,
        },
        media,
        media_sources,
        current_media_source: current_player,
    };

    print_json(&result);
}

fn get_all_media_sources() -> Vec<MediaSource> {
    let Ok(players_out) = Command::new("playerctl").arg("-l").output() else {
        return Vec::new();
    };
    if !players_out.status.success() {
        return Vec::new();
    }

    let players_str = String::from_utf8_lossy(&players_out.stdout);
    let mut sources: Vec<MediaSource> = Vec::new();

    for line in players_str.lines() {
        let player = line.trim();
        if player.is_empty() {
            continue;
        }
        let status = Command::new("playerctl")
            .args(["--player", player, "status"])
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
            .unwrap_or_else(|| "Stopped".to_string());

        let title = playerctl_metadata(player, "{{title}}").unwrap_or_default();
        let artist = playerctl_metadata(player, "{{artist}}").unwrap_or_default();

        sources.push(MediaSource {
            name: player.to_string(),
            status,
            title,
            artist,
        });
    }

    sources
}

fn resolve_current_player(sources: &[MediaSource]) -> Option<String> {
    if sources.is_empty() {
        return None;
    }

    let stored = load_current_player();

    // Prefer the stored player if it still exists in the source list
    if let Some(ref name) = stored
        && sources.iter().any(|s| &s.name == name)
    {
        return Some(name.clone());
    }

    // Fall back to the first "Playing" player
    if let Some(playing) = sources.iter().find(|s| s.status == "Playing") {
        return Some(playing.name.clone());
    }

    // Then the first "Paused" player
    if let Some(paused) = sources.iter().find(|s| s.status == "Paused") {
        return Some(paused.name.clone());
    }

    // Then just the first one available
    Some(sources[0].name.clone())
}

fn get_media_info_for(player: Option<&str>) -> Option<MediaInfo> {
    let target_player = player?;

    let status_out = Command::new("playerctl")
        .args(["--player", target_player, "status"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_else(|| "Stopped".to_string());

    let player_name = playerctl_metadata(target_player, "{{playerName}}")
        .unwrap_or_else(|| target_player.to_string());
    let title = playerctl_metadata(target_player, "{{title}}").unwrap_or_default();
    let artist = playerctl_metadata(target_player, "{{artist}}").unwrap_or_default();
    let art_url = playerctl_metadata(target_player, "{{mpris:artUrl}}").unwrap_or_default();

    Some(MediaInfo {
        player: player_name,
        title,
        artist,
        art_url,
        status: status_out,
        position: playerctl_position(target_player),
        length: playerctl_length(target_player),
    })
}

fn playerctl_metadata(player: &str, format: &str) -> Option<String> {
    let output = Command::new("playerctl")
        .args(["--player", player, "metadata", "--format", format])
        .output()
        .ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).trim().to_string())
}

fn playerctl_position(player: &str) -> f64 {
    Command::new("playerctl")
        .args(["--player", player, "position"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| {
            String::from_utf8_lossy(&o.stdout)
                .trim()
                .parse::<f64>()
                .ok()
        })
        .unwrap_or(0.0)
}

fn playerctl_length(player: &str) -> f64 {
    Command::new("playerctl")
        .args([
            "--player",
            player,
            "metadata",
            "--format",
            "{{mpris:length}}",
        ])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| {
            String::from_utf8_lossy(&o.stdout)
                .trim()
                .parse::<f64>()
                .ok()
        })
        .map(|l| l / 1_000_000.0)
        .unwrap_or(0.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn expands_onboard_sink_into_speakers_and_headphones_when_aux_attached() {
        let sink = json!({
            "index": 42,
            "name": "alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
            "description": "C-Media(R) Audio Analog Stereo",
            "mute": false,
            "volume": {"front-left": {"value_percent": "65%"}},
            "sample_specification": "s24le 2ch 48000Hz",
            "properties": {
                "device.bus": "usb",
                "device.vendor.id": "0x0b05",
                "device.product.id": "0x6205"
            },
            "ports": []
        });
        let raw_meta = concat!(
            "Found \"doty-audio\" metadata 35\n",
            "update: id:0 key:'jack-route' value:'aux' type:'Spa:String'\n",
            "update: id:0 key:'active.alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo' ",
            "value:'{\"route\":\"aux\",\"profile\":\"dynamic\",\"shared\":true}' type:'Spa:String:JSON'\n",
        );
        let meta = parse_doty_metadata(raw_meta);
        let entries = build_sink_entries(
            &sink,
            "alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
            &meta,
        );
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].description, "System Speakers");
        assert_eq!(entries[0].route.as_deref(), Some("speaker"));
        assert!(!entries[0].active);
        assert_eq!(entries[1].description, "Headphones (3.5mm)");
        assert_eq!(entries[1].route.as_deref(), Some("aux"));
        assert!(entries[1].active);
    }

    #[test]
    fn shows_single_speakers_entry_when_aux_unplugged() {
        let sink = json!({
            "index": 42,
            "name": "alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
            "description": "C-Media(R) Audio Analog Stereo",
            "mute": false,
            "volume": {"front-left": {"value_percent": "65%"}},
            "sample_specification": "s24le 2ch 48000Hz",
            "properties": {
                "device.vendor.id": "0x0b05",
                "device.product.id": "0x6205"
            },
            "ports": []
        });
        let raw_meta = concat!(
            "update: id:0 key:'jack-route' value:'speaker' type:'Spa:String'\n",
            "update: id:0 key:'active.alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo' ",
            "value:'{\"route\":\"speaker\",\"profile\":\"dynamic\",\"shared\":true}' type:'Spa:String:JSON'\n",
        );
        let meta = parse_doty_metadata(raw_meta);
        let entries = build_sink_entries(
            &sink,
            "alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
            &meta,
        );
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].description, "System Speakers");
        assert!(entries[0].active);
    }

    #[test]
    fn formats_onboard_and_bluetooth_sources() {
        let onboard = json!({
            "index": 68,
            "name": "alsa_input.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
            "description": "C-Media(R) Audio Analog Stereo",
            "mute": false,
            "volume": {"front-left": {"value_percent": "100%"}},
            "properties": {
                "device.vendor.id": "0x0b05",
                "device.product.id": "0x6205"
            }
        });
        let entry = build_source_entry(
            &onboard,
            "alsa_input.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo",
        )
        .unwrap();
        assert_eq!(entry.description, "System Microphone");
        assert!(entry.active);
        assert_eq!(entry.icon, "audio-input-microphone");

        let bt = json!({
            "index": 90,
            "name": "bluez_input.AA_BB_CC_DD_EE_FF.0",
            "description": "Sony WH-1000XM5",
            "mute": false,
            "volume": {"mono": {"value_percent": "80%"}},
            "properties": {
                "device.api": "bluez5"
            }
        });
        let bt_entry = build_source_entry(&bt, "other").unwrap();
        assert_eq!(bt_entry.description, "Sony WH-1000XM5");
        assert!(!bt_entry.active);
        assert!(bt_entry.is_bluetooth);
        assert_eq!(bt_entry.icon, "audio-input-microphone-bluetooth");
    }

    #[test]
    fn distinguishes_browser_streams_without_changing_their_slider_ids() {
        for (index, title, name, site, tab_title) in [
            (
                1,
                "Example thread : r/Gentoo",
                "Reddit",
                Some("reddit"),
                Some("Example thread : r/Gentoo"),
            ),
            (
                2,
                "YouTube Music",
                "YouTube Music",
                Some("youtube_music"),
                None,
            ),
            (
                3,
                "Example clip - YouTube",
                "YouTube",
                Some("youtube"),
                Some("Example clip - YouTube"),
            ),
            (
                4,
                "Example podcast",
                "Twilight",
                None,
                Some("Example podcast"),
            ),
        ] {
            let stream = json!({
                "index": index,
                "properties": {
                    "application.name": "Twilight",
                    "application.process.binary": "zen",
                    "media.name": title,
                },
            });
            let app = app_info(&stream).unwrap();
            assert_eq!(app.index, index);
            assert_eq!(app.name, name);
            assert_eq!(app.site.as_deref(), site);
            assert_eq!(app.title.as_deref(), tab_title);
        }
    }

    #[test]
    fn filters_internal_filter_playback_streams() {
        let loud_playback = json!({
            "index": 868,
            "properties": {
                "node.name": "doty.loudness.alsa_output.test.playback",
                "media.name": "Dynamic Loudness EQ output"
            }
        });
        assert!(is_internal_filter_node(&loud_playback));

        let firefox = json!({
            "index": 449,
            "properties": {
                "application.name": "Twilight",
                "node.name": "Twilight"
            }
        });
        assert!(!is_internal_filter_node(&firefox));
    }
}
