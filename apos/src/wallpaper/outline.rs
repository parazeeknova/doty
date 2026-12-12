//! Build wallpaper transition maps. Outline maps store signed distance and
//! stroke/reveal timing as RGB. Colony maps store a 16-bit arrival time in RG.

use super::models::{lock_install, notify_model};
use super::{Revision, supports_outline, wallpaper_hash};
use std::cmp::Reverse;
use std::collections::{BinaryHeap, VecDeque};
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::Duration;

const MAP_SIZE: &str = "960x960>";
const OUTLINE_VERSION: u8 = 3;
const COLONIES_VERSION: u8 = 2;

fn cache_path(cache: &Path, source: &Path) -> PathBuf {
    cache.join(format!(
        "{}.outline-v{OUTLINE_VERSION}.bmp",
        wallpaper_hash(source)
    ))
}

const COLONY_WIDTH: usize = 320;
const COLONY_HEIGHT: usize = 180;
const MODEL: &str = "birefnet-general-lite";
const MODEL_RETRY_DELAY: Duration = Duration::from_secs(60 * 60);

fn colonies_path(cache: &Path, source: &Path) -> PathBuf {
    cache.join(format!(
        "{}.colonies-v{COLONIES_VERSION}.bmp",
        wallpaper_hash(source)
    ))
}

fn fresh(cache: &Path, revision: Revision) -> Option<fs::Metadata> {
    let meta = cache.metadata().ok()?;
    (!revision.newer_than(&meta)).then_some(meta)
}

fn use_colonies(source: &Path) -> bool {
    let config = crate::quickshell_dir().join("wallpaper_transition/no-outline.txt");
    fs::read_to_string(config).is_ok_and(|contents| {
        contents.lines().map(str::trim).any(|entry| {
            !entry.is_empty()
                && !entry.starts_with('#')
                && (source == Path::new(entry)
                    || source.file_name().is_some_and(|name| name == entry))
        })
    })
}

pub fn cached_outline(cache: &Path, source: &Path) -> Option<PathBuf> {
    let path = cache_path(cache, source);
    (fresh(&path, Revision::read(source).ok()?)?.len() > 0 && !use_colonies(source)).then_some(path)
}

pub fn cached_colonies(cache: &Path, source: &Path) -> Option<PathBuf> {
    let path = colonies_path(cache, source);
    (path.metadata().ok()?.len() > 54).then_some(path)
}

fn model_dir() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::home_dir().join(".local/share"))
        .join("apos/wallpaper-outline")
}

pub fn model_command() -> Option<PathBuf> {
    if let Some(command) = std::env::var_os("WALLPAPER_REMBG") {
        return Some(PathBuf::from(command));
    }
    #[cfg(feature = "wallpaper-outline")]
    {
        native_weights(&model_dir())
    }
    #[cfg(not(feature = "wallpaper-outline"))]
    None
}

#[cfg(feature = "wallpaper-outline")]
fn native_weights(dir: &Path) -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("WALLPAPER_OUTLINE_WEIGHTS").map(PathBuf::from) {
        return path.is_file().then_some(path);
    }
    let filename = format!("{MODEL}.onnx");
    let path = dir.join("models/models").join(MODEL).join(filename);
    path.is_file().then_some(path)
}

pub fn install_model(automatic: bool) -> io::Result<()> {
    let dir = model_dir();
    let _lock = lock_install(&dir)?;
    if model_command().is_some() {
        return Ok(());
    }

    let failure = dir.join(".last-install-failure");
    if automatic {
        if failure
            .metadata()
            .and_then(|meta| meta.modified())
            .is_ok_and(|time| {
                time.elapsed()
                    .is_ok_and(|elapsed| elapsed < MODEL_RETRY_DELAY)
            })
        {
            return Ok(());
        }
        // The notification daemon can still be starting when Hyprland launches the watcher.
        for _ in 0..6 {
            if notify_model(
                "Downloading wallpaper outline model",
                "BiRefNet is setting up in the background (about 1 GB on disk). Pixel-colony transitions are available meanwhile.",
            ) {
                break;
            }
            thread::sleep(Duration::from_millis(500));
        }
    }

    // A previous install may have left its marker behind when weights or the
    // executable were removed. Only publish readiness after inference works.
    let ready = dir.join("ready");
    if ready.is_file() {
        fs::remove_file(ready)?;
    }
    let result = download_model(&dir);
    if result.is_ok() {
        let _ = fs::remove_file(&failure);
        if automatic {
            notify_model(
                "Wallpaper outline model ready",
                "Apostrophe is now preparing subject outlines for your wallpaper library.",
            );
        }
    } else if automatic {
        let _ = fs::write(failure, []);
        notify_model(
            "Wallpaper outline setup will retry",
            "Apostrophe will retry in about an hour. Pixel-colony transitions are available.",
        );
    }
    result
}

fn download_model(_dir: &Path) -> io::Result<()> {
    Err(io::Error::other(
        "install the Nix-provisioned BiRefNet weights or set WALLPAPER_OUTLINE_WEIGHTS",
    ))
}

fn run(command: &mut Command) -> io::Result<()> {
    if command.status()?.success() {
        Ok(())
    } else {
        Err(io::Error::other(format!(
            "{:?} failed",
            command.get_program()
        )))
    }
}

pub fn needs_outline(cache: &Path, source: &Path, revision: Revision) -> bool {
    supports_outline(source)
        && fresh(&cache_path(cache, source), revision).is_none()
        && !use_colonies(source)
}

fn infer(rembg: &Path, image: &Path, mask: &Path) -> io::Result<()> {
    #[cfg(feature = "wallpaper-outline")]
    if rembg.extension().is_some_and(|ext| ext == "onnx") {
        return infer_onnx(rembg, image, mask).map_err(|error| io::Error::other(error.to_string()));
    }
    let dir = model_dir();
    let mut command = Command::new(rembg);
    command
        .args(["i", "-m", MODEL, "-om"])
        .arg(image)
        .arg(mask)
        .env("REMBG_HOME", dir.join("models"))
        .env("OMP_NUM_THREADS", "2")
        .stdout(Stdio::null());
    if rembg == dir.join("venv/bin/rembg") {
        command.env("U2NET_HOME", dir.join("models"));
    }

    // Native Python on NixOS does not pick up nix-ld's libraries on its own
    // when it imports ONNX Runtime and the other binary wheels.
    let nix_libraries = Path::new("/run/current-system/sw/share/nix-ld/lib");
    let libraries = std::env::var_os("LD_LIBRARY_PATH").unwrap_or_default();
    let configured = std::env::var_os("WALLPAPER_MODEL_LIBRARY_PATH").unwrap_or_default();
    let paths = std::env::split_paths(&libraries)
        .chain(std::env::split_paths(&configured))
        .filter(|path| !path.as_os_str().is_empty())
        .chain(nix_libraries.is_dir().then(|| nix_libraries.to_owned()));
    let library_path = std::env::join_paths(paths).map_err(io::Error::other)?;
    if !library_path.is_empty() {
        command.env("LD_LIBRARY_PATH", library_path);
    }
    run(&mut command)
}

#[cfg(feature = "wallpaper-outline")]
static SEGMENTATION_SESSION: std::sync::Mutex<Option<(PathBuf, ort::session::Session)>> =
    std::sync::Mutex::new(None);

pub fn release_idle_model() {
    #[cfg(feature = "wallpaper-outline")]
    if let Ok(mut slot) = SEGMENTATION_SESSION.try_lock() {
        *slot = None;
    }
}

#[cfg(feature = "wallpaper-outline")]
fn infer_onnx(weights: &Path, input: &Path, output: &Path) -> anyhow::Result<()> {
    use image::imageops::FilterType;
    use ort::{session::Session, value::Tensor};

    let mut slot = SEGMENTATION_SESSION
        .lock()
        .map_err(|_| anyhow::anyhow!("outline model session interrupted"))?;
    if slot.as_ref().is_none_or(|(path, _)| path != weights) {
        let environment = if let Some(path) = std::env::var_os("WALLPAPER_OUTLINE_ORT") {
            ort::init_from(PathBuf::from(path))?.build()?
        } else {
            ort::init().build()?
        };
        let session = Session::builder(&environment)?
            .with_intra_threads(2)
            .map_err(|error| anyhow::anyhow!("{error}"))?
            .commit_from_file(weights)?;
        *slot = Some((weights.to_path_buf(), session));
    }
    let (_, session) = slot.as_mut().expect("outline session initialized");
    let image = image::open(input)?.into_rgb8();
    let (width, height) = image.dimensions();
    let resized = image::imageops::resize(&image, 1024, 1024, FilterType::Lanczos3);
    let plane = 1024 * 1024;
    let mut tensor = vec![0f32; 3 * plane];
    let mean = [0.485, 0.456, 0.406];
    let std = [0.229, 0.224, 0.225];
    for (index, pixel) in resized.pixels().enumerate() {
        for channel in 0..3 {
            tensor[channel * plane + index] =
                (f32::from(pixel[channel]) / 255.0 - mean[channel]) / std[channel];
        }
    }
    let outputs = session.run(ort::inputs![Tensor::from_array((
        [1usize, 3, 1024, 1024],
        tensor
    ))?])?;
    let (shape, logits) = outputs[0].try_extract_tensor::<f32>()?;
    anyhow::ensure!(
        shape.len() == 4 && shape[2] > 0 && shape[3] > 0,
        "invalid BiRefNet output shape"
    );
    let (h, w) = (u32::try_from(shape[2])?, u32::try_from(shape[3])?);
    let values = logits
        .get(..w as usize * h as usize)
        .ok_or_else(|| anyhow::anyhow!("short BiRefNet output"))?;
    let probabilities: Vec<_> = values.iter().map(|v| 1.0 / (1.0 + (-v).exp())).collect();
    let min = probabilities.iter().copied().fold(f32::INFINITY, f32::min);
    let max = probabilities
        .iter()
        .copied()
        .fold(f32::NEG_INFINITY, f32::max);
    anyhow::ensure!(
        max.is_finite() && max > min,
        "BiRefNet returned a constant mask"
    );
    let pixels = probabilities
        .iter()
        .map(|p| ((p - min) / (max - min) * 255.0) as u8)
        .collect();
    let mask =
        image::GrayImage::from_raw(w, h, pixels).ok_or_else(|| anyhow::anyhow!("invalid mask"))?;
    image::imageops::resize(&mask, width, height, FilterType::Lanczos3).save(output)?;
    Ok(())
}

pub fn warm_outline(cache: &Path, source: &Path, rembg: &Path) -> io::Result<()> {
    if !needs_outline(cache, source, Revision::read(source)?) {
        return Ok(());
    }
    fs::create_dir_all(cache)?;
    let lock = fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(cache.join(".outline-worker.lock"))?;
    lock.lock()?;
    let revision = Revision::read(source)?;
    if !needs_outline(cache, source, revision) {
        return Ok(());
    }
    let scratch = tempfile::tempdir_in(cache)?;
    let image = scratch.path().join("input.png");
    let mask = scratch.path().join("mask.png");
    let mut first_frame = source.as_os_str().to_owned();
    first_frame.push("[0]");
    run(Command::new("magick")
        .args(["-limit", "thread", "1"])
        .arg(first_frame)
        .args(["-auto-orient", "-thumbnail", "1024x1024>"])
        .arg(&image))?;
    infer(rembg, &image, &mask)?;
    let output = Command::new("magick")
        .arg(&mask)
        .args([
            "-thumbnail",
            MAP_SIZE,
            "-alpha",
            "off",
            "-type",
            "TrueColor",
            "-depth",
            "8",
            "ppm:-",
        ])
        .output()?;
    if !output.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).into_owned(),
        ));
    }
    let (width, height, pixels) = read_ppm(&output.stdout)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid subject mask"))?;
    let field = make_field(width, height, pixels);
    let mut temporary = tempfile::NamedTempFile::new_in(cache)?;
    if let Some(field) = field {
        write_bmp(&mut temporary, width, height, &field)?;
    }
    if Revision::read(source)? != revision {
        return Err(io::Error::other(
            "wallpaper changed while generating its outline",
        ));
    }
    // An empty file records a successful inference with no clear subject.
    temporary.persist(cache_path(cache, source))?;
    Ok(())
}

pub fn prepare_colonies(cache: &Path, source: &Path) -> io::Result<PathBuf> {
    if let Some(path) = cached_colonies(cache, source) {
        return Ok(path);
    }
    let path = colonies_path(cache, source);
    let seed = u64::from_str_radix(&wallpaper_hash(source), 16).unwrap_or(1);
    let field = colonies(seed);
    fs::create_dir_all(cache)?;
    let mut temporary = tempfile::NamedTempFile::new_in(cache)?;
    write_bmp(&mut temporary, COLONY_WIDTH, COLONY_HEIGHT, &field)?;
    temporary.persist(&path)?;
    Ok(path)
}

fn random(seed: &mut u64) -> u64 {
    // SplitMix64, also used for deterministic maps across watcher restarts.
    *seed = seed.wrapping_add(0x9e3779b97f4a7c15);
    let mut value = *seed;
    value = (value ^ (value >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    value = (value ^ (value >> 27)).wrapping_mul(0x94d049bb133111eb);
    value ^ (value >> 31)
}

fn colonies(mut seed: u64) -> Vec<[u8; 3]> {
    let (width, height) = (COLONY_WIDTH, COLONY_HEIGHT);
    let initial_seed = seed;
    let cost: Vec<_> = (0..width * height)
        .map(|i| {
            let (x, y) = (i % width, i / width);
            let mut coarse = initial_seed ^ ((y / 6 * width + x / 6) as u64);
            let slow_patch = random(&mut coarse) % 29;
            5 + slow_patch as u32 + (random(&mut seed) % 26) as u32
        })
        .collect();
    let mut queue = BinaryHeap::new();
    let mut arrival = vec![u32::MAX; width * height];
    for _ in 0..9 {
        let x = width / 12 + random(&mut seed) as usize % (width * 5 / 6);
        let y = height / 12 + random(&mut seed) as usize % (height * 5 / 6);
        let i = y * width + x;
        let time = (random(&mut seed) % 430) as u32;
        arrival[i] = arrival[i].min(time);
        queue.push(Reverse((arrival[i], i)));
    }
    while let Some(Reverse((time, i))) = queue.pop() {
        if time != arrival[i] {
            continue;
        }
        for j in neighbors(i, width, height) {
            let step = if i.abs_diff(j) % width == 0 || i / width == j / width {
                10
            } else {
                14
            };
            let next = time + (cost[i] + cost[j]) * step / 20;
            if next < arrival[j] {
                arrival[j] = next;
                queue.push(Reverse((next, j)));
            }
        }
    }
    // Rank by covered area, so dense clusters cannot make the reveal stall.
    let mut ranked: Vec<_> = (0..arrival.len()).collect();
    ranked.sort_unstable_by_key(|&i| (arrival[i], i));
    let mut field = vec![[0; 3]; arrival.len()];
    for (rank, i) in ranked.into_iter().enumerate() {
        let [high, low] = ((rank * 65535 / (arrival.len() - 1)) as u16).to_be_bytes();
        field[i] = [high, low, 0];
    }
    field
}

fn read_ppm(data: &[u8]) -> Option<(usize, usize, &[[u8; 3]])> {
    // ImageMagick emits binary P6 with no comments for this conversion.
    let (header, data) = data.split_at(
        data.iter()
            .enumerate()
            .filter(|(_, byte)| **byte == b'\n')
            .nth(2)?
            .0
            + 1,
    );
    let mut fields = std::str::from_utf8(header).ok()?.split_ascii_whitespace();
    if fields.next()? != "P6" {
        return None;
    }
    let width: usize = fields.next()?.parse().ok()?;
    let height: usize = fields.next()?.parse().ok()?;
    let (pixels, remainder) = data.as_chunks::<3>();
    (fields.next()? == "255" && remainder.is_empty() && width.checked_mul(height)? == pixels.len())
        .then_some((width, height, pixels))
}

fn neighbors(i: usize, width: usize, height: usize) -> impl Iterator<Item = usize> {
    let (x, y) = (i % width, i / width);
    (y.saturating_sub(1)..=(y + 1).min(height - 1)).flat_map(move |row| {
        (x.saturating_sub(1)..=(x + 1).min(width - 1))
            .map(move |column| row * width + column)
            .filter(move |&neighbor| neighbor != i)
    })
}

fn foreground(width: usize, height: usize, pixels: &[[u8; 3]]) -> Option<Vec<bool>> {
    if pixels
        .iter()
        .filter(|pixel| (26..230).contains(&pixel[0]))
        .count()
        * 100
        > pixels.len() * 6
    {
        return None;
    }
    let mut candidates: Vec<_> = pixels.iter().map(|pixel| pixel[0] >= 128).collect();
    let mut mask = vec![false; pixels.len()];
    let mut component = Vec::new();
    let mut covered = 0;
    for start in 0..candidates.len() {
        if !candidates[start] {
            continue;
        }
        component.clear();
        component.push(start);
        candidates[start] = false;
        let mut head = 0;
        while head < component.len() {
            for neighbor in neighbors(component[head], width, height) {
                if candidates[neighbor] {
                    candidates[neighbor] = false;
                    component.push(neighbor);
                }
            }
            head += 1;
        }
        if component.len() * 500 >= pixels.len() {
            covered += component.len();
            for &i in &component {
                mask[i] = true;
            }
        }
    }
    (covered * 125 >= pixels.len() && covered * 100 <= pixels.len() * 72).then_some(mask)
}

// Chamfer distance with a nearest-contour label, in thirds of a map pixel.
fn distances(width: usize, labels: &mut [usize], distance: &mut [u16]) {
    for reverse in [false, true] {
        for offset in 0..labels.len() {
            let i = if reverse {
                labels.len() - 1 - offset
            } else {
                offset
            };
            let x = i % width;
            let horizontal = if reverse { i + 1 } else { i.wrapping_sub(1) };
            let vertical = if reverse {
                i + width
            } else {
                i.wrapping_sub(width)
            };
            let candidates = [
                (horizontal, 3, if reverse { x + 1 < width } else { x > 0 }),
                (vertical, 3, true),
                (
                    vertical.wrapping_sub(1),
                    4,
                    x > 0 && vertical < labels.len(),
                ),
                (
                    vertical.wrapping_add(1),
                    4,
                    x + 1 < width && vertical < labels.len(),
                ),
            ];
            for (neighbor, weight, valid) in candidates {
                if valid && neighbor < labels.len() {
                    let candidate = distance[neighbor].saturating_add(weight);
                    if candidate < distance[i] {
                        distance[i] = candidate;
                        labels[i] = labels[neighbor];
                    }
                }
            }
        }
    }
}

fn make_field(width: usize, height: usize, pixels: &[[u8; 3]]) -> Option<Vec<[u8; 3]>> {
    if width < 8 || height < 8 {
        return None;
    }

    let mask = foreground(width, height, pixels)?;
    let edge: Vec<_> = mask
        .iter()
        .enumerate()
        .map(|(i, &inside)| inside && neighbors(i, width, height).any(|j| !mask[j]))
        .collect();

    // Walk both ways from the top of each substantial contour.
    let mut order = vec![0u32; pixels.len()];
    let mut draw_time = vec![0; pixels.len()];
    let mut queue = VecDeque::new();
    let mut contour = Vec::new();
    for start in 0..edge.len() {
        if !edge[start] || order[start] != 0 {
            continue;
        }
        contour.clear();
        order[start] = 1;
        queue.push_back(start);
        let mut longest = 1;
        while let Some(i) = queue.pop_front() {
            contour.push(i);
            for j in neighbors(i, width, height) {
                if edge[j] && order[j] == 0 {
                    order[j] = order[i] + 1;
                    longest = longest.max(order[j]);
                    queue.push_back(j);
                }
            }
        }
        if contour.len() >= 28 {
            for &i in &contour {
                draw_time[i] = (order[i] * 255 / longest).max(1) as u8;
            }
        }
    }
    if !draw_time.iter().any(|&time| time > 0) {
        return None;
    }

    let mut labels: Vec<_> = (0..pixels.len()).collect();
    let mut distance: Vec<_> = edge
        .iter()
        .map(|&seed| if seed { 0 } else { u16::MAX })
        .collect();
    distances(width, &mut labels, &mut distance);
    let mut max_in = 1;
    let mut max_out = 1;
    for (&inside, &d) in mask.iter().zip(&distance) {
        if inside {
            max_in = max_in.max(d);
        } else {
            max_out = max_out.max(d);
        }
    }

    Some(
        (0..pixels.len())
            .map(|i| {
                let draw = draw_time[labels[i]];
                let distance = i32::from(distance[i]);
                // The half-pixel offset places the zero crossing between
                // foreground and background samples. The shader uses the
                // local gradient to keep the stroke width stable on screen.
                let signed = if mask[i] {
                    -distance * 4 - 6
                } else {
                    distance * 4 - 6
                };
                let limit = if mask[i] { max_in } else { max_out };
                let reveal = distance * 255 / i32::from(limit);
                [(128 + signed).clamp(0, 255) as u8, draw, reveal as u8]
            })
            .collect(),
    )
}

fn write_bmp(
    output: &mut impl Write,
    width: usize,
    height: usize,
    field: &[[u8; 3]],
) -> io::Result<()> {
    let stride = (width * 3).next_multiple_of(4);
    let image_size = (stride * height) as u32;
    let mut header = [0u8; 54];
    header[..2].copy_from_slice(b"BM");
    header[2..6].copy_from_slice(&(54 + image_size).to_le_bytes());
    header[10..14].copy_from_slice(&54u32.to_le_bytes());
    header[14..18].copy_from_slice(&40u32.to_le_bytes());
    header[18..22].copy_from_slice(&(width as i32).to_le_bytes());
    header[22..26].copy_from_slice(&(-(height as i32)).to_le_bytes());
    header[26..28].copy_from_slice(&1u16.to_le_bytes());
    header[28..30].copy_from_slice(&24u16.to_le_bytes());
    header[34..38].copy_from_slice(&image_size.to_le_bytes());
    output.write_all(&header)?;
    let mut row = vec![0; stride];
    for scanline in field.chunks_exact(width) {
        for (bgr, &[r, g, b]) in row.as_chunks_mut::<3>().0.iter_mut().zip(scanline) {
            *bgr = [b, g, r];
        }
        output.write_all(&row)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn outline_traces_the_subject_before_revealing_the_scene() {
        let (width, height) = (64, 64);
        let mut pixels = vec![[0; 3]; width * height];
        for row in pixels.chunks_exact_mut(width).skip(16).take(32) {
            row[16..48].fill([255; 3]);
        }
        let field = make_field(width, height, &pixels).unwrap();
        let upper_edge = field[16 * width + 16];
        let lower_edge = field[47 * width + 47];
        assert!(upper_edge[0] < 128);
        assert!(field[15 * width + 16][0] > 128);
        assert!(field[32 * width + 32][0] < upper_edge[0]);
        assert!(upper_edge[1] < lower_edge[1]);
        assert!(field[32 * width + 32][2] > upper_edge[2]);
        assert!(field[0][2] > field[15 * width + 16][2]);
    }

    #[test]
    fn ambiguous_and_empty_masks_have_no_outline() {
        assert!(make_field(64, 64, &[[127; 3]; 4096]).is_none());
        assert!(make_field(64, 64, &[[0; 3]; 4096]).is_none());
    }

    #[test]
    fn colony_grid_covers_the_screen_with_unique_ranked_arrivals() {
        let grid = colonies(42);
        let mut arrivals: Vec<_> = grid
            .iter()
            .map(|&[high, low, _]| u16::from_be_bytes([high, low]))
            .collect();
        arrivals.sort_unstable();
        assert_eq!(arrivals.len(), COLONY_WIDTH * COLONY_HEIGHT);
        assert_eq!(arrivals[0], 0);
        assert_eq!(arrivals.last(), Some(&u16::MAX));
        assert!(arrivals.windows(2).all(|pair| pair[0] < pair[1]));
        assert_eq!(grid, colonies(42));
        assert_ne!(grid, colonies(43));
    }
}
