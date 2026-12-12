use std::env;
use std::fs::{self, File, OpenOptions, Permissions};
use std::io::{self, BufRead, BufReader, IsTerminal, Read, Write};
use std::os::fd::OwnedFd;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Output, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

#[path = "launcher/desktop.rs"]
mod desktop;
#[path = "launcher/progress.rs"]
mod progress;

const LOCKFILE: &str = ".tack/pins.lock.json";
const SYSTEM_ATTR: &str = "nixosConfigurations.apostrophe.config.system.build.toplevel";
const SYSTEM_PROFILE: &str = "/nix/var/nix/profiles/system";
const GENERATIONS_TO_KEEP: usize = 12;
const AUTH_CANCELLED: &str = "System authorization cancelled";
const SUDO_PROMPT: &str = "apos-sudo-password";
const DESKTOP_SUBCOMMANDS: &[&str] = &[
    "menu",
    "capture",
    "record",
    "clipboard",
    "view",
    "webapp",
    "transcode",
    "launcher",
    "files",
    "media-status",
];
const APP_UPDATERS: &[(&str, &[&str])] = &[
    (
        "modules/features/applications/flea/release.json",
        &["update_flea"],
    ),
    (
        "modules/features/applications/portless/default.nix",
        &["update_portless"],
    ),
    ("modules/features/llms/cua.nix", &["update_cua"]),
    ("modules/features/llms/default.nix", &["update_podman_mcp"]),
    (
        "modules/hosts/apostrophe/packages/desktop.nix",
        &["update_blender"],
    ),
    (
        "modules/hosts/apostrophe/packages/dev.nix",
        &[
            "update_herdr",
            "update_terminal_browser",
            "update_terminal_code",
            "update_bun",
            "update_t3code",
        ],
    ),
];
const CARGO_WORKSPACES: &[(&str, &str, &[&str])] = &[
    (
        "Apostrophe",
        "apos/Cargo.lock",
        &["apos/Cargo.toml", "apos/notifications/helpers/Cargo.toml"],
    ),
    (
        "Caret",
        "modules/features/wm/caret-suggestions/Cargo.lock",
        &["modules/features/wm/caret-suggestions/Cargo.toml"],
    ),
];
const HELP: &str = "Apostrophe · apos

System maintenance:
  apos                     Sync helpers, update the system, apps, and npm, then clean up
  apos update [PIN ...]    Update system, apps, and Cargo dependencies (or specific Tack pins)
  apos check [PIN ...]     Preview upstream changes with Tack
  apos build               Build the current checkout
  apos boot                Build and stage for the next reboot
  apos switch              Sync helpers, then build and activate the current checkout
  apos clean               Clear local Rust build caches (also runs on switch and update)
  apos apps                Refresh standalone applications
  apos doctor              Check services and desktop readiness, show last update
  apos status              Show progress or the result of the last update
  apos restart-bar         Restart only the bar and wait for readiness

Desktop & utilities:
  apos menu [GROUP]        Open the command palette or menu helpers
  apos capture ...         Screenshots, OCR, QR scan, color picker
  apos record ...          Screen recording controls
  apos clipboard ...       Clipboard history & paste helpers
  apos view ...            Media & file viewer
  apos webapp ...          Helium web app launcher & preset manager
  apos transcode ...       Media & ASCII converter
  apos launcher ...        Launcher catalog & action runner
  apos files ...           Home file index refresh & search
  apos notify ...          Send desktop notifications
  apos notify-ctl ...      Control notification daemon & DND

Update options:
  --build-only             Build without activating
  --boot                   Stage the validated update for the next reboot
  --no-commit              Leave validated dependency changes for review

Build options:
  --pure                   Use pure Nix evaluation (default is impure)
  --offline                Use local inputs and outputs for build, boot, or switch
  -V, --version            Show the unified Apostrophe version

Set APOS_ROOT (or DOTY_ROOT) to use a specific checkout.
";

type Result<T = ()> = std::result::Result<T, String>;

#[derive(Clone, Copy, PartialEq)]
enum Action {
    Maintain,
    Update,
    Check,
    Build,
    Boot,
    Switch,
    Clean,
    Apps,
    Doctor,
    Status,
    RestartBar,
}

struct Options {
    action: Action,
    pins: Vec<String>,
    deploy: Action,
    commit: bool,
    impure: bool,
    offline: bool,
}

impl Options {
    fn parse(args: impl Iterator<Item = String>) -> Result<Self> {
        let mut action = None;
        let mut pins = Vec::new();
        let mut deploy = None;
        let mut commit = true;
        let mut impure = true;
        let mut offline = false;

        for arg in args {
            match arg.as_str() {
                "--boot" | "--build-only" => {
                    let mode = if arg == "--boot" {
                        Action::Boot
                    } else {
                        Action::Build
                    };
                    if deploy.replace(mode).is_some() {
                        return Err("Choose either --boot or --build-only".into());
                    }
                }
                "--no-commit" => commit = false,
                "--impure" => impure = true,
                "--pure" => impure = false,
                "--offline" => offline = true,
                _ if action.is_none() && pins.is_empty() => {
                    action = match arg.as_str() {
                        "update" | "--update" | "-u" => Some(Action::Update),
                        "check" | "--check" | "-c" => Some(Action::Check),
                        "build" => Some(Action::Build),
                        "boot" => Some(Action::Boot),
                        "switch" => Some(Action::Switch),
                        "clean" => Some(Action::Clean),
                        "apps" => Some(Action::Apps),
                        "doctor" => Some(Action::Doctor),
                        "status" => Some(Action::Status),
                        "restart-bar" => Some(Action::RestartBar),
                        _ if arg.starts_with('-') => return Err(format!("Unknown option {arg}")),
                        _ => {
                            pins.push(arg);
                            Some(Action::Update)
                        }
                    };
                }
                _ if arg.starts_with('-') => return Err(format!("Unknown option {arg}")),
                _ => pins.push(arg),
            }
        }

        let action = action.unwrap_or_else(|| {
            if !commit || deploy.is_some() {
                Action::Update
            } else {
                Action::Maintain
            }
        });
        if !pins.is_empty() && !matches!(action, Action::Update | Action::Check) {
            return Err("Pin names are accepted by update and check".into());
        }
        if (!commit || deploy.is_some()) && action != Action::Update {
            return Err("--boot, --build-only, and --no-commit are update options".into());
        }
        if offline && !matches!(action, Action::Build | Action::Boot | Action::Switch) {
            return Err("--offline is for build, boot, and switch".into());
        }

        Ok(Self {
            action,
            pins,
            deploy: deploy.unwrap_or(Action::Switch),
            commit,
            impure,
            offline,
        })
    }
}

fn step(message: &str) {
    progress::log(format!("apos  {message}\n").as_bytes());
    if progress::formatting() {
        return;
    }
    if io::stdout().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var("TERM").as_deref() != Ok("dumb")
    {
        println!("\x1b[1;36m◆\x1b[0m {message}");
    } else {
        println!("apos  {message}");
    }
}

fn detail(message: &str) {
    if progress::formatting() {
        progress::log(format!("{message}\n").as_bytes());
    } else {
        println!("      {message}");
    }
}

fn detail_error(message: &str) {
    if progress::formatting() {
        progress::log(format!("{message}\n").as_bytes());
    } else {
        eprintln!("      {message}");
    }
}

fn run(command: &mut Command, label: &str) -> Result {
    let status =
        progress::status_of(command).map_err(|err| format!("{label} could not run ({err})"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{label} failed ({status})"))
    }
}

fn command_text(command: &mut Command, label: &str) -> Result<String> {
    let output = command
        .output()
        .map_err(|err| format!("{label} could not run ({err})"))?;
    if !output.status.success() {
        return Err(format!(
            "{label} failed ({}): {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    String::from_utf8(output.stdout).map_err(|err| format!("{label} returned invalid text ({err})"))
}

fn update_output(command: Command, label: &str) -> Result<Output> {
    let start = Instant::now();
    let interactive = !progress::formatting()
        && io::stdout().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var("TERM").as_deref() != Ok("dumb");
    let mut displayed = false;
    let output = std::thread::scope(|scope| {
        let (send, receive) = std::sync::mpsc::channel();
        scope.spawn(move || {
            let _ = send.send(progress::capture(command));
        });
        loop {
            match receive.recv_timeout(Duration::from_secs(2)) {
                Ok(output) => break output,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                    if interactive {
                        print!(
                            "\r\x1b[2K      {label} · {:.0}s",
                            start.elapsed().as_secs_f64()
                        );
                        let _ = io::stdout().flush();
                        displayed = true;
                    }
                }
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                    break Err(io::Error::other("update process disconnected"));
                }
            }
        }
    });
    if displayed {
        print!("\r\x1b[2K");
        let _ = io::stdout().flush();
    }
    output.map_err(|err| format!("{label} could not run ({err})"))
}

struct SudoSession {
    stop: std::sync::mpsc::Sender<()>,
    refresh: Option<std::thread::JoinHandle<()>>,
}

impl SudoSession {
    fn start(action: Action) -> Result<Self> {
        step("Authorizing system changes");
        if env::var_os("APOS_GUI_UPDATE").is_some() || env::var_os("DOTY_GUI_UPDATE").is_some() {
            Self::authorize_gui(action)?;
        } else {
            run(Command::new("sudo").arg("-v"), "Sudo authentication")?;
        }
        let (stop, receiver) = std::sync::mpsc::channel();
        let refresh = std::thread::spawn(move || {
            while let Err(std::sync::mpsc::RecvTimeoutError::Timeout) =
                receiver.recv_timeout(Duration::from_secs(30))
            {
                // A refresh must never trigger a second password prompt.
                let _ = Command::new("sudo").args(["-n", "-v"]).output();
            }
        });
        Ok(Self {
            stop,
            refresh: Some(refresh),
        })
    }

    fn authorize_gui(action: Action) -> Result {
        let cached = Command::new("sudo")
            .args(["-n", "-v"])
            .output()
            .map_err(|err| format!("Sudo could not run ({err})"))?;
        if cached.status.success() {
            return Ok(());
        }

        let runtime = env::var_os("XDG_RUNTIME_DIR")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .ok_or("The Apostrophe password prompt requires a desktop session")?;
        let directory = command_text(
            Command::new("mktemp")
                .arg("-d")
                .arg(runtime.join("apos-auth.XXXXXXXXXX")),
            "Create Apostrophe password socket directory",
        )?;
        let directory = Path::new(directory.trim_end());
        let socket = directory.join("password");
        let result = (|| {
            let listener = UnixListener::bind(&socket).map_err(|err| {
                format!("Could not create the Apostrophe password socket ({err})")
            })?;
            listener.set_nonblocking(true).map_err(|err| {
                format!("Could not configure the Apostrophe password socket ({err})")
            })?;

            let mode = if action == Action::Switch {
                "switch"
            } else {
                "update"
            };
            let response = command_text(
                Command::new("timeout")
                    .args([
                        "5s",
                        "quickshell",
                        "-c",
                        "bar",
                        "ipc",
                        "call",
                        "bar",
                        "authorizeUpdate",
                    ])
                    .arg(&socket)
                    .arg(mode),
                "Open the Apostrophe password prompt",
            )?;
            if response.trim() != "ready" {
                return Err("The bar could not open the Apostrophe password prompt".into());
            }

            let deadline = Instant::now() + Duration::from_secs(5);
            let mut stream = loop {
                match listener.accept() {
                    Ok((stream, _)) => break stream,
                    Err(err)
                        if err.kind() == io::ErrorKind::WouldBlock && Instant::now() < deadline =>
                    {
                        std::thread::sleep(Duration::from_millis(25));
                    }
                    Err(err) => {
                        return Err(format!(
                            "The Apostrophe password prompt did not connect ({err})"
                        ));
                    }
                }
            };
            stream
                .set_read_timeout(Some(Duration::from_secs(120)))
                .map_err(|err| {
                    format!("Could not configure the Apostrophe password prompt ({err})")
                })?;
            // Escape and focus loss disconnect without sending a submission marker.
            let mut marker = [0];
            match stream.read_exact(&mut marker) {
                Ok(()) if marker == [b'1'] => {}
                Ok(()) => return Err("Invalid response from the Apostrophe password prompt".into()),
                Err(err) if err.kind() == io::ErrorKind::UnexpectedEof => {
                    return Err(AUTH_CANCELLED.into());
                }
                Err(err) => {
                    return Err(format!(
                        "The Apostrophe password prompt stopped responding ({err})"
                    ));
                }
            }
            Self::validate_passwords(stream)
        })();
        let _ = fs::remove_file(&socket);
        let _ = fs::remove_dir(directory);
        result
    }

    fn validate_passwords(mut stream: UnixStream) -> Result {
        let input = stream
            .try_clone()
            .map_err(|err| format!("Could not configure sudo input ({err})"))?;
        // Sudo reads password submissions directly. Only prompt notifications
        // travel back through apos, and sudo controls the number of attempts.
        let mut child = Command::new("sudo")
            .args(["-S", "-p", &format!("\n{SUDO_PROMPT}\n"), "-v"])
            .stdin(OwnedFd::from(input))
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|err| format!("Sudo authentication could not run ({err})"))?;
        let mut prompted = false;
        let exchange = (|| {
            for line in BufReader::new(child.stderr.take().unwrap()).split(b'\n') {
                let mut line = line?;
                if line == SUDO_PROMPT.as_bytes() {
                    if prompted {
                        stream.write_all(b"retry\n")?;
                    }
                    prompted = true;
                } else if !line.is_empty() {
                    line.push(b'\n');
                    progress::log(&line);
                    let _ = io::stderr().write_all(&line);
                }
            }
            stream.write_all(b"done\n")
        })();
        if exchange.is_err() {
            let _ = child.kill();
        }
        let status = child.wait();
        if let Err(err) = exchange {
            return match err.kind() {
                io::ErrorKind::BrokenPipe | io::ErrorKind::ConnectionReset => {
                    Err(AUTH_CANCELLED.into())
                }
                _ => Err(format!("Sudo authentication stopped responding ({err})")),
            };
        }
        let status =
            status.map_err(|err| format!("Sudo authentication could not finish ({err})"))?;
        if status.success() {
            Ok(())
        } else {
            Err(format!("Sudo authentication failed ({status})"))
        }
    }
}

impl Drop for SudoSession {
    fn drop(&mut self) {
        let _ = self.stop.send(());
        if let Some(refresh) = self.refresh.take() {
            let _ = refresh.join();
        }
    }
}

fn git(args: &[&str]) -> Result<String> {
    let output = Command::new("git")
        .args(args)
        .output()
        .map_err(|err| format!("Git could not run ({err})"))?;
    if output.status.success() {
        String::from_utf8(output.stdout)
            .map_err(|err| format!("Git returned an invalid path ({err})"))
    } else {
        let detail = String::from_utf8_lossy(&output.stderr);
        Err(format!(
            "Git {} failed ({})\n{}",
            args[0],
            output.status,
            detail.trim()
        ))
    }
}

fn is_checkout(path: &Path) -> bool {
    path.join("flake.nix").is_file()
        && path.join(".tack/pins.toml").is_file()
        && path.join("apos/rebuild.rs").is_file()
}

fn checkout() -> Result<PathBuf> {
    for var in ["APOS_ROOT", "DOTY_ROOT"] {
        if let Some(path) = env::var_os(var) {
            let path = PathBuf::from(path);
            return if is_checkout(&path) {
                Ok(path)
            } else {
                Err(format!(
                    "{var} does not point to an Apostrophe checkout ({})",
                    path.display()
                ))
            };
        }
    }
    let cwd = env::current_dir().map_err(|err| err.to_string())?;
    if let Some(path) = cwd.ancestors().find(|path| is_checkout(path)) {
        return Ok(path.to_path_buf());
    }
    if let Some(home) = env::home_dir() {
        for dir in ["apostrophe", "doty"] {
            let path = home.join(dir);
            if is_checkout(&path) {
                return Ok(path);
            }
        }
    }
    Err("Apostrophe checkout not found. Set APOS_ROOT or run from the repository".into())
}

fn lock_checkout(git_dir: &Path) -> Result<File> {
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(git_dir.join("apos.lock"))
        .map_err(|err| format!("Could not open the checkout lock ({err})"))?;
    file.try_lock().map_err(|err| match err {
        fs::TryLockError::WouldBlock => "Another apos command is using this checkout".into(),
        fs::TryLockError::Error(err) => format!("Could not lock the checkout ({err})"),
    })?;
    Ok(file)
}

const BUILD_CACHE_LOCKS: &[&str] = &[".cargo-build-lock", ".cargo-lock", ".cargo-artifact-lock"];
const RELEASE_CACHE_DIRS: &[&str] = &[".fingerprint", "build", "deps", "incremental"];

fn lock_build_cache(profile: &Path) -> io::Result<Option<Vec<File>>> {
    let mut locks = Vec::new();
    // Cargo and Forge keep these locks inside each profile directory.
    for name in BUILD_CACHE_LOCKS {
        let file = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(profile.join(name))?;
        match file.try_lock() {
            Ok(()) => locks.push(file),
            Err(fs::TryLockError::WouldBlock) => return Ok(None),
            Err(fs::TryLockError::Error(err)) => return Err(err),
        }
    }
    Ok(Some(locks))
}

fn clean_build_profile(profile: &Path) -> io::Result<()> {
    match profile.canonicalize() {
        Ok(real) if real == profile && profile.is_dir() => {}
        Ok(_) => return Ok(()),
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err),
    }
    let Some(_locks) = lock_build_cache(profile)? else {
        detail(&format!("Skipped active build cache {}", profile.display()));
        return Ok(());
    };
    let debug = profile.ends_with("debug");
    // Release binaries can be used by run_helper and the desktop.
    for entry in fs::read_dir(profile)? {
        let entry = entry?;
        let name = entry.file_name();
        let name = name.to_str().unwrap_or_default();
        if BUILD_CACHE_LOCKS.contains(&name) || (!debug && !RELEASE_CACHE_DIRS.contains(&name)) {
            continue;
        }
        let kind = entry.file_type()?;
        if kind.is_dir() {
            fs::remove_dir_all(entry.path())?;
        } else if debug && kind.is_file() {
            fs::remove_file(entry.path())?;
        }
    }
    Ok(())
}

fn clean_build_caches(git_dir: &Path) -> Result {
    let root = env::current_dir().map_err(|err| err.to_string())?;
    step("Cleaning local Rust build caches");
    let mut errors = Vec::new();
    for target in [
        root.join("apos/target"),
        root.join("modules/features/wm/caret-suggestions/target"),
        git_dir.join("apos-hooks-target"),
        git_dir.join("doty-hooks-target"),
    ] {
        // Keep cleanup scoped to directories initialized by Cargo or Forge.
        if !target.join("CACHEDIR.TAG").is_file() {
            continue;
        }
        for name in ["debug", "release"] {
            let profile = target.join(name);
            if let Err(err) = clean_build_profile(&profile) {
                errors.push(format!("Could not clean {} ({err})", profile.display()));
            }
        }
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors.join("\n"))
    }
}

fn tack(action: &str, pins: &[String], allow_api_fallback: bool) -> Result<bool> {
    let directory = env::current_dir()
        .map_err(|err| err.to_string())?
        .join(".tack");
    let mut command = Command::new("tack");
    command.arg(action).args(pins).env("TACK_DIR", directory);
    if env::var_os("GITHUB_TOKEN").is_none() && env::var_os("GH_TOKEN").is_none() {
        let token = env::var("GITHUB_PERSONAL_ACCESS_TOKEN")
            .ok()
            .or_else(|| fs::read_to_string("/run/secrets/github-token").ok())
            .filter(|value| !value.trim().is_empty())
            .or_else(|| {
                let output = Command::new("gh")
                    .args(["auth", "token", "--hostname", "github.com"])
                    .output()
                    .ok()?;
                if output.status.success() {
                    String::from_utf8(output.stdout).ok()
                } else {
                    None
                }
            });
        if let Some(token) = token.filter(|value| !value.trim().is_empty()) {
            command.env("GITHUB_TOKEN", token.trim());
        }
    }
    // Tack's terminal progress draws one row per pin. Keep apos's output to
    // the final pin changes and warnings, with the full output on failure.
    let title = if action == "look" {
        "Checking Tack pins"
    } else {
        "Refreshing Tack pins"
    };
    let title = if pins.is_empty() {
        title.to_string()
    } else {
        format!("{title} · {}", pins.join(", "))
    };
    step(&title);
    let output = update_output(command, &title)?;
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    if !output.status.success() {
        let problems: Vec<_> = stdout
            .lines()
            .chain(stderr.lines())
            .filter_map(|line| line.split_once(": FAILED: ").map(|(_, reason)| reason))
            .collect();
        if allow_api_fallback
            && !problems.is_empty()
            && problems
                .iter()
                .all(|reason| reason.starts_with("auth: https://api.github.com/"))
        {
            step("GitHub API denied Tack requests. Keeping the existing pins for this run");
            return Ok(false);
        }
        if !progress::formatting() {
            eprint!("{stdout}{stderr}");
        }
        return Err(format!("Tack {action} failed ({})", output.status));
    }

    if !progress::formatting() {
        for line in stdout.lines().filter(|line| !line.ends_with(": unchanged")) {
            println!("      {line}");
        }
        for line in stderr.lines() {
            eprintln!("      {line}");
        }
    }
    Ok(true)
}

/// A frozen copy of the checkout, taken at build start.
///
/// Nix hashes a dirty Git tree lazily and re-reads it during the long
/// system evaluation; any save in between (editor, formatter, another
/// agent) aborts the build with "contents have changed ... Make sure
/// files do not change during evaluation". Building from this copy
/// instead makes the evaluation see one consistent tree, exactly as it
/// was when the build started. The copy holds the same files Nix would
/// take from the live tree: tracked files plus untracked, non-ignored
/// ones (`git ls-files -c -o --exclude-standard`).
struct Snapshot {
    root: PathBuf,
}

impl Snapshot {
    fn new() -> Result<Self> {
        let source = env::current_dir()
            .map_err(|err| format!("Could not read the current directory ({err})"))?;
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|elapsed| elapsed.as_nanos())
            .unwrap_or_default();
        let root = env::temp_dir().join(format!("apos-snapshot-{}-{nanos}", std::process::id()));
        fs::create_dir_all(&root)
            .map_err(|err| format!("Could not create the build snapshot ({err})"))?;
        let snapshot = Self { root };
        if let Err(err) = snapshot.copy_checkout(&source) {
            return Err(err);
        }
        Ok(snapshot)
    }

    fn copy_checkout(&self, source: &Path) -> Result {
        let listed = git(&["ls-files", "-c", "-o", "--exclude-standard", "-z"])?;
        for relative in listed.split('\0').filter(|path| !path.is_empty()) {
            let relative = Path::new(relative);
            if relative.is_absolute()
                || relative
                    .components()
                    .any(|component| component.as_os_str() == "..")
            {
                continue;
            }
            let from = source.join(relative);
            // A file deleted or replaced mid-copy is simply absent from
            // this build; the snapshot stays internally consistent.
            let metadata = match fs::symlink_metadata(&from) {
                Ok(metadata) => metadata,
                Err(_) => continue,
            };
            let to = self.root.join(relative);
            if let Some(parent) = to.parent() {
                fs::create_dir_all(parent)
                    .map_err(|err| format!("Could not create the build snapshot ({err})"))?;
            }
            if metadata.file_type().is_symlink() {
                let target = fs::read_link(&from)
                    .map_err(|err| format!("Could not snapshot {} ({err})", from.display()))?;
                symlink(&target, &to)
                    .map_err(|err| format!("Could not snapshot {} ({err})", to.display()))?;
            } else if metadata.is_file() {
                fs::copy(&from, &to)
                    .map_err(|err| format!("Could not snapshot {} ({err})", from.display()))?;
            }
        }
        Ok(())
    }

    fn flake_ref(&self) -> String {
        format!("{}#{SYSTEM_ATTR}", self.root.display())
    }
}

impl Drop for Snapshot {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn build(options: &Options, git_dir: &Path) -> Result<PathBuf> {
    progress::phase(55, "Building the system and Hyprland plugins");
    step("Building Apostrophe and its pinned Hyprland plugins");
    let snapshot = Snapshot::new()?;
    let out_link = git_dir.join("apos-result");
    let monitored = !progress::active()
        && io::stderr().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var("TERM").as_deref() != Ok("dumb");
    let mut args = vec!["build", "--no-write-lock-file", "--no-update-lock-file"];
    if progress::active() {
        args.push("--print-build-logs");
    }
    if options.impure {
        args.push("--impure");
    }
    if options.offline {
        args.push("--offline");
    }
    let flake_ref = snapshot.flake_ref();
    args.push(&flake_ref);

    let mut command = Command::new(if monitored { "nom" } else { "nix" });
    command.args(&args).arg("--out-link").arg(&out_link);
    match progress::status_of(&mut command) {
        Ok(status) if status.success() => {}
        Err(err) if monitored && err.kind() == io::ErrorKind::NotFound => {
            run(
                Command::new("nix")
                    .args(&args)
                    .arg("--out-link")
                    .arg(&out_link),
                "Nix build",
            )?;
        }
        Ok(status) => return Err(format!("Nix build failed ({status})")),
        Err(err) => return Err(format!("Nix build could not run ({err})")),
    }

    let system = fs::canonicalize(&out_link)
        .map_err(|err| format!("Could not read the build result ({err})"))?;
    if !system.join("bin/switch-to-configuration").is_file() {
        return Err(format!("Invalid NixOS build result ({})", system.display()));
    }
    Ok(system)
}

fn activate(action: Action, system: &Path) -> Result {
    let action = match action {
        Action::Build => return Ok(()),
        Action::Boot => {
            step("Staging the built generation for the next restart");
            "boot"
        }
        _ => {
            step("Activating the built generation");
            "switch"
        }
    };
    run(
        Command::new("sudo")
            .args([
                "-n",
                "--",
                "/run/current-system/sw/bin/nixos-rebuild",
                action,
                "--store-path",
            ])
            .arg(system),
        "NixOS activation",
    )?;
    if action == "switch"
        && let (Ok(booted), Ok(updated)) = (
            fs::canonicalize("/run/booted-system/kernel"),
            fs::canonicalize(system.join("kernel")),
        )
        && booted != updated
    {
        step("Restart to run the new kernel");
    }
    Ok(())
}

fn deployment_action(action: Action, system: &Path) -> Action {
    if action == Action::Switch
        && let (Ok(loaded), Ok(target)) = (
            fs::read_to_string("/sys/module/nvidia/version"),
            fs::read_to_string(system.join("nvidia-driver-version")),
        )
        && loaded.trim() != target.trim()
    {
        step(&format!(
            "NVIDIA driver changes from {} to {}. Restart to load the new driver.",
            loaded.trim(),
            target.trim(),
        ));
        return Action::Boot;
    }
    action
}

fn deploy_system(action: Action, system: &Path) -> Result {
    let previous_hyprland = fs::canonicalize("/run/current-system/sw/bin/Hyprland").ok();
    let boot = action == Action::Boot;
    progress::phase(
        80,
        if boot {
            "Staging the next boot"
        } else {
            "Activating the system"
        },
    );
    activate(action, system)?;
    progress::activated(
        if boot { "boot" } else { "switch" },
        system,
        Path::new(SYSTEM_PROFILE),
    );
    if !boot
        && let Some(previous) = previous_hyprland
        && let Ok(next) = fs::canonicalize(system.join("sw/bin/Hyprland"))
        && previous != next
    {
        progress::require_session_restart();
        step("Log out and back in to load the new Hyprland and plugins");
    }
    Ok(())
}

struct UpdateFile {
    path: &'static str,
    original: Vec<u8>,
    permissions: Permissions,
    candidate: Option<Vec<u8>>,
    new: bool,
}

fn read_update_file(path: &str) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(contents) => Ok(Some(contents)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(format!("Could not read {path} ({err})")),
    }
}

impl UpdateFile {
    fn open(path: &'static str, allow_new: bool) -> Result<Option<Self>> {
        git(&["ls-files", "--error-unmatch", "--", path])?;
        let status = git(&["status", "--porcelain=v1", "--", path])?;
        let new = allow_new && matches!(status.get(..3), Some(" A " | "A  "));
        if !status.is_empty() && !new {
            return Ok(None);
        }
        let original = read_update_file(path)?.ok_or_else(|| format!("{path} is missing"))?;
        let permissions = fs::metadata(path)
            .map_err(|err| format!("Could not inspect {path} ({err})"))?
            .permissions();
        Ok(Some(Self {
            path,
            original,
            permissions,
            candidate: None,
            new,
        }))
    }

    fn changed(&self) -> bool {
        self.candidate.as_deref() != Some(self.original.as_slice())
    }

    fn verify(&self) -> Result {
        if read_update_file(self.path)? != self.candidate {
            return Err(format!(
                "{} changed during the run and was left for review",
                self.path
            ));
        }
        Ok(())
    }

    fn restore(&self) -> Result {
        self.verify()?;
        let path = Path::new(self.path);
        let temporary = path.with_file_name(format!(".apos-restore-{}", std::process::id()));
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)
            .map_err(|err| format!("Could not prepare restore of {} ({err})", self.path))?;
        let result = (|| {
            file.set_permissions(self.permissions.clone())?;
            file.write_all(&self.original)?;
            fs::rename(&temporary, path)
        })();
        if let Err(err) = result {
            let _ = fs::remove_file(temporary);
            return Err(format!("Could not restore {} ({err})", self.path));
        }
        step(&format!("Restored {}", self.path));
        Ok(())
    }
}

fn update(options: &Options, git_dir: &Path) -> Result<PathBuf> {
    progress::phase(20, "Checking update inputs");
    let pins = UpdateFile::open(LOCKFILE, false)?
        .ok_or("The Tack lockfile has local changes. Use apos build to validate them")?;
    let mut files = vec![pins];
    let mut app_updaters = Vec::new();
    let mut cargo_workspaces = Vec::new();
    if matches!(options.action, Action::Maintain | Action::Update) && options.pins.is_empty() {
        for &(path, updaters) in APP_UPDATERS {
            if let Some(file) = UpdateFile::open(path, true)? {
                files.push(file);
                app_updaters.extend_from_slice(updaters);
            } else {
                step(&format!(
                    "Kept local edits in {path}, skipping its automatic update"
                ));
            }
        }
        for &(name, lockfile, manifests) in CARGO_WORKSPACES {
            let mut paths = vec!["status", "--porcelain=v1", "--"];
            paths.extend_from_slice(manifests);
            if git(&paths)?.is_empty()
                && let Some(file) = UpdateFile::open(lockfile, false)?
            {
                files.push(file);
                cargo_workspaces.push((name, manifests[0]));
            } else {
                step(&format!(
                    "Kept local Cargo changes for {name}, skipping its dependency update"
                ));
            }
        }
    }

    if !app_updaters.is_empty() {
        progress::phase(35, "Refreshing standalone apps");
    }
    let refreshed = update_apps(&app_updaters)
        .and_then(|()| {
            progress::phase(52, "Refreshing flake and Hyprland pins");
            tack("update", &options.pins, options.action == Action::Maintain).and_then(|ready| {
                if !ready {
                    let pins = &mut files[0];
                    pins.candidate = read_update_file(LOCKFILE)?;
                    if pins.changed() {
                        pins.restore()?;
                    }
                }
                Ok(())
            })
        })
        .and_then(|()| update_cargo(&cargo_workspaces, options.impure));
    for file in &mut files {
        file.candidate = read_update_file(file.path)?;
    }
    let result = refreshed.and_then(|()| {
        if let Some(file) = files.iter().find(|file| file.candidate.is_none()) {
            return Err(format!("The updater removed {}", file.path));
        }
        build(options, git_dir)
    });
    let changed: Vec<_> = files.iter().filter(|file| file.changed()).collect();
    let system = match result {
        Ok(system) => system,
        Err(mut err) => {
            for file in changed {
                if let Err(restore) = file.restore() {
                    err.push_str(&format!("\n{restore}"));
                }
            }
            return Err(err);
        }
    };

    progress::target(&system);
    progress::phase(70, "Recording validated changes");
    for file in &changed {
        file.verify()?;
    }
    // A new app pin should be committed together with its application definition.
    let commit_paths: Vec<_> = changed
        .iter()
        .filter(|file| !file.new)
        .map(|file| file.path)
        .collect();
    if !commit_paths.is_empty() && options.commit {
        step("Committing validated updates");
        run(
            Command::new("git")
                .args([
                    "commit",
                    "--no-gpg-sign",
                    "--only",
                    "-m",
                    "chore[UPDATE]: refresh validated dependency pins",
                    "--",
                ])
                .args(&commit_paths),
            "Update commit",
        )?;
    }
    if !changed.is_empty() && (!options.commit || changed.len() != commit_paths.len()) {
        step("Validated updates are ready for review");
    }
    Ok(system)
}

fn update_cargo(workspaces: &[(&str, &str)], impure: bool) -> Result {
    if workspaces.is_empty() {
        return Ok(());
    }
    progress::phase(54, "Refreshing Cargo dependencies");
    for &(name, manifest) in workspaces {
        let title = format!("Refreshing {name} Cargo dependencies");
        step(&title);
        let mut command = Command::new("nix");
        command.args(["develop", "--no-write-lock-file", "--no-update-lock-file"]);
        if impure {
            command.arg("--impure");
        }
        command.args(["--command", "cargo", "update", "--manifest-path", manifest]);
        run(&mut command, &title)?;
    }
    Ok(())
}

fn metadata_time(path: &Path) -> io::Result<std::time::SystemTime> {
    fs::metadata(path)?.modified()
}

fn updaters_are_current(updaters: &[&str]) -> bool {
    let oldest_binary = updaters
        .iter()
        .map(|name| metadata_time(&Path::new("apos/target/release").join(name)))
        .collect::<io::Result<Vec<_>>>()
        .ok()
        .and_then(|times| times.into_iter().min());
    let Some(oldest_binary) = oldest_binary else {
        return false;
    };
    let sources = updaters
        .iter()
        .map(|name| PathBuf::from(format!("apos/src/bin/updates/{name}.rs")));
    [
        "apos/Cargo.toml",
        "apos/Cargo.lock",
        "apos/src/lib.rs",
        "apos/src/system/mod.rs",
        "apos/src/system/command.rs",
        "apos/src/storage/state_file.rs",
    ]
    .into_iter()
    .map(PathBuf::from)
    .chain(sources)
    .all(|source| metadata_time(&source).is_ok_and(|time| time <= oldest_binary))
}

fn update_apps(updaters: &[&str]) -> Result {
    if updaters.is_empty() {
        return Ok(());
    }
    if !updaters_are_current(updaters) {
        step("Building standalone app updaters");
        let mut command = Command::new("nix");
        command.args([
            "develop",
            "--impure",
            "--command",
            "cargo",
            "build",
            "--locked",
            "--release",
            "--manifest-path",
            "apos/Cargo.toml",
            "--target-dir",
            "apos/target",
        ]);
        for updater in updaters {
            command.args(["--bin", updater]);
        }
        run(&mut command, "Application updater build")?;
    }

    step("Checking standalone releases");
    // Several updaters edit the same Nix file. Serialize those writes.
    for (index, updater) in updaters.iter().enumerate() {
        let program = Path::new("apos/target/release").join(updater);
        let name = match *updater {
            "update_flea" => "Flea",
            "update_portless" => "Portless",
            "update_cua" => "CUA",
            "update_podman_mcp" => "Podman MCP",
            "update_blender" => "Blender",
            "update_herdr" => "Herdr",
            "update_terminal_browser" => "Terminal Browser",
            "update_terminal_code" => "Terminal Code",
            "update_bun" => "Bun",
            "update_t3code" => "T3 Code",
            _ => updater,
        };
        let title = format!("Checking {name}");
        progress::phase(36 + (index * 15 / updaters.len()) as u8, &title);
        let output = update_output(Command::new(program), &title)?;
        let stdout = String::from_utf8_lossy(&output.stdout);
        let stderr = String::from_utf8_lossy(&output.stderr);
        if !output.status.success() {
            if !progress::formatting() {
                eprint!("{stdout}{stderr}");
            }
            return Err(format!("{name} update failed ({})", output.status));
        }
        if !progress::formatting() {
            for line in stdout.lines().filter(|line| {
                line.starts_with("Successfully updated") || line.starts_with("Updated ")
            }) {
                println!("      {line}");
            }
            for line in stderr.lines() {
                eprintln!("      {line}");
            }
        }
    }
    Ok(())
}

fn diagnose() -> Result {
    step("Checking system and user services");
    let mut healthy = true;
    for (scope, label) in [("--system", "System"), ("--user", "User")] {
        let output = Command::new("systemctl")
            .args([scope, "--failed", "--no-legend", "--plain", "--no-pager"])
            .output()
            .map_err(|err| format!("{label} health check could not run ({err})"))?;
        let failures = String::from_utf8_lossy(&output.stdout);
        if !output.status.success() {
            let error = String::from_utf8_lossy(&output.stderr);
            detail_error(&format!("{label} health check failed ({})", error.trim()));
            healthy = false;
        } else if !failures.trim().is_empty() {
            detail_error(&format!("{label} failed units:"));
            for line in failures.lines() {
                detail_error(&format!("  {line}"));
                if let Some(unit) = line.split_whitespace().next() {
                    let user = if scope == "--user" { " --user" } else { "" };
                    detail_error(&format!("    journalctl{user} -b -u {unit}"));
                }
            }
            healthy = false;
        }
    }
    if !healthy {
        return Err("Health check reported problems".into());
    }
    step("No failed system or user units");
    Ok(())
}

fn generation_number(path: &Path) -> Option<u64> {
    path.file_name()?
        .to_str()?
        .strip_prefix("system-")?
        .strip_suffix("-link")?
        .parse()
        .ok()
}

fn old_generations(profile: &Path, protected: &[PathBuf]) -> io::Result<Vec<String>> {
    let current_link = fs::read_link(profile)?;
    let current = generation_number(&current_link)
        .ok_or_else(|| io::Error::other("unrecognized system profile target"))?;
    let directory = profile
        .parent()
        .ok_or_else(|| io::Error::other("system profile has no parent"))?;
    let mut generations = Vec::new();
    for entry in fs::read_dir(directory)? {
        let path = entry?.path();
        if let Some(number) = generation_number(&path)
            && number <= current
            && path.is_symlink()
        {
            generations.push((number, path));
        }
    }
    generations.sort_unstable_by_key(|(number, _)| std::cmp::Reverse(*number));
    let mut expired = Vec::new();
    for (number, path) in generations.into_iter().skip(GENERATIONS_TO_KEEP) {
        if !protected.contains(&fs::canonicalize(path)?) {
            expired.push(number.to_string());
        }
    }
    Ok(expired)
}

fn clean_up(system: &Path) -> Result {
    let protected = ["/run/booted-system", "/run/current-system"]
        .map(fs::canonicalize)
        .into_iter()
        .collect::<io::Result<Vec<_>>>()
        .map_err(|err| format!("Could not identify the booted and active generations ({err})"))?;
    let profile = Path::new(SYSTEM_PROFILE);
    if protected[1] != system || fs::canonicalize(profile).ok().as_deref() != Some(system) {
        return Err("The active or staged system changed. Skipping generation cleanup".into());
    }
    let expired = old_generations(profile, &protected)
        .map_err(|err| format!("Could not list old system generations ({err})"))?;
    if expired.is_empty() {
        step("No old system generations to prune");
    } else {
        step(&format!("Pruning {} old system generations", expired.len()));
        run(
            Command::new("sudo")
                .args([
                    "-n",
                    "--",
                    "/run/current-system/sw/bin/nix-env",
                    "--profile",
                    SYSTEM_PROFILE,
                    "--delete-generations",
                ])
                .args(expired),
            "Generation cleanup",
        )?;
        // Regenerate the signed Limine menu before collecting pruned closures.
        activate(Action::Boot, system)?;
    }
    step("Collecting unreferenced Nix store paths");
    run(
        Command::new("sudo").args([
            "-n",
            "--",
            "/run/current-system/sw/bin/systemctl",
            "start",
            "nix-gc.service",
        ]),
        "Nix garbage collection",
    )
}

fn update_npm(system: &Path) -> Result {
    progress::phase(86, "Refreshing managed npm packages");
    run(
        Command::new(system.join("sw/bin/npm-update-globals")).stdin(std::process::Stdio::null()),
        "Global npm update",
    )
}

fn maintain(options: &Options, git_dir: &Path) -> Result {
    let system = update(options, git_dir)?;
    progress::target(&system);
    if options.deploy == Action::Build {
        detail(&system.display().to_string());
        return Ok(());
    }
    let action = deployment_action(options.deploy, &system);
    let activation = deploy_system(action, &system);
    if action == Action::Boot {
        activation?;
        detail(&system.display().to_string());
        return Ok(());
    }
    let npm = if activation.is_ok() {
        update_npm(&system)
    } else {
        Ok(())
    };
    if activation.is_ok() && npm.is_ok() {
        progress::phase(92, "Checking services and desktop readiness");
    }
    let health = diagnose();
    let desktop = desktop::diagnose();
    activation.and(npm).and(health)?;
    desktop.map_err(|err| {
        format!("The new system is active. Generation cleanup was skipped because the desktop is not ready. {err}")
    })?;
    progress::phase(96, "Cleaning up old generations");
    clean_up(&system)?;
    detail(&system.display().to_string());
    Ok(())
}

fn execute(options: Options) -> Result {
    match options.action {
        Action::Status => return progress::show(),
        Action::RestartBar => return desktop::restart_bar(),
        Action::Doctor => {
            let services = diagnose();
            let readiness = desktop::diagnose();
            let update = progress::show();
            return services.and(readiness).and(update);
        }
        _ => {}
    }
    let tracked = match options.action {
        Action::Maintain => Some("maintenance"),
        Action::Update => Some("update"),
        Action::Apps => Some("apps"),
        Action::Switch => Some("switch"),
        _ => None,
    };
    let setup = (|| {
        let root = checkout()?;
        env::set_current_dir(&root)
            .map_err(|err| format!("Could not enter the Apostrophe checkout ({err})"))?;
        let git_dir =
            PathBuf::from(git(&["rev-parse", "--absolute-git-dir"])?.trim_end_matches('\n'));
        let lock = lock_checkout(&git_dir)?;
        if let Some(action) = tracked {
            progress::start(action, &root)?;
        }
        Ok::<_, String>((git_dir, lock))
    })();
    let (git_dir, _lock) = setup.inspect_err(|error| {
        if options.action == Action::Switch {
            progress::notify("Apostrophe switch failed", error);
        }
    })?;
    let result = execute_in_checkout(options, &git_dir);
    if tracked.is_some() {
        progress::finish(&result);
    }
    result
}

fn execute_in_checkout(options: Options, git_dir: &Path) -> Result {
    if options.action == Action::Clean {
        return clean_build_caches(git_dir);
    }
    let start = Instant::now();
    let needs_sudo = matches!(
        options.action,
        Action::Maintain | Action::Boot | Action::Switch
    ) || (options.action == Action::Update && options.deploy != Action::Build);
    if needs_sudo {
        progress::phase(5, "Authorizing system changes");
    }
    let _sudo = needs_sudo
        .then(|| SudoSession::start(options.action))
        .transpose()?;
    if matches!(
        options.action,
        Action::Maintain | Action::Update | Action::Switch
    ) {
        progress::phase(7, "Cleaning local Rust build caches");
        if let Err(err) = clean_build_caches(git_dir) {
            detail_error(&err);
        }
    }
    if progress::active() && options.action != Action::Apps {
        progress::phase(9, "Checking free disk space");
        progress::check_space(needs_sudo)?;
    }
    let _inhibitor = if progress::active() {
        progress::phase(12, "Acquiring sleep inhibitor");
        Some(progress::Inhibitor::acquire()?)
    } else {
        None
    };
    let sync_before_build = matches!(options.action, Action::Switch)
        || (matches!(options.action, Action::Maintain | Action::Update)
            && options.deploy != Action::Build);
    if sync_before_build {
        progress::phase(16, "Building and installing Apostrophe helpers");
        step("Syncing Apostrophe helpers before the system build");
        let mut sync = Command::new("make");
        sync.arg("sync");
        if options.offline {
            sync.env("APOS_SYNC_OFFLINE", "1");
        }
        run(&mut sync, "Apostrophe sync")?;
    }
    match options.action {
        Action::Check => {
            tack("look", &options.pins, false)?;
        }
        Action::Maintain | Action::Update => maintain(&options, git_dir)?,
        Action::Apps => {
            progress::phase(35, "Refreshing standalone apps");
            let updaters: Vec<_> = APP_UPDATERS
                .iter()
                .flat_map(|(_, names)| *names)
                .copied()
                .collect();
            update_apps(&updaters)?;
        }
        Action::Doctor | Action::Status | Action::RestartBar => unreachable!(),
        action => {
            let system = build(&options, git_dir)?;
            progress::target(&system);
            deploy_system(deployment_action(action, &system), &system)?;
        }
    }
    step(&format!("Done in {:.1}s", start.elapsed().as_secs_f64()));
    Ok(())
}

fn sibling_program(program: &str) -> PathBuf {
    env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|dir| dir.join(program)))
        .filter(|path| {
            path.is_file()
                && fs::metadata(path)
                    .map(|meta| meta.permissions().mode() & 0o111 != 0)
                    .unwrap_or(false)
        })
        .unwrap_or_else(|| PathBuf::from(program))
}

fn exec_sibling(program: &str, args: &[String]) -> ExitCode {
    let resolved = sibling_program(program);
    let err = Command::new(&resolved).args(args).exec();
    eprintln!("apos  could not start {}: {err}", resolved.display());
    ExitCode::FAILURE
}

fn version_string() -> String {
    if let Some(version) = option_env!("APOS_VERSION") {
        let trimmed = version.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    if let Ok(root) = checkout()
        && let Ok(version) = fs::read_to_string(root.join("VERSION"))
    {
        let trimmed = version.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    fs::read_to_string("/etc/apostrophe-version")
        .ok()
        .map(|text| text.trim().to_string())
        .filter(|text| !text.is_empty())
        .unwrap_or_else(|| "0.0.1".to_string())
}

fn main() -> ExitCode {
    let argv0 = env::args().next().unwrap_or_default();
    let invoked = Path::new(&argv0)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or_default();
    let args: Vec<_> = env::args().skip(1).collect();
    if matches!(invoked, "wabi-desktop" | "apos-desktop") {
        return exec_sibling("apos-desktop", &args);
    }
    if let Some(first) = args.first().map(String::as_str) {
        if DESKTOP_SUBCOMMANDS.contains(&first) {
            return exec_sibling("apos-desktop", &args);
        }
        if first == "notify" {
            return exec_sibling("apos-notify", &args[1..]);
        }
        if first == "notify-ctl" {
            return exec_sibling("apos-notify-ctl", &args[1..]);
        }
    }
    if args == ["--supports-bar-authorization"] || args == ["--supports-bar-authorization-retries"]
    {
        return ExitCode::SUCCESS;
    }
    if args
        .iter()
        .any(|arg| matches!(arg.as_str(), "--help" | "-h" | "help"))
    {
        print!("{HELP}");
        return ExitCode::SUCCESS;
    }
    if args
        .iter()
        .any(|arg| matches!(arg.as_str(), "--version" | "-V" | "version"))
    {
        println!("apos {}", version_string());
        return ExitCode::SUCCESS;
    }

    match Options::parse(args.into_iter()).and_then(execute) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) if err == AUTH_CANCELLED => ExitCode::from(130),
        Err(err) => {
            if !progress::error_rendered() {
                eprintln!("apos  {err}");
            }
            ExitCode::FAILURE
        }
    }
}
