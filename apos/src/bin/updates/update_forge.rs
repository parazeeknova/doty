use serde::Deserialize;
use std::fs;
use std::path::Path;
use std::process::Command;

use apos::command::{github_release_asset, run_cmd};
use apos::state_file::atomic_write;

const REPOSITORY: &str = "0xtlt/forge";
const DEVSHELL_NIX: &str = "modules/devshell/default.nix";

#[derive(Deserialize)]
struct GitHubRelease {
    tag_name: String,
}

#[derive(Deserialize)]
struct ForgeManifest {
    rustc_toolchain: String,
}

fn asset_name(version: &str) -> String {
    format!("forge-v{version}-x86_64-unknown-linux-gnu.tar.gz")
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

fn latest_release() -> Option<String> {
    let api = format!("https://api.github.com/repos/{REPOSITORY}/releases/latest");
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
            &api,
        ],
    )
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
    let json = run_cmd(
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
            &url,
        ],
    )?;
    serde_json::from_str::<ForgeManifest>(&json)
        .ok()
        .map(|manifest| manifest.rustc_toolchain)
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
    let current_hash =
        extract_field(block, "hash = \"", "\";").ok_or("Could not parse Forge hash")?;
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

    if let Some(required_rustc) = release_rustc_toolchain(&latest_ver)
        && !block.contains(&format!("-{required_rustc}-x86_64-unknown-linux-gnu"))
    {
        eprintln!(
            "Forge {latest_ver} requires rustc {required_rustc}; keeping {current_ver} until rustDist is updated."
        );
        return Ok(());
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

    let updated_tail = block
        .replacen(
            &format!("version = \"{current_ver}\";"),
            &format!("version = \"{latest_ver}\";"),
            1,
        )
        .replacen(
            &format!("hash = \"{current_hash}\";"),
            &format!("hash = \"{new_hash}\";"),
            1,
        );
    if updated_tail == block {
        return Err("Failed to update forge block in devshell/default.nix".into());
    }
    let updated = format!("{}{}", &content[..start], updated_tail);
    atomic_write(path, updated.as_bytes())?;
    println!("Updated Forge from {current_ver} to {latest_ver}");
    Ok(())
}
