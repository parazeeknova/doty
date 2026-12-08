use std::collections::{BTreeMap, BTreeSet, HashMap};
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
const FAMILIES: &[(&str, &[&str])] = &[
    ("Vanilla", &["vanilla"]),
    ("Catppuccin", &["catppuccin-"]),
    ("Gruvbox", &["gruvbox-"]),
    ("Nord & Polar", &["nord", "nord-light", "nordic"]),
    ("Tokyo Night", &["tokyo-night", "tokyo-night-"]),
    ("Rosé Pine", &["rose-pine", "rose-pine-"]),
    ("Dracula & Blood", &["dracula", "dracula-soft", "alucard"]),
    ("Everforest", &["everforest-"]),
    ("Kanagawa", &["kanagawa-"]),
    ("Solarized & Selenized", &["solarized-", "selenized-"]),
    (
        "One Dark / Light",
        &["onedark", "onelight", "atom-one-dark", "one-"],
    ),
    ("Monokai", &["monokai", "monokai-"]),
    ("Ayu", &["ayu", "ayu-"]),
    (
        "Nightfox / Carbonfox",
        &[
            "nightfox",
            "dayfox",
            "dawnfox",
            "duskfox",
            "nordfox",
            "terafox",
            "carbonfox",
        ],
    ),
    ("IBM Carbon", &["carburetor", "carburetor-"]),
    (
        "Oxocarbon & Material",
        &["oxocarbon-", "material", "material-"],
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
    name: String,
    variants: Vec<String>,
}

pub fn catalog() -> io::Result<Vec<Family>> {
    let output = Command::new("lutgen").args(["palette", "names"]).output()?;
    if !output.status.success() {
        return Err(io::Error::other("lutgen could not list its palettes"));
    }
    let mut names: BTreeSet<String> = String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(str::trim)
        .filter(|name| valid_id(name))
        .map(str::to_owned)
        .collect();
    names.insert(VANILLA.into());
    for &(name, _) in SUPPLEMENTAL {
        names.insert(name.into());
    }
    for &(name, builtin) in ALIASES {
        if names.remove(builtin) {
            names.insert(name.into());
        }
    }
    names.remove("kanagawa");
    let mut families = Vec::new();
    for &(name, patterns) in FAMILIES {
        let variants: Vec<_> = names
            .extract_if(.., |id| {
                patterns.iter().any(|pattern| {
                    if pattern.ends_with('-') {
                        id.starts_with(pattern)
                    } else {
                        id == pattern
                    }
                })
            })
            .collect();
        if !variants.is_empty() {
            families.push(Family {
                name: name.into(),
                variants,
            });
        }
    }
    // Give everything else an alphabetical ring position.
    let mut other: BTreeMap<char, Vec<String>> = BTreeMap::new();
    for name in names {
        other
            .entry(name.as_bytes()[0].to_ascii_uppercase() as char)
            .or_default()
            .push(name);
    }
    families.extend(other.into_iter().map(|(letter, variants)| Family {
        name: format!("More · {letter}"),
        variants,
    }));
    Ok(families)
}

pub fn swatches(palette: &str) -> io::Result<Vec<String>> {
    if !valid_id(palette) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid Lutgen palette name",
        ));
    }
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

fn rendered_path(input: &Path, style: &Style) -> io::Result<PathBuf> {
    let mut key = DefaultHasher::new();
    (
        "grade-v1",
        input,
        Revision::read(input)?,
        &style.palette,
        style.strength,
    )
        .hash(&mut key);
    let ext = if is_video(input) {
        "mp4"
    } else if input
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("gif"))
    {
        "gif"
    } else {
        "png"
    };
    Ok(crate::cache_dir()
        .join("wallpaper-grades")
        .join(format!("{:016x}.{ext}", key.finish())))
}

pub fn render(input: &Path, style: &Style, cache_only: bool) -> io::Result<PathBuf> {
    if !style.active() {
        return Ok(input.into());
    }
    let output = rendered_path(input, style)?;
    if output.is_file() {
        return Ok(output);
    }
    if cache_only {
        return Ok(input.into());
    }

    let colors = swatches(&style.palette)?;
    let lut = tempfile::Builder::new().suffix(".png").tempfile()?;
    let generated = Command::new("lutgen")
        .args(["generate", "-l", "6", "-o"])
        .arg(lut.path())
        .arg("--")
        .args(colors)
        .output()?;
    if !generated.status.success() {
        return Err(io::Error::other(format!(
            "could not generate the Lutgen table: {}",
            String::from_utf8_lossy(&generated.stderr).trim()
        )));
    }

    let ext = output.extension().and_then(|ext| ext.to_str()).unwrap();
    let directory = output.parent().unwrap();
    fs::create_dir_all(directory)?;
    let rendered = tempfile::Builder::new()
        .suffix(&format!(".{ext}"))
        .tempfile_in(directory)?;
    let opacity = f64::from(style.strength) / 100.0;
    let mut filter = format!(
        "[0:v]format=gbrp,split[original][input];[input][1:v]haldclut=clut=first[graded];[graded][original]blend=all_opacity={opacity}"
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
        .arg(lut.path())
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
        _ => {
            ffmpeg.args(["-frames:v", "1", "-update", "1"]);
        }
    }
    let result = ffmpeg.arg(rendered.path()).output()?;
    if !result.status.success() || rendered.as_file().metadata()?.len() == 0 {
        return Err(io::Error::other(format!(
            "could not grade the wallpaper: {}",
            String::from_utf8_lossy(&result.stderr).trim()
        )));
    }
    rendered.persist(&output)?;
    Ok(output)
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

pub fn blend(
    palette: &mut HashMap<String, String>,
    graded: Option<&HashMap<String, String>>,
    style: &Style,
) -> io::Result<()> {
    if !style.active() {
        return Ok(());
    }
    let swatches: Vec<_> = swatches(&style.palette)?
        .iter()
        .filter_map(|hex| rgb(hex))
        .map(|color| (color, oklab(color)))
        .collect();
    blend_roles(
        palette,
        graded,
        &swatches,
        f64::from(style.strength) / 100.0,
    );
    Ok(())
}

fn blend_roles(
    palette: &mut HashMap<String, String>,
    graded: Option<&HashMap<String, String>>,
    swatches: &[(Rgb, Rgb)],
    strength: f64,
) {
    let base_surface = palette
        .get("surface")
        .and_then(|hex| rgb(hex))
        .unwrap_or([0.08; 3]);
    let light = luminance(base_surface) > 0.4;
    let graded_role = |role: &str| {
        graded
            .and_then(|colors| colors.get(role))
            .and_then(|hex| rgb(hex))
    };
    let nearest = |base: Rgb, chroma_weight: f64| {
        let [l, a, b] = oklab(base);
        let distance = |sample: Rgb| {
            (l - sample[0]).powi(2)
                + chroma_weight * ((a - sample[1]).powi(2) + (b - sample[2]).powi(2))
        };
        swatches
            .iter()
            .min_by(|left, right| distance(left.1).total_cmp(&distance(right.1)))
            .map_or(base, |(rgb, _)| *rgb)
    };

    // Move the entire surface ramp together to preserve the wallpaper's
    // light/dark mode and visible differences between nested surfaces.
    let anchor = mix(
        mix(
            base_surface,
            graded_role("surface").unwrap_or(base_surface),
            0.35,
        ),
        nearest(base_surface, 0.7),
        0.48 * strength,
    );
    let offset: Rgb = std::array::from_fn(|i| anchor[i] - base_surface[i]);
    for (role, value) in palette.iter_mut() {
        if let Some(base) = rgb(value) {
            if role.starts_with("surface") && role != "surface_tint" || role == "background" {
                let shifted = std::array::from_fn(|i| (base[i] + offset[i]).clamp(0.0, 1.0));
                *value = hex(shifted);
            } else {
                let sample = graded_role(role);
                let photo = mix(base, sample.unwrap_or(base), 0.65);
                let weight = if sample.is_some() { 0.35 } else { 0.68 };
                *value = hex(mix(photo, nearest(photo, 2.5), weight * strength));
            }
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
            (color, oklab(color))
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
            blend_roles(&mut palette, None, &swatches, 1.0);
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
}
