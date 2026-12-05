use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
pub enum Tone {
    #[default]
    Neutral,
    Formal,
    Casual,
}

impl Tone {
    pub fn name(self) -> &'static str {
        match self {
            Self::Neutral => "neutral",
            Self::Formal => "formal",
            Self::Casual => "casual",
        }
    }

    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "neutral" => Some(Self::Neutral),
            "formal" => Some(Self::Formal),
            "casual" => Some(Self::Casual),
            _ => None,
        }
    }

    pub fn key(self, previous: &str) -> Option<String> {
        (self != Self::Neutral).then(|| format!("@tone:{}:{previous}", self.name()))
    }

    pub fn from_key(key: &str) -> Option<(Self, &str)> {
        let (tone, previous) = key.strip_prefix("@tone:")?.split_once(':')?;
        let tone = Self::from_name(tone)?;
        (tone != Self::Neutral && (previous.is_empty() || crate::predictor::learnable(previous)))
            .then_some((tone, previous))
    }

    pub fn opposite(self) -> Self {
        match self {
            Self::Neutral => Self::Neutral,
            Self::Formal => Self::Casual,
            Self::Casual => Self::Formal,
        }
    }
}

pub struct ToneModel {
    weights: HashMap<&'static str, i8>,
}

impl ToneModel {
    pub fn new() -> Self {
        let weights = include_str!("../data/tone.tsv")
            .lines()
            .filter_map(|line| {
                let (feature, weight) = line.split_once('\t')?;
                Some((feature, weight.parse().ok()?))
            })
            .collect();
        Self { weights }
    }

    pub fn detect(&self, context: &str) -> Tone {
        let mut seen_words = HashSet::new();
        let mut seen_pairs = HashSet::new();
        let mut later: Option<String> = None;
        let mut formal = 0;
        let mut casual = 0;
        let mut casual_cues = 0;
        let mut add = |feature: &str| {
            let weight = i32::from(self.weight(feature));
            formal += weight.max(0);
            casual += (-weight).max(0);
            casual_cues += u32::from(weight <= -3);
        };
        for token in context.split_whitespace().rev().take(24) {
            let token = token.trim_matches(|c: char| !c.is_alphabetic());
            if !crate::predictor::learnable(token) {
                later = None;
                continue;
            }
            let token = token.to_ascii_lowercase();
            if seen_words.insert(token.clone()) {
                add(&token);
            }
            if let Some(later) = later {
                let pair = format!("{token} {later}");
                if seen_pairs.insert(pair.clone()) {
                    add(&pair);
                }
            }
            later = Some(token);
        }

        // Leave mixed or weak evidence neutral. A new draft starts without a profile.
        if formal >= 8 && formal >= casual * 2 + 5 {
            Tone::Formal
        } else if casual_cues >= 2 && casual >= 8 && casual >= formal * 2 + 5 {
            Tone::Casual
        } else {
            Tone::Neutral
        }
    }

    fn weight(&self, feature: &str) -> i8 {
        self.weights.get(feature).copied().unwrap_or(0)
    }

    pub fn score(&self, tone: Tone, previous: &str, suggestion: &str) -> f64 {
        let direction = match tone {
            Tone::Neutral => return 0.0,
            Tone::Formal => 1.0,
            Tone::Casual => -1.0,
        };
        let first = suggestion.split_whitespace().next().unwrap_or("");
        let word = f64::from(self.weight(first));
        let pair = if previous.is_empty() {
            0.0
        } else {
            f64::from(self.weight(&format!("{previous} {first}")))
        };
        direction * (word * 0.36 + pair * 0.52)
    }
}
