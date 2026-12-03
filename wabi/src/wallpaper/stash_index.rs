use std::path::PathBuf;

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
