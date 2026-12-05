use crate::predictor::{Candidate, PersonalWords, Slots, Surrounding, learnable, ranked_slots};

const MAX_LABEL_CHARS: usize = 46;
const MAX_LINK_BYTES: usize = 2048;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Field {
    #[default]
    Protected,
    Text,
    Email,
    Url,
}

pub fn email_address(address: &str) -> bool {
    let Some((name, host)) = address.split_once('@') else {
        return false;
    };
    address.len() <= 254
        && !name.is_empty()
        && name.len() <= 64
        && !name.starts_with('.')
        && !name.ends_with('.')
        && !name.contains("..")
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".!#$%&'*+-/=?^_`{|}~".contains(&b))
        && hostname(host)
}

fn hostname(host: &str) -> bool {
    let Some((_, suffix)) = host.rsplit_once('.') else {
        return false;
    };
    suffix.len() >= 2
        && suffix.bytes().any(|b| b.is_ascii_alphabetic())
        && host.split('.').all(|part| {
            !part.is_empty()
                && !part.starts_with('-')
                && !part.ends_with('-')
                && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

fn without_scheme(text: &str) -> &str {
    text.strip_prefix("https://")
        .or_else(|| text.strip_prefix("http://"))
        .unwrap_or(text)
}

fn link(text: &str) -> bool {
    let tail = without_scheme(text);
    let host = tail.split(['/', '?', '#']).next().unwrap_or("");
    let lower = text.to_ascii_lowercase();
    (tail != text || text.starts_with("www."))
        && text.len() <= MAX_LINK_BYTES
        && !text.contains(['\\', '<', '>', '"', '\''])
        && !text.chars().any(|c| c.is_whitespace() || c.is_control())
        && ![
            "token=",
            "access_token=",
            "password=",
            "secret=",
            "api_key=",
            "apikey=",
            "signature=",
            "code=",
        ]
        .iter()
        .any(|parameter| lower.contains(parameter))
        && hostname(host.split_once(':').map_or(host, |(name, port)| {
            if !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()) {
                name
            } else {
                host
            }
        }))
}

pub fn token_start(text: &str) -> usize {
    text.rfind(|c: char| c.is_whitespace() || matches!(c, '(' | '[' | '<' | '"' | ','))
        .map_or(0, |i| i + text[i..].chars().next().unwrap().len_utf8())
}

#[derive(Default)]
pub struct ClipboardContext {
    value: Option<String>,
    words: Vec<String>,
}

impl ClipboardContext {
    pub fn from_text(text: &str) -> Self {
        let text = text.trim();
        if email_address(text) || link(text) {
            return Self {
                value: Some(text.to_owned()),
                words: Vec::new(),
            };
        }
        let words: Vec<_> = text
            .split_whitespace()
            .take(65)
            .map(|word| word.trim_matches(|c: char| !c.is_alphabetic() && c != '\''))
            .collect();
        // Require a short, prose-like sample. Isolated strings never become word suggestions.
        if (3..=64).contains(&words.len())
            && words.iter().all(|word| learnable(word) && word.len() <= 24)
            && !text.contains(['@', '/', '=', '{', '}', '`'])
            && !text.bytes().any(|byte| byte.is_ascii_digit())
        {
            return Self {
                value: None,
                words: words.iter().map(|word| word.to_lowercase()).collect(),
            };
        }
        Self::default()
    }

    pub fn next_words<'a>(
        &'a self,
        previous: &'a str,
        prefix: &'a str,
    ) -> impl Iterator<Item = &'a str> + 'a {
        self.words.windows(2).filter_map(move |pair| {
            let word = &pair[1];
            (previous.len() >= 3
                && pair[0] == previous
                && word.starts_with(prefix)
                && word != prefix)
                .then_some(word.as_str())
        })
    }
}

fn label(text: &str) -> String {
    if text.chars().count() <= MAX_LABEL_CHARS {
        return text.to_owned();
    }
    let mut preview: String = text.chars().take(MAX_LABEL_CHARS - 10).collect();
    preview.push('…');
    preview.extend(text.chars().skip(text.chars().count() - 9));
    preview
}

fn candidate(text: &str, start: usize, cursor: usize) -> Candidate {
    Candidate {
        label: label(text),
        replacement: text.to_owned(),
        range: start..cursor,
        correction: false,
    }
}

pub fn predict(
    snapshot: &Surrounding,
    field: Field,
    personal: &PersonalWords,
    clipboard: &ClipboardContext,
) -> Option<Slots> {
    if field == Field::Protected || !snapshot.usable() {
        return Some(Slots::default());
    }
    let (before, after) = snapshot.text.split_at(snapshot.cursor);
    let start = token_start(before);
    let prefix = &before[start..];
    let at_end = after
        .chars()
        .next()
        .is_none_or(|c| c.is_whitespace() || matches!(c, ')' | ']' | '>' | ',' | '"'));
    if field == Field::Text && prefix.starts_with(';') && at_end {
        let initial_prefix = prefix[1..].to_lowercase();
        let shortcuts = personal.shortcuts(&initial_prefix);
        let candidates = shortcuts
            .iter()
            .map(|(text, _)| candidate(text, start, snapshot.cursor));
        return Some(ranked_slots(None, candidates));
    }

    let email_mode = field == Field::Email || prefix.contains('@') && !prefix.contains("://");
    let url_mode = field == Field::Url
        || prefix.contains("://")
        || prefix.starts_with("www.")
        || prefix.contains('.');
    if !email_mode && !url_mode {
        return None;
    }
    let mut candidates = Vec::new();
    if at_end && email_mode && prefix.len() >= 3 {
        let folded = prefix.to_ascii_lowercase();
        let matches = |address: &str| {
            address.to_ascii_lowercase().starts_with(&folded)
                && !address.eq_ignore_ascii_case(prefix)
        };
        if let Some(value) = clipboard
            .value
            .as_deref()
            .filter(|value| email_address(value) && matches(value) && !personal.ignored(value))
        {
            candidates.push(candidate(value, start, snapshot.cursor));
        }
        candidates.extend(
            personal
                .emails(&folded)
                .into_iter()
                .filter(|address| matches(address))
                .map(|address| candidate(address, start, snapshot.cursor)),
        );
    } else if at_end
        && url_mode
        && let Some(value) = clipboard.value.as_deref().filter(|value| link(value))
        && without_scheme(prefix).len() >= 5
        && value != prefix
        && (value.starts_with(prefix)
            || !prefix.contains("://") && without_scheme(value).starts_with(prefix))
    {
        candidates.push(candidate(value, start, snapshot.cursor));
    }
    if field != Field::Text || email_mode || prefix.contains('/') || !candidates.is_empty() {
        Some(ranked_slots(None, candidates))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snapshot(text: &str) -> Surrounding {
        Surrounding {
            text: text.to_owned(),
            cursor: text.len(),
            anchor: text.len(),
        }
    }

    #[test]
    fn email_prefix_is_required_and_protected_fields_hide_matches() {
        let mut personal = PersonalWords::default();
        personal.add("@email", "Demo@example.org", 3);
        let clipboard = ClipboardContext::default();
        let prefix = snapshot("demo");
        assert!(predict(&prefix, Field::Text, &personal, &clipboard).is_none());
        let options = predict(&prefix, Field::Email, &personal, &clipboard).unwrap();
        assert_eq!(options[1].as_ref().unwrap().replacement, "Demo@example.org");
        let options = predict(&snapshot("mail demo@"), Field::Text, &personal, &clipboard).unwrap();
        assert_eq!(options[1].as_ref().unwrap().range, 5..10);
        let options = predict(&prefix, Field::Protected, &personal, &clipboard).unwrap();
        assert!(options.iter().all(Option::is_none));
    }

    #[test]
    fn clipboard_url_is_prefix_matched_and_only_its_label_is_shortened() {
        let url = format!("https://example.org/{}", "long-path/".repeat(22));
        let clipboard = ClipboardContext::from_text(&url);
        let personal = PersonalWords::default();
        let options = predict(
            &snapshot("example.org/long"),
            Field::Text,
            &personal,
            &clipboard,
        )
        .unwrap();
        let candidate = options[1].as_ref().unwrap();
        assert_eq!(candidate.replacement, url);
        assert!(candidate.label.chars().count() <= MAX_LABEL_CHARS);
        let options = predict(
            &snapshot("different.example/"),
            Field::Text,
            &personal,
            &clipboard,
        )
        .unwrap();
        assert!(options.iter().all(Option::is_none));
        assert!(!link("https://alice:pass@example.org"));
        assert!(!link("https://example.org/?token=secret"));
    }

    #[test]
    fn phrase_shortcuts_appear_after_repeated_typing() {
        let prefix = snapshot(";wbb");
        let mut personal = PersonalWords::default();
        let clipboard = ClipboardContext::default();
        personal.add("@phrase:welcome back", "buddy", 2);
        let options = predict(&prefix, Field::Text, &personal, &clipboard).unwrap();
        assert!(options.iter().all(Option::is_none));
        personal.add("@phrase:welcome back", "buddy", 1);
        let options = predict(&prefix, Field::Text, &personal, &clipboard).unwrap();
        assert_eq!(
            options[1].as_ref().unwrap().replacement,
            "welcome back buddy"
        );
    }

    #[test]
    fn copied_prose_provides_only_matching_context_words() {
        let clipboard = ClipboardContext::from_text("some uncommon zormita appears");
        assert_eq!(
            clipboard.next_words("uncommon", "zor").collect::<Vec<_>>(),
            ["zormita"]
        );
        assert_eq!(clipboard.next_words("other", "zor").count(), 0);
        assert_eq!(
            ClipboardContext::from_text("zormita")
                .next_words("uncommon", "")
                .count(),
            0
        );
    }
}
