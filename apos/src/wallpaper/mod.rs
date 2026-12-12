use std::fs::{self, Metadata};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

pub mod models;
pub mod outline;
pub mod palette;
pub mod stash_index;
pub mod style;

pub fn personal_wallpapers_dir() -> PathBuf {
    crate::home_dir().join("Pictures/Wallpapers")
}

pub fn thumbnail_cache() -> PathBuf {
    std::env::var_os("WALLPAPER_THUMB_CACHE")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::home_dir().join(".cache/quickshell/wallpaper_switcher/thumbs"))
}

pub fn applied_wallpaper_paths() -> Vec<PathBuf> {
    use std::os::unix::ffi::OsStringExt;

    let runtime = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(format!("/run/user/{}", unsafe { libc::geteuid() })))
        .join("apos/wallpaper-applied");
    let fallback = crate::cache_dir().join("wallpaper-applied");
    let mut paths = Vec::new();
    if let Ok(bytes) = fs::read(&runtime).or_else(|_| fs::read(fallback)) {
        paths.extend(
            bytes
                .split(|byte| *byte == 0)
                .enumerate()
                .filter(|(i, part)| matches!(*i, 0 | 2) && !part.is_empty())
                .map(|(_, part)| PathBuf::from(std::ffi::OsString::from_vec(part.to_vec()))),
        );
    }
    paths
}

pub fn is_wallpaper_artifact(suffix: &str) -> bool {
    matches!(suffix, "jpg" | "json" | "mp4" | "palette-v2.json")
        || ["outline-v", "colonies-v"].iter().any(|prefix| {
            suffix
                .strip_prefix(prefix)
                .and_then(|suffix| suffix.strip_suffix(".bmp"))
                .is_some_and(|version| {
                    !version.is_empty() && version.bytes().all(|b| b.is_ascii_digit())
                })
        })
}

/// Clear disposable caches for a source just moved to Trash.
pub fn cleanup_deleted_wallpaper(source: &Path) -> std::io::Result<()> {
    if !fs::symlink_metadata(source)
        .is_err_and(|error| error.kind() == std::io::ErrorKind::NotFound)
    {
        return Ok(());
    }
    let cache = thumbnail_cache();
    let hash = wallpaper_hash(source);
    style::discard_previews(&cache.join(format!("{hash}.jpg")));
    if let Ok(entries) = fs::read_dir(cache) {
        let prefix = format!("{hash}.");
        for entry in entries.flatten() {
            if entry
                .file_name()
                .to_str()
                .and_then(|name| name.strip_prefix(&prefix))
                .is_some_and(is_wallpaper_artifact)
            {
                let _ = fs::remove_file(entry.path());
            }
        }
    }
    style::cleanup_missing_renders()
}

pub fn wallpaper_hash(path: &Path) -> String {
    let mut hasher = DefaultHasher::new();
    path.to_string_lossy().hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

pub fn is_video(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| matches!(ext.to_ascii_lowercase().as_str(), "mp4" | "webm"))
}

pub fn supports_outline(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| {
            matches!(
                ext.to_ascii_lowercase().as_str(),
                "jpg" | "jpeg" | "png" | "webp"
            )
        })
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub struct Revision {
    modified: SystemTime,
    inode: u64,
    size: u64,
    changed: i64,
    changed_ns: i64,
}

impl Revision {
    pub fn read(path: &Path) -> std::io::Result<Self> {
        let meta = fs::metadata(path)?;
        Ok(Self::from(&meta))
    }

    pub fn newer_than(self, cached: &Metadata) -> bool {
        (self.changed, self.changed_ns) > (cached.mtime(), cached.mtime_nsec())
    }
}

impl From<&Metadata> for Revision {
    fn from(meta: &Metadata) -> Self {
        Self {
            modified: meta.modified().unwrap_or(SystemTime::UNIX_EPOCH),
            inode: meta.ino(),
            size: meta.len(),
            changed: meta.ctime(),
            changed_ns: meta.ctime_nsec(),
        }
    }
}
