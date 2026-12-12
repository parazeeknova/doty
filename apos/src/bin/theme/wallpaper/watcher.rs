use std::collections::{BTreeMap, BTreeSet};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

use apos::state_file::atomic_write;
use apos::wallpaper::{
    Revision, is_video, outline, palette, personal_wallpapers_dir, style, supports_outline,
    thumbnail_cache, wallpaper_hash,
};
use serde::{Deserialize, Serialize};

const PREVIEW_SIZE: &str = "440x248";
const DEFAULT_INTERVAL_SECS: u64 = 2;

#[derive(Clone, Debug, Eq, PartialEq)]
struct Wallpaper {
    path: PathBuf,
    revision: Revision,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
struct SearchEntry {
    path: String,
    thumb: String,
    stem: String,
    words: Vec<String>,
}

fn fuzzy_score(query: &str, text: &str) -> i64 {
    let q = query.to_lowercase();
    let t = text.to_lowercase();

    if t == q {
        return 1000;
    }
    if t.starts_with(&q) {
        return 800 + (100 - t.len().min(100) as i64);
    }
    if t.contains(&q) {
        return 600 + (100 - t.len().min(100) as i64);
    }

    let q_chars: Vec<char> = q.chars().collect();
    let t_chars: Vec<char> = t.chars().collect();
    let mut qi = 0;
    let mut score: i64 = 0;
    let mut last_match: Option<usize> = None;

    for (ti, &tc) in t_chars.iter().enumerate() {
        if qi < q_chars.len() && tc == q_chars[qi] {
            score += 10;
            if last_match.is_some_and(|lm| lm + 1 == ti) {
                score += 15;
            }
            last_match = Some(ti);
            qi += 1;
        }
    }

    if qi == q_chars.len() {
        score += 200;
        let coverage = q.len() as f64 / t.len().max(1) as f64;
        score += (coverage * 100.0) as i64;
        score
    } else {
        -1
    }
}

fn watch_dirs() -> (Vec<PathBuf>, Option<PathBuf>) {
    if let Ok(value) = env::var("WALLPAPER_WATCH_DIRS") {
        let dirs = value
            .split(':')
            .filter(|part| !part.trim().is_empty())
            .map(PathBuf::from)
            .collect();
        return (dirs, None);
    }

    let personal = personal_wallpapers_dir();
    (
        vec![
            apos::dotfiles_dir().join("modules/backgrounds"),
            personal.clone(),
        ],
        Some(personal),
    )
}

fn ensure_personal_dir(dir: Option<&Path>) {
    if let Some(dir) = dir
        && !dir.is_dir()
        && let Err(error) = fs::create_dir_all(dir)
    {
        eprintln!(
            "Could not create wallpaper directory {}: {error}",
            dir.display()
        );
    }
}

fn is_supported_wallpaper(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| {
            matches!(
                ext.to_ascii_lowercase().as_str(),
                "jpg" | "jpeg" | "png" | "webp" | "gif" | "mp4" | "webm"
            )
        })
        .unwrap_or(false)
}

fn is_animated(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| matches!(ext.to_ascii_lowercase().as_str(), "gif" | "mp4" | "webm"))
        .unwrap_or(false)
}

fn thumb_path(cache_dir: &Path, path: &Path) -> PathBuf {
    cache_dir.join(format!("{}.jpg", wallpaper_hash(path)))
}

fn resolve_image(entry_path: PathBuf) -> Option<Wallpaper> {
    if !is_supported_wallpaper(&entry_path)
        || entry_path
            .file_stem()
            .is_some_and(|stem| stem.to_string_lossy().ends_with(".tmp_opt"))
    {
        return None;
    }

    let resolved = fs::canonicalize(&entry_path).ok()?;
    let metadata = fs::metadata(&resolved).ok()?;
    if !metadata.is_file() {
        return None;
    }

    Some(Wallpaper {
        path: resolved,
        revision: Revision::from(&metadata),
    })
}

fn scan_wallpapers(dirs: &[PathBuf]) -> BTreeMap<PathBuf, Wallpaper> {
    scan_wallpapers_with_status(dirs).0
}

fn scan_wallpapers_with_status(dirs: &[PathBuf]) -> (BTreeMap<PathBuf, Wallpaper>, bool) {
    let mut wallpapers = BTreeMap::new();
    let mut complete = !dirs.is_empty();
    for dir in dirs {
        let Ok(entries) = fs::read_dir(dir) else {
            complete = false;
            continue;
        };
        for entry in entries {
            match entry {
                Ok(entry) => {
                    if let Some(wallpaper) = resolve_image(entry.path()) {
                        wallpapers.insert(wallpaper.path.clone(), wallpaper);
                    }
                }
                Err(_) => complete = false,
            }
        }
    }
    (wallpapers, complete)
}

fn needs_regen(wallpaper: &Wallpaper, thumb: &Path) -> bool {
    let Ok(metadata) = fs::metadata(thumb) else {
        return true;
    };
    if metadata.len() == 0 {
        return true;
    }
    wallpaper.revision.newer_than(&metadata)
}

fn notify_wallpaper(title: &str, message: &str, thumbnail: &Path) {
    let mut command = Command::new("notify-send");
    command.args(["--app-name=Apostrophe Wallpaper", "--icon=image-x-generic"]);
    if let Ok(path) = thumbnail.canonicalize()
        && let Some(path) = path.to_str()
    {
        command.arg(format!("--hint=string:image-path:{path}"));
    }
    let _ = command.args(["--", title, message]).status();
}

fn generate_thumb(wallpaper: &Wallpaper, thumb: &Path) -> bool {
    if !needs_regen(wallpaper, thumb) {
        return false;
    }

    if let Some(parent) = thumb.parent()
        && let Err(err) = fs::create_dir_all(parent)
    {
        eprintln!(
            "failed to create thumbnail cache {}: {err}",
            parent.display()
        );
        return false;
    }

    let Ok(tmp) = tempfile::Builder::new()
        .suffix(".jpg")
        .tempfile_in(thumb.parent().expect("thumbnail cache has a parent"))
    else {
        return false;
    };
    let input_arg = if is_animated(&wallpaper.path) {
        format!("{}[0]", wallpaper.path.display())
    } else {
        wallpaper.path.to_string_lossy().into_owned()
    };

    let status = Command::new("magick")
        .arg(&input_arg)
        .arg("-auto-orient")
        .arg("-thumbnail")
        .arg(format!("{PREVIEW_SIZE}^"))
        .arg("-gravity")
        .arg("center")
        .arg("-extent")
        .arg(PREVIEW_SIZE)
        .arg(tmp.path())
        .status();

    let Ok(status) = status else {
        eprintln!("magick is not available; cannot generate thumbnails");
        return false;
    };
    if !status.success() {
        eprintln!(
            "failed to generate thumbnail for {}",
            wallpaper.path.display()
        );
        return false;
    }

    if let Err(err) = tmp.persist(thumb) {
        eprintln!(
            "failed to move thumbnail into place {}: {err}",
            thumb.display()
        );
        return false;
    }

    println!("thumb {}", wallpaper.path.display());
    if let Some(file_name) = wallpaper.path.file_name().and_then(|n| n.to_str()) {
        notify_wallpaper(
            "Wallpaper Watcher",
            &format!("Generated thumbnail for {file_name}"),
            thumb,
        );
    }
    true
}

fn generate_video_preview(wallpaper: &Wallpaper, cache_dir: &Path) -> bool {
    let hash = wallpaper_hash(&wallpaper.path);
    let preview_mp4 = cache_dir.join(format!("{}.mp4", hash));

    if !needs_regen(wallpaper, &preview_mp4) {
        return false;
    }

    let Ok(tmp) = tempfile::Builder::new()
        .suffix(".mp4")
        .tempfile_in(cache_dir)
    else {
        return false;
    };
    let status = Command::new("ffmpeg")
        .arg("-y")
        .arg("-i")
        .arg(&wallpaper.path)
        .arg("-vf")
        .arg("scale=440:248:force_original_aspect_ratio=increase,crop=440:248")
        .arg("-an")
        .arg("-c:v")
        .arg("libx264")
        .arg("-pix_fmt")
        .arg("yuv420p")
        .arg("-preset")
        .arg("fast")
        .arg("-crf")
        .arg("28")
        .arg(tmp.path())
        .status();

    let Ok(status) = status else {
        eprintln!("ffmpeg is not available; cannot generate video previews");
        return false;
    };
    if !status.success() {
        eprintln!(
            "failed to generate video preview for {}",
            wallpaper.path.display()
        );
        return false;
    }

    if let Err(err) = tmp.persist(&preview_mp4) {
        eprintln!(
            "failed to move preview video into place {}: {err}",
            preview_mp4.display()
        );
        return false;
    }
    true
}

fn cleanup_stale(cache: &Path, wallpapers: &BTreeMap<PathBuf, Wallpaper>) {
    let Ok(entries) = fs::read_dir(cache) else {
        return;
    };
    let live: BTreeSet<_> = wallpapers.keys().map(|path| wallpaper_hash(path)).collect();
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some((hash, suffix)) = name.to_str().and_then(|name| name.split_once('.')) else {
            continue;
        };
        if hash.len() == 16
            && hash.bytes().all(|byte| byte.is_ascii_hexdigit())
            && apos::wallpaper::is_wallpaper_artifact(suffix)
            && !live.contains(hash)
        {
            style::discard_previews(&cache.join(format!("{hash}.jpg")));
            let _ = fs::remove_file(entry.path());
        }
    }
}

fn auto_optimize_video(path: &Path, revision: Revision) -> bool {
    let ext_lower = path
        .extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_ascii_lowercase();
    let output = Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=width,height,r_frame_rate",
            "-of",
            "csv=p=0",
            &path.to_string_lossy(),
        ])
        .output();

    let Ok(out) = output else {
        return false;
    };

    if !out.status.success() {
        return false;
    }

    let info_str = String::from_utf8_lossy(&out.stdout);
    let parts: Vec<&str> = info_str.trim().split(',').collect();
    if parts.len() < 3 {
        return false;
    }

    let width: u32 = parts[0].trim().parse().unwrap_or(0);
    let height: u32 = parts[1].trim().parse().unwrap_or(0);

    let fps_parts: Vec<&str> = parts[2].trim().split('/').collect();
    let fps: f64 = if fps_parts.len() == 2 {
        let num: f64 = fps_parts[0].trim().parse().unwrap_or(0.0);
        let den: f64 = fps_parts[1].trim().parse().unwrap_or(1.0);
        if den > 0.0 { num / den } else { 0.0 }
    } else {
        parts[2].trim().parse().unwrap_or(0.0)
    };

    if width > 1920 || height > 1080 || fps > 30.1 {
        let file_name = path.file_name().and_then(|n| n.to_str()).unwrap_or("video");
        let message = format!(
            "Optimizing {} ({}x{} @ {:.1}fps -> 1080p @ 30fps)...",
            file_name, width, height, fps
        );
        println!("{}", message);
        let _ = Command::new("notify-send")
            .arg("Wallpaper Watcher")
            .arg(message)
            .arg("-i")
            .arg("video-x-generic")
            .status();

        let Some(parent) = path.parent() else {
            return false;
        };
        let Ok(scratch) = tempfile::tempdir_in(parent) else {
            return false;
        };
        let tmp_output = scratch.path().join(format!("optimized.{ext_lower}"));

        let ffmpeg_status = Command::new("ffmpeg")
            .arg("-y")
            .arg("-i")
            .arg(path)
            .arg("-vf")
            .arg("scale=1920:1080,fps=30")
            .arg("-c:v")
            .arg("libx264")
            .arg("-crf")
            .arg("22")
            .arg("-preset")
            .arg("fast")
            .arg("-an")
            .arg(&tmp_output)
            .status();

        match ffmpeg_status {
            Ok(status) if status.success() => {
                if Revision::read(path).ok() != Some(revision) {
                    return false;
                }
                if let Err(e) = fs::rename(&tmp_output, path) {
                    eprintln!("Failed to replace original video file with optimized one: {e}");
                    return false;
                }
                let success_msg = format!("Successfully optimized {file_name}");
                println!("{success_msg}");
                let _ = Command::new("notify-send")
                    .args(["Wallpaper Watcher", &success_msg, "-i", "video-x-generic"])
                    .status();
                let _ = Command::new(apos::dotfiles_dir().join("modules/scripts/set_wallpaper"))
                    .arg("--refresh")
                    .arg(path)
                    .spawn();
                return true;
            }
            _ => eprintln!("ffmpeg optimization failed for {}", path.display()),
        }
    }
    false
}

fn sync_wallpapers(
    wallpapers: &mut BTreeMap<PathBuf, Wallpaper>,
    previous: &BTreeMap<PathBuf, Wallpaper>,
    cache: &Path,
    retry: bool,
    pending_notices: &mut BTreeSet<PathBuf>,
) {
    for wallpaper in wallpapers.values_mut() {
        let changed = previous.get(&wallpaper.path) != Some(wallpaper);
        if !changed && !retry {
            continue;
        }
        let video = is_video(&wallpaper.path);
        if changed
            && video
            && auto_optimize_video(&wallpaper.path, wallpaper.revision)
            && let Ok(revision) = Revision::read(&wallpaper.path)
        {
            wallpaper.revision = revision;
        }

        let thumb = thumb_path(cache, &wallpaper.path);
        if generate_thumb(wallpaper, &thumb) {
            style::discard_previews(&thumb);
            if outline::needs_outline(cache, &wallpaper.path, wallpaper.revision) {
                pending_notices.insert(wallpaper.path.clone());
            }
        }
        if let Err(error) = palette::warm(cache, &wallpaper.path) {
            eprintln!(
                "Could not prepare wallpaper colors for {}: {error}",
                wallpaper.path.display()
            );
        }
        if video {
            generate_video_preview(wallpaper, cache);
        } else if supports_outline(&wallpaper.path)
            && let Err(err) = outline::prepare_colonies(cache, &wallpaper.path)
        {
            eprintln!(
                "failed to cache wallpaper colonies for {}: {err}",
                wallpaper.path.display()
            );
        }
    }
}

fn warm_outline(cache: &Path, wallpaper: &Wallpaper, rembg: &Path, announce: bool) {
    if let Err(err) = outline::warm_outline(cache, &wallpaper.path, rembg) {
        eprintln!(
            "failed to cache wallpaper outline for {}: {err}",
            wallpaper.path.display()
        );
    } else if announce && let Some(name) = wallpaper.path.file_name() {
        let effect = if outline::cached_outline(cache, &wallpaper.path).is_some() {
            "Subject outline"
        } else {
            "Pixel-colony reveal"
        };
        notify_wallpaper(
            "Wallpaper transition ready",
            &format!("{} · {effect}", name.to_string_lossy()),
            &thumb_path(cache, &wallpaper.path),
        );
    }
}

fn warm_styles(cache: &Path, wallpaper: &Wallpaper) {
    let thumbnail = thumb_path(cache, &wallpaper.path);
    if let Err(error) = style::warm_previews(&thumbnail) {
        eprintln!(
            "Could not prepare theme thumbnails for {}: {error}",
            wallpaper.path.display()
        );
    }
    // Saved still-image grades are cheap to reuse; avoid background transcoding of live wallpapers.
    if supports_outline(&wallpaper.path)
        && let Ok(appearance) = style::saved(&wallpaper.path)
        && appearance.active()
        && let Err(error) = style::render(&wallpaper.path, &appearance, false)
    {
        eprintln!(
            "Could not warm the saved wallpaper grade for {}: {error}",
            wallpaper.path.display()
        );
    }
}

fn interval() -> Duration {
    let secs = env::var("WALLPAPER_THUMB_INTERVAL")
        .ok()
        .and_then(|value| value.parse::<u64>().ok())
        .filter(|value| *value > 0)
        .unwrap_or(DEFAULT_INTERVAL_SECS);
    Duration::from_secs(secs)
}

fn print_wallpapers(dirs: &[PathBuf], cache_dir: &Path) {
    let wallpapers = scan_wallpapers(dirs);
    for wallpaper in wallpapers.values() {
        let thumb = thumb_path(cache_dir, &wallpaper.path);
        let thumb_display = if thumb.exists() {
            thumb
        } else {
            wallpaper.path.clone()
        };
        println!("{}\t{}", wallpaper.path.display(), thumb_display.display());
    }
}

fn build_search_index(dirs: &[PathBuf], cache_dir: &Path) -> Vec<SearchEntry> {
    search_entries(&scan_wallpapers(dirs), cache_dir)
}

fn search_entries(wallpapers: &BTreeMap<PathBuf, Wallpaper>, cache_dir: &Path) -> Vec<SearchEntry> {
    let mut entries = Vec::new();

    for wallpaper in wallpapers.values() {
        let thumb = thumb_path(cache_dir, &wallpaper.path);
        let thumb_str = if thumb.exists() {
            thumb.to_string_lossy().into_owned()
        } else {
            wallpaper.path.to_string_lossy().into_owned()
        };

        let stem = wallpaper
            .path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_string();

        let words: Vec<String> = stem
            .replace(['-', '_', '.'], " ")
            .split_whitespace()
            .map(|w| w.to_lowercase())
            .filter(|w| w.len() > 1)
            .collect();

        entries.push(SearchEntry {
            path: wallpaper.path.to_string_lossy().into_owned(),
            thumb: thumb_str,
            stem,
            words,
        });
    }

    entries
}

fn write_search_index(wallpapers: &BTreeMap<PathBuf, Wallpaper>, cache: &Path) {
    let index_path = cache.join("search_index.json");
    let result = serde_json::to_vec(&search_entries(wallpapers, cache))
        .map_err(std::io::Error::other)
        .and_then(|json| {
            if fs::read(&index_path).ok().as_deref() == Some(&json) {
                return Ok(());
            }
            atomic_write(&index_path, &json)
        });
    if let Err(err) = result {
        eprintln!("failed to write search index: {err}");
    }
}

fn search_wallpapers(query: &str, dirs: &[PathBuf], cache_dir: &Path) {
    let index_path = cache_dir.join("search_index.json");

    let entries: Vec<SearchEntry> = if index_path.exists() {
        match fs::read_to_string(&index_path) {
            Ok(data) => {
                serde_json::from_str(&data).unwrap_or_else(|_| build_search_index(dirs, cache_dir))
            }
            Err(_) => {
                eprintln!("failed to read search index, falling back to scan");
                build_search_index(dirs, cache_dir)
            }
        }
    } else {
        build_search_index(dirs, cache_dir)
    };

    let visible = scan_wallpapers(dirs);
    let entries: Vec<_> = entries
        .into_iter()
        .filter(|entry| visible.contains_key(Path::new(&entry.path)))
        .collect();

    let q = query.trim().to_lowercase();
    if q.is_empty() {
        for entry in &entries {
            println!("{}\t{}", entry.path, entry.thumb);
        }
        return;
    }

    let query_words: Vec<&str> = q.split_whitespace().collect();

    let mut scored: Vec<(i64, &SearchEntry)> = entries
        .iter()
        .filter_map(|entry| {
            let mut total_score = 0i64;

            for qw in &query_words {
                let mut best_word_score = fuzzy_score(qw, &entry.stem);

                for word in &entry.words {
                    let ws = fuzzy_score(qw, word);
                    if ws > best_word_score {
                        best_word_score = ws;
                    }
                }

                if best_word_score < 0 {
                    return None;
                }
                total_score += best_word_score;
            }

            Some((total_score, entry))
        })
        .collect();

    scored.sort_by_key(|b| std::cmp::Reverse(b.0));

    for (_, entry) in scored {
        println!("{}\t{}", entry.path, entry.thumb);
    }
}

fn main() {
    let args: Vec<_> = env::args().collect();
    let auto_install = args.iter().any(|arg| arg == "--auto-install-outline-model");
    if auto_install || args.iter().any(|arg| arg == "--install-outline-model") {
        if let Err(err) = outline::install_model(auto_install) {
            eprintln!("failed to install the wallpaper outline model: {err}");
            std::process::exit(1);
        }
        return;
    }

    let once = args.iter().any(|arg| arg == "--once");
    let clean = !args.iter().any(|arg| arg == "--no-clean");
    let (dirs, personal) = watch_dirs();
    let cache = thumbnail_cache();

    if let Some(query) = args.windows(2).find(|w| w[0] == "--search") {
        ensure_personal_dir(personal.as_deref());
        search_wallpapers(&query[1], &dirs, &cache);
        return;
    }
    if args.iter().any(|arg| arg == "--print") {
        ensure_personal_dir(personal.as_deref());
        print_wallpapers(&dirs, &cache);
        return;
    }

    if let Err(err) = fs::create_dir_all(&cache) {
        eprintln!("failed to create wallpaper cache: {err}");
        std::process::exit(1);
    }
    let lock = match fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(cache.join(".watcher.lock"))
    {
        Ok(lock) => lock,
        Err(err) => {
            eprintln!("failed to open wallpaper cache lock: {err}");
            std::process::exit(1);
        }
    };

    let interval = interval();
    let auto_download = !once && env::var("WALLPAPER_OUTLINE_AUTO_DOWNLOAD").as_deref() != Ok("0");
    let mut previous = BTreeMap::new();
    let mut next_retry = Instant::now();
    let mut next_model_download = Instant::now();
    let mut attempted = BTreeMap::new();
    let mut pending_notices = BTreeSet::new();
    let mut model = None;
    let mut worker: Option<thread::JoinHandle<()>> = None;
    let mut style_worker: Option<thread::JoinHandle<()>> = None;
    let mut style_attempted = BTreeMap::new();
    loop {
        if worker.as_ref().is_some_and(|worker| worker.is_finished())
            && let Some(finished) = worker.take()
        {
            let _ = finished.join();
        }
        if style_worker
            .as_ref()
            .is_some_and(|worker| worker.is_finished())
            && let Some(finished) = style_worker.take()
        {
            let _ = finished.join();
        }
        let current_model = outline::model_command();
        if current_model != model {
            attempted.clear();
            model = current_model;
        }
        if auto_download
            && model.is_none()
            && worker.is_none()
            && Instant::now() >= next_model_download
        {
            // The installer checks its persisted one-hour backoff under the lock.
            next_model_download = Instant::now() + Duration::from_secs(60);
            worker = Some(thread::spawn(|| {
                // The installer holds its own lock and can finish across watcher restarts.
                let result = env::current_exe().and_then(|exe| {
                    Command::new(exe)
                        .arg("--auto-install-outline-model")
                        .status()
                });
                if let Err(err) = result {
                    eprintln!("failed to start automatic wallpaper outline setup: {err}");
                }
            }));
        }

        ensure_personal_dir(personal.as_deref());
        let (mut wallpapers, complete_scan) = scan_wallpapers_with_status(&dirs);
        let retry = Instant::now() >= next_retry;
        if retry || wallpapers != previous {
            if let Err(err) = lock.lock() {
                eprintln!("failed to lock wallpaper cache: {err}");
                break;
            }
            sync_wallpapers(
                &mut wallpapers,
                &previous,
                &cache,
                retry,
                &mut pending_notices,
            );
            pending_notices.retain(|path| wallpapers.contains_key(path));
            write_search_index(&wallpapers, &cache);
            if clean && complete_scan {
                cleanup_stale(&cache, &wallpapers);
                if let Err(error) = style::reconcile_switcher_renders(
                    &cache,
                    wallpapers.keys().map(PathBuf::as_path),
                ) {
                    eprintln!("Could not remove stale wallpaper theme renders: {error}");
                }
            }
            if let Err(err) = lock.unlock() {
                eprintln!("failed to unlock wallpaper cache: {err}");
                break;
            }
            if retry {
                next_retry = Instant::now() + Duration::from_secs(60);
                attempted.clear();
                style_attempted.clear();
            }
        }

        if let Some(rembg) = &model {
            if once {
                for wallpaper in wallpapers.values() {
                    warm_outline(&cache, wallpaper, rembg, false);
                }
            } else if worker.is_none()
                && let Some(wallpaper) = wallpapers
                    .values()
                    .filter(|wallpaper| {
                        attempted.get(&wallpaper.path) != Some(&wallpaper.revision)
                            && outline::needs_outline(&cache, &wallpaper.path, wallpaper.revision)
                    })
                    .max_by_key(|wallpaper| {
                        fs::metadata(&wallpaper.path)
                            .and_then(|meta| meta.modified())
                            .ok()
                    })
            {
                attempted.insert(wallpaper.path.clone(), wallpaper.revision);
                let announce = pending_notices.remove(&wallpaper.path);
                let (wallpaper, cache, rembg) = (wallpaper.clone(), cache.clone(), rembg.clone());
                worker = Some(thread::spawn(move || {
                    warm_outline(&cache, &wallpaper, &rembg, announce)
                }));
            } else if worker.is_none() {
                outline::release_idle_model();
            }
        } else {
            outline::release_idle_model();
        }
        if once {
            for wallpaper in wallpapers.values() {
                warm_styles(&cache, wallpaper);
            }
        } else if style_worker.is_none()
            && let Some(wallpaper) = wallpapers
                .values()
                .filter(|wallpaper| {
                    style_attempted.get(&wallpaper.path) != Some(&wallpaper.revision)
                })
                .filter(|wallpaper| !style::previews_ready(&thumb_path(&cache, &wallpaper.path)))
                .max_by_key(|wallpaper| {
                    fs::metadata(&wallpaper.path)
                        .and_then(|meta| meta.modified())
                        .ok()
                })
        {
            style_attempted.insert(wallpaper.path.clone(), wallpaper.revision);
            let (wallpaper, cache) = (wallpaper.clone(), cache.clone());
            style_worker = Some(thread::spawn(move || warm_styles(&cache, &wallpaper)));
        }
        if once {
            break;
        }
        previous = wallpapers;
        thread::sleep(interval);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_wallpapers_lose_outlines_and_palettes_only() -> std::io::Result<()> {
        let directory = tempfile::tempdir()?;
        let source_dir = directory.path().join("wallpapers");
        let cache = directory.path().join("cache");
        fs::create_dir(&source_dir)?;
        fs::create_dir(&cache)?;
        let missing = source_dir.join("removed.jpg");
        let kept = source_dir.join("kept.jpg");
        fs::write(&kept, b"wallpaper")?;
        let removed_hash = wallpaper_hash(&missing);
        let live_hash = wallpaper_hash(&kept);
        for hash in [&removed_hash, &live_hash] {
            for suffix in [
                "jpg",
                "json",
                "mp4",
                "palette-v2.json",
                "outline-v3.bmp",
                "colonies-v2.bmp",
                "other.bmp",
            ] {
                fs::write(cache.join(format!("{hash}.{suffix}")), b"cache")?;
            }
        }
        let (wallpapers, complete) = scan_wallpapers_with_status(&[source_dir]);
        assert!(complete);
        cleanup_stale(&cache, &wallpapers);
        for suffix in [
            "jpg",
            "json",
            "mp4",
            "palette-v2.json",
            "outline-v3.bmp",
            "colonies-v2.bmp",
        ] {
            assert!(!cache.join(format!("{removed_hash}.{suffix}")).exists());
            assert!(cache.join(format!("{live_hash}.{suffix}")).exists());
        }
        assert!(cache.join(format!("{removed_hash}.other.bmp")).exists());
        assert!(kept.exists());
        Ok(())
    }
}
