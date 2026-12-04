use std::collections::BTreeMap;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::identity::{Identity, Origin};
use crate::wallhaven::Source;

pub const CATEGORIES: &[(&str, &str)] = &[
    ("Anime", "anime artwork with a Japanese cartoon character"),
    ("Anime", "a manga or anime-style illustration"),
    ("Anime", "an anime landscape background drawing"),
    (
        "Anime",
        "a frame of hand drawn anime or a stylized fantasy game illustration",
    ),
    (
        "Anime",
        "anime key art, character fan art, or a stylized digital drawing",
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
        "traditional fine art on canvas with textured painted brushwork",
    ),
    (
        "Paintings",
        "a Japanese ukiyo-e woodblock print or a traditional landscape illustration",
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
        "Paintings",
        "a traditional narrative painting with figures or animals in a landscape",
    ),
    (
        "Anime",
        "an animated film still with a detailed hand-drawn background",
    ),
    (
        "Anime",
        "an anime environment illustration with realistic perspective and lighting",
    ),
    (
        "Nature",
        "a landscape photograph of mountains, forests, or lakes",
    ),
    ("Nature", "a photograph of a natural landscape or coastline"),
    ("Nature", "a wildlife photograph of a wild animal"),
    (
        "Photography",
        "a photograph of a real city, street, or building taken with a camera",
    ),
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
    #[serde(default)]
    pub fallback_anime: Option<Anime>,
    #[serde(default)]
    pub identity: Option<Identity>,
    #[serde(default)]
    pub wallhaven: Option<Source>,
    pub marqo_nsfw: Option<f32>,
    #[serde(default)]
    pub confirmed_rating: Option<Rating>,
    pub review_reason: Option<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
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
    #[serde(skip)]
    pub name_qualifier: Option<String>,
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
        let margin = if matches!(category, "Photography" | "Other") && top < -6.0 {
            3.0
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
    if result.wallhaven.as_ref().is_some_and(Source::is_anime) {
        return ("Anime", false);
    }
    let Some((label, top, margin)) = best(&general.categories) else {
        return ("Other", true);
    };
    if let Some(anime) = &result.anime
        && needs_anime(general)
    {
        let character = anime
            .tags
            .get("character")
            .is_some_and(|tags| tags.values().any(|value| *value >= 0.65));
        let composition = anime.tags.get("general").is_some_and(|tags| {
            [
                "1girl",
                "1boy",
                "2girls",
                "2boys",
                "multiple_girls",
                "multiple_boys",
            ]
            .iter()
            .any(|label| score(tags, label) >= 0.85)
        });
        let original = anime
            .tags
            .get("copyright")
            .is_some_and(|tags| score(tags, "original") >= 0.75);
        if character
            || (composition && (original || top - score(&general.categories, "Anime") < 2.0))
        {
            return ("Anime", false);
        }
    }
    if matches!(label, "Photography" | "Paintings")
        && top - score(&general.categories, "Paintings") < 0.65
        && DETAILS.iter().any(|(category, label, _)| {
            *category == "Paintings" && score(&general.details, label) >= top + 0.8
        })
    {
        return ("Paintings", false);
    }
    (label, margin < 0.65)
}

pub fn primary_category(result: &Classification) -> &str {
    category(result).0
}

pub fn content_rating(result: &Classification, category: &str) -> Rating {
    if let Some(confirmed) = result.confirmed_rating {
        return confirmed;
    }
    if result
        .wallhaven
        .as_ref()
        .is_some_and(|source| matches!(source.purity.as_str(), "sketchy" | "nsfw"))
    {
        return Rating::Sensitive;
    }
    let hints = result.general.as_ref().map(|g| {
        (
            score(&g.attributes, "safe"),
            score(&g.attributes, "sensitive"),
        )
    });
    if category == "Anime" {
        if result.marqo_nsfw.is_some_and(|score| score >= 0.85) {
            return Rating::Sensitive;
        }
        if let Some(scores) = result.anime.as_ref().and_then(|a| a.tags.get("rating")) {
            let general = score(scores, "rating:g");
            let unsafe_score = score(scores, "rating:q").max(score(scores, "rating:e"));
            let suggestive = score(scores, "rating:s");
            if unsafe_score >= 0.55 {
                return Rating::Sensitive;
            }
            if general >= 0.65
                && unsafe_score < 0.30
                && suggestive < 0.30
                && result.marqo_nsfw.is_none_or(|score| score <= 0.15)
                && hints.is_none_or(|(safe, sensitive)| sensitive < -3.0 || sensitive - safe < 2.0)
            {
                return Rating::Safe;
            }
            // A Wallhaven SFW label can corroborate decisive anime ratings
            // when Marqo is near its midpoint and SigLIP favors safe.
            if general >= 0.90
                && ["rating:q", "rating:e", "rating:s"]
                    .iter()
                    .all(|label| (0.0..=0.10).contains(&score(scores, label)))
                && result.marqo_nsfw.is_some_and(|score| score <= 0.65)
                && hints.is_some_and(|(safe, sensitive)| {
                    safe.is_finite() && sensitive.is_finite() && safe > sensitive
                })
                && result
                    .wallhaven
                    .as_ref()
                    .is_some_and(|source| source.purity == "sfw")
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

fn ranked_tags<'a>(anime: Option<&'a Anime>, group: &str) -> Vec<(&'a str, f32)> {
    let mut matched: Vec<_> = anime
        .and_then(|anime| anime.tags.get(group))
        .into_iter()
        .flat_map(|scores| scores.iter())
        .map(|(name, score)| (name.as_str(), *score))
        .collect();
    matched.sort_by(|a, b| b.1.total_cmp(&a.1));
    matched
}

fn winning_tag<'a>(ranked: &[(&'a str, f32)], confidence: f32, margin: f32) -> Option<&'a str> {
    let &(name, score) = ranked.first()?;
    (score >= confidence
        && ranked
            .get(1)
            .is_none_or(|(_, second)| score - second >= margin))
    .then_some(name)
}

pub fn needs_identity_fallback(result: &Classification) -> bool {
    if primary_category(result) != "Anime" || result.anime.is_none() {
        return false;
    }
    if result
        .identity
        .as_ref()
        .is_some_and(|identity| identity.character.is_some() || identity.franchise == "original")
    {
        return false;
    }
    let primary = winning_tag(&ranked_tags(result.anime.as_ref(), "copyright"), 0.65, 0.12);
    if result
        .identity
        .as_ref()
        .is_some_and(|identity| Some(identity.franchise.as_str()) != primary)
    {
        return true;
    }
    match primary {
        None => true,
        Some("original") => false,
        Some(_) => ranked_tags(result.anime.as_ref(), "character")
            .first()
            .is_none_or(|(_, score)| *score < 0.55),
    }
}

fn camie_franchise(result: &Classification) -> Option<&str> {
    winning_tag(
        &ranked_tags(result.fallback_anime.as_ref(), "copyright"),
        0.78,
        0.18,
    )
    .filter(|&name| name != "original")
}

pub fn needs_identity_references(result: &Classification) -> bool {
    result.identity.is_none()
        && needs_identity_fallback(result)
        && winning_tag(&ranked_tags(result.anime.as_ref(), "copyright"), 0.65, 0.12).is_none()
        && camie_franchise(result).is_none()
}

fn anime_path(result: &Classification, directory: &mut PathBuf) -> Option<String> {
    let characters = ranked_tags(result.anime.as_ref(), "character");
    let primary = winning_tag(&ranked_tags(result.anime.as_ref(), "copyright"), 0.65, 0.12);
    let fallback = camie_franchise(result);
    let hint = result.identity.as_ref();
    let trusted = hint.filter(|identity| identity.origin != Origin::References);
    let identity = trusted
        .map(|identity| identity.franchise.as_str())
        .or(primary)
        .or(fallback)
        .or(hint.map(|identity| identity.franchise.as_str()));
    let supplied_character = hint.and_then(|identity| identity.character.as_deref());
    let top_name = supplied_character
        .or_else(|| {
            characters
                .first()
                .filter(|(_, score)| *score >= 0.55 && (hint.is_none() || primary == identity))
                .map(|(name, _)| *name)
                .or_else(|| {
                    if identity.is_none() || fallback != identity {
                        return None;
                    }
                    winning_tag(
                        &ranked_tags(result.fallback_anime.as_ref(), "character"),
                        0.82,
                        0.20,
                    )
                })
        })
        .map(folder);
    let first = characters
        .first()
        .map(|(_, score)| *score)
        .unwrap_or_default();
    let cutoff = (first * 0.55).max(0.55);
    let unique: std::collections::BTreeSet<_> = characters
        .iter()
        .filter(|(_, score)| *score >= cutoff)
        .map(|(name, _)| folder(name))
        .collect();
    let franchise = identity.filter(|&name| name != "original");
    let original = identity == Some("original");
    if let Some(franchise) = franchise {
        directory.push(folder(franchise));
    } else {
        directory.push(if original {
            "Original-Characters"
        } else {
            "Unknown"
        });
    }
    if supplied_character.is_none() && (hint.is_none() || primary == identity) && unique.len() > 1 {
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

pub fn route(result: &Classification, width: u32, height: u32) -> Route {
    let (category, ambiguous) = category(result);
    let rating = content_rating(result, category);
    let suitability = suitability(result, width, height);
    let needs_category_review = ambiguous || result.review_reason.is_some();
    let reason = result
        .review_reason
        .clone()
        .or_else(|| ambiguous.then(|| "ambiguous category".into()))
        .or_else(|| (rating == Rating::Uncertain).then(|| "uncertain content rating".into()));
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

    if needs_category_review {
        directory = "Review".into();
    }
    if rating == Rating::Sensitive {
        directory.push("NSFW");
    } else if rating == Rating::Uncertain && !needs_category_review {
        directory.push("Unrated");
    }
    if !needs_category_review {
        match suitability {
            Use::Avatar => directory.push("Avatars"),
            Use::Mobile => directory.push("Mobile"),
            Use::Portrait => directory.push("Portraits"),
            Use::LowResolution => directory.push("Low-Resolution"),
            _ => (),
        }
    }

    let (subject, setting) = describe(result, detail.as_deref());
    let first = character.unwrap_or_else(|| slug(&subject, "_", 4, 42).to_lowercase());
    let second = slug(&setting, "_", 5, 48).to_lowercase();
    let color = result
        .general
        .as_ref()
        .map_or("", |general| general.color.as_str());
    let category_name = match category {
        "Anime" => "illustration",
        "Nature" => "landscape",
        "Paintings" => "painting",
        "Photography" => "photograph",
        "Abstract" => "abstract_art",
        _ => "wallpaper",
    };
    let fallback = source_name(result).unwrap_or_else(|| {
        detail.as_deref().map_or_else(
            || category_name.to_owned(),
            |name| slug(name, "_", 4, 48).to_lowercase(),
        )
    });
    let mut parts: Vec<_> = [first, second]
        .into_iter()
        .filter(|part| !part.is_empty())
        .collect();
    parts.dedup();
    if parts.is_empty() {
        parts.push(fallback);
    }
    let generic = parts.len() == 1;
    if generic && !color.is_empty() {
        parts.insert(0, color.to_owned());
    }
    let name = parts.join("_");
    let name_qualifier = (!generic && !color.is_empty()).then(|| color.to_owned());
    let desktop = rating == Rating::Safe && reason.is_none() && suitability == Use::Desktop;
    Route {
        category: category.into(),
        detail,
        rating,
        directory,
        name,
        name_qualifier,
        suitability,
        desktop,
        review_reason: reason,
    }
}

pub const SEMANTICS: &[(&str, &str, &str, &[&str])] = &[
    (
        "environment",
        "train",
        "the interior of a train or subway carriage",
        &["train", "train_interior"],
    ),
    (
        "environment",
        "alley",
        "a narrow alley between buildings",
        &["alley"],
    ),
    (
        "environment",
        "shrine",
        "a Japanese shrine or temple",
        &["shrine", "torii"],
    ),
    (
        "environment",
        "street",
        "a street with buildings or pedestrians",
        &["street"],
    ),
    (
        "environment",
        "cafe",
        "the interior of a cafe or restaurant",
        &["cafe", "restaurant"],
    ),
    (
        "environment",
        "bedroom",
        "a bedroom with a bed",
        &["bedroom", "bed"],
    ),
    (
        "environment",
        "classroom",
        "a school classroom with desks",
        &["classroom"],
    ),
    (
        "environment",
        "ruins",
        "ancient ruins or ruined buildings",
        &["ruins"],
    ),
    (
        "environment",
        "snowy_town",
        "a town or village covered in snow",
        &["snowy_street"],
    ),
    (
        "environment",
        "river",
        "a river winding through a landscape",
        &["river"],
    ),
    (
        "environment",
        "bridge",
        "a bridge over a river or road",
        &["bridge"],
    ),
    (
        "environment",
        "hills",
        "rolling hills or grassy fields",
        &["hill", "grassland"],
    ),
    (
        "environment",
        "flower_field",
        "a wide field of flowers",
        &["flower_field"],
    ),
    (
        "environment",
        "waterfall",
        "a waterfall flowing over a cliff",
        &["waterfall"],
    ),
    (
        "environment",
        "library",
        "a library lined with bookshelves",
        &["library", "bookshelf"],
    ),
    (
        "environment",
        "concert",
        "a concert stage with instruments and lights",
        &["stage", "concert"],
    ),
    (
        "subject",
        "guitarist",
        "a person playing an electric guitar",
        &["electric_guitar", "playing_guitar"],
    ),
    (
        "subject",
        "swordswoman",
        "a woman holding a sword",
        &["holding_sword"],
    ),
    (
        "subject",
        "reader",
        "a person reading a book",
        &["reading", "reading_book"],
    ),
    (
        "subject",
        "portrait",
        "a close-up portrait of a person",
        &["face_focus", "portrait"],
    ),
    (
        "subject",
        "duo",
        "two people together",
        &["2girls", "2boys"],
    ),
    (
        "subject",
        "knight",
        "a knight wearing armor",
        &["armor", "knight"],
    ),
    (
        "subject",
        "ship",
        "a ship or boat on the water",
        &["ship", "boat"],
    ),
    (
        "subject",
        "blossoms",
        "a tree covered in pink cherry blossoms",
        &["cherry_blossoms"],
    ),
    (
        "subject",
        "lanterns",
        "glowing lanterns",
        &["lantern", "paper_lantern"],
    ),
    (
        "subject",
        "car",
        "a car in the foreground",
        &["car", "sports_car"],
    ),
    (
        "subject",
        "train",
        "a railway train seen from outside",
        &["train"],
    ),
    (
        "subject",
        "butterflies",
        "butterflies in the foreground",
        &["butterfly"],
    ),
    (
        "lighting",
        "golden_hour",
        "the warm light of golden hour",
        &["golden_hour"],
    ),
    (
        "lighting",
        "backlit",
        "a subject with bright backlighting",
        &["backlighting"],
    ),
    (
        "lighting",
        "overcast",
        "an overcast sky and soft gray light",
        &["overcast"],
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
    (
        "subject",
        "rider",
        "a mounted rider on a horse in the distance",
        &["riding_horse"],
    ),
    (
        "subject",
        "horse",
        "a horse as the main subject",
        &["horse"],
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
    if let Some(source) = &result.wallhaven {
        let mut matches = entries.clone().filter(|(_, label, _, aliases)| {
            !label.is_empty()
                && (source.has_tag(label) || aliases.iter().any(|key| source.has_tag(key)))
        });
        if let Some((_, label, _, _)) = matches.next()
            && matches.all(|(_, other, _, _)| label == other)
        {
            return label;
        }
    }
    let mut generic_tag = "";
    if use_anime && let Some(tags) = result.anime.as_ref().and_then(|a| a.tags.get("general")) {
        let matched = entries
            .clone()
            .filter(|(_, label, ..)| !label.is_empty())
            .filter_map(|(_, label, _, keys)| {
                // Generic count tags are weaker naming evidence than visible objects.
                let highest = keys
                    .iter()
                    .map(|key| {
                        let weight =
                            if matches!(*key, "1girl" | "1boy" | "solo" | "indoors" | "sky") {
                                0.72
                            } else {
                                1.0
                            };
                        score(tags, key) * weight
                    })
                    .fold(f32::NEG_INFINITY, f32::max);
                (highest >= 0.45).then_some((*label, highest))
            })
            .max_by(|a, b| a.1.total_cmp(&b.1));
        if let Some((label, _)) = matched {
            if !matches!(label, "room" | "sky" | "person" | "girl") {
                return label;
            }
            generic_tag = label;
        }
    }
    let Some(general) = &result.general else {
        return generic_tag;
    };
    confident_semantic(
        general,
        group,
        |label| label,
        if generic_tag.is_empty() { -9.0 } else { -7.0 },
    )
    .unwrap_or(generic_tag)
}

fn source_name(result: &Classification) -> Option<String> {
    let source = result.wallhaven.as_ref()?;
    let title = source.title.as_deref()?.split('|').next()?;
    let words = title
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|word| {
            word.chars().any(char::is_alphabetic)
                && !word.eq_ignore_ascii_case(&source.id)
                && ![
                    "wallhaven",
                    "wallhavencc",
                    "wallpaper",
                    "wallpapers",
                    "wall",
                    "here",
                ]
                .iter()
                .any(|generic| word.eq_ignore_ascii_case(generic))
                && !word.chars().any(|ch| ch.is_ascii_digit())
        })
        .collect::<Vec<_>>();
    (words.len() >= 2).then(|| slug(&words.join(" "), "_", 6, 64).to_lowercase())
}

fn confident_semantic(
    general: &General,
    group: &str,
    label_for: impl Fn(&'static str) -> &'static str,
    floor: f32,
) -> Option<&'static str> {
    let mut labels = BTreeMap::<&str, f32>::new();
    for (_, label, prompt, _) in SEMANTICS.iter().filter(|(kind, ..)| *kind == group) {
        if let Some(value) = general.semantic.get(*prompt) {
            labels
                .entry(label_for(label))
                .and_modify(|best| *best = best.max(*value))
                .or_insert(*value);
        }
    }
    let mut ranked: Vec<_> = labels.into_iter().collect();
    ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
    match ranked.as_slice() {
        [(label, score), (_, runner_up), ..]
            if !label.is_empty() && *score >= floor && score - runner_up >= 0.6 =>
        {
            Some(label)
        }
        _ => None,
    }
}

pub fn name_details(result: &Classification, category: &str) -> Vec<&'static str> {
    let anime = category == "Anime";
    let mut environment = semantic(result, "environment", anime);
    if environment.is_empty()
        && let Some(general) = &result.general
    {
        // Street and alley can have nearly tied scores for the same scene.
        // Use the broader name if the two beat other settings together.
        environment = confident_semantic(
            general,
            "environment",
            |label| if label == "alley" { "street" } else { label },
            -8.0,
        )
        .unwrap_or_default();
    }
    let mut details = vec![environment, semantic(result, "lighting", anime)];
    if anime {
        let tags = result.anime.as_ref().and_then(|a| a.tags.get("general"));
        details.extend(
            [
                "blue_dress",
                "red_dress",
                "white_dress",
                "black_dress",
                "kimono",
                "school_uniform",
                "reading",
                "walking",
                "sitting",
                "standing",
                "outdoors",
                "indoors",
            ]
            .into_iter()
            .filter(|tag| {
                tags.is_some_and(|tags| score(tags, tag) >= 0.65)
                    || result
                        .wallhaven
                        .as_ref()
                        .is_some_and(|source| source.has_tag(tag))
            }),
        );
    }
    details.push(mood(result));
    details.retain(|detail| !detail.is_empty());
    details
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

pub fn mood(result: &Classification) -> &'static str {
    semantic(result, "mood", false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wallhaven_tags_supply_scene_and_anime_category_without_marking_it_safe() {
        let mut result = Classification {
            general: Some(General {
                categories: [("Other".into(), -1.0), ("Anime".into(), -6.0)].into(),
                color: "pink".into(),
                ..Default::default()
            }),
            wallhaven: Some(Source {
                id: "abc123".into(),
                category: "anime".into(),
                purity: "sfw".into(),
                title: None,
                tags: vec!["1girl".into(), "bed".into(), "School Uniform".into()],
                identity: None,
            }),
            ..Default::default()
        };
        let routed = route(&result, 1920, 1080);
        assert_eq!(routed.category, "Anime");
        assert_eq!(routed.name, "girl_bedroom");
        assert!(name_details(&result, "Anime").contains(&"school_uniform"));
        assert_eq!(routed.rating, Rating::Uncertain);
        assert!(!routed.desktop);

        result.wallhaven.as_mut().unwrap().purity = "sketchy".into();
        let routed = route(&result, 1920, 1080);
        assert_eq!(routed.rating, Rating::Sensitive);
        assert!(routed.directory.ends_with("NSFW"));
    }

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
        let route = route(&result, 900, 1000);
        assert_eq!(route.name, "miku_moonlight");
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku/NSFW/Avatars")
        );
        assert!(!route.desktop);
    }

    #[test]
    fn keeps_uncertain_anime_in_its_category() {
        let result = anime(&[("rating:q", 0.46), ("rating:g", 0.40)]);
        let route = route(&result, 1920, 1080);
        assert_eq!(route.rating, Rating::Uncertain);
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku/Unrated")
        );
        assert!(!route.desktop);
    }

    #[test]
    fn marqo_can_flag_anime_and_a_disagreement_stays_unrated() {
        let mut result = anime(&[("rating:g", 0.95), ("rating:s", 0.04)]);
        result.marqo_nsfw = Some(0.89);
        assert_eq!(route(&result, 1920, 1080).rating, Rating::Sensitive);
        result.marqo_nsfw = Some(0.42);
        assert_eq!(route(&result, 1920, 1080).rating, Rating::Uncertain);
        result.marqo_nsfw = Some(0.08);
        assert_eq!(route(&result, 1920, 1080).rating, Rating::Safe);
        result.confirmed_rating = Some(Rating::Sensitive);
        assert_eq!(route(&result, 1920, 1080).rating, Rating::Sensitive);
    }

    #[test]
    fn wallhaven_sfw_can_resolve_a_borderline_marqo_score() {
        let mut result = anime(&[
            ("rating:g", 0.952),
            ("rating:s", 0.073),
            ("rating:q", 0.0024),
            ("rating:e", 0.00014),
        ]);
        result.general.as_mut().unwrap().attributes =
            [("safe".into(), -6.50), ("sensitive".into(), -6.90)].into();
        result.marqo_nsfw = Some(0.586);
        assert_eq!(content_rating(&result, "Anime"), Rating::Uncertain);

        result.wallhaven = Some(Source {
            id: "mlzoy1".into(),
            category: "anime".into(),
            purity: "sfw".into(),
            title: None,
            tags: vec![],
            identity: None,
        });
        let routed = route(&result, 1920, 1080);
        assert_eq!(routed.rating, Rating::Safe);
        assert!(routed.desktop);

        result.marqo_nsfw = Some(0.75);
        assert_eq!(content_rating(&result, "Anime"), Rating::Uncertain);
        result.marqo_nsfw = Some(0.89);
        assert_eq!(content_rating(&result, "Anime"), Rating::Sensitive);
        result.marqo_nsfw = Some(0.586);

        let scores = result
            .anime
            .as_mut()
            .unwrap()
            .tags
            .get_mut("rating")
            .unwrap();
        scores.insert("rating:s".into(), 0.17);
        assert_eq!(content_rating(&result, "Anime"), Rating::Uncertain);
        let scores = result
            .anime
            .as_mut()
            .unwrap()
            .tags
            .get_mut("rating")
            .unwrap();
        scores.insert("rating:s".into(), 0.073);
        result
            .general
            .as_mut()
            .unwrap()
            .attributes
            .insert("sensitive".into(), -5.50);
        assert_eq!(content_rating(&result, "Anime"), Rating::Uncertain);
        result
            .general
            .as_mut()
            .unwrap()
            .attributes
            .insert("sensitive".into(), -6.90);
        result.wallhaven.as_mut().unwrap().purity = "sketchy".into();
        assert_eq!(content_rating(&result, "Anime"), Rating::Sensitive);
    }

    #[test]
    fn secondary_identity_requires_a_clear_result_and_respects_primary() {
        let mut result = anime(&[("rating:g", 0.95)]);
        let fallback = Anime {
            tags: [
                (
                    "copyright".into(),
                    [("zenless_zone_zero".into(), 0.91)].into(),
                ),
                ("character".into(), [("zhu_yuan".into(), 0.91)].into()),
            ]
            .into(),
        };
        result.fallback_anime = Some(fallback);
        assert!(!needs_identity_fallback(&result));
        assert_eq!(
            route(&result, 1920, 1080).directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku")
        );
        let primary = result.anime.as_mut().unwrap();
        primary.tags.remove("copyright");
        primary.tags.remove("character");
        assert!(needs_identity_fallback(&result));
        assert_eq!(
            route(&result, 1920, 1080).directory,
            PathBuf::from("Anime/Zenless-Zone-Zero/Zhu-Yuan")
        );
        let tags = &mut result.fallback_anime.as_mut().unwrap().tags;
        tags.get_mut("copyright")
            .unwrap()
            .insert("honkai".into(), 0.86);
        assert_eq!(
            route(&result, 1920, 1080).directory,
            PathBuf::from("Anime/Unknown")
        );
    }

    #[test]
    fn suggestive_score_alone_is_unrated() {
        let result = anime(&[
            ("rating:s", 0.79),
            ("rating:g", 0.20),
            ("rating:q", 0.004),
            ("rating:e", 0.0002),
        ]);
        let route = route(&result, 1920, 1080);
        assert_eq!(route.rating, Rating::Uncertain);
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku/Unrated")
        );
        assert_eq!(
            route.review_reason.as_deref(),
            Some("uncertain content rating")
        );
    }

    #[test]
    fn unrecognized_sensitive_anime_uses_shared_folder() {
        let mut result = anime(&[("rating:e", 0.95), ("rating:g", 0.01)]);
        if let Some(anime) = &mut result.anime {
            anime.tags.insert(
                "copyright".into(),
                [("original".into(), 0.71), ("honkai_(series)".into(), 0.70)].into(),
            );
            anime
                .tags
                .insert("character".into(), [("hatsune_miku".into(), 0.31)].into());
        }
        let route = route(&result, 1920, 1080);
        assert_eq!(route.directory, PathBuf::from("Anime/Unknown/NSFW"));
        assert!(!route.desktop);
    }

    #[test]
    fn uncertain_rating_with_ambiguous_category_stays_in_review() {
        let mut result = Classification::default();
        result.general = Some(General {
            categories: [("Paintings".into(), -3.0), ("Photography".into(), -3.1)].into(),
            ..Default::default()
        });
        let route = route(&result, 1920, 1080);
        assert_eq!(route.directory, PathBuf::from("Review"));
        assert_eq!(route.review_reason.as_deref(), Some("ambiguous category"));
        assert!(!route.desktop);
    }

    #[test]
    fn landscape_with_reliable_rating_is_eligible() {
        let result = anime(&[
            ("rating:g", 0.99),
            ("rating:s", 0.02),
            ("rating:q", 0.01),
            ("rating:e", 0.01),
        ]);
        let route = route(&result, 1920, 1080);
        assert!(route.desktop);
        assert_eq!(
            route.directory,
            PathBuf::from("Anime/Vocaloid/Hatsune-Miku")
        );
    }
}
