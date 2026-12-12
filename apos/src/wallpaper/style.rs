use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::fs;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::{Deserialize, Serialize};

use super::{Revision, is_video};
use crate::keyboard_backlight::hex_to_rgb;

const VANILLA: &str = "vanilla";
const FAMILIES: &[(&str, &[(&str, &str)])] = &[
    ("Vanilla", &[("vanilla", "Original")]),
    (
        "Catppuccin",
        &[
            ("catppuccin-mocha", "Mocha"),
            ("catppuccin-macchiato", "Macchiato"),
            ("catppuccin-frappe", "Frappé"),
            ("catppuccin-latte", "Latte"),
        ],
    ),
    (
        "Gruvbox",
        &[
            ("gruvbox-dark", "Dark"),
            ("gruvbox-dark-hard", "Dark Hard"),
            ("gruvbox-dark-soft", "Dark Soft"),
            ("gruvbox-light", "Light"),
            ("gruvbox-material-dark-hard", "Material Dark Hard"),
            ("gruvbox-material-dark-medium", "Material Dark Medium"),
            ("gruvbox-material-dark-soft", "Material Dark Soft"),
            ("gruvbox-material-light-hard", "Material Light Hard"),
            ("gruvbox-material-light-medium", "Material Light Medium"),
            ("gruvbox-material-light-soft", "Material Light Soft"),
        ],
    ),
    (
        "Nord",
        &[
            ("nord", "Nord"),
            ("nord-light", "Light"),
            ("nordic", "Nordic"),
        ],
    ),
    (
        "Tokyo Night",
        &[
            ("tokyo-night", "Night"),
            ("tokyo-night-storm", "Storm"),
            ("tokyo-night-moon", "Moon"),
            ("tokyo-night-light", "Light"),
        ],
    ),
    (
        "Rosé Pine",
        &[
            ("rose-pine", "Rosé Pine"),
            ("rose-pine-moon", "Moon"),
            ("rose-pine-dawn", "Dawn"),
        ],
    ),
    (
        "Dracula",
        &[
            ("dracula", "Dracula"),
            ("dracula-soft", "Soft"),
            ("alucard", "Alucard"),
        ],
    ),
    (
        "Everforest",
        &[
            ("everforest-dark-medium", "Dark Medium"),
            ("everforest-dark-hard", "Dark Hard"),
            ("everforest-dark-soft", "Dark Soft"),
            ("everforest-light-medium", "Light Medium"),
            ("everforest-light-hard", "Light Hard"),
            ("everforest-light-soft", "Light Soft"),
        ],
    ),
    (
        "Kanagawa",
        &[
            ("kanagawa-wave", "Wave"),
            ("kanagawa-dragon", "Dragon"),
            ("kanagawa-lotus", "Lotus"),
        ],
    ),
    (
        "Solarized",
        &[("solarized-dark", "Dark"), ("solarized-light", "Light")],
    ),
    (
        "Selenized",
        &[
            ("selenized-dark", "Dark"),
            ("selenized-light", "Light"),
            ("selenized-black", "Black"),
            ("selenized-white", "White"),
        ],
    ),
    (
        "One Dark & Light",
        &[
            ("onedark", "One Dark"),
            ("onelight", "One Light"),
            ("atom-one-dark", "Atom One Dark"),
        ],
    ),
    (
        "Monokai",
        &[
            ("monokai", "Monokai"),
            ("monokai-pro", "Pro"),
            ("monokai-extended", "Extended"),
        ],
    ),
    (
        "Ayu",
        &[
            ("ayu-dark", "Dark"),
            ("ayu-mirage", "Mirage"),
            ("ayu-light", "Light"),
        ],
    ),
    (
        "Nightfox",
        &[
            ("nightfox", "Nightfox"),
            ("dayfox", "Dayfox"),
            ("dawnfox", "Dawnfox"),
            ("duskfox", "Duskfox"),
            ("nordfox", "Nordfox"),
            ("terafox", "Terafox"),
            ("carbonfox", "Carbonfox"),
        ],
    ),
    (
        "IBM Carbon",
        &[
            ("carburetor", "Carburetor"),
            ("carburetor-cool", "Cool"),
            ("carburetor-warm", "Warm"),
        ],
    ),
    (
        "Oxocarbon",
        &[("oxocarbon-dark", "Dark"), ("oxocarbon-light", "Light")],
    ),
    (
        "Material",
        &[
            ("material", "Material"),
            ("material-darker", "Darker"),
            ("material-palenight", "Palenight"),
        ],
    ),
];

const ALIASES: &[(&str, &str)] = &[
    ("tokyo-night", "tokyo-night-dark"),
    ("kanagawa-wave", "kanagawa"),
    ("onelight", "one-light"),
    ("atom-one-dark", "one-dark"),
];

// Supplemental swatches from Kanagawa, Nightfox, Nordic, Dracula (Alucard),
// monokai-pro.nvim and Sublime Monokai Extended. Dracula Soft uses a muted
// variation of the Dracula Classic accent colors.
const SUPPLEMENTAL: &[(&str, &str)] = &[
    (
        "nordic",
        "191d24 242933 2e3440 434c5e 60728a bbc3d4 eceff4 5e81ac 88c0d0 8fbcbb bf616a d08770 ebcb8b a3be8c b48ead",
    ),
    (
        "dracula-soft",
        "232430 2d2f3e 44475a 6272a4 bfc0cb eae8e1 dc7c7d d9a377 d8dd9d 8bcb9a 93cad8 b39cdb d993bb",
    ),
    (
        "alucard",
        "fffbeb cfcfde e2deca bcbab3 6c664b 1f1f1f 353747 cb3a2a a34d14 846e15 14710a 036a96 644ac9 a3144d",
    ),
    (
        "kanagawa-dragon",
        "0d0c0c 181616 282727 393836 625e5a c5c9c5 87a987 a292a3 b6927b 8ba4b0 8992a7 c4746e 8ea4a2 c4b28a",
    ),
    (
        "kanagawa-lotus",
        "d5cea3 e5ddb0 f2ecbc e7dba0 a09cac 624c83 4d699b 6f894e b35b79 cc6d00 77713f c84053 597b75 6693bf",
    ),
    (
        "monokai-pro",
        "19181a 221f22 2d2a2e 403e41 727072 c1c0c0 fcfcfa ff6188 fc9867 ffd866 a9dc76 78dce8 ab9df2",
    ),
    (
        "monokai-extended",
        "1c1c1c 222222 333333 444444 75715e f8f8f2 f92672 fd971f e6db74 a6e22e 66d9ef be84ff",
    ),
    (
        "dawnfox",
        "4c4769 575279 9893a5 bdbfc9 ebe5df faf4ed b4637a 618774 ea9d34 286983 907aa9 56949f d7827e d685af",
    ),
    (
        "duskfox",
        "191726 232136 2d2a45 373354 817c9c e0def4 eb6f92 a3be8c f6c177 569fba c4a7e7 9ccfd8 ea9a97 eb98c3",
    ),
    (
        "carbonfox",
        "161616 282828 525253 dfdfe0 f2f4f8 ee5396 25be6a 08bdba 78a9ff be95ff 33b1ff 3ddbd9 ff7eb6",
    ),
];

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Style {
    pub palette: String,
    pub strength: u8,
}

impl Default for Style {
    fn default() -> Self {
        Self {
            palette: VANILLA.into(),
            strength: 65,
        }
    }
}

impl Style {
    pub fn parse(palette: &str, strength: &str) -> io::Result<Self> {
        if !valid_id(palette) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid Lutgen palette name",
            ));
        }
        let strength = strength
            .parse()
            .ok()
            .filter(|strength| *strength <= 100)
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "strength must be 0–100"))?;
        Ok(Self {
            palette: palette.into(),
            strength,
        })
    }

    pub fn active(&self) -> bool {
        self.palette != VANILLA && self.strength > 0
    }
}

fn valid_id(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 100
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

fn state_path() -> PathBuf {
    crate::state_dir().join("wallpaper-styles.json")
}

fn read_styles(path: &Path) -> io::Result<BTreeMap<PathBuf, Style>> {
    match fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(io::Error::from),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(BTreeMap::new()),
        Err(error) => Err(error),
    }
}

pub fn saved(path: &Path) -> io::Result<Style> {
    Ok(read_styles(&state_path())?.remove(path).unwrap_or_default())
}

// Commits hold the wallpaper apply lock across the read and atomic replacement.
pub fn remember(path: &Path, style: &Style) -> io::Result<()> {
    let state = state_path();
    let mut styles = read_styles(&state)?;
    if style.palette == VANILLA {
        styles.remove(path);
    } else {
        styles.insert(path.into(), style.clone());
    }
    let bytes = serde_json::to_vec_pretty(&styles)?;
    crate::state_file::atomic_write(&state, &bytes)
}

#[derive(Serialize)]
pub struct Family {
    name: &'static str,
    variants: Vec<&'static str>,
    labels: BTreeMap<&'static str, &'static str>,
}

pub fn catalog() -> Vec<Family> {
    FAMILIES
        .iter()
        .map(|&(name, variants)| Family {
            name,
            variants: variants.iter().map(|&(id, _)| id).collect(),
            labels: variants.iter().copied().collect(),
        })
        .collect()
}

pub fn popular_styles() -> impl Iterator<Item = Style> {
    FAMILIES
        .iter()
        .flat_map(|(_, variants)| variants.iter())
        .filter(|(id, _)| *id != VANILLA)
        .map(|&(id, _)| Style {
            palette: id.into(),
            ..Style::default()
        })
}

pub fn swatches(palette: &str) -> io::Result<Vec<String>> {
    if !valid_id(palette) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid Lutgen palette name",
        ));
    }
    let cache = crate::cache_dir()
        .join("wallpaper-luts-v2")
        .join(format!("{palette}.json"));
    if let Some(colors) = crate::read_json::<Vec<String>>(&cache)
        && colors.len() >= 2
        && colors.iter().all(|color| hex_to_rgb(color).is_some())
    {
        return Ok(colors);
    }
    let colors = load_swatches(palette)?;
    let _ = crate::state_file::atomic_write(&cache, &serde_json::to_vec(&colors)?);
    Ok(colors)
}

fn load_swatches(palette: &str) -> io::Result<Vec<String>> {
    if let Some((_, colors)) = SUPPLEMENTAL.iter().find(|(name, _)| *name == palette) {
        return Ok(colors
            .split_ascii_whitespace()
            .map(|hex| format!("#{hex}"))
            .collect());
    }
    let builtin = ALIASES
        .iter()
        .find(|(name, _)| *name == palette)
        .map_or(palette, |(_, builtin)| builtin);
    let output = Command::new("lutgen").args(["palette", builtin]).output()?;
    let colors: Vec<String> = String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(str::trim)
        .filter(|hex| hex_to_rgb(hex).is_some())
        .map(str::to_owned)
        .collect();
    if !output.status.success() || colors.len() < 2 {
        return Err(io::Error::other(format!(
            "Lutgen palette '{palette}' is unavailable"
        )));
    }
    Ok(colors)
}

/// COLORSCHEME_MODE is optional. A missing style uses the wallpaper preference.
pub fn parse_options(args: &[OsString]) -> io::Result<(Option<&str>, Option<Style>)> {
    let (mode, rest) = match args {
        [first, rest @ ..] if first != "--style" => {
            let value = first
                .to_str()
                .filter(|mode| matches!(*mode, "auto" | "light" | "dark"))
                .ok_or_else(|| {
                    io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "mode must be auto, light or dark",
                    )
                })?;
            (Some(value), rest)
        }
        _ => (None, args),
    };
    match rest {
        [] => Ok((mode, None)),
        [flag, palette, strength] if flag == "--style" => {
            let style = Style::parse(
                palette.to_str().unwrap_or_default(),
                strength.to_str().unwrap_or_default(),
            )?;
            Ok((mode, Some(style)))
        }
        _ => Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "expected --style PALETTE STRENGTH",
        )),
    }
}

fn lut_path(palette: &str) -> io::Result<PathBuf> {
    if !valid_id(palette) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid Lutgen palette name",
        ));
    }
    let directory = crate::cache_dir().join("wallpaper-luts-v2");
    let path = directory.join(format!("{palette}.png"));
    if path.is_file() {
        return Ok(path);
    }
    let colors = swatches(palette)?;
    fs::create_dir_all(&directory)?;
    let lut = tempfile::Builder::new()
        .suffix(".png")
        .tempfile_in(&directory)?;
    let generated = Command::new("lutgen")
        .args(["generate", "-l", "6", "-P", "-o"])
        .arg(lut.path())
        .arg("--")
        .args(colors)
        .output()?;
    if !generated.status.success() || lut.as_file().metadata()?.len() == 0 {
        return Err(io::Error::other(format!(
            "could not generate the Lutgen table: {}",
            String::from_utf8_lossy(&generated.stderr).trim()
        )));
    }
    lut.persist(&path)?;
    Ok(path)
}

fn rendered_path(input: &Path, revision: Revision, style: &Style, preview: bool) -> PathBuf {
    let mut key = DefaultHasher::new();
    (
        "grade-v3",
        input,
        revision,
        &style.palette,
        style.strength,
        preview,
    )
        .hash(&mut key);
    let ext = if preview {
        "jpg"
    } else if is_video(input) {
        "mp4"
    } else if input
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("gif"))
    {
        "gif"
    } else {
        "png"
    };
    let directory = if preview {
        preview_dir(input)
    } else {
        crate::cache_dir()
            .join("wallpaper-grades")
            .join(super::wallpaper_hash(input))
    };
    directory.join(format!("{:016x}.{ext}", key.finish()))
}

fn preview_dir(input: &Path) -> PathBuf {
    crate::cache_dir()
        .join("wallpaper-previews")
        .join(super::wallpaper_hash(input))
}

fn preview_stamp(input: &Path) -> PathBuf {
    preview_dir(input).join("prepared-v3")
}

/// Remove only caches with a recorded owner that is gone. Legacy
/// flat grade files carry an opaque hash and have no owner to check.
pub fn cleanup_missing_renders() -> io::Result<()> {
    let active = super::applied_wallpaper_paths();
    let cache = crate::cache_dir();
    for directory in ["wallpaper-grades", "wallpaper-previews"] {
        prune_render_cache(&cache.join(directory), &active)?;
    }
    Ok(())
}

const LEGACY_RETENTION: std::time::Duration = std::time::Duration::from_secs(7 * 24 * 60 * 60);

/// Give previews of live thumbnails an owner, then retire legacy cache
/// artifacts whose source can't be recovered. Full-size renders used
/// by the current desktop are protected even in the flat legacy cache.
pub fn reconcile_switcher_renders<'a>(
    thumbs: &Path,
    live_sources: impl Iterator<Item = &'a Path>,
) -> io::Result<()> {
    let cache = crate::cache_dir();
    let previews = cache.join("wallpaper-previews");
    let grades = cache.join("wallpaper-grades");
    let active = super::applied_wallpaper_paths();
    for source in live_sources {
        let thumbnail =
            std::path::absolute(thumbs.join(format!("{}.jpg", super::wallpaper_hash(source))))?;
        let directory = previews.join(super::wallpaper_hash(&thumbnail));
        if fs::symlink_metadata(&thumbnail).is_ok_and(|metadata| metadata.is_file())
            && fs::symlink_metadata(&directory).is_ok_and(|metadata| metadata.is_dir())
            && !directory.join("source").exists()
        {
            record_render_owner(&directory, &thumbnail)?;
        }
    }
    prune_render_cache(&previews, &active)?;
    prune_render_cache(&grades, &active)?;
    expire_legacy_renders(&previews, &active, true)?;
    expire_legacy_renders(&grades, &active, false)
}

fn looks_like_render_key(value: &str) -> bool {
    value.len() == 16 && value.bytes().all(|byte| byte.is_ascii_hexdigit())
}

fn expire_legacy_renders(cache: &Path, active: &[PathBuf], previews: bool) -> io::Result<()> {
    let entries = match fs::read_dir(cache) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if active.iter().any(|current| current.starts_with(&path)) {
            continue;
        }
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        // Only expire the layouts this renderer created. A preview
        // directory with an owner is handled by prune_render_cache.
        let legacy = if previews {
            metadata.is_dir()
                && looks_like_render_key(name)
                && path
                    .join("source")
                    .symlink_metadata()
                    .is_err_and(|error| error.kind() == io::ErrorKind::NotFound)
        } else {
            metadata.is_file()
                && name.rsplit_once('.').is_some_and(|(hash, extension)| {
                    looks_like_render_key(hash) && matches!(extension, "png" | "gif" | "mp4")
                })
        };
        if !legacy
            || !metadata
                .modified()
                .ok()
                .and_then(|time| time.elapsed().ok())
                .is_some_and(|age| age >= LEGACY_RETENTION)
        {
            continue;
        }
        let result = if previews {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
        if let Err(error) = result
            && error.kind() != io::ErrorKind::NotFound
        {
            return Err(error);
        }
    }
    Ok(())
}

fn prune_render_cache(cache: &Path, active: &[PathBuf]) -> io::Result<()> {
    use std::os::unix::ffi::OsStringExt;
    let entries = match fs::read_dir(cache) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    for entry in entries.flatten() {
        if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            continue;
        }
        let dir = entry.path();
        let Ok(owner) = fs::read(dir.join("source")) else {
            continue;
        };
        let owner = PathBuf::from(std::ffi::OsString::from_vec(owner));
        if !owner.is_absolute()
            || entry.file_name() != super::wallpaper_hash(&owner).as_str()
            || active
                .iter()
                .any(|path| path.starts_with(&dir) || path == &owner)
            || !fs::symlink_metadata(&owner)
                .is_err_and(|error| error.kind() == io::ErrorKind::NotFound)
        {
            continue;
        }
        match fs::remove_dir_all(dir) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
    }
    Ok(())
}

pub fn previews_ready(input: &Path) -> bool {
    Revision::read(input).is_ok_and(|revision| {
        preview_stamp(input)
            .metadata()
            .is_ok_and(|meta| !revision.newer_than(&meta))
    })
}

pub fn discard_previews(input: &Path) {
    let _ = fs::remove_dir_all(preview_dir(input));
}

pub fn warm_previews(input: &Path) -> io::Result<()> {
    if previews_ready(input) {
        return Ok(());
    }
    let revision = Revision::read(input)?;
    for style in popular_styles() {
        preview(input, &style)?;
    }
    if Revision::read(input)? != revision {
        return Err(io::Error::other("thumbnail changed while preparing themes"));
    }
    crate::state_file::atomic_write(&preview_stamp(input), b"ready")
}

pub fn preview(input: &Path, style: &Style) -> io::Result<PathBuf> {
    render_image(input, style, false, true)
}

pub fn render(input: &Path, style: &Style, cache_only: bool) -> io::Result<PathBuf> {
    render_image(input, style, cache_only, false)
}

fn render_image(
    input: &Path,
    style: &Style,
    cache_only: bool,
    preview: bool,
) -> io::Result<PathBuf> {
    if !style.active() {
        return Ok(input.into());
    }
    let absolute_input = std::path::absolute(input)?;
    let input = absolute_input.as_path();
    let revision = Revision::read(input)?;
    let output = rendered_path(input, revision, style, preview);
    if output.is_file() {
        return Ok(output);
    }
    // Adopt legacy grades lazily. Preserve their old path in case an
    // already-running desktop renderer still has it open.
    if !preview {
        let legacy = crate::cache_dir()
            .join("wallpaper-grades")
            .join(output.file_name().unwrap());
        if legacy.is_file() {
            let directory = output.parent().unwrap();
            record_render_owner(directory, input)?;
            if !output.is_file() && fs::hard_link(&legacy, &output).is_err() {
                return Ok(legacy);
            }
            return Ok(output);
        }
    }
    if cache_only {
        return Ok(input.into());
    }

    let lut = lut_path(&style.palette)?;
    let ext = output.extension().and_then(|ext| ext.to_str()).unwrap();
    let directory = output.parent().unwrap();
    record_render_owner(directory, input)?;
    let rendered = tempfile::Builder::new()
        .suffix(&format!(".{ext}"))
        .tempfile_in(directory)?;
    let opacity = f64::from(style.strength) / 100.0;
    // Keep Hald lookup packed RGB. FFmpeg's planar GBR path can rotate the
    // channels even with an identity Hald table. Only the blend uses planar RGB.
    let mut filter = format!(
        "[0:v]format=rgb24,split[original][input];[1:v]format=rgb24[table];\
         [input][table]haldclut=clut=first,format=rgb24,format=gbrp[graded];\
         [original]format=gbrp[base];[graded][base]blend=all_opacity={opacity}"
    );
    if ext == "gif" {
        filter.push_str(",split[g0][g1];[g0]palettegen[palette];[g1][palette]paletteuse");
    }
    let mut ffmpeg = Command::new("ffmpeg");
    ffmpeg
        .args([
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-filter_complex_threads",
            "2",
            "-i",
        ])
        .arg(input)
        .arg("-i")
        .arg(&lut)
        .args(["-filter_complex", &filter, "-an"]);
    match ext {
        "mp4" => {
            ffmpeg.args([
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p",
                "-threads", "4",
            ]);
        }
        "gif" => {
            ffmpeg.args(["-loop", "0"]);
        }
        "jpg" => {
            ffmpeg.args([
                "-frames:v",
                "1",
                "-q:v",
                "4",
                "-threads",
                "1",
                "-update",
                "1",
            ]);
        }
        _ => {
            ffmpeg.args(["-frames:v", "1", "-compression_level", "2", "-update", "1"]);
        }
    }
    let result = ffmpeg.arg(rendered.path()).output()?;
    if !result.status.success() || rendered.as_file().metadata()?.len() == 0 {
        return Err(io::Error::other(format!(
            "could not grade the wallpaper: {}",
            String::from_utf8_lossy(&result.stderr).trim()
        )));
    }
    if Revision::read(input)? != revision {
        return Err(io::Error::other("wallpaper changed while rendering"));
    }
    rendered.persist(&output)?;
    Ok(output)
}

fn record_render_owner(directory: &Path, input: &Path) -> io::Result<()> {
    use std::os::unix::ffi::OsStrExt;
    fs::create_dir_all(directory)?;
    crate::state_file::atomic_write(&directory.join("source"), input.as_os_str().as_bytes())
}

type Rgb = [f64; 3];

fn rgb(hex: &str) -> Option<Rgb> {
    let (r, g, b) = hex_to_rgb(hex)?;
    Some([r, g, b].map(|channel| f64::from(channel) / 255.0))
}

fn linear(channel: f64) -> f64 {
    if channel <= 0.04045 {
        channel / 12.92
    } else {
        ((channel + 0.055) / 1.055).powf(2.4)
    }
}

// OKLab keeps nearest-color comparisons perceptually meaningful.
fn oklab(color: Rgb) -> Rgb {
    let [r, g, b] = color.map(linear);
    let l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b).cbrt();
    let m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b).cbrt();
    let s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b).cbrt();
    [
        0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
        1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
        0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
    ]
}

fn mix(base: Rgb, target: Rgb, amount: f64) -> Rgb {
    std::array::from_fn(|i| base[i] + (target[i] - base[i]) * amount)
}

fn hex(rgb: Rgb) -> String {
    let [r, g, b] = rgb.map(|channel| (channel * 255.0).round() as u8);
    format!("#{r:02x}{g:02x}{b:02x}")
}

fn luminance(color: Rgb) -> f64 {
    let [r, g, b] = color.map(linear);
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

fn contrast(first: Rgb, second: Rgb) -> f64 {
    let first = luminance(first) + 0.05;
    let second = luminance(second) + 0.05;
    first.max(second) / first.min(second)
}

fn readable(color: Rgb, surfaces: &[Rgb], light: bool, minimum: f64) -> Rgb {
    let target = if light { [0.0; 3] } else { [1.0; 3] };
    for step in 0..=40 {
        let candidate = mix(color, target, f64::from(step) / 40.0);
        // Check the actual rounded sRGB color that will be written.
        let rounded = candidate.map(|channel| (channel * 255.0).round() / 255.0);
        if surfaces
            .iter()
            .all(|&background| contrast(rounded, background) >= minimum)
        {
            return rounded;
        }
    }
    target
}

pub fn blend(palette: &mut HashMap<String, String>, style: &Style) -> io::Result<()> {
    if !style.active() {
        return Ok(());
    }
    let swatches: Vec<_> = swatches(&style.palette)?
        .iter()
        .filter_map(|hex| rgb(hex))
        .map(oklab)
        .collect();
    blend_roles(palette, &swatches, f64::from(style.strength) / 100.0);
    Ok(())
}

fn oklab_to_rgb([l, a, b]: Rgb) -> Rgb {
    let lms_l = (l + 0.3963377774 * a + 0.2158037573 * b).powi(3);
    let lms_m = (l - 0.1055613458 * a - 0.0638541728 * b).powi(3);
    let lms_s = (l - 0.0894841775 * a - 1.2914855480 * b).powi(3);
    [
        4.0767416621 * lms_l - 3.3077115913 * lms_m + 0.2309699292 * lms_s,
        -1.2684380046 * lms_l + 2.6097574011 * lms_m - 0.3413193965 * lms_s,
        -0.0041960863 * lms_l - 0.7034186147 * lms_m + 1.7076147010 * lms_s,
    ]
    .map(|channel| {
        if channel <= 0.0031308 {
            channel * 12.92
        } else {
            1.055 * channel.powf(1.0 / 2.4) - 0.055
        }
    })
}

fn in_gamut([l, a, b]: Rgb) -> Rgb {
    for step in (0..=20).rev() {
        let scale = f64::from(step) / 20.0;
        let rgb = oklab_to_rgb([l.clamp(0.0, 1.0), a * scale, b * scale]);
        if rgb.iter().all(|v| (0.0..=1.0).contains(v)) {
            return rgb;
        }
    }
    oklab_to_rgb([l.clamp(0.0, 1.0), 0.0, 0.0])
}

fn blend_roles(palette: &mut HashMap<String, String>, swatches: &[Rgb], strength: f64) {
    let surface = palette
        .get("surface")
        .and_then(|hex| rgb(hex))
        .unwrap_or([0.08; 3]);
    let light = luminance(surface) > 0.4;
    let base_surface = oklab(surface);
    let chroma = |sample: Rgb| sample[1].hypot(sample[2]);
    let simple_distance = |a: Rgb, b: Rgb| {
        (a[0] - b[0]).powi(2) + 2.0 * ((a[1] - b[1]).powi(2) + (a[2] - b[2]).powi(2))
    };
    let rank_surface =
        |sample: Rgb| (sample[0] - base_surface[0]).powi(2) + 2.0 * chroma(sample).powi(2);
    let anchor = swatches
        .iter()
        .copied()
        .min_by(|&a, &b| rank_surface(a).total_cmp(&rank_surface(b)))
        .unwrap_or(base_surface);
    let surface_shift: Rgb = std::array::from_fn(|i| {
        (anchor[i] - base_surface[i]) * strength * if i == 0 { 0.40 } else { 0.74 }
    });
    for (role, value) in palette.iter_mut() {
        let Some(rgb) = rgb(value) else { continue };
        let base = oklab(rgb);
        if (role.starts_with("surface") && role != "surface_tint") || role == "background" {
            *value = hex(in_gamut(std::array::from_fn(|i| {
                base[i] + surface_shift[i]
            })));
        } else if !role.contains("error") {
            let distinct = matches!(
                role.as_str(),
                "primary" | "secondary" | "tertiary" | "source_color"
            );
            let distance = |sample: Rgb| {
                if distinct {
                    // Compare hue/chroma at the same tone, without mapping accents to gray.
                    let hue_delta = (base[1] * sample[2] - base[2] * sample[1])
                        .atan2(base[1] * sample[1] + base[2] * sample[2])
                        .abs();
                    0.12 * (base[0] - sample[0]).powi(2)
                        + 0.028 * hue_delta.powi(2)
                        + 0.6 * (chroma(base) - chroma(sample)).powi(2)
                        + if chroma(sample) < 0.055 { 0.18 } else { 0.0 }
                } else {
                    simple_distance(base, sample)
                }
            };
            let target = swatches
                .iter()
                .copied()
                .min_by(|&a, &b| distance(a).total_cmp(&distance(b)))
                .unwrap_or(base);
            let mut merged = mix(base, target, strength * if distinct { 0.68 } else { 0.36 });
            merged[0] = base[0] + (target[0] - base[0]) * strength * 0.18;
            *value = hex(in_gamut(merged));
        }
    }

    let surfaces: Vec<_> = ["surface", "surface_container", "surface_variant"]
        .iter()
        .filter_map(|role| palette.get(*role).and_then(|value| rgb(value)))
        .collect();
    for (role, minimum) in [
        ("on_surface", 4.5),
        ("on_surface_variant", 4.5),
        ("on_background", 4.5),
        ("primary", 4.5),
        ("secondary", 4.5),
        ("tertiary", 4.5),
        ("error", 4.5),
        ("outline", 3.0),
    ] {
        if let Some(value) = palette.get_mut(role)
            && let Some(base) = rgb(value)
        {
            *value = hex(readable(base, &surfaces, light, minimum));
        }
    }

    // Material role pairs may also be consumed directly by desktop templates.
    let pairs: Vec<_> = palette
        .keys()
        .filter_map(|role| {
            let background = palette
                .get(role.strip_prefix("on_")?)
                .and_then(|color| rgb(color))?;
            (!matches!(
                role.as_str(),
                "on_surface" | "on_surface_variant" | "on_background"
            ))
            .then_some((role.clone(), background))
        })
        .collect();
    for (role, background) in pairs {
        if let Some(value) = palette.get_mut(&role)
            && let Some(base) = rgb(value)
        {
            let darker = contrast([0.0; 3], background) >= contrast([1.0; 3], background);
            *value = hex(readable(base, &[background], darker, 4.5));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blending_keeps_auto_tone_and_readable_foregrounds() {
        let swatches = ["#d4d9ff", "#30305a", "#f77a0d", "#f4f1eb"].map(|hex| {
            let color = rgb(hex).unwrap();
            oklab(color)
        });
        for (surface, text) in [("#171818", "#ededed"), ("#f9f8ef", "#242321")] {
            let mut palette = HashMap::from([
                ("surface".into(), surface.into()),
                ("surface_container".into(), surface.into()),
                ("surface_variant".into(), surface.into()),
                ("primary".into(), "#cc9900".into()),
                ("on_surface".into(), text.into()),
                ("source_color".into(), "#5f6b80".into()),
            ]);
            blend_roles(&mut palette, &swatches, 1.0);
            let surface_before = rgb(surface).unwrap();
            let surface_after = rgb(&palette["surface"]).unwrap();
            assert_eq!(
                luminance(surface_after) > 0.4,
                luminance(surface_before) > 0.4
            );
            for role in ["primary", "on_surface"] {
                assert!(contrast(rgb(&palette[role]).unwrap(), surface_after) >= 4.5);
            }
            assert_ne!(palette["source_color"], "#5f6b80");
        }
    }

    #[test]
    fn only_valid_names_and_strengths_are_accepted() {
        assert!(Style::parse("catppuccin-mocha", "100").unwrap().active());
        assert!(!Style::parse("catppuccin-mocha", "0").unwrap().active());
        assert!(!Style::parse("vanilla", "65").unwrap().active());
        assert!(Style::parse("../theme", "65").is_err());
        assert!(Style::parse("nord", "101").is_err());
        assert!(SUPPLEMENTAL.iter().all(|(_, colors)| {
            colors
                .split_whitespace()
                .all(|hex| hex_to_rgb(hex).is_some())
        }));
    }
    #[test]
    fn deleted_sources_clear_owned_renders_and_preserve_active_or_legacy_files() -> io::Result<()> {
        let temp = tempfile::tempdir()?;
        let cache = temp.path().join("grades");
        fs::create_dir(&cache)?;
        let legacy = cache.join("0123456789abcdef.png");
        fs::write(&legacy, b"legacy")?;
        let make = |name: &str| -> io::Result<(PathBuf, PathBuf)> {
            let source = temp.path().join(name);
            fs::write(&source, b"wallpaper")?;
            let dir = cache.join(super::super::wallpaper_hash(&source));
            record_render_owner(&dir, &source)?;
            let render = dir.join("grade.png");
            fs::write(&render, b"grade")?;
            Ok((source, render))
        };
        let (gone, old_render) = make("gone.jpg")?;
        let (active, active_render) = make("active.jpg")?;
        let (_, kept_render) = make("keep.jpg")?;
        fs::remove_file(gone)?;
        fs::remove_file(active)?;
        prune_render_cache(&cache, std::slice::from_ref(&active_render))?;
        assert!(!old_render.exists());
        assert!(active_render.exists() && kept_render.exists() && legacy.exists());
        prune_render_cache(&cache, &[])?;
        assert!(!active_render.exists());
        assert!(kept_render.exists() && legacy.exists());
        Ok(())
    }
    #[test]
    fn expires_old_unowned_caches_but_keeps_current_and_unrelated_files() -> io::Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path();
        let set_old = |path: &Path| {
            fs::File::open(path)?.set_modified(std::time::SystemTime::now() - LEGACY_RETENTION)
        };
        let inactive = root.join("0123456789abcdef.png");
        let active = root.join("1123456789abcdef.png");
        let recent = root.join("2123456789abcdef.png");
        let unrelated = root.join("notes.png");
        for path in [&inactive, &active, &recent, &unrelated] {
            fs::write(path, b"render")?;
        }
        for path in [&inactive, &active, &unrelated] {
            set_old(path)?;
        }
        expire_legacy_renders(root, std::slice::from_ref(&active), false)?;
        assert!(!inactive.exists());
        assert!(active.exists() && recent.exists() && unrelated.exists());

        let orphan = root.join("3123456789abcdef");
        let owned = root.join("4123456789abcdef");
        for directory in [&orphan, &owned] {
            fs::create_dir(directory)?;
            fs::write(directory.join("preview.jpg"), b"render")?;
        }
        fs::write(owned.join("source"), b"recorded owner")?;
        for directory in [&orphan, &owned] {
            set_old(directory)?;
        }
        expire_legacy_renders(root, &[], true)?;
        assert!(!orphan.exists());
        assert!(owned.exists());
        Ok(())
    }
}
