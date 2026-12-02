use std::collections::HashSet;
use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Value, json};

use super::security;

static WORD: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?-u:\b)(?i:code|otp|one[\s-]?time|verification|verify|passcode|pin|2fa|two[\s-]factor|security key|confirm(?:ation)?)(?-u:\b)").unwrap()
});
static LEADING_PRODUCT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"([A-Za-z][A-Za-z0-9_.]*)\s+$").unwrap());
static PRODUCT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:[A-Z][a-z]+|[A-Z]{2,})$").unwrap());
static NUMERIC: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?:[A-Za-z]-)?[0-9]{2,4}[\s-][0-9]{2,5}|(?:[A-Za-z]-)?[0-9]{4,8}").unwrap()
});
static ALPHANUMERIC: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[A-Z0-9]{5,8}").unwrap());
static LINK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r#"https?://[^\s<>"']+"#).unwrap());

fn move_back(text: &str, index: usize, units: usize) -> usize {
    let mut remaining = units;
    let mut result = index;
    for (offset, ch) in text[..index].char_indices().rev() {
        let Some(left) = remaining.checked_sub(ch.len_utf16()) else {
            break;
        };
        remaining = left;
        result = offset;
    }
    result
}

fn move_forward(text: &str, index: usize, units: usize) -> usize {
    index + security::bounded(&text[index..], units).len()
}

fn is_product_name(text: &str, start: usize, word: &str) -> bool {
    word.eq_ignore_ascii_case("code")
        && word.starts_with('C')
        && LEADING_PRODUCT
            .captures(&text[move_back(text, start, 20)..start])
            .is_some_and(|found| PRODUCT.is_match(&found[1]) && !WORD.is_match(&found[1]))
}

fn is_word_or_dash(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-')
}

fn harvest(
    text: &str,
    ranges: &[(usize, usize)],
    shape: &Regex,
    normalize: impl Fn(&str) -> Option<String>,
) -> Vec<String> {
    let mut values = Vec::new();
    let mut seen = HashSet::new();
    for item in shape.find_iter(text) {
        if !ranges
            .iter()
            .any(|&(start, end)| (start..end).contains(&item.start()))
            || (item.start() > 0 && is_word_or_dash(text.as_bytes()[item.start() - 1]))
            || text
                .as_bytes()
                .get(item.end())
                .is_some_and(|&b| is_word_or_dash(b))
        {
            continue;
        }
        if let Some(value) = normalize(item.as_str())
            && seen.insert(value.clone())
        {
            values.push(value);
            if values.len() == security::MAX_CODES {
                break;
            }
        }
    }
    values
}

fn codes(text: &str) -> Vec<String> {
    let ranges: Vec<_> = WORD
        .find_iter(text)
        .filter(|word| !is_product_name(text, word.start(), word.as_str()))
        .take(security::MAX_CODES)
        .map(|word| {
            (
                move_back(text, word.start(), 24),
                move_forward(text, word.end(), 72),
            )
        })
        .collect();
    if ranges.is_empty() {
        return Vec::new();
    }
    let numeric = harvest(text, &ranges, &NUMERIC, |raw| {
        let digits: String = raw.chars().filter(char::is_ascii_digit).collect();
        if !(4..=8).contains(&digits.len())
            || (digits.len() == 4 && (digits.starts_with("19") || digits.starts_with("20")))
        {
            return None;
        }
        Some(digits)
    });
    if !numeric.is_empty() {
        return numeric;
    }
    harvest(text, &ranges, &ALPHANUMERIC, |raw| {
        (raw.bytes().any(|b| b.is_ascii_digit()) && raw.bytes().any(|b| b.is_ascii_uppercase()))
            .then(|| raw.to_owned())
    })
}

pub fn scan(summary: &str, body: &str) -> Value {
    let text = format!("{summary}\n{body}");
    let text = security::bounded(&text, security::MAX_BODY);
    let codes = codes(text);
    let link = LINK.find_iter(text).find_map(|found| {
        security::http_url(
            found
                .as_str()
                .trim_end_matches(['.', ',', ';', ':', '!', '?', ')', ']', '}', '\'', '"']),
        )
    });
    json!({
        "code": codes.first().map(String::as_str).unwrap_or_default(),
        "codes": codes.join(" "),
        "link": link.unwrap_or_default(),
    })
}
