use std::collections::{HashMap, HashSet};
use std::ops::Range;

use symspell::{AsciiStringStrategy, SymSpell, SymSpellBuilder, Verbosity};

use crate::feedback;
use crate::tone::{Tone, ToneModel};

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct Candidate {
    pub label: String,
    pub replacement: String,
    pub range: Range<usize>,
    pub correction: bool,
}

pub const SLOT_PRIORITY: [usize; 3] = [1, 0, 2];
pub type Slots = [Option<Candidate>; 3];

pub fn ranked_slots(
    correction: Option<Candidate>,
    candidates: impl IntoIterator<Item = Candidate>,
) -> [Option<Candidate>; 3] {
    ranked_slots_with_limit(correction, candidates, SLOT_PRIORITY.len())
}

pub fn ranked_slots_with_limit(
    correction: Option<Candidate>,
    candidates: impl IntoIterator<Item = Candidate>,
    limit: usize,
) -> Slots {
    let mut slots: [Option<Candidate>; 3] = Default::default();
    let mut candidates = correction.into_iter().chain(candidates);
    for index in SLOT_PRIORITY.into_iter().take(limit) {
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

    pub fn appended_char(&self, new: &Self) -> Option<char> {
        if !self.usable()
            || !new.usable()
            || new.cursor <= self.cursor
            || self.text.get(..self.cursor)? != new.text.get(..self.cursor)?
            || self.text.get(self.cursor..)? != new.text.get(new.cursor..)?
        {
            return None;
        }
        let mut chars = new.text.get(self.cursor..new.cursor)?.chars();
        let first = chars.next()?;
        chars.next().is_none().then_some(first)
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

pub fn phrase_context(snapshot: &Surrounding) -> Option<String> {
    let before = snapshot.text.get(..snapshot.cursor)?.rsplit('\n').next()?;
    let mut words = before.split_whitespace().rev();
    words.next()?;
    let second = words.next()?;
    let first = words.next()?;
    (learnable(first) && learnable(second))
        .then(|| format!("{} {}", first.to_lowercase(), second.to_lowercase()))
}

pub fn context_before_word(snapshot: &Surrounding) -> Option<&str> {
    let before = snapshot.text.get(..snapshot.cursor)?;
    Some(&before[..word_start(before)])
}

pub fn valid_phrase_context(context: &str) -> bool {
    context
        .split_once(' ')
        .is_some_and(|(first, second)| learnable(first) && learnable(second))
}

pub fn learnable(word: &str) -> bool {
    (2..=48).contains(&word.len())
        && word
            .chars()
            .all(|ch| ch.is_alphabetic() || matches!(ch, '\'' | '’'))
}

pub fn typed_boundary(old: &Surrounding, new: &Surrounding) -> Option<(String, String)> {
    if !old.appended_char(new)?.is_ascii_whitespace() {
        return None;
    }
    let before = old.text.get(..old.cursor)?;
    let start = word_start(before);
    let word = &before[start..];
    let token = &before[crate::extras::token_start(before)..];
    if crate::extras::email_address(token) {
        return Some(("@email".to_owned(), token.to_owned()));
    }
    if token.contains(['@', '/', '\\']) {
        return None;
    }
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
struct ToneWords {
    terms: HashMap<String, u32>,
    pairs: HashMap<String, HashMap<String, u32>>,
}

#[derive(Default)]
pub struct PersonalWords {
    terms: HashMap<String, u32>,
    pairs: HashMap<String, HashMap<String, u32>>,
    addresses: HashMap<String, (String, u32)>,
    corrections: HashMap<String, HashMap<String, u32>>,
    ignored: HashSet<String>,
    phrases: HashMap<String, HashMap<String, u32>>,
    tones: HashMap<Tone, ToneWords>,
    choices: HashMap<String, HashMap<String, u32>>,
}

impl PersonalWords {
    pub fn add(&mut self, previous: &str, word: &str, count: u32) {
        if previous == "@email" && crate::extras::email_address(word) {
            let key = word.to_ascii_lowercase();
            if self.addresses.len() < 128 || self.addresses.contains_key(&key) {
                let entry = self.addresses.entry(key).or_insert((word.to_owned(), 0));
                entry.1 = entry.1.saturating_add(count);
            }
            return;
        }
        let word = word.to_lowercase();
        if previous == "@ignore" {
            self.terms.remove(&word);
            self.addresses.remove(&word);
            self.pairs.remove(&word);
            self.corrections.remove(&word);
            for pairs in self
                .pairs
                .values_mut()
                .chain(self.corrections.values_mut())
                .chain(self.choices.values_mut())
            {
                pairs.remove(&word);
            }
            self.phrases.retain(|context, endings| {
                endings.remove(&word);
                !context.split_whitespace().any(|part| part == word)
            });
            for profile in self.tones.values_mut() {
                profile.terms.remove(&word);
                profile.pairs.remove(&word);
                for endings in profile.pairs.values_mut() {
                    endings.remove(&word);
                }
            }
            self.ignored.insert(word);
            return;
        }
        if self.ignored.contains(&word) {
            return;
        }
        if feedback::can_record(previous, &word) {
            let entry = self
                .choices
                .entry(previous.to_owned())
                .or_default()
                .entry(word)
                .or_default();
            *entry = entry.saturating_add(count);
            return;
        }
        if let Some((tone, context)) = Tone::from_key(previous) {
            if !learnable(&word) {
                return;
            }
            let profile = self.tones.entry(tone).or_default();
            if profile.terms.len() < 1_000 || profile.terms.contains_key(&word) {
                let term = profile.terms.entry(word.clone()).or_default();
                *term = term.saturating_add(count);
            }
            if !context.is_empty()
                && (profile.pairs.len() < 1_000 || profile.pairs.contains_key(context))
            {
                let pair = profile
                    .pairs
                    .entry(context.to_owned())
                    .or_default()
                    .entry(word)
                    .or_default();
                *pair = pair.saturating_add(count);
            }
            return;
        }
        if let Some(source) = previous.strip_prefix("@fix:") {
            if learnable(source) && learnable(&word) {
                let entry = self
                    .corrections
                    .entry(source.to_owned())
                    .or_default()
                    .entry(word)
                    .or_default();
                *entry = entry.saturating_add(count);
            }
            return;
        }
        if let Some(context) = previous.strip_prefix("@phrase:") {
            let entry = self
                .phrases
                .entry(context.to_owned())
                .or_default()
                .entry(word)
                .or_default();
            *entry = entry.saturating_add(count);
            return;
        }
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

    pub fn ignored(&self, word: &str) -> bool {
        self.ignored.contains(&word.to_lowercase())
    }

    pub fn shortcuts(&self, prefix: &str) -> Vec<(String, u32)> {
        let mut results = Vec::new();
        if prefix.len() >= 2 {
            for (context, endings) in &self.phrases {
                for (word, &count) in endings {
                    if count < 3 || self.ignored(word) {
                        continue;
                    }
                    let phrase = format!("{context} {word}");
                    let initials: String = phrase
                        .split_whitespace()
                        .filter_map(|word| word.chars().next())
                        .collect();
                    if initials.starts_with(prefix) {
                        results.push((phrase, count));
                    }
                }
            }
        }
        results.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        results.truncate(3);
        results
    }

    pub fn emails(&self, prefix: &str) -> Vec<&str> {
        let mut candidates: Vec<_> = self
            .addresses
            .iter()
            .filter(|(key, _)| key.starts_with(prefix) && !self.ignored.contains(*key))
            .map(|(_, value)| value)
            .collect();
        candidates.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        candidates
            .into_iter()
            .map(|(value, _)| value.as_str())
            .collect()
    }

    fn correction(&self, source: &str) -> Option<&str> {
        let candidates = self.corrections.get(source)?;
        let (best, count) = candidates.iter().max_by_key(|(_, count)| *count)?;
        (*count >= 2
            && candidates
                .iter()
                .all(|(other, other_count)| other == best || other_count < count))
        .then_some(best.as_str())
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

    fn tone_score(&self, tone: Tone, previous: &str, word: &str) -> f64 {
        if tone == Tone::Neutral {
            return 0.0;
        }
        let score = |tone| {
            let Some(profile) = self.tones.get(&tone) else {
                return 0.0;
            };
            let term = profile.terms.get(word).copied().unwrap_or(0);
            let pair = profile
                .pairs
                .get(previous)
                .and_then(|words| words.get(word))
                .copied()
                .unwrap_or(0);
            f64::from(term).ln_1p() * 2.4 + f64::from(pair).ln_1p() * 3.6
        };
        score(tone) - score(tone.opposite()) * 0.6
    }

    fn tone_words(&self, tone: Tone, previous: &str, prefix: &str) -> Vec<&str> {
        let Some(profile) = self.tones.get(&tone) else {
            return Vec::new();
        };
        if prefix.is_empty() {
            return profile
                .pairs
                .get(previous)
                .into_iter()
                .flat_map(|words| words.keys().map(String::as_str))
                .collect();
        }
        profile
            .terms
            .keys()
            .filter(|word| word.starts_with(prefix) && *word != prefix)
            .map(String::as_str)
            .collect()
    }

    pub fn preferred_completion(
        &self,
        tone: Tone,
        previous: &str,
        prefix: &str,
        word: &str,
    ) -> bool {
        let key = feedback::key(tone, previous, &prefix.to_lowercase());
        self.choices
            .get(&key)
            .and_then(|choices| choices.get(&word.to_lowercase()))
            .is_some_and(|&count| count >= 2)
    }
}

pub struct Predictor {
    spell: SymSpell<AsciiStringStrategy>,
    frequency: HashMap<String, u64>,
    prefixes: HashMap<String, Vec<String>>,
    bigrams: HashMap<String, Vec<(String, u64)>>,
    emoji: Vec<(&'static str, &'static str, u64)>,
    hinglish: HashMap<&'static str, u64>,
    hinglish_words: Vec<(&'static str, u64)>,
    phrases: HashMap<&'static str, Vec<(&'static str, u64)>>,
    tone: ToneModel,
}

impl Predictor {
    pub fn new() -> Self {
        // Index one-edit spelling variants to bound memory and lookup time.
        let mut spell = SymSpellBuilder::default()
            .max_dictionary_edit_distance(1)
            .prefix_length(6)
            .build()
            .unwrap();
        let mut frequency = HashMap::new();
        for line in include_str!("../data/en_words.txt")
            .trim_start_matches('\u{feff}')
            .lines()
        {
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
        let emoji = include_str!("../data/en_emoji.tsv")
            .lines()
            .filter_map(|line| {
                let mut parts = line.split('\t');
                Some((parts.next()?, parts.next()?, parts.next()?.parse().ok()?))
            })
            .chain(
                include_str!("../data/symbols.tsv")
                    .lines()
                    .filter_map(|line| {
                        let (key, value) = line.split_once('\t')?;
                        Some((key, value, 1))
                    }),
            )
            .collect();
        let mut phrases: HashMap<&str, Vec<(&str, u64)>> = HashMap::new();
        for line in include_str!("../data/hinglish_phrases.txt").lines() {
            let mut fields = line.split('\t');
            if let (Some(context), Some(continuation), Some(count)) =
                (fields.next(), fields.next(), fields.next())
                && let Ok(count) = count.parse()
            {
                phrases
                    .entry(context)
                    .or_default()
                    .push((continuation, count));
            }
        }
        let mut hinglish_words: Vec<_> = include_str!("../data/hinglish.txt")
            .lines()
            .filter_map(|line| {
                let (word, count) = line.split_once(' ')?;
                Some((word, count.parse().ok()?))
            })
            .collect();
        hinglish_words.sort_unstable_by_key(|&(word, _)| word);
        let hinglish = hinglish_words.iter().copied().collect();
        Self {
            spell,
            frequency,
            prefixes,
            bigrams,
            emoji,
            hinglish,
            hinglish_words,
            phrases,
            tone: ToneModel::new(),
        }
    }

    pub fn predict(&self, req: &Request<'_>, personal: &PersonalWords) -> [Option<Candidate>; 3] {
        self.predict_with_clipboard(req, personal, &Default::default())
    }

    pub fn prefers_hinglish(&self, req: &Request<'_>) -> bool {
        req.context.split_whitespace().rev().take(4).any(|word| {
            let word = word
                .trim_matches(|c: char| !c.is_alphabetic())
                .to_ascii_lowercase();
            self.hinglish.contains_key(word.as_str())
                && self
                    .frequency
                    .get(&word)
                    .is_none_or(|frequency| *frequency < 60_000)
        })
    }

    pub fn tone(&self, context: &str) -> Tone {
        let tone = self.tone.detect(context);
        if tone == Tone::Neutral
            && context
                .split_whitespace()
                .rev()
                .take(8)
                .filter(|word| {
                    let word = word
                        .trim_matches(|c: char| !c.is_alphabetic())
                        .to_ascii_lowercase();
                    self.hinglish
                        .get(word.as_str())
                        .is_some_and(|count| *count >= 3)
                        && self
                            .frequency
                            .get(&word)
                            .is_none_or(|count| *count < 60_000)
                })
                .take(2)
                .count()
                == 2
        {
            Tone::Casual
        } else {
            tone
        }
    }

    pub fn tone_score(
        &self,
        tone: Tone,
        previous: &str,
        suggestion: &str,
        personal: &PersonalWords,
    ) -> f64 {
        self.tone.score(tone, previous, suggestion)
            + personal.tone_score(tone, previous, suggestion)
    }

    pub fn predict_with_clipboard(
        &self,
        req: &Request<'_>,
        personal: &PersonalWords,
        clipboard: &crate::extras::ClipboardContext,
    ) -> Slots {
        let prefix = req.prefix.to_lowercase();
        if prefix.starts_with(':') {
            let mut seen = HashSet::new();
            let query = prefix.trim_start_matches(':');
            let mut emoji: Vec<_> = self
                .emoji
                .iter()
                .filter(|row| {
                    row.0.starts_with(&prefix)
                        || (row.2 == 1
                            && query.len() >= 3
                            && query.split('_').all(|part| {
                                row.0
                                    .trim_start_matches(':')
                                    .split('_')
                                    .any(|word| word.starts_with(part))
                            }))
                })
                .collect();
            emoji.sort_by_key(|row| {
                (
                    row.0 != prefix,
                    !row.0.starts_with(&prefix),
                    std::cmp::Reverse(row.2),
                    row.0.len(),
                )
            });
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
        let tone = self.tone(req.context);
        let choices = (prefix.len() >= 3)
            .then(|| feedback::key(tone, &req.previous, &prefix))
            .and_then(|key| personal.choices.get(&key));
        let hinglish = self.prefers_hinglish(req);
        let mut roman_choices = Vec::new();
        let add = |word: &str, context: u64| -> f64 {
            f64::from(context.min(u32::MAX.into()) as u32).ln_1p() * 2.6
                + (self.frequency.get(word).copied().unwrap_or(0) as f64).ln_1p() * 0.55
                + personal.score(&req.previous, word)
                + self.tone_score(tone, &req.previous, word, personal)
                + choices
                    .and_then(|choices| choices.get(word))
                    .filter(|&&count| count >= 2)
                    .map_or(0.0, |&count| f64::from(count).ln_1p() * 6.0)
        };
        for word in personal.tone_words(tone, &req.previous, &prefix) {
            candidates.insert(word, add(word, 0));
        }
        if let Some(choices) = choices {
            for (word, &count) in choices {
                if count >= 2 {
                    candidates.insert(word, add(word, 0));
                }
            }
        }
        if let Some(entries) = self.prefixes.get(&prefix) {
            for word in entries {
                candidates.insert(word, add(word, 0));
            }
        }
        if prefix.len() >= 3 || (hinglish && !prefix.is_empty()) {
            let start = self
                .hinglish_words
                .partition_point(|&(word, _)| word < prefix.as_str());
            for &(word, count) in self.hinglish_words[start..]
                .iter()
                .take_while(|(word, _)| word.starts_with(&prefix))
            {
                if word.starts_with(&prefix) && word != prefix {
                    if count >= 2 && !personal.ignored(word) {
                        roman_choices.push((word, count));
                    }
                    let score = add(word, 0)
                        + (count as f64).ln_1p() * 0.9
                        + if hinglish { 9.0 } else { 3.0 };
                    candidates
                        .entry(word)
                        .and_modify(|current| *current = current.max(score))
                        .or_insert(score);
                }
            }
        }
        for (word, count) in contextual
            .iter()
            .filter(|(word, _)| word.starts_with(&prefix))
            .take(24)
        {
            if word != &prefix {
                let score = add(word, *count);
                candidates
                    .entry(word)
                    .and_modify(|current| *current = current.max(score))
                    .or_insert(score);
            }
        }
        let mut copied_match = false;
        if !prefix.is_empty() || hinglish {
            for word in clipboard.next_words(&req.previous, &prefix).take(8) {
                if personal.ignored(word) {
                    continue;
                }
                copied_match = true;
                let score = add(word, 0) + 32.0;
                candidates
                    .entry(word)
                    .and_modify(|current| *current = current.max(score))
                    .or_insert(score);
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
        let mut previous = req.context.split_whitespace().rev();
        previous.next();
        let short_context = previous
            .next()
            .map(|word| format!("{} {}", word.to_ascii_lowercase(), req.previous));
        for context in short_context
            .iter()
            .map(String::as_str)
            .chain(std::iter::once(req.previous.as_str()))
        {
            if hinglish && let Some(phrases) = self.phrases.get(context) {
                for &(phrase, count) in phrases
                    .iter()
                    .filter(|(phrase, _)| phrase.starts_with(&prefix) && *phrase != prefix)
                {
                    let score = 18.0
                        + (count as f64).ln_1p() * 3.0
                        + personal.score(&req.previous, phrase)
                        + if context.contains(' ') { 6.0 } else { 0.0 }
                        + if phrase.contains(' ') { 3.0 } else { 0.0 };
                    candidates
                        .entry(phrase)
                        .and_modify(|current| *current = current.max(score))
                        .or_insert(score);
                }
            }
            if let Some(phrases) = personal.phrases.get(context) {
                for (word, &count) in phrases.iter().filter(|(word, count)| {
                    **count >= 2 && word.starts_with(&prefix) && **word != prefix
                }) {
                    let score = add(word, u64::from(count)) + 14.0;
                    candidates
                        .entry(word)
                        .and_modify(|current| *current = current.max(score))
                        .or_insert(score);
                }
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

        let correction = if copied_match || (hinglish && prefix.is_empty()) {
            None
        } else if prefix.is_empty() {
            self.context_fix(req)
                .map(|word| req.contextual_candidate(word))
        } else {
            self.typo_fix(&prefix, personal).map(|word| Candidate {
                correction: true,
                ..req.candidate(&word)
            })
        };
        let correction = correction.filter(|candidate| !personal.ignored(&candidate.label));
        let mut candidates: Vec<_> = candidates
            .into_iter()
            .filter(|(word, _)| !personal.ignored(word))
            .collect();
        candidates.sort_unstable_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(b.0)));
        let mut limit = SLOT_PRIORITY.len();
        if correction.is_none()
            && let Some(&(_, best)) = candidates.first()
        {
            // An outlying frequency score or a short prefix gives little basis
            // for offering several choices.
            candidates.retain(|&(_, score)| best - score <= 7.0);
            limit = match prefix.chars().count() {
                0 if req.previous.is_empty() => 1,
                0 => 3,
                1 if req.previous.is_empty() => 1,
                1 | 2 => 2,
                _ => SLOT_PRIORITY.len(),
            };
        }
        if !hinglish && tone != Tone::Formal && prefix.len() >= 3 {
            roman_choices.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
            for (slot, (word, _)) in roman_choices.into_iter().take(2).enumerate() {
                if let Some(index) = candidates
                    .iter()
                    .position(|&(candidate, _)| candidate == word)
                    && index > slot + 1
                {
                    let candidate = candidates.remove(index);
                    candidates.insert(slot + 1, candidate);
                }
            }
        }
        ranked_slots_with_limit(
            correction,
            candidates.into_iter().map(|(word, _)| req.candidate(word)),
            limit,
        )
    }

    fn typo_fix(&self, word: &str, personal: &PersonalWords) -> Option<String> {
        if let Some(fix) = personal.correction(word) {
            return Some(fix.to_owned());
        }
        if !word.is_ascii()
            || word.len() < 3
            || !learnable(word)
            || personal.terms.contains_key(word)
            || self.frequency.contains_key(word)
            || self.hinglish.get(word).is_some_and(|&count| count >= 2)
        {
            return None;
        }
        let mut suggestions: Vec<_> = self
            .spell
            .lookup(word, Verbosity::Closest, 1)
            .into_iter()
            .map(|suggestion| (suggestion.term, suggestion.count as u64))
            .collect();
        // The library's one-edit index misses adjacent transpositions.
        let mut letters = word.as_bytes().to_vec();
        for index in 1..letters.len() {
            letters.swap(index - 1, index);
            let swapped = std::str::from_utf8(&letters).expect("ASCII input");
            if let Some(&count) = self.frequency.get(swapped) {
                suggestions.push((swapped.to_owned(), count));
            }
            letters.swap(index - 1, index);
        }
        suggestions.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
        suggestions.dedup_by(|a, b| a.0 == b.0);
        let (term, frequency) = suggestions.first()?;
        let strongest_completion = self
            .prefixes
            .get(word)
            .and_then(|matches| matches.first())
            .and_then(|term| self.frequency.get(term))
            .copied()
            .unwrap_or(0);
        let roman_start = self
            .hinglish_words
            .partition_point(|&(term, _)| term < word);
        let roman_prefix = self
            .hinglish_words
            .get(roman_start)
            .is_some_and(|(term, _)| term.starts_with(word));
        let confident = *frequency >= 100_000
            && *frequency >= strongest_completion.saturating_mul(100)
            && (!roman_prefix || *frequency >= 10_000_000_000)
            && suggestions
                .get(1)
                .is_none_or(|(_, next)| *frequency >= next.saturating_mul(3));
        confident.then(|| term.clone())
    }

    fn context_fix(&self, req: &Request<'_>) -> Option<&str> {
        let mut words = req.context.split_whitespace().rev();
        let word = words.next()?.to_ascii_lowercase();
        let prior = words.next()?.to_ascii_lowercase();
        let prefix = word.get(..2)?;
        let mut counts = HashMap::<&str, u64>::new();
        for (candidate, count) in self.bigrams.get(&prior)? {
            if candidate.starts_with(prefix)
                && candidate.len().abs_diff(word.len()) <= 1
                && strsim::damerau_levenshtein(candidate, &word) <= 2
            {
                *counts.entry(candidate).or_default() += count;
            }
        }
        let observed = *counts.get(word.as_str())?;
        let (best, count) = counts
            .into_iter()
            .max_by_key(|&(candidate, count)| (count, candidate))?;
        (best != word && count >= 500 && count >= observed.saturating_mul(4)).then_some(best)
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
    fn writing_tone_uses_live_text_and_leaves_ambiguous_greetings_neutral() {
        let predictor = Predictor::new();
        assert_eq!(predictor.tone("Dear Priya, "), Tone::Formal);
        assert_eq!(
            predictor.tone("I would appreciate your feedback "),
            Tone::Formal
        );
        assert_eq!(predictor.tone("arey yaar "), Tone::Casual);
        assert_eq!(predictor.tone("Hi Alex "), Tone::Neutral);
        assert_eq!(predictor.tone(""), Tone::Neutral);
    }

    #[test]
    fn learned_style_changes_the_top_match_for_the_same_prefix() {
        let predictor = Predictor::new();
        let mut user = PersonalWords::default();
        for (tone, word) in [(Tone::Formal, "zemreview"), (Tone::Casual, "zembuddy")] {
            user.add("file", word, 3);
            user.add(&tone.key("file").unwrap(), word, 6);
        }
        for (text, expected) in [
            ("Dear Priya, please file zem", "zemreview"),
            ("arey yaar kya file zem", "zembuddy"),
        ] {
            let snapshot = end(text);
            let slots = predictor.predict(&Request::new(&snapshot).unwrap(), &user);
            assert_eq!(slots[1].as_ref().unwrap().label, expected);
        }
    }

    #[test]
    fn corpus_suggests_roman_hindi_and_keeps_english_available() {
        let predictor = Predictor::new();
        let user = PersonalWords::default();
        for (prefix, intended) in [("kel", "kela"), ("banda", "bandar")] {
            let snapshot = end(prefix);
            let options = predictor.predict(&Request::new(&snapshot).unwrap(), &user);
            assert!(options.iter().flatten().any(|item| item.label == intended));
        }
        let snapshot = end("maza aa ");
        let options = predictor.predict(&Request::new(&snapshot).unwrap(), &user);
        assert_eq!(options[1].as_ref().unwrap().label, "gaya");
    }

    #[test]
    fn completed_alternatives_only_gain_priority_after_repetition() {
        let predictor = Predictor::new();
        let snapshot = end("kel");
        let request = Request::new(&snapshot).unwrap();
        let mut user = PersonalWords::default();
        let key = feedback::key(Tone::Neutral, "", "kel");
        let initial = predictor.predict(&request, &user);
        assert_ne!(initial[1].as_ref().unwrap().label, "kela");
        user.add(&key, "kela", 1);
        assert_eq!(predictor.predict(&request, &user), initial);
        user.add(&key, "kela", 1);
        assert_eq!(
            predictor.predict(&request, &user)[1]
                .as_ref()
                .unwrap()
                .label,
            "kela"
        );
    }

    #[test]
    fn a_broad_prefix_uses_fewer_slots_than_a_clear_typo() {
        let predictor = Predictor::new();
        let user = PersonalWords::default();
        let short = end("k");
        assert_eq!(
            predictor
                .predict(&Request::new(&short).unwrap(), &user)
                .iter()
                .flatten()
                .count(),
            1
        );
        let typo = end("teh");
        assert_eq!(
            predictor
                .predict(&Request::new(&typo).unwrap(), &user)
                .iter()
                .flatten()
                .count(),
            3
        );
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
            typed_boundary(&end("the aposword"), &end("the aposword ")),
            Some(("the".into(), "aposword".into()))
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
            user.add("welcome", "aposword", 1);
        }
        let slots = predictor.predict(&Request::new(&end("welcome apos")).unwrap(), &user);
        assert_eq!(slots[1].as_ref().unwrap().label, "aposword");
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
