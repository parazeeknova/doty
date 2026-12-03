use std::path::{Path, PathBuf};

pub fn database_path() -> PathBuf {
    std::env::var_os("WALLPAPER_STASH_STATE")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var_os("XDG_STATE_HOME")
                .map(PathBuf::from)
                .unwrap_or_else(|| crate::home_dir().join(".local/state"))
                .join("doty/wallpaper-stash")
        })
        .join("index.sqlite3")
}

pub fn desktop_paths(database: &Path) -> rusqlite::Result<Vec<PathBuf>> {
    let connection = rusqlite::Connection::open_with_flags(
        database,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    let mut query = connection
        .prepare("SELECT destination FROM images WHERE state = 'ready' AND desktop = 1")?;
    query
        .query_map([], |row| row.get::<_, String>(0).map(PathBuf::from))?
        .collect()
}
