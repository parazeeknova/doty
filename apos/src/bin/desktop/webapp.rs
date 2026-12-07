use super::{Result, config_home, home, lock, menu, notify, text};
use apos::state_file::atomic_write;
use std::fs;
use std::io::{self, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use tempfile::NamedTempFile;
use url::Url;

const URL_KEY: &str = "X-Apos-WebApp-URL=";
const PROFILE_KEY: &str = "X-Apos-WebApp-Profile=";
const PRESET_KEY: &str = "X-Apos-WebApp-Preset=";
const LEGACY_URL_KEY: &str = "X-Wabi-WebApp-URL=";
const LEGACY_PROFILE_KEY: &str = "X-Wabi-WebApp-Profile=";
const LEGACY_PRESET_KEY: &str = "X-Wabi-WebApp-Preset=";

struct Preset {
    key: &'static str,
    name: &'static str,
    url: &'static str,
    icon: &'static str,
    icon_svg: &'static str,
    autostart: bool,
}

const PRESETS: &[Preset] = &[
    Preset {
        key: "chatgpt",
        name: "ChatGPT",
        url: "https://chatgpt.com/",
        icon: "apos-webapp-chatgpt",
        icon_svg: include_str!("icons/apos-webapp-chatgpt.svg"),
        autostart: false,
    },
    Preset {
        key: "whatsapp",
        name: "WhatsApp",
        url: "https://web.whatsapp.com/",
        icon: "apos-webapp-whatsapp",
        icon_svg: include_str!("icons/apos-webapp-whatsapp.svg"),
        autostart: true,
    },
    Preset {
        key: "gemini",
        name: "Gemini",
        url: "https://gemini.google.com/",
        icon: "apos-webapp-gemini",
        icon_svg: include_str!("icons/apos-webapp-gemini.svg"),
        autostart: false,
    },
    Preset {
        key: "x",
        name: "X",
        url: "https://x.com/",
        icon: "apos-webapp-x",
        icon_svg: include_str!("icons/apos-webapp-x.svg"),
        autostart: false,
    },
    Preset {
        key: "youtube-music",
        name: "YouTube Music",
        url: "https://music.youtube.com/",
        icon: "apos-webapp-youtube-music",
        icon_svg: include_str!("icons/apos-webapp-youtube-music.svg"),
        autostart: false,
    },
];

fn is_tray_app(key: &str) -> bool {
    matches!(key, "whatsapp" | "youtube-music")
}

fn absolute_env(key: &str) -> Option<PathBuf> {
    std::env::var_os(key)
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
}

fn data_home() -> PathBuf {
    absolute_env("XDG_DATA_HOME").unwrap_or_else(|| home().join(".local/share"))
}

fn applications() -> PathBuf {
    data_home().join("applications")
}

fn preset_icons_dir() -> PathBuf {
    data_home().join("icons/hicolor/scalable/apps")
}

fn ensure_preset_icon(icons_dir: &Path, app: &Preset) -> Result {
    let icon_path = icons_dir.join(format!("{}.svg", app.icon));
    let existing = fs::read_to_string(&icon_path).ok();
    if existing.as_deref() != Some(app.icon_svg) {
        atomic_write(&icon_path, app.icon_svg.as_bytes())?;
    }
    Ok(())
}

fn web_url(input: &str) -> Result<Url> {
    let input = input.trim();
    if input.is_empty() || input.contains(char::is_whitespace) || input.contains('\\') {
        return Err("Enter a web URL without spaces or backslashes".into());
    }
    let url = match Url::parse(input) {
        Ok(url) if matches!(url.scheme(), "http" | "https") => url,
        Ok(url) if url.cannot_be_a_base() && has_schemeless_port(input) => {
            Url::parse(&format!("https://{input}"))?
        }
        Err(url::ParseError::RelativeUrlWithoutBase) => Url::parse(&format!("https://{input}"))?,
        Ok(_) => return Err("Web apps require an HTTP or HTTPS URL".into()),
        Err(error) => return Err(error.into()),
    };
    if !matches!(url.scheme(), "http" | "https")
        || !url.has_host()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err("Web apps require an HTTP or HTTPS URL without embedded credentials".into());
    }
    Ok(url)
}

fn has_schemeless_port(input: &str) -> bool {
    input
        .split(['/', '?', '#'])
        .next()
        .and_then(|authority| authority.split_once(':'))
        .is_some_and(|(host, port)| {
            (host.contains('.') || host == "localhost") && port.parse::<u16>().is_ok()
        })
}

fn valid_profile(profile: &str) -> bool {
    !profile.is_empty()
        && !profile.starts_with('.')
        && profile.trim() == profile
        && profile
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b" ._-".contains(&byte))
}

fn last_profile() -> String {
    let config_root = absolute_env("CHROME_CONFIG_HOME").unwrap_or_else(config_home);
    let directory = absolute_env("CHROME_USER_DATA_DIR").unwrap_or_else(|| {
        let webapps_dir = config_root.join("net.imput.helium-webapps");
        if webapps_dir.join("Local State").is_file() {
            webapps_dir
        } else {
            config_root.join("net.imput.helium")
        }
    });
    apos::read_json::<serde_json::Value>(&directory.join("Local State"))
        .and_then(|value| value["profile"]["last_used"].as_str().map(str::to_owned))
        .filter(|profile| valid_profile(profile) && directory.join(profile).is_dir())
        .unwrap_or_else(|| "Default".into())
}

fn desktop_id(url: &Url, profile: &str) -> String {
    // Chromium derives the URL-app ID from its canonical host and path.
    // Query, fragment, scheme, and port do not distinguish its app windows.
    format!(
        "chrome-{}_{}-{profile}",
        url.host_str().unwrap(),
        url.path()
    )
    .replace([' ', '/', '\\', ':', '*', '?', '"', '<', '>', '|'], "_")
}

fn entry_path(directory: &Path, id: &str) -> Result<PathBuf> {
    if !id.starts_with("chrome-")
        || id.len() > 245
        || !id
            .bytes()
            .all(|byte| byte.is_ascii_graphic() && !b"/\\".contains(&byte))
    {
        return Err("The Helium window ID is unsuitable for a desktop filename".into());
    }
    Ok(directory.join(format!("{id}.desktop")))
}

fn desktop_string(value: &str) -> String {
    value
        .replace('\\', "\\\\")
        .replace('\n', "\\n")
        .replace('\r', "\\r")
        .replace('\t', "\\t")
}

fn desktop_exec_arg(value: &str) -> String {
    let mut quoted = String::from("\"");
    for character in value.chars() {
        match character {
            '"' | '`' | '$' | '\\' => quoted.push('\\'),
            '%' => quoted.push('%'),
            _ => {}
        }
        quoted.push(character);
    }
    quoted.push('"');
    quoted
}

fn field<'a>(entry: &'a str, key: &str) -> Option<&'a str> {
    entry.lines().find_map(|line| line.strip_prefix(key))
}

fn field_any<'a>(entry: &'a str, primary: &str, legacy: &str) -> Option<&'a str> {
    field(entry, primary).or_else(|| field(entry, legacy))
}

fn registered(entry: &str) -> Result<(Url, &str)> {
    let url = web_url(
        field_any(entry, URL_KEY, LEGACY_URL_KEY)
            .ok_or("This desktop entry is not a Apostrophe web app")?,
    )?;
    let profile = field_any(entry, PROFILE_KEY, LEGACY_PROFILE_KEY)
        .filter(|profile| valid_profile(profile))
        .ok_or("The installed web app has an invalid Helium profile")?;
    Ok((url, profile))
}

fn launch(url: &Url, profile: Option<&str>) -> Result {
    let error = helium(url, profile).exec();
    Err(format!("Could not start Helium: {error}").into())
}

fn helium(url: &Url, profile: Option<&str>) -> Command {
    let mut command = Command::new("helium");
    if let Some(profile) = profile {
        command.arg(format!("--profile-directory={profile}"));
    }
    command.arg(format!("--app={url}"));
    command
}

fn browser_exec(url: &Url, profile: &str) -> String {
    format!(
        "helium {} {}",
        desktop_exec_arg(&format!("--profile-directory={profile}")),
        desktop_exec_arg(&format!("--app={url}"))
    )
}

fn desktop_entry(
    name: &str,
    url: &Url,
    profile: &str,
    id: &str,
    icon: &str,
    preset: Option<&Preset>,
) -> String {
    let exec = preset.map_or_else(
        || browser_exec(url, profile),
        |app| format!("apos webapp preset {}", app.key),
    );
    let mut entry = format!(
        "[Desktop Entry]\nType=Application\nName={}\nExec={}\nIcon={}\nTerminal=false\nCategories=Network;\nStartupNotify=true\nStartupWMClass={id}\n{URL_KEY}{url}\n{PROFILE_KEY}{profile}\n",
        desktop_string(name),
        desktop_string(&exec),
        desktop_string(icon)
    );
    if let Some(app) = preset {
        entry.push_str(&format!("{PRESET_KEY}{}\n", app.key));
    }
    entry
}

fn fetch_icon(url: &Url, icon: &Path) -> Result<bool> {
    let source = NamedTempFile::new()?;
    let preview = NamedTempFile::new_in(icon.parent().unwrap())?;
    let origin = url.origin().ascii_serialization();
    for candidate in ["apple-touch-icon.png", "favicon.ico"] {
        let status = Command::new("curl")
            .args([
                "--fail",
                "--silent",
                "--location",
                "--max-redirs",
                "3",
                "--proto",
                "=http,https",
                "--proto-redir",
                "=http,https",
                "--max-time",
                "4",
                "--max-filesize",
                "2097152",
                "--output",
            ])
            .arg(source.path())
            .arg(format!("{origin}/{candidate}"))
            .status()?;
        if !status.success() {
            continue;
        }
        let mime = text(
            Command::new("file")
                .args(["-b", "--mime-type"])
                .arg(source.path()),
        )?;
        let format = match mime.as_str() {
            "image/png" => "png",
            "image/vnd.microsoft.icon" | "image/x-icon" => "ico",
            "image/jpeg" => "jpeg",
            "image/webp" => "webp",
            _ => continue,
        };
        let status = Command::new("magick")
            .args(["-limit", "time", "3", "-limit", "area", "16777216"])
            .arg(format!("{format}:{}[0]", source.path().display()))
            .args(["-thumbnail", "256x256>"])
            .arg(format!("png:{}", preview.path().display()))
            .stderr(Stdio::null())
            .status()?;
        if status.success() {
            preview.persist_noclobber(icon)?;
            return Ok(true);
        }
    }
    Ok(false)
}

fn install(name: &str, url: &Url) -> Result<String> {
    let name = name.trim();
    if name.is_empty() || name.len() > 128 || name.contains(char::is_control) {
        return Err("Enter an app name of up to 128 bytes without control characters".into());
    }
    let guard = lock("webapps")?;
    guard.lock()?;
    let profile = last_profile();
    let id = desktop_id(url, &profile);
    let directory = applications();
    let desktop = entry_path(&directory, &id)?;
    if desktop.exists() {
        return Err(format!(
            "A launcher already exists for {id}. Helium groups apps by host, path and profile."
        )
        .into());
    }

    let icon_dir = directory.join("icons");
    fs::create_dir_all(&icon_dir)?;
    let icon = icon_dir.join(format!("{id}.png"));
    let mut entry = NamedTempFile::new_in(&directory)?;
    let has_icon = fetch_icon(url, &icon).unwrap_or(false);
    let icon_value = if has_icon {
        icon.to_string_lossy()
    } else {
        "web-browser".into()
    };
    let contents = desktop_entry(name, url, &profile, &id, &icon_value, None);
    let result = entry.write_all(contents.as_bytes()).and_then(|()| {
        entry
            .persist_noclobber(&desktop)
            .map(|_| ())
            .map_err(|error| error.error)
    });
    if result.is_err() && has_icon {
        let _ = fs::remove_file(icon);
    }
    result?;
    Ok(id)
}

fn autostart_dir() -> PathBuf {
    config_home().join("autostart")
}

fn autostart_entry(entry: &str) -> Result<String> {
    let (url, profile) = registered(entry)?;
    let Some(key) = field_any(entry, PRESET_KEY, LEGACY_PRESET_KEY) else {
        return Ok(entry.to_owned());
    };
    let tray = is_tray_app(key);
    let exec = if tray {
        format!("apos webapp preset {key} --background")
    } else {
        desktop_string(&browser_exec(&url, profile))
    };
    Ok(entry
        .lines()
        .map(|line| {
            if line.starts_with("Exec=") {
                format!("Exec={exec}\n")
            } else if tray && line.starts_with("StartupNotify=") {
                "StartupNotify=false\n".into()
            } else {
                format!("{line}\n")
            }
        })
        .collect())
}

fn set_autostart(id: &str, enabled: bool) -> Result {
    let guard = lock("webapps")?;
    guard.lock()?;
    let entry = fs::read_to_string(entry_path(&applications(), id)?)?;
    registered(&entry)?;
    let path = entry_path(&autostart_dir(), id)?;
    match fs::read_to_string(&path) {
        Ok(existing) => {
            registered(&existing)?;
            if !enabled {
                fs::remove_file(&path)?;
            }
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    if enabled {
        atomic_write(&path, autostart_entry(&entry)?.as_bytes())?;
    }
    if std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_some() {
        // Regenerate units for the next graphical login, including lingering user managers.
        let _ = Command::new("systemctl")
            .args(["--user", "daemon-reload"])
            .status();
    }
    Ok(())
}

fn installed_preset(directory: &Path, key: &str) -> Result<Option<(PathBuf, String)>> {
    let files = match fs::read_dir(directory) {
        Ok(files) => files,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    for file in files.flatten() {
        let path = file.path();
        if path.extension().is_some_and(|ext| ext == "desktop")
            && let Ok(entry) = fs::read_to_string(&path)
            && field_any(&entry, PRESET_KEY, LEGACY_PRESET_KEY) == Some(key)
        {
            return Ok(Some((path, entry)));
        }
    }
    Ok(None)
}

fn install_defaults() -> Result {
    let guard = lock("webapps")?;
    guard.lock()?;
    let directory = applications();
    let icons_dir = preset_icons_dir();
    let default_profile = last_profile();
    for app in PRESETS {
        ensure_preset_icon(&icons_dir, app)?;
        let url = web_url(app.url)?;
        let installed = installed_preset(&directory, app.key)?;
        let old_profile = installed
            .as_ref()
            .map(|(_, entry)| registered(entry))
            .transpose()?;
        let profile = old_profile
            .as_ref()
            .map_or(default_profile.as_str(), |(_, profile)| *profile);
        let id = desktop_id(&url, profile);
        let path = entry_path(&directory, &id)?;
        let previous = match fs::read_to_string(&path) {
            Ok(entry) if registered(&entry).is_ok_and(|(existing, _)| existing == url) => {
                Some(entry)
            }
            Ok(_) => {
                eprintln!("Kept the existing launcher at {}", path.display());
                continue;
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => None,
            Err(error) => return Err(error.into()),
        };
        let entry = desktop_entry(app.name, &url, profile, &id, app.icon, Some(app));
        let startup = entry_path(&autostart_dir(), &id)?;
        let first_install = installed.is_none();
        if app.autostart && first_install && !startup.exists() {
            atomic_write(&startup, autostart_entry(&entry)?.as_bytes())?;
        } else if let Ok(old) = fs::read_to_string(&startup)
            && registered(&old).is_ok_and(|(existing, _)| existing == url)
        {
            let startup_entry = autostart_entry(&entry)?;
            if old != startup_entry {
                atomic_write(&startup, startup_entry.as_bytes())?;
            }
        }
        if previous.as_deref() != Some(&entry) {
            atomic_write(&path, entry.as_bytes())?;
        }
    }
    Ok(())
}

fn hypr_json(command: &str) -> Result<serde_json::Value> {
    Ok(serde_json::from_str(&text(
        Command::new("hyprctl").args(["-j", command]),
    )?)?)
}

fn hypr_dispatch(expression: &str) -> Result {
    let response = text(Command::new("hyprctl").args(["dispatch", expression]))?;
    if response == "ok" {
        Ok(())
    } else {
        Err(response.into())
    }
}

fn app_window(id: &str) -> Result<Option<serde_json::Value>> {
    let clients = hypr_json("clients")?;
    Ok(clients
        .as_array()
        .and_then(|windows| {
            windows
                .iter()
                .find(|window| window["mapped"] == true && window["class"].as_str() == Some(id))
        })
        .cloned())
}

fn show_window(window: &serde_json::Value) -> Result {
    let address = window["address"]
        .as_str()
        .filter(|address| {
            address.strip_prefix("0x").is_some_and(|hex| {
                !hex.is_empty() && hex.bytes().all(|byte| byte.is_ascii_hexdigit())
            })
        })
        .ok_or("Hyprland returned an invalid window address")?;
    hypr_dispatch(&format!(
        "hl.dsp.focus({{ window = \"address:{address}\" }})"
    ))
}

fn open_preset(key: &str, background: bool) -> Result {
    let app = PRESETS
        .iter()
        .find(|app| app.key == key)
        .ok_or("Unknown default web app")?;
    if background && !is_tray_app(key) {
        return Err("Only the tray web apps can start in the background".into());
    }
    let installed = installed_preset(&applications(), key)?;
    let fallback_profile;
    let (url, profile) = if let Some((_, entry)) = &installed {
        registered(entry)?
    } else {
        fallback_profile = last_profile();
        (web_url(app.url)?, fallback_profile.as_str())
    };
    if is_tray_app(key) {
        let mut host = Command::new("apos-webapp");
        host.args([key, profile]);
        if background {
            host.arg("--background");
        }
        let error = host.exec();
        return Err(format!("Could not start {}: {error}", app.name).into());
    }
    if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_none() {
        return launch(&url, Some(profile));
    }
    let id = desktop_id(&url, profile);
    if let Some(window) = app_window(&id)? {
        return show_window(&window);
    }
    launch(&url, Some(profile))
}

fn choose_autostart() -> Result {
    let mut entries = Vec::new();
    if let Ok(files) = fs::read_dir(applications()) {
        for file in files.flatten() {
            let path = file.path();
            if path.extension().is_some_and(|ext| ext == "desktop")
                && let Ok(entry) = fs::read_to_string(&path)
                && let Ok((_, profile)) = registered(&entry)
                && let Some(id) = path.file_stem().and_then(|id| id.to_str())
                && let Ok(autostart) = entry_path(&autostart_dir(), id)
            {
                let enabled = autostart.exists();
                let action = if enabled { "Disable" } else { "Enable" };
                let name = field(&entry, "Name=").unwrap_or(id).replace("\\\\", "\\");
                entries.push((
                    format!("{action}  {name} ({profile})"),
                    id.to_owned(),
                    !enabled,
                ));
            }
        }
    }
    entries.sort();
    if entries.is_empty() {
        return Err("Install a web app first".into());
    }
    let labels = entries
        .iter()
        .map(|entry| entry.0.as_str())
        .collect::<Vec<_>>();
    if let Some(index) = menu::select("Web app autostart", &labels)? {
        let (_, id, enabled) = &entries[index];
        set_autostart(id, *enabled)?;
        notify(
            "Web app autostart",
            if *enabled {
                "Enabled for the next login"
            } else {
                "Disabled"
            },
        );
    }
    Ok(())
}

fn install_interactive() -> Result {
    let Some(form) = menu::dialog(Command::new("zenity").args([
        "--forms",
        "--title=Install web app",
        "--text=Open a website in its own Helium window",
        "--add-entry=Name",
        "--add-entry=Website URL",
        "--separator=\u{1f}",
    ]))?
    else {
        return Ok(());
    };
    let (name, url) = form
        .split_once('\u{1f}')
        .ok_or("Enter a name and website URL")?;
    install(name, &web_url(url)?)?;
    notify(
        "Web app installed",
        &format!("Find {} in Meta+Q", name.trim()),
    );
    Ok(())
}

pub(super) fn run(args: &[String]) -> Result {
    match args {
        [action, url] if action == "launch" => launch(&web_url(url)?, None),
        [action, id] if action == "open" => {
            let entry = fs::read_to_string(entry_path(&applications(), id)?)?;
            if let Some(key) = field_any(&entry, PRESET_KEY, LEGACY_PRESET_KEY) {
                return open_preset(key, false);
            }
            let (url, profile) = registered(&entry)?;
            if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
                && let Some(window) = app_window(&desktop_id(&url, profile))?
            {
                return show_window(&window);
            }
            launch(&url, Some(profile))
        }
        [action, key] if action == "preset" => open_preset(key, false),
        [action, key, flag] if action == "preset" && flag == "--background" => {
            open_preset(key, true)
        }
        [action] if action == "defaults" => install_defaults(),
        [action] if action == "install" => install_interactive(),
        [action, name, url, flags @ ..] if action == "install" && (flags.is_empty() || flags == ["--autostart"]) => {
            let id = install(name, &web_url(url)?)?;
            println!("{id}");
            if !flags.is_empty() {
                set_autostart(&id, true)?;
            }
            Ok(())
        }
        [action] if action == "autostart" => choose_autostart(),
        [action, id, state] if action == "autostart" && matches!(state.as_str(), "on" | "off") => {
            set_autostart(id, state == "on")
        }
        _ => Err("Use webapp launch URL, install [NAME URL], open DESKTOP_ID, or autostart [DESKTOP_ID on|off]".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_http_s_without_credentials_can_launch() {
        assert_eq!(
            web_url("EXAMPLE.com:8443").unwrap().as_str(),
            "https://example.com:8443/"
        );
        for url in [
            "javascript:alert(1)",
            "data:text/html,app",
            "file:/etc/passwd",
            "https://name:secret@example.com",
            "example.com/a b",
            "https://example.com/\nExec=other",
        ] {
            assert!(web_url(url).is_err(), "{url}");
        }
    }

    #[test]
    fn window_ids_match_helium_host_path_and_profile() {
        let home = web_url("https://web.whatsapp.com/?lang=en#new").unwrap();
        assert_eq!(
            desktop_id(&home, "Default"),
            "chrome-web.whatsapp.com__-Default"
        );
        let nested = web_url("http://localhost:19876/Test/A%20B?q=x").unwrap();
        let id = desktop_id(&nested, "Profile 1");
        assert_eq!(id, "chrome-localhost__Test_A%20B-Profile_1");
        assert!(entry_path(Path::new("/tmp"), "chrome-../../other").is_err());
    }

    #[test]
    fn preset_icons_install_named_svg_assets() {
        let dir = tempfile::tempdir().unwrap();
        for app in PRESETS {
            ensure_preset_icon(dir.path(), app).unwrap();
            let svg = fs::read_to_string(dir.path().join(format!("{}.svg", app.icon))).unwrap();
            assert!(svg.contains("<svg"), "{}", app.key);
            assert!(app.icon.starts_with("apos-webapp-"), "{}", app.key);
        }
    }

    #[test]
    fn legacy_wabi_entries_are_recognized_for_migration() {
        let legacy = "\
[Desktop Entry]
Type=Application
Name=WhatsApp
Exec=wabi-desktop webapp preset whatsapp --background
Icon=wabi-webapp-whatsapp
Terminal=false
Categories=Network;
StartupNotify=false
StartupWMClass=chrome-web.whatsapp.com__-Default
X-Wabi-WebApp-URL=https://web.whatsapp.com/
X-Wabi-WebApp-Profile=Default
X-Wabi-WebApp-Preset=whatsapp
";
        let (url, profile) = registered(legacy).unwrap();
        assert_eq!(url.as_str(), "https://web.whatsapp.com/");
        assert_eq!(profile, "Default");
        assert_eq!(
            field_any(legacy, PRESET_KEY, LEGACY_PRESET_KEY),
            Some("whatsapp")
        );
        let migrated = autostart_entry(legacy).unwrap();
        assert!(migrated.contains("Exec=apos webapp preset whatsapp --background"));
    }
}
