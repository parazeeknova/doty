//! Keep local library embeddings warm on disk without opening chat tabs.

use std::collections::{HashMap, HashSet};
use std::fs::{self, Metadata};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, mpsc};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use notify::{Event, RecursiveMode, Watcher};

use crate::book_tutor::{models, service::App};

const RESCAN: Duration = Duration::from_secs(15);
const RETRY: Duration = Duration::from_secs(300);
const REMOVAL_GRACE: Duration = Duration::from_secs(60);
const DUPLICATES: &str = ".apos-duplicates";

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
    hash: String,
    ready: bool,
    retry_at: Option<Instant>,
}

#[derive(Default)]
struct LibraryState {
    root_identity: Option<(u64, u64)>,
    indexed: HashMap<PathBuf, Indexed>,
    missing_since: HashMap<i64, Instant>,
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

fn discover(directory: &Path, files: &mut Vec<(PathBuf, Revision)>) -> std::io::Result<()> {
    for entry in fs::read_dir(directory)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        if kind.is_dir() && entry.file_name() != DUPLICATES {
            discover(&entry.path(), files)?;
        } else if kind.is_file() {
            let path = entry.path();
            let ext = path
                .extension()
                .and_then(|ext| ext.to_str())
                .map(str::to_ascii_lowercase);
            if matches!(
                ext.as_deref(),
                Some("pdf" | "epub" | "djvu" | "djv" | "md" | "markdown")
            ) && let Some(revision) = Revision::of(&entry.metadata()?)
            {
                files.push((path, revision));
            }
        }
    }
    Ok(())
}

fn revision(path: &Path) -> Option<Revision> {
    let metadata = fs::symlink_metadata(path).ok()?;
    metadata
        .is_file()
        .then(|| Revision::of(&metadata))
        .flatten()
}

fn quarantine_duplicate(
    root: &Path,
    keeper: &Path,
    kept_revision: Revision,
    duplicate: &Path,
    duplicate_revision: Revision,
    hash: &str,
) -> anyhow::Result<()> {
    // Revalidate both copies before moving a file. A path can be edited
    // even while a scan or an embedding job is in progress.
    anyhow::ensure!(
        revision(keeper) == Some(kept_revision)
            && revision(duplicate) == Some(duplicate_revision)
            && format!("blake3:{}", models::blake3_file(keeper)?) == hash
            && format!("blake3:{}", models::blake3_file(duplicate)?) == hash
            && revision(keeper) == Some(kept_revision)
            && revision(duplicate) == Some(duplicate_revision),
        "library files changed during duplicate check"
    );
    let quarantine = root.join(DUPLICATES);
    match fs::create_dir(&quarantine) {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error.into()),
    }
    anyhow::ensure!(
        fs::symlink_metadata(&quarantine)?.file_type().is_dir(),
        "duplicate recovery directory must be a real directory"
    );
    let slot = tempfile::Builder::new()
        .prefix("copy-")
        .tempdir_in(quarantine)?;
    let relative = duplicate.strip_prefix(root)?;
    let destination = slot.path().join(relative);
    fs::create_dir_all(destination.parent().unwrap_or(slot.path()))?;
    fs::rename(duplicate, &destination)?;
    let _ = slot.keep();
    tracing::info!(kept = %keeper.display(), moved = %destination.display(), "moved an identical book copy to recovery");
    Ok(())
}

fn scan(app: &App, root: &Path, state: &mut LibraryState, now: Instant) -> anyhow::Result<()> {
    let root = root.canonicalize()?;
    let root_identity = fs::metadata(&root).map(|m| (m.dev(), m.ino()))?;
    if state.root_identity != Some(root_identity) {
        *state = LibraryState {
            root_identity: Some(root_identity),
            ..LibraryState::default()
        };
    }
    let mut files = Vec::new();
    discover(&root, &mut files)?;
    let present: HashSet<_> = files.iter().map(|(path, _)| path.as_path()).collect();
    state
        .indexed
        .retain(|path, _| present.contains(path.as_path()));

    // Hash a stable snapshot before reconciling removals. A newly
    // written file or a failed read might be the last remaining copy.
    let mut complete = true;
    let mut groups: HashMap<String, Vec<(PathBuf, Revision)>> = HashMap::new();
    for (path, rev) in files {
        if revision(&path) != Some(rev)
            || rev
                .modified
                .elapsed()
                .is_ok_and(|age| age < Duration::from_secs(2))
        {
            complete = false;
            continue;
        }
        if state
            .indexed
            .get(&path)
            .is_none_or(|entry| entry.revision != rev)
        {
            let digest = match models::blake3_file(&path) {
                Ok(digest) if revision(&path) == Some(rev) => digest,
                _ => {
                    complete = false;
                    continue;
                }
            };
            state.indexed.insert(
                path.clone(),
                Indexed {
                    revision: rev,
                    hash: format!("blake3:{digest}"),
                    ready: false,
                    retry_at: None,
                },
            );
        }
        let hash = state.indexed[&path].hash.clone();
        groups.entry(hash).or_default().push((path, rev));
    }

    let books = app.books()?;
    let sources: HashMap<_, _> = books
        .iter()
        .map(|book| (book.content_hash.as_str(), Path::new(&book.source_path)))
        .collect();
    let mut ordered: Vec<_> = groups.iter_mut().collect();
    ordered
        .sort_by(|(a_hash, a), (b_hash, b)| a[0].1.size.cmp(&b[0].1.size).then(a_hash.cmp(b_hash)));
    for (hash, copies) in ordered {
        let existing = sources.get(hash.as_str()).copied();
        copies.sort_by(|(a, _), (b, _)| {
            let rank = |path: &Path| {
                (
                    existing != Some(path),
                    path.parent() == Some(root.as_path()),
                )
            };
            rank(a).cmp(&rank(b)).then(a.cmp(b))
        });
        let (keeper, kept_revision) = &copies[0];
        let ready = state.indexed[keeper].ready;
        let may_retry = state.indexed[keeper].retry_at.is_none_or(|at| at <= now);
        if !ready && may_retry {
            let result = app.preload_book(keeper);
            if revision(keeper) != Some(*kept_revision) {
                complete = false;
                continue;
            }
            if let Some(entry) = state.indexed.get_mut(keeper) {
                match result {
                    Ok(report) => {
                        tracing::info!(
                            book_id = report.book.id,
                            chunks = report.chunks,
                            "library book ready"
                        );
                        entry.ready = true;
                        entry.retry_at = None;
                    }
                    Err(error) => {
                        tracing::warn!(path = %keeper.display(), %error, "library indexing will retry");
                        entry.retry_at = Some(now + RETRY);
                    }
                }
            }
        }
        if state.indexed[keeper].ready {
            for (duplicate, duplicate_revision) in &copies[1..] {
                if let Err(error) = quarantine_duplicate(
                    &root,
                    keeper,
                    *kept_revision,
                    duplicate,
                    *duplicate_revision,
                    hash,
                ) {
                    tracing::warn!(path = %duplicate.display(), %error, "could not move duplicate book to recovery");
                }
            }
        }
    }

    let same_root = fs::metadata(&root).is_ok_and(|m| (m.dev(), m.ino()) == root_identity);
    if !complete || !same_root {
        state.missing_since.clear();
        return Ok(());
    }
    let mut removed = false;
    let mut verified_snapshot = false;
    for book in books {
        let path = Path::new(&book.source_path);
        let managed = path.starts_with(&root);
        let missing = fs::symlink_metadata(path)
            .is_err_and(|error| error.kind() == std::io::ErrorKind::NotFound);
        if !managed || !missing || groups.contains_key(&book.content_hash) {
            state.missing_since.remove(&book.id);
            continue;
        }
        let since = state.missing_since.entry(book.id).or_insert(now);
        if now.duration_since(*since) < REMOVAL_GRACE {
            continue;
        }
        if !verified_snapshot {
            // An indexing job may have taken minutes. Check that no new or
            // renamed copy appeared before using its earlier file snapshot
            // to decide that a book is gone.
            let mut current = Vec::new();
            discover(&root, &mut current)?;
            if current.iter().any(|(path, rev)| {
                state
                    .indexed
                    .get(path)
                    .is_none_or(|entry| entry.revision != *rev)
            }) || !fs::metadata(&root).is_ok_and(|m| (m.dev(), m.ino()) == root_identity)
            {
                state.missing_since.clear();
                break;
            }
            verified_snapshot = true;
        }
        if app.remove_missing_library_book(&book)? {
            state.missing_since.remove(&book.id);
            removed = true;
            tracing::info!(
                book_id = book.id,
                "removed tutor data for deleted library book"
            );
        }
    }
    if removed {
        app.refresh_library_memory()?;
    }
    Ok(())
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
    let mut state = LibraryState::default();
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
            state = LibraryState::default();
        }
        if watched.is_none()
            && let Some(identity) = identity
            && let Some(watcher) = &mut watcher
            && watcher.watch(root, RecursiveMode::Recursive).is_ok()
        {
            watched = Some(identity);
        }
        if let Err(error) = scan(app, root, &mut state, Instant::now()) {
            state.missing_since.clear();
            tracing::debug!(path = %root.display(), %error, "library scan incomplete");
        }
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
        let mut state = LibraryState::default();
        scan(&app, &shelf, &mut state, Instant::now())?;
        assert!(app.active_books()?.is_empty());
        let books = app.books()?;
        assert_eq!(books.len(), 1);
        let id = books[0].id;
        let store = Store::open(&app.paths().db_path())?;
        let vectors = store.child_vectors(id)?;
        assert!(!vectors.is_empty());

        let moved = shelf.join("Renamed.md");
        fs::rename(&first, &moved)?;
        scan(&app, &shelf, &mut state, Instant::now())?;
        assert_eq!(app.book(id)?.source_path, moved.to_string_lossy());
        assert_eq!(app.books()?.len(), 1);
        assert!(app.active_books()?.is_empty());
        assert_eq!(app.ingest(&moved, None, None)?.book.id, id);
        assert_eq!(app.active_books()?[0].id, id);
        assert_eq!(store.child_vectors(id)?[0].id, vectors[0].id);
        Ok(())
    }
    #[test]
    fn duplicates_are_recoverable_and_removed_books_lose_their_index_and_history()
    -> anyhow::Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path().join("Library");
        fs::create_dir_all(root.join("Programming"))?;
        let keeper = root.join("Programming/Notes.md");
        let copy = root.join("Copy.md");
        let outside = temp.path().join("Outside.md");
        let text = "# Programming\n\nThe unique term cacheline is used in this example.";
        fs::write(&keeper, text)?;
        fs::copy(&keeper, &copy)?;
        fs::write(&outside, "# Elsewhere\n\nA separate library.")?;
        for path in [&keeper, &copy] {
            fs::File::open(path)?.set_modified(SystemTime::now() - Duration::from_secs(5))?;
        }
        let app = App::from_config(AppConfig::test_config(BookPaths {
            models_dir: temp.path().join("models"),
            state_dir: temp.path().join("state"),
            runtime_dir: temp.path().join("runtime"),
        }))?;
        let external = app.ingest(&outside, None, None)?.book;
        let now = Instant::now();
        let mut state = LibraryState::default();
        scan(&app, &root, &mut state, now)?;
        let store = Store::open(&app.paths().db_path())?;
        let book = app
            .books()?
            .into_iter()
            .find(|b| b.id != external.id)
            .unwrap();
        assert_eq!(Path::new(&book.source_path), keeper);
        assert!(!copy.exists());
        let recovered = fs::read_dir(root.join(DUPLICATES))?
            .next()
            .unwrap()?
            .path()
            .join("Copy.md");
        assert_eq!(fs::read_to_string(&recovered)?, text);
        assert_eq!(app.books()?.len(), 2);
        let session = store.new_session(book.id, "Conversation")?;
        store.add_message(session, "user", "cacheline question", "[]", None)?;
        store.record_event("test.event", Some(book.id), None, "{}")?;
        assert!(!store.child_vectors(book.id)?.is_empty());
        assert!(
            !store
                .search_messages(Some(book.id), "cacheline", 5)?
                .is_empty()
        );

        // A rename keeps the original database identity, even across scans.
        let moved = root.join("Moved.md");
        fs::rename(&keeper, &moved)?;
        scan(&app, &root, &mut state, now)?;
        assert_eq!(Path::new(&app.book(book.id)?.source_path), moved);
        assert_eq!(store.session_messages(session)?.len(), 1);

        fs::remove_file(moved)?;
        fs::remove_file(outside)?;
        scan(&app, &root, &mut state, now)?;
        assert!(app.book(book.id).is_ok());
        scan(&app, &root, &mut state, now + REMOVAL_GRACE)?;
        assert!(app.book(book.id).is_err());
        assert!(app.book(external.id).is_ok());
        assert!(store.child_vectors(book.id)?.is_empty());
        assert!(store.session_messages(session)?.is_empty());
        assert!(store.search_messages(None, "cacheline", 5)?.is_empty());
        assert!(store.recent_events(book.id, 5)?.is_empty());
        assert_eq!(store.embedding_generation(book.id)?, -1);
        assert!(recovered.exists());

        // Restoring an identical source creates a fresh identity, with
        // no chance of inheriting a deleted book's sidebar references.
        fs::copy(recovered, &copy)?;
        fs::File::open(&copy)?.set_modified(SystemTime::now() - Duration::from_secs(5))?;
        scan(&app, &root, &mut state, now + REMOVAL_GRACE)?;
        let restored = app
            .books()?
            .into_iter()
            .find(|b| b.id != external.id)
            .unwrap();
        assert!(restored.id > book.id);
        Ok(())
    }
}
