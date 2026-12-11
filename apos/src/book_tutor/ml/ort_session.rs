//! Shared ONNX Runtime plumbing, following wallpaper-stash: one lazily
//! built `Environment`, an externally supplied runtime library when
//! `APOS_BOOK_ORT` is set (the Nix wrapper points it at nixpkgs'
//! onxruntime, like `APOS_CARET_ORT`/`STASH_ORT_CPU`), otherwise the
//! system one via `ort::init()`.

use std::path::Path;
use std::sync::Mutex;

use anyhow::{Result, anyhow};
use ort::environment::Environment;
use ort::session::Session;

static ENVIRONMENT: Mutex<Option<Environment>> = Mutex::new(None);

pub fn environment() -> Result<Environment> {
    let mut shared = ENVIRONMENT
        .lock()
        .map_err(|_| anyhow!("ONNX Runtime initialization was interrupted"))?;
    if let Some(environment) = shared.as_ref() {
        return Ok(environment.clone());
    }
    let builder = if let Some(path) = std::env::var_os("APOS_BOOK_ORT") {
        let path = Path::new(&path);
        anyhow::ensure!(
            !path.is_absolute() || path.is_file(),
            "ONNX Runtime library is missing at {}",
            path.display()
        );
        ort::init_from(path)?
    } else {
        ort::init()
    };
    let environment = builder.build()?;
    *shared = Some(environment.clone());
    Ok(environment)
}

pub fn session(path: &Path, intra_threads: usize) -> Result<Session> {
    let environment = environment()?;
    Ok(Session::builder(&environment)?
        .with_intra_threads(intra_threads)
        .map_err(|err| anyhow!("{err}"))?
        .commit_from_file(path)?)
}

/// Input names the session actually declares, for filtering the inputs we
/// offer it (the wallpaper-stash idiom: exports differ in whether they
/// take `token_type_ids`).
pub fn accepted_inputs(session: &Session, offered: &[&str]) -> Vec<String> {
    let declared = session.inputs();
    offered
        .iter()
        .filter(|name| declared.iter().any(|input| input.name() == **name))
        .map(|name| name.to_string())
        .collect()
}

/// Half the logical cores (clamped 4..12): pipeline stages run
/// sequentially, so each session may use the whole machine.
pub fn default_threads() -> usize {
    std::thread::available_parallelism()
        .map(|n| (n.get() / 2).clamp(4, 12))
        .unwrap_or(4)
}
