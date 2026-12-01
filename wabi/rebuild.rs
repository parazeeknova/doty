use std::env;
use std::fs::{self, File, OpenOptions, Permissions};
use std::io::{self, IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::Instant;

const LOCKFILE: &str = ".tack/pins.lock.json";
const SYSTEM: &str = ".#nixosConfigurations.apostrophe.config.system.build.toplevel";
const APP_UPDATERS: &[&str] = &[
    "update_portless",
    "update_herdr",
    "update_terminal_browser",
    "update_terminal_code",
    "update_bun",
    "update_cua",
    "update_t3code",
];
const HELP: &str = "Doty · Apostrophe

  doty [update] [PIN ...]   Refresh Tack pins, build, and switch
  doty check [PIN ...]      Preview upstream changes with Tack
  doty build                Build the current checkout
  doty boot                 Build and stage for the next reboot
  doty switch               Build and activate the current checkout
  doty apps                 Refresh standalone applications

Update options:
  --build-only              Build without activating
  --boot                    Stage the validated update for the next reboot
  --no-commit               Leave the validated pin changes for review

Build options:
  --pure                    Use pure Nix evaluation (default is impure)
  --offline                 Use local inputs and outputs for build, boot, or switch

Set DOTY_ROOT to use a specific checkout.
";

type Result<T = ()> = std::result::Result<T, String>;

#[derive(Clone, Copy, PartialEq)]
enum Action {
    Update,
    Check,
    Build,
    Boot,
    Switch,
    Apps,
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
                        "apps" => Some(Action::Apps),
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

        let action = action.unwrap_or(Action::Update);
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
    if io::stdout().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var("TERM").as_deref() != Ok("dumb")
    {
        println!("\x1b[1;36m◆\x1b[0m {message}");
    } else {
        println!("doty  {message}");
    }
}

fn run(command: &mut Command, label: &str) -> Result {
    let status = command
        .status()
        .map_err(|err| format!("{label} could not run ({err})"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{label} failed ({status})"))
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
        && path.join("wabi/rebuild.rs").is_file()
}

fn checkout() -> Result<PathBuf> {
    if let Some(path) = env::var_os("DOTY_ROOT") {
        let path = PathBuf::from(path);
        return if is_checkout(&path) {
            Ok(path)
        } else {
            Err(format!(
                "DOTY_ROOT does not point to a Doty checkout ({})",
                path.display()
            ))
        };
    }
    let cwd = env::current_dir().map_err(|err| err.to_string())?;
    if let Some(path) = cwd.ancestors().find(|path| is_checkout(path)) {
        return Ok(path.to_path_buf());
    }
    if let Some(home) = env::home_dir() {
        let path = home.join("doty");
        if is_checkout(&path) {
            return Ok(path);
        }
    }
    Err("Doty checkout not found. Set DOTY_ROOT or run from the repository".into())
}

fn lock_checkout(git_dir: &Path) -> Result<File> {
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(git_dir.join("doty.lock"))
        .map_err(|err| format!("Could not open the checkout lock ({err})"))?;
    file.try_lock().map_err(|err| match err {
        fs::TryLockError::WouldBlock => "Another Doty command is using this checkout".into(),
        fs::TryLockError::Error(err) => format!("Could not lock the checkout ({err})"),
    })?;
    Ok(file)
}

fn tack(action: &str, pins: &[String]) -> Result {
    let directory = env::current_dir()
        .map_err(|err| err.to_string())?
        .join(".tack");
    let mut command = Command::new("tack");
    command.arg(action).args(pins).env("TACK_DIR", directory);
    if env::var_os("GITHUB_TOKEN").is_none() && env::var_os("GH_TOKEN").is_none() {
        let token = env::var("GITHUB_PERSONAL_ACCESS_TOKEN")
            .ok()
            .or_else(|| fs::read_to_string("/run/secrets/github-token").ok());
        if let Some(token) = token.filter(|value| !value.trim().is_empty()) {
            command.env("GITHUB_TOKEN", token.trim());
        }
    }
    // Tack's terminal progress draws one row per pin. Keep Doty's output to
    // the final pin changes and warnings, with the full output on failure.
    let output = command
        .output()
        .map_err(|err| format!("Tack {action} could not run ({err})"))?;
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    if !output.status.success() {
        eprint!("{stdout}{stderr}");
        return Err(format!("Tack {action} failed ({})", output.status));
    }

    let mut has_changes = false;
    for line in stdout.lines().filter(|line| !line.ends_with(": unchanged")) {
        println!("      {line}");
        has_changes = true;
    }
    for line in stderr.lines() {
        eprintln!("      {line}");
    }
    if !has_changes {
        step("Tack pins are current");
    }
    Ok(())
}

fn build(options: &Options, git_dir: &Path) -> Result<PathBuf> {
    step("Building Apostrophe");
    let out_link = git_dir.join("doty-result");
    let monitored = io::stderr().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var("TERM").as_deref() != Ok("dumb");
    let mut args = vec!["build", "--no-write-lock-file", "--no-update-lock-file"];
    if options.impure {
        args.push("--impure");
    }
    if options.offline {
        args.push("--offline");
    }
    args.push(SYSTEM);

    let mut command = Command::new(if monitored { "nom" } else { "nix" });
    command.args(&args).arg("--out-link").arg(&out_link);
    match command.status() {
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
        Command::new("nixos-rebuild")
            .args([action, "--elevate", "sudo", "--store-path"])
            .arg(system),
        "NixOS activation",
    )
}

fn read_lock() -> Result<Option<Vec<u8>>> {
    match fs::read(LOCKFILE) {
        Ok(contents) => Ok(Some(contents)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(format!("Could not read the Tack lockfile ({err})")),
    }
}

fn restore_lock(original: &[u8], candidate: &Option<Vec<u8>>, permissions: Permissions) -> Result {
    if &read_lock()? != candidate {
        return Err("The lockfile changed during the run and was left for review".into());
    }
    let temporary = PathBuf::from(format!(".tack/.doty-lock-{}", std::process::id()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .map_err(|err| format!("Could not prepare lockfile restore ({err})"))?;
    let result = (|| {
        file.set_permissions(permissions)?;
        file.write_all(original)?;
        fs::rename(&temporary, LOCKFILE)
    })();
    if let Err(err) = result {
        let _ = fs::remove_file(temporary);
        return Err(format!("Could not restore the Tack lockfile ({err})"));
    }
    step("Restored the previous Tack lockfile");
    Ok(())
}

fn update(options: &Options, git_dir: &Path) -> Result<PathBuf> {
    git(&["ls-files", "--error-unmatch", "--", LOCKFILE])?;
    if !git(&["status", "--porcelain=v1", "--", LOCKFILE])?.is_empty() {
        return Err(
            "The Tack lockfile has local changes. Review it or run doty build to validate it"
                .into(),
        );
    }

    let original = read_lock()?.ok_or("The tracked Tack lockfile is missing")?;
    let permissions = fs::metadata(LOCKFILE)
        .map_err(|err| format!("Could not inspect the Tack lockfile ({err})"))?
        .permissions();
    step("Refreshing Tack pins");
    let updated = tack("update", &options.pins);
    let candidate = read_lock()?;
    let changed = candidate.as_deref() != Some(original.as_slice());

    let result = updated.and_then(|()| {
        if candidate.is_none() {
            return Err("Tack did not leave a lockfile".into());
        }
        build(options, git_dir)
    });
    let system = match result {
        Ok(system) => system,
        Err(err) if changed => {
            return match restore_lock(&original, &candidate, permissions) {
                Ok(()) => Err(err),
                Err(restore) => Err(format!("{err}\n{restore}")),
            };
        }
        Err(err) => return Err(err),
    };

    if changed {
        if read_lock()? != candidate {
            return Err(
                "The Tack lockfile changed during the build. Run doty build again to validate it"
                    .into(),
            );
        }
        if options.commit {
            step("Committing validated Tack pins");
            run(
                Command::new("git").args([
                    "commit",
                    "--no-gpg-sign",
                    "--only",
                    "-m",
                    "chore[PINS]: update Tack inputs",
                    "--",
                    LOCKFILE,
                ]),
                "Tack lockfile commit",
            )?;
        } else {
            step("Validated Tack pins are ready for review");
        }
    }
    Ok(system)
}

fn update_apps() -> Result {
    step("Building standalone application updaters");
    let mut command = Command::new("nix");
    command.args([
        "develop",
        "--impure",
        "--command",
        "cargo",
        "build",
        "--release",
        "--manifest-path",
        "wabi/Cargo.toml",
    ]);
    for updater in APP_UPDATERS {
        command.args(["--bin", updater]);
    }
    run(&mut command, "Application updater build")?;

    // Several updaters edit the same Nix file. Serialize those writes.
    for updater in APP_UPDATERS {
        let program = Path::new("wabi/target/release").join(updater);
        run(&mut Command::new(program), updater)?;
    }
    if let Some(rea) = env::home_dir()
        .map(|home| home.join(".npm-global/bin/rea"))
        .filter(|path| path.is_file())
    {
        run(Command::new(rea).arg("update"), "REA update")?;
    }

    step("Standalone application updates are ready for review");
    Ok(())
}

fn execute(options: Options) -> Result {
    let root = checkout()?;
    env::set_current_dir(&root)
        .map_err(|err| format!("Could not enter the Doty checkout ({err})"))?;
    let git_dir = PathBuf::from(git(&["rev-parse", "--absolute-git-dir"])?.trim_end_matches('\n'));
    let _lock = lock_checkout(&git_dir)?;
    let start = Instant::now();

    match options.action {
        Action::Check => {
            step("Checking Tack pins");
            tack("look", &options.pins)?;
        }
        Action::Apps => update_apps()?,
        action => {
            let system = if action == Action::Update {
                update(&options, &git_dir)?
            } else {
                build(&options, &git_dir)?
            };
            let deploy = if action == Action::Update {
                options.deploy
            } else {
                action
            };
            activate(deploy, &system)?;
            println!("      {}", system.display());
        }
    }
    step(&format!("Done in {:.1}s", start.elapsed().as_secs_f64()));
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args().skip(1).collect();
    if args
        .iter()
        .any(|arg| matches!(arg.as_str(), "--help" | "-h" | "help"))
    {
        print!("{HELP}");
        return ExitCode::SUCCESS;
    }

    match Options::parse(args.into_iter()).and_then(execute) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("doty  {err}");
            ExitCode::FAILURE
        }
    }
}
