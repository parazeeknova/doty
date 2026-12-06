use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use serde::Serialize;

#[derive(Serialize)]
struct PresetEntry {
    name: String,
    path: String,
    colors: BTreeMap<String, String>,
}

fn parse_preset(path: &Path) -> Option<PresetEntry> {
    let content = fs::read_to_string(path).ok()?;
    let value: toml::Value = toml::from_str(&content).ok()?;
    let colors_table = value.get("colors")?.as_table()?;
    let mut colors: BTreeMap<String, String> = BTreeMap::new();
    for (key, val) in colors_table {
        if let Some(s) = val.as_str() {
            colors.insert(key.clone(), s.to_string());
        }
    }
    let stem = path.file_stem()?.to_string_lossy();
    let name = value
        .get("id")
        .and_then(toml::Value::as_str)
        .unwrap_or(&stem);
    Some(PresetEntry {
        name: name.to_owned(),
        path: path.to_string_lossy().to_string(),
        colors,
    })
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let dir = wabi::presets_dir();
    let files = fs::read_dir(&dir).map_err(|err| {
        std::io::Error::new(
            err.kind(),
            format!("Could not read {}: {err}", dir.display()),
        )
    })?;
    let mut entries: Vec<PresetEntry> = files
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| {
            path.extension()
                .is_some_and(|extension| extension == "toml")
        })
        .filter_map(|path| parse_preset(&path))
        .collect();
    entries.sort_by(|a, b| a.name.cmp(&b.name));
    println!("{}", serde_json::to_string(&entries)?);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preset_id_can_keep_its_original_spelling() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("one_dark.toml");
        fs::write(
            &path,
            "id = \"one-dark\"\n[colors]\nsurface = \"#282c34\"\n",
        )
        .unwrap();

        let preset = parse_preset(&path).unwrap();
        assert_eq!(preset.name, "one-dark");
        assert_eq!(preset.colors["surface"], "#282c34");
    }
}
