use std::cell::OnceCell;
use std::collections::HashSet;
use std::fs;
use std::io::{self, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::Duration;

use anyhow::{Context, Result, bail};
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};

use crate::{Settings, files, power};

const LIST_LIMIT: usize = 48;

fn directory(settings: &Settings) -> &Path {
    settings.database.parent().expect("database has a parent")
}

fn read<T: serde::de::DeserializeOwned>(path: &Path) -> Option<T> {
    let file = files::open(path).ok()?;
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    serde_json::from_reader(file.take(64 * 1024)).ok()
}

fn write(path: &Path, value: &impl Serialize) {
    let result = serde_json::to_vec(value)
        .map_err(io::Error::other)
        .and_then(|data| apos::state_file::atomic_write(path, &data));
    if let Err(error) = result {
        eprintln!("Stash activity: {error}");
    }
}

fn running(pid: u32) -> bool {
    pid != 0 && Path::new("/proc").join(pid.to_string()).is_dir()
}

#[derive(Deserialize, Serialize)]
pub struct Download {
    pub pid: u32,
    pub name: String,
    #[serde(default)]
    pub received: u64,
    pub total: Option<u64>,
    pub source: Option<PathBuf>,
}

pub struct Transfer {
    directory: tempfile::TempDir,
    preview: Option<Child>,
}

impl Transfer {
    pub fn new(settings: &Settings) -> io::Result<Self> {
        let directory = directory(settings).join("activity/downloads");
        fs::create_dir_all(&directory)?;
        Ok(Self {
            directory: tempfile::tempdir_in(directory)?,
            preview: None,
        })
    }

    pub fn update(&self, download: &Download) {
        write(&self.directory.path().join("status.json"), download);
    }

    pub fn fetch_preview(&mut self, url: &str) {
        self.preview = Command::new("curl")
            .args([
                "--disable",
                "--fail",
                "--silent",
                "--proto",
                "=https",
                "--max-time",
                "8",
                "--max-filesize",
                "1048576",
                "--output",
            ])
            .arg(self.directory.path().join("preview.jpg"))
            .arg(url)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .ok();
    }
}

impl Drop for Transfer {
    fn drop(&mut self) {
        if let Some(child) = &mut self.preview {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Work {
    pid: u32,
    stage: String,
    paths: Vec<PathBuf>,
}

pub struct Batch {
    path: PathBuf,
    work: Work,
}

impl Batch {
    pub fn new(settings: &Settings, paths: &[PathBuf]) -> Self {
        let mut batch = Self {
            path: directory(settings).join("activity/batch.json"),
            work: Work {
                pid: std::process::id(),
                stage: String::new(),
                paths: paths.into(),
            },
        };
        batch.stage("Preparing images");
        batch
    }

    pub fn stage(&mut self, stage: &str) {
        self.work.stage = stage.into();
        write(&self.path, &self.work);
    }
}

impl Drop for Batch {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

#[derive(Serialize)]
struct Item {
    key: String,
    name: String,
    stage: String,
    downloading: bool,
    received: u64,
    total: Option<u64>,
    thumbnail: Option<PathBuf>,
    #[serde(skip)]
    source: Option<PathBuf>,
}

#[derive(Serialize)]
struct Snapshot {
    downloads: usize,
    queue: usize,
    items: Vec<Item>,
}

fn entries(path: &Path) -> impl Iterator<Item = fs::DirEntry> {
    fs::read_dir(path)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
}

fn name(path: &Path) -> String {
    path.file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned()
}

fn cache_path(cache: &Path, source: &Path) -> Option<PathBuf> {
    let metadata = source.symlink_metadata().ok()?;
    if !metadata.is_file() || metadata.len() < 32 {
        return None;
    }
    Some(cache.join(format!(
        "{}-{}-{}-{}-{}.jpg",
        metadata.dev(),
        metadata.ino(),
        metadata.len(),
        metadata.mtime(),
        metadata.mtime_nsec()
    )))
}

fn snapshot(settings: &Settings) -> Snapshot {
    let root = directory(settings).join("activity");
    let cache = root.join("previews");
    let inbox = settings.inbox.canonicalize().ok();
    let mut downloads = Vec::new();
    for entry in entries(&root.join("downloads")) {
        if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            continue;
        }
        let Some(download) = read::<Download>(&entry.path().join("status.json")) else {
            continue;
        };
        if !running(download.pid) {
            continue;
        }
        let original = download.source.and_then(|path| {
            let canonical = path.canonicalize().ok()?;
            inbox
                .as_ref()
                .filter(|inbox| canonical.starts_with(inbox))?;
            canonical.is_file().then_some(canonical)
        });
        let received = original
            .as_ref()
            .and_then(|path| path.metadata().ok())
            .map_or(download.received, |metadata| {
                metadata.len().max(download.received)
            });
        let preview = entry.path().join("preview.jpg");
        let source = if preview
            .symlink_metadata()
            .is_ok_and(|meta| meta.is_file() && meta.len() >= 32)
        {
            Some(preview)
        } else {
            original
        };
        downloads.push(Item {
            key: format!("download:{}", name(&entry.path())),
            name: download.name,
            stage: "Downloading".into(),
            downloading: true,
            received,
            total: download.total.filter(|&total| total > 0),
            thumbnail: None,
            source,
        });
    }
    downloads.sort_by(|a, b| a.key.cmp(&b.key));

    let work = read::<Work>(&root.join("batch.json")).filter(|work| running(work.pid));
    let active: HashSet<_> = work.iter().flat_map(|work| &work.paths).collect();
    let db = OnceCell::new();
    let on_ac = power::on_ac();
    let mut queued = Vec::new();
    if let Some(inbox) = inbox {
        for entry in entries(&inbox) {
            let path = entry.path();
            if !entry.file_type().is_ok_and(|kind| kind.is_file()) || !files::candidate(&path) {
                continue;
            }
            let undo_db = db.get_or_init(|| {
                Connection::open_with_flags(&settings.database, OpenFlags::SQLITE_OPEN_READ_ONLY)
                    .ok()
            });
            let undone = undo_db.as_ref().and_then(|db| {
                db.query_row(
                    "SELECT sha256 FROM images WHERE original=? AND state='undone' ORDER BY id DESC LIMIT 1",
                    [path.as_os_str().as_bytes()],
                    |row| row.get::<_, String>(0),
                ).ok()
            });
            if undone.is_some_and(|hash| files::digest(&path).is_ok_and(|actual| actual == hash)) {
                continue;
            }
            let processing = active.contains(&path);
            let stage = if !on_ac {
                "Waiting for AC power"
            } else if processing {
                work.as_ref()
                    .map_or("Processing", |work| work.stage.as_str())
            } else {
                "Queued"
            };
            queued.push((
                !processing,
                Item {
                    key: format!("inbox:{}", path.display()),
                    name: name(&path),
                    stage: stage.into(),
                    downloading: false,
                    received: 0,
                    total: None,
                    thumbnail: None,
                    source: Some(path),
                },
            ));
        }
    }
    queued.sort_by(|(a_waiting, a), (b_waiting, b)| {
        a_waiting.cmp(b_waiting).then_with(|| a.name.cmp(&b.name))
    });
    let mut snapshot = Snapshot {
        downloads: downloads.len(),
        queue: queued.len(),
        items: downloads
            .into_iter()
            .chain(queued.into_iter().map(|(_, item)| item))
            .take(LIST_LIMIT)
            .collect(),
    };
    for item in &mut snapshot.items {
        item.thumbnail = item
            .source
            .as_ref()
            .and_then(|source| cache_path(&cache, source))
            .filter(|path| path.metadata().is_ok_and(|meta| meta.len() > 0));
    }
    snapshot
}

fn render_previews(settings: &Settings) -> Result<()> {
    let cache = directory(settings).join("activity/previews");
    fs::create_dir_all(&cache)?;
    for item in entries(&cache) {
        if item
            .metadata()
            .ok()
            .and_then(|meta| meta.modified().ok())
            .and_then(|time| time.elapsed().ok())
            .is_some_and(|age| age > Duration::from_secs(3600))
        {
            let _ = fs::remove_file(item.path());
        }
    }
    let snapshot = snapshot(settings);
    for (source, target) in snapshot
        .items
        .into_iter()
        .filter(|item| item.thumbnail.is_none())
        .filter_map(|item| {
            let source = item.source?;
            let target = cache_path(&cache, &source)?;
            (!target.exists()).then_some((source, target))
        })
        .take(4)
    {
        let temporary = tempfile::Builder::new()
            .suffix(".jpg")
            .tempfile_in(&cache)?;
        // Even failed revisions are cached to avoid repeatedly trying an
        // incomplete download or unreadable image while the popup is open.
        let rendered = (|| -> Result<bool> {
            let input = files::open(&source)?;
            if input.metadata()?.len() > 256 * 1024 * 1024 {
                return Ok(false);
            }
            let (coder, _) = files::format(&source)?;
            let status = Command::new("magick")
                .args([
                    "-limit",
                    "thread",
                    "1",
                    "-limit",
                    "time",
                    "2",
                    "-limit",
                    "memory",
                    "64MiB",
                    "-limit",
                    "map",
                    "128MiB",
                    "-limit",
                    "disk",
                    "256MiB",
                    "-limit",
                    "width",
                    "24000",
                    "-limit",
                    "height",
                    "24000",
                    "-define",
                    "jpeg:size=256x256",
                ])
                .arg(format!("{coder}:-[0]"))
                .args([
                    "-auto-orient",
                    "-thumbnail",
                    "128x128>",
                    "-background",
                    "white",
                    "-alpha",
                    "remove",
                    "-strip",
                ])
                .arg(temporary.path())
                .stdin(input)
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()?;
            Ok(status.success() && temporary.as_file().metadata()?.len() > 0)
        })();
        if !rendered.unwrap_or(false) {
            temporary.as_file().set_len(0)?;
        }
        temporary.persist(target)?;
    }
    Ok(())
}

pub fn run(settings: &Settings, args: &[String]) -> Result<()> {
    match args {
        [mode] if mode == "thumbnails" => return render_previews(settings),
        [mode] if mode == "watch" => {}
        [] => {
            println!("{}", serde_json::to_string(&snapshot(settings))?);
            return Ok(());
        }
        _ => bail!("use activity [watch|thumbnails]"),
    }
    let mut stdout = io::stdout().lock();
    let mut previous = String::new();
    loop {
        let snapshot = snapshot(settings);
        let interval = if snapshot.downloads > 0 || snapshot.queue > 0 {
            350
        } else {
            750
        };
        let text = serde_json::to_string(&snapshot)?;
        if text != previous {
            writeln!(stdout, "{text}").context("writing Stash activity")?;
            stdout.flush()?;
            previous = text;
        }
        thread::sleep(Duration::from_millis(interval));
    }
}
