use super::*;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Deserialize)]
struct Catalog {
    items: Vec<Item>,
}

#[derive(Deserialize)]
struct Item {
    id: Option<String>,
    scope: Option<String>,
    label: Option<String>,
    icon: Option<String>,
    keywords: Option<String>,
    hint: Option<String>,
    import: Option<String>,
    toggle: Option<String>,
    current_bar: Option<String>,
    #[serde(default)]
    when: Vec<String>,
    #[serde(default)]
    items: Vec<Item>,
    #[serde(default)]
    exec: Vec<String>,
    popup: Option<Popup>,
    confirm: Option<Confirmation>,
    setting: Option<Setting>,
}

#[derive(Deserialize)]
struct Popup {
    name: String,
    method: Option<String>,
    #[serde(default)]
    env: BTreeMap<String, String>,
    #[serde(default)]
    args: Vec<String>,
}

#[derive(Deserialize)]
struct Confirmation {
    prompt: String,
    label: String,
}

#[derive(Deserialize)]
struct Setting {
    file: String,
    value: String,
}

#[derive(Serialize)]
pub(super) struct Row {
    pub(super) id: Option<String>,
    pub(super) scope: Option<String>,
    pub(super) label: String,
    pub(super) icon: String,
    pub(super) keywords: String,
    pub(super) hint: String,
    pub(super) toggle: Option<String>,
    pub(super) current_bar: Option<String>,
    pub(super) when: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(super) children: Vec<Row>,
}

fn catalog() -> Result<Catalog> {
    Ok(toml::from_str(include_str!("launcher.toml"))?)
}

fn rows(items: Vec<Item>, media: &mut BTreeMap<String, Vec<Row>>) -> Vec<Row> {
    let mut result = Vec::new();
    for item in items {
        if let Some(group) = item.import {
            result.extend(media.remove(&group).unwrap_or_default());
        } else {
            result.push(Row {
                id: item.id,
                scope: item.scope,
                label: item.label.unwrap_or_default(),
                icon: item.icon.unwrap_or_default(),
                keywords: item.keywords.unwrap_or_default(),
                hint: item.hint.unwrap_or_default(),
                toggle: item.toggle,
                current_bar: item.current_bar,
                when: item.when,
                children: rows(item.items, media),
            });
        }
    }
    result
}

fn find<'a>(items: &'a [Item], id: &str) -> Option<&'a Item> {
    items.iter().find_map(|entry| {
        if entry.id.as_deref() == Some(id) {
            Some(entry)
        } else {
            find(&entry.items, id)
        }
    })
}

fn cache_home() -> PathBuf {
    std::env::var_os("XDG_CACHE_HOME").map_or_else(|| home().join(".cache"), PathBuf::from)
}

fn launcher_status() -> serde_json::Value {
    let power = config_home().join("quickshell/power_popup/wabi_power");
    let cache = cache_home();
    let state = std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home().join(".local/state"));
    let startup_log = std::env::var_os("XDG_RUNTIME_DIR")
        .zip(std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE"))
        .is_some_and(|(runtime, instance)| {
            File::open(
                PathBuf::from(runtime)
                    .join("hypr")
                    .join(instance)
                    .join("doty-update-startup.log"),
            )
            .is_ok()
        });
    let battery = fs::read_dir("/sys/class/power_supply").is_ok_and(|entries| {
        entries.flatten().any(|entry| {
            fs::read_to_string(entry.path().join("type")).is_ok_and(|kind| kind.trim() == "Battery")
        })
    });
    let camera = fs::read_dir("/dev").is_ok_and(|entries| {
        entries.flatten().any(|entry| {
            entry.file_name().to_str().is_some_and(|name| {
                name.strip_prefix("video")
                    .is_some_and(|number| number.parse::<u32>().is_ok())
            })
        })
    });
    let wallpaper = fs::read_to_string(cache.join("last_wallpaper")).unwrap_or_default();
    let dnd = text(Command::new("quickshell").args([
        "-c",
        "notifications",
        "ipc",
        "call",
        "notifications",
        "isDnd",
    ]));
    let hibernate = text(Command::new(power).arg("can-hibernate"));
    let asus = Command::new("asusctl")
        .args(["profile", "get"])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success());

    serde_json::json!({
        "battery": battery,
        "camera": camera,
        "hibernate": hibernate.is_ok_and(|value| value == "true"),
        "asus": asus,
        "updateLog": startup_log || File::open(state.join("doty/update/status")).is_ok(),
        "awake": cache.join("caffeine-active").is_file(),
        "dnd": dnd.is_ok_and(|value| value == "on"),
        "glass": !fs::read_to_string("/tmp/quickshell_glass_state").is_ok_and(|value| value.trim() == "false"),
        "liveWallpaper": wallpaper.trim_end().ends_with(".mp4") || wallpaper.trim_end().ends_with(".webm"),
        "barMode": fs::read_to_string(cache.join("quickshell/bar_bg_mode")).unwrap_or_default().trim(),
    })
}

fn activate(id: &str, layout: &str, screen: &str) -> Result {
    if let Some(choice) = id.strip_prefix("media:") {
        return menu::open_command(choice);
    }
    let catalog = catalog()?;
    let item = find(&catalog.items, id).ok_or("Unknown launcher action")?;
    let repo =
        std::env::var_os("WABI_DOTFILES_DIR").map_or_else(|| home().join("doty"), PathBuf::from);
    let checkout = std::env::var_os("DOTY_ROOT").map_or_else(|| repo.clone(), PathBuf::from);
    let config = config_home();
    let expand = |value: &str| {
        value
            .replace("${config}", &config.to_string_lossy())
            .replace("${repo}", &repo.to_string_lossy())
            .replace("${checkout}", &checkout.to_string_lossy())
            .replace("${screen}", screen)
    };

    if let Some(confirm) = &item.confirm
        && menu::select(&confirm.prompt, &["Cancel", &confirm.label])? != Some(1)
    {
        return Ok(());
    }
    if let Some(popup) = &item.popup {
        let method = popup.method.as_deref().unwrap_or("close");
        let status = Command::new("quickshell")
            .args(["-c", &popup.name, "ipc", "call", &popup.name, method])
            .args(&popup.args)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()?;
        if !status.success() {
            Command::new("quickshell")
                .args(["--no-duplicate", "--config", &popup.name])
                .env("QS_KEYBOARD", "1")
                .env("QS_LAYOUT_MODE", layout)
                .envs(popup.env.iter().map(|(name, value)| (name, expand(value))))
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()?;
        }
    } else if let Some(setting) = &item.setting {
        let directory = cache_home().join("quickshell");
        fs::create_dir_all(&directory)?;
        fs::write(directory.join(&setting.file), &setting.value)?;
    } else if let Some((program, args)) = item.exec.split_first() {
        let args: Vec<_> = args.iter().map(|arg| expand(arg)).collect();
        if program == "wabi-desktop" {
            dispatch(&args)?;
        } else {
            Command::new(expand(program))
                .args(args)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()?;
        }
    } else {
        return Err("Launcher entry has no action".into());
    }
    Ok(())
}

pub(super) fn run(args: &[String]) -> Result {
    match args {
        [command] if command == "entries" => {
            let items = catalog()?.items;
            println!(
                "{}",
                serde_json::to_string(&rows(items, &mut menu::launcher_entries()?))?
            );
        }
        [command] if command == "status" => println!("{}", launcher_status()),
        [command, id, layout, screen] if command == "run" => activate(id, layout, screen)?,
        _ => return Err("Use launcher entries, status, or run ID LAYOUT SCREEN".into()),
    }
    Ok(())
}
