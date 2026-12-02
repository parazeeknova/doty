use std::sync::LazyLock;

use regex::{Captures, Regex};
use serde_json::{Value, json};

use super::security;

static ENTITIES: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)&(?:#([0-9]{1,7})|#x([0-9a-f]{1,6})|([a-z]+));").unwrap());
static TAGS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)&lt;(/?)(b|i|u|s|em|strong)&gt;|&lt;br\s*/?&gt;").unwrap());
static ANCHOR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?is)&lt;a\s+href=(?:&quot;|")([^"&]+)(?:&quot;|")[^&]*&gt;(.*?)&lt;/a&gt;"#)
        .unwrap()
});
static LEADING_ANCHOR: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"(?is)^\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*"#).unwrap());
static HOST_LABEL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^[a-z0-9_.-]+\.[a-z]{2,}$").unwrap());
static LINK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"https?://[^\s<]+").unwrap());
static ANY_TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"<[^>]+>").unwrap());

fn decode_once(text: &str) -> String {
    ENTITIES
        .replace_all(text, |part: &Captures<'_>| {
            let decoded = if let Some(decimal) = part.get(1) {
                decimal
                    .as_str()
                    .parse::<u32>()
                    .ok()
                    .and_then(char::from_u32)
                    .filter(|&ch| ch != '\0')
            } else if let Some(hex) = part.get(2) {
                u32::from_str_radix(hex.as_str(), 16)
                    .ok()
                    .and_then(char::from_u32)
                    .filter(|&ch| ch != '\0')
            } else {
                match part[3].to_ascii_lowercase().as_str() {
                    "amp" => Some('&'),
                    "lt" => Some('<'),
                    "gt" => Some('>'),
                    "quot" => Some('"'),
                    "apos" => Some('\''),
                    "nbsp" => Some(' '),
                    _ => None,
                }
            };
            decoded
                .map(|ch| ch.to_string())
                .unwrap_or_else(|| part[0].to_owned())
        })
        .into_owned()
}

fn decode(text: &str) -> String {
    let mut out = security::bounded(text, security::MAX_BODY).to_owned();
    for _ in 0..3 {
        let next = decode_once(&out);
        if next == out {
            break;
        }
        out = next;
    }
    out
}

fn sanitized(body: &str, normalize_em: bool) -> String {
    let escaped = decode(body)
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;");
    let tags = TAGS.replace_all(&escaped, |part: &Captures<'_>| {
        if let Some(tag) = part.get(2) {
            let tag = tag.as_str().to_ascii_lowercase();
            let tag = if normalize_em && tag == "em" {
                "i"
            } else {
                &tag
            };
            format!("<{}{tag}>", &part[1])
        } else {
            "<br/>".to_owned()
        }
    });
    ANCHOR
        .replace_all(&tags, |part: &Captures<'_>| {
            match security::external_url(&part[1]) {
                Some(url) => format!("<a href=\"{}\">{}</a>", url.replace('&', "&amp;"), &part[2]),
                None => part[2].to_owned(),
            }
        })
        .into_owned()
}

pub fn render(body: &str) -> String {
    let mut text = sanitized(body, true);
    if !text.contains("<a ") {
        text = LINK
            .replace_all(&text, |part: &Captures<'_>| {
                let label = &part[0];
                match security::http_url(&decode(label)) {
                    Some(url) => format!("<a href=\"{}\">{label}</a>", url.replace('&', "&amp;")),
                    None => label.to_owned(),
                }
            })
            .into_owned();
    }
    text.replace("\r\n", "<br/>").replace('\n', "<br/>")
}

pub fn one_line(body: &str) -> String {
    let text = sanitized(body, false);
    decode_once(&ANY_TAG.replace_all(&text, " "))
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn is_browser(app: &str) -> bool {
    matches!(
        app.trim().to_ascii_lowercase().as_str(),
        "google chrome"
            | "chromium"
            | "brave"
            | "brave browser"
            | "brave origin"
            | "microsoft edge"
            | "vivaldi"
            | "opera"
            | "helium"
            | "firefox"
            | "zen"
            | "zen browser"
            | "librewolf"
    )
}

pub fn identify(app: &str, summary: &str, body: &str) -> Value {
    let body = security::bounded(body, security::MAX_BODY);
    if is_browser(app)
        && let Some(anchor) = LEADING_ANCHOR.captures(body)
        && let Some(host) = security::host_of(&anchor[1])
    {
        let label = anchor[2].trim();
        if label == host || HOST_LABEL.is_match(label) {
            return json!({ "source": host, "body": &body[anchor.get(0).unwrap().end()..], "summary": summary });
        }
    }
    json!({ "source": app, "body": body, "summary": summary })
}

pub fn regroup(app: &str, source: &str, key: &str) -> String {
    if matches!(app, "doty-notify" | "omarchy-action" | "notify-send") {
        return format!("toast:{key}");
    }
    if is_browser(app)
        && source != app
        && let Some(host) = security::hostname(source)
    {
        return format!("web:{host}");
    }
    let app = if app.is_empty() { "system" } else { app };
    let lower = app.to_lowercase();
    let slug: Vec<_> = lower
        .split(|ch: char| !ch.is_ascii_alphanumeric())
        .filter(|word| !word.is_empty())
        .collect();
    format!("app:{}", slug.join("-"))
}
