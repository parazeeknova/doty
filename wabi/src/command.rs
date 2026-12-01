use std::process::{Command, Stdio};

pub fn run_cmd(cmd: &str, args: &[&str]) -> Option<String> {
    let output = Command::new(cmd).args(args).output().ok()?;
    if !output.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

pub fn run_cmd_with_stderr(cmd: &str, args: &[&str]) -> Option<(String, String)> {
    let output = Command::new(cmd).args(args).output().ok()?;
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    Some((stdout, stderr))
}

/// Resolve a release through public Git tags when GitHub's API is unavailable.
pub fn github_release_asset(
    repository: &str,
    prefix: &str,
    pattern: &str,
    asset_name: impl Fn(&str) -> String,
) -> Option<String> {
    let repository = format!("https://github.com/{repository}");
    let remote = format!("{repository}.git");
    let output = Command::new("git")
        .env("GIT_TERMINAL_PROMPT", "0")
        .args([
            "-c",
            "http.lowSpeedLimit=1024",
            "-c",
            "http.lowSpeedTime=10",
            "ls-remote",
            "--tags",
            "--refs",
            "--sort=-version:refname",
            &remote,
            pattern,
        ])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let tags = String::from_utf8_lossy(&output.stdout);
    for tag in tags
        .lines()
        .filter_map(|line| line.split_once("\trefs/tags/").map(|(_, tag)| tag))
        .take(4)
    {
        let Some(version) = tag.strip_prefix(prefix) else {
            continue;
        };
        let numbers = |value: &str| {
            value
                .split('.')
                .all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
        };
        let expected_version = if pattern.contains("-nightly.") {
            version
                .split_once("-nightly.")
                .is_some_and(|(base, build)| numbers(base) && numbers(build))
        } else {
            numbers(version)
        };
        if !expected_version {
            continue;
        }
        let asset = format!(
            "{repository}/releases/download/{tag}/{}",
            asset_name(version)
        );
        let exists = Command::new("curl")
            .args([
                "--head",
                "--location",
                "--silent",
                "--fail",
                "--max-time",
                "12",
                &asset,
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success());
        if exists {
            return Some(version.to_string());
        }
    }
    None
}
