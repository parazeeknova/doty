use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::{Index, Result, checked};

#[derive(Clone, Copy, PartialEq, Eq)]
struct Version {
    major: u64,
    minor: u64,
    patch: u64,
}

impl Version {
    fn parse(text: &str) -> Result<Self> {
        let trimmed = text.trim();
        let mut parts = trimmed.split('.');
        let (Some(major), Some(minor), Some(patch), None) =
            (parts.next(), parts.next(), parts.next(), parts.next())
        else {
            return Err(format!("invalid unified version '{trimmed}' (expected X.Y.Z)").into());
        };
        Ok(Self {
            major: major
                .parse()
                .map_err(|_| format!("invalid major version in '{trimmed}'"))?,
            minor: minor
                .parse()
                .map_err(|_| format!("invalid minor version in '{trimmed}'"))?,
            patch: patch
                .parse()
                .map_err(|_| format!("invalid patch version in '{trimmed}'"))?,
        })
    }

    fn bump(mut self) -> Self {
        self.patch += 1;
        if self.patch >= 10 {
            self.patch = 0;
            self.minor += 1;
        }
        if self.minor >= 10 {
            self.minor = 0;
            self.major += 1;
        }
        self
    }

    fn format(self) -> String {
        format!("{}.{}.{}", self.major, self.minor, self.patch)
    }
}

fn blob_bytes(oid: &[u8]) -> Result<Vec<u8>> {
    let spec = String::from_utf8_lossy(oid);
    Ok(checked(
        Command::new("git").args(["cat-file", "blob", spec.trim()]),
        None,
    )?
    .stdout)
}

fn head_version() -> Result<Option<Version>> {
    let output = Command::new("git")
        .args(["cat-file", "-p", "HEAD:VERSION"])
        .output()?;
    if !output.status.success() {
        return Ok(None);
    }
    let text = String::from_utf8(output.stdout)?;
    Ok(Some(Version::parse(&text)?))
}

fn is_version_assignment(trimmed: &str) -> bool {
    trimmed
        .strip_prefix("version")
        .is_some_and(|rest| rest.trim_start().starts_with('='))
}

fn sync_cargo_toml(bytes: &[u8], version: &str) -> Result<Vec<u8>> {
    let text = std::str::from_utf8(bytes)?;
    let mut out = String::with_capacity(text.len());
    let mut in_package = false;
    let mut replaced = false;

    for line in text.split_inclusive('\n') {
        let (body, ending) = if let Some(stripped) = line.strip_suffix('\n') {
            (stripped, "\n")
        } else {
            (line, "")
        };
        let trimmed = body.trim();
        if trimmed.starts_with('[') {
            in_package = trimmed == "[package]";
        } else if in_package && !replaced && is_version_assignment(trimmed) {
            out.push_str(&format!("version = \"{version}\"{ending}"));
            replaced = true;
            continue;
        }
        out.push_str(line);
    }

    if !replaced {
        return Err("missing [package] version in Cargo.toml".into());
    }
    Ok(out.into_bytes())
}

fn sync_cargo_lock(bytes: &[u8], packages: &[&str], version: &str) -> Result<Vec<u8>> {
    let text = std::str::from_utf8(bytes)?;
    let mut out = String::with_capacity(text.len());
    let mut in_pkg = false;
    let mut matched_pkg = false;
    let mut seen = BTreeSet::new();

    for line in text.split_inclusive('\n') {
        let (body, ending) = if let Some(stripped) = line.strip_suffix('\n') {
            (stripped, "\n")
        } else {
            (line, "")
        };
        let trimmed = body.trim();
        if trimmed == "[[package]]" {
            in_pkg = true;
            matched_pkg = false;
        } else if trimmed.starts_with('[') {
            in_pkg = false;
            matched_pkg = false;
        } else if in_pkg {
            if let Some(rest) = trimmed.strip_prefix("name")
                && let Some(val) = rest.trim_start().strip_prefix('=')
            {
                let name = val.trim().trim_matches('"');
                if packages.contains(&name) {
                    matched_pkg = true;
                    seen.insert(name.to_string());
                }
            } else if matched_pkg && is_version_assignment(trimmed) {
                out.push_str(&format!("version = \"{version}\"{ending}"));
                matched_pkg = false;
                continue;
            }
        }
        out.push_str(line);
    }

    if seen.len() != packages.len() {
        return Err(format!(
            "missing expected package entries in Cargo.lock (expected {})",
            packages.join(", ")
        )
        .into());
    }
    Ok(out.into_bytes())
}

enum TargetKind {
    VersionFile,
    CargoToml,
    CargoLock(&'static [&'static str]),
}

const TARGETS: &[(&str, TargetKind)] = &[
    ("VERSION", TargetKind::VersionFile),
    ("apos/Cargo.toml", TargetKind::CargoToml),
    (
        "apos/notifications/helpers/Cargo.toml",
        TargetKind::CargoToml,
    ),
    (
        "apos/Cargo.lock",
        TargetKind::CargoLock(&["apos", "apos_notification_helpers"]),
    ),
    (
        "modules/features/wm/caret-suggestions/Cargo.toml",
        TargetKind::CargoToml,
    ),
    (
        "modules/features/wm/caret-suggestions/Cargo.lock",
        TargetKind::CargoLock(&["apos-caret"]),
    ),
];

fn update_target(kind: &TargetKind, bytes: &[u8], version: &str) -> Result<Vec<u8>> {
    match kind {
        TargetKind::VersionFile => Ok(format!("{version}\n").into_bytes()),
        TargetKind::CargoToml => sync_cargo_toml(bytes, version),
        TargetKind::CargoLock(packages) => sync_cargo_lock(bytes, packages, version),
    }
}

pub fn apply(
    check: bool,
    snapshot: &Path,
    entries: &Index,
    originals: &mut BTreeMap<PathBuf, Vec<u8>>,
    fixes: &mut BTreeMap<PathBuf, Vec<u8>>,
) -> Result<Option<String>> {
    let version_path = Path::new("VERSION");
    let Some(version_entry) = entries.get(version_path) else {
        return Ok(None);
    };

    let staged_bytes = if originals.contains_key(version_path) {
        fs::read(snapshot.join(version_path))?
    } else {
        blob_bytes(&version_entry.oid)?
    };
    let staged_version = Version::parse(&String::from_utf8(staged_bytes.clone())?)?;
    let target_version = if check {
        staged_version
    } else if head_version()? == Some(staged_version) {
        staged_version.bump()
    } else {
        staged_version
    };
    let version_str = target_version.format();

    let mut changed_any = false;
    for (rel, kind) in TARGETS {
        let path = PathBuf::from(rel);
        let Some(entry) = entries.get(&path) else {
            continue;
        };
        let current = if originals.contains_key(&path) {
            fs::read(snapshot.join(&path))?
        } else {
            blob_bytes(&entry.oid)?
        };
        let updated = update_target(kind, &current, &version_str)?;
        if check {
            if updated != current {
                return Err(format!(
                    "{rel} version does not match VERSION ({version_str}). Sync before committing."
                )
                .into());
            }
            continue;
        }
        if updated == current {
            continue;
        }

        originals.entry(path.clone()).or_insert(current);
        let snap_file = snapshot.join(&path);
        if let Some(parent) = snap_file.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&snap_file, &updated)?;
        fixes.insert(path, updated);
        changed_any = true;
    }

    Ok(changed_any.then_some(version_str))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bumps_decimal_rollover_like_0_0_9_and_0_9_9() {
        let mut current = Version::parse("0.0.1").unwrap();
        let mut seen = vec![current.format()];
        for _ in 0..100 {
            current = current.bump();
            seen.push(current.format());
        }
        assert_eq!(seen[1], "0.0.2");
        assert_eq!(seen[8], "0.0.9");
        assert_eq!(seen[9], "0.1.0");
        assert_eq!(seen[10], "0.1.1");
        assert_eq!(seen[98], "0.9.9");
        assert_eq!(seen[99], "1.0.0");
        assert_eq!(seen[100], "1.0.1");
    }

    #[test]
    fn syncs_cargo_toml_without_touching_dependencies() {
        let input = b"[package]\nname = \"apos\"\nversion = \"0.0.1\"\nedition = \"2024\"\n\n[dependencies]\nversion = \"9.9.9\"\nserde = { version = \"1.0.228\" }\n";
        let output = sync_cargo_toml(input, "0.0.2").unwrap();
        let text = std::str::from_utf8(&output).unwrap();
        assert!(text.contains("name = \"apos\"\nversion = \"0.0.2\""));
        assert!(text.contains("version = \"9.9.9\""));
        assert!(text.contains("serde = { version = \"1.0.228\" }"));
    }

    #[test]
    fn syncs_cargo_lock_packages_only() {
        let input = b"[[package]]\nname = \"apos\"\nversion = \"0.0.1\"\n\n[[package]]\nname = \"other\"\nversion = \"0.0.1\"\n\n[[package]]\nname = \"apos_notification_helpers\"\nversion = \"0.0.1\"\n";
        let output =
            sync_cargo_lock(input, &["apos", "apos_notification_helpers"], "0.1.0").unwrap();
        let text = std::str::from_utf8(&output).unwrap();
        assert!(text.contains("name = \"apos\"\nversion = \"0.1.0\""));
        assert!(text.contains("name = \"other\"\nversion = \"0.0.1\""));
        assert!(text.contains("name = \"apos_notification_helpers\"\nversion = \"0.1.0\""));
    }
}
