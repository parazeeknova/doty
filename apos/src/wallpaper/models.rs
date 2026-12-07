use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::Path;
use std::process::{Command, Stdio};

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

pub fn notify_model(title: &str, body: &str) -> bool {
    Command::new("notify-send")
        .args([
            "--app-name=Apostrophe",
            "--icon=image-x-generic",
            title,
            body,
        ])
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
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

    eprintln!("Downloading {name} ({:.0} MB)", size as f64 / 1_000_000.0);
    notify_model("Downloading wallpaper model", name);
    let partial = dir.join(format!(".{name}.download"));
    if partial
        .symlink_metadata()
        .is_ok_and(|meta| !meta.is_file() || meta.len() > size)
    {
        fs::remove_file(&partial)?;
    }
    let complete = partial.metadata().is_ok_and(|meta| meta.len() == size);
    if !complete {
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
