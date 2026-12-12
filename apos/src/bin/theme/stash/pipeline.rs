use std::collections::{BTreeMap, HashSet};
use std::ffi::OsStr;
use std::fs::{self, File};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, ensure};
use apos::wallpaper::Revision;
use notify::event::{AccessKind, AccessMode, MetadataKind, ModifyKind};
use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use rusqlite::Connection;
use serde::{Serialize, de::DeserializeOwned};

use crate::Settings;
use crate::duplicates::Fingerprint;
use crate::files::{self, ImageInfo};
use crate::policy::{self, Anime, Classification, General};
use crate::{index, inference, models, notices, power};

const BATCH: usize = 64;
// A large PixAI batch can exceed the worker deadline on the CPU.
const PIXAI_CPU_BATCH: usize = 4;
const SETTLE: Duration = Duration::from_secs(8);
const BATCH_GRACE: Duration = Duration::from_secs(2);
const IDLE: Duration = Duration::from_secs(60);
const DUPLICATE_SWEEP: Duration = Duration::from_secs(300);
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
    fingerprint: Option<Fingerprint>,
    deferred_duplicate: bool,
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
            state.retry = Some(Instant::now() + BACKOFF);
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
    let gpu_ready = result.with_extension("ready");
    let status = power::run_when_ready(
        Command::new(std::env::current_exe()?)
            .args(["__worker", stage, if cuda { "cuda" } else { "cpu" }])
            .arg(&result)
            .args(args),
        timeout,
        stage,
        || !cuda || gpu_ready.is_file(),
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
            for stage in ["siglip-vision", "siglip-text", "pixai", "marqo", "camie"] {
                power::require_ac()?;
                if (stage != "marqo" || settings.marqo) && (stage != "camie" || settings.camie) {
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
        "pixai" => {
            let cuda = args[1] == "cuda";
            write_result(
                output,
                inference::pixai(
                    &settings.models,
                    &paths,
                    cuda.then(|| output.with_extension("ready")).as_deref(),
                )?,
            )
        }
        "marqo" => write_result(output, inference::marqo(&settings.models, &paths)?),
        "camie" => write_result(output, inference::camie(&settings.models, &paths)?),
        stage => anyhow::bail!("unknown inference stage {stage}"),
    }
}

pub fn audit_ratings(settings: &Settings, db: &Connection, apply: bool) -> Result<()> {
    power::watch(None)?;
    power::require_ac()?;
    let root = settings.stash.canonicalize()?;
    let work = tempfile::tempdir()?;
    let mut query = db.prepare(
        "SELECT id,destination,sha256,rating,metadata FROM images
         WHERE category='Anime' AND state='ready' AND json_type(metadata,'$.anime') = 'object'
         AND sha256 NOT IN (SELECT sha256 FROM confirmed_ratings) ORDER BY id",
    )?;
    let mut rows = query.query([])?;
    let mut images = Vec::new();
    while let Some(row) = rows.next()? {
        let id: i64 = row.get(0)?;
        let path = PathBuf::from(row.get::<_, String>(1)?);
        let sha: String = row.get(2)?;
        if !path.starts_with(&root) || path.canonicalize().ok().as_ref() != Some(&path) {
            continue;
        }
        let preview = work.path().join(format!("{id}.png"));
        let (info, reason) = files::prepare(&path, &preview)?;
        if reason.is_some() || info.sha256 != sha {
            eprintln!(
                "Skipping changed or unreadable image {id}: {}",
                path.display()
            );
            continue;
        }
        let stored: String = row.get(4)?;
        let result = serde_json::from_str::<Classification>(&stored)?;
        images.push((id, path, sha, row.get::<_, String>(3)?, preview, result));
    }
    drop(rows);
    drop(query);
    let previews: Vec<_> = images.iter().map(|entry| entry.4.clone()).collect();
    let scores = call_worker::<f32>("marqo", &previews, false, work.path())?;
    let transaction = apply.then(|| db.unchecked_transaction()).transpose()?;
    for ((id, path, sha, previous, _, mut result), score) in images.into_iter().zip(scores) {
        result.marqo_nsfw = Some(score);
        // An automated audit can flag an image. Clearing an existing NSFW
        // label is a review decision.
        let legacy_nsfw = path.strip_prefix(&root).is_ok_and(|relative| {
            relative
                .parent()
                .is_some_and(|folder| folder.iter().any(|part| part.eq_ignore_ascii_case("NSFW")))
        });
        let rating = if previous == "sensitive" || legacy_nsfw {
            policy::Rating::Sensitive
        } else {
            policy::content_rating(&result, "Anime")
        };
        let rating = serde_json::to_value(rating)?;
        let rating = rating.as_str().context("invalid content rating")?;
        if rating != previous {
            println!(
                "{id}\t{previous} -> {rating}\t{score:.3}\t{}",
                path.display()
            );
        }
        if let Some(db) = &transaction {
            if files::digest(&path)? != sha {
                eprintln!("Skipping changed image {id}: {}", path.display());
                continue;
            }
            index::update_content_rating(db, id, rating, score)?;
        }
    }
    if let Some(transaction) = transaction {
        transaction.commit()?;
    }
    Ok(())
}

fn process(
    settings: &Settings,
    db: &Connection,
    sources: &[PathBuf],
    observed: &mut BTreeMap<PathBuf, Observed>,
    once: bool,
) -> Result<()> {
    let mut activity = crate::activity::Batch::new(settings, sources);
    let work = tempfile::tempdir()?;
    let mut jobs = Vec::new();
    let mut seen_hashes = HashSet::new();
    let mut stage_failed = false;
    let started = Instant::now();
    // Each decoder is limited to two ImageMagick threads. Keep concurrency
    // bounded so a large paste does not start a decoder for every file at once.
    let workers = thread::available_parallelism().map_or(1, |count| (count.get() / 2).clamp(1, 3));
    let chunk_size = sources.len().div_ceil(workers).max(1);
    let work_path = work.path();
    let prepared = thread::scope(|scope| {
        let workers: Vec<_> = sources
            .chunks(chunk_size)
            .enumerate()
            .map(|(chunk, paths)| {
                scope.spawn(move || {
                    paths
                        .iter()
                        .enumerate()
                        .map(|(i, source)| {
                            let preview = work_path.join(format!("{}.png", chunk * chunk_size + i));
                            let result = files::prepare(source, &preview).map(|(info, reason)| {
                                let fingerprint = if reason.is_none() {
                                    Fingerprint::read(&preview)
                                        .map_err(|error| {
                                            eprintln!(
                                                "Could not fingerprint {}. {error:#}",
                                                source.display()
                                            )
                                        })
                                        .ok()
                                } else {
                                    None
                                };
                                (info, reason, fingerprint)
                            });
                            (preview, result)
                        })
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        workers
            .into_iter()
            .flat_map(|worker| worker.join().expect("image preparation worker"))
            .collect::<Vec<_>>()
    });
    eprintln!(
        "Prepared {} image(s) in {:.2}s",
        sources.len(),
        started.elapsed().as_secs_f32()
    );
    for (source, (preview, result)) in sources.iter().zip(prepared) {
        power::require_ac()?;
        let observation = observed
            .get_mut(source)
            .context("candidate observation disappeared")?;
        let revision = observation.revision;
        observation.retry = Some(Instant::now() + BACKOFF);
        let (info, review_reason, fingerprint) = match result {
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
        let deferred_duplicate = !seen_hashes.insert(info.sha256.clone())
            || index::duplicate(db, &info, None)?.is_some();
        let general = if !deferred_duplicate && review_reason.is_none() {
            index::cached(db, &info.sha256)?
        } else {
            None
        };
        let wallhaven = index::wallhaven(db, &info.sha256)?;
        jobs.push(Job {
            source: source.clone(),
            revision,
            info,
            preview,
            fingerprint,
            deferred_duplicate,
            classification: Classification {
                general,
                review_reason,
                wallhaven,
                ..Default::default()
            },
        });
    }

    activity.stage("Classifying images");
    let mut general_jobs: Vec<_> = jobs
        .iter_mut()
        .filter(|job| {
            !job.deferred_duplicate
                && job.classification.review_reason.is_none()
                && job.classification.general.is_none()
        })
        .collect();
    let general_paths: Vec<_> = general_jobs.iter().map(|job| job.preview.clone()).collect();
    let general: Vec<General> = call_worker("siglip", &general_paths, false, work.path())?;
    for (job, result) in general_jobs.iter_mut().zip(general) {
        index::cache(db, &job.info.sha256, &result)?;
        job.classification.general = Some(result);
    }

    let needs_anime = |job: &Job| {
        job.classification.general.as_ref().is_some_and(|general| {
            policy::needs_anime(general)
                || job
                    .classification
                    .wallhaven
                    .as_ref()
                    .is_some_and(crate::wallhaven::Source::is_anime)
        })
    };
    {
        let mut anime_jobs: Vec<_> = jobs.iter_mut().filter(|job| needs_anime(job)).collect();
        let mut results = None;
        if settings.cuda && !anime_jobs.is_empty() {
            activity.stage("Waiting for GPU or tagging anime");
            let paths: Vec<_> = anime_jobs.iter().map(|job| job.preview.clone()).collect();
            let started = Instant::now();
            let tagged = run_worker::<Vec<Anime>>(
                "pixai",
                true,
                &paths,
                work.path(),
                Duration::from_secs(900),
            )
            .and_then(|tags| {
                ensure!(
                    !tags.is_empty() && tags.len() <= paths.len(),
                    "pixai returned an unexpected result count"
                );
                eprintln!(
                    "pixai CUDA processed {} image(s) in {:.2}s",
                    tags.len(),
                    started.elapsed().as_secs_f32()
                );
                Ok(tags)
            });
            match tagged {
                Ok(tags) => results = Some(tags),
                Err(error) if error.is::<power::AcRequired>() => return Err(error),
                Err(error) => eprintln!("PixAI CUDA failed, retrying on the CPU: {error:#}"),
            }
        }
        let results = match results {
            Some(tags) => Ok(tags),
            None => {
                power::require_ac()?;
                let paths: Vec<_> = anime_jobs
                    .iter()
                    .take(PIXAI_CPU_BATCH)
                    .map(|job| job.preview.clone())
                    .collect();
                if !paths.is_empty() {
                    activity.stage("Tagging anime on CPU");
                }
                call_worker("pixai", &paths, false, work.path())
            }
        };
        let attempted = results.as_ref().map_or(PIXAI_CPU_BATCH, Vec::len);
        // Publish completed work before retrying the remainder in a fresh batch.
        for job in anime_jobs.drain(attempted.min(anime_jobs.len())..) {
            if let Some(state) = observed.get_mut(&job.source) {
                state.retry = None;
            }
        }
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
    };
    if settings.marqo {
        activity.stage("Checking content ratings");
        let mut rating_jobs: Vec<_> = jobs.iter_mut().filter(|job| needs_marqo(job)).collect();
        let paths: Vec<_> = rating_jobs.iter().map(|job| job.preview.clone()).collect();
        match call_worker::<f32>("marqo", &paths, false, work.path()) {
            Ok(ratings) => {
                for (job, result) in rating_jobs.iter_mut().zip(ratings) {
                    job.classification.marqo_nsfw = Some(result);
                }
            }
            Err(error) if error.is::<power::AcRequired>() => return Err(error),
            Err(error) => {
                stage_failed = true;
                let message = format!("Content rating failed. {error:#}");
                eprintln!("{message}");
                let sources: Vec<_> = rating_jobs.iter().map(|job| job.source.clone()).collect();
                report_failure(observed, &sources, &message);
            }
        }
    }

    for job in &mut jobs {
        if job.classification.anime.is_some() {
            job.classification.identity = index::confirmed_identity(db, &job.info.sha256)?
                .or_else(|| crate::identity::sidecar(&job.source))
                .or_else(|| job.classification.wallhaven.as_ref()?.identity.clone());
        }
    }
    if settings.camie {
        activity.stage("Checking image details");
        let unresolved: Vec<_> = jobs
            .iter_mut()
            .filter(|job| policy::needs_identity_fallback(&job.classification))
            .collect();
        let paths: Vec<_> = unresolved.iter().map(|job| job.preview.clone()).collect();
        match call_worker::<Anime>("camie", &paths, false, work.path()) {
            Ok(evidence) => {
                for (job, result) in unresolved.into_iter().zip(evidence) {
                    job.classification.fallback_anime = Some(result);
                }
            }
            Err(error) if error.is::<power::AcRequired>() => return Err(error),
            Err(error) => eprintln!("Optional anime identity fallback failed: {error:#}"),
        }
    }
    for job in &mut jobs {
        if policy::needs_identity_references(&job.classification)
            && let Some(general) = &job.classification.general
        {
            job.classification.identity =
                index::reference_identity(db, &general.embedding, &job.info.sha256)?;
        }
    }

    activity.stage("Organizing images");
    // Prefer the largest rendition as the canonical copy within this import.
    // Byte-identical files that skipped inference run after their representative.
    jobs.sort_by_key(|job| {
        (
            job.deferred_duplicate,
            std::cmp::Reverse(u64::from(job.info.width) * u64::from(job.info.height)),
        )
    });
    let summarize = sources.len() > 3;
    let mut saved_count = 0;
    let mut review_count = 0;
    let mut duplicate_count = 0;
    let mut trashed_count = 0;
    for mut job in jobs {
        power::require_ac()?;
        let _lock = settings.lock()?;
        if Revision::read(&job.source).ok() != Some(job.revision) {
            continue;
        }
        let matched = index::duplicate(db, &job.info, job.fingerprint.as_ref())?;
        if matched.is_none()
            && (job.deferred_duplicate
                || (needs_anime(&job) && job.classification.anime.is_none())
                || (needs_marqo(&job) && job.classification.marqo_nsfw.is_none()))
        {
            continue;
        }
        job.classification.confirmed_rating = index::confirmed_rating(db, &job.info.sha256)?;
        let mut route = policy::route(&job.classification, job.info.width, job.info.height);
        if let Some(matched) = &matched {
            route.directory = "Review/Duplicates".into();
            route.desktop = false;
            route.review_reason = Some(format!(
                "{} duplicate of image {}",
                match matched.kind {
                    crate::duplicates::Kind::Exact => "exact",
                    crate::duplicates::Kind::Near => "near",
                },
                matched.existing_id
            ));
            if job.deferred_duplicate && job.classification.wallhaven.is_none() {
                route.name = "wallpaper_duplicate".into();
            }
        }
        match index::store(
            db,
            &job.source,
            &settings.stash,
            &job.info,
            &job.classification,
            &route,
            job.fingerprint.as_ref(),
            matched.as_ref(),
        ) {
            Ok(saved) => {
                if let Some(matched) = &matched {
                    match index::trash_imported_exact_copy(
                        db,
                        &settings.stash,
                        &saved,
                        matched,
                        &job.info.sha256,
                    ) {
                        Ok(true) => {
                            trashed_count += 1;
                            if !summarize {
                                notices::duplicates_trashed(1);
                            }
                            continue;
                        }
                        Ok(false) => {}
                        Err(error) => {
                            // The verified import is already in Review/Duplicates.
                            // Retry cleanup later without making import depend on Trash.
                            eprintln!("Exact duplicate kept for review: {error:#}");
                        }
                    }
                }
                saved_count += 1;
                review_count += usize::from(saved.review && matched.is_none());
                duplicate_count += usize::from(matched.is_some());
                if !summarize {
                    notices::imported(&saved, Some(&job.preview));
                }
            }
            Err(error) => {
                stage_failed = true;
                let message = format!("Could not save {}. {error:#}", job.source.display());
                eprintln!("{message}");
                report_failure(observed, &[job.source], &message);
            }
        }
    }
    if summarize && saved_count + trashed_count > 0 {
        notices::batch(saved_count, review_count, duplicate_count, trashed_count);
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
    let mut next_duplicate_sweep = Instant::now();
    let gpu = apos::gpu::Coordinator::for_current_user();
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
        if Instant::now() >= next_duplicate_sweep {
            let _lock = settings.lock()?;
            if !power::on_ac() {
                continue;
            }
            match index::auto_cleanup_exact_duplicates(&db, &settings.stash) {
                Ok(moved) if moved > 0 => {
                    eprintln!("Moved {moved} exact wallpaper duplicate(s) to Trash.");
                    notices::duplicates_trashed(moved);
                }
                Ok(_) => {}
                Err(error) if error.is::<power::AcRequired>() => continue,
                Err(error) => {
                    eprintln!("Automatic wallpaper duplicate cleanup will retry: {error:#}")
                }
            }
            next_duplicate_sweep = Instant::now() + DUPLICATE_SWEEP;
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
        let mut batch_wait = None;
        if !once && !candidates.is_empty() && candidates.len() < BATCH {
            let oldest_ready = candidates
                .iter()
                .map(|path| observed[path].since + SETTLE)
                .min()
                .expect("nonempty batch");
            batch_wait = observed
                .values()
                .filter(|state| !state.excluded && state.retry.is_none())
                .map(|state| state.since + SETTLE)
                .filter(|&ready| ready > now)
                .max()
                .map(|ready| ready.min(oldest_ready + BATCH_GRACE))
                .filter(|&ready| ready > now);
        }
        if !candidates.is_empty() && batch_wait.is_none() {
            if settings.cuda && gpu.tutor_requested().unwrap_or(false) {
                let mut activity = crate::activity::Batch::new(settings, &candidates);
                activity.stage("Waiting for Book Tutor");
                while gpu.tutor_requested().unwrap_or(false) && power::on_ac() {
                    power::check_monitor()?;
                    let _ = receiver.recv_timeout(Duration::from_millis(250));
                }
                continue;
            }
            let _import = settings.lock_import()?;
            if !power::on_ac() {
                continue;
            }
            {
                let _lock = settings.lock()?;
                recover(&db)?;
            }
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
            let _ = receiver
                .recv_timeout(next_duplicate_sweep.saturating_duration_since(Instant::now()));
            continue;
        }
        let delay = batch_wait
            .map_or_else(
                || {
                    observed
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
                },
                |ready| ready.saturating_duration_since(now),
            )
            .clamp(Duration::from_millis(150), IDLE);
        if receiver.recv_timeout(delay).is_err() && !observed.is_empty() {
            recovered = false;
        }
    }
}
