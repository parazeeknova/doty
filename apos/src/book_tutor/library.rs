//! Keep local library embeddings warm on disk without opening chat tabs.

use std::collections::{HashMap, HashSet};
use std::fs::{self, Metadata};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, mpsc};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use notify::{Event, RecursiveMode, Watcher};

use crate::book_tutor::service::App;

const RESCAN: Duration = Duration::from_secs(15);
const RETRY: Duration = Duration::from_secs(300);

#[derive(Clone, Copy, Eq, PartialEq)]
struct Revision {
    size: u64,
    inode: u64,
    device: u64,
    modified: SystemTime,
}

impl Revision {
    fn of(metadata: &Metadata) -> Option<Self> {
        Some(Self {
            size: metadata.len(),
            inode: metadata.ino(),
            device: metadata.dev(),
            modified: metadata.modified().ok()?,
        })
    }
}

struct Indexed {
    revision: Revision,
    retry_at: Option<Instant>,
}

fn library_root() -> PathBuf {
    if let Some(path) = std::env::var_os("APOS_BOOK_LIBRARY_DIR").filter(|p| !p.is_empty()) {
        return path.into();
    }
    if let Some(test_home) = std::env::var_os("APOS_BOOK_HOME") {
        return PathBuf::from(test_home).join("Library");
    }
    crate::home_dir().join("Documents/Library")
}

pub fn start(app: Arc<App>) -> std::io::Result<()> {
    thread::Builder::new()
        .name("book-library".into())
        .spawn(move || {
            // On Linux, niceness is per thread. The foreground Tutor retains
            // its scheduling priority while this worker walks the library.
            unsafe { libc::setpriority(libc::PRIO_PROCESS, 0, 10) };
            watch(&app, &library_root());
        })?;
    Ok(())
}

fn discover(directory: &Path, files: &mut Vec<(PathBuf, Revision)>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            discover(&entry.path(), files);
        } else if kind.is_file() {
            let path = entry.path();
            let ext = path
                .extension()
                .and_then(|ext| ext.to_str())
                .map(str::to_ascii_lowercase);
            if matches!(
                ext.as_deref(),
                Some("pdf" | "epub" | "djvu" | "djv" | "md" | "markdown")
            ) && let Ok(metadata) = entry.metadata()
                && let Some(revision) = Revision::of(&metadata)
            {
                files.push((path, revision));
            }
        }
    }
}

fn scan(app: &App, root: &Path, indexed: &mut HashMap<PathBuf, Indexed>) {
    let mut files = Vec::new();
    discover(root, &mut files);
    let present: HashSet<_> = files.iter().map(|(path, _)| path.as_path()).collect();
    indexed.retain(|path, _| present.contains(path.as_path()));
    files.sort_by_key(|(_, revision)| revision.size);
    for (path, revision) in files {
        if indexed.get(&path).is_some_and(|seen| {
            seen.revision == revision && seen.retry_at.is_none_or(|at| at > Instant::now())
        }) || revision
            .modified
            .elapsed()
            .is_ok_and(|age| age < Duration::from_secs(2))
        {
            continue;
        }
        let result = app.preload_book(&path);
        if fs::metadata(&path).ok().as_ref().and_then(Revision::of) != Some(revision) {
            continue;
        }
        let retry_at = match result {
            Ok(report) => {
                tracing::info!(
                    book_id = report.book.id,
                    chunks = report.chunks,
                    "library book ready"
                );
                None
            }
            Err(error) => {
                tracing::warn!(path = %path.display(), %error, "library indexing will retry");
                Some(Instant::now() + RETRY)
            }
        };
        indexed.insert(path, Indexed { revision, retry_at });
    }
}

fn watch(app: &App, root: &Path) {
    let (sender, receiver) = mpsc::sync_channel(1);
    let mut watcher = notify::recommended_watcher(move |result: notify::Result<Event>| {
        if result.is_ok_and(|event| !matches!(event.kind, notify::EventKind::Access(_))) {
            let _ = sender.try_send(());
        }
    })
    .ok();
    let mut watched = None;
    let mut indexed = HashMap::new();
    tracing::info!(path = %root.display(), "book library watcher started");
    loop {
        let identity = fs::metadata(root)
            .ok()
            .filter(Metadata::is_dir)
            .map(|metadata| (metadata.dev(), metadata.ino()));
        if watched.is_some() && watched != identity {
            if let Some(watcher) = &mut watcher {
                let _ = watcher.unwatch(root);
            }
            watched = None;
        }
        if watched.is_none()
            && let Some(identity) = identity
            && let Some(watcher) = &mut watcher
            && watcher.watch(root, RecursiveMode::Recursive).is_ok()
        {
            watched = Some(identity);
        }
        scan(app, root, &mut indexed);
        // Periodic reconciliation also handles a missing directory at startup,
        // dropped events, and files that were still being written on a scan.
        if watcher.is_some() {
            let _ = receiver.recv_timeout(RESCAN);
        } else {
            thread::sleep(RESCAN);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book_tutor::{config::BookPaths, service::AppConfig, store::Store};

    #[test]
    fn shelf_books_are_embedded_once_and_activated_without_reindexing() -> anyhow::Result<()> {
        let temp = tempfile::tempdir()?;
        let shelf = temp.path().join("Library");
        let nested = shelf.join("Topic");
        fs::create_dir_all(&nested)?;
        let first = nested.join("Notes.md");
        fs::write(
            &first,
            "# Chapter\n\nAn indexed passage explains a concept in the library.\n",
        )?;
        fs::File::open(&first)?.set_modified(SystemTime::now() - Duration::from_secs(5))?;
        fs::write(shelf.join("ignore.txt"), "ignored")?;
        let app = App::from_config(AppConfig::test_config(BookPaths {
            models_dir: temp.path().join("models"),
            state_dir: temp.path().join("state"),
            runtime_dir: temp.path().join("runtime"),
        }))?;
        let mut indexed = HashMap::new();
        scan(&app, &shelf, &mut indexed);
        assert!(app.active_books()?.is_empty());
        let books = app.books()?;
        assert_eq!(books.len(), 1);
        let id = books[0].id;
        let store = Store::open(&app.paths().db_path())?;
        let vectors = store.child_vectors(id)?;
        assert!(!vectors.is_empty());

        let moved = shelf.join("Renamed.md");
        fs::rename(&first, &moved)?;
        scan(&app, &shelf, &mut indexed);
        assert_eq!(app.book(id)?.source_path, moved.to_string_lossy());
        assert_eq!(app.books()?.len(), 1);
        assert!(app.active_books()?.is_empty());
        assert_eq!(app.ingest(&moved, None, None)?.book.id, id);
        assert_eq!(app.active_books()?[0].id, id);
        assert_eq!(store.child_vectors(id)?[0].id, vectors[0].id);
        Ok(())
    }
}
