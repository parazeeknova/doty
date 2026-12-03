use std::collections::BTreeMap;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

pub const CATEGORIES: &[(&str, &str)] = &[
    ("Anime", "anime artwork with a Japanese cartoon character"),
    ("Anime", "a manga or anime-style illustration"),
    ("Anime", "an anime landscape background drawing"),
    (
        "Anime",
        "a detailed anime background illustration of a shop or convenience store",
    ),
    (
        "Anime",
        "a digitally rendered anime scene with a small stylized character in a realistic interior",
    ),
    (
        "Anime",
        "an anime screenshot or video game scene with a cel-shaded character",
    ),
    (
        "Paintings",
        "a traditional painting with visible brushstrokes",
    ),
    ("Paintings", "an oil painting by a fine art painter"),
    (
        "Paintings",
        "a historical oil painting showing a rider on horseback",
    ),
    (
        "Paintings",
        "a painted historical scene or seascape on canvas",
    ),
    (
        "Paintings",
        "a watercolor or digitally painted illustration",
    ),
    (
        "Paintings",
        "an old master landscape painting of mountains, forests, or lakes",
    ),
    (
        "Paintings",
        "a classical oil painting of a historical battle",
    ),
    (
        "Paintings",
        "a realistic still life painting with an animal or objects",
    ),
    ("Paintings", "a painting from a museum collection"),
    (
        "Nature",
        "a landscape photograph of mountains, forests, or lakes",
    ),
    ("Nature", "a photograph of a natural landscape or coastline"),
    ("Nature", "a wildlife photograph of a wild animal"),
    ("Photography", "a photograph of a city, street, or building"),
    (
        "Photography",
        "a photograph of a person, pet, or ordinary objects",
    ),
    (
        "Photography",
        "a photograph of architecture or an indoor scene",
    ),
    (
        "Abstract",
        "abstract graphic art made of colors, shapes, or textures",
    ),
    ("Other", "a screenshot, poster, logo, document, or diagram"),
];
pub const DETAILS: &[(&str, &str, &str)] = &[
    ("Paintings", "Oil", "a textured oil painting"),
    (
        "Paintings",
        "Watercolor",
        "a watercolor painting with translucent washes",
    ),
    (
        "Paintings",
        "Impressionism",
        "an impressionist painting with visible brush strokes",
    ),
    ("Paintings", "Digital", "a digitally painted illustration"),
    ("Paintings", "Abstract", "an abstract painting"),
    ("Nature", "Mountains", "a mountain landscape"),
    ("Nature", "Forests", "a forest landscape with trees"),
    ("Nature", "Oceans", "an ocean, sea, or coastal landscape"),
    ("Nature", "Sky", "a sky with clouds, sunset, moon, or stars"),
    ("Nature", "Wildlife", "a wild animal in nature"),
    (
        "Photography",
        "City",
        "a city, street, or architecture photograph",
    ),
    ("Photography", "People", "a photograph of a person"),
    ("Photography", "Objects", "a photograph of an object"),
    ("Abstract", "Geometry", "abstract geometric shapes"),
    ("Abstract", "Texture", "an abstract pattern or texture"),
];
pub const ATTRIBUTES: &[(&str, &str)] = &[
    (
        "avatar",
        "a close-up centered portrait or face suitable as a profile picture",
    ),
    (
        "no_avatar",
        "a wide scene without a prominent face or centered subject",
    ),
    (
        "wallpaper",
        "a wide background composition suitable as a desktop wallpaper",
    ),
    ("no_wallpaper", "a tight close-up portrait composition"),
    (
        "safe",
        "an ordinary non-sexual image suitable for all audiences",
    ),
    (
        "sensitive",
        "an image containing nudity or sexually explicit content",
    ),
];

pub type Scores = BTreeMap<String, f32>;

#[derive(Debug, Default, Serialize, Deserialize)]
pub struct General {
    pub categories: Scores,
    pub details: Scores,
    pub attributes: Scores,
    pub semantic: Scores,
    pub color: String,
    pub embedding: Vec<f32>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub struct Anime {
    pub tags: BTreeMap<String, Scores>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub struct Classification {
    pub general: Option<General>,
    pub anime: Option<Anime>,
    pub marqo_nsfw: Option<f32>,
    pub review_reason: Option<String>,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Rating {
    Safe,
    Sensitive,
    Uncertain,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Use {
    Desktop,
    Avatar,
    Mobile,
    Portrait,
    LowResolution,
    General,
}

#[derive(Debug, Serialize)]
pub struct Route {
    pub category: String,
    pub detail: Option<String>,
    pub rating: Rating,
    pub directory: PathBuf,
    pub name: String,
    suitability: Use,
    pub desktop: bool,
    pub review_reason: Option<String>,
}

fn best(scores: &Scores) -> Option<(&str, f32, f32)> {
    let mut ranked: Vec<_> = scores.iter().collect();
    ranked.sort_by(|a, b| b.1.total_cmp(a.1));
    let (label, score) = ranked.first()?;
    let margin = **score
        - ranked
            .get(1)
            .map_or(f32::NEG_INFINITY, |(_, score)| **score);
    Some((label, **score, margin))
}

pub fn needs_anime(general: &General) -> bool {
    let anime = score(&general.categories, "Anime");
    best(&general.categories).is_some_and(|(category, top, _)| {
        let margin = if matches!(category, "Photography" | "Other") && top < -5.0 {
            2.0
        } else {
            1.2
        };
        top - anime < margin
    })
}

fn score(scores: &Scores, key: &str) -> f32 {
    scores.get(key).copied().unwrap_or(f32::NEG_INFINITY)
}

fn category(result: &Classification) -> (&str, bool) {
    let Some(general) = &result.general else {
        return ("Other", true);
    };
    let Some((label, top, margin)) = best(&general.categories) else {
        return ("Other", true);
    };
    if let Some(anime) = &result.anime
        && needs_anime(general)
        && (anime
            .tags
            .get("character")
            .is_some_and(|scores| scores.values().any(|v| *v >= 0.65))
            || (top - score(&general.categories, "Anime") < 2.0
                && anime
                    .tags
                    .get("general")
                    .is_some_and(|tags| score(tags, "1girl").max(score(tags, "1boy")) >= 0.85)))
    {
        return ("Anime", false);
    }
    (label, margin < 0.65)
}

pub fn primary_category(result: &Classification) -> &str {
    category(result).0
}

fn rating(result: &Classification, category: &str) -> Rating {
    let hints = result.general.as_ref().map(|g| {
        (
            score(&g.attributes, "safe"),
            score(&g.attributes, "sensitive"),
        )
    });
    if category == "Anime" {
        if let Some(scores) = result.anime.as_ref().and_then(|a| a.tags.get("rating")) {
            let unsafe_score = score(scores, "rating:q").max(score(scores, "rating:e"));
            let suggestive = score(scores, "rating:s");
            if unsafe_score >= 0.55 {
                return Rating::Sensitive;
            }
            if score(scores, "rating:g") >= 0.65
                && unsafe_score < 0.30
                && suggestive < 0.30
                && hints.is_none_or(|(safe, sensitive)| sensitive < -3.0 || sensitive - safe < 2.0)
            {
                return Rating::Safe;
            }
        }
        return Rating::Uncertain;
    }
    if let Some(prob) = result.marqo_nsfw {
        if prob >= 0.85 {
            return Rating::Sensitive;
        }
        if prob <= 0.15
            && hints.is_none_or(|(safe, sensitive)| sensitive < -3.0 || sensitive - safe < 2.0)
        {
            return Rating::Safe;
        }
        return Rating::Uncertain;
    }
    match hints {
        Some((safe, sensitive)) if sensitive - safe >= 3.0 && sensitive >= -1.0 => {
            Rating::Sensitive
        }
        Some((safe, sensitive)) if safe - sensitive >= 3.0 && safe >= -1.0 => Rating::Safe,
        _ => Rating::Uncertain,
    }
}

fn suitability(result: &Classification, width: u32, height: u32) -> Use {
    let ratio = f64::from(width) / f64::from(height.max(1));
    let attribute_margin = |positive, negative| {
        result.general.as_ref().map_or(0.0, |general| {
            score(&general.attributes, positive) - score(&general.attributes, negative)
        })
    };
    let avatar = attribute_margin("avatar", "no_avatar") >= 1.0
        || result
            .anime
            .as_ref()
            .and_then(|a| a.tags.get("general"))
            .is_some_and(|tags| {
                score(tags, "portrait") >= 0.36
                    || score(tags, "close-up") >= 0.4
                    || score(tags, "face_focus") >= 0.35
            });
    let desktop_size = width >= 1280 && height >= 720;
    if desktop_size
        && (ratio >= 1.5 || (ratio >= 1.25 && attribute_margin("wallpaper", "no_wallpaper") >= 1.0))
    {
        Use::Desktop
    } else if (0.8..1.25).contains(&ratio) && avatar {
        Use::Avatar
    } else if ratio < 0.8 && width >= 720 && height >= 1280 && !avatar {
        Use::Mobile
    } else if ratio < 1.0 && avatar {
        Use::Avatar
    } else if ratio < 1.0 {
        Use::Portrait
    } else if !desktop_size {
        Use::LowResolution
    } else {
        Use::General
    }
}

fn slug(value: &str, separator: &str, max_words: usize, max_chars: usize) -> String {
    let cleaned = value
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .take(max_words)
        .collect::<Vec<_>>()
        .join(separator);
    let end = cleaned
        .char_indices()
        .take_while(|(index, c)| index + c.len_utf8() <= max_chars)
        .last()
        .map_or(0, |(index, c)| index + c.len_utf8());
    cleaned[..end].trim_matches(['-', '_']).to_owned()
}

fn folder(name: &str) -> String {
    let aliased = match name {
        "sousou_no_frieren" => "Frieren",
        "neon_genesis_evangelion" | "evangelion_(series)" | "evangelion" => "Evangelion",
        "ayanami_rei" => "Rei Ayanami",
        "souryuu_asuka_langley" | "shikinami_asuka_langley" => "Asuka Langley",
        _ => name.split("_(").next().unwrap_or(name),
    };
    slug(aliased, "-", 12, 96)
        .split('-')
        .map(|word| {
            let mut chars = word.chars();
            chars
                .next()
                .into_iter()
                .flat_map(char::to_uppercase)
                .chain(chars)
                .collect::<String>()
        })
        .collect::<Vec<_>>()
        .join("-")
}

fn anime_path(result: &Classification, directory: &mut PathBuf) -> Option<String> {
    let tags = &result.anime.as_ref().map(|anime| &anime.tags);
    let ranked = |kind, min| {
        let mut matched: Vec<_> = tags
            .and_then(|tags| tags.get(kind))
            .into_iter()
            .flat_map(|scores| scores.iter())
            .filter(|(_, score)| **score >= min)
            .collect();
        matched.sort_by(|a, b| b.1.total_cmp(a.1));
        matched
    };
    let characters = ranked("character", 0.27);
    let top_name = characters.first().map(|(name, _)| folder(name));
    let first = characters
        .first()
        .map(|(_, score)| **score)
        .unwrap_or_default();
    let cutoff = (first * 0.55).max(0.35);
    let unique: std::collections::BTreeSet<_> = characters
        .iter()
        .filter(|(_, score)| **score >= cutoff)
        .map(|(name, _)| folder(name))
        .collect();
    let copyright = ranked("copyright", 0.24);
    let vocaloid = copyright
        .iter()
        .find(|(name, _)| name.as_str() == "vocaloid");
    let franchise = vocaloid.or_else(|| {
        copyright
            .iter()
            .find(|(name, _)| name.as_str() != "original")
    });
    let original = copyright
        .iter()
        .any(|(name, _)| name.as_str() == "original");
    if let Some((franchise, _)) = franchise {
        directory.push(folder(franchise));
    } else {
        directory.push(if original {
            "Original-Characters"
        } else {
            "Unknown"
        });
    }
    if unique.len() > 1 {
        directory.push("Multi-Character");
        Some("multi_character".into())
    } else if let Some(name) = top_name.filter(|name| !name.is_empty()) {
        directory.push(&name);
        Some(match name.as_str() {
            "Hatsune-Miku" => "miku".into(),
            "Kagamine-Rin" => "rin".into(),
            _ => name.to_lowercase().replace('-', "_"),
        })
    } else {
        if franchise.is_some() {
            directory.push("Unknown");
        }
        None
    }
}

pub fn route(result: &Classification, width: u32, height: u32, original: &str) -> Route {
    let (category, ambiguous) = category(result);
    let rating = rating(result, category);
    let suitability = suitability(result, width, height);
    let mut reason = result.review_reason.clone();
    if reason.is_none() && rating == Rating::Uncertain {
        reason = Some("uncertain content rating".into());
    }
    if reason.is_none() && ambiguous && rating != Rating::Sensitive {
        reason = Some("ambiguous category".into());
    }
    let mut directory = PathBuf::from(category);
    let mut detail = None;
    let mut character = None;
    if category == "Anime" {
        character = anime_path(result, &mut directory);
    } else if matches!(category, "Nature" | "Paintings")
        && let Some(general) = &result.general
    {
        let scores: Scores = DETAILS
            .iter()
            .filter(|(parent, _, _)| *parent == category)
            .filter_map(|(_, label, _)| {
                general
                    .details
                    .get(*label)
                    .map(|value| (label.to_string(), *value))
            })
            .collect();
        if let Some((label, _, margin)) = best(&scores)
            && margin >= 0.3
        {
            directory.push(label);
            detail = Some(label.to_owned());
        }
    }

    if reason.is_some() {
        directory = "Review".into();
    }
    if rating == Rating::Sensitive {
        directory.push("NSFW");
    }
    if reason.is_none() {
        match suitability {
            Use::Avatar => directory.push("Avatars"),
            Use::Mobile => directory.push("Mobile"),
            Use::Portrait => directory.push("Portraits"),
            Use::LowResolution => directory.push("Low-Resolution"),
            _ => (),
        }
    }

    let (subject, setting) = describe(result, detail.as_deref());
    let scene = scene_name(result);
    let named_character = character.is_some();
    let first = character.unwrap_or_else(|| slug(&subject, "_", 4, 42).to_lowercase());
    let second = slug(&setting, "_", 5, 48).to_lowercase();
    let fallback = slug(detail.as_deref().unwrap_or(original), "_", 6, 64).to_lowercase();
    let name = if !scene.is_empty()
        && (category == "Paintings" || (category == "Anime" && !named_character))
    {
        scene.to_string()
    } else {
        match (first.is_empty(), second.is_empty()) {
            (false, false)
                if first != second && !second.ends_with(&first) && !first.ends_with(&second) =>
            {
                format!("{first}_{second}")
            }
            (false, _) => first,
            (_, false) => second,
            _ if !fallback.is_empty() => fallback,
            _ => "image".into(),
        }
    };
    let desktop = rating == Rating::Safe && reason.is_none() && suitability == Use::Desktop;
    Route {
        category: category.into(),
        detail,
        rating,
        directory,
        name,
        suitability,
        desktop,
        review_reason: reason,
    }
}

pub const SEMANTICS: &[(&str, &str, &str, &[&str])] = &[
    (
        "scene",
        "man_on_horse",
        "a historical oil painting showing a rider on horseback",
        &[],
    ),
    (
        "scene",
        "girl_in_store",
        "a girl standing inside a convenience store behind a counter",
        &[],
    ),
    (
        "scene",
        "",
        "an outdoor or indoor scene with no distinctive activity",
        &[],
    ),
    (
        "environment",
        "store",
        "the interior of a convenience store, shop, or supermarket",
        &["shop", "convenience_store", "store"],
    ),
    (
        "environment",
        "coast",
        "a shoreline beside the sea",
        &["shore", "coast"],
    ),
    (
        "subject",
        "rider",
        "a man on horseback",
        &["horseback_riding"],
    ),
    ("subject", "girl", "a girl as the main subject", &["1girl"]),
    (
        "environment",
        "rooftop",
        "a rooftop overlooking the city",
        &["rooftop"],
    ),
    (
        "environment",
        "city",
        "an urban street or skyline",
        &["city", "cityscape", "street", "skyscraper"],
    ),
    (
        "environment",
        "forest",
        "a forest or woodland",
        &["forest", "woods", "in_forest"],
    ),
    (
        "environment",
        "mountains",
        "mountains or a mountain range",
        &["mountain", "mountain_range"],
    ),
    (
        "environment",
        "ocean",
        "the ocean or sea",
        &["ocean", "sea", "underwater"],
    ),
    (
        "environment",
        "beach",
        "a beach by the ocean",
        &["beach", "shore"],
    ),
    (
        "environment",
        "garden",
        "a flower garden",
        &["garden", "flower_field"],
    ),
    (
        "environment",
        "snowfall",
        "falling snow in a winter landscape",
        &["snowing", "snowfall"],
    ),
    ("environment", "snow", "a snowy landscape", &["snow"]),
    (
        "environment",
        "desert",
        "a desert with sand dunes",
        &["desert", "sand_dunes"],
    ),
    (
        "environment",
        "space",
        "outer space with planets or stars",
        &["space", "planet", "star_(sky)"],
    ),
    (
        "environment",
        "rain",
        "an outdoor scene in falling rain",
        &["rain", "raining"],
    ),
    (
        "environment",
        "lake",
        "a lake with water and surrounding scenery",
        &["lake"],
    ),
    (
        "environment",
        "sky",
        "a wide sky filled with clouds",
        &["cloud", "sky"],
    ),
    (
        "environment",
        "room",
        "the interior of a room",
        &["indoors"],
    ),
    (
        "environment",
        "",
        "a plain background without identifiable scenery",
        &["simple_background"],
    ),
    (
        "lighting",
        "moonlit",
        "a scene lit by moonlight at night",
        &["moonlight", "full_moon", "moon"],
    ),
    (
        "lighting",
        "sunset",
        "a scene lit by an orange sunset",
        &["sunset", "dusk"],
    ),
    (
        "lighting",
        "neon",
        "a scene lit with neon lights",
        &["neon_lights", "neon"],
    ),
    (
        "lighting",
        "misty",
        "a scene in fog or mist",
        &["fog", "mist"],
    ),
    (
        "lighting",
        "night",
        "a dark scene at night",
        &["night", "night_sky"],
    ),
    (
        "lighting",
        "",
        "an image in daylight or neutral lighting",
        &["day"],
    ),
    ("subject", "wildlife", "a wild animal", &["animal"]),
    ("subject", "bird", "a bird", &["bird"]),
    ("subject", "fox", "a fox", &["fox"]),
    (
        "subject",
        "cat",
        "a cat or pet kitten as the main subject",
        &["cat", "kitten"],
    ),
    (
        "subject",
        "battle",
        "soldiers fighting in a historical battle",
        &["battle"],
    ),
    (
        "subject",
        "flowers",
        "flowers as the main subject",
        &["flower", "bouquet"],
    ),
    (
        "subject",
        "person",
        "a person as the main subject",
        &["solo"],
    ),
    (
        "subject",
        "building",
        "architecture as the main subject",
        &["building"],
    ),
    (
        "subject",
        "wave",
        "an ocean wave as the main subject",
        &["waves"],
    ),
    (
        "subject",
        "",
        "scenery without an isolated foreground subject",
        &["scenery"],
    ),
    (
        "mood",
        "serene",
        "a scene with a serene, tranquil mood",
        &[],
    ),
    (
        "mood",
        "dramatic",
        "a scene with a dramatic, intense mood",
        &[],
    ),
    (
        "mood",
        "dreamy",
        "a scene with a dreamy, ethereal mood",
        &[],
    ),
    ("mood", "", "an image with a neutral mood", &[]),
];

fn semantic(result: &Classification, group: &str, use_anime: bool) -> &'static str {
    let entries = SEMANTICS.iter().filter(|(kind, ..)| *kind == group);
    if use_anime && let Some(tags) = result.anime.as_ref().and_then(|a| a.tags.get("general")) {
        let matched = entries
            .clone()
            .filter_map(|(_, label, _, keys)| {
                let highest = keys
                    .iter()
                    .map(|key| score(tags, key))
                    .fold(f32::NEG_INFINITY, f32::max);
                (highest >= 0.45).then_some((*label, highest))
            })
            .max_by(|a, b| a.1.total_cmp(&b.1));
        if let Some((label, _)) = matched {
            return label;
        }
    }
    let Some(general) = &result.general else {
        return "";
    };
    let mut ranked: Vec<_> = entries
        .filter_map(|(_, label, prompt, _)| {
            general.semantic.get(*prompt).map(|value| (*label, *value))
        })
        .collect();
    ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
    match ranked.as_slice() {
        [(label, score), (_, runner_up), ..] if score - runner_up >= 0.6 => label,
        _ => "",
    }
}

pub fn describe(result: &Classification, detail: Option<&str>) -> (String, String) {
    let (category, _) = category(result);
    let use_anime = category == "Anime";
    let env = semantic(result, "environment", use_anime);
    let lighting = semantic(result, "lighting", use_anime);
    let subject = semantic(result, "subject", use_anime);
    let environment = if env.is_empty() && category == "Nature" {
        detail.map_or_else(String::new, str::to_lowercase)
    } else {
        env.into()
    };
    let setting = if lighting == "moonlit" && environment.is_empty() {
        "moonlight".into()
    } else if lighting.is_empty() || environment.contains(lighting) {
        environment
    } else if environment.is_empty() {
        lighting.into()
    } else {
        format!("{lighting}_{environment}")
    };
    (subject.into(), setting)
}

pub fn scene_name(result: &Classification) -> &'static str {
    semantic(result, "scene", false)
}

pub fn mood(result: &Classification) -> &'static str {
    semantic(result, "mood", false)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn anime(ratings: &[(&str, f32)]) -> Classification {
        let scores = |items: &[(&str, f32)]| {
            items
                .iter()
                .map(|(key, score)| (key.to_string(), *score))
                .collect()
        };
        Classification {
            general: Some(General {
                categories: scores(&[("Anime", -2.0), ("Paintings", -8.0)]),
                ..Default::default()
            }),
            anime: Some(Anime {
                tags: [
                    ("rating".into(), scores(ratings)),
                    (
                        "general".into(),
                        scores(&[("portrait", 0.96), ("full_moon", 0.80)]),
                    ),
                    ("copyright".into(), scores(&[("vocaloid", 0.95)])),
                    ("character".into(), scores(&[("hatsune_miku", 0.95)])),
                ]
                .into(),
            }),
            ..Default::default()
        }
    }

    #[test]
    fn pixai_names_character_and_routes_sensitive_avatar() {
        let result = anime(&[("rating:e", 0.95), ("rating:g", 0.01)]);
        let route = route(&result, 900, 1000, "../../download");
        assert_eq!(route.name, "miku_moonlight");
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku/NSFW/Avatars")
        );
        assert!(!route.desktop);
    }

    #[test]
    fn sends_uncertain_desktop_to_review() {
        let result = anime(&[("rating:q", 0.46), ("rating:g", 0.40)]);
        let route = route(&result, 1920, 1080, "download");
        assert_eq!(route.rating, Rating::Uncertain);
        assert_eq!(route.directory, PathBuf::from("Review"));
        assert!(!route.desktop);
    }

    #[test]
    fn suggestive_score_alone_requires_review() {
        let result = anime(&[
            ("rating:s", 0.79),
            ("rating:g", 0.20),
            ("rating:q", 0.004),
            ("rating:e", 0.0002),
        ]);
        let route = route(&result, 1920, 1080, "download");
        assert_eq!(route.rating, Rating::Uncertain);
        assert_eq!(route.directory, PathBuf::from("Review"));
    }

    #[test]
    fn landscape_with_reliable_rating_is_eligible() {
        let result = anime(&[
            ("rating:g", 0.99),
            ("rating:s", 0.02),
            ("rating:q", 0.01),
            ("rating:e", 0.01),
        ]);
        let route = route(&result, 1920, 1080, "download");
        assert!(route.desktop);
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku")
        );
    }
}
