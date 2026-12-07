use serde::Serialize;
use serde_json::Value;
use std::path::PathBuf;
use wabi::notif_store::{NotifRecord, format_age, load_and_prune, now_secs};
use wabi::{print_json, run_cmd};

#[derive(Serialize, Clone)]
struct NotifAction {
    id: String,
    label: String,
    kind: String,
}

#[derive(Serialize)]
struct NotifItem {
    id: i64,
    key: String,
    app_name: String,
    source: String,
    summary: String,
    body: String,
    urgency: String,
    app_icon: String,
    glyph: String,
    age_text: String,
    ts: f64,
    closed_ts: f64,
    sticky: bool,
    actions: Vec<NotifAction>,
}

#[derive(Serialize)]
struct NotifStatus {
    active: Vec<NotifItem>,
    history: Vec<NotifItem>,
    bt_enabled: bool,
    wifi_enabled: bool,
    audio_muted: bool,
    uptime: String,
}

fn state_dir() -> PathBuf {
    let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
    PathBuf::from(home).join(".local/state/doty/notifications")
}

fn webapp_display(raw: &str) -> Option<(&'static str, &'static str)> {
    let lower = raw.trim().to_ascii_lowercase();
    let host = lower
        .strip_prefix("chrome-")
        .and_then(|rest| rest.split('_').next())
        .unwrap_or(&lower);
    match host {
        "web.whatsapp.com" | "whatsapp.com" | "com.whatsapp" | "whatsapp" => {
            Some(("WhatsApp", "wabi-webapp-whatsapp"))
        }
        "gemini.google.com" | "gemini" => Some(("Gemini", "wabi-webapp-gemini")),
        "chatgpt.com" | "chat.openai.com" | "chatgpt" => Some(("ChatGPT", "wabi-webapp-chatgpt")),
        "music.youtube.com" | "youtube-music" => {
            Some(("YouTube Music", "wabi-webapp-youtube-music"))
        }
        "x.com" | "twitter.com" => Some(("X", "wabi-webapp-x")),
        _ => None,
    }
}

fn record_to_item(rec: &NotifRecord, now: f64) -> NotifItem {
    let mut actions = Vec::new();
    if let Some(raw_exec) = rec.extra.get("execActions").and_then(|v| v.as_str())
        && let Ok(Value::Array(arr)) = serde_json::from_str::<Value>(raw_exec)
    {
        for (idx, item) in arr.iter().enumerate() {
            if let Some(label) = item.get("label").and_then(|v| v.as_str()) {
                actions.push(NotifAction {
                    id: format!("exec:{}", idx),
                    label: label.to_string(),
                    kind: "exec".to_string(),
                });
            }
        }
    }
    if let Some(raw_acts) = rec.extra.get("actionsJson").and_then(|v| v.as_str())
        && let Ok(Value::Array(arr)) = serde_json::from_str::<Value>(raw_acts)
    {
        for item in arr {
            if let (Some(id), Some(label)) = (
                item.get("id").and_then(|v| v.as_str()),
                item.get("text").and_then(|v| v.as_str()),
            ) {
                actions.push(NotifAction {
                    id: id.to_string(),
                    label: label.to_string(),
                    kind: "action".to_string(),
                });
            }
        }
    }

    let urgency = if let Some(s) = rec.urgency.as_str() {
        s.to_lowercase()
    } else {
        match rec.urgency.as_i64().unwrap_or(1) {
            0 => "low".to_string(),
            2 => "critical".to_string(),
            _ => "normal".to_string(),
        }
    };

    let app_name = if rec.app.is_empty() {
        "System".to_string()
    } else {
        rec.app.clone()
    };
    let raw_source = if rec.source.is_empty() {
        app_name.clone()
    } else {
        rec.source.clone()
    };
    let webapp = webapp_display(&raw_source).or_else(|| {
        if raw_source == "X" && rec.app.eq_ignore_ascii_case("helium") {
            Some(("X", "wabi-webapp-x"))
        } else {
            None
        }
    });
    let source = webapp.map_or(raw_source, |(name, _)| name.to_string());
    let image_exists = !rec.image.is_empty()
        && (!rec.image.starts_with('/') || std::path::Path::new(&rec.image).exists());
    let app_icon = if !rec.app_icon.is_empty() {
        rec.app_icon.clone()
    } else if image_exists {
        rec.image.clone()
    } else {
        webapp.map_or_else(String::new, |(_, icon)| icon.to_string())
    };
    let display_ts = if rec.restored_ts > rec.ts {
        rec.restored_ts
    } else if rec.ts > 0.0 {
        rec.ts
    } else {
        rec.closed_ts
    };

    NotifItem {
        id: rec.original_id,
        key: rec.key.clone(),
        app_name,
        source,
        summary: rec.summary.clone(),
        body: rec.body.clone(),
        urgency,
        app_icon,
        glyph: rec.glyph.clone(),
        age_text: format_age(display_ts, now),
        ts: rec.ts,
        closed_ts: rec.closed_ts,
        sticky: rec.sticky,
        actions,
    }
}

#[cfg(test)]
fn parse_items(raw_json: &str) -> Vec<NotifItem> {
    let mut items = Vec::new();
    let now = now_secs();
    if let Ok(value) = serde_json::from_str::<Value>(raw_json) {
        collect_items(&value, &mut items, now);
    }
    items
}

#[cfg(test)]
fn collect_items(value: &Value, items: &mut Vec<NotifItem>, now: f64) {
    match value {
        Value::Array(arr) => {
            for item in arr {
                collect_items(item, items, now);
            }
        }
        Value::Object(obj)
            if obj.get("summary").is_some()
                || obj.get("body").is_some()
                || obj.get("app").is_some()
                || obj.get("app_name").is_some() =>
        {
            if let Ok(rec) = serde_json::from_value::<NotifRecord>(value.clone()) {
                items.push(record_to_item(&rec, now));
            }
        }
        Value::Object(obj) => {
            for key in ["data", "notifications", "items", "history"] {
                if let Some(child) = obj.get(key) {
                    collect_items(child, items, now);
                }
            }
        }
        _ => {}
    }
}

fn is_rfkill_enabled(target_type: &str) -> Option<bool> {
    let entries = std::fs::read_dir("/sys/class/rfkill").ok()?;
    for entry in entries.flatten() {
        let path = entry.path();
        let type_path = path.join("type");
        let state_path = path.join("state");
        if let Ok(t) = std::fs::read_to_string(type_path)
            && t.trim() == target_type
            && let Ok(s) = std::fs::read_to_string(state_path)
        {
            return Some(s.trim() == "1");
        }
    }
    None
}

fn is_bluetooth_enabled() -> bool {
    if let Some(enabled) = is_rfkill_enabled("bluetooth") {
        return enabled;
    }
    let out = run_cmd("bluetoothctl", &["show"]).unwrap_or_default();
    out.lines().any(|line| line.contains("Powered: yes"))
}

fn is_wifi_enabled() -> bool {
    if let Some(enabled) = is_rfkill_enabled("wlan") {
        return enabled;
    }
    let out = run_cmd("nmcli", &["radio", "wifi"]).unwrap_or_default();
    out.to_lowercase().contains("enabled")
}

fn is_audio_muted() -> bool {
    let pactl_out = run_cmd("pactl", &["get-sink-mute", "@DEFAULT_SINK@"]).unwrap_or_default();
    if pactl_out.contains("Mute: yes") {
        return true;
    }
    let wpctl_out = run_cmd("wpctl", &["get-volume", "@DEFAULT_AUDIO_SINK@"]).unwrap_or_default();
    wpctl_out.to_uppercase().contains("MUTED")
}

fn get_uptime() -> String {
    let raw = std::fs::read_to_string("/proc/uptime").unwrap_or_default();
    let seconds = raw
        .split_whitespace()
        .next()
        .and_then(|s| s.parse::<f64>().ok())
        .map(|s| s as u64)
        .unwrap_or(0);

    let days = seconds / 86400;
    let hours = (seconds % 86400) / 3600;
    let minutes = (seconds % 3600) / 60;

    let mut parts = Vec::new();
    if days > 0 {
        parts.push(format!("{}d", days));
    }
    if hours > 0 {
        parts.push(format!("{}h", hours));
    }
    if minutes > 0 || parts.is_empty() {
        parts.push(format!("{}m", minutes));
    }

    format!("UP {}", parts.join(" ").to_uppercase())
}

fn main() {
    let dir = state_dir();
    let now = now_secs();
    let state = load_and_prune(&dir, false).unwrap_or_default();

    let audio_handle = std::thread::spawn(is_audio_muted);
    let bt_enabled = is_bluetooth_enabled();
    let wifi_enabled = is_wifi_enabled();
    let uptime = get_uptime();
    let audio_muted = audio_handle.join().unwrap_or(false);

    let status = NotifStatus {
        active: state.live.iter().map(|r| record_to_item(r, now)).collect(),
        history: state
            .history
            .iter()
            .map(|r| record_to_item(r, now))
            .collect(),
        bt_enabled,
        wifi_enabled,
        audio_muted,
        uptime,
    };
    print_json(&status);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_quickshell_live_array_with_actions() {
        let items = parse_items(
            r#"[{"key":"n1","originalId":7,"app":"Mail","summary":"Hello","body":"World","urgency":2,"appIcon":"mail","actionsJson":"[{\"id\":\"reply\",\"text\":\"Reply\"}]","execActions":"[{\"label\":\"Open\",\"argv\":[\"kitty\"]}]"}]"#,
        );
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].id, 7);
        assert_eq!(items[0].key, "n1");
        assert_eq!(items[0].app_name, "Mail");
        assert_eq!(items[0].urgency, "critical");
        assert_eq!(items[0].actions.len(), 2);
        assert_eq!(items[0].actions[0].id, "exec:0");
        assert_eq!(items[0].actions[1].id, "reply");
    }

    #[test]
    fn parses_wrapped_nested_notifications() {
        let items = parse_items(
            r#"{"data":[[{"id":1,"app_name":"System","summary":"A","urgency":0}]],"ignored":true}"#,
        );
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].summary, "A");
        assert_eq!(items[0].urgency, "low");
    }
}
