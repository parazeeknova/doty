use std::collections::{HashMap, HashSet};
use std::ops::Range;

use symspell::{AsciiStringStrategy, SymSpell, SymSpellBuilder, Verbosity};

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct Candidate {
    pub label: String,
    pub replacement: String,
    pub range: Range<usize>,
    pub correction: bool,
}

pub const SLOT_PRIORITY: [usize; 3] = [1, 0, 2];

pub fn ranked_slots(
    correction: Option<Candidate>,
    candidates: impl IntoIterator<Item = Candidate>,
) -> [Option<Candidate>; 3] {
    let mut slots: [Option<Candidate>; 3] = Default::default();
    let mut candidates = correction.into_iter().chain(candidates);
    for index in SLOT_PRIORITY {
        slots[index] = candidates.find(|candidate| {
            slots
                .iter()
                .flatten()
                .all(|existing| !existing.label.eq_ignore_ascii_case(&candidate.label))
        });
    }
    slots
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Surrounding {
    pub text: String,
    pub cursor: usize,
    pub anchor: usize,
}

impl Surrounding {
    pub fn usable(&self) -> bool {
        self.cursor == self.anchor
            && self.text.is_char_boundary(self.cursor)
            && !self.text.contains('\0')
    }

    pub fn confirms(&self, expected: &Self) -> bool {
        if !self.usable() || !expected.usable() || self.cursor < expected.cursor {
            return false;
        }
        self.text.get(..expected.cursor) == expected.text.get(..expected.cursor)
            && self.text.get(self.cursor..) == expected.text.get(expected.cursor..)
    }

    pub fn edited(&self, candidate: &Candidate) -> Option<Self> {
        if !self.usable()
            || candidate.range.start > self.cursor
            || candidate.range.end < self.cursor
            || self.text.get(candidate.range.clone()).is_none()
        {
            return None;
        }
        let mut changed = self.clone();
        changed
            .text
            .replace_range(candidate.range.clone(), &candidate.replacement);
        changed.cursor = candidate.range.start + candidate.replacement.len();
        changed.anchor = changed.cursor;
        Some(changed)
    }
}

fn word_char(ch: char) -> bool {
    ch.is_alphanumeric() || matches!(ch, '\'' | '’' | '_')
}

fn word_start(text: &str) -> usize {
    text.rfind(|ch: char| !word_char(ch)).map_or(0, |index| {
        index + text[index..].chars().next().unwrap().len_utf8()
    })
}

fn preceding_word(text: &str) -> String {
    let text = text.trim_end_matches(|ch: char| !word_char(ch));
    text[word_start(text)..].to_lowercase()
}

pub fn learnable(word: &str) -> bool {
    (2..=48).contains(&word.len())
        && word
            .chars()
            .all(|ch| ch.is_alphabetic() || matches!(ch, '\'' | '’'))
}

pub fn typed_boundary(old: &Surrounding, new: &Surrounding) -> Option<(String, String)> {
    if !old.usable() || !new.usable() || new.cursor != old.cursor + 1 {
        return None;
    }
    let before = old.text.get(..old.cursor)?;
    if new.text.get(..old.cursor)? != before
        || !new.text.as_bytes().get(old.cursor)?.is_ascii_whitespace()
        || old.text.get(old.cursor..)? != new.text.get(new.cursor..)?
    {
        return None;
    }
    let start = word_start(before);
    let word = &before[start..];
    learnable(word).then(|| (preceding_word(&before[..start]), word.to_owned()))
}

fn keep_case(source: &str, suggestion: &str) -> String {
    if source.len() > 1
        && source
            .chars()
            .all(|ch| !ch.is_alphabetic() || ch.is_uppercase())
    {
        return suggestion.to_uppercase();
    }
    if source.starts_with(char::is_uppercase) {
        let mut chars = suggestion.chars();
        if let Some(first) = chars.next() {
            return first.to_uppercase().chain(chars).collect();
        }
    }
    suggestion.to_owned()
}

pub struct Request<'a> {
    pub prefix: &'a str,
    pub context: &'a str,
    pub previous: String,
    before: &'a str,
    start: usize,
    after: &'a str,
}

impl<'a> Request<'a> {
    pub fn new(state: &'a Surrounding) -> Option<Self> {
        if !state.usable() {
            return None;
        }
        let (before, after) = state.text.split_at(state.cursor);
        if after.starts_with(word_char) {
            return None;
        }
        let mut start = word_start(before);
        if let Some(shortcode) = before[..start].strip_suffix(':')
            && shortcode
                .chars()
                .next_back()
                .is_none_or(char::is_whitespace)
        {
            start -= 1;
        }
        let prefix = &before[start..];
        let token = before.rsplit(char::is_whitespace).next().unwrap_or("");
        if prefix.len() > 48 || token.contains(['/', '@', '\\']) {
            return None;
        }
        // Only predict inside a word, after a boundary, or for an emoji shortcode.
        if prefix.is_empty()
            && before
                .chars()
                .next_back()
                .is_some_and(|ch| !ch.is_whitespace())
        {
            return None;
        }
        Some(Self {
            prefix,
            context: &before[..start],
            previous: preceding_word(&before[..start]),
            before,
            start,
            after,
        })
    }

    pub fn candidate(&self, suggestion: &str) -> Candidate {
        let label = keep_case(self.prefix, suggestion);
        let mut replacement = label.clone();
        if self.after.is_empty() {
            replacement.push(' ');
        }
        Candidate {
            label,
            replacement,
            range: self.start..self.before.len(),
            correction: false,
        }
    }

    fn contextual_candidate(&self, suggestion: &str) -> Candidate {
        let context = self.context.trim_end_matches(char::is_whitespace);
        let start = word_start(context);
        let label = keep_case(&context[start..], suggestion);
        let replacement = format!("{label}{}", &self.context[context.len()..]);
        Candidate {
            label,
            replacement,
            range: start..self.before.len(),
            correction: true,
        }
    }
}

#[derive(Default)]
pub struct PersonalWords {
    terms: HashMap<String, u32>,
    pairs: HashMap<String, HashMap<String, u32>>,
}

impl PersonalWords {
    pub fn add(&mut self, previous: &str, word: &str, count: u32) {
        let word = word.to_lowercase();
        if self.terms.len() >= 3_000 && !self.terms.contains_key(&word) {
            return;
        }
        let term = self.terms.entry(word.clone()).or_default();
        *term = term.saturating_add(count);
        if !previous.is_empty() && (self.pairs.len() < 3_000 || self.pairs.contains_key(previous)) {
            let group = self.pairs.entry(previous.to_owned()).or_default();
            if group.len() < 128 || group.contains_key(&word) {
                let pair = group.entry(word).or_default();
                *pair = pair.saturating_add(count);
            }
        }
    }

    fn score(&self, previous: &str, word: &str) -> f64 {
        let term = self.terms.get(word).copied().unwrap_or(0);
        let pair = self
            .pairs
            .get(previous)
            .and_then(|group| group.get(word))
            .copied()
            .unwrap_or(0);
        f64::from(term).ln_1p() * 1.7 + f64::from(pair).ln_1p() * 2.5
    }
}

pub struct Predictor {
    spell: SymSpell<AsciiStringStrategy>,
    frequency: HashMap<String, u64>,
    prefixes: HashMap<String, Vec<String>>,
    bigrams: HashMap<String, Vec<(String, u64)>>,
    typos: HashMap<&'static str, &'static str>,
    emoji: Vec<(&'static str, &'static str, u64)>,
}

impl Predictor {
    pub fn new() -> Self {
        // One-edit symmetric deletes cover adjacent transpositions without indexing every
        // possible two-edit spelling of all dictionary entries.
        let mut spell = SymSpellBuilder::default()
            .max_dictionary_edit_distance(1)
            .prefix_length(6)
            .build()
            .unwrap();
        let mut frequency = HashMap::new();
        for line in include_str!("../data/en_words.txt").lines() {
            let Some((word, count)) = line.split_once(' ') else {
                continue;
            };
            let Ok(count) = count.trim().parse::<u64>() else {
                continue;
            };
            if word.is_ascii() && learnable(word) {
                spell.load_dictionary_line(line, 0, 1, " ");
                frequency.insert(word.to_owned(), count);
            }
        }

        let mut ranked: Vec<_> = frequency.iter().collect();
        ranked.sort_unstable_by(|(a, count_a), (b, count_b)| count_b.cmp(count_a).then(a.cmp(b)));
        let mut prefixes = HashMap::<String, Vec<String>>::new();
        for (word, _) in ranked {
            for (index, _) in word.char_indices().skip(1) {
                let top = prefixes.entry(word[..index].to_owned()).or_default();
                if top.len() < 16 {
                    top.push(word.clone());
                }
            }
        }

        let mut bigrams = HashMap::<String, Vec<(String, u64)>>::new();
        for line in include_str!("../data/en_bigrams.txt")
            .lines()
            .filter(|line| !line.starts_with('#'))
        {
            let mut parts = line.split_ascii_whitespace();
            if let (Some(a), Some(b), Some(count)) = (parts.next(), parts.next(), parts.next())
                && let Ok(count) = count.parse()
            {
                bigrams
                    .entry(a.to_owned())
                    .or_default()
                    .push((b.to_owned(), count));
            }
        }
        for group in bigrams.values_mut() {
            group.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        }
        let typos = include_str!("../data/en_typo_map.txt")
            .lines()
            .filter(|line| !line.starts_with('#'))
            .filter_map(|line| line.split_once('\t'))
            .collect();
        let emoji = include_str!("../data/en_emoji.tsv")
            .lines()
            .filter_map(|line| {
                let mut parts = line.split('\t');
                Some((parts.next()?, parts.next()?, parts.next()?.parse().ok()?))
            })
            .collect();
        Self {
            spell,
            frequency,
            prefixes,
            bigrams,
            typos,
            emoji,
        }
    }

    pub fn predict(&self, req: &Request<'_>, personal: &PersonalWords) -> [Option<Candidate>; 3] {
        let prefix = req.prefix.to_lowercase();
        if prefix.starts_with(':') {
            let mut seen = HashSet::new();
            let mut emoji: Vec<_> = self
                .emoji
                .iter()
                .filter(|row| row.0.starts_with(&prefix))
                .collect();
            emoji.sort_by_key(|row| std::cmp::Reverse(row.2));
            let best = emoji
                .into_iter()
                .filter(|row| seen.insert(row.1))
                .map(|row| req.candidate(row.1));
            return ranked_slots(None, best);
        }

        let contextual = self
            .bigrams
            .get(&req.previous)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let mut candidates = HashMap::<&str, f64>::new();
        let add = |word: &str, context: u64| -> f64 {
            f64::from(context.min(u32::MAX.into()) as u32).ln_1p() * 2.6
                + (self.frequency.get(word).copied().unwrap_or(0) as f64).ln_1p() * 0.55
                + personal.score(&req.previous, word)
        };
        if let Some(entries) = self.prefixes.get(&prefix) {
            for word in entries {
                candidates.insert(word, add(word, 0));
            }
        }
        for (word, count) in contextual
            .iter()
            .filter(|(word, _)| word.starts_with(&prefix))
            .take(24)
        {
            if word != &prefix {
                candidates.insert(word, add(word, *count));
            }
        }
        if let Some(words) = personal.pairs.get(&req.previous) {
            for word in words
                .keys()
                .filter(|word| word.starts_with(&prefix) && *word != &prefix)
            {
                candidates.entry(word).or_insert_with(|| add(word, 0));
            }
        }
        if !prefix.is_empty() {
            for word in personal
                .terms
                .keys()
                .filter(|word| word.starts_with(&prefix) && *word != &prefix)
            {
                candidates.entry(word).or_insert_with(|| add(word, 0));
            }
        }

        let correction = if prefix.is_empty() {
            self.context_fix(req)
                .map(|word| req.contextual_candidate(word))
        } else {
            self.typo_fix(&prefix, personal).map(|word| Candidate {
                correction: true,
                ..req.candidate(&word)
            })
        };
        let mut candidates: Vec<_> = candidates.into_iter().collect();
        candidates.sort_unstable_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(b.0)));
        ranked_slots(
            correction,
            candidates.into_iter().map(|(word, _)| req.candidate(word)),
        )
    }

    fn typo_fix(&self, word: &str, personal: &PersonalWords) -> Option<String> {
        if let Some(&fix) = self.typos.get(word) {
            return Some(fix.to_owned());
        }
        if !word.is_ascii()
            || word.len() < 3
            || !learnable(word)
            || personal.terms.contains_key(word)
            || self.frequency.contains_key(word)
            || self.prefixes.contains_key(word)
        {
            return None;
        }
        let suggestions = self.spell.lookup(word, Verbosity::Closest, 1);
        let first = suggestions.first()?;
        let confident = first.count >= 100_000
            && suggestions
                .get(1)
                .is_none_or(|next| first.count >= next.count.saturating_mul(3));
        confident.then(|| first.term.clone())
    }

    fn context_fix(&self, req: &Request<'_>) -> Option<&'static str> {
        let mut words = req.context.split_whitespace().rev();
        let word = words.next()?.to_ascii_lowercase();
        let prior = words.next()?.to_ascii_lowercase();
        match (prior.as_str(), word.as_str()) {
            ("over" | "from" | "out" | "down" | "up" | "in", "their") => Some("there"),
            ("we" | "you" | "they", "was") => Some("were"),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn end(text: &str) -> Surrounding {
        Surrounding {
            text: text.to_owned(),
            cursor: text.len(),
            anchor: text.len(),
        }
    }

    #[test]
    fn replacement_uses_utf8_bytes_and_rejects_selection() {
        let text = end("🙂 Teh");
        let request = Request::new(&text).unwrap();
        let candidate = request.candidate("the");
        assert_eq!(candidate.range, 5..8);
        assert_eq!(text.edited(&candidate).unwrap(), end("🙂 The "));
        assert!(
            Request::new(&Surrounding {
                anchor: 5,
                ..text.clone()
            })
            .is_none()
        );
        assert!(
            text.edited(&Candidate {
                range: 1..8,
                ..candidate
            })
            .is_none()
        );
    }

    #[test]
    fn keeps_slot_roles_and_generates_emoji() {
        let predictor = Predictor::new();
        let user = PersonalWords::default();
        let fixes = predictor.predict(&Request::new(&end("teh")).unwrap(), &user);
        assert_eq!(fixes[1].as_ref().unwrap().label, "the");
        assert!(fixes[0].as_ref().is_some_and(|item| item.label != "the"));
        let emoji = predictor.predict(&Request::new(&end(":smil")).unwrap(), &user);
        assert_eq!(emoji[1].as_ref().unwrap().label, "😊");
        assert!(!emoji[1].as_ref().unwrap().correction);
    }

    #[test]
    fn fills_center_first_and_deduplicates_alternatives() {
        let text = end("he");
        let request = Request::new(&text).unwrap();
        let candidates = ["help", "hello", "Help", "here"].map(|word| request.candidate(word));
        let labels = ranked_slots(None, candidates).map(|item| item.unwrap().label);
        assert_eq!(labels, ["hello", "help", "here"]);
    }

    #[test]
    fn contextual_fix_keeps_the_preexisting_space() {
        let predictor = Predictor::new();
        let text = end("look over their ");
        let slots = predictor.predict(&Request::new(&text).unwrap(), &PersonalWords::default());
        assert_eq!(
            text.edited(slots[1].as_ref().unwrap()).unwrap(),
            end("look over there ")
        );
    }

    #[test]
    fn manual_boundaries_and_late_confirmation() {
        assert_eq!(
            typed_boundary(&end("the dotyword"), &end("the dotyword ")),
            Some(("the".into(), "dotyword".into()))
        );
        assert!(typed_boundary(&end("my @handle"), &end("my name ")).is_none());
        assert!(end("the next").confirms(&end("the ")));
        assert!(!end("teh next").confirms(&end("the ")));
    }

    #[test]
    fn learned_pair_outranks_general_candidates() {
        let predictor = Predictor::new();
        let mut user = PersonalWords::default();
        for _ in 0..20 {
            user.add("welcome", "dotyword", 1);
        }
        let slots = predictor.predict(&Request::new(&end("welcome doty")).unwrap(), &user);
        assert_eq!(slots[1].as_ref().unwrap().label, "dotyword");
    }

    #[test]
    fn withholds_edits_for_urls_and_midword_carets() {
        assert!(Request::new(&end("https://example")).is_none());
        assert!(
            Request::new(&Surrounding {
                text: "example".into(),
                cursor: 4,
                anchor: 4
            })
            .is_none()
        );
    }
}
