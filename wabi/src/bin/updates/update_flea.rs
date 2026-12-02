use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;
use std::process::Command;
use wabi::command::{github_release_asset, run_cmd};
use wabi::state_file::atomic_write_json;

const REPOSITORY: &str = "thisisgm/flea";
const RELEASE_PIN: &str = "modules/features/applications/flea/release.json";

#[derive(Deserialize, Serialize)]
struct ReleasePin {
    version: String,
    hash: String,
}

#[derive(Deserialize)]
struct GitHubRelease {
    tag_name: String,
}

fn asset_name(version: &str) -> String {
    format!("flea-v{version}-linux-x86_64.tar.gz")
}

fn version_parts(version: &str) -> Option<[u32; 3]> {
    let (major, rest) = version.split_once('.')?;
    let (minor, patch) = rest.split_once('.')?;
    let parse = |part: &str| {
        if part.is_empty() || !part.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        part.parse().ok()
    };
    Some([parse(major)?, parse(minor)?, parse(patch)?])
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
    let path = Path::new(RELEASE_PIN);
    let current: ReleasePin = serde_json::from_slice(&fs::read(path)?)?;
    let current_version = version_parts(&current.version).ok_or("Invalid pinned Flea version")?;
    let Some(version) = latest_release() else {
        eprintln!(
            "Could not check for Flea releases. Keeping {}.",
            current.version
        );
        return Ok(());
    };
    let latest_version = version_parts(&version).ok_or("Invalid Flea release version")?;
    if latest_version <= current_version {
        println!("Flea {} is up to date.", current.version);
        return Ok(());
    }

    let asset = asset_name(&version);
    let url = format!("https://github.com/{REPOSITORY}/releases/download/v{version}/{asset}");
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
    let Prefetch { hash } = serde_json::from_slice(&output.stdout)?;
    atomic_write_json(
        path,
        &ReleasePin {
            version: version.clone(),
            hash,
        },
    )?;
    println!("Updated Flea from {} to {version}", current.version);
    Ok(())
}
