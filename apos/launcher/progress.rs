use super::{Result, git, sibling_program, step};
use std::collections::BTreeMap;
use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{self, IsTerminal, Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, ExitStatus, Output, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, mpsc};
use std::time::Duration;

const LOG_LIMIT: u64 = 4 * 1024 * 1024;
static CURRENT: Mutex<Option<Update>> = Mutex::new(None);
static ERROR_RENDERED: AtomicBool = AtomicBool::new(false);

fn directory() -> Result<PathBuf> {
    env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| env::home_dir().map(|home| home.join(".local/state")))
        .map(|state| state.join("apos/update"))
        .ok_or("Could not locate the Apostrophe update state directory".into())
}

fn start_ticks(pid: &str) -> Option<String> {
    pid.parse::<u32>().ok().filter(|pid| *pid > 0)?;
    let text = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let mut fields = text.rsplit_once(')')?.1.split_whitespace();
    if fields.next()? == "Z" {
        return None;
    }
    fields.nth(18).map(str::to_owned)
}

fn boot_id() -> String {
    fs::read_to_string("/proc/sys/kernel/random/boot_id")
        .unwrap_or_default()
        .trim()
        .into()
}

struct Formatter {
    child: Child,
    stdin: Option<ChildStdin>,
}

impl Formatter {
    fn start(action: &str) -> Option<Self> {
        if env::var_os("APOS_GUI_UPDATE").is_some()
            || env::var_os("DOTY_GUI_UPDATE").is_some()
            || !io::stdout().is_terminal()
            || env::var_os("NO_COLOR").is_some()
            || env::var("TERM").as_deref() == Ok("dumb")
        {
            return None;
        }
        let title = match action {
            "switch" => "Rebuild and switch",
            "update" | "maintenance" => "Update system",
            "apps" => "Update standalone apps",
            _ => "System maintenance",
        };
        let mut child = Command::new(sibling_program("apos-log"))
            .arg(title)
            .stdin(Stdio::piped())
            .spawn()
            .ok()?;
        let stdin = child.stdin.take();
        Some(Self { child, stdin })
    }

    fn write(&mut self, bytes: &[u8]) {
        let Some(stdin) = self.stdin.as_mut() else {
            return;
        };
        if stdin.write_all(bytes).is_err() || stdin.flush().is_err() {
            self.stdin = None;
        }
    }

    fn finish(mut self) -> bool {
        let Some(stdin) = self.stdin.take() else {
            let _ = self.child.wait();
            return false;
        };
        drop(stdin);
        self.child.wait().is_ok_and(|status| status.success())
    }
}

struct Update {
    dir: PathBuf,
    _lock: File,
    fields: BTreeMap<&'static str, String>,
    log: File,
    log_size: u64,
    log_error: bool,
    formatter: Option<Formatter>,
}

fn private_file(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
}

impl Update {
    fn save(&self) -> io::Result<()> {
        let temporary = self.dir.join(format!("status.{}", std::process::id()));
        let mut file = private_file(&temporary)?;
        let result = (|| {
            for (key, value) in &self.fields {
                writeln!(file, "{key}={}", value.replace(['\n', '\r'], " "))?;
            }
            fs::rename(&temporary, self.dir.join("status"))
        })();
        if result.is_err() {
            let _ = fs::remove_file(temporary);
        }
        result
    }

    fn write_log(&mut self, mut bytes: &[u8]) -> io::Result<()> {
        while !bytes.is_empty() {
            if self.log_size == LOG_LIMIT {
                fs::rename(
                    self.dir.join("transcript.log"),
                    self.dir.join("transcript.old.log"),
                )?;
                self.log = private_file(&self.dir.join("transcript.log"))?;
                self.log_size = 0;
            }
            let len = bytes.len().min((LOG_LIMIT - self.log_size) as usize);
            self.log.write_all(&bytes[..len])?;
            self.log_size += len as u64;
            bytes = &bytes[len..];
        }
        Ok(())
    }
}

pub fn start(action: &str, checkout: &Path) -> Result {
    (|| -> io::Result<()> {
        let dir = directory().map_err(io::Error::other)?;
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&dir)?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .mode(0o600)
            .open(dir.join("lock"))?;
        lock.try_lock().map_err(|error| match error {
            fs::TryLockError::WouldBlock => {
                io::Error::other("another Apostrophe update is already running")
            }
            fs::TryLockError::Error(error) => error,
        })?;
        for file in ["transcript.log", "transcript.old.log"] {
            match fs::remove_file(dir.join(file)) {
                Ok(()) => {}
                Err(err) if err.kind() == io::ErrorKind::NotFound => {}
                Err(err) => return Err(err),
            }
        }
        let log = private_file(&dir.join("transcript.log"))?;
        let pid = std::process::id().to_string();
        let mut fields = BTreeMap::from([
            ("action", action.into()),
            ("checkout", checkout.display().to_string()),
            (
                "revision",
                git(&["rev-parse", "HEAD"])
                    .unwrap_or_default()
                    .trim()
                    .into(),
            ),
            ("pid", pid.clone()),
            ("start", start_ticks(&pid).unwrap_or_default()),
            ("boot", boot_id()),
            ("phase", "Preparing".into()),
            ("percent", "5".into()),
            ("result", "running".into()),
        ]);
        if let Ok(launch) = env::var("APOS_GUI_UPDATE") {
            fields.insert("launch", launch);
        }
        ERROR_RENDERED.store(false, Ordering::Relaxed);
        let update = Update {
            dir,
            _lock: lock,
            fields,
            log,
            log_size: 0,
            log_error: false,
            formatter: Formatter::start(action),
        };
        update.save()?;
        *CURRENT.lock().unwrap() = Some(update);
        Ok(())
    })()
    .map_err(|err| format!("Could not start update tracking ({err})"))
}

fn change(edit: impl FnOnce(&mut BTreeMap<&'static str, String>)) {
    if let Some(update) = CURRENT.lock().unwrap().as_mut() {
        edit(&mut update.fields);
        if let Err(err) = update.save() {
            eprintln!("apos  Could not save update status ({err})");
        }
    }
}

pub fn phase(percent: u8, title: &str) {
    change(|fields| {
        fields.insert("percent", percent.to_string());
        fields.insert("phase", title.into());
    });
}

pub fn target(system: &Path) {
    change(|fields| {
        fields.insert("target", system.display().to_string());
        if let Ok(revision) = git(&["rev-parse", "HEAD"]) {
            fields.insert("revision", revision.trim().into());
        }
    });
}

pub fn activated(deploy: &str, system: &Path, profile: &Path) {
    change(|fields| {
        if fs::canonicalize(profile).ok().as_deref() == Some(system)
            && let Ok(path) = fs::read_link(profile)
            && let Some(number) = super::generation_number(&path)
        {
            fields.insert("generation", number.to_string());
        }
        let reboot = if deploy == "boot" {
            Some(true)
        } else {
            fs::canonicalize("/run/booted-system/kernel")
                .ok()
                .zip(fs::canonicalize(system.join("kernel")).ok())
                .map(|(old, new)| old != new)
        };
        if let Some(reboot) = reboot {
            fields.insert("reboot", if reboot { "required" } else { "no" }.into());
        }
    });
}

pub fn require_session_restart() {
    change(|fields| {
        fields.insert("session_restart", "required".into());
    });
}

pub fn active() -> bool {
    CURRENT.lock().unwrap().is_some()
}

pub fn formatting() -> bool {
    CURRENT
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|update| update.formatter.is_some())
}

pub fn error_rendered() -> bool {
    ERROR_RENDERED.load(Ordering::Relaxed)
}

pub fn log(bytes: &[u8]) {
    if let Some(update) = CURRENT.lock().unwrap().as_mut() {
        if !update.log_error
            && let Err(err) = update.write_log(bytes)
        {
            update.log_error = true;
            eprintln!("apos  Could not write update transcript ({err})");
        }
        if let Some(formatter) = update.formatter.as_mut() {
            formatter.write(bytes);
        }
    }
}

fn read_stream(
    mut stream: impl Read,
    mut terminal: Option<&mut dyn Write>,
    capture: bool,
) -> io::Result<Vec<u8>> {
    let mut buffer = [0; 8192];
    let mut output = Vec::new();
    let mut pending = Vec::new();
    loop {
        let count = stream.read(&mut buffer)?;
        if count == 0 {
            if !pending.is_empty() {
                if !pending.ends_with(b"\n") {
                    pending.push(b'\n');
                }
                log(&pending);
            }
            return Ok(output);
        }
        let bytes = &buffer[..count];
        pending.extend_from_slice(bytes);
        if let Some(pos) = pending.iter().rposition(|&b| b == b'\n') {
            log(&pending[..=pos]);
            pending.drain(..=pos);
        } else if pending.len() >= 65536 {
            log(&pending);
            pending.clear();
        }
        if let Some(terminal) = terminal.as_mut() {
            let _ = terminal.write_all(bytes).and_then(|()| terminal.flush());
        }
        if capture {
            output.extend_from_slice(bytes);
        }
    }
}

fn subprocess(command: &mut Command, capture: bool) -> io::Result<Output> {
    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let stdout = child.stdout.take().unwrap();
    let stderr = child.stderr.take().unwrap();
    let show_raw = !capture && !formatting();
    std::thread::scope(|scope| {
        let out = scope.spawn(|| {
            let mut terminal = io::stdout();
            read_stream(
                stdout,
                show_raw.then_some(&mut terminal as &mut dyn Write),
                capture,
            )
        });
        let err = scope.spawn(|| {
            let mut terminal = io::stderr();
            read_stream(
                stderr,
                show_raw.then_some(&mut terminal as &mut dyn Write),
                capture,
            )
        });
        let status = child.wait();
        let stdout = out
            .join()
            .map_err(|_| io::Error::other("stdout reader failed"))??;
        let stderr = err
            .join()
            .map_err(|_| io::Error::other("stderr reader failed"))??;
        Ok(Output {
            status: status?,
            stdout,
            stderr,
        })
    })
}

pub fn status_of(command: &mut Command) -> io::Result<ExitStatus> {
    if active() {
        subprocess(command, false).map(|output| output.status)
    } else {
        command.status()
    }
}

pub fn capture(mut command: Command) -> io::Result<Output> {
    if active() {
        command.stdin(Stdio::null());
        subprocess(&mut command, true)
    } else {
        command.output()
    }
}

pub fn notify(title: &str, body: &str) {
    if env::var_os("DBUS_SESSION_BUS_ADDRESS").is_none() && env::var_os("WAYLAND_DISPLAY").is_none()
    {
        return;
    }
    let _ = Command::new("timeout")
        .args([
            "3s",
            "notify-send",
            "--app-name=Apostrophe",
            "--",
            title,
            body,
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

pub fn finish(result: &Result) {
    let cancelled = result
        .as_ref()
        .is_err_and(|error| error == super::AUTH_CANCELLED);
    if let Err(error) = result {
        let level = if cancelled { "" } else { "error: " };
        log(format!("apos  {level}{error}\n").as_bytes());
    }
    change(|fields| match result {
        Ok(()) => {
            fields.insert("result", "success".into());
            fields.insert("percent", "100".into());
        }
        Err(_) if cancelled => {
            fields.insert("result", "cancelled".into());
        }
        Err(error) => {
            fields.insert("result", "failed".into());
            fields.insert("detail", error.clone());
        }
    });
    let mut update = CURRENT.lock().unwrap().take();
    if let Some(formatter) = update.as_mut().and_then(|update| update.formatter.take())
        && formatter.finish()
        && result.is_err()
    {
        ERROR_RENDERED.store(true, Ordering::Relaxed);
    }
    if let Some(update) = update.filter(|_| !cancelled) {
        let reboot = update
            .fields
            .get("reboot")
            .is_some_and(|value| value == "required");
        let session_restart = update.fields.contains_key("session_restart");
        let switching = update.fields["action"] == "switch";
        let title = match (switching, result.is_ok()) {
            (true, true) => "Apostrophe switch complete",
            (true, false) => "Apostrophe switch failed",
            (false, true) => "Apostrophe update complete",
            (false, false) => "Apostrophe update failed",
        };
        let body = match result {
            Ok(()) if reboot => "Restart to use the new generation.".into(),
            Ok(()) if session_restart => {
                "Log out and back in to load the new Hyprland and plugins.".into()
            }
            Ok(()) if switching => "Apostrophe switched to the rebuilt generation.".into(),
            Ok(()) => "The update finished successfully.".into(),
            Err(error) => format!(
                "{}. Run apos status for the log.",
                error.lines().next().unwrap_or(&update.fields["phase"])
            ),
        };
        notify(title, &body);
    }
}

pub fn show() -> Result {
    let dir = directory()?;
    let text = match fs::read_to_string(dir.join("status")) {
        Ok(text) => text,
        Err(err) if err.kind() == io::ErrorKind::NotFound => {
            println!("No Apostrophe update recorded.");
            return Ok(());
        }
        Err(err) => return Err(format!("Could not read update status ({err})")),
    };
    let mut record: BTreeMap<_, _> = text
        .lines()
        .filter_map(|line| line.split_once('='))
        .collect();
    if record.get("result") == Some(&"running")
        && (record.get("boot").is_none_or(|id| *id != boot_id())
            || record
                .get("pid")
                .and_then(|pid| start_ticks(pid))
                .as_deref()
                != record.get("start").copied())
    {
        record.insert("result", "interrupted");
    }
    if let Some(target) = record.get("target")
        && fs::canonicalize("/run/booted-system").ok().as_deref() == Some(Path::new(target))
        && record.get("reboot") == Some(&"required")
    {
        record.insert("reboot", "target already booted");
    }
    for field in [
        "result",
        "action",
        "phase",
        "percent",
        "checkout",
        "revision",
        "target",
        "generation",
        "reboot",
        "session_restart",
        "detail",
    ] {
        if let Some(value) = record.get(field) {
            println!("{field:>10}  {value}");
        }
    }
    println!("       log  {}", dir.join("transcript.log").display());
    if dir.join("transcript.old.log").exists() {
        println!(" older log  {}", dir.join("transcript.old.log").display());
    }
    Ok(())
}

pub struct Inhibitor(Child);

impl Inhibitor {
    pub fn acquire() -> Result<Self> {
        let mut child = Command::new("systemd-inhibit")
            .args([
                "--what=sleep",
                "--mode=block",
                "--who=Apostrophe",
                "--why=Updating the system",
                "sh",
                "-c",
                "printf x; exec cat",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|err| format!("Could not request the sleep inhibitor ({err})"))?;
        let mut stdout = child.stdout.take().unwrap();
        let (send, receive) = mpsc::channel();
        std::thread::spawn(move || {
            let mut ready = [0];
            let _ = send.send(stdout.read_exact(&mut ready).is_ok() && ready == [b'x']);
        });
        if receive.recv_timeout(Duration::from_secs(5)) != Ok(true) {
            let _ = child.kill();
            let _ = child.wait();
            return Err("Could not inhibit sleep for this update".into());
        }
        Ok(Self(child))
    }
}

impl Drop for Inhibitor {
    fn drop(&mut self) {
        drop(self.0.stdin.take());
        let _ = self.0.wait();
    }
}

pub fn check_space(esp: bool) -> Result {
    if esp
        && !Command::new("findmnt")
            .args(["--mountpoint", "/boot", "--noheadings"])
            .stdout(Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
    {
        return Err("The EFI system partition is not mounted at /boot".into());
    }
    for (path, minimum) in [("/nix/store", 4096_u64), ("/boot", 64)]
        .into_iter()
        .take(if esp { 2 } else { 1 })
    {
        let output = Command::new("df")
            .args(["-Pk", "--", path])
            .env("LC_ALL", "C")
            .output()
            .map_err(|err| format!("Could not check free space on {path} ({err})"))?;
        let free_kib = String::from_utf8_lossy(&output.stdout)
            .lines()
            .last()
            .and_then(|line| line.split_whitespace().nth(3))
            .and_then(|value| value.parse::<u64>().ok())
            .filter(|_| output.status.success())
            .ok_or_else(|| format!("Could not determine free space on {path}"))?;
        if free_kib / 1024 < minimum {
            return Err(format!(
                "{path} has {} MiB available. Apostrophe requires at least {minimum} MiB",
                free_kib / 1024
            ));
        }
        step(&format!("{path}: {} MiB available", free_kib / 1024));
    }
    Ok(())
}
