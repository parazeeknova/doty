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
            .env("APOS_MEDIA_GROUP", group.unwrap_or_default())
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

pub(super) fn dialog(command: &mut Command) -> Result<Option<String>> {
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
    launcher_group: Option<String>,
    #[serde(default)]
    launcher_when: Vec<String>,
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

fn built_in_items() -> Result<Vec<Item>> {
    let palette: Palette = toml::from_str(include_str!("menu.toml"))?;
    Ok(palette.items)
}

fn items() -> Result<Vec<Item>> {
    let mut items = built_in_items()?;
    let config = config_home().join("apos/menu.toml");
    match fs::read_to_string(config) {
        Ok(data) => {
            let mut user: Palette = toml::from_str(&data)?;
            items.append(&mut user.items);
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(items)
}

pub(super) fn launcher_entries() -> Result<std::collections::BTreeMap<String, Vec<launcher::Row>>> {
    fn collect(
        items: Vec<Item>,
        groups: &mut std::collections::BTreeMap<String, Vec<launcher::Row>>,
    ) {
        for item in items {
            let id = item.command_id();
            if let Some(group) = item.launcher_group {
                groups.entry(group).or_default().push(launcher::Row {
                    id: Some(format!("media:{id}")),
                    scope: None,
                    label: item.label,
                    icon: item.icon.unwrap_or_default(),
                    keywords: item.keys.unwrap_or_default(),
                    hint: item.summary.unwrap_or_default(),
                    toggle: None,
                    current_bar: None,
                    when: item.launcher_when,
                    children: Vec::new(),
                });
            }
            collect(item.items, groups);
        }
    }

    let mut groups = std::collections::BTreeMap::new();
    collect(built_in_items()?, &mut groups);
    Ok(groups)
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

pub(super) fn open_command(id: &str) -> Result {
    if let Some(action) = command(&built_in_items()?, id) {
        return run_item(action);
    }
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
        .env("APOS_MEDIA_PICKER", dir.path())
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

#[derive(Serialize)]
struct KeyBinding {
    keys: String,
    description: String,
    category: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    command: Option<String>,
}

fn key_values(value: &toml::Value) -> Vec<&str> {
    match value {
        toml::Value::String(value) => vec![value],
        toml::Value::Array(values) => values.iter().filter_map(toml::Value::as_str).collect(),
        _ => Vec::new(),
    }
}

fn herdr_keys() -> Result<Vec<KeyBinding>> {
    let defaults = text(Command::new("herdr").arg("--default-config"))?;
    let mut keys = toml::Table::new();
    for line in defaults
        .lines()
        .map(str::trim)
        .skip_while(|line| *line != "[keys]")
        .skip(1)
    {
        let entry = line.strip_prefix("# ").unwrap_or(line);
        if entry.starts_with('[') {
            break;
        }
        if let Ok(values) = toml::from_str::<toml::Table>(entry) {
            keys.extend(values);
        }
    }
    let file = std::env::var_os("HERDR_CONFIG_PATH")
        .map_or_else(|| config_home().join("herdr/config.toml"), PathBuf::from);
    let user = if file.is_file() {
        let config: toml::Table = toml::from_str(&fs::read_to_string(file)?)?;
        config
            .get("keys")
            .and_then(toml::Value::as_table)
            .cloned()
            .unwrap_or_default()
    } else {
        toml::Table::new()
    };
    let prefix = user
        .get("prefix")
        .or_else(|| keys.get("prefix"))
        .map(key_values)
        .unwrap_or_else(|| vec!["ctrl+b"]);
    let prefix_label = prefix.join(" / ");
    let mut registered = std::collections::HashSet::new();
    let mut navigate_registered = std::collections::HashSet::new();
    let mut result = Vec::new();
    let mut add = |description: String, values: Vec<&str>, category: &str| {
        let seen = if category == "Navigate mode" {
            &mut navigate_registered
        } else {
            &mut registered
        };
        let chords = values
            .into_iter()
            .filter(|value| !value.is_empty())
            .filter(|value| {
                let base = value.strip_prefix("prefix+").unwrap_or(value);
                (category == "Navigate mode" || !prefix.contains(&base))
                    && seen.insert(value.to_string())
            })
            .map(|value| {
                value.strip_prefix("prefix+").map_or_else(
                    || value.to_owned(),
                    |chord| format!("{prefix_label} › {chord}"),
                )
            })
            .collect::<Vec<_>>()
            .join(" / ");
        if !chords.is_empty() {
            result.push(KeyBinding {
                keys: chords,
                description,
                category: category.to_owned(),
                command: None,
            });
        }
    };

    // Herdr applies explicit user actions and custom commands before defaults.
    for (bindings, defaults) in [(&user, false), (&keys, true)] {
        for (action, value) in bindings {
            if action == "prefix" || (defaults && user.contains_key(action)) {
                continue;
            }
            let category = if action.starts_with("navigate_") {
                "Navigate mode"
            } else if action == "remote_image_paste" {
                "Remote mode"
            } else {
                "Keybindings"
            };
            add(action.replace('_', " "), key_values(value), category);
        }
        if !defaults && let Some(commands) = bindings.get("command").and_then(toml::Value::as_array)
        {
            for command in commands {
                let Some(key) = command.get("key") else {
                    continue;
                };
                let Some(name) = command
                    .get("command")
                    .and_then(toml::Value::as_str)
                    .filter(|name| !name.trim().is_empty())
                else {
                    continue;
                };
                let description = command
                    .get("description")
                    .and_then(toml::Value::as_str)
                    .unwrap_or(name);
                add(description.to_owned(), key_values(key), "Custom commands");
            }
        }
    }
    result.push(KeyBinding {
        keys: prefix_label,
        description: "prefix mode".into(),
        category: "Keybindings".into(),
        command: None,
    });
    result.sort_by(|a, b| a.category.cmp(&b.category));
    Ok(result)
}

fn tmux_keymap() -> Result<(String, String)> {
    let query = [
        "show-options",
        "-gv",
        "prefix",
        ";",
        "show-options",
        "-gv",
        "prefix2",
        ";",
        "list-keys",
    ];
    let output = if let Ok(active) = text(Command::new("tmux").args(query)) {
        active
    } else {
        let directory = tempfile::tempdir_in(runtime()?)?;
        let socket = directory.path().join("tmux");
        let config = std::env::var_os("TMUX_CONF").map_or_else(
            || {
                let config = config_home().join("tmux/tmux.conf");
                if config.is_file() {
                    config
                } else {
                    home().join(".tmux.conf")
                }
            },
            PathBuf::from,
        );
        let output = text(
            Command::new("tmux")
                .arg("-S")
                .arg(&socket)
                .arg("-f")
                .arg(if config.is_file() {
                    config.as_path()
                } else {
                    Path::new("/dev/null")
                })
                .args(["start-server", ";"])
                .args(query),
        );
        let _ = Command::new("tmux")
            .arg("-S")
            .arg(socket)
            .arg("kill-server")
            .stderr(Stdio::null())
            .status();
        output?
    };
    let mut parts = output.splitn(3, '\n');
    let prefix = parts
        .by_ref()
        .take(2)
        .filter(|value| !value.eq_ignore_ascii_case("none"))
        .collect::<Vec<_>>()
        .join(" / ");
    Ok((prefix, parts.next().unwrap_or_default().to_owned()))
}

fn tmux_label(command: &str) -> String {
    fn humanize(name: &str) -> String {
        let mut chars = name.chars();
        chars.next().map_or_else(String::new, |first| {
            format!(
                "{}{}",
                first.to_uppercase(),
                chars.as_str().replace(['-', '_'], " ")
            )
        })
    }

    let (verb, args) = command.split_once(' ').unwrap_or((command, ""));
    let direction = args
        .split_whitespace()
        .find_map(|arg| match arg.trim_matches(['"', '\'']) {
            "-L" => Some("left"),
            "-R" => Some("right"),
            "-U" => Some("up"),
            "-D" => Some("down"),
            _ => None,
        });
    let label = match verb {
        "new-pane" if args.contains("switch-mode -kw") => "Open window picker",
        "new-pane" => "Open floating pane",
        "new-window" => "Open new window",
        "split-window" if args.split_whitespace().any(|arg| arg == "-h") => {
            "Split pane side by side"
        }
        "split-window" => "Split pane top and bottom",
        "select-pane" if args.starts_with("-l") => "Focus last pane",
        "resize-pane" if args.starts_with("-Z") => "Toggle pane zoom",
        "resize-pane" if direction.is_some() => {
            return format!("Resize pane {}", direction.unwrap());
        }
        "select-pane" if direction.is_some() => {
            return format!("Focus pane {}", direction.unwrap());
        }
        "select-window" if let Some(number) = args.strip_prefix("-t :=") => {
            return format!("Select window {number}");
        }
        "switch-client" if args == "-p" => "Switch to previous session",
        "switch-client" if args == "-n" => "Switch to next session",
        "display-menu" if args.contains("window_index") => "Open window menu",
        "display-menu" if args.contains("pane_index") => "Open pane menu",
        "display-menu" => "Open menu",
        "choose-tree" => "Browse sessions and windows",
        "choose-buffer" => "Choose a clipboard buffer",
        "list-buffers" => "List clipboard buffers",
        "paste-buffer" => "Paste from tmux buffer",
        "source-file" => "Reload tmux configuration",
        "confirm-before" if args.contains("kill-window") => "Close window with confirmation",
        "confirm-before" if args.contains("kill-pane") => "Close pane with confirmation",
        "command-prompt" if args.contains("rename-session") => "Rename session",
        "command-prompt" if args.contains("rename-window") => "Rename window",
        "command-prompt" if args.contains("move-window") => "Move window",
        "command-prompt" if args.contains("select-window") => "Choose window by index",
        "command-prompt" if args.contains("list-keys") => "Look up a keybinding",
        "command-prompt" if args.contains("search-backward") => "Search backward",
        "command-prompt" if args.contains("search-forward") => "Search forward",
        "command-prompt" if args.contains("goto-line") => "Go to line",
        "command-prompt" => "Open command prompt",
        "send-keys" if args.contains("copy-pipe") => "Copy selection",
        "send-keys"
            if let Some(action) = args
                .strip_prefix("-X ")
                .and_then(|args| args.split_whitespace().next()) =>
        {
            return humanize(action);
        }
        "if-shell" if args.contains("pane_tty") && direction.is_some() => {
            return format!("Navigate {} in tmux or Vim", direction.unwrap());
        }
        "if-shell" if args.contains("resize-pane") => "Resize pane",
        "if-shell" if args.contains("display-menu") => "Open floating pane controls",
        "if-shell" => "Run conditional binding",
        "run-shell" if args.contains("tmux-sessionizer") => "Open project picker",
        "run-shell" if args.contains("/sessionx/scripts/sessionx.sh") => "Open SessionX picker",
        "run-shell" if args.contains("/extrakto/scripts/open.sh") => {
            "Search pane text with extrakto"
        }
        "display-popup" if args.ends_with(" lazygit") => "Open Lazygit in a popup",
        "run-shell" if args.contains("/tmux-floax/scripts/menu.sh") => "Open floating pane menu",
        "run-shell" if args.contains("/tmux-floax/scripts/floax.sh") => "Toggle floating pane",
        "run-shell" if args.contains("/resurrect/scripts/save.sh") => "Save tmux sessions",
        "run-shell" if args.contains("/resurrect/scripts/restore.sh") => "Restore tmux sessions",
        "run-shell" if args.contains("display-menu") => "Open session menu",
        "run-shell" => {
            return args
                .split_whitespace()
                .find_map(|word| {
                    let path = word.trim_matches(['"', '\'']);
                    let script = Path::new(path).file_name()?.to_str()?.strip_suffix(".sh")?;
                    Some(humanize(script))
                })
                .unwrap_or_else(|| "Run shell binding".into());
        }
        _ => return humanize(verb),
    };
    label.into()
}

fn tmux_keybinding(line: &str, prefix: &str) -> Option<KeyBinding> {
    let arguments = line.strip_prefix("bind-key")?.trim_start();
    let arguments = arguments
        .strip_prefix("-r ")
        .unwrap_or(arguments)
        .trim_start();
    let arguments = arguments.strip_prefix("-T ")?;
    let (table, rest) = arguments.trim_start().split_once(char::is_whitespace)?;
    let (key, command) = rest.trim_start().split_once(char::is_whitespace)?;
    let key = key.strip_prefix('\\').unwrap_or(key);
    if [
        "Mouse",
        "Wheel",
        "DoubleClick",
        "TripleClick",
        "SecondClick",
    ]
    .iter()
    .any(|motion| key.contains(motion))
    {
        return None;
    }
    let command = command.trim();
    let keys = if table == "prefix" && !prefix.is_empty() {
        format!("{prefix} › {key}")
    } else {
        key.to_owned()
    };
    Some(KeyBinding {
        keys,
        description: tmux_label(command),
        category: table.to_owned(),
        command: Some(command.to_owned()),
    })
}

fn fish_keys() -> Result<Vec<KeyBinding>> {
    let output = text(Command::new("fish").args(["-ic", "bind --user --mode default"]))?;
    Ok(output
        .lines()
        .filter_map(|line| {
            let (key, command) = line.strip_prefix("bind ")?.split_once(' ')?;
            let action = command.trim_start_matches('\'').split_whitespace().next()?;
            let (category, description) = match action {
                "_fzf_search_directory" => ("fzf.fish", "Search files"),
                "_fzf_search_history" => ("fzf.fish", "Search command history"),
                "_fzf_search_git_log" => ("fzf.fish", "Search Git log"),
                "_fzf_search_git_status" => ("fzf.fish", "Search Git status"),
                "_fzf_search_processes" => ("fzf.fish", "Search processes"),
                "_fzf_search_variables" => ("fzf.fish", "Search shell variables"),
                "_fifc" => ("fifc", "Search command completions"),
                "__apos_history_up" => ("Command line", "Open filtered history list"),
                "backward-kill-word" => ("Command line", "Delete the previous word"),
                "kill-token" => ("Command line", "Delete the next token"),
                _ => return None,
            };
            Some(KeyBinding {
                keys: key.replace('-', "+"),
                description: description.into(),
                category: category.into(),
                command: Some(command.to_owned()),
            })
        })
        .collect())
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
                        "--title=Apostrophe",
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
            if action == "keys"
                && (flags.is_empty() || flags == &["--print"] || flags == &["--json"]) =>
        {
            let (bindings, raw) = match name.as_str() {
                "tmux" => {
                    let (prefix, lines) = tmux_keymap()?;
                    let mut bindings: Vec<_> = lines
                        .lines()
                        .filter_map(|line| tmux_keybinding(line, &prefix))
                        .collect();
                    bindings.sort_by_key(|binding| match binding.category.as_str() {
                        "prefix" => 0,
                        "root" => 1,
                        _ => 2,
                    });
                    (bindings, Some(lines))
                }
                "herdr" => (herdr_keys()?, None),
                "fish" => (fish_keys()?, None),
                _ => return Err("Choose tmux, herdr, or fish".into()),
            };
            if flags == &["--json"] {
                println!("{}", serde_json::to_string(&bindings)?);
            } else {
                let labels = match raw {
                    Some(raw) => raw.lines().map(str::to_owned).collect::<Vec<_>>(),
                    None => bindings
                        .iter()
                        .map(|item| format!("{}    {}", item.keys, item.description))
                        .collect(),
                };
                if flags.is_empty() {
                    let rows: Vec<_> = labels.iter().map(String::as_str).collect();
                    let _ = select(&format!("{name} keybindings"), &rows)?;
                } else {
                    println!("{}", labels.join("\n"));
                }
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
