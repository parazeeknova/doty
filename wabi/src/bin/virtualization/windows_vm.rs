use serde::{Deserialize, Serialize};
use std::env;
use std::fs::{self, DirBuilder, File, OpenOptions, TryLockError};
use std::io::{self, IsTerminal, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

const NAME: &str = "doty-windows-vm";
const UNIT: &str = "doty-windows-vm.service";
const CONFIG: &str = "/etc/doty/windows-vm.toml";
// Dockur Windows 6.06, including its QEMU and VirtIO driver versions.
const IMAGE: &str = "docker.io/dockurr/windows@sha256:59f8bed19cfd49cf1701debe34f9df6311e61a4e2ae68aa9f41206e2184e31cc";
const GUEST_USER: &str = "Doty";
// FreeRDP SDL reports CONNECT_CANCELLED when the desktop window is closed.
const RDP_CANCELLED: i32 = 145;

#[derive(Deserialize)]
struct Config {
    ram_gib: u32,
    vcpus: u32,
    disk_gib: u32,
    storage_path: PathBuf,
    iso_path: Option<PathBuf>,
    guest_profile_path: Option<PathBuf>,
    rdp_port: u16,
    console_port: u16,
    timezone: Option<String>,
}

struct Vm {
    cfg: Config,
    home: PathBuf,
    storage: PathBuf,
}

#[derive(Default)]
struct ServiceState {
    active: String,
    invocation: String,
}

#[derive(Serialize)]
struct Status {
    state: &'static str,
    vcpus: u32,
    ram_gib: u32,
    disk_gib: u32,
}

impl Vm {
    fn load() -> Result<Self> {
        let home = PathBuf::from(env::var_os("HOME").ok_or("HOME is unset")?);
        let config_path = env::var_os("DOTY_WINDOWS_VM_CONFIG")
            .map_or_else(|| PathBuf::from(CONFIG), PathBuf::from);
        let cfg: Config = toml::from_str(
            &fs::read_to_string(&config_path)
                .map_err(|error| format!("Cannot read {}: {error}", config_path.display()))?,
        )?;
        let storage = home.join(&cfg.storage_path);
        Ok(Self { cfg, home, storage })
    }

    fn password_path(&self) -> PathBuf {
        self.storage.join("doty-password")
    }

    fn installed(&self) -> bool {
        self.storage.join("doty-rdp-ready").is_file()
    }

    fn bootable_disk(&self) -> bool {
        let disk = self.storage.join("disk");
        disk.join("data.img").is_file() && disk.join("windows.boot").is_file()
    }

    fn iso(&self) -> Result<PathBuf> {
        if let Some(path) = &self.cfg.iso_path {
            return validate_iso(&self.home.join(path));
        }

        let downloads = Command::new("xdg-user-dir")
            .arg("DOWNLOAD")
            .output()
            .ok()
            .filter(|output| output.status.success())
            .and_then(|output| String::from_utf8(output.stdout).ok())
            .map(|path| PathBuf::from(path.trim()))
            .filter(|path| path.is_absolute() && path != &self.home)
            .unwrap_or_else(|| self.home.join("Downloads"));

        let mut matches = Vec::new();
        for entry in fs::read_dir(&downloads)
            .map_err(|error| format!("Cannot scan {}: {error}", downloads.display()))?
        {
            let entry = entry?;
            let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
            let normalized = name.replace(['-', '_', ' '], "");
            if name.ends_with(".iso")
                && (normalized.contains("windows11") || normalized.contains("win11"))
                && entry.path().is_file()
            {
                matches.push(entry.path());
            }
        }

        match matches.as_slice() {
            [path] => validate_iso(path),
            [] => Err(format!(
                "Put a Windows 11 x64 ISO in {} or set doty.windowsVm.isoPath",
                downloads.display()
            )
            .into()),
            _ => Err(format!(
                "Multiple Windows 11 ISOs in {}. Set doty.windowsVm.isoPath to select one",
                downloads.display()
            )
            .into()),
        }
    }

    fn password(&self) -> Result<String> {
        let path = self.password_path();
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(&path)
            .map_err(|error| {
                format!("Cannot read the VM credential {}: {error}", path.display())
            })?;
        let metadata = file.metadata()?;
        if !metadata.is_file() || metadata.uid() != uid() || metadata.mode() & 0o077 != 0 {
            return Err(format!("{} must be a private regular file", path.display()).into());
        }

        let mut password = String::new();
        file.take(128).read_to_string(&mut password)?;
        if password.len() != 36 || !password.bytes().all(|byte| byte.is_ascii_graphic()) {
            return Err("Invalid generated VM credential".into());
        }
        Ok(password)
    }

    fn setup_password(&self) -> Result<String> {
        let path = self.password_path();
        if !path.exists() {
            let mut random = [0_u8; 16];
            File::open("/dev/urandom")?.read_exact(&mut random)?;
            let mut temporary = tempfile::NamedTempFile::new_in(&self.storage)?;
            write!(temporary, "Wv9!")?;
            for byte in random {
                write!(temporary, "{byte:02x}")?;
            }
            temporary.as_file().sync_all()?;
            temporary.persist_noclobber(path)?;
        }
        self.password()
    }

    fn serve(&self) -> Result<()> {
        if uid() == 0 {
            return Err("Run the Windows VM as your desktop user".into());
        }

        let kvm = OpenOptions::new()
            .read(true)
            .write(true)
            .open("/dev/kvm")
            .map_err(|error| format!("Cannot open /dev/kvm. Check firmware virtualization and KVM permissions: {error}"))?;
        // KVM_GET_API_VERSION verifies the device before starting Podman.
        if unsafe { libc::ioctl(kvm.as_raw_fd(), 0xae00) } != 12 {
            return Err("KVM is unavailable".into());
        }

        let iso = if self.bootable_disk() {
            None
        } else if self.installed() {
            return Err("The installed Windows disk or its Dockur boot state is missing".into());
        } else {
            Some(self.iso()?)
        };
        let storage = private_storage(&self.storage)?;
        let shared_path = self.home.join("Windows");
        let shared = self.home.canonicalize()?.join("Windows");
        if storage.starts_with(&shared) || shared.starts_with(&storage) {
            return Err("VM storage and ~/Windows must be separate directories".into());
        }
        create_dir(&shared_path, 0o700)?;
        if shared_path.canonicalize()? != shared
            || !shared.is_dir()
            || shared.metadata()?.uid() != uid()
        {
            return Err("~/Windows must be a directory inside your home owned by you".into());
        }
        let disk_path = storage.join("disk");
        create_dir(&disk_path, 0o700)?;
        if disk_path.canonicalize()? != disk_path || !disk_path.is_dir() {
            return Err("The disk directory must be inside Windows VM storage".into());
        }

        if let Some(iso) = &iso {
            // Dockur temporarily stages the installer and its expanded image.
            let overhead = iso.metadata()?.len().div_ceil(1 << 30).saturating_mul(3);
            if !disk_path.join("data.img").is_file() {
                check_free_space(&disk_path, u64::from(self.cfg.disk_gib) + overhead)?;
            }
        }
        let password = self.setup_password()?;

        let mut podman = Command::new("podman");
        podman.args([
            "--remote=false",
            "run",
            "--rm",
            "--name",
            NAME,
            "--sdnotify=conmon",
            "--restart=no",
            "--http-proxy=false",
            "--stop-timeout=120",
            "--device=/dev/kvm",
            "--group-add=keep-groups",
        ]);
        podman.args([
            "-p",
            &format!("127.0.0.1:{}:3389/tcp", self.cfg.rdp_port),
            "-p",
            &format!("127.0.0.1:{}:8006/tcp", self.cfg.console_port),
        ]);
        podman.args(["--env", "PASSWORD"]).env("PASSWORD", password);

        let timezone = self.cfg.timezone.as_deref().unwrap_or("UTC");
        for (name, value) in [
            ("VERSION", "11"),
            ("EDITION", "pro"),
            ("USERNAME", GUEST_USER),
            ("PROTECT", "Y"),
            ("TZ", timezone),
            ("RAM_SIZE", &format!("{}G", self.cfg.ram_gib)),
            ("CPU_CORES", &self.cfg.vcpus.to_string()),
            ("DISK_SIZE", &format!("{}G", self.cfg.disk_gib)),
            ("DISK_FMT", "raw"),
            ("DISK_CACHE", "none"),
            ("DISK_DISCARD", "unmap"),
            ("NETWORK", "user"),
            ("VGA", "virtio"),
            ("GPU", "N"),
        ] {
            podman.args(["--env", &format!("{name}={value}")]);
        }
        let hook = PathBuf::from(
            env::var_os("DOTY_WINDOWS_VM_START_HOOK")
                .ok_or("The Windows VM package is missing its container startup hook")?,
        );
        bind(&mut podman, &disk_path, "/storage", false)?;
        bind(&mut podman, &shared, "/shared", false)?;
        bind(&mut podman, &hook, "/run/start.sh", true)?;
        if let Some(iso) = &iso {
            bind(&mut podman, iso, "/custom.iso", true)?;
            if let Some(profile) = &self.cfg.guest_profile_path {
                bind(&mut podman, profile, "/doty-oem", true)?;
            }
        }

        Err(podman.arg(IMAGE).exec().into())
    }

    fn status(&self) -> Status {
        let service = service_state().unwrap_or_default();
        let installed = self.installed();
        let state = match service.active.as_str() {
            "activating" => "starting",
            "deactivating" => "stopping",
            "active" if !installed => "installing",
            "active" if rdp_ready(self.cfg.rdp_port) => "running",
            "active" => "starting",
            "failed" => "failed",
            "inactive" if installed => "stopped",
            "inactive" if self.password_path().exists() => "setup_paused",
            "inactive" => "setup",
            _ => "unavailable",
        };
        Status {
            state,
            vcpus: self.cfg.vcpus,
            ram_gib: self.cfg.ram_gib,
            disk_gib: self.cfg.disk_gib,
        }
    }

    fn launch(&self, keep_alive: bool) -> Result<()> {
        let runtime = env::var_os("XDG_RUNTIME_DIR").ok_or("XDG_RUNTIME_DIR is unset")?;
        let session = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW)
            .open(PathBuf::from(runtime).join("doty-windows-vm.lock"))?;
        match session.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => {
                notify("Windows already has a desktop or setup session");
                return Ok(());
            }
            Err(TryLockError::Error(error)) => return Err(error.into()),
        }

        let installed = self.installed();
        if !installed && !self.bootable_disk() {
            self.iso()?;
        }
        notify(if installed {
            "Starting Windows…"
        } else {
            "Preparing the Windows installer…"
        });
        systemctl("start")?;
        let invocation = service_state()?.invocation;
        let result = self.connect(&invocation, installed);

        // A new service invocation owns its own shutdown.
        // Leave setup running if Remote Desktop needs attention.
        if !keep_alive && (installed || result.is_ok()) && same_invocation(&invocation) {
            systemctl("stop")?;
        }
        result
    }

    fn connect(&self, invocation: &str, installed: bool) -> Result<()> {
        let timeout = Duration::from_secs(if installed { 120 } else { 2700 });
        let start = Instant::now();
        let mut console_opened = installed;
        loop {
            if !same_invocation(invocation) {
                return Err(
                    "Windows stopped before Remote Desktop was ready. See doty-windows-vm logs"
                        .into(),
                );
            }
            if rdp_ready(self.cfg.rdp_port) {
                break;
            }
            if !console_opened && console_ready(self.cfg.console_port) {
                console_opened = true;
                self.open_console()?;
                notify(
                    "Windows Setup runs unattended. Run doty-windows-vm credentials for the console login",
                );
            }
            if start.elapsed() >= timeout {
                return Err(
                    "Remote Desktop is still unavailable. Check doty-windows-vm console or logs"
                        .into(),
                );
            }
            thread::sleep(Duration::from_secs(1));
        }

        let password = self.password()?;
        if !installed {
            File::create(self.storage.join("doty-rdp-ready"))?;
        }
        self.rdp(&password, invocation)
    }

    fn rdp(&self, password: &str, invocation: &str) -> Result<()> {
        let (width, height, scale) = display_size();
        let client_config = self.storage.join("rdp");
        create_dir(&client_config, 0o700)?;
        let mut client = Command::new("sdl-freerdp");
        client
            .arg("/args-from:stdin")
            .env("SDL_VIDEO_DRIVER", "wayland")
            .env("SDL_RENDER_DRIVER", "software")
            .env("XDG_CONFIG_HOME", client_config)
            .stdin(Stdio::piped());
        let mut child = client.spawn()?;
        let sent = {
            let mut input = child.stdin.take().expect("FreeRDP stdin was piped");
            writeln!(
                input,
                "/v:127.0.0.1:{}\n/u:{GUEST_USER}\n/p:{password}\n/cert:tofu\n/auth-pkg-list:!kerberos\n/t:Windows 11 VM\n/size:{width}x{height}\n+dynamic-resolution\n/scale:{scale}\n/gfx:AVC420\n/clipboard:files-to:off\n/sound:sys:pulse\n/microphone:sys:pulse\n-grab-keyboard\n-auto-reconnect",
                self.cfg.rdp_port
            )
        };
        if let Err(error) = sent {
            let _ = child.kill();
            child.wait()?;
            return Err(error.into());
        }

        let status = loop {
            if let Some(status) = child.try_wait()? {
                break status;
            }
            if service_state()
                .is_ok_and(|state| state.invocation != invocation || state.active != "active")
            {
                let _ = child.kill();
                child.wait()?;
                return Ok(());
            }
            thread::sleep(Duration::from_millis(750));
        };
        // FreeRDP may exit before QEMU finishes a shutdown initiated in Windows.
        if !status.success() && status.code() != Some(RDP_CANCELLED) {
            for _ in 0..4 {
                if !same_invocation(invocation) {
                    return Ok(());
                }
                thread::sleep(Duration::from_millis(500));
            }
            return Err(format!(
                "FreeRDP exited with {status}. Check the Windows console if setup is still running"
            )
            .into());
        }
        Ok(())
    }

    fn open_console(&self) -> Result<()> {
        let url = format!("http://127.0.0.1:{}/", self.cfg.console_port);
        Command::new("xdg-open").arg(url).spawn()?;
        Ok(())
    }
}

fn uid() -> u32 {
    unsafe { libc::getuid() }
}

fn create_dir(path: &Path, mode: u32) -> io::Result<()> {
    match DirBuilder::new().mode(mode).create(path) {
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Ok(()),
        result => result,
    }
}

fn private_storage(path: &Path) -> Result<PathBuf> {
    create_dir(path, 0o700)?;
    let path = path.canonicalize()?;
    let metadata = path.metadata()?;
    if !metadata.is_dir() || metadata.uid() != uid() || metadata.mode() & 0o077 != 0 {
        return Err(format!(
            "{} must be a directory owned by you with mode 0700",
            path.display()
        )
        .into());
    }
    Ok(path)
}

fn validate_iso(path: &Path) -> Result<PathBuf> {
    let path = path
        .canonicalize()
        .map_err(|error| format!("Cannot open Windows ISO {}: {error}", path.display()))?;
    let metadata = path.metadata()?;
    if !metadata.is_file() || metadata.len() == 0 {
        return Err(format!("{} must be a nonempty ISO file", path.display()).into());
    }
    Ok(path)
}

fn check_free_space(path: &Path, gib: u64) -> Result<()> {
    let directory = File::open(path)?;
    let mut stat = std::mem::MaybeUninit::<libc::statvfs>::uninit();
    // fstatvfs initializes the output only when it succeeds.
    if unsafe { libc::fstatvfs(directory.as_raw_fd(), stat.as_mut_ptr()) } != 0 {
        return Err(io::Error::last_os_error().into());
    }
    let stat = unsafe { stat.assume_init() };
    let available = stat.f_bavail.saturating_mul(stat.f_frsize) >> 30;
    if available < gib {
        return Err(format!("{} has {available} GiB free. Setup requires {gib} GiB for the disk and installer staging", path.display()).into());
    }
    Ok(())
}

fn bind(command: &mut Command, path: &Path, target: &str, read_only: bool) -> Result<()> {
    let source = path.to_str().ok_or("Podman bind paths must be UTF-8")?;
    if source.contains([',', '"', '\n', '\r']) {
        return Err(format!("Unsupported characters in Podman bind path ({source})").into());
    }
    let access = if read_only { ",ro" } else { "" };
    command.args([
        "--mount",
        &format!("type=bind,source={source},target={target},bind-nonrecursive,bind-propagation=private{access}"),
    ]);
    Ok(())
}

fn systemctl(action: &str) -> Result<()> {
    if !Command::new("systemctl")
        .args(["--user", action, UNIT])
        .status()?
        .success()
    {
        return Err(format!("Could not {action} Windows. See doty-windows-vm logs").into());
    }
    Ok(())
}

fn service_state() -> Result<ServiceState> {
    let output = Command::new("systemctl")
        .args([
            "--user",
            "show",
            UNIT,
            "--property=ActiveState,InvocationID,LoadState",
        ])
        .output()?;
    if !output.status.success() {
        return Err("Cannot read the Windows user service".into());
    }
    let text = String::from_utf8(output.stdout)?;
    let mut state = ServiceState::default();
    for line in text.lines() {
        if let Some(active) = line.strip_prefix("ActiveState=") {
            state.active = active.to_owned();
        }
        if let Some(invocation) = line.strip_prefix("InvocationID=") {
            state.invocation = invocation.to_owned();
        }
        if line == "LoadState=not-found" {
            return Err("The Windows user service is missing".into());
        }
    }
    Ok(state)
}

fn same_invocation(invocation: &str) -> bool {
    !invocation.is_empty()
        && service_state()
            .is_ok_and(|state| state.active == "active" && state.invocation == invocation)
}

fn tcp(port: u16) -> io::Result<TcpStream> {
    TcpStream::connect_timeout(
        &SocketAddr::from((Ipv4Addr::LOCALHOST, port)),
        Duration::from_millis(300),
    )
}

fn console_ready(port: u16) -> bool {
    fn http_status(port: u16) -> io::Result<[u8; 12]> {
        let mut stream = tcp(port)?;
        stream.set_read_timeout(Some(Duration::from_millis(350)))?;
        stream.set_write_timeout(Some(Duration::from_millis(350)))?;
        stream.write_all(b"GET / HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n")?;
        let mut response = [0; 12];
        stream.read_exact(&mut response)?;
        Ok(response)
    }
    matches!(
        http_status(port).as_ref(),
        Ok(b"HTTP/1.1 401" | b"HTTP/1.0 401")
    )
}

fn rdp_ready(port: u16) -> bool {
    fn negotiate(port: u16) -> io::Result<bool> {
        let mut stream = tcp(port)?;
        stream.set_read_timeout(Some(Duration::from_millis(350)))?;
        stream.set_write_timeout(Some(Duration::from_millis(350)))?;
        // The host port accepts connections before Windows starts listening.
        // Check for an X.224 Connection Confirm without submitting credentials.
        stream.write_all(&[3, 0, 0, 19, 14, 0xe0, 0, 0, 0, 0, 0, 1, 0, 8, 0, 3, 0, 0, 0])?;
        let mut response = [0; 19];
        stream.read_exact(&mut response)?;
        Ok(response[..4] == [3, 0, 0, 19] && response[5] == 0xd0 && response[11] == 2)
    }
    negotiate(port).unwrap_or(false)
}

fn display_size() -> (u64, u64, u16) {
    let monitor = Command::new("hyprctl")
        .args(["monitors", "-j"])
        .output()
        .ok()
        .and_then(|output| serde_json::from_slice::<Vec<serde_json::Value>>(&output.stdout).ok())
        .and_then(|monitors| {
            monitors
                .into_iter()
                .find(|monitor| monitor["focused"] == true)
        });
    let Some(monitor) = monitor else {
        return (1280, 720, 100);
    };

    let scale = monitor["scale"]
        .as_f64()
        .filter(|scale| *scale > 0.0)
        .unwrap_or(1.0);
    let width = monitor["width"].as_u64().unwrap_or(1280);
    let height = monitor["height"].as_u64().unwrap_or(720);
    // Start at 90% of the focused monitor's logical size. RDP follows the
    // compositor's actual window size after it maps.
    let width = (width as f64 / scale * 0.9).round() as u64;
    let height = (height as f64 / scale * 0.9).round() as u64;
    let rdp_scale = if scale >= 1.7 {
        180
    } else if scale >= 1.3 {
        140
    } else {
        100
    };
    (width.clamp(640, 4096), height.clamp(480, 4096), rdp_scale)
}

fn notify(message: &str) {
    let _ = Command::new("notify-send")
        .args(["Windows 11 VM", message])
        .status();
}

fn run(args: &[String]) -> Result<()> {
    if args == ["logs"] {
        return Err(Command::new("journalctl")
            .args(["--user", "-u", UNIT, "-n", "100", "-f"])
            .exec()
            .into());
    }
    let vm = Vm::load()?;
    match args.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        ["serve"] => vm.serve(),
        ["launch"] => vm.launch(false),
        ["launch", "--keep-alive"] => vm.launch(true),
        ["stop"] => systemctl("stop"),
        ["status"] => {
            println!("{}", serde_json::to_string(&vm.status())?);
            Ok(())
        }
        ["console"] => vm.open_console(),
        ["credentials"] => {
            if !io::stdout().is_terminal() {
                return Err("Display VM credentials in an interactive terminal".into());
            }
            println!("{GUEST_USER}\n{}", vm.password()?);
            Ok(())
        }
        _ => Err("Usage: doty-windows-vm launch [--keep-alive] | status | stop | console | credentials | logs".into()),
    }
}

fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    if let Err(error) = run(&args) {
        eprintln!("{NAME}: {error}");
        if matches!(
            args.first().map(String::as_str),
            Some("launch" | "stop" | "console")
        ) {
            notify(&error.to_string());
        }
        std::process::exit(1);
    }
}
