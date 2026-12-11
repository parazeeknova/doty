//! Unified model store.
//!
//! Every weight apos-book needs lives in ONE directory
//! (`$XDG_DATA_HOME/apos/book-tutor/models`, see [`crate::paths`]) and is
//! fetched on first use by the exact pattern wallpaper-stash uses for its
//! models (`apos/src/wallpaper/models.rs`): a flocked install lock,
//! size + SHA-256 verification with a `.​<name>.sha256` marker, resumable
//! HTTPS-only `curl` downloads to a_staged partial file, atomic rename,
//! directory fsync, and a desktop notification. Nothing is downloaded at
//! Nix build time; the manifest below pins revision, size and hash for
//! every file so a download is always verified before use.

use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use anyhow::{Context, Result};

/// One pinned file in the manifest: (local name, size, sha256).
#[derive(serde::Deserialize)]
pub struct ModelFile {
    pub local: &'static str,
    pub size: u64,
    pub sha256: &'static str,
}

#[derive(serde::Deserialize)]
pub struct ModelStage {
    pub name: &'static str,
    /// `https://huggingface.co/<repo>/resolve/<revision>` prefix.
    pub remote_base: &'static str,
    /// (remote path inside the repo, manifest entry)
    #[serde(borrow)]
    pub files: Vec<(&'static str, ModelFile)>,
}

/// Local file names inside the unified models directory.
pub const EMBED_GRAPH: &str = "embed.onnx";
pub const EMBED_DATA: &str = "embed.onnx_data";
pub const EMBED_TOKENIZER: &str = "embed-tokenizer.json";
pub const RERANK_MODEL: &str = "rerank.onnx";
pub const RERANK_TOKENIZER: &str = "rerank-tokenizer.json";
pub const RERANK_HEAD2: &str = "rerank-head2.safetensors";
pub const RERANK_HEAD3: &str = "rerank-head3.safetensors";
pub const RERANK_HEAD4: &str = "rerank-head4.safetensors";
pub const GUARD_MODEL: &str = "guard.onnx";
pub const GUARD_TOKENIZER: &str = "guard-tokenizer.json";
pub const TUTOR_GGUF: &str = "tutor-qwen3.5-4b-q4_k_m.gguf";
pub const ROUTER_GGUF: &str = "router-qwen3.5-0.8b-q4_k_m.gguf";
pub const VISION_MMPROJ: &str = "vision-mmproj.gguf";

static STAGES: std::sync::LazyLock<Vec<ModelStage>> = std::sync::LazyLock::new(|| {
    serde_json::from_str(include_str!("manifest.json"))
        .expect("valid pinned Book Tutor model manifest")
});

pub fn stage(name: &str) -> Result<&'static ModelStage> {
    STAGES
        .iter()
        .find(|s| s.name == name)
        .with_context(|| format!("unknown model stage {name}"))
}

/// Filename the EmbeddingGemma graph records for its external weights.
/// ONNX Runtime resolves external data by this recorded name next to
/// the model file, so the unified store keeps a compatibility symlink
/// under that name pointing at our canonical local name.
pub const EMBED_EXTERNAL_NAME: &str = "model_quantized.onnx_data";

pub fn ensure_external_links(dir: &Path) {
    let target = dir.join(EMBED_DATA);
    let link = dir.join(EMBED_EXTERNAL_NAME);
    if target.is_file() && !link.exists() {
        let _ = std::os::unix::fs::symlink(EMBED_DATA, &link);
    }
}

/// Download (or verify) every file of one stage; returns the local paths.
pub fn install(dir: &Path, stage_name: &str) -> Result<Vec<PathBuf>> {
    let stage = stage(stage_name)?;
    let mut paths = Vec::new();
    for &(remote, ref file) in stage.files.iter() {
        let path = dir.join(file.local);
        if dir.starts_with("/nix/store")
            && path.metadata().is_ok_and(|m| m.len() == file.size)
            && fs::read_to_string(dir.join(format!(".{}.sha256", file.local)))
                .is_ok_and(|marker| marker.trim() == file.sha256)
        {
            paths.push(path);
            continue;
        }
        download_verified(
            dir,
            file.local,
            &format!("{}/{remote}", stage.remote_base),
            file.size,
            file.sha256,
        )?;
        paths.push(dir.join(file.local));
    }
    if stage.name == "embed" {
        ensure_external_links(dir);
    }
    Ok(paths)
}

/// Download stages by name, or everything for `"all"`.
pub fn install_all(dir: &Path, what: &str) -> Result<()> {
    if what == "all" {
        for stage in STAGES.iter() {
            install(dir, stage.name)?;
        }
        Ok(())
    } else {
        install(dir, what)?;
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct ModelStatus {
    pub stage: String,
    pub file: String,
    pub present: bool,
    pub verified: bool,
    pub size: u64,
}

pub fn status(dir: &Path) -> Vec<ModelStatus> {
    let mut out = Vec::new();
    for stage in STAGES.iter() {
        for &(_, ref file) in stage.files.iter() {
            let path = dir.join(file.local);
            let marker = dir.join(format!(".{}.sha256", file.local));
            let present = path.is_file();
            let verified = present
                && path.metadata().is_ok_and(|m| m.len() == file.size)
                && fs::read_to_string(&marker).is_ok_and(|v| v.trim() == file.sha256);
            out.push(ModelStatus {
                stage: stage.name.to_string(),
                file: file.local.to_string(),
                present,
                verified,
                size: file.size,
            });
        }
    }
    out
}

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

pub fn sha256_hex(digest: [u8; 32]) -> String {
    use std::fmt::Write;
    let mut hex = String::with_capacity(64);
    for byte in digest {
        write!(hex, "{byte:02x}").expect("writing to a String cannot fail");
    }
    hex
}

pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = File::open(path).with_context(|| format!("opening {}", path.display()))?;
    Ok(sha256(&mut file)?)
}

fn lock_install(dir: &Path) -> io::Result<File> {
    fs::create_dir_all(dir)?;
    let lock = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(dir.join(".install.lock"))?;
    lock.lock()?;
    Ok(lock)
}

fn notify_model(title: &str, body: &str) -> bool {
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

fn atomic_write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, bytes)?;
    fs::rename(&tmp, path)
}

/// The wallpaper-stash download contract, unchanged in substance:
/// verified-by-marker fast path, resumable HTTPS-only curl into a staged
/// partial, size+SHA-256 check, atomic rename, directory fsync.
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
            && fs::read_to_string(&verified).is_ok_and(|value| value.trim() == hash);
        if marker_current || sha256(&mut existing)? == hash {
            if !marker_current {
                atomic_write(&verified, hash.as_bytes())?;
            }
            return Ok(());
        }
    }

    if std::env::var_os("APOS_BOOK_OFFLINE").as_deref() == Some(std::ffi::OsStr::new("1")) {
        return Err(io::Error::other(format!(
            "offline mode requires a verified local copy of {name}"
        )));
    }

    tracing::info!("downloading {name} ({:.0} MB)", size as f64 / 1_000_000.0);
    notify_model("Downloading book-tutor model", name);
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
                "7200",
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
    fs::rename(partial, &path)?;
    File::open(dir)?.sync_all()?;
    atomic_write(&verified, hash.as_bytes())
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use super::*;

    #[test]
    fn manifest_stages_are_complete_and_unique() {
        let names: Vec<_> = STAGES.iter().map(|s| s.name).collect();
        assert_eq!(
            names,
            ["embed", "rerank", "guard", "tutor", "router", "vision"]
        );
        let mut locals = Vec::new();
        for stage in STAGES.iter() {
            assert!(!stage.files.is_empty(), "{} has no files", stage.name);
            for &(_, ref file) in stage.files.iter() {
                assert!(file.size > 0);
                assert_eq!(file.sha256.len(), 64);
                assert!(!locals.contains(&file.local), "duplicate {}", file.local);
                locals.push(file.local);
            }
        }
    }

    #[test]
    fn download_verified_skips_verified_file() {
        let dir = tempfile::tempdir().unwrap();
        let body = b"pinned weights";
        let hash = sha256(&mut &body[..]).unwrap();
        fs::write(dir.path().join("m.onnx"), body).unwrap();
        // Marker newer than the file with the right hash: no download attempted
        // (the URL is intentionally unreachable; success proves the fast path).
        fs::write(dir.path().join(".m.onnx.sha256"), &hash).unwrap();
        download_verified(
            dir.path(),
            "m.onnx",
            "https://127.0.0.1:1/m.onnx",
            body.len() as u64,
            &hash,
        )
        .unwrap();
    }

    #[test]
    fn download_verified_rejects_size_mismatch() {
        let dir = tempfile::tempdir().unwrap();
        let mut f = File::create(dir.path().join(".m.onnx.download")).unwrap();
        f.write_all(b"short").unwrap();
        drop(f);
        // Staged partial is the wrong size, curl then fails against the
        // closed port: either way this must be an error, never a pass.
        let result = download_verified(
            dir.path(),
            "m.onnx",
            "https://127.0.0.1:1/m.onnx",
            999_999,
            &"0".repeat(64),
        );
        assert!(result.is_err());
    }
}

/// BLAKE3 hex digest of a file, streamed (book dedup identity).
pub fn blake3_file(path: &Path) -> Result<String> {
    use std::io::Read as _;
    let mut file = File::open(path).with_context(|| format!("opening {}", path.display()))?;
    let mut hasher = blake3::Hasher::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hasher.finalize().to_hex().to_string())
}
