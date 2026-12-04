use std::ffi::CString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use wabi::wallpaper::{Revision, models::sha256};

use crate::power;

#[derive(Debug, Serialize, Deserialize)]
pub struct ImageInfo {
    pub width: u32,
    pub height: u32,
    pub extension: String,
    pub sha256: String,
    pub bytes: u64,
    pub modified: Option<u64>,
}

pub fn candidate(path: &Path) -> bool {
    if path
        .file_name()
        .is_none_or(|name| name.as_bytes().starts_with(b"."))
    {
        return false;
    }
    match path
        .extension()
        .map(|s| s.to_string_lossy().to_ascii_lowercase())
        .as_deref()
    {
        Some("part" | "crdownload" | "download" | "tmp" | "temp") => false,
        Some(
            "jpg" | "jpeg" | "jpe" | "jfif" | "png" | "webp" | "avif" | "gif" | "bmp" | "tif"
            | "tiff" | "heic" | "heif" | "jxl" | "apng",
        ) => true,
        _ => format(path).is_ok(),
    }
}

pub(crate) fn open(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
}

pub fn digest(path: &Path) -> Result<String> {
    let mut source = open(path)?;
    ensure!(source.metadata()?.is_file(), "expected a regular file");
    Ok(sha256(&mut source)?)
}

pub(crate) fn format(path: &Path) -> Result<(&'static str, bool)> {
    let mut source = open(path)?;
    let mut header = [0; 32];
    source.read_exact(&mut header)?;
    let (coder, unassessed) = match &header {
        [0xFF, 0xD8, 0xFF, ..] => ("JPEG", false),
        b if b.starts_with(b"\x89PNG\r\n\x1a\n") => ("PNG", png_has_animation(path)?),
        b if b.starts_with(b"RIFF") && &b[8..12] == b"WEBP" => {
            ("WEBP", &b[12..16] == b"VP8X" && b[20] & 0x02 != 0)
        }
        b if b.starts_with(b"GIF87a") || b.starts_with(b"GIF89a") => ("GIF", true),
        b if b.starts_with(b"BM") => ("BMP", false),
        b if b.starts_with(b"II*\0") || b.starts_with(b"MM\0*") => ("TIFF", true),
        b if &b[4..8] == b"ftyp" && matches!(&b[8..12], b"avif" | b"avis") => {
            ("AVIF", &b[8..12] == b"avis")
        }
        b if &b[4..8] == b"ftyp" && matches!(&b[8..12], b"heic" | b"heix" | b"mif1" | b"msf1") => {
            ("HEIC", true)
        }
        b if b.starts_with(b"\xff\x0a")
            || b.starts_with(b"\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a") =>
        {
            ("JXL", true)
        }
        _ => bail!("unrecognized image format"),
    };
    Ok((coder, unassessed))
}

fn png_has_animation(path: &Path) -> Result<bool> {
    use std::io::{Seek, SeekFrom};
    let mut file = open(path)?;
    file.seek(SeekFrom::Start(8))?;
    loop {
        let mut chunk = [0; 8];
        file.read_exact(&mut chunk)?;
        match &chunk[4..] {
            b"acTL" => return Ok(true),
            b"IDAT" | b"IEND" => return Ok(false),
            _ => {
                let length = u32::from_be_bytes(chunk[..4].try_into()?);
                file.seek(SeekFrom::Current(i64::from(length) + 4))?;
            }
        }
    }
}

pub fn prepare(path: &Path, preview: &Path) -> Result<(ImageInfo, Option<String>)> {
    power::require_ac()?;
    let meta = fs::symlink_metadata(path)?;
    ensure!(meta.is_file(), "expected a regular file");
    let mut info = ImageInfo {
        width: 0,
        height: 0,
        extension: path
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("image")
            .to_ascii_lowercase(),
        sha256: digest(path)?,
        bytes: meta.len(),
        modified: meta
            .modified()
            .ok()
            .and_then(|v| v.duration_since(SystemTime::UNIX_EPOCH).ok())
            .map(|v| v.as_secs()),
    };
    let inspect = (|| -> Result<Option<String>> {
        ensure!(
            meta.len() <= 256 * 1024 * 1024,
            "image exceeds the 256 MiB processing limit"
        );
        let (coder, unassessed) = format(path)?;
        info.extension = match coder {
            "JPEG" => {
                if info.extension == "jpeg" {
                    "jpeg"
                } else {
                    "jpg"
                }
            }
            "TIFF" => "tiff",
            "AVIF" => "avif",
            _ => coder,
        }
        .to_ascii_lowercase();
        let input = open(path)?;
        let mut stdout = tempfile::tempfile()?;
        let mut stderr = tempfile::tempfile()?;
        let mut decoder = Command::new("magick");
        decoder
            .args([
                "-regard-warnings",
                "-limit",
                "thread",
                "2",
                "-limit",
                "time",
                "30",
                "-limit",
                "area",
                "112MP",
                "-limit",
                "width",
                "24000",
                "-limit",
                "height",
                "24000",
                "-limit",
                "memory",
                "256MiB",
                "-limit",
                "map",
                "512MiB",
                "-limit",
                "disk",
                "1GiB",
            ])
            .arg(format!("{coder}:-[0]"))
            .args(["-auto-orient", "-format", "%w %h", "-write", "info:-"])
            .args([
                "-thumbnail",
                "1008x1008>",
                "-colorspace",
                "sRGB",
                "-background",
                "white",
                "-alpha",
                "remove",
                "-alpha",
                "off",
                "-strip",
                "-depth",
                "8",
                "-define",
                "png:color-type=2",
            ])
            .arg(preview)
            .stdin(Stdio::from(input))
            .stdout(Stdio::from(stdout.try_clone()?))
            .stderr(Stdio::from(stderr.try_clone()?));
        let status = power::run(&mut decoder, Duration::from_secs(35), "image preview")
            .context("running ImageMagick")?;
        if !status.success() {
            stderr.rewind()?;
            let mut message = Vec::new();
            stderr.take(512).read_to_end(&mut message)?;
            bail!(
                "image decode failed: {}",
                String::from_utf8_lossy(&message)
                    .trim()
                    .chars()
                    .take(180)
                    .collect::<String>()
            );
        }
        stdout.rewind()?;
        let mut dimensions = String::new();
        stdout.take(128).read_to_string(&mut dimensions)?;
        let (width, height) = dimensions
            .split_once(' ')
            .context("missing image dimensions")?;
        info.width = width.parse()?;
        info.height = height.parse()?;
        ensure!(info.width > 0 && info.height > 0, "empty image");
        Ok(unassessed.then(|| "multi-frame format requires manual review".into()))
    })();
    match inspect {
        Err(error) if error.is::<power::AcRequired>() => Err(error),
        Err(error) => Ok((info, Some(format!("{error:#}")))),
        Ok(review) => Ok((info, review)),
    }
}

fn rename_noclobber(from: &Path, to: &Path) -> io::Result<bool> {
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    // Both path buffers live through the syscall. RENAME_NOREPLACE keeps an
    // unrelated file safe even when it appears after collision checking.
    let ret = unsafe {
        libc::renameat2(
            libc::AT_FDCWD,
            from.as_ptr(),
            libc::AT_FDCWD,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if ret == 0 {
        return Ok(true);
    }
    let error = io::Error::last_os_error();
    match error.raw_os_error() {
        Some(libc::EXDEV | libc::EOPNOTSUPP | libc::ENOSYS | libc::EINVAL) => Ok(false),
        _ => Err(error),
    }
}

pub fn move_verified(from: &Path, to: &Path, hash: &str) -> Result<()> {
    let parent = to.parent().context("destination has no parent")?;
    let source_parent = from.parent().context("source has no parent")?;
    if to.symlink_metadata().is_ok() {
        ensure!(
            digest(to)? == hash,
            "destination already exists with different contents"
        );
    } else {
        let mut source = open(from).with_context(|| format!("opening {}", from.display()))?;
        let source_metadata = source.metadata()?;
        ensure!(
            source_metadata.is_file(),
            "source changed to a non-regular file"
        );
        let revision = Revision::from(&source_metadata);
        ensure!(
            sha256(&mut source)? == hash && Revision::read(from)? == revision,
            "source changed after classification"
        );
        fs::create_dir_all(parent)?;
        if rename_noclobber(from, to)? {
            File::open(parent)?.sync_all()?;
            File::open(source_parent)?.sync_all()?;
            return Ok(());
        }

        // Copy through a private temporary file when the inbox and stash are
        // on different mounts. Publish only after the copy matches the journal.
        publish_copy(&mut source, from, to, hash, revision)?;
    }

    File::open(parent)?.sync_all()?;
    // A new download may reuse the inbox path after publication. Remove only
    // the source that still matches the journal entry.
    if let Ok(revision) = Revision::read(from)
        && digest(from)? == hash
        && Revision::read(from)? == revision
    {
        fs::remove_file(from)?;
        File::open(source_parent)?.sync_all()?;
    }
    Ok(())
}

pub fn copy_verified(from: &Path, to: &Path, hash: &str) -> Result<()> {
    let mut source = open(from)?;
    let metadata = source.metadata()?;
    ensure!(metadata.is_file(), "expected a regular file");
    let revision = Revision::from(&metadata);
    publish_copy(&mut source, from, to, hash, revision)?;
    File::open(to.parent().context("destination has no parent")?)?.sync_all()?;
    Ok(())
}

fn publish_copy(
    source: &mut File,
    from: &Path,
    to: &Path,
    hash: &str,
    revision: Revision,
) -> Result<()> {
    source.rewind()?;
    let source_metadata = source.metadata()?;
    let parent = to.parent().context("destination has no parent")?;
    let mut temporary = tempfile::Builder::new()
        .prefix(".stash-copy-")
        .tempfile_in(parent)?;
    io::copy(source, &mut temporary)?;
    ensure!(
        digest(temporary.path())? == hash && Revision::read(from)? == revision,
        "source changed while copying"
    );
    let times = fs::FileTimes::new().set_modified(source_metadata.modified()?);
    temporary.as_file().set_times(times)?;
    temporary
        .as_file()
        .set_permissions(fs::Permissions::from_mode(source_metadata.mode() & 0o777))?;
    temporary.as_file().sync_all()?;
    temporary.persist_noclobber(to)?;
    Ok(())
}
