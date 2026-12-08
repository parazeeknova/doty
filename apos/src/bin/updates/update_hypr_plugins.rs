use std::process::{Command, ExitCode};

const PINS: &[&str] = &[
    "hyprland-scroll-overview",
    "hyprglass",
    "hypr-dynamic-cursors",
    "hypr-edgehover",
    "hymission",
    "omarchy-hyprland-titlebars",
];

const LOCKFILE: &str = ".tack/pins.lock.json";

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut update = Command::new("tack");
    update.arg("update").args(PINS);
    if let Some(token) = std::fs::read_to_string("/run/secrets/github-token")
        .ok()
        .or_else(|| std::env::var("GITHUB_PERSONAL_ACCESS_TOKEN").ok())
        .or_else(|| std::env::var("GITHUB_TOKEN").ok())
    {
        let nix_config = std::env::var("NIX_CONFIG").unwrap_or_default();
        update.env(
            "NIX_CONFIG",
            format!("{nix_config}\naccess-tokens = github.com={}", token.trim()),
        );
    }
    if !update.status()?.success() {
        return Err("Tack could not refresh the Hyprland plugin pins".into());
    }

    if std::env::args().any(|arg| arg == "--commit") {
        let status = Command::new("git")
            .args(["diff", "--quiet", "HEAD", "--", LOCKFILE])
            .status()?;
        match status.code() {
            Some(0) => {}
            Some(1)
                if Command::new("git")
                    .args([
                        "commit",
                        "--only",
                        "--no-gpg-sign",
                        "-m",
                        "chore: update Hyprland plugin pins",
                        "--",
                        LOCKFILE,
                    ])
                    .status()?
                    .success() => {}
            _ => return Err("Could not commit the Tack lockfile".into()),
        }
    }
    Ok(())
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}
