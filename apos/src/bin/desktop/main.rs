mod capture;
mod clipboard;
mod launcher;
mod media_status;
mod menu;
mod record;
mod transcode;
mod viewer;
mod webapp;

use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::DirBuilderExt;
use std::os::unix::net::UnixDatagram;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

type Result<T = ()> = std::result::Result<T, Box<dyn std::error::Error>>;

static INTERRUPTED: AtomicBool = AtomicBool::new(false);

extern "C" fn interrupt(_: libc::c_int) {
    INTERRUPTED.store(true, Ordering::Relaxed);
}

fn handle_interrupts() -> Result {
    let mut action = unsafe { std::mem::zeroed::<libc::sigaction>() };
    action.sa_sigaction = interrupt as *const () as libc::sighandler_t;
    for signal in [libc::SIGINT, libc::SIGTERM] {
        // The handler only flips a lock-free flag. Long-running loops own cleanup.
        if unsafe { libc::sigaction(signal, &action, std::ptr::null_mut()) } != 0 {
            return Err(io::Error::last_os_error().into());
        }
    }
    Ok(())
}

fn interrupted() -> bool {
    INTERRUPTED.load(Ordering::Relaxed)
}

fn home() -> PathBuf {
    std::env::home_dir().expect("No home directory")
}

fn config_home() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME").map_or_else(|| home().join(".config"), PathBuf::from)
}

fn private_dir(path: PathBuf) -> Result<PathBuf> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&path)?;
    Ok(path)
}

fn runtime() -> Result<PathBuf> {
    private_dir(std::env::var_os("XDG_RUNTIME_DIR").map_or_else(
        || home().join(".local/state/apos/runtime"),
        |dir| PathBuf::from(dir).join("apos"),
    ))
}

fn lock(name: &str) -> Result<File> {
    Ok(OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(runtime()?.join(format!("{name}.lock")))?)
}

struct Control {
    socket: UnixDatagram,
    path: PathBuf,
}

impl Control {
    fn bind(name: &str) -> Result<Self> {
        let path = runtime()?.join(format!("{name}.sock"));
        match fs::remove_file(&path) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        let socket = UnixDatagram::bind(&path)?;
        socket.set_nonblocking(true)?;
        Ok(Self { socket, path })
    }

    fn message(&self) -> Option<String> {
        let mut buffer = [0; 64];
        let count = self.socket.recv(&mut buffer).ok()?;
        std::str::from_utf8(&buffer[..count])
            .ok()
            .map(str::to_owned)
    }
}

impl Drop for Control {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

fn send_control(name: &str, message: &str) -> Result {
    let socket = UnixDatagram::unbound()?;
    socket.set_nonblocking(true)?;
    let path = runtime()?.join(format!("{name}.sock"));
    match socket.send_to(message.as_bytes(), path) {
        Ok(_) => Ok(()),
        Err(error)
            if matches!(
                error.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) =>
        {
            Ok(())
        }
        Err(error) => Err(error.into()),
    }
}

struct Running(Child);

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn bytes(command: &mut Command) -> Result<Vec<u8>> {
    let output = command.output()?;
    if !output.status.success() {
        return Err(format!(
            "{} failed ({}) {}",
            command.get_program().to_string_lossy(),
            output.status,
            String::from_utf8_lossy(&output.stderr).trim(),
        )
        .into());
    }
    Ok(output.stdout)
}

fn text(command: &mut Command) -> Result<String> {
    Ok(String::from_utf8(bytes(command)?)?.trim().into())
}

fn with_input(command: &mut Command, input: &[u8]) -> Result<std::process::Output> {
    let mut child = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let mut stdin = child.stdin.take().unwrap();
    let (write_result, output) = std::thread::scope(|scope| {
        let writer = scope.spawn(move || stdin.write_all(input));
        let output = child.wait_with_output();
        (writer.join().unwrap(), output)
    });
    let output = output?;
    if let Err(error) = write_result
        && error.kind() != io::ErrorKind::BrokenPipe
    {
        return Err(error.into());
    }
    Ok(output)
}

fn copy(data: &[u8], mime: &str, sensitive: bool) -> Result {
    let mut command = Command::new("wl-copy");
    command
        .args(["--type", mime])
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if sensitive {
        command.arg("--sensitive");
    }
    let mut child = command.stdin(Stdio::piped()).spawn()?;
    let wrote = child.stdin.take().unwrap().write_all(data);
    let status = child.wait()?;
    wrote?;
    if !status.success() {
        return Err("Could not set the Wayland clipboard".into());
    }
    Ok(())
}

fn notify(title: &str, body: &str) {
    send_notification(title, body, "2200", &[]);
}

fn send_notification(title: &str, body: &str, timeout_ms: &str, hints: &[String]) {
    if let Ok(mut child) = Command::new("notify-send")
        .args(["-a", "Apostrophe", "-t", timeout_ms])
        .args(hints.iter().map(|hint| format!("--hint={hint}")))
        .args(["--", title, body])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        std::thread::spawn(move || {
            let _ = child.wait();
        });
    }
}

fn filename(prefix: &str, ext: &str) -> Result<String> {
    let stamp = text(Command::new("date").arg("+%Y-%m-%d_%H.%M.%S.%N"))?;
    Ok(format!("{prefix}_{stamp}.{ext}"))
}

fn mime(path: &Path) -> Result<String> {
    text(
        Command::new("file")
            .args(["-b", "--mime-type", "--"])
            .arg(path),
    )
}

fn media_dir(key: &str, fallback: &str) -> PathBuf {
    let path = config_home().join("quickshell/media_popup/settings.json");
    fs::read(path)
        .ok()
        .and_then(|data| serde_json::from_slice::<serde_json::Value>(&data).ok())
        .and_then(|data| {
            data[key]
                .as_str()
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
        })
        .unwrap_or_else(|| home().join("Pictures").join(fallback))
}

fn register_asset(kind: &str, path: &Path) -> Result {
    let connection = apos::media_db::open()?;
    apos::media_db::add_asset(&connection, kind, &path.to_string_lossy())?;
    media_ping();
    Ok(())
}

fn media_ping() {
    let _ = fs::write(
        config_home().join("quickshell/media_popup/ping.txt"),
        format!("{:?}\n", SystemTime::now().duration_since(UNIX_EPOCH)),
    );
}

fn dispatch(args: &[String]) -> Result {
    let (action, args) = args
        .split_first()
        .map_or(("menu", &[][..]), |(action, args)| (action.as_str(), args));
    match action {
        "capture" => {
            if !matches!(args.first().map(String::as_str), Some("picker")) {
                handle_interrupts()?;
            }
            capture::run(args)
        }
        "clipboard" => clipboard::run(args),
        "record" => {
            if args.first().is_some_and(|action| action == "start") {
                handle_interrupts()?;
            }
            record::run(args)
        }
        "media-status" => {
            if media_status::run(args) == 0 {
                Ok(())
            } else {
                Err("Media command failed".into())
            }
        }
        "menu" => menu::run(args),
        "launcher" => launcher::run(args),
        "files" => match args {
            [action] if action == "refresh" => {
                println!("{}", apos::file_search::refresh(false)?);
                Ok(())
            }
            [action, query] if action == "search" => {
                println!(
                    "{}",
                    serde_json::to_string(&apos::file_search::search(query)?)?
                );
                Ok(())
            }
            _ => Err("Use files refresh or files search QUERY".into()),
        },
        "transcode" => transcode::run(args),
        "view" => viewer::run(args),
        "webapp" => webapp::run(args),
        "help" | "--help" | "-h" => {
            println!("{}", include_str!("usage.txt"));
            Ok(())
        }
        "version" | "--version" | "-V" => {
            println!("apos-desktop {}", env!("CARGO_PKG_VERSION"));
            Ok(())
        }
        _ => Err(format!("Unknown command {action}. Run apos --help").into()),
    }
}

fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if let Err(error) = dispatch(&args) {
        eprintln!("apos: {error}");
        let quiet = matches!(args.first().map(String::as_str), Some("media-status"))
            || matches!(args.as_slice(), [domain, action, ..] if
                (domain == "clipboard" && ["list", "previews", "decode", "watch"].contains(&action.as_str()))
                || (domain == "menu" && action == "thumbnail"));
        if !quiet && std::env::var_os("WAYLAND_DISPLAY").is_some() {
            notify("Apostrophe desktop", &error.to_string());
        }
        std::process::exit(1);
    }
}
