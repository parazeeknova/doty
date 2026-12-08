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

pub fn thumbnail_cache() -> PathBuf {
    std::env::var_os("WALLPAPER_THUMB_CACHE")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::home_dir().join(".cache/quickshell/wallpaper_switcher/thumbs"))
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
