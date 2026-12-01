use super::*;
use serde::{Deserialize, Serialize};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::Read;

pub fn popup(name: &str) -> Result {
    popup_with_group(name, None)
}

fn popup_with_group(name: &str, group: Option<&str>) -> Result {
    let operation = if name == "apps_popup" {
        "toggle"
    } else {
        "close"
    };
    let exited = Command::new("quickshell")
        .args(["-c", name, "ipc", "call", name, operation])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()?;
    if !exited.success() {
        let mode = fs::read_to_string(home().join(".cache/hypr_layout_mode")).unwrap_or_default();
        Command::new("quickshell")
            .args(["--no-duplicate", "--config", name])
            .env("QS_KEYBOARD", "1")
            .env("QS_LAYOUT_MODE", mode.trim())
            .env("WABI_MEDIA_GROUP", group.unwrap_or_default())
            .spawn()?;
    }
    Ok(())
}

pub fn select(prompt: &str, labels: &[&str]) -> Result<Option<usize>> {
    if labels.is_empty() {
        return Ok(None);
    }
    let input = labels
        .iter()
        .map(|s| s.replace(['\n', '\r', '\0'], " "))
        .collect::<Vec<_>>()
        .join("\n");
    let result = with_input(&mut themed_menu(prompt), input.as_bytes())?;
    if !result.status.success() {
        if result.status.code() == Some(2) {
            return Ok(None);
        }
        let stderr = String::from_utf8_lossy(&result.stderr);
        return Err(if stderr.trim().is_empty() {
            format!("Fuzzel exited with {}", result.status)
        } else {
            format!("Fuzzel did not open: {}", stderr.trim())
        }
        .into());
    }
    let index: usize = std::str::from_utf8(&result.stdout)?.trim().parse()?;
    if index >= labels.len() {
        return Err("Invalid menu selection".into());
    }
    Ok(Some(index))
}

fn themed_menu(prompt: &str) -> Command {
    // The theme switcher writes this palette alongside Quickshell's Colors.qml.
    let palette: serde_json::Value = fs::read(home().join(".cache/quickshell/colors.json"))
        .ok()
        .and_then(|data| serde_json::from_slice(&data).ok())
        .unwrap_or_default();
    let fallback: toml::Value = toml::from_str(include_str!("../../../presets/gruvbox.toml"))
        .expect("Bundled Gruvbox palette must be valid");
    let color = |role: &str, fallback_role: &str| {
        let rgb = palette[role]
            .as_str()
            .and_then(|value| value.strip_prefix('#'))
            .filter(|hex| hex.len() == 6 && hex.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .unwrap_or_else(|| {
                fallback["colors"][fallback_role]
                    .as_str()
                    .unwrap()
                    .trim_start_matches('#')
            });
        format!("{rgb}ff")
    };
    let background = color("bg", "surface");
    let text = color("fg", "on_surface");
    let muted = color("fg_light", "on_surface_variant");
    let selected = color("bg_light", "surface_variant");
    let accent = color("accent", "primary");

    let mut command = Command::new("fuzzel");
    // Apostrophe uses the unsuffixed en_IN locale, whose legacy XKB Compose alias is missing.
    if let Some((variable, locale)) =
        ["LC_ALL", "LC_CTYPE", "LANG"]
            .into_iter()
            .find_map(|variable| {
                std::env::var(variable)
                    .ok()
                    .filter(|value| !value.is_empty())
                    .map(|value| (variable, value))
            })
        && matches!(locale.as_str(), "en_IN" | "en_IN.ISO8859-1")
    {
        command.env(
            if variable == "LC_ALL" {
                "LC_ALL"
            } else {
                "LC_CTYPE"
            },
            "en_IN.UTF-8",
        );
    }
    command.args([
        "--config=/dev/null",
        "--log-level=error",
        "--log-colorize=never",
        "--dmenu",
        "--index",
        "--prompt",
        &format!("{prompt} › "),
        "--font",
        "FiraCode Nerd Font:size=10",
        "--border-radius",
        "0",
        "--selection-radius",
        "0",
        "--border-width",
        "1",
        "--horizontal-pad",
        "12",
        "--vertical-pad",
        "10",
        "--inner-pad",
        "6",
        "--background-color",
        &background,
        "--text-color",
        &text,
        "--input-color",
        &text,
        "--prompt-color",
        &accent,
        "--placeholder-color",
        &muted,
        "--counter-color",
        &muted,
        "--match-color",
        &accent,
        "--selection-color",
        &selected,
        "--selection-text-color",
        &text,
        "--selection-match-color",
        &accent,
        "--border-color",
        &accent,
    ]);
    command
}

fn dialog(command: &mut Command) -> Result<Option<String>> {
    let result = command.output()?;
    match result.status.code() {
        Some(0) => Ok(Some(
            String::from_utf8(result.stdout)?
                .trim_end_matches('\n')
                .to_owned(),
        )),
        Some(1) => Ok(None),
        _ => Err(format!(
            "Could not open dialog: {}",
            String::from_utf8_lossy(&result.stderr).trim()
        )
        .into()),
    }
}

pub fn file(directory: Option<&Path>) -> Result<Option<PathBuf>> {
    let mut command = Command::new("zenity");
    command.args(["--file-selection", "--title=Select a file"]);
    if let Some(dir) = directory {
        command.arg(format!("--filename={}/", dir.display()));
    }
    Ok(dialog(&mut command)?.map(PathBuf::from))
}

#[derive(Deserialize)]
struct Item {
    label: String,
    summary: Option<String>,
    keys: Option<String>,
    icon: Option<String>,
    #[serde(default)]
    quick: bool,
    id: Option<String>,
    action: Option<Vec<String>>,
    exec: Option<Vec<String>>,
    #[serde(default)]
    items: Vec<Item>,
}

#[derive(Deserialize)]
struct Palette {
    items: Vec<Item>,
}

fn items() -> Result<Vec<Item>> {
    let mut palette: Palette = toml::from_str(include_str!("menu.toml"))?;
    let config = config_home().join("wabi/menu.toml");
    match fs::read_to_string(config) {
        Ok(data) => {
            let mut user: Palette = toml::from_str(&data)?;
            palette.items.append(&mut user.items);
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(palette.items)
}

impl Item {
    fn command_id(&self) -> String {
        let mut key = DefaultHasher::new();
        (&self.label, &self.action, &self.exec).hash(&mut key);
        format!("{:016x}", key.finish())
    }
}

#[derive(Serialize)]
struct MenuRow<'a> {
    label: &'a str,
    group: Option<&'a str>,
    category: &'a str,
    summary: Option<&'a str>,
    keys: Option<&'a str>,
    icon: Option<&'a str>,
    quick: bool,
    choice: Option<String>,
    children: Vec<MenuRow<'a>>,
}

fn rows<'a>(items: &'a [Item], category: &'a str) -> Vec<MenuRow<'a>> {
    items
        .iter()
        .map(|item| {
            let parent = if category.is_empty() && !item.items.is_empty() {
                &item.label
            } else {
                category
            };
            MenuRow {
                label: &item.label,
                group: item.id.as_deref(),
                category: parent,
                summary: item.summary.as_deref(),
                keys: item.keys.as_deref(),
                icon: item.icon.as_deref(),
                quick: item.quick,
                choice: item.items.is_empty().then(|| item.command_id()),
                children: rows(&item.items, parent),
            }
        })
        .collect()
}

fn command<'a>(items: &'a [Item], key: &str) -> Option<&'a Item> {
    items.iter().find_map(|item| {
        if item.items.is_empty() {
            (item.command_id() == key).then_some(item)
        } else {
            command(&item.items, key)
        }
    })
}

fn has_group(items: &[Item], id: &str) -> bool {
    items.iter().any(|item| {
        (!item.items.is_empty() && item.id.as_deref() == Some(id)) || has_group(&item.items, id)
    })
}

fn run_item(item: &Item) -> Result {
    if let Some(action) = &item.action {
        if action == &["clipboard", "paste-text"] {
            let status = Command::new(std::env::current_exe()?)
                .args(action)
                .stdin(Stdio::null())
                .status()?;
            if !status.success() {
                return Err("Could not paste a clipboard entry".into());
            }
        } else {
            dispatch(action)?;
        }
    } else if let Some((program, args)) = item.exec.as_deref().and_then(<[_]>::split_first) {
        Command::new(program)
            .args(args)
            .stdin(Stdio::null())
            .spawn()?;
    } else {
        return Err(format!("No action configured for {}", item.label).into());
    }
    Ok(())
}

fn palette(group: Option<&str>) -> Result {
    if let Some(group) = group
        && !has_group(&items()?, group)
    {
        return Err("Unknown menu group".into());
    }
    popup_with_group("media_popup", group)
}

fn open_command(id: &str) -> Result {
    let items = items()?;
    let action =
        command(&items, id).ok_or("Command changed. Reopen the media popup and try again.")?;
    run_item(action)
}

fn file_kind(path: &Path) -> Option<&'static str> {
    match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
        "png" | "jpg" | "jpeg" | "webp" | "gif" | "avif" | "heic" | "bmp" | "tiff" => Some("image"),
        "mp4" | "webm" | "mov" | "mkv" | "avi" | "m4v" => Some("video"),
        _ => None,
    }
}

#[derive(Serialize)]
struct MediaTile {
    name: String,
    path: String,
    kind: &'static str,
}

fn tiles(roots: Vec<PathBuf>) -> Vec<MediaTile> {
    let mut dirs = roots;
    let mut seen = std::collections::HashSet::new();
    let mut files = Vec::new();
    for _ in 0..400 {
        let Some(directory) = dirs.pop() else { break };
        if !seen.insert(directory.clone()) {
            continue;
        }
        let Ok(entries) = fs::read_dir(directory) else {
            continue;
        };
        for entry in entries.flatten() {
            if entry.file_name().as_encoded_bytes().starts_with(b".") {
                continue;
            }
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_dir() {
                dirs.push(entry.path());
            } else if kind.is_file()
                && let Some(kind) = file_kind(&entry.path())
            {
                let updated = entry
                    .metadata()
                    .and_then(|metadata| metadata.modified())
                    .ok();
                files.push((
                    updated,
                    MediaTile {
                        name: entry.file_name().to_string_lossy().into_owned(),
                        path: entry.path().to_string_lossy().into_owned(),
                        kind,
                    },
                ));
            }
        }
    }
    files.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.path.cmp(&b.1.path)));
    let mut paths = std::collections::HashSet::new();
    files
        .into_iter()
        .filter_map(|(_, file)| paths.insert(file.path.clone()).then_some(file))
        .take(150)
        .collect()
}

pub fn images(directory: Option<&Path>) -> Result<Option<PathBuf>> {
    let roots = directory.map_or_else(
        || {
            vec![
                home().join("Pictures"),
                home().join("Videos"),
                media_dir("screenshot_dir", "Screenshots"),
                media_dir("recording_dir", "Recordings"),
            ]
        },
        |path| vec![path.to_path_buf()],
    );
    let tiles = tiles(roots);
    if tiles.is_empty() {
        notify("Media picker", "No images or videos found");
        return Ok(None);
    }
    let dir = tempfile::Builder::new()
        .prefix("media-")
        .tempdir_in(runtime()?)?;
    fs::write(dir.path().join("tiles.json"), serde_json::to_vec(&tiles)?)?;
    let status = Command::new("quickshell")
        .args(["--no-duplicate", "--config", "media_picker"])
        .env("WABI_MEDIA_PICKER", dir.path())
        .stdout(Stdio::null())
        .status()?;
    if !status.success() {
        return Err("Could not open the media picker".into());
    }
    let value = match fs::read_to_string(dir.path().join("choice")) {
        Ok(value) => value,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let index = value.trim().parse::<usize>()?;
    Ok(tiles.get(index).map(|tile| PathBuf::from(&tile.path)))
}

fn key_value(value: &toml::Value) -> Option<String> {
    match value {
        toml::Value::String(value) => Some(value.clone()),
        toml::Value::Array(values) if values.iter().all(toml::Value::is_str) => Some(
            values
                .iter()
                .filter_map(toml::Value::as_str)
                .collect::<Vec<_>>()
                .join(" / "),
        ),
        _ => None,
    }
}

fn herdr_keys() -> Result<Vec<String>> {
    let defaults = text(Command::new("herdr").arg("--default-config"))?;
    let mut keys = std::collections::BTreeMap::new();
    let mut in_keys = false;
    for line in defaults.lines().map(str::trim) {
        if line.starts_with('[') {
            in_keys = line == "[keys]";
        }
        if !in_keys {
            continue;
        }
        let entry = line.strip_prefix("# ").unwrap_or(line);
        if let Ok(values) = toml::from_str::<toml::Table>(entry) {
            keys.extend(values);
        }
    }
    let file = std::env::var_os("HERDR_CONFIG_PATH")
        .map_or_else(|| config_home().join("herdr/config.toml"), PathBuf::from);
    if file.is_file() {
        let user: toml::Table = toml::from_str(&fs::read_to_string(file)?)?;
        if let Some(overlay) = user.get("keys").and_then(toml::Value::as_table) {
            keys.extend(overlay.clone());
        }
    }
    let prefix = keys
        .get("prefix")
        .and_then(key_value)
        .unwrap_or_else(|| "ctrl+b".into());
    Ok(keys
        .iter()
        .filter_map(|(action, value)| {
            key_value(value).map(|key| {
                let key = key.replace("prefix+", &format!("{prefix} + "));
                format!(
                    "{}    {}",
                    if key.is_empty() {
                        "Unbound".into()
                    } else {
                        key
                    },
                    action.replace('_', " ")
                )
            })
        })
        .collect())
}

fn tmux_keys() -> Result<Vec<String>> {
    if let Ok(active) = text(Command::new("tmux").arg("list-keys")) {
        return Ok(active.lines().map(str::to_owned).collect());
    }
    let directory = tempfile::tempdir_in(runtime()?)?;
    let socket = directory.path().join("tmux");
    let config = std::env::var_os("TMUX_CONF")
        .map_or_else(|| config_home().join("tmux/tmux.conf"), PathBuf::from);
    let mut command = Command::new("tmux");
    command
        .arg("-S")
        .arg(&socket)
        .arg("-f")
        .arg(if config.is_file() {
            config.as_path()
        } else {
            Path::new("/dev/null")
        })
        .args(["start-server", ";", "list-keys"]);
    let output = text(&mut command);
    let _ = Command::new("tmux")
        .arg("-S")
        .arg(socket)
        .arg("kill-server")
        .stderr(Stdio::null())
        .status();
    Ok(output?.lines().map(str::to_owned).collect())
}

pub fn run(args: &[String]) -> Result {
    match args {
        [action, path, out] if action == "thumbnail" => {
            if Path::new(out).is_file() {
                return Ok(());
            }
            let path = Path::new(path).canonicalize()?;
            let mut command = if file_kind(&path) == Some("video") {
                let mut command = Command::new("ffmpegthumbnailer");
                command
                    .arg("-i")
                    .arg(&path)
                    .args(["-o", out, "-s", "276", "-f"]);
                command
            } else {
                let mut command = Command::new("magick");
                command.arg(format!("{}[0]", path.display())).args([
                    "-auto-orient",
                    "-thumbnail",
                    "276x190>",
                    out,
                ]);
                command
            };
            bytes(&mut command)?;
        }
        [action, path] if action == "open-images" => {
            if let Some(path) = images(Some(Path::new(path)))? {
                Command::new("xdg-open").arg(path).spawn()?;
            }
        }
        [action] if action == "open-images" => {
            if let Some(path) = images(None)? {
                Command::new("xdg-open").arg(path).spawn()?;
            }
        }
        [action, rest @ ..]
            if ["select", "input", "file", "images"].contains(&action.as_str())
                && rest.len() <= 1 =>
        {
            let parameter = rest.first().map(String::as_str);
            match action.as_str() {
                "select" => {
                    let mut input = String::new();
                    io::stdin().read_to_string(&mut input)?;
                    let lines: Vec<_> = input.lines().collect();
                    if let Some(index) = select(parameter.unwrap_or("Select"), &lines)? {
                        println!("{}", lines[index]);
                    }
                }
                "input" => {
                    if let Some(value) = dialog(Command::new("zenity").args([
                        "--entry",
                        "--title=Wabi",
                        "--text",
                        parameter.unwrap_or("Enter a value"),
                    ]))? {
                        println!("{value}");
                    }
                }
                "file" => {
                    if let Some(path) = file(parameter.map(Path::new))? {
                        println!("{}", path.display());
                    }
                }
                _ => {
                    if let Some(path) = images(parameter.map(Path::new))? {
                        println!("{}", path.display());
                    }
                }
            }
        }
        [action, name, flags @ ..]
            if action == "keys" && (flags.is_empty() || flags == &["--print"]) =>
        {
            let lines = match name.as_str() {
                "tmux" => tmux_keys()?,
                "herdr" => herdr_keys()?,
                _ => return Err("Choose tmux or herdr".into()),
            };
            if flags.is_empty() {
                let labels: Vec<_> = lines.iter().map(String::as_str).collect();
                // Selection is a reference. It never executes the selected key's command.
                let _ = select(&format!("{name} keybindings"), &labels)?;
            } else {
                println!("{}", lines.join("\n"));
            }
        }
        [action, name]
            if action == "popup"
                && [
                    "apps_popup",
                    "clipboard_popup",
                    "emoji_popup",
                    "media_popup",
                    "shortcut_popup",
                    "network_popup",
                    "volume_popup",
                    "bluetooth_popup",
                    "brightness_popup",
                    "power_popup",
                ]
                .contains(&name.as_str()) =>
        {
            popup(name)?
        }
        [action] if action == "entries" => {
            println!("{}", serde_json::to_string(&rows(&items()?, ""))?);
        }
        [action, id] if action == "run-action" => open_command(id)?,
        [action] if action == "ocr-file" => {
            if let Some(path) = file(Some(&home().join("Pictures")))? {
                capture::run(&["ocr".into(), path.to_string_lossy().into_owned()])?;
            }
        }
        [] => palette(None)?,
        [id] => palette(Some(id))?,
        _ => return Err("Use menu [group], select, input, file, images, or keys".into()),
    }
    Ok(())
}
