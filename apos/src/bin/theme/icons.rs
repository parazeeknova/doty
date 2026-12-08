use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::Command;

const DEFAULT_ICON_SET: &str = "papercraft";

const ICON_ALIASES: &[(&str, &str)] = &[
    ("apos-webapp-chatgpt", "chatgpt"),
    ("apos-webapp-whatsapp", "whatsapp"),
    ("apos-webapp-x", "x"),
    ("apos-webapp-youtube-music", "youtube"),
    ("zen-twilight", "zen-browser"),
    ("zen", "zen-browser"),
    ("brave-origin-nightly", "brave-origin"),
    ("code-insiders", "vscode"),
    ("code", "vscode"),
    ("vesktop", "omarchy-discord"),
    ("opencode-desktop", "ai.opencode"),
    ("hermes", "hermes-desktop"),
    ("codex-desktop", "omarchy-agent-codex"),
    ("io.github.lgse.Strata", "folio"),
    ("org.pwmt.zathura", "org.gnome.Papers"),
    ("phototonic", "imv"),
    ("vlc", "mpv"),
];

const BUILTIN_SETS: &[&str] = &["papercraft", "arcade", "original"];

fn home_dir() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

fn state_home() -> PathBuf {
    std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home_dir().join(".local/state"))
}

fn data_home() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home_dir().join(".local/share"))
}

fn config_home() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home_dir().join(".config"))
}

pub fn current_dir() -> PathBuf {
    state_home().join("apos/current")
}

pub fn current_icons_dir() -> PathBuf {
    current_dir().join("icons")
}

pub fn icons_name_path() -> PathBuf {
    current_dir().join("icons.name")
}

pub fn validate_set_name(raw: &str) -> Option<String> {
    let normalized = raw.trim().to_ascii_lowercase().replace(' ', "-");
    if normalized.is_empty() {
        return None;
    }
    let mut chars = normalized.chars();
    let first = chars.next()?;
    if !(first.is_ascii_lowercase() || first.is_ascii_digit() || first == '_') {
        return None;
    }
    if chars
        .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_' | '+' | '-'))
    {
        Some(normalized)
    } else {
        None
    }
}

pub fn current_icon_set() -> String {
    let raw = fs::read_to_string(icons_name_path()).unwrap_or_default();
    validate_set_name(&raw).unwrap_or_else(|| DEFAULT_ICON_SET.to_string())
}

pub fn set_current_icon_set(repo: &Path, name: &str) -> Result<String, String> {
    let Some(set_name) = validate_set_name(name) else {
        return Err(format!("Invalid icon set name '{name}'"));
    };
    let exists = set_name == "original"
        || repo
            .join("modules/features/wm/theming/icons")
            .join(&set_name)
            .is_dir()
        || config_home().join("apos/icons").join(&set_name).is_dir()
        || config_home().join("omarchy/icons").join(&set_name).is_dir();
    if !exists {
        return Err(format!("Icon set '{set_name}' does not exist"));
    }
    let dir = current_dir();
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    apos::state_file::atomic_write(&icons_name_path(), format!("{set_name}\n").as_bytes())
        .map_err(|e| e.to_string())?;
    Ok(set_name)
}

pub fn list_icon_sets(repo: &Path) -> Vec<String> {
    let mut sets = std::collections::BTreeSet::new();
    for builtin in BUILTIN_SETS {
        sets.insert((*builtin).to_string());
    }
    for base in [
        repo.join("modules/features/wm/theming/icons"),
        config_home().join("apos/icons"),
        config_home().join("omarchy/icons"),
    ] {
        if let Ok(entries) = fs::read_dir(base) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.is_dir()
                    && let Some(name) = path.file_name().and_then(|n| n.to_str())
                    && validate_set_name(name).is_some()
                {
                    sets.insert(name.to_string());
                }
            }
        }
    }
    sets.into_iter().collect()
}

pub fn active_gtk_icon_theme(is_light: bool) -> &'static str {
    if current_icon_set() == "original" {
        if is_light {
            "Papirus-Light"
        } else {
            "Papirus-Dark"
        }
    } else if is_light {
        "Apos-Light"
    } else {
        "Apos-Dark"
    }
}

fn parse_hex(hex: &str) -> Option<(f64, f64, f64)> {
    let trimmed = hex.trim();
    let digits = trimmed.strip_prefix('#')?;
    if digits.len() != 6 && digits.len() != 8 {
        return None;
    }
    let r = u8::from_str_radix(&digits[0..2], 16).ok()? as f64 / 255.0;
    let g = u8::from_str_radix(&digits[2..4], 16).ok()? as f64 / 255.0;
    let b = u8::from_str_radix(&digits[4..6], 16).ok()? as f64 / 255.0;
    Some((r, g, b))
}

fn format_hex(r: f64, g: f64, b: f64) -> String {
    let clamp = |v: f64| -> u8 { (v.clamp(0.0, 1.0) * 255.0).round() as u8 };
    format!("#{:02x}{:02x}{:02x}", clamp(r), clamp(g), clamp(b))
}

fn rgb_to_hls(hex: &str) -> Option<(f64, f64, f64)> {
    let (r, g, b) = parse_hex(hex)?;
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let l = (max + min) / 2.0;
    if (max - min).abs() < 1e-9 {
        return Some((0.0, l, 0.0));
    }
    let d = max - min;
    let s = if l <= 0.5 {
        d / (max + min)
    } else {
        d / (2.0 - max - min)
    };
    let mut h = if (max - r).abs() < 1e-9 {
        (g - b) / d
    } else if (max - g).abs() < 1e-9 {
        2.0 + (b - r) / d
    } else {
        4.0 + (r - g) / d
    };
    h = (h / 6.0) * 360.0;
    if h < 0.0 {
        h += 360.0;
    }
    Some((h, l, s))
}

fn hue_to_rgb(p: f64, q: f64, mut t: f64) -> f64 {
    if t < 0.0 {
        t += 1.0;
    }
    if t > 1.0 {
        t -= 1.0;
    }
    if t < 1.0 / 6.0 {
        p + (q - p) * 6.0 * t
    } else if t < 0.5 {
        q
    } else if t < 2.0 / 3.0 {
        p + (q - p) * (2.0 / 3.0 - t) * 6.0
    } else {
        p
    }
}

fn hls_to_hex(h: f64, l: f64, s: f64) -> String {
    let mut h_norm = (h % 360.0) / 360.0;
    if h_norm < 0.0 {
        h_norm += 1.0;
    }
    if s <= 0.0 {
        return format_hex(l, l, l);
    }
    let q = if l < 0.5 {
        l * (1.0 + s)
    } else {
        l + s - l * s
    };
    let p = 2.0 * l - q;
    let r = hue_to_rgb(p, q, h_norm + 1.0 / 3.0);
    let g = hue_to_rgb(p, q, h_norm);
    let b = hue_to_rgb(p, q, h_norm - 1.0 / 3.0);
    format_hex(r, g, b)
}

fn dist(a: &str, b: &str) -> f64 {
    let Some((r1, g1, b1)) = parse_hex(a) else {
        return 0.0;
    };
    let Some((r2, g2, b2)) = parse_hex(b) else {
        return 0.0;
    };
    let dr = r1 - r2;
    let dg = g1 - g2;
    let db = b1 - b2;
    (dr * dr + dg * dg + db * db).sqrt()
}

fn hue_gap(a: &str, b: &str) -> f64 {
    let (Some((h1, _, _)), Some((h2, _, _))) = (rgb_to_hls(a), rgb_to_hls(b)) else {
        return 0.0;
    };
    let d = (h1 - h2).abs();
    if d > 180.0 { 360.0 - d } else { d }
}

fn mix(a: &str, b: &str, p: f64) -> String {
    let (Some((r1, g1, b1)), Some((r2, g2, b2))) = (parse_hex(a), parse_hex(b)) else {
        return a.to_string();
    };
    format_hex(
        r1 * (1.0 - p) + r2 * p,
        g1 * (1.0 - p) + g2 * p,
        b1 * (1.0 - p) + b2 * p,
    )
}

fn distinct(candidate: Option<&str>, from: &str, apart: f64, fallback: String) -> String {
    match candidate {
        Some(c) if parse_hex(c).is_some() && dist(c, from) > apart => c.to_string(),
        _ => fallback,
    }
}

pub fn derive_icon_roles(vars: &HashMap<String, String>) -> Option<HashMap<String, String>> {
    let bg = vars.get("bg")?;
    let fg = vars.get("fg")?;
    let accent = vars.get("accent")?;
    parse_hex(bg)?;
    parse_hex(fg)?;
    parse_hex(accent)?;

    let bg_dark = vars.get("bg_dark").map(String::as_str);
    let bg_light = vars.get("bg_light").map(String::as_str);
    let fg_light = vars.get("fg_light").map(String::as_str);
    let secondary = vars.get("secondary").map(String::as_str);
    let tertiary = vars.get("tertiary").map(String::as_str);
    let error = vars.get("error").map(String::as_str);
    let is_light = vars.get("is_light").is_some_and(|v| v == "true");

    let (paper, body, shadow, contrast) = if is_light {
        let paper = bg.clone();
        let body = distinct(bg_light, bg, 0.02, mix(bg, fg, 0.06));
        let shadow_base = distinct(bg_dark, bg, 0.02, mix(bg, fg, 0.10));
        let shadow = mix(&shadow_base, fg, 0.35);
        let contrast = fg.clone();
        (paper, body, shadow, contrast)
    } else {
        let paper = fg.clone();
        let body = bg.clone();
        let bg_l = rgb_to_hls(bg).map_or(0.1, |(_, l, _)| l);
        let shadow = match bg_dark.filter(|s| {
            parse_hex(s).is_some() && rgb_to_hls(s).is_some_and(|(_, l, _)| l < bg_l - 0.01)
        }) {
            Some(s) => s.to_string(),
            None => mix(bg, "#000000", 0.50),
        };
        let contrast = shadow.clone();
        (paper, body, shadow, contrast)
    };

    let edge = match fg_light {
        Some(c)
            if parse_hex(c).is_some()
                && dist(c, &body) > 0.08
                && dist(c, &paper) > 0.15
                && dist(c, fg) > 0.05 =>
        {
            c.to_string()
        }
        _ => mix(&body, fg, 0.25),
    };

    let ink = match fg_light {
        Some(c) if parse_hex(c).is_some() && dist(c, &paper) > 0.15 => c.to_string(),
        _ => mix(&paper, &body, 0.55),
    };

    let mut main = accent.clone();
    let (_, _, main_s) = rgb_to_hls(&main)?;
    if (main_s < 0.2 || dist(&main, &paper) <= 0.25)
        && let Some(sec) = secondary
        && parse_hex(sec).is_some()
        && rgb_to_hls(sec).is_some_and(|(_, _, s)| s >= 0.2)
    {
        main = sec.to_string();
    }
    let (main_h, main_l, main_sat) = rgb_to_hls(&main)?;
    let main_end = mix(&main, &paper, 0.30);

    let pick_mark = |candidates: &[Option<&str>], lo: f64, hi: f64| -> Option<String> {
        for cand in candidates.iter().flatten() {
            if let Some((h, _, s)) = rgb_to_hls(cand)
                && s >= 0.12
                && h >= lo
                && h <= hi
                && hue_gap(cand, &main) >= 25.0
            {
                return Some((*cand).to_string());
            }
        }
        None
    };

    let mark = pick_mark(&[tertiary, secondary], 245.0, 290.0)
        .or_else(|| pick_mark(&[tertiary, secondary], 30.0, 55.0))
        .or_else(|| {
            [tertiary, secondary, error]
                .into_iter()
                .flatten()
                .filter_map(|c| {
                    let (_, l, s) = rgb_to_hls(c)?;
                    if s >= 0.35 && hue_gap(c, &main) >= 40.0 && (0.30..=0.85).contains(&l) {
                        Some((c, s))
                    } else {
                        None
                    }
                })
                .max_by(|a, b| a.1.total_cmp(&b.1))
                .map(|(c, _)| c.to_string())
        })
        .unwrap_or_else(|| {
            if main_sat >= 0.2 {
                hls_to_hex(main_h + 40.0, main_l, main_sat)
            } else {
                mix(fg, &edge, 0.50)
            }
        });

    let drawn_from_accent = |hue: f64| -> String {
        let s = main_sat.max(0.55);
        let l = main_l.clamp(0.50, 0.65);
        hls_to_hex(hue, l, s)
    };

    let red = match error {
        Some(c) if rgb_to_hls(c).is_some_and(|(_, _, s)| s >= 0.2) => c.to_string(),
        _ => drawn_from_accent(355.0),
    };
    let orange = match tertiary {
        Some(c) if rgb_to_hls(c).is_some_and(|(_, _, s)| s >= 0.2) && hue_gap(c, &red) >= 15.0 => {
            c.to_string()
        }
        _ => drawn_from_accent(25.0),
    };

    let mut roles = HashMap::new();
    roles.insert("icon_main".into(), main);
    roles.insert("icon_main_end".into(), main_end);
    roles.insert("icon_mark".into(), mark);
    roles.insert("icon_paper".into(), paper);
    roles.insert("icon_body".into(), body);
    roles.insert("icon_edge".into(), edge);
    roles.insert("icon_ink".into(), ink);
    roles.insert("icon_shadow".into(), shadow);
    roles.insert("icon_contrast".into(), contrast);
    roles.insert("icon_red".into(), red);
    roles.insert("icon_orange".into(), orange);
    Some(roles)
}

fn render_svg_template(content: &str, roles: &HashMap<String, String>) -> String {
    let mut rendered = content.to_string();
    for (key, val) in roles {
        rendered = rendered.replace(&format!("{{{{ {key} }}}}"), val);
        rendered = rendered.replace(&format!("{{{{{key}}}}}"), val);
    }
    rendered
}

fn ensure_overlay_themes(icons_target: &Path) {
    let base = data_home().join("icons");
    for (theme_name, inherit) in [
        ("Apos-Dark", "Papirus-Dark,Papirus,hicolor"),
        ("Apos-Light", "Papirus-Light,Papirus,hicolor"),
    ] {
        let theme_dir = base.join(theme_name);
        let scalable_dir = theme_dir.join("scalable");
        let _ = fs::create_dir_all(&scalable_dir);

        let index_content = format!(
            "[Icon Theme]\nName={theme_name}\nComment=Apostrophe themed app icons\nInherits={inherit}\nDirectories=scalable/apps\n\n[scalable/apps]\nSize=128\nMinSize=16\nMaxSize=512\nType=Scalable\n"
        );
        let _ = apos::state_file::atomic_write(
            &theme_dir.join("index.theme"),
            index_content.as_bytes(),
        );

        let apps_link = scalable_dir.join("apps");
        if apps_link.symlink_metadata().is_ok() {
            let _ = fs::remove_file(&apps_link);
        }
        let _ = symlink(icons_target, &apps_link);
    }
}

fn clear_dir_files(dir: &Path) {
    if let Ok(entries) = fs::read_dir(dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_file() || path.is_symlink() {
                let _ = fs::remove_file(path);
            }
        }
    }
}

fn sync_hicolor_links(rendered_names: &[String], current_icons: &Path) {
    let hicolor_apps = data_home().join("icons/hicolor/scalable/apps");
    let _ = fs::create_dir_all(&hicolor_apps);
    let desired: std::collections::HashSet<&str> =
        rendered_names.iter().map(String::as_str).collect();

    // Clean stale links previously created by us into current_icons.
    if let Ok(entries) = fs::read_dir(&hicolor_apps) {
        for entry in entries.flatten() {
            let path = entry.path();
            if let Ok(meta) = fs::symlink_metadata(&path)
                && meta.file_type().is_symlink()
                && let Ok(target) = fs::read_link(&path)
                && target.starts_with(current_icons)
                && !path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|name| desired.contains(name))
            {
                let _ = fs::remove_file(&path);
            }
        }
    }

    for name in rendered_names {
        let link_path = hicolor_apps.join(name);
        let can_link = match fs::symlink_metadata(&link_path) {
            Ok(meta) if meta.file_type().is_symlink() => fs::read_link(&link_path)
                .is_ok_and(|target| target.starts_with(current_icons) || !link_path.exists()),
            Ok(_) => false, // keep real files owned by user / preset webapps
            Err(_) => true,
        };
        if can_link {
            let _ = fs::remove_file(&link_path);
            let _ = symlink(current_icons.join(name), &link_path);
        }
    }
}

pub fn sync_icons(vars: &HashMap<String, String>, repo: &Path) -> Result<(), String> {
    let set_name = current_icon_set();
    let dest_dir = current_icons_dir();
    fs::create_dir_all(&dest_dir).map_err(|e| e.to_string())?;
    ensure_overlay_themes(&dest_dir);

    if set_name == "original" {
        clear_dir_files(&dest_dir);
        sync_hicolor_links(&[], &dest_dir);
        refresh_icon_caches();
        return Ok(());
    }

    let Some(roles) = derive_icon_roles(vars) else {
        clear_dir_files(&dest_dir);
        sync_hicolor_links(&[], &dest_dir);
        return Err("Could not derive icon palette roles".into());
    };

    let search_dirs = [
        repo.join("modules/features/wm/theming/icons")
            .join(&set_name),
        config_home().join("apos/icons").join(&set_name),
        config_home().join("omarchy/icons").join(&set_name),
    ];

    let mut selected: HashMap<String, PathBuf> = HashMap::new();
    for dir in &search_dirs {
        let Ok(entries) = fs::read_dir(dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(file_name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if !(file_name.ends_with(".svg") || file_name.ends_with(".svg.tpl")) {
                continue;
            }
            if !path.is_file() {
                continue;
            }
            let output_name = file_name.strip_suffix(".tpl").unwrap_or(file_name);
            selected.insert(output_name.to_string(), path);
        }
    }

    if selected.is_empty() {
        return Err(format!("Icon set '{set_name}' has no icons"));
    }

    let stage = tempfile::tempdir_in(current_dir()).map_err(|e| e.to_string())?;
    let mut rendered_names = Vec::with_capacity(selected.len() + ICON_ALIASES.len());

    for (output_name, src_path) in &selected {
        let out_path = stage.path().join(output_name);
        if src_path
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|n| n.ends_with(".tpl"))
        {
            let tpl = fs::read_to_string(src_path).map_err(|e| e.to_string())?;
            let svg = render_svg_template(&tpl, &roles);
            fs::write(&out_path, svg).map_err(|e| e.to_string())?;
        } else {
            fs::copy(src_path, &out_path).map_err(|e| e.to_string())?;
        }
        rendered_names.push(output_name.clone());
    }

    let desired_set: std::collections::HashSet<String> = rendered_names.iter().cloned().collect();
    if let Ok(entries) = fs::read_dir(&dest_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| !desired_set.contains(n))
            {
                let _ = fs::remove_file(path);
            }
        }
    }

    for name in &rendered_names {
        let from = stage.path().join(name);
        let to = dest_dir.join(name);
        let _ = fs::rename(&from, &to).or_else(|_| fs::copy(&from, &to).map(|_| ()));
    }

    for (alias, target) in ICON_ALIASES {
        let target_file = format!("{target}.svg");
        if desired_set.contains(&target_file) {
            let alias_file = format!("{alias}.svg");
            let alias_path = dest_dir.join(&alias_file);
            let _ = fs::remove_file(&alias_path);
            if symlink(&target_file, &alias_path).is_ok() {
                rendered_names.push(alias_file);
            }
        }
    }

    sync_hicolor_links(&rendered_names, &dest_dir);
    refresh_icon_caches();
    Ok(())
}

fn refresh_icon_caches() {
    let base = data_home().join("icons");
    for theme in ["Apos-Dark", "Apos-Light", "hicolor"] {
        let _ = Command::new("gtk-update-icon-cache")
            .args(["-q", "-f", "-t"])
            .arg(base.join(theme))
            .status();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_set_names() {
        assert_eq!(validate_set_name("Papercraft"), Some("papercraft".into()));
        assert_eq!(validate_set_name("Arcade"), Some("arcade".into()));
        assert_eq!(validate_set_name("Original"), Some("original".into()));
        assert_eq!(validate_set_name("../bad"), None);
        assert_eq!(validate_set_name(""), None);
    }

    #[test]
    fn derives_dark_and_light_roles() {
        let mut vars = HashMap::new();
        vars.insert("bg".into(), "#1d2021".into());
        vars.insert("bg_dark".into(), "#282828".into());
        vars.insert("bg_light".into(), "#3c3836".into());
        vars.insert("fg".into(), "#ebdbb2".into());
        vars.insert("fg_light".into(), "#d5c4a1".into());
        vars.insert("accent".into(), "#a9b665".into());
        vars.insert("secondary".into(), "#7daea3".into());
        vars.insert("tertiary".into(), "#d8a657".into());
        vars.insert("error".into(), "#cc241d".into());
        vars.insert("is_light".into(), "false".into());

        let roles = derive_icon_roles(&vars).unwrap();
        assert_eq!(roles.len(), 11);
        assert_eq!(roles["icon_body"], "#1d2021");
        assert_eq!(roles["icon_paper"], "#ebdbb2");
        assert_ne!(roles["icon_shadow"], "#282828"); // darker than bg

        vars.insert("bg".into(), "#fbf1c7".into());
        vars.insert("fg".into(), "#3c3836".into());
        vars.insert("is_light".into(), "true".into());
        let light_roles = derive_icon_roles(&vars).unwrap();
        assert_eq!(light_roles["icon_paper"], "#fbf1c7");
        assert_eq!(light_roles["icon_contrast"], "#3c3836");
    }

    #[test]
    fn renders_template_tokens() {
        let mut roles = HashMap::new();
        roles.insert("icon_main".into(), "#a9b665".into());
        roles.insert("icon_shadow".into(), "#0e1010".into());
        let out = render_svg_template(
            r##"<path fill="{{ icon_main }}" stroke="{{icon_shadow}}"/>"##,
            &roles,
        );
        assert_eq!(out, r##"<path fill="#a9b665" stroke="#0e1010"/>"##);
    }
}
