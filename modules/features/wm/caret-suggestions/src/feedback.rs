use crate::{
    predictor::{Candidate, Request, Surrounding, learnable},
    tone::Tone,
};

const MIN_PREFIX: usize = 3;
const MAX_PREFIX: usize = 24;

pub fn key(tone: Tone, previous: &str, prefix: &str) -> String {
    format!("@choice:{}:{previous}:{prefix}", tone.name())
}

pub fn can_record(key: &str, word: &str) -> bool {
    let Some((tone, tail)) = key
        .strip_prefix("@choice:")
        .and_then(|key| key.split_once(':'))
    else {
        return false;
    };
    let Some((previous, prefix)) = tail.split_once(':') else {
        return false;
    };
    Tone::from_name(tone).is_some()
        && (previous.is_empty() || learnable(previous))
        && valid_prefix(prefix)
        && learnable(word)
        && word.len() > prefix.len()
        && word.to_lowercase().starts_with(prefix)
}

fn valid_prefix(prefix: &str) -> bool {
    (MIN_PREFIX..=MAX_PREFIX).contains(&prefix.len()) && learnable(prefix)
}

#[derive(Default)]
pub struct Feedback {
    prefix: Option<String>,
    dismissed: bool,
}

impl Feedback {
    pub fn dismiss(&mut self) {
        self.prefix = None;
        self.dismissed = true;
    }

    pub fn advance(
        &mut self,
        old: &Surrounding,
        new: &Surrounding,
        shown: Option<&Candidate>,
        literal_key: bool,
    ) -> Option<String> {
        let Some(added) = old.appended_char(new).filter(|_| literal_key) else {
            *self = Self::default();
            return None;
        };
        if added.is_whitespace() {
            return std::mem::take(self).prefix;
        }
        if !added.is_alphabetic() && !matches!(added, '\'' | '’') {
            *self = Self::default();
            return None;
        }
        if !self.dismissed
            && self.prefix.is_none()
            && let Some(request) = Request::new(old)
            && let Some(shown) = shown.filter(|candidate| !candidate.correction)
        {
            let prefix = request.prefix.to_lowercase();
            let offered = shown.replacement.trim().to_lowercase();
            let continued = format!("{prefix}{added}").to_lowercase();
            if valid_prefix(&prefix)
                && learnable(&offered)
                && offered.starts_with(&prefix)
                && offered != prefix
                && !offered.starts_with(&continued)
            {
                self.prefix = Some(prefix);
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn end(text: &str) -> Surrounding {
        Surrounding {
            text: text.into(),
            cursor: text.len(),
            anchor: text.len(),
        }
    }

    #[test]
    fn completion_feedback_requires_a_finished_word() {
        let start = end("mujhe kel");
        let extended = end("mujhe kela");
        let suggestion = Request::new(&start).unwrap().candidate("keliye");
        let mut trail = Feedback::default();
        assert_eq!(
            trail.advance(&start, &extended, Some(&suggestion), true),
            None
        );
        assert_eq!(
            trail
                .advance(&extended, &end("mujhe kela "), None, true)
                .as_deref(),
            Some("kel")
        );
        assert_eq!(
            trail.advance(&end("mujhe kela "), &end("mujhe kela  "), None, true),
            None
        );
    }

    #[test]
    fn dismissal_movement_and_paste_discard_incomplete_feedback() {
        let start = end("mujhe kel");
        let extended = end("mujhe kela");
        let suggestion = Request::new(&start).unwrap().candidate("keliye");
        let mut trail = Feedback::default();
        trail.dismiss();
        trail.advance(&start, &extended, Some(&suggestion), true);
        assert_eq!(
            trail.advance(&extended, &end("mujhe kela "), None, true),
            None
        );

        trail.advance(&start, &extended, Some(&suggestion), false);
        assert_eq!(
            trail.advance(&extended, &end("mujhe kela "), None, true),
            None
        );

        trail.advance(&start, &extended, Some(&suggestion), true);
        let moved = Surrounding {
            cursor: 6,
            anchor: 6,
            ..extended.clone()
        };
        trail.advance(&extended, &moved, None, false);
        assert_eq!(
            trail.advance(&extended, &end("mujhe kela "), None, true),
            None
        );
    }
}
