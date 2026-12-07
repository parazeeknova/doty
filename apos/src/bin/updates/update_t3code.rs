use std::fs::{self, OpenOptions};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

struct FileLock {
    path: PathBuf,
}

impl FileLock {
    fn acquire(name: &str) -> Self {
        let lock_path = std::env::temp_dir().join(format!("apos-{}.lock", name));
        let start = Instant::now();
        loop {
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&lock_path)
            {
                Ok(_) => return FileLock { path: lock_path },
                Err(_) => {
                    if let Ok(meta) = fs::metadata(&lock_path)
                        && let Ok(elapsed) = meta
                            .modified()
                            .and_then(|m| m.elapsed().map_err(std::io::Error::other))
                        && elapsed.as_secs() > 300
                    {
                        let _ = fs::remove_file(&lock_path);
                    }
                    if start.elapsed().as_secs() > 180 {
                        eprintln!(
                            "Warning: Timed out waiting for file lock {:?}, proceeding anyway.",
                            lock_path
                        );
                        return FileLock { path: lock_path };
                    }
                    thread::sleep(Duration::from_millis(100));
                }
            }
        }
    }
}

impl Drop for FileLock {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

fn extract_field(content: &str, start_pattern: &str, end_pattern: &str) -> Option<String> {
    let start_idx = content.find(start_pattern)?;
    let val_start = start_idx + start_pattern.len();
    let end_idx = content[val_start..].find(end_pattern)?;
    Some(content[val_start..val_start + end_idx].to_string())
}

fn curl_with_retry(args: &[&str]) -> Option<String> {
    let mut full_args = vec![
        "-s",
        "-L",
        "--retry",
        "3",
        "--retry-delay",
        "1",
        "--retry-connrefused",
        "--connect-timeout",
        "10",
        "--max-time",
        "30",
        "-H",
        "User-Agent: Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36",
    ];
    full_args.extend_from_slice(args);
    let output = Command::new("curl").args(&full_args).output().ok()?;
    if output.status.success() {
        Some(String::from_utf8_lossy(&output.stdout).to_string())
    } else {
        None
    }
}

fn nix_prefetch_url_with_retry(url: &str, retries: u32) -> Result<String, String> {
    let mut last_err = String::new();
    for attempt in 1..=retries {
        let output = Command::new("nix-prefetch-url")
            .arg(url)
            .output()
            .map_err(|e| format!("Failed to execute nix-prefetch-url: {}", e))?;

        if output.status.success() {
            let hash = String::from_utf8_lossy(&output.stdout).trim().to_string();
            if !hash.is_empty() {
                return Ok(hash);
            }
        }
        let stderr = String::from_utf8_lossy(&output.stderr);
        last_err = if !stderr.trim().is_empty() {
            stderr.trim().to_string()
        } else {
            "Empty hash returned".to_string()
        };
        if attempt < retries {
            thread::sleep(Duration::from_secs(2));
        }
    }
    Err(format!(
        "nix-prefetch-url failed after {} attempts: {}",
        retries, last_err
    ))
}

fn get_t3code_hash(version: &str) -> Result<String, String> {
    let yml_url = format!(
        "https://github.com/pingdotgg/t3code/releases/download/v{}/nightly-linux.yml",
        version
    );
    if let Some(content) = curl_with_retry(&[&yml_url]) {
        for line in content.lines() {
            let trim = line.trim();
            if let Some(rest) = trim.strip_prefix("sha512:") {
                let h = rest.trim();
                if !h.is_empty() {
                    return Ok(format!("sha512-{}", h));
                }
            }
        }
    }

    let new_url = format!(
        "https://github.com/pingdotgg/t3code/releases/download/v{}/T3-Code-Nightly-x86_64.AppImage",
        version
    );
    nix_prefetch_url_with_retry(&new_url, 3)
}

fn get_latest_t3code_nightly_version() -> Option<String> {
    let mut args = Vec::new();

    let mut token = fs::read_to_string("/run/secrets/github-token")
        .ok()
        .map(|s| s.trim().to_string());

    if token.is_none() {
        token = std::env::var("GITHUB_PERSONAL_ACCESS_TOKEN")
            .ok()
            .or_else(|| std::env::var("GITHUB_TOKEN").ok());
    }

    let auth_header;
    if let Some(t) = token {
        auth_header = format!("Authorization: Bearer {}", t);
        args.push("-H");
        args.push(&auth_header);
    }

    args.push("https://api.github.com/repos/pingdotgg/t3code/releases?per_page=10");

    let stdout = curl_with_retry(&args)?;
    let releases: serde_json::Value = serde_json::from_str(&stdout).ok()?;
    let releases_arr = releases.as_array()?;

    for rel in releases_arr {
        if let Some(tag) = rel.get("tag_name").and_then(|t| t.as_str())
            && tag.contains("-nightly.")
            && rel["assets"].as_array().is_some_and(|assets| {
                assets
                    .iter()
                    .any(|asset| asset["name"] == "T3-Code-Nightly-x86_64.AppImage")
            })
        {
            let ver = tag.strip_prefix('v').unwrap_or(tag);
            return Some(ver.to_string());
        }
    }

    None
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("Checking for T3 Code updates...");

    let dev_nix_path = Path::new("modules/hosts/apostrophe/packages/dev.nix");
    if !dev_nix_path.exists() {
        eprintln!("Error: {:?} not found.", dev_nix_path);
        std::process::exit(1);
    }

    let content = fs::read_to_string(dev_nix_path)?;

    // Locate t3code block
    let start_idx = content
        .find("pname = \"t3code\";")
        .ok_or("Cannot find t3code definition in dev.nix")?;
    let t3code_block = &content[start_idx..];

    let current_version = extract_field(t3code_block, "version = \"", "\";")
        .ok_or("Cannot find current t3code version")?;
    let (hash_key, current_hash) = if let Some(h) = extract_field(t3code_block, "hash = \"", "\";")
    {
        ("hash", h)
    } else if let Some(h) = extract_field(t3code_block, "sha256 = \"", "\";") {
        ("sha256", h)
    } else {
        return Err("Cannot find current t3code hash".into());
    };

    println!("Current local T3 Code version: {}", current_version);

    let latest_version = match get_latest_t3code_nightly_version().or_else(|| {
        apos::command::github_release_asset("pingdotgg/t3code", "v", "v*-nightly.*", |_| {
            "T3-Code-Nightly-x86_64.AppImage".into()
        })
    }) {
        Some(v) => v,
        None => {
            eprintln!("Warning: Could not check for T3 Code updates. Skipping update check.");
            return Ok(());
        }
    };

    println!("Latest online T3 Code nightly version: {}", latest_version);

    if latest_version == current_version {
        println!("T3 Code is already up to date!");
        return Ok(());
    }

    println!(
        "New version {} available! Fetching new hash...",
        latest_version
    );

    let new_hash = get_t3code_hash(&latest_version)?;
    println!("Fetched hash: {}", new_hash);

    let _lock = FileLock::acquire("updater");

    let fresh_content = fs::read_to_string(dev_nix_path)?;
    let start_idx = fresh_content
        .find("pname = \"t3code\";")
        .ok_or("Cannot find t3code definition in dev.nix")?;
    let end_idx = match fresh_content[start_idx..].find("    in") {
        Some(idx) => start_idx + idx,
        None => {
            fresh_content[start_idx..]
                .find("};")
                .ok_or("Cannot find end of t3code block")?
                + start_idx
                + 2
        }
    };
    let old_block = &fresh_content[start_idx..end_idx];

    let mut new_block = old_block.to_string();
    new_block = new_block.replace(
        &format!("version = \"{}\";", current_version),
        &format!("version = \"{}\";", latest_version),
    );
    let target_hash_line = format!("{} = \"{}\";", hash_key, current_hash);
    let new_hash_line = if new_hash.starts_with("sha512-") || new_hash.starts_with("sha256-") {
        format!("hash = \"{}\";", new_hash)
    } else {
        format!("sha256 = \"{}\";", new_hash)
    };
    new_block = new_block.replace(&target_hash_line, &new_hash_line);

    let mut new_content = fresh_content.clone();
    new_content.replace_range(start_idx..end_idx, &new_block);
    fs::write(dev_nix_path, new_content)?;

    println!(
        "Successfully updated dev.nix to T3 Code version {} with hash {}",
        latest_version, new_hash
    );

    let args: Vec<String> = std::env::args().collect();
    let should_commit = args.contains(&"--commit".to_string());
    if should_commit {
        println!("Staging and committing changes to Git...");
        let status = Command::new("git")
            .args(["add", "modules/hosts/apostrophe/packages/dev.nix"])
            .status()?;
        if !status.success() {
            eprintln!("Failed to run git add.");
            std::process::exit(1);
        }

        let commit_msg = format!("chore: auto-update t3code to version {}", latest_version);
        let status = Command::new("git")
            .args(["commit", "--no-gpg-sign", "-m", &commit_msg])
            .status()?;
        if !status.success() {
            eprintln!("Failed to run git commit.");
            std::process::exit(1);
        }
        println!("Committed: {}", commit_msg);
    }

    println!("T3 Code update complete!");

    Ok(())
}
