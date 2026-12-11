use std::path::PathBuf;

/// All on-disk locations for apos-book, resolved from XDG variables.
///
/// Layout mirrors the other Apostrophe daemons:
/// - models (downloaded weights): `$XDG_DATA_HOME/apos/book-tutor/models`
///   (the one unified model store, same convention as wallpaper-stash)
/// - state (SQLite library, master memory): `$XDG_STATE_HOME/apos-book`
///   (the systemd `StateDirectory=apos-book`)
/// - socket: `$XDG_RUNTIME_DIR/apos-book.sock`
///
/// `APOS_BOOK_HOME` overrides everything (used by tests and manual runs):
/// `<root>/data`, `<root>/state`, `<root>/runtime`.
#[derive(Debug, Clone)]
pub struct BookPaths {
    pub models_dir: PathBuf,
    pub state_dir: PathBuf,
    pub runtime_dir: PathBuf,
}

impl BookPaths {
    pub fn from_env() -> Self {
        if let Some(root) = std::env::var_os("APOS_BOOK_HOME") {
            let root = PathBuf::from(root);
            return Self {
                models_dir: root.join("data/apos/book-tutor/models"),
                state_dir: root.join("state/apos-book"),
                runtime_dir: root.join("runtime"),
            };
        }
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/tmp"));
        let data = std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".local/share"));
        let state = std::env::var_os("XDG_STATE_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".local/state"));
        let runtime = std::env::var_os("XDG_RUNTIME_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/tmp"));
        let models_dir = std::env::var_os("APOS_BOOK_MODELS_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| data.join("apos/book-tutor/models"));
        Self {
            models_dir,
            state_dir: state.join("apos-book"),
            runtime_dir: runtime,
        }
    }

    pub fn db_path(&self) -> PathBuf {
        self.state_dir.join("library.db")
    }

    pub fn socket_path(&self) -> PathBuf {
        self.runtime_dir.join("apostrophe-tutor.sock")
    }

    /// Legacy alias bound alongside the primary socket so older
    /// scripts/clients keep working.
    pub fn socket_alias_path(&self) -> PathBuf {
        self.runtime_dir.join("apos-book.sock")
    }

    pub fn master_memory_path(&self) -> PathBuf {
        self.state_dir.join("MASTER_MEMORY.md")
    }

    pub fn ensure_dirs(&self) -> std::io::Result<()> {
        std::fs::create_dir_all(&self.models_dir)?;
        std::fs::create_dir_all(&self.state_dir)?;
        std::fs::create_dir_all(&self.runtime_dir)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn socket_and_db_live_in_the_right_places() {
        let paths = BookPaths {
            models_dir: PathBuf::from("/x/models"),
            state_dir: PathBuf::from("/x/state/apos-book"),
            runtime_dir: PathBuf::from("/run/user/1000"),
        };
        assert_eq!(
            paths.db_path(),
            PathBuf::from("/x/state/apos-book/library.db")
        );
        assert_eq!(
            paths.socket_path(),
            PathBuf::from("/run/user/1000/apostrophe-tutor.sock")
        );
        assert_eq!(
            paths.socket_alias_path(),
            PathBuf::from("/run/user/1000/apos-book.sock")
        );
        assert_eq!(
            paths.master_memory_path(),
            PathBuf::from("/x/state/apos-book/MASTER_MEMORY.md")
        );
    }
}
