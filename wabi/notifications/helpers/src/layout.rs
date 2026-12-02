use std::collections::HashMap;

use serde::Deserialize;
use serde_json::{Map, Value, json};

const PEEK: f64 = 8.0;
const SHRINK: f64 = 0.03;
const VISIBLE: usize = 3;
const FADE: f64 = 0.55;
const GAP: f64 = 6.0;
const DECK_GAP: f64 = 10.0;

#[derive(Deserialize)]
pub struct Card {
    key: String,
    #[serde(default)]
    group: String,
    #[serde(default)]
    source: String,
    #[serde(default)]
    app: String,
    height: f64,
    width: f64,
}

impl Card {
    fn group(&self) -> &str {
        [&self.group[..], &self.source, &self.app]
            .into_iter()
            .find(|value| !value.is_empty())
            .unwrap_or("?")
    }
}

pub fn compute(rows: &[Card], expanded: bool, open_deck: Option<&str>) -> Value {
    let mut deck_index = HashMap::new();
    let mut decks = Vec::<Vec<&Card>>::new();
    for card in rows {
        let index = *deck_index.entry(card.group()).or_insert_with(|| {
            decks.push(Vec::new());
            decks.len() - 1
        });
        decks[index].push(card);
    }

    let mut placements = Map::new();
    let mut y = 0.0;
    let mut width: f64 = 0.0;
    for (index, deck) in decks.iter().enumerate() {
        let front = deck[0];
        let open = expanded && open_deck.is_none_or(|group| group == front.group());
        let deck_top = y;
        for (row, card) in deck.iter().enumerate() {
            let drawn = open || row < VISIBLE;
            let (height, card_width) = if open {
                (card.height, card.width)
            } else {
                (front.height, front.width)
            };
            if drawn {
                width = width.max(card_width);
            }
            let opacity = if open || row == 0 {
                1.0
            } else if row == VISIBLE - 1 {
                FADE
            } else if drawn {
                0.85
            } else {
                0.0
            };
            placements.insert(
                card.key.clone(),
                json!({
                    "height": height,
                    "width": card_width,
                    "y": if open { y } else { deck_top + row as f64 * PEEK },
                    "scale": if open { 1.0 } else { (1.0 - row as f64 * SHRINK).max(0.76) },
                    "opacity": opacity,
                    "z": 1000 - row as i64,
                    "front": row == 0,
                    "hidden": !drawn,
                }),
            );
            if open {
                y += height + GAP;
            }
        }
        if open {
            y -= GAP;
        } else {
            y = deck_top + front.height + (deck.len() - 1).min(VISIBLE - 1) as f64 * PEEK;
        }
        if index + 1 < decks.len() {
            y += DECK_GAP;
        }
    }
    json!({ "placements": placements, "height": y.max(0.0), "width": width })
}
