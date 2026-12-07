use std::fs;
use std::path::Path;
use std::process::Command;

use apos::command::run_cmd;
use apos::state_file::atomic_write;

const DESKTOP_NIX: &str = "modules/hosts/apostrophe/packages/desktop.nix";
const RELEASE_BASE: &str = "https://download.blender.org/release";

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

fn replace_in_block(
    content: &str,
    marker: &str,
    old_version: &str,
    new_version: &str,
    old_hash: &str,
    new_hash: &str,
) -> Option<String> {
    let start = content.find(marker)?;
    let tail = &content[start..];
    let ver_from = format!("version = \"{old_version}\";");
    let ver_to = format!("version = \"{new_version}\";");
    let hash_from = format!("sha256 = \"{old_hash}\";");
    let hash_to = format!("sha256 = \"{new_hash}\";");
    let updated_tail = tail
        .replacen(&ver_from, &ver_to, 1)
        .replacen(&hash_from, &hash_to, 1);
    if updated_tail == tail {
        return None;
    }
    Some(format!("{}{}", &content[..start], updated_tail))
}

fn extract_field(block: &str, prefix: &str, suffix: &str) -> Option<String> {
    let start = block.find(prefix)? + prefix.len();
    let end = block[start..].find(suffix)?;
    Some(block[start..start + end].to_owned())
}

fn latest_blender_version() -> Option<String> {
    let index = run_cmd(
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
            &format!("{RELEASE_BASE}/"),
        ],
    )?;
    let mut best_dir: Option<([u32; 2], String)> = None;
    for chunk in index.split("href=\"") {
        let Some(href) = chunk.split('"').next() else {
            continue;
        };
        let Some(ver) = href
            .strip_prefix("Blender")
            .and_then(|rest| rest.strip_suffix('/'))
        else {
            continue;
        };
        let Some((maj, min)) = ver.split_once('.') else {
            continue;
        };
        let (Ok(maj), Ok(min)) = (maj.parse::<u32>(), min.parse::<u32>()) else {
            continue;
        };
        let key = [maj, min];
        if best_dir.as_ref().is_none_or(|(best, _)| key > *best) {
            best_dir = Some((key, ver.to_owned()));
        }
    }
    let (_, dir_ver) = best_dir?;
    let dir_html = run_cmd(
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
            &format!("{RELEASE_BASE}/Blender{dir_ver}/"),
        ],
    )?;
    let mut best_ver: Option<([u32; 3], String)> = None;
    for chunk in dir_html.split("blender-") {
        let Some(ver) = chunk.split("-linux-x64.tar.xz").next() else {
            continue;
        };
        if let Some(parts) = version_parts(ver)
            && best_ver.as_ref().is_none_or(|(best, _)| parts > *best)
        {
            best_ver = Some((parts, ver.to_owned()));
        }
    }
    best_ver.map(|(_, ver)| ver)
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = Path::new(DESKTOP_NIX);
    let content = fs::read_to_string(path)?;
    let start = content
        .find("blenderBin =")
        .ok_or("Could not find blenderBin block in desktop.nix")?;
    let block = &content[start..];
    let current_ver = extract_field(block, "version = \"", "\";")
        .ok_or("Could not parse current Blender version")?;
    let current_hash = extract_field(block, "sha256 = \"", "\";")
        .ok_or("Could not parse current Blender sha256")?;
    let current_parts = version_parts(&current_ver).ok_or("Invalid pinned Blender version")?;

    let Some(latest_ver) = latest_blender_version() else {
        eprintln!("Could not check for Blender releases. Keeping {current_ver}.");
        return Ok(());
    };
    let latest_parts = version_parts(&latest_ver).ok_or("Invalid Blender release version")?;
    if latest_parts <= current_parts {
        println!("Blender {current_ver} is up to date.");
        return Ok(());
    }

    let major_minor = latest_ver
        .rsplit_once('.')
        .map(|(mm, _)| mm)
        .ok_or("Invalid Blender version")?;
    let url = format!("{RELEASE_BASE}/Blender{major_minor}/blender-{latest_ver}-linux-x64.tar.xz");
    let output = Command::new("nix-prefetch-url").arg(&url).output()?;
    if !output.status.success() {
        return Err(format!(
            "Could not prefetch {url}: {}",
            String::from_utf8_lossy(&output.stderr)
        )
        .into());
    }
    let new_hash = String::from_utf8_lossy(&output.stdout).trim().to_owned();
    if new_hash.is_empty() {
        return Err("nix-prefetch-url returned an empty hash".into());
    }

    let updated = replace_in_block(
        &content,
        "blenderBin =",
        &current_ver,
        &latest_ver,
        &current_hash,
        &new_hash,
    )
    .ok_or("Failed to update blenderBin in desktop.nix")?;
    atomic_write(path, updated.as_bytes())?;
    println!("Updated Blender from {current_ver} to {latest_ver}");
    Ok(())
}
