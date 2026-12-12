use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::Path;
#[cfg(any(not(test), feature = "wallpaper-stash"))]
use std::process::Command;
#[cfg(not(test))]
use std::process::Stdio;
use std::time::Duration;

pub fn lock_install(dir: &Path) -> io::Result<File> {
    fs::create_dir_all(dir)?;
    let lock = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(dir.join(".install.lock"))?;
    lock.lock()?;
    Ok(lock)
}

const DOWNLOAD_NOTICE_INTERVAL: Duration = Duration::from_secs(300);

pub fn notify_model(icon: &str, title: &str, body: &str) -> bool {
    #[cfg(test)]
    {
        let _ = (icon, title, body);
        false
    }
    #[cfg(not(test))]
    {
        use std::os::unix::fs::FileTypeExt;

        let mut command = Command::new("notify-send");
        if std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_none_or(|address| address.is_empty()) {
            let socket = format!("/run/user/{}/bus", unsafe { libc::geteuid() });
            if fs::metadata(&socket).is_ok_and(|m| m.file_type().is_socket()) {
                command.env("DBUS_SESSION_BUS_ADDRESS", format!("unix:path={socket}"));
            }
        }
        command
            .args([
                "--app-name=Apostrophe",
                "--icon",
                icon,
                "--hint=boolean:transient:true",
                "--expire-time=6000",
                "--",
                title,
                body,
            ])
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
    }
}

/// The caller holds the model store's install lock. One short notice
/// covers the files in a download batch and its immediate retries.
pub fn announce_download(dir: &Path, product: &str) {
    announce_if_due(dir, || {
        notify_model(
            "folder-download",
            &format!("Downloading {product} models"),
            "Fetching local model files. Apostrophe verifies each download before use.",
        )
    });
}

fn announce_if_due(dir: &Path, send: impl FnOnce() -> bool) {
    let stamp = dir.join(".last-download-notice");
    if stamp
        .metadata()
        .and_then(|metadata| metadata.modified())
        .is_ok_and(|time| time.elapsed().unwrap_or_default() < DOWNLOAD_NOTICE_INTERVAL)
    {
        return;
    }
    if send() {
        let _ = crate::state_file::atomic_write(&stamp, b"");
    }
}

#[cfg(feature = "wallpaper-stash")]
pub fn sha256(source: &mut impl io::Read) -> io::Result<String> {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    let mut buffer = [0; 64 * 1024];
    loop {
        match source.read(&mut buffer) {
            Ok(0) => return Ok(sha256_hex(hash.finalize().into())),
            Ok(count) => hash.update(&buffer[..count]),
            Err(err) if err.kind() == io::ErrorKind::Interrupted => continue,
            Err(err) => return Err(err),
        }
    }
}

#[cfg(feature = "wallpaper-stash")]
pub fn sha256_hex(digest: [u8; 32]) -> String {
    use std::fmt::Write;
    let mut hex = String::with_capacity(64);
    for byte in digest {
        write!(hex, "{byte:02x}").expect("writing to a String cannot fail");
    }
    hex
}

#[cfg(feature = "wallpaper-stash")]
pub fn download_verified(
    dir: &Path,
    name: &str,
    url: &str,
    size: u64,
    hash: &str,
) -> io::Result<()> {
    let _lock = lock_install(dir)?;
    let path = dir.join(name);
    let verified = dir.join(format!(".{name}.sha256"));
    if let Ok(mut existing) = File::open(&path)
        && existing.metadata()?.len() == size
    {
        let marker_current = verified
            .metadata()
            .and_then(|meta| meta.modified())
            .is_ok_and(|stamp| {
                existing
                    .metadata()
                    .and_then(|meta| meta.modified())
                    .is_ok_and(|time| time <= stamp)
            })
            && fs::read_to_string(&verified).is_ok_and(|value| value == hash);
        if marker_current || sha256(&mut existing)? == hash {
            if !marker_current {
                crate::state_file::atomic_write(&verified, hash.as_bytes())?;
            }
            return Ok(());
        }
    }

    let partial = dir.join(format!(".{name}.download"));
    if partial
        .symlink_metadata()
        .is_ok_and(|meta| !meta.is_file() || meta.len() > size)
    {
        fs::remove_file(&partial)?;
    }
    let complete = partial.metadata().is_ok_and(|meta| meta.len() == size);
    if !complete {
        eprintln!("Downloading {name} ({:.0} MB)", size as f64 / 1_000_000.0);
        announce_download(dir, "Wallpaper Stash");
        let status = Command::new("curl")
            .args([
                "--disable",
                "--fail",
                "--location",
                "--silent",
                "--show-error",
                "--proto",
                "=https",
                "--proto-redir",
                "=https",
                "--connect-timeout",
                "15",
                "--speed-limit",
                "1024",
                "--speed-time",
                "60",
                "--max-time",
                "600",
                "--max-filesize",
                &size.to_string(),
                "--continue-at",
                "-",
                "--output",
            ])
            .arg(&partial)
            .arg(url)
            .status()?;
        if !status.success() {
            return Err(io::Error::other(format!(
                "download of {name} was interrupted"
            )));
        }
    }
    let mut downloaded = File::open(&partial)?;
    if downloaded.metadata()?.len() != size || sha256(&mut downloaded)? != hash {
        fs::remove_file(&partial)?;
        return Err(io::Error::other(format!(
            "SHA-256 or size verification failed for {name}"
        )));
    }
    downloaded.sync_all()?;
    fs::rename(partial, path)?;
    File::open(dir)?.sync_all()?;
    crate::state_file::atomic_write(&verified, hash.as_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn download_notice_covers_multiple_files_and_immediate_retries() {
        let dir = tempfile::tempdir().unwrap();
        announce_if_due(dir.path(), || false);
        assert!(!dir.path().join(".last-download-notice").exists());
        announce_if_due(dir.path(), || true);
        announce_if_due(dir.path(), || {
            panic!("sent a second notice inside the cooldown")
        });

        let stamp = dir.path().join(".last-download-notice");
        File::open(&stamp)
            .unwrap()
            .set_modified(std::time::SystemTime::now() - DOWNLOAD_NOTICE_INTERVAL)
            .unwrap();
        let retried = std::cell::Cell::new(false);
        announce_if_due(dir.path(), || {
            retried.set(true);
            true
        });
        assert!(retried.get());
    }

    #[test]
    fn tests_never_send_desktop_model_notifications() {
        assert!(!notify_model(
            "folder-download",
            "Test notice",
            "Test fixture"
        ));
    }
}
