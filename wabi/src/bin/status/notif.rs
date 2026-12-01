use serde::Serialize;
use serde_json::Value;
use std::path::PathBuf;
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
    summary: String,
    body: String,
    urgency: String,
    app_icon: String,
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

fn parse_actions(obj: &serde_json::Map<String, Value>) -> Vec<NotifAction> {
    let mut actions = Vec::new();
    if let Some(raw_exec) = obj.get("execActions").and_then(|v| v.as_str())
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
    if let Some(raw_acts) = obj.get("actionsJson").and_then(|v| v.as_str())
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
    actions
}

fn parse_items(raw_json: &str) -> Vec<NotifItem> {
    let mut items = Vec::new();
    if let Ok(value) = serde_json::from_str::<Value>(raw_json) {
        collect_items(&value, &mut items);
    }
    items
}

fn collect_items(value: &Value, items: &mut Vec<NotifItem>) {
    match value {
        Value::Array(arr) => {
            for item in arr {
                collect_items(item, items);
            }
        }
        Value::Object(obj) if looks_like_notification(value) => {
            let id = obj
                .get("originalId")
                .or_else(|| obj.get("id"))
                .and_then(|v| v.as_i64())
                .unwrap_or(0);
            let key = get_string(value, &["key"]).unwrap_or("").to_string();
            let app_name = get_string(value, &["app", "app_name", "app-name", "appName"])
                .unwrap_or("System")
                .to_string();
            let summary = get_string(value, &["summary"]).unwrap_or("").to_string();
            let body = get_string(value, &["body"]).unwrap_or("").to_string();
            let urgency = get_urgency(value);
            let mut app_icon =
                get_string(value, &["appIcon", "app_icon", "app-icon", "image"])
                    .unwrap_or("")
                    .to_string();
            if app_icon.is_empty()
                && let Some(img) = get_string(value, &["image"])
            {
                app_icon = img.to_string();
            }

            items.push(NotifItem {
                id,
                key,
                app_name,
                summary,
                body,
                urgency,
                app_icon,
                actions: parse_actions(obj),
            });
        }
        Value::Object(obj) => {
            for key in ["data", "notifications", "items", "history"] {
                if let Some(child) = obj.get(key) {
                    collect_items(child, items);
                }
            }
        }
        _ => {}
    }
}

fn looks_like_notification(value: &Value) -> bool {
    value.get("summary").is_some()
        || value.get("body").is_some()
        || value.get("app").is_some()
        || value.get("app_name").is_some()
        || value.get("app-name").is_some()
}

fn get_string<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a str> {
    keys.iter().find_map(|key| value.get(*key)?.as_str())
}

fn get_urgency(value: &Value) -> String {
    if let Some(urgency) = get_string(value, &["urgency"]) {
        return urgency.to_lowercase();
    }
    match value.get("urgency").and_then(|v| v.as_i64()).unwrap_or(1) {
        0 => "low".to_string(),
        2 => "critical".to_string(),
        _ => "normal".to_string(),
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
    let live_raw = std::fs::read_to_string(dir.join("live.json")).unwrap_or_default();
    let history_raw = std::fs::read_to_string(dir.join("history.json")).unwrap_or_default();

    let audio_handle = std::thread::spawn(is_audio_muted);
    let bt_enabled = is_bluetooth_enabled();
    let wifi_enabled = is_wifi_enabled();
    let uptime = get_uptime();
    let audio_muted = audio_handle.join().unwrap_or(false);

    let status = NotifStatus {
        active: parse_items(&live_raw),
        history: parse_items(&history_raw),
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
