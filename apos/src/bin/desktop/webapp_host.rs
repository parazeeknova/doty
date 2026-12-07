use ksni::blocking::TrayMethods;
use ksni::menu::StandardItem;
use std::fs::{self, File, TryLockError};
use std::io;
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::net::UnixDatagram;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{Duration, Instant};

type Result<T = ()> = std::result::Result<T, Box<dyn std::error::Error>>;

struct App {
    key: &'static str,
    title: &'static str,
    host: &'static str,
}

const APPS: &[App] = &[
    App {
        key: "whatsapp",
        title: "WhatsApp",
        host: "web.whatsapp.com",
    },
    App {
        key: "youtube-music",
        title: "YouTube Music",
        host: "music.youtube.com",
    },
];

struct AppTray {
    app: &'static App,
    control: PathBuf,
}

impl ksni::Tray for AppTray {
    fn id(&self) -> String {
        format!("apos-{}", self.app.key)
    }

    fn title(&self) -> String {
        self.app.title.into()
    }

    fn icon_name(&self) -> String {
        self.app.key.into()
    }

    fn activate(&mut self, _: i32, _: i32) {
        let _ = send(&self.control, b"show");
    }

    fn menu(&self) -> Vec<ksni::MenuItem<Self>> {
        [("Open", b"show"), ("Quit", b"quit")]
            .into_iter()
            .map(|(label, action)| {
                StandardItem {
                    label: format!("{label} {}", self.app.title),
                    activate: Box::new(move |tray: &mut Self| {
                        let _ = send(&tray.control, action);
                    }),
                    ..Default::default()
                }
                .into()
            })
            .collect()
    }
}

fn send(path: &Path, action: &[u8]) -> io::Result<()> {
    UnixDatagram::unbound()?.send_to(action, path)?;
    Ok(())
}

struct Control {
    path: PathBuf,
    socket: UnixDatagram,
}

impl Control {
    fn bind(path: PathBuf) -> io::Result<Self> {
        match fs::remove_file(&path) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        let socket = UnixDatagram::bind(&path)?;
        socket.set_read_timeout(Some(Duration::from_secs(1)))?;
        Ok(Self { path, socket })
    }
}

impl Drop for Control {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

fn hyprctl(args: &[&str]) -> Result<String> {
    let reply = Command::new("hyprctl").args(args).output()?;
    if !reply.status.success() {
        return Err(String::from_utf8_lossy(&reply.stderr)
            .trim()
            .to_owned()
            .into());
    }
    Ok(String::from_utf8(reply.stdout)?.trim().into())
}

fn window(action: &str, id: &str) -> Result<String> {
    hyprctl(&["aposwebapp", action, id])
}

fn focus_address(address: &str) -> Result {
    let normalized = address.strip_prefix("0x").unwrap_or(address);
    if normalized.is_empty() || !normalized.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(format!("Hyprland returned an invalid window address: {address}").into());
    }
    let reply = hyprctl(&[
        "dispatch",
        &format!("hl.dsp.focus({{ window = \"address:0x{normalized}\" }})"),
    ])?;
    if reply != "ok" {
        return Err(reply.into());
    }
    Ok(())
}

fn show(id: &str) -> Result {
    let address = window("show", id)?;
    focus_address(&address)
}

fn existing_window_address(id: &str) -> Option<String> {
    let raw = hyprctl(&["-j", "clients"]).ok()?;
    let clients: serde_json::Value = serde_json::from_str(&raw).ok()?;
    clients
        .as_array()?
        .iter()
        .find(|client| {
            client["mapped"] == true
                && (client["class"].as_str() == Some(id)
                    || client["initialClass"].as_str() == Some(id))
        })
        .and_then(|client| client["address"].as_str())
        .map(str::to_owned)
}

fn wait_for_controller(background: bool) -> bool {
    let timeout = if background {
        Duration::from_secs(15)
    } else if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some() {
        Duration::from_secs(2)
    } else {
        Duration::ZERO
    };
    let deadline = Instant::now() + timeout;
    loop {
        if matches!(hyprctl(&["aposwebapp", "ping"]).as_deref(), Ok("ok")) {
            return true;
        }
        if Instant::now() >= deadline {
            return false;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
}

fn run(app: &'static App, profile: &str, background: bool) -> Result {
    let mut browser = Command::new("helium");
    browser
        .arg(format!("--profile-directory={profile}"))
        .arg(format!("--app=https://{}/", app.host));

    let dir = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").ok_or("Missing XDG_RUNTIME_DIR")?)
        .join("apos");
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&dir)?;
    let lock = File::options()
        .write(true)
        .create(true)
        .truncate(false)
        .open(dir.join(format!("tray-{}.lock", app.key)))?;
    let socket = dir.join(format!("tray-{}.sock", app.key));
    // A concurrent launcher may still be initializing or binding its control socket.
    for attempt in 0..=100 {
        match lock.try_lock() {
            Ok(()) => break,
            Err(TryLockError::WouldBlock) => {
                if background {
                    return Ok(());
                }
                match send(&socket, b"show") {
                    Ok(()) => return Ok(()),
                    Err(error)
                        if matches!(
                            error.kind(),
                            io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
                        ) =>
                    {
                        if attempt == 100 {
                            return Err(error.into());
                        }
                        std::thread::sleep(Duration::from_millis(50));
                    }
                    Err(error) => return Err(error.into()),
                }
            }
            Err(error) => return Err(error.into()),
        }
    }

    let id = format!("chrome-{}__-{}", app.host, profile.replace(' ', "_"));
    if !wait_for_controller(background) {
        if background {
            return Err("The Hyprland web app controller is unavailable".into());
        }
        if let Some(address) = existing_window_address(&id) {
            return focus_address(&address);
        }
        return Err(browser.exec().into());
    }

    let control = Control::bind(socket)?;
    let _tray = AppTray {
        app,
        control: control.path.clone(),
    }
    .assume_sni_available(true)
    .spawn()?;
    let prepare = if background {
        "prepare-hidden"
    } else {
        "prepare"
    };
    let reply = window(prepare, &id)?;
    if reply != "ok" {
        return Err(reply.into());
    }

    let mut child = None;
    if window("status", &id)? != "ok" {
        if existing_window_address(&id).is_some() {
            let _ = window(prepare, &id)?;
        } else {
            // The shared Helium process must outlive the tray service's cgroup.
            child = Some(
                Command::new("uwsm")
                    .args(["app", "--", "helium"])
                    .args(browser.get_args())
                    .spawn()?,
            );
            let deadline = Instant::now() + Duration::from_secs(25);
            while window("status", &id)? != "ok" {
                if let Some(status) = child.as_mut().unwrap().try_wait()?
                    && !status.success()
                {
                    return Err(format!("Helium exited with {status}").into());
                }
                if Instant::now() >= deadline {
                    return Err("Helium did not open the app window".into());
                }
                std::thread::sleep(Duration::from_millis(200));
            }
        }
    }
    if !background {
        show(&id)?;
    }

    let mut action = [0; 8];
    loop {
        match control.socket.recv(&mut action) {
            Ok(size) if &action[..size] == b"show" => {
                if let Err(error) = show(&id) {
                    eprintln!("{}: {error}", app.title);
                }
            }
            Ok(size) if &action[..size] == b"quit" => {
                let _ = window("quit", &id);
            }
            Ok(_) => {}
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                ) => {}
            Err(error) => return Err(error.into()),
        }
        if let Some(child) = child.as_mut() {
            let _ = child.try_wait()?;
        }
        if window("status", &id)? != "ok" {
            if existing_window_address(&id).is_some() {
                let _ = window("prepare", &id);
                continue;
            }
            return Ok(());
        }
    }
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let (app, profile, background) = match args.as_slice() {
        [app, profile] => (app, profile, false),
        [app, profile, option] if option == "--background" => (app, profile, true),
        _ => {
            eprintln!("Usage: apos-webapp whatsapp|youtube-music PROFILE [--background]");
            return ExitCode::FAILURE;
        }
    };
    let Some(app) = APPS.iter().find(|candidate| candidate.key == app) else {
        eprintln!("Unknown tray web app");
        return ExitCode::FAILURE;
    };
    match run(app, profile, background) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{}: {error}", app.title);
            ExitCode::FAILURE
        }
    }
}
