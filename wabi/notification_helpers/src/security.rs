use serde_json::{Value, json};

pub const MAX_APP_NAME: usize = 256;
pub const MAX_SUMMARY: usize = 2048;
pub const MAX_BODY: usize = 32768;
pub const MAX_ACTIONS: usize = 16;
pub const MAX_ACTION_LABEL: usize = 256;
pub const MAX_ACTION_ID: usize = 256;
pub const MAX_SOURCE: usize = 253;
pub const MAX_CODES: usize = 8;
const MAX_URL: usize = 4096;
const MAX_IMAGE_PATH: usize = 1024;
const MAX_EXEC_ACTIONS: usize = 4;

pub fn bounded(text: &str, limit: usize) -> &str {
    let mut length = 0;
    for (index, ch) in text.char_indices() {
        length += ch.len_utf16();
        if length > limit {
            return &text[..index];
        }
    }
    text
}

pub fn hostname(raw: &str) -> Option<String> {
    if raw.len() > MAX_SOURCE {
        return None;
    }
    let host = raw.strip_suffix('.').unwrap_or(raw).to_ascii_lowercase();
    let labels: Vec<_> = host.split('.').collect();
    if labels.len() < 2
        || labels.iter().any(|label| {
            label.is_empty()
                || label.len() > 63
                || label.starts_with('-')
                || label.ends_with('-')
                || !label
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        })
    {
        return None;
    }
    let last = labels.last().unwrap();
    if last.bytes().all(|byte| byte.is_ascii_digit())
        || last
            .strip_prefix("0x")
            .is_some_and(|suffix| suffix.bytes().all(|byte| byte.is_ascii_hexdigit()))
    {
        return None;
    }
    Some(host)
}

fn has_bad_url_characters(raw: &str) -> bool {
    raw.encode_utf16().count() > MAX_URL
        || raw
            .chars()
            .any(|ch| ch <= ' ' || ch.is_control() || ch == '\\')
}

fn hex(byte: u8) -> Option<u8> {
    (byte as char).to_digit(16).map(|digit| digit as u8)
}

fn percent_at(bytes: &[u8], index: usize) -> Option<u8> {
    Some(hex(*bytes.get(index + 1)?)? * 16 + hex(*bytes.get(index + 2)?)?)
}

pub fn http_url(raw: &str) -> Option<String> {
    if has_bad_url_characters(raw) || raw.contains(['<', '>', '"', '\'']) {
        return None;
    }
    let (scheme, rest) = raw.split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    if !matches!(scheme.as_str(), "http" | "https") {
        return None;
    }
    let (authority, path) = rest.split_at(rest.find(['/', '?', '#']).unwrap_or(rest.len()));
    if authority.contains(['@', '%']) {
        return None;
    }
    let (host, port) = match authority.split_once(':') {
        Some((host, port)) => {
            if port.is_empty() || port.len() > 5 || !port.bytes().all(|byte| byte.is_ascii_digit())
            {
                return None;
            }
            let port: u16 = port.parse().ok()?;
            if port == 0 {
                return None;
            }
            (host, format!(":{port}"))
        }
        None => (authority, String::new()),
    };
    let host = hostname(host)?;
    for (index, byte) in path.bytes().enumerate() {
        if byte == b'%'
            && matches!(
                percent_at(path.as_bytes(), index),
                None | Some(0..=31 | 0x7f | b'%' | b'\\')
            )
        {
            return None;
        }
    }
    let path = if path.is_empty() { "/" } else { path };
    Some(format!("{scheme}://{host}{port}{path}"))
}

pub fn host_of(raw: &str) -> Option<String> {
    let safe = http_url(raw)?;
    let (_, address) = safe.split_once("://")?;
    Some(address.split([':', '/', '?', '#']).next()?.to_owned())
}

pub fn external_url(raw: &str) -> Option<String> {
    let (scheme, address) = raw.split_once(':')?;
    if !scheme.eq_ignore_ascii_case("mailto") {
        return http_url(raw);
    }
    if has_bad_url_characters(raw) {
        return None;
    }
    let (user, host) = address.split_once('@')?;
    if user.is_empty()
        || user.len() > 64
        || !user
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b".!#$&'*+/=^_`{|}~-".contains(&byte))
    {
        return None;
    }
    Some(format!("mailto:{user}@{}", hostname(host)?))
}

pub fn exec_argv(value: &Value) -> Option<Vec<String>> {
    let argv: Vec<String> = if value.is_array() {
        if value.to_string().encode_utf16().count() > MAX_BODY {
            return None;
        }
        serde_json::from_value(value.clone()).ok()?
    } else {
        let text = value.as_str()?;
        if text.encode_utf16().count() > MAX_BODY {
            return None;
        }
        serde_json::from_str(text).ok()?
    };
    if !(1..=32).contains(&argv.len())
        || argv[0].is_empty()
        || argv[0].starts_with('-')
        || argv
            .iter()
            .any(|arg| arg.contains('\0') || arg.encode_utf16().count() > MAX_URL)
    {
        return None;
    }
    Some(argv)
}

pub fn exec_actions(value: &Value) -> Option<Vec<Value>> {
    let text = value.as_str()?;
    if text.encode_utf16().count() > MAX_BODY {
        return None;
    }
    let entries: Vec<Value> = serde_json::from_str(text).ok()?;
    if !(1..=MAX_EXEC_ACTIONS).contains(&entries.len()) {
        return None;
    }
    entries
        .into_iter()
        .map(|entry| {
            let label = bounded(entry["label"].as_str()?, MAX_ACTION_LABEL);
            if label.trim().is_empty() {
                return None;
            }
            Some(json!({ "label": label, "argv": exec_argv(&entry["argv"])? }))
        })
        .collect()
}

pub fn glyph(text: &str) -> &str {
    if text.encode_utf16().count() > 16 || text.chars().any(char::is_control) {
        return "";
    }
    text
}

fn decode_percent(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            decoded.push(percent_at(bytes, index)?);
            index += 3;
        } else {
            decoded.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8(decoded).ok()
}

pub fn image_path(raw: &str) -> Option<String> {
    if raw.encode_utf16().count() > MAX_IMAGE_PATH * 3 {
        return None;
    }
    let raw = raw.strip_prefix("image://icon/").unwrap_or(raw);
    let text = if raw
        .get(..7)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("file://"))
    {
        let path = &raw[7..];
        if !path.starts_with('/') || path.contains(['?', '#']) {
            return None;
        }
        decode_percent(path)?
    } else {
        raw.to_owned()
    };
    if text.encode_utf16().count() > MAX_IMAGE_PATH || text.chars().any(char::is_control) {
        return None;
    }
    let parts: Vec<_> = text.strip_prefix('/')?.split('/').collect();
    if parts.iter().any(|part| matches!(*part, "" | "." | ".."))
        || matches!(parts[0], "proc" | "sys" | "dev")
        || parts.starts_with(&["var", "run"])
    {
        return None;
    }
    if parts[0] == "run"
        && !(parts.len() >= 4 && parts[1] == "user" && parts[2].bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }
    Some(text)
}

pub fn image_url(raw: &str) -> Option<String> {
    let path = image_path(raw)?;
    let mut out = String::from("file://");
    for byte in path.bytes() {
        if byte.is_ascii_alphanumeric() || b"/-_.!~*'()".contains(&byte) {
            out.push(byte as char);
        } else {
            use std::fmt::Write;
            write!(out, "%{byte:02X}").unwrap();
        }
    }
    Some(out)
}
