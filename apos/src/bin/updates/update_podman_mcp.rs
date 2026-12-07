use serde::Deserialize;
use std::fs;
use std::path::Path;
use std::process::Command;

use apos::command::{github_release_asset, run_cmd};
use apos::state_file::atomic_write;

const REPOSITORY: &str = "manusa/podman-mcp-server";
const LLMS_NIX: &str = "modules/features/llms/default.nix";

#[derive(Deserialize)]
struct GitHubRelease {
    tag_name: String,
}

fn asset_name(_version: &str) -> String {
    "podman-mcp-server-linux-amd64".to_owned()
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

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = Path::new(LLMS_NIX);
    let content = fs::read_to_string(path)?;
    let start = content
        .find("packages.podman-mcp-server =")
        .ok_or("Could not find podman-mcp-server block in llms/default.nix")?;
    let block = &content[start..];
    let current_ver = extract_field(block, "version = \"", "\";")
        .ok_or("Could not parse podman-mcp-server version")?;
    let current_hash =
        extract_field(block, "hash = \"", "\";").ok_or("Could not parse podman-mcp-server hash")?;
    let current_parts =
        version_parts(&current_ver).ok_or("Invalid pinned podman-mcp-server version")?;

    let Some(latest_ver) = latest_release() else {
        eprintln!("Could not check for podman-mcp-server releases. Keeping {current_ver}.");
        return Ok(());
    };
    let latest_parts =
        version_parts(&latest_ver).ok_or("Invalid podman-mcp-server release version")?;
    if latest_parts <= current_parts {
        println!("podman-mcp-server {current_ver} is up to date.");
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
        return Err("Failed to update podman-mcp-server block in llms/default.nix".into());
    }
    let updated = format!("{}{}", &content[..start], updated_tail);
    atomic_write(path, updated.as_bytes())?;
    println!("Updated podman-mcp-server from {current_ver} to {latest_ver}");
    Ok(())
}
