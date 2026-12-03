use std::ffi::OsString;
use std::io::Read;
use std::path::Path;

use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Origin {
    Confirmed,
    SourceTags,
    References,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
pub struct Identity {
    pub franchise: String,
    pub character: Option<String>,
    pub origin: Origin,
}

impl Identity {
    pub fn new(franchise: &str, character: Option<&str>, origin: Origin) -> Result<Self> {
        let franchise = normalize(franchise)?;
        let character = character.map(normalize).transpose()?;
        Ok(Self {
            franchise,
            character,
            origin,
        })
    }
}

fn normalize(label: &str) -> Result<String> {
    let label = label.trim();
    ensure!(
        !label.is_empty()
            && label.len() <= 96
            && label.chars().any(char::is_alphanumeric)
            && label
                .chars()
                .all(|ch| ch.is_alphanumeric() || matches!(ch, ' ' | '_' | '-' | '(' | ')')),
        "invalid identity label"
    );
    Ok(label.to_lowercase().replace([' ', '-'], "_"))
}

pub fn sidecar(path: &Path) -> Option<Identity> {
    #[derive(Deserialize)]
    struct SourceTags {
        tag_string_copyright: String,
        #[serde(default)]
        tag_string_character: String,
    }
    let mut sidecar = OsString::from(path.as_os_str());
    sidecar.push(".json");
    let file = crate::files::open(Path::new(&sidecar)).ok()?;
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    let tags: SourceTags = serde_json::from_reader(file.take(64 * 1024 + 1)).ok()?;
    let mut franchises = tags.tag_string_copyright.split_whitespace();
    let franchise = franchises.next()?;
    if franchises.next().is_some() {
        return None;
    }
    let mut characters = tags.tag_string_character.split_whitespace();
    let character = characters.next().filter(|_| characters.next().is_none());
    Identity::new(franchise, character, Origin::SourceTags).ok()
}
