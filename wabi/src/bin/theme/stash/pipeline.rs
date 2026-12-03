use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::fs::{self, File};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, ensure};
use notify::event::{AccessKind, AccessMode, MetadataKind, ModifyKind};
use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use rusqlite::Connection;
use serde::{Serialize, de::DeserializeOwned};
use wabi::wallpaper::Revision;

use crate::Settings;
use crate::files::{self, ImageInfo};
use crate::policy::{self, Anime, Classification, General};
use crate::{index, inference, models, notices, power};

const BATCH: usize = 20;
const SETTLE: Duration = Duration::from_secs(8);
const IDLE: Duration = Duration::from_secs(60);
const BACKOFF: Duration = Duration::from_secs(90);
const BAD_IMAGE_GRACE: Duration = Duration::from_secs(120);

#[derive(Debug)]
pub struct ReportedFailure;

impl std::fmt::Display for ReportedFailure {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("some images could not be processed")
    }
}

impl std::error::Error for ReportedFailure {}

struct Job {
    source: PathBuf,
    revision: Revision,
    preview: PathBuf,
    info: ImageInfo,
    classification: Classification,
}

struct Observed {
    revision: Revision,
    since: Instant,
    retry: Option<Instant>,
    excluded: bool,
    reported_failure: bool,
}

#[derive(Default)]
struct WatchPath(Option<(u64, u64)>);

impl WatchPath {
    fn refresh(&mut self, watcher: &mut RecommendedWatcher, path: &Path) -> Result<()> {
        fs::create_dir_all(path)?;
        let meta = path.symlink_metadata()?;
        ensure!(
            meta.is_dir(),
            "watch directory was replaced by another file: {}",
            path.display()
        );
        let identity = (meta.dev(), meta.ino());
        if self.0 != Some(identity) {
            if self.0.is_some() {
                let _ = watcher.unwatch(path);
            }
            watcher.watch(path, RecursiveMode::NonRecursive)?;
            self.0 = Some(identity);
        }
        Ok(())
    }
}

fn report_failure(observed: &mut BTreeMap<PathBuf, Observed>, paths: &[PathBuf], message: &str) {
    let mut fresh = false;
    for path in paths {
        if let Some(state) = observed.get_mut(path) {
            fresh |= !state.reported_failure;
            state.reported_failure = true;
        }
    }
    if fresh {
        notices::failure("Wallpaper import needs attention", message, "retry", None);
    }
}

fn recover(db: &Connection) -> Result<()> {
    for saved in index::recover(db)? {
        notices::imported(&saved, None);
    }
    Ok(())
}

fn discover(directory: &Path, observed: &mut BTreeMap<PathBuf, Observed>) -> Result<()> {
    observed.retain(|path, _| path.symlink_metadata().is_ok_and(|m| m.is_file()));
    let entries = match fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err.into()),
    };
    for entry in entries {
        let entry = entry?;
        let path = entry.path();
        if !entry.file_type()?.is_file() || !files::candidate(&path) {
            continue;
        }
        let Ok(revision) = Revision::read(&path) else {
            continue;
        };
        if observed
            .get(&path)
            .is_none_or(|previous| previous.revision != revision)
        {
            observed.insert(
                path,
                Observed {
                    revision,
                    since: Instant::now(),
                    retry: None,
                    excluded: false,
                    reported_failure: false,
                },
            );
        }
    }
    Ok(())
}

fn available(observation: &Observed, now: Instant) -> bool {
    !observation.excluded
        && now.duration_since(observation.since) >= SETTLE
        && observation.retry.is_none_or(|retry| now >= retry)
}

fn call_worker<T: DeserializeOwned>(
    stage: &str,
    paths: &[PathBuf],
    cuda: bool,
    work: &Path,
) -> Result<Vec<T>> {
    if paths.is_empty() {
        return Ok(Vec::new());
    }
    let started = Instant::now();
    let results: Vec<T> = run_worker(stage, cuda, paths, work, Duration::from_secs(900))?;
    ensure!(
        results.len() == paths.len(),
        "{stage} returned an unexpected result count"
    );
    eprintln!(
        "{stage} {} processed {} image(s) in {:.2}s",
        if cuda { "CUDA" } else { "CPU" },
        paths.len(),
        started.elapsed().as_secs_f32()
    );
    Ok(results)
}

fn run_worker<T: DeserializeOwned>(
    stage: &str,
    cuda: bool,
    args: &[impl AsRef<OsStr>],
    work: &Path,
    timeout: Duration,
) -> Result<T> {
    let result = work.join(format!("{stage}.json"));
    let status = power::run(
        Command::new(std::env::current_exe()?)
            .args(["__worker", stage, if cuda { "cuda" } else { "cpu" }])
            .arg(&result)
            .args(args),
        timeout,
        stage,
    )?;
    ensure!(status.success(), "{stage} worker returned {status}");
    Ok(serde_json::from_reader(File::open(result)?)?)
}

pub fn download_models() -> Result<()> {
    power::watch(None)?;
    run_worker(
        "models",
        false,
        &[] as &[&str],
        tempfile::tempdir()?.path(),
        Duration::from_secs(3_660),
    )
}

pub fn text_embedding(query: &str) -> Result<Vec<f32>> {
    power::watch(None)?;
    run_worker(
        "text",
        false,
        &[query],
        tempfile::tempdir()?.path(),
        Duration::from_secs(900),
    )
}

fn write_result(output: &Path, value: impl Serialize) -> Result<()> {
    let file = File::create(output)?;
    serde_json::to_writer(file, &value)?;
    Ok(())
}

pub fn worker(settings: &Settings, args: &[String]) -> Result<()> {
    power::require_ac()?;
    ensure!(args.len() >= 3, "invalid worker invocation");
    let output = Path::new(&args[2]);
    let paths: Vec<_> = args[3..].iter().map(PathBuf::from).collect();
    match args[0].as_str() {
        "models" => {
            for stage in ["siglip-vision", "siglip-text", "pixai", "marqo"] {
                power::require_ac()?;
                if stage != "marqo" || settings.marqo {
                    models::install(&settings.models, stage)?;
                }
            }
            write_result(output, ())
        }
        "text" => {
            let query = args.get(3).context("missing text query")?;
            write_result(output, inference::text_embedding(&settings.models, query)?)
        }
        "siglip" => write_result(output, inference::siglip(&settings.models, &paths)?),
        "pixai" => write_result(
            output,
            inference::pixai(&settings.models, &paths, args[1] == "cuda")?,
        ),
        "marqo" => write_result(output, inference::marqo(&settings.models, &paths)?),
        stage => anyhow::bail!("unknown inference stage {stage}"),
    }
}

fn process(
    settings: &Settings,
    db: &Connection,
    sources: &[PathBuf],
    observed: &mut BTreeMap<PathBuf, Observed>,
    once: bool,
) -> Result<()> {
    let work = tempfile::tempdir()?;
    let mut jobs = Vec::new();
    let mut stage_failed = false;
    for (i, source) in sources.iter().enumerate() {
        power::require_ac()?;
        let observation = observed
            .get_mut(source)
            .context("candidate observation disappeared")?;
        let revision = observation.revision;
        observation.retry = Some(Instant::now() + BACKOFF);
        let preview = work.path().join(format!("{i}.png"));
        let (info, review_reason) = match files::prepare(source, &preview) {
            Ok(result) => result,
            Err(error) if error.is::<power::AcRequired>() => return Err(error),
            Err(error) => {
                stage_failed = true;
                let message = format!("Could not read {}. {error:#}", source.display());
                eprintln!("{message}");
                report_failure(observed, std::slice::from_ref(source), &message);
                continue;
            }
        };
        if Revision::read(source).ok() != Some(revision) {
            continue;
        }
        if index::excluded(db, source, &info.sha256)? {
            observation.excluded = true;
            continue;
        }
        if !once && info.width == 0 && observation.since.elapsed() < BAD_IMAGE_GRACE {
            observation.retry = Some(observation.since + BAD_IMAGE_GRACE);
            continue;
        }
        let general = if review_reason.is_none() {
            index::cached(db, &info.sha256)?
        } else {
            None
        };
        jobs.push(Job {
            source: source.clone(),
            revision,
            info,
            preview,
            classification: Classification {
                general,
                review_reason,
                ..Default::default()
            },
        });
    }

    let mut general_jobs: Vec<_> = jobs
        .iter_mut()
        .filter(|job| {
            job.classification.review_reason.is_none() && job.classification.general.is_none()
        })
        .collect();
    let general_paths: Vec<_> = general_jobs.iter().map(|job| job.preview.clone()).collect();
    let general: Vec<General> = call_worker("siglip", &general_paths, false, work.path())?;
    for (job, result) in general_jobs.iter_mut().zip(general) {
        index::cache(db, &job.info.sha256, &result)?;
        job.classification.general = Some(result);
    }

    let needs_anime = |job: &Job| {
        job.classification
            .general
            .as_ref()
            .is_some_and(policy::needs_anime)
    };
    {
        let mut anime_jobs: Vec<_> = jobs.iter_mut().filter(|job| needs_anime(job)).collect();
        let paths: Vec<_> = anime_jobs.iter().map(|job| job.preview.clone()).collect();
        let results = match call_worker::<Anime>("pixai", &paths, settings.cuda, work.path()) {
            Err(error) if settings.cuda && !error.is::<power::AcRequired>() && power::on_ac() => {
                eprintln!("PixAI CUDA failed, retrying on the CPU: {error:#}");
                call_worker("pixai", &paths, false, work.path())
            }
            result => result,
        };
        match results {
            Ok(results) => {
                for (job, result) in anime_jobs.iter_mut().zip(results) {
                    job.classification.anime = Some(result);
                }
            }
            Err(error) if error.is::<power::AcRequired>() => return Err(error),
            Err(error) => {
                stage_failed = true;
                let message = format!("Anime tagging failed. {error:#}");
                eprintln!("{message}");
                let sources: Vec<_> = anime_jobs.iter().map(|job| job.source.clone()).collect();
                report_failure(observed, &sources, &message);
            }
        }
    }
    let needs_marqo = |job: &Job| {
        settings.marqo
            && job.classification.general.is_some()
            && (!needs_anime(job) || job.classification.anime.is_some())
            && policy::primary_category(&job.classification) != "Anime"
    };
    if settings.marqo {
        let mut other_jobs: Vec<_> = jobs.iter_mut().filter(|job| needs_marqo(job)).collect();
        let paths: Vec<_> = other_jobs.iter().map(|job| job.preview.clone()).collect();
        match call_worker::<f32>("marqo", &paths, false, work.path()) {
            Ok(ratings) => {
                for (job, result) in other_jobs.iter_mut().zip(ratings) {
                    job.classification.marqo_nsfw = Some(result);
                }
            }
            Err(error) if error.is::<power::AcRequired>() => return Err(error),
            Err(error) => {
                stage_failed = true;
                let message = format!("Content rating failed. {error:#}");
                eprintln!("{message}");
                let sources: Vec<_> = other_jobs.iter().map(|job| job.source.clone()).collect();
                report_failure(observed, &sources, &message);
            }
        }
    }

    for job in jobs {
        power::require_ac()?;
        if needs_anime(&job) && job.classification.anime.is_none() {
            continue;
        }
        if needs_marqo(&job) && job.classification.marqo_nsfw.is_none() {
            continue;
        }
        if Revision::read(&job.source).ok() != Some(job.revision) {
            continue;
        }
        let stem = job
            .source
            .file_stem()
            .map(|s| s.to_string_lossy())
            .unwrap_or_default();
        let route = policy::route(&job.classification, job.info.width, job.info.height, &stem);
        match index::store(
            db,
            &job.source,
            &settings.stash,
            &job.info,
            &job.classification,
            &route,
        ) {
            Ok(saved) => notices::imported(&saved, Some(&job.preview)),
            Err(error) => {
                stage_failed = true;
                let message = format!("Could not save {}. {error:#}", job.source.display());
                eprintln!("{message}");
                report_failure(observed, &[job.source], &message);
            }
        }
    }
    if once && stage_failed {
        return Err(ReportedFailure.into());
    }
    Ok(())
}

pub fn watch(settings: &Settings, once: bool) -> Result<()> {
    let (sender, receiver) = mpsc::sync_channel(1);
    power::watch(Some(sender.clone()))?;
    if once {
        power::require_ac()?;
    }
    let db = index::open(&settings.database)?;
    let mut observed = BTreeMap::new();
    let mut parent_watch = WatchPath::default();
    let mut inbox_watch = WatchPath::default();
    let mut watcher = if !once {
        let inbox = settings.inbox.clone();
        let notify = RecommendedWatcher::new(
            move |result: notify::Result<Event>| {
                let wake = result.is_err()
                    || result.is_ok_and(|event| {
                        let related = event.paths.is_empty()
                            || event
                                .paths
                                .iter()
                                .any(|path| path.starts_with(&inbox) || inbox.starts_with(path));
                        related
                            && matches!(
                                event.kind,
                                EventKind::Create(_)
                                    | EventKind::Remove(_)
                                    | EventKind::Modify(ModifyKind::Data(_) | ModifyKind::Name(_))
                                    | EventKind::Modify(ModifyKind::Metadata(
                                        MetadataKind::WriteTime | MetadataKind::Any
                                    ))
                                    | EventKind::Access(AccessKind::Close(AccessMode::Write))
                            )
                    });
                if wake {
                    let _ = sender.try_send(());
                }
            },
            notify::Config::default(),
        )?;
        Some(notify)
    } else {
        None
    };

    if once {
        discover(&settings.inbox, &mut observed)?;
        if !observed.is_empty() {
            thread::sleep(SETTLE);
        }
    }
    let mut recovered = false;
    let mut version = db.pragma_query_value(None, "data_version", |row| row.get::<_, i64>(0))?;
    loop {
        power::check_monitor()?;
        if let Some(watcher) = &mut watcher {
            parent_watch.refresh(
                watcher,
                settings
                    .inbox
                    .parent()
                    .context("missing Downloads directory")?,
            )?;
            inbox_watch.refresh(watcher, &settings.inbox)?;
        }
        if !power::on_ac() {
            if once {
                return Err(power::AcRequired.into());
            }
            recovered = false;
            receiver.recv()?;
            continue;
        }
        if !recovered {
            let _lock = settings.lock()?;
            if !power::on_ac() {
                continue;
            }
            recover(&db)?;
            recovered = true;
        }
        // A CLI reclassification can requeue an unchanged, previously undone file.
        let latest = db.pragma_query_value(None, "data_version", |row| row.get::<_, i64>(0))?;
        if latest != version {
            observed.values_mut().for_each(|file| file.excluded = false);
            version = latest;
        }
        discover(&settings.inbox, &mut observed)?;
        let now = Instant::now();
        let candidates: Vec<_> = observed
            .iter()
            .filter(|(_, state)| available(state, now))
            .take(BATCH)
            .map(|(path, _)| path.clone())
            .collect();
        if !candidates.is_empty() {
            let _lock = settings.lock()?;
            if !power::on_ac() {
                continue;
            }
            recover(&db)?;
            if let Err(error) = process(settings, &db, &candidates, &mut observed, once) {
                if error.is::<power::AcRequired>() {
                    if once {
                        return Err(error);
                    }
                    eprintln!("{error:#}");
                    for path in &candidates {
                        if let Some(state) = observed.get_mut(path) {
                            state.retry = None;
                        }
                    }
                    recovered = false;
                    continue;
                }
                report_failure(
                    &mut observed,
                    &candidates,
                    &format!("The import could not finish. {error:#}"),
                );
                if once {
                    return Err(ReportedFailure.into());
                }
                let next = Instant::now() + BACKOFF;
                for state in observed.values_mut() {
                    state.retry = Some(next);
                }
                eprintln!("Batch will retry: {error:#}");
            }
            continue;
        }
        if once {
            return Ok(());
        }
        if observed.is_empty() {
            receiver.recv()?;
            continue;
        }
        let delay = observed
            .values()
            .filter(|state| !state.excluded)
            .map(|state| {
                state
                    .retry
                    .unwrap_or(state.since + SETTLE)
                    .saturating_duration_since(Instant::now())
            })
            .min()
            .unwrap_or(IDLE)
            .clamp(Duration::from_millis(150), IDLE);
        if receiver.recv_timeout(delay).is_err() && !observed.is_empty() {
            recovered = false;
        }
    }
}
