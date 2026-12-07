use serde::Deserialize;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::process::Command;

use apos::command::{github_release_asset, run_cmd};
use apos::state_file::atomic_write;

const REPOSITORY: &str = "0xtlt/forge";
const DEVSHELL_NIX: &str = "modules/devshell/default.nix";
const RUST_DIST: &str = "https://static.rust-lang.org/dist";
const TARGET: &str = "x86_64-unknown-linux-gnu";
const RUST_COMPONENTS: &[(&str, &str)] = &[
    ("cargo", "cargo"),
    ("clippy", "clippy-preview"),
    ("rustc", "rustc"),
    ("rust-std", "rust-std"),
    ("rustfmt", "rustfmt-preview"),
];

#[derive(Deserialize)]
struct GitHubRelease {
    tag_name: String,
}

#[derive(Deserialize)]
struct ForgeManifest {
    rustc_toolchain: String,
}

#[derive(Deserialize)]
struct RustManifest {
    date: String,
    pkg: BTreeMap<String, RustComponent>,
}

#[derive(Deserialize)]
struct RustComponent {
    target: BTreeMap<String, RustTarget>,
}

#[derive(Deserialize)]
struct RustTarget {
    xz_url: Option<String>,
    xz_hash: Option<String>,
}

fn asset_name(version: &str) -> String {
    format!("forge-v{version}-{TARGET}.tar.gz")
}

fn version_parts(version: &str) -> Option<[u32; 3]> {
    let mut parts = version.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next()?.parse().ok()?;
    let patch = parts.next()?.parse().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some([major, minor, patch])
}

fn extract_field(block: &str, prefix: &str, suffix: &str) -> Option<String> {
    let start = block.find(prefix)? + prefix.len();
    let end = block[start..].find(suffix)?;
    Some(block[start..start + end].to_owned())
}

fn fetch_text(url: &str) -> Option<String> {
    run_cmd(
        "curl",
        &[
            "--fail",
            "--silent",
            "--location",
            "--retry",
            "2",
            "--connect-timeout",
            "10",
            "--max-time",
            "25",
            url,
        ],
    )
}

fn latest_release() -> Option<String> {
    let api = format!("https://api.github.com/repos/{REPOSITORY}/releases/latest");
    fetch_text(&api)
        .and_then(|json| serde_json::from_str::<GitHubRelease>(&json).ok())
        .and_then(|release| {
            let version = release.tag_name.strip_prefix('v')?;
            version_parts(version)?;
            Some(version.to_owned())
        })
        .or_else(|| github_release_asset(REPOSITORY, "v", "v[0-9]*", asset_name))
}

fn release_rustc_toolchain(version: &str) -> Option<String> {
    let url = format!("https://github.com/{REPOSITORY}/releases/download/v{version}/manifest.json");
    let json = fetch_text(&url)?;
    serde_json::from_str::<ForgeManifest>(&json)
        .ok()
        .map(|manifest| manifest.rustc_toolchain)
}

fn replace_field(block: &mut String, name: &str, value: &str) -> Result<(), String> {
    let prefix = format!("{name} = \"");
    let line = block
        .lines()
        .find(|line| line.trim_start().starts_with(&prefix))
        .ok_or_else(|| format!("Could not parse Forge field {name}"))?;
    let indent = &line[..line.len() - line.trim_start().len()];
    *block = block.replacen(line, &format!("{indent}{prefix}{value}\";"), 1);
    Ok(())
}

fn update_rust_dist(block: &mut String, version: &str) -> Result<(), Box<dyn std::error::Error>> {
    let url = format!("{RUST_DIST}/channel-rust-{version}.toml");
    let content =
        fetch_text(&url).ok_or_else(|| format!("Could not read Rust {version} manifest"))?;
    let manifest: RustManifest = toml::from_str(&content)?;
    for &(name, manifest_name) in RUST_COMPONENTS {
        let package = manifest
            .pkg
            .get(manifest_name)
            .and_then(|component| component.target.get(TARGET))
            .ok_or_else(|| format!("Rust {version} has no {name} for {TARGET}"))?;
        let url = format!(
            "{RUST_DIST}/{}/{name}-{version}-{TARGET}.tar.xz",
            manifest.date
        );
        let hash = package
            .xz_hash
            .as_deref()
            .filter(|hash| hash.len() == 64 && hash.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .filter(|_| package.xz_url.as_deref() == Some(&url))
            .ok_or_else(|| format!("Rust {version} manifest has an invalid {name} archive"))?;
        let sri = run_cmd(
            "nix",
            &[
                "hash",
                "convert",
                "--hash-algo",
                "sha256",
                "--to",
                "sri",
                hash,
            ],
        )
        .ok_or_else(|| format!("Could not convert Rust {name} checksum"))?;
        replace_field(block, name, sri.trim())?;
    }
    replace_field(block, "rustDate", &manifest.date)?;
    replace_field(block, "rustVersion", version)?;
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = Path::new(DEVSHELL_NIX);
    let content = fs::read_to_string(path)?;
    let start = content
        .find("forge = pkgs.stdenv.mkDerivation")
        .ok_or("Could not find forge block in devshell/default.nix")?;
    let block = &content[start..];
    let current_ver =
        extract_field(block, "version = \"", "\";").ok_or("Could not parse Forge version")?;
    let current_parts = version_parts(&current_ver).ok_or("Invalid pinned Forge version")?;

    let Some(latest_ver) = latest_release() else {
        eprintln!("Could not check for Forge releases. Keeping {current_ver}.");
        return Ok(());
    };
    let latest_parts = version_parts(&latest_ver).ok_or("Invalid Forge release version")?;
    if latest_parts <= current_parts {
        println!("Forge {current_ver} is up to date.");
        return Ok(());
    }

    let Some(required_rustc) = release_rustc_toolchain(&latest_ver) else {
        eprintln!(
            "Could not verify the Rust version required by Forge {latest_ver}. Keeping {current_ver}."
        );
        return Ok(());
    };
    if version_parts(&required_rustc).is_none() {
        eprintln!(
            "Forge {latest_ver} requires {required_rustc}. Keeping {current_ver} on the stable toolchain."
        );
        return Ok(());
    }
    let current_rustc = extract_field(block, "rustVersion = \"", "\";")
        .ok_or("Could not parse Forge Rust version")?;
    let mut updated_tail = block.to_owned();
    if current_rustc != required_rustc {
        update_rust_dist(&mut updated_tail, &required_rustc)?;
    }

    let asset = asset_name(&latest_ver);
    let url = format!("https://github.com/{REPOSITORY}/releases/download/v{latest_ver}/{asset}");
    let output = Command::new("nix")
        .args(["store", "prefetch-file", "--json", &url])
        .output()?;
    if !output.status.success() {
        return Err(format!(
            "Could not fetch {asset}: {}",
            String::from_utf8_lossy(&output.stderr)
        )
        .into());
    }
    #[derive(Deserialize)]
    struct Prefetch {
        hash: String,
    }
    let Prefetch { hash: new_hash } = serde_json::from_slice(&output.stdout)?;

    replace_field(&mut updated_tail, "version", &latest_ver)?;
    replace_field(&mut updated_tail, "hash", &new_hash)?;
    let updated = format!("{}{}", &content[..start], updated_tail);
    atomic_write(path, updated.as_bytes())?;
    println!("Updated Forge from {current_ver} to {latest_ver} (Rust {required_rustc})");
    Ok(())
}
