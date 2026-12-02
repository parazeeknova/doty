use serde_json::{Value, json};

use super::security;

pub fn is_ephemeral(app: &str, transient: bool) -> bool {
    transient || matches!(app, "notify-send" | "doty-notify" | "omarchy-action")
}

pub fn quiet_reason(
    app: &str,
    urgency: i64,
    code: &str,
    do_not_disturb: bool,
    fullscreen: bool,
) -> &'static str {
    if !(do_not_disturb || fullscreen)
        || !code.is_empty()
        || matches!(app, "doty-notify" | "omarchy-action")
        || (app == "notify-send" && urgency == 2)
    {
        return "";
    }
    if do_not_disturb {
        "silenced"
    } else {
        "fullscreen"
    }
}

pub fn summary_starts_with_glyph(summary: &str) -> bool {
    let mut chars = summary.trim_start().chars();
    chars.next().is_some() && chars.as_str().starts_with("  ")
}

pub fn deeds(codes: &str, exec_actions: &Value, sender_actions: &Value) -> Vec<Value> {
    let mut result = Vec::new();
    for code in codes.split(' ').filter(|code| !code.is_empty()) {
        result.push(json!({ "kind": "code", "value": code, "label": format!("Copy {code}") }));
    }
    if let Some(exec) = security::exec_actions(exec_actions) {
        for (index, action) in exec.into_iter().enumerate() {
            result.push(json!({ "kind": "exec", "value": index, "label": action["label"] }));
        }
    }
    if let Some(actions) = sender_actions.as_array() {
        for action in actions {
            let label = action["text"]
                .as_str()
                .filter(|text| !text.is_empty())
                .or_else(|| action["label"].as_str())
                .unwrap_or_default();
            let id =
                action["id"]
                    .as_str()
                    .map(str::to_owned)
                    .unwrap_or_else(|| match action["id"] {
                        Value::Null => "undefined".to_owned(),
                        ref value => value.to_string(),
                    });
            result.push(json!({ "kind": "action", "value": id, "label": label }));
        }
    }
    result
}
