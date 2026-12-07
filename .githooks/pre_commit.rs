mod quality;
mod versioning;

use std::collections::{BTreeMap, BTreeSet};
use std::env;
use std::ffi::{OsStr, OsString};
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

use quality::{QUICKSHELL, Rule};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
type Index = BTreeMap<PathBuf, Entry>;

#[derive(PartialEq, Eq)]
struct Entry {
    mode: Vec<u8>,
    oid: Vec<u8>,
}

fn output(command: &mut Command, data: Option<&[u8]>) -> Result<Output> {
    if let Some(data) = data {
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        child.stdin.take().unwrap().write_all(data)?;
        Ok(child.wait_with_output()?)
    } else {
        Ok(command.output()?)
    }
}

fn checked(command: &mut Command, data: Option<&[u8]>) -> Result<Output> {
    let result = output(command, data)?;
    if !result.status.success() {
        let diagnostics = [&result.stdout[..], &result.stderr[..]].concat();
        let detail = String::from_utf8_lossy(&diagnostics);
        return Err(format!(
            "{} exited with {}\n{}",
            command.get_program().to_string_lossy(),
            result.status,
            detail.trim()
        )
        .into());
    }
    Ok(result)
}

fn git(args: &[&str]) -> Result<Vec<u8>> {
    Ok(checked(Command::new("git").args(args), None)?.stdout)
}

fn git_path(args: &[&str]) -> Result<PathBuf> {
    let mut path = git(args)?;
    if path.last() == Some(&b'\n') {
        path.pop();
    }
    Ok(OsString::from_vec(path).into())
}

fn index_entries(alternate: Option<&Path>) -> Result<Index> {
    let mut command = Command::new("git");
    command.args(["ls-files", "--stage", "-z"]);
    if let Some(index) = alternate {
        command.env("GIT_INDEX_FILE", index);
    }
    let data = checked(&mut command, None)?.stdout;
    let mut entries = Index::new();
    for record in data
        .split(|byte| *byte == 0)
        .filter(|record| !record.is_empty())
    {
        let tab = record
            .iter()
            .position(|byte| *byte == b'\t')
            .ok_or("invalid index entry")?;
        let path = PathBuf::from(OsStr::from_bytes(&record[tab + 1..]));
        let fields: Vec<_> = record[..tab].split(|byte| *byte == b' ').collect();
        if fields.len() != 3 || fields[2] != b"0" {
            return Err(format!("{} has unresolved index entries", path.display()).into());
        }
        entries.insert(
            path,
            Entry {
                mode: fields[0].to_vec(),
                oid: fields[1].to_vec(),
            },
        );
    }
    Ok(entries)
}

fn check_names(entries: &Index, changed: &BTreeSet<PathBuf>) -> Result<()> {
    let mut spellings = BTreeMap::<String, BTreeSet<&Path>>::new();
    for path in entries.keys() {
        for part in path.ancestors() {
            spellings
                .entry(part.to_string_lossy().to_lowercase())
                .or_default()
                .insert(part);
        }
    }
    let mut errors = BTreeSet::new();
    for path in changed {
        for part in path.ancestors() {
            let alternatives = &spellings[&part.to_string_lossy().to_lowercase()];
            if alternatives.len() > 1 {
                let names: Vec<_> = alternatives
                    .iter()
                    .map(|name| name.display().to_string())
                    .collect();
                errors.insert(format!(
                    "case-insensitive path collision: {}",
                    names.join(", ")
                ));
            }
        }
        if let Some(error) = quality::naming_error(path) {
            errors.insert(format!("{}: {error}", path.display()));
        }
    }
    if errors.is_empty() {
        return Ok(());
    }
    Err(errors.into_iter().collect::<Vec<_>>().join("\n").into())
}

struct Scratch(PathBuf);

impl Scratch {
    fn new() -> Result<Self> {
        let id = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
        let directory = env::temp_dir().join(format!("apos-hooks-{}-{id}", std::process::id()));
        fs::DirBuilder::new().mode(0o700).create(&directory)?;
        Ok(Self(directory.canonicalize()?))
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn materialize(snapshot: &Path, entries: &Index, paths: &BTreeSet<PathBuf>) -> Result<()> {
    if paths.is_empty() {
        return Ok(());
    }
    let mut process = Command::new("git")
        .args(["cat-file", "--batch"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()?;
    let result = (|| -> Result<()> {
        let mut input = process.stdin.take().unwrap();
        let mut blobs = BufReader::new(process.stdout.take().unwrap());
        let mut header = String::new();
        for path in paths {
            let entry = &entries[path];
            if entry.mode == b"160000" {
                continue;
            }
            input.write_all(&entry.oid)?;
            input.write_all(b"\n")?;
            header.clear();
            blobs.read_line(&mut header)?;
            let fields: Vec<_> = header.split_ascii_whitespace().collect();
            if fields.len() != 3 || fields[1] != "blob" {
                return Err(format!("cannot read staged blob for {}", path.display()).into());
            }
            let mut data = vec![0; fields[2].parse()?];
            blobs.read_exact(&mut data)?;
            let mut newline = [0];
            blobs.read_exact(&mut newline)?;

            let target = snapshot.join(path);
            let parent = target.parent().unwrap();
            fs::create_dir_all(parent)?;
            if entry.mode == b"120000" {
                let link = Path::new(OsStr::from_bytes(&data));
                // Only materialize links that resolve somewhere inside the snapshot.
                if safe_relative_link(path, link) {
                    std::os::unix::fs::symlink(link, target)?;
                }
            } else {
                fs::write(target, data)?;
            }
        }
        Ok(())
    })();
    if result.is_err() {
        let _ = process.kill();
    }
    let status = process.wait()?;
    result?;
    if !status.success() {
        return Err("git cat-file failed".into());
    }
    Ok(())
}

fn safe_relative_link(path: &Path, link: &Path) -> bool {
    let mut depth = path.components().count() - 1;
    let mut descended = false;
    for part in link.components() {
        match part {
            std::path::Component::Normal(_) => descended = true,
            std::path::Component::ParentDir if depth > 0 && !descended => depth -= 1,
            std::path::Component::CurDir => (),
            _ => return false,
        }
    }
    true
}

fn context_paths(entries: &Index, rules: &BTreeMap<Rule, Vec<PathBuf>>) -> BTreeSet<PathBuf> {
    entries
        .keys()
        .filter(|path| {
            (rules.contains_key(&Rule::Apos) && path.starts_with("apos"))
                || (rules.contains_key(&Rule::Rebuild)
                    && (path.as_path() == Path::new("apos/rebuild.rs")
                        || path.starts_with("apos/launcher")))
                || (rules.contains_key(&Rule::Hook) && path.starts_with(".githooks"))
                || (rules
                    .get(&Rule::Qml)
                    .is_some_and(|paths| paths.iter().any(|path| path.starts_with(QUICKSHELL)))
                    && path.starts_with(QUICKSHELL)
                    && (quality::qml_context(path) || entries[*path].mode == b"120000"))
        })
        .cloned()
        .collect()
}

fn worktree_bytes(path: &Path, root: &Path) -> Result<Option<Vec<u8>>> {
    let Ok(metadata) = fs::symlink_metadata(path) else {
        return Ok(None);
    };
    if !metadata.is_file() || !path.canonicalize()?.starts_with(root) {
        return Ok(None);
    }
    Ok(Some(fs::read(path)?))
}

fn merge_fix(
    scratch: &Path,
    path: &Path,
    current: &[u8],
    original: &[u8],
    formatted: &Path,
) -> Result<Vec<u8>> {
    let work = scratch.join("working");
    let base = scratch.join("original");
    fs::write(&work, current)?;
    fs::write(&base, original)?;
    let merge = Command::new("git")
        .args(["merge-file", "-p"])
        .args([&work, &base, formatted])
        .output()?;
    if !merge.status.success() {
        return Err(format!(
            "{}: formatting overlaps unstaged edits. Stage or set aside those edits and retry.",
            path.display()
        )
        .into());
    }
    Ok(merge.stdout)
}

fn update_index(data: &[u8], index: Option<&Path>) -> Result<()> {
    let mut command = Command::new("git");
    command.args(["update-index", "-z", "--index-info"]);
    if let Some(index) = index {
        command.env("GIT_INDEX_FILE", index);
    }
    checked(&mut command, Some(data))?;
    Ok(())
}

fn companion_index() -> Result<Option<PathBuf>> {
    let Some(index) = env::var_os("GIT_INDEX_FILE") else {
        return Ok(None);
    };
    let name = Path::new(&index).file_name().unwrap_or_default().as_bytes();
    if !name.starts_with(b"next-index-") || !name.ends_with(b".lock") {
        return Ok(None);
    }

    let mut actual = checked(
        Command::new("git")
            .args(["rev-parse", "--git-path", "index"])
            .env_remove("GIT_INDEX_FILE"),
        None,
    )?
    .stdout;
    if actual.last() == Some(&b'\n') {
        actual.pop();
    }
    actual.extend_from_slice(b".lock");
    let path = PathBuf::from(OsString::from_vec(actual));
    if !path.is_file() {
        return Err("Git's companion index for this path-limited commit is unavailable.".into());
    }
    Ok(Some(path))
}

fn replace_worktree(path: &Path, data: &[u8]) -> Result<()> {
    let permissions = fs::metadata(path)?.permissions();
    let temporary = path.with_file_name(format!(".apos-hook-{}", std::process::id()));
    let mut file = OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(&temporary)?;
    let result = (|| -> Result<()> {
        file.set_permissions(permissions)?;
        file.write_all(data)?;
        drop(file);
        fs::rename(&temporary, path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

fn apply_fixes(
    root: &Path,
    scratch: &Path,
    snapshot: &Path,
    entries: &Index,
    originals: &BTreeMap<PathBuf, Vec<u8>>,
    fixes: &BTreeMap<PathBuf, Vec<u8>>,
) -> Result<()> {
    let mut update = Vec::new();
    let mut working = BTreeMap::new();
    for (path, formatted) in fixes {
        let original = &originals[path];
        if let Some(current) = worktree_bytes(path, root)?
            && current != *formatted
        {
            let updated = if current == *original {
                formatted.clone()
            } else {
                merge_fix(scratch, path, &current, original, &snapshot.join(path))?
            };
            working.insert(path, (current, updated));
        }
        let oid = checked(
            Command::new("git").args(["hash-object", "-w", "--stdin"]),
            Some(formatted),
        )?
        .stdout;
        update.extend_from_slice(&entries[path].mode);
        update.push(b' ');
        update.extend_from_slice(oid.strip_suffix(b"\n").unwrap_or(&oid));
        update.push(b'\t');
        update.extend_from_slice(path.as_os_str().as_bytes());
        update.push(0);
    }

    if index_entries(None)? != *entries {
        return Err("The Git index changed while checks were running. Review it and retry.".into());
    }
    // Git owns both lockfiles during a path-limited commit. Update its post-commit
    // index as well so a successful commit does not leave the old bytes staged.
    if let Some(companion) = companion_index()? {
        let other = index_entries(Some(&companion))?;
        if fixes
            .keys()
            .any(|path| other.get(path) != entries.get(path))
        {
            return Err(
                "Git's two indexes disagree about the paths being formatted. Review and retry."
                    .into(),
            );
        }
        update_index(&update, Some(&companion))?;
    }
    update_index(&update, None)?;

    for (path, (current, updated)) in working {
        let result = if worktree_bytes(path, root)
            .as_ref()
            .is_ok_and(|data| data.as_ref() == Some(&current))
        {
            replace_worktree(path, &updated)
        } else {
            Err("the working copy changed while checks were running".into())
        };
        if let Err(error) = result {
            eprintln!(
                "apos hooks: {} was staged with formatting; working copy left as-is ({error})",
                path.display()
            );
        }
    }
    for path in fixes.keys() {
        eprintln!("apos hooks: formatted and staged {}", path.display());
    }
    Ok(())
}

fn run() -> Result<i32> {
    let check = match env::args().nth(1).as_deref() {
        None => false,
        Some("--check") => true,
        Some(_) => return Err("usage: pre-commit [--check]".into()),
    };
    let root = git_path(&["rev-parse", "--show-toplevel"])?.canonicalize()?;
    env::set_current_dir(&root)?;
    git(&[
        "-c",
        "core.whitespace=-blank-at-eol,-blank-at-eof,-space-before-tab",
        "diff",
        "--cached",
        "--check",
    ])?;
    let diff = git(&[
        "diff",
        "--cached",
        "--name-only",
        "--no-renames",
        "-z",
        "--",
    ])?;
    let changed: BTreeSet<_> = diff
        .split(|byte| *byte == 0)
        .filter(|path| !path.is_empty())
        .map(|path| PathBuf::from(OsStr::from_bytes(path)))
        .collect();
    if changed.is_empty() {
        return Ok(0);
    }

    let entries = index_entries(None)?;
    let present: BTreeSet<_> = changed
        .iter()
        .filter(|path| entries.contains_key(*path))
        .cloned()
        .collect();
    check_names(&entries, &present)?;
    let scratch = Scratch::new()?;
    let snapshot = scratch.0.join("tree");
    fs::create_dir(&snapshot)?;
    materialize(&snapshot, &entries, &present)?;
    let mut originals = BTreeMap::new();
    let mut rules = BTreeMap::<Rule, Vec<PathBuf>>::new();
    for path in &present {
        if !matches!(entries[path].mode.as_slice(), b"100644" | b"100755") {
            continue;
        }
        let file = snapshot.join(path);
        let data = fs::read(&file)?;
        let Ok(text) = std::str::from_utf8(&data) else {
            continue;
        };
        if data.contains(&0) {
            continue;
        }
        if let Some(rule) = quality::rule_for(path, text) {
            rules.entry(rule).or_default().push(path.clone());
        }
        if text.contains("\r\n") || (!text.is_empty() && !text.ends_with('\n')) {
            let mut normalized = text.replace("\r\n", "\n");
            if !normalized.ends_with('\n') {
                normalized.push('\n');
            }
            fs::write(file, normalized)?;
        }
        originals.insert(path.clone(), data);
    }
    if entries.contains_key(Path::new("apos/Cargo.toml"))
        && changed.iter().any(|path| {
            path.starts_with("apos/src")
                || path.starts_with("apos/notifications/helpers")
                || path == Path::new("apos/Cargo.toml")
                || path == Path::new("apos/Cargo.lock")
        })
    {
        rules.entry(Rule::Apos).or_default();
    }
    if changed
        .iter()
        .any(|path| path == Path::new("apos/rebuild.rs") || path.starts_with("apos/launcher"))
    {
        rules.entry(Rule::Rebuild).or_default();
    }
    if entries.contains_key(Path::new(".githooks/pre_commit.rs"))
        && changed
            .iter()
            .any(|path| path.starts_with(".githooks") && path.extension() == Some(OsStr::new("rs")))
    {
        rules.entry(Rule::Hook).or_default();
    }
    let missing = quality::missing_tools(rules.keys().copied());
    if !missing.is_empty() {
        eprintln!(
            "apos hooks: loading tools for {}",
            missing.into_iter().collect::<Vec<_>>().join(", ")
        );
        return Ok(78);
    }
    let context = context_paths(&entries, &rules);
    materialize(
        &snapshot,
        &entries,
        &context.difference(&present).cloned().collect(),
    )?;
    let target = std::path::absolute(git_path(&["rev-parse", "--git-path", "apos-hooks-target"])?)?;
    quality::run_checks(&snapshot, &scratch.0, &target, &rules)?;

    let mut fixes = BTreeMap::new();
    for (path, original) in &originals {
        let formatted = fs::read(snapshot.join(path))?;
        if formatted != *original {
            fixes.insert(path.clone(), formatted);
        }
    }
    let bumped_version = versioning::apply(check, &snapshot, &entries, &mut originals, &mut fixes)?;
    if !fixes.is_empty() {
        if check {
            let paths: Vec<_> = fixes
                .keys()
                .map(|path| path.display().to_string())
                .collect();
            return Err(format!("Formatting needed:\n{}", paths.join("\n")).into());
        }
        apply_fixes(&root, &scratch.0, &snapshot, &entries, &originals, &fixes)?;
        if let Some(version) = bumped_version {
            eprintln!("apos hooks: synced unified version {version}");
        }
    }
    Ok(0)
}

fn main() {
    match run() {
        Ok(code) => std::process::exit(code),
        Err(error) => {
            eprintln!("apos hooks: {error}");
            std::process::exit(1);
        }
    }
}
