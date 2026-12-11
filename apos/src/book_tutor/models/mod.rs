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
pub struct ModelFile {
    pub local: &'static str,
    pub size: u64,
    pub sha256: &'static str,
}

pub struct ModelStage {
    pub name: &'static str,
    /// `https://huggingface.co/<repo>/resolve/<revision>` prefix.
    pub remote_base: &'static str,
    /// (remote path inside the repo, manifest entry)
    pub files: &'static [(&'static str, ModelFile)],
}

const EMBED_BASE: &str = "https://huggingface.co/onnx-community/embeddinggemma-300m-ONNX/resolve/5090578d9565bb06545b4552f76e6bc2c93e4a66";
const RERANK_BASE: &str = "https://huggingface.co/onnx-community/bge-reranker-v2-m3-ONNX/resolve/6f5ff65298512715a1e669753bc754d2bc8f367b";
const GUARD_BASE: &str = "https://huggingface.co/Horizon-Labs/hallucination-guard-base/resolve/f2b5fe364a78f7d4f171c08a534e998f98dc966f";
const TUTOR_BASE: &str = "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523";
const ROUTER_BASE: &str = "https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/6ab461498e2023f6e3c1baea90a8f0fe38ab64d0";

/// Local file names inside the unified models directory.
pub const EMBED_GRAPH: &str = "embed.onnx";
pub const EMBED_DATA: &str = "embed.onnx_data";
pub const EMBED_TOKENIZER: &str = "embed-tokenizer.json";
pub const RERANK_MODEL: &str = "rerank.onnx";
pub const RERANK_TOKENIZER: &str = "rerank-tokenizer.json";
pub const GUARD_MODEL: &str = "guard.onnx";
pub const GUARD_TOKENIZER: &str = "guard-tokenizer.json";
pub const TUTOR_GGUF: &str = "tutor-qwen3.5-4b-q4_k_m.gguf";
pub const ROUTER_GGUF: &str = "router-qwen3.5-0.8b-q4_k_m.gguf";
pub const VISION_MMPROJ: &str = "vision-mmproj.gguf";

pub const STAGES: &[ModelStage] = &[
    ModelStage {
        name: "embed",
        remote_base: EMBED_BASE,
        files: &[
            (
                "onnx/model_quantized.onnx",
                ModelFile {
                    local: EMBED_GRAPH,
                    size: 567_874,
                    sha256: "172efde319fe1542dc41f31be6154910b05b78f7a861c265c4600eec906bd6d8",
                },
            ),
            (
                "onnx/model_quantized.onnx_data",
                ModelFile {
                    local: EMBED_DATA,
                    size: 308_890_624,
                    sha256: "705626e28e4c23c82ade34566b4197d97f534c12275fa406dfb71e9937d388c0",
                },
            ),
            (
                "tokenizer.json",
                ModelFile {
                    local: EMBED_TOKENIZER,
                    size: 20_323_312,
                    sha256: "4dda02faaf32bc91031dc8c88457ac272b00c1016cc679757d1c441b248b9c47",
                },
            ),
        ],
    },
    ModelStage {
        name: "rerank",
        remote_base: RERANK_BASE,
        files: &[
            (
                "onnx/model_int8.onnx",
                ModelFile {
                    local: RERANK_MODEL,
                    size: 570_727_094,
                    sha256: "912fc1215c2dbff6499700534bd8d31253af01573861abbfc43afd1fab6cce5d",
                },
            ),
            (
                "tokenizer.json",
                ModelFile {
                    local: RERANK_TOKENIZER,
                    size: 17_082_900,
                    sha256: "8bf8afbfd11306bd872018c53bfdf2e160a56f8edbcf49933324404791c148d3",
                },
            ),
        ],
    },
    ModelStage {
        name: "guard",
        remote_base: GUARD_BASE,
        files: &[
            (
                "onnx/model_quantized.onnx",
                ModelFile {
                    local: GUARD_MODEL,
                    size: 641_125_912,
                    sha256: "d8c3405cf752f5a92347929cbacaf638195bcb641fb2f8aabbe10a7c5f55874f",
                },
            ),
            (
                "tokenizer.json",
                ModelFile {
                    local: GUARD_TOKENIZER,
                    size: 34_363_287,
                    sha256: "6b99d3bf966298a637beb18cdd0ff760c73cc6e77bf5d354fd1ce14dd164f0ff",
                },
            ),
        ],
    },
    ModelStage {
        name: "tutor",
        remote_base: TUTOR_BASE,
        files: &[(
            "Qwen3.5-4B-Q4_K_M.gguf",
            ModelFile {
                local: TUTOR_GGUF,
                size: 2_740_937_888,
                sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4",
            },
        )],
    },
    ModelStage {
        name: "router",
        remote_base: ROUTER_BASE,
        files: &[(
            "Qwen3.5-0.8B-Q4_K_M.gguf",
            ModelFile {
                local: ROUTER_GGUF,
                size: 532_517_120,
                sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517",
            },
        )],
    },
    ModelStage {
        name: "vision",
        remote_base: TUTOR_BASE,
        files: &[(
            "mmproj-BF16.gguf",
            ModelFile {
                local: VISION_MMPROJ,
                size: 675_569_344,
                sha256: "302b92d565080b9cc0281186979ae75a7429ec23d14f6f7607a035539b21f3a6",
            },
        )],
    },
];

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
        for stage in STAGES {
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
    for stage in STAGES {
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
        for stage in STAGES {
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
