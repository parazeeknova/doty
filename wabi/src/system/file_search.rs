use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

use serde::Serialize;

const MAX_RESULTS: usize = 200;
const MAX_AGE: Duration = Duration::from_secs(45);
const USER_ICONS_DIR: &str = ".local/share/icons";
const EXCLUDES: &[&str] = &[
    ".git",
    ".hg",
    ".svn",
    ".cache",
    ".local/share/Trash",
    ".local/share/containers/storage",
    ".local/share/flatpak",
    ".cargo/registry",
    ".cargo/git",
    ".rustup/toolchains",
    ".npm",
    ".nvm/versions",
    ".bun/install/cache",
    ".m2/repository",
    ".nuget/packages",
    ".conda/pkgs",
    "go/pkg/mod",
    ".zig-cache",
    "node_modules",
    "bower_components",
    ".pnpm-store",
    ".yarn/cache",
    "dist",
    "build",
    "target",
    "_build",
    "out",
    "obj",
    "coverage",
    ".next",
    ".nuxt",
    ".output",
    ".svelte-kit",
    ".turbo",
    ".vite",
    ".parcel-cache",
    "__pycache__",
    ".pytest_cache",
    ".mypy_cache",
    ".ruff_cache",
    ".venv",
    "venv",
    ".tox",
    ".nox",
    ".gradle",
    ".dart_tool",
    ".stack-work",
    "dist-newstyle",
    ".terraform",
    "vendor",
    ".bundle",
    "Pods",
    "DerivedData",
];

#[derive(Serialize)]
pub struct Entry {
    path: String,
    name: String,
}

fn index_path() -> PathBuf {
    crate::cache_dir().join("home-files-v1.nul")
}

fn fresh(path: &Path) -> bool {
    path.metadata()
        .and_then(|metadata| metadata.modified())
        .is_ok_and(|modified| modified.elapsed().is_ok_and(|age| age < MAX_AGE))
}

pub fn refresh(force: bool) -> io::Result<bool> {
    let path = index_path();
    if !force && fresh(&path) {
        return Ok(false);
    }
    let directory = crate::cache_dir();
    fs::create_dir_all(&directory)?;
    let lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(directory.join("home-files.lock"))?;
    lock.lock()?;
    if !force && fresh(&path) {
        return Ok(false);
    }

    let output = tempfile::NamedTempFile::new_in(directory)?;
    let status = Command::new("fd")
        .args([
            "--type",
            "f",
            "--type",
            "d",
            "--hidden",
            "--one-file-system",
            "--no-require-git",
            "--print0",
            "--strip-cwd-prefix",
        ])
        .args(EXCLUDES.iter().flat_map(|glob| ["--exclude", glob]))
        .arg("--exclude")
        .arg(format!("/{USER_ICONS_DIR}"))
        .current_dir(crate::home_dir())
        .stdout(output.reopen()?)
        .status()?;
    if !status.success() {
        return Err(io::Error::other(format!("fd exited with {status}")));
    }
    output.persist(path)?;
    Ok(true)
}

pub fn count() -> io::Result<usize> {
    Ok(fs::read(index_path())?
        .iter()
        .filter(|&&byte| byte == 0)
        .count())
}

pub fn search(query: &str) -> io::Result<Vec<Entry>> {
    if query.trim().is_empty() {
        return Ok(Vec::new());
    }
    let path = index_path();
    if !path.is_file() {
        refresh(false)?;
    }
    let home = crate::home_dir();
    let output = Command::new("fzf")
        .args(["--read0", "--print0", "--scheme=path"])
        .arg(format!("--filter={query}"))
        .env_remove("FZF_DEFAULT_OPTS")
        .env_remove("FZF_DEFAULT_OPTS_FILE")
        .stdin(Stdio::from(File::open(path)?))
        .output()?;
    if output.status.code() == Some(1) {
        return Ok(Vec::new());
    }
    if !output.status.success() {
        return Err(io::Error::other(format!(
            "fzf exited with {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        )));
    }

    let literal = query.trim().to_lowercase();
    // Preserve fzf ordering within each tier, but surface literal names before
    // paths that only match a fuzzy subsequence.
    let mut ranked: [Vec<Entry>; 5] = std::array::from_fn(|_| Vec::new());
    for record in output
        .stdout
        .split(|&byte| byte == 0)
        .filter_map(|record| std::str::from_utf8(record).ok())
        .map(|record| record.trim_end_matches('/'))
        .filter(|record| !record.is_empty())
    {
        let path = Path::new(record);
        if path.starts_with(USER_ICONS_DIR) {
            continue;
        }
        let name = path
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or(record);
        let lower_name = name.to_lowercase();
        let tier = if path.starts_with("Pictures") && lower_name.contains(&literal) {
            0
        } else if lower_name == literal
            || path
                .file_stem()
                .and_then(|stem| stem.to_str())
                .is_some_and(|stem| stem.to_lowercase() == literal)
        {
            1
        } else if lower_name.contains(&literal) {
            2
        } else if record.to_lowercase().contains(&literal) {
            3
        } else {
            4
        };
        if ranked[tier].len() < MAX_RESULTS && home.join(path).exists() {
            ranked[tier].push(Entry {
                path: format!("~/{record}"),
                name: name.to_owned(),
            });
        }
    }
    Ok(ranked.into_iter().flatten().take(MAX_RESULTS).collect())
}
