//! One wallpaper analysis serves the watcher, picker and desktop apply path.
use std::collections::HashMap;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::{Deserialize, Serialize};

use super::{Revision, is_video, thumbnail_cache, wallpaper_hash};

#[derive(Deserialize, Serialize)]
struct Swatch {
    color: String,
}

#[derive(Deserialize, Serialize)]
struct Role {
    light: Swatch,
    dark: Swatch,
    default: Swatch,
}

#[derive(Deserialize, Serialize)]
struct Analysis {
    colors: HashMap<String, Role>,
    is_dark_mode: bool,
}

fn cache_path(cache: &Path, source: &Path) -> PathBuf {
    cache.join(format!("{}.palette-v2.json", wallpaper_hash(source)))
}

fn analyze_sample(sample: &Path) -> io::Result<(bool, &'static str)> {
    let bytes = output(
        Command::new("magick")
            .arg(sample)
            .args(["-depth", "8", "rgb:-"]),
    )?;
    classify_pixels(&bytes)
}

fn classify_pixels(bytes: &[u8]) -> io::Result<(bool, &'static str)> {
    let mut bright = 0;
    let mut chromatic = 0;
    let mut strong = 0;
    let mut total = 0;
    let (pixels, _) = bytes.as_chunks::<3>();
    for &[r, g, b] in pixels {
        let luma = 2126 * u32::from(r) + 7152 * u32::from(g) + 722 * u32::from(b);
        let spread = r.max(g).max(b) - r.min(g).min(b);
        bright += usize::from(luma >= 1_480_000);
        chromatic += usize::from(spread >= 13);
        strong += usize::from(spread >= 38);
        total += 1;
    }
    if total == 0 {
        return Err(io::Error::other("wallpaper sample is empty"));
    }
    let scheme = if chromatic * 100 < total * 4 {
        "scheme-monochrome"
    } else if strong * 100 < total * 12 {
        "scheme-neutral"
    } else {
        "scheme-tonal-spot"
    };
    Ok((bright * 100 >= total * 55, scheme))
}

fn output(command: &mut Command) -> io::Result<Vec<u8>> {
    let result = command.output()?;
    if !result.status.success() {
        return Err(io::Error::other(format!(
            "{}: {}",
            command.get_program().to_string_lossy(),
            String::from_utf8_lossy(&result.stderr).trim()
        )));
    }
    Ok(result.stdout)
}

fn prepare(cache: &Path, source: &Path) -> io::Result<Analysis> {
    let revision = Revision::read(source)?;
    let path = cache_path(cache, source);
    if path
        .metadata()
        .is_ok_and(|meta| !revision.newer_than(&meta))
        && let Some(analysis) = crate::read_json(&path)
    {
        return Ok(analysis);
    }

    let sample = tempfile::Builder::new().suffix(".png").tempfile()?;
    if is_video(source) {
        output(
            Command::new("ffmpeg")
                .args(["-nostdin", "-v", "error", "-y", "-i"])
                .arg(source)
                .args([
                    "-vf",
                    "scale=320:320:force_original_aspect_ratio=decrease",
                    "-frames:v",
                    "1",
                    "-threads",
                    "1",
                    "-update",
                    "1",
                ])
                .arg(sample.path()),
        )?;
    } else {
        let mut frame = source.as_os_str().to_owned();
        frame.push("[0]");
        output(
            Command::new("magick")
                .args(["-limit", "thread", "1"])
                .arg(frame)
                .args([
                    "-auto-orient",
                    "-thumbnail",
                    "320x320>",
                    "-colorspace",
                    "sRGB",
                    "-background",
                    "#202020",
                    "-alpha",
                    "remove",
                    "-strip",
                ])
                .arg(sample.path()),
        )?;
    }
    let (light, scheme) = analyze_sample(sample.path())?;
    let json = output(
        Command::new("matugen")
            .arg("image")
            .arg(sample.path())
            .args([
                "--json",
                "hex",
                "--dry-run",
                "--source-color-index",
                "0",
                "--type",
                scheme,
                "--mode",
                if light { "light" } else { "dark" },
            ]),
    )?;
    let analysis: Analysis = serde_json::from_slice(&json)?;
    if Revision::read(source)? != revision {
        return Err(io::Error::other(
            "wallpaper changed during palette analysis",
        ));
    }
    crate::state_file::atomic_write(&path, &serde_json::to_vec(&analysis)?)?;
    Ok(analysis)
}

/// Publish the same auto colors to the picker that are used for desktop theme generation.
pub fn warm(cache: &Path, source: &Path) -> io::Result<()> {
    let analysis = prepare(cache, source)?;
    let path = cache.join(format!("{}.json", wallpaper_hash(source)));
    let shared = cache_path(cache, source);
    if let Ok(analysis_meta) = shared.metadata()
        && path
            .metadata()
            .is_ok_and(|meta| meta.modified().ok() >= analysis_meta.modified().ok())
    {
        return Ok(());
    }
    crate::state_file::atomic_write(&path, &serde_json::to_vec(&analysis)?)
}

pub fn colors(source: &Path, mode: &str) -> io::Result<HashMap<String, String>> {
    let mut analysis = prepare(&thumbnail_cache(), source)?;
    Ok(analysis
        .colors
        .drain()
        .map(|(name, role)| {
            let swatch = match mode {
                "light" => role.light,
                "dark" => role.dark,
                _ => role.default,
            };
            (name, swatch.color)
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bright_subject_does_not_force_a_dark_wallpaper_into_light_mode() {
        let bytes = [[6, 20, 54]; 9]
            .into_iter()
            .chain([[252, 252, 252]])
            .flatten()
            .collect::<Vec<_>>();
        assert_eq!(
            classify_pixels(&bytes).unwrap(),
            (false, "scheme-tonal-spot")
        );
    }

    #[test]
    fn pale_and_grayscale_wallpapers_get_light_palettes() {
        assert_eq!(
            classify_pixels(&[235, 235, 235, 190, 190, 190]).unwrap(),
            (true, "scheme-monochrome")
        );
        assert_eq!(
            classify_pixels(&[222, 210, 191, 238, 219, 213]).unwrap(),
            (true, "scheme-neutral")
        );
    }
}
