use super::*;
use capture::Rect;
use std::time::{Duration, Instant};

const STARTUP: Duration = Duration::from_secs(5);

struct Options<'a> {
    mode: &'a str,
    desktop: bool,
    mic: bool,
    camera: Option<&'a str>,
    fps: Option<u32>,
    codec: &'a str,
    quality: &'a str,
    preset: &'a str,
}

impl<'a> Options<'a> {
    fn parse(mode: &'a str, args: &'a [String]) -> Result<Self> {
        if !matches!(mode, "region" | "window" | "screen") {
            return Err("Choose region, window, or screen".into());
        }
        let mut options = Self {
            mode,
            desktop: false,
            mic: false,
            camera: None,
            fps: None,
            codec: "h264",
            quality: "med",
            preset: "veryfast",
        };
        for arg in args {
            match arg.as_str() {
                "--desktop" => options.desktop = true,
                "--mic" => options.mic = true,
                "--webcam" => options.camera = Some(""),
                value if value.starts_with("--webcam=") => {
                    options.camera = value.split_once('=').map(|(_, path)| path)
                }
                value if value.starts_with("--fps=") => {
                    let fps: u32 = value[6..].parse()?;
                    if !(1..=240).contains(&fps) {
                        return Err("Recording FPS must be between 1 and 240".into());
                    }
                    options.fps = Some(fps);
                }
                value
                    if value.starts_with("--codec=")
                        && ["h264", "hevc", "vp9", "av1"].contains(&&value[8..]) =>
                {
                    options.codec = &value[8..]
                }
                value
                    if value.starts_with("--quality=")
                        && ["low", "med", "high", "lossless"].contains(&&value[10..]) =>
                {
                    options.quality = &value[10..]
                }
                value
                    if value.starts_with("--preset=")
                        && [
                            "ultrafast",
                            "superfast",
                            "veryfast",
                            "fast",
                            "medium",
                            "slow",
                        ]
                        .contains(&&value[9..]) =>
                {
                    options.preset = &value[9..]
                }
                _ => return Err(format!("Invalid recording option {arg}").into()),
            }
        }
        Ok(options)
    }
}

#[derive(Default)]
struct AudioMix {
    device: Option<String>,
    modules: Vec<u32>,
}

impl AudioMix {
    fn module(&mut self, args: &[&str]) -> Result {
        let id = text(Command::new("pactl").arg("load-module").args(args))?.parse()?;
        self.modules.push(id);
        Ok(())
    }

    fn for_wf(options: &Options) -> Result<Self> {
        let mut mix = Self::default();
        let desktop = options
            .desktop
            .then(|| {
                text(Command::new("pactl").arg("get-default-sink"))
                    .map(|sink| format!("{sink}.monitor"))
            })
            .transpose()?;
        let mic = options
            .mic
            .then(|| text(Command::new("pactl").arg("get-default-source")))
            .transpose()?;
        mix.device = match (desktop, mic) {
            (Some(desktop), Some(mic)) => {
                let name = format!("wabi_record_{}", std::process::id());
                mix.module(&[
                    "module-null-sink",
                    &format!("sink_name={name}"),
                    "sink_properties=device.description=WabiRecording",
                ])?;
                for source in [desktop, mic] {
                    mix.module(&[
                        "module-loopback",
                        &format!("source={source}"),
                        &format!("sink={name}"),
                        "latency_msec=20",
                    ])?;
                }
                Some(format!("{name}.monitor"))
            }
            (desktop, mic) => desktop.or(mic),
        };
        Ok(mix)
    }
}

impl Drop for AudioMix {
    fn drop(&mut self) {
        for module in self.modules.iter().rev() {
            let _ = Command::new("pactl")
                .args(["unload-module", &module.to_string()])
                .status();
        }
    }
}

struct Webcam {
    _player: Running,
    address: String,
    anchor: Rect,
    step: i32,
}

impl Webcam {
    fn open(device: &str, anchor: Rect) -> Result<Self> {
        let device = if device.is_empty() {
            let mut devices: Vec<_> = fs::read_dir("/sys/class/video4linux")?
                .filter_map(std::result::Result::ok)
                .map(|entry| entry.file_name())
                .filter_map(|name| name.into_string().ok())
                .collect();
            devices.sort_by_key(|name| {
                name.strip_prefix("video")
                    .and_then(|n| n.parse::<u32>().ok())
                    .unwrap_or(u32::MAX)
            });
            devices
                .into_iter()
                .map(|name| format!("/dev/{name}"))
                .find(|device| {
                    bytes(Command::new("v4l2-ctl").args(["-d", device, "--list-formats-ext"]))
                        .is_ok_and(|formats| !formats.is_empty())
                })
                .ok_or("No webcam found")?
        } else {
            device.to_owned()
        };
        if !device
            .strip_prefix("/dev/video")
            .is_some_and(|suffix| !suffix.is_empty() && suffix.bytes().all(|b| b.is_ascii_digit()))
        {
            return Err("Choose a webcam device such as /dev/video0".into());
        }
        let mut player = Running(
            Command::new("mpv")
                .args([
                    "--no-config",
                    "--no-audio",
                    "--profile=low-latency",
                    "--no-osc",
                    "--no-border",
                    "--force-window=yes",
                    "--keepaspect-window=no",
                    "--input-default-bindings=no",
                    "--title=Wabi Webcam",
                    "--wayland-app-id=wabi-webcam",
                    &format!("av://v4l2:{device}"),
                ])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .spawn()?,
        );
        let pid = player.0.id();
        let deadline = Instant::now() + Duration::from_secs(4);
        let address = loop {
            let clients: Vec<serde_json::Value> =
                serde_json::from_slice(&bytes(Command::new("hyprctl").args(["-j", "clients"]))?)?;
            if let Some(address) = clients
                .iter()
                .find(|client| {
                    client["pid"].as_u64() == Some(u64::from(pid))
                        && client["class"].as_str() == Some("wabi-webcam")
                })
                .and_then(|client| client["address"].as_str())
            {
                break address.to_owned();
            }
            if Instant::now() >= deadline || player.0.try_wait()?.is_some() {
                return Err("The webcam overlay could not open".into());
            }
            std::thread::sleep(Duration::from_millis(60));
        };
        let webcam = Self {
            _player: player,
            address,
            anchor,
            step: 1,
        };
        webcam.position()?;
        Ok(webcam)
    }

    fn resize(&mut self, delta: i32) -> Result {
        self.step = (self.step + delta).clamp(0, 2);
        self.position()
    }

    fn position(&self) -> Result {
        let anchor = self.anchor;
        let margin = 10.min(anchor.w / 10).min(anchor.h / 10);
        let width = (anchor.w * (18 + self.step * 7) / 100)
            .max(1)
            .min((anchor.h - 2 * margin).max(1) * 16 / 9);
        let height = (width * 9 / 16).max(1);
        let x = anchor.x + anchor.w - width - margin;
        let y = anchor.y + anchor.h - height - margin;
        let window = serde_json::to_string(&format!("address:{}", self.address))?;
        text(Command::new("hyprctl").arg("eval").arg(format!(
            "hl.dispatch(hl.dsp.window.resize({{ window = {window}, x = {width}, y = {height} }})); hl.dispatch(hl.dsp.window.move({{ window = {window}, x = {x}, y = {y} }}))"
        )))?;
        Ok(())
    }
}

fn gpu_command(
    options: &Options,
    monitor: &capture::Monitor,
    region: Option<Rect>,
    fps: u32,
    path: &Path,
) -> Command {
    let quality = match options.quality {
        "low" => "medium",
        "high" => "very_high",
        _ => "high",
    };
    let mut command = Command::new("gpu-screen-recorder");
    if let Some(rect) = region {
        command.args([
            "-w",
            "region",
            "-region",
            &format!("{}x{}+{}+{}", rect.w, rect.h, rect.x, rect.y),
        ]);
    } else {
        command.args(["-w", &monitor.name]);
    }
    command
        .args([
            "-k",
            options.codec,
            "-q",
            quality,
            "-f",
            &fps.to_string(),
            "-fm",
            "cfr",
            "-fallback-cpu-encoding",
            "yes",
            "-o",
        ])
        .arg(path);
    let audio = match (options.desktop, options.mic) {
        (true, true) => Some("default_output|default_input"),
        (true, false) => Some("default_output"),
        (false, true) => Some("default_input"),
        _ => None,
    };
    if let Some(device) = audio {
        command.args(["-a", device, "-ac", "aac"]);
    }
    command
}

fn wf_command(
    options: &Options,
    monitor: &capture::Monitor,
    region: Option<Rect>,
    fps: u32,
    path: &Path,
    audio: &AudioMix,
) -> Command {
    let codec = match options.codec {
        "hevc" => "libx265",
        "vp9" => "libvpx-vp9",
        "av1" if options.quality == "lossless" => "libaom-av1",
        "av1" => "libsvtav1",
        _ => "libx264",
    };
    let mut command = Command::new("wf-recorder");
    command
        .args([
            "-D",
            "--no-dmabuf",
            "-r",
            &fps.to_string(),
            "-c",
            codec,
            "-f",
        ])
        .arg(path);
    if let Some(region) = region {
        command.args(["-g", &region.to_string()]);
    } else {
        command.args(["-o", &monitor.name]);
    }
    if let Some(device) = &audio.device {
        command.args(["--audio-backend=pulse", &format!("--audio={device}")]);
    }
    let bitrate = match options.quality {
        "low" => "2M",
        "high" => "20M",
        _ => "8M",
    };
    if options.quality == "lossless" {
        if codec == "libx265" {
            command.args(["-p", "x265-params=lossless=1"]);
        } else if codec == "libvpx-vp9" {
            command.args(["-p", "lossless=1"]);
        } else if codec == "libaom-av1" {
            command.args(["-p", "crf=0", "-p", "b=0", "-p", "aom-params=lossless=1"]);
        } else {
            command.args(["-p", "crf=0"]);
        }
    } else {
        command.args(["-p", &format!("b={bitrate}")]);
    }
    if matches!(codec, "libx264" | "libx265") {
        command.args(["-p", &format!("preset={}", options.preset)]);
    }
    command
}

enum Attempt {
    Complete,
    Stopped,
    Unavailable(String),
}

fn wait_recorder(
    command: &mut Command,
    control: &Control,
    webcam: &mut Option<Webcam>,
    path: &Path,
) -> Result<Attempt> {
    let backend = command.get_program().to_string_lossy().into_owned();
    let mut child = match command.stdin(Stdio::null()).stdout(Stdio::null()).spawn() {
        Ok(child) => Running(child),
        Err(error) => return Ok(Attempt::Unavailable(format!("{backend}: {error}"))),
    };
    let began = Instant::now();
    let mut stop = None;
    let mut ready = false;
    loop {
        if !ready && path.is_file() && began.elapsed() >= Duration::from_millis(400) {
            ready = true;
            notify("Recording started", "");
        }
        let message = control.message();
        if stop.is_none() && (interrupted() || message.as_deref() == Some("stop")) {
            // Only the supervisor holding this child handle sends the signal.
            unsafe {
                libc::kill(child.0.id() as libc::pid_t, libc::SIGINT);
            }
            stop = Some(Instant::now());
        }
        if let Some("smaller" | "larger") = message.as_deref()
            && let Some(webcam) = webcam
        {
            let _ = webcam.resize(if message.as_deref() == Some("larger") {
                1
            } else {
                -1
            });
        }
        if let Some(status) = child.0.try_wait()? {
            if stop.is_some() {
                return Ok(Attempt::Stopped);
            }
            if status.success() && path.is_file() {
                return Ok(Attempt::Complete);
            }
            let error = format!("{backend} exited with {status}");
            return if ready {
                Err(error.into())
            } else {
                Ok(Attempt::Unavailable(error))
            };
        }
        if stop.is_some_and(|at| at.elapsed() >= Duration::from_secs(10)) {
            return Err("The recorder did not stop in time".into());
        }
        if stop.is_none() && !ready && began.elapsed() >= STARTUP {
            return Ok(Attempt::Unavailable(format!(
                "{backend} did not create its output"
            )));
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn start(options: Options) -> Result {
    let lock = lock("record")?;
    lock.try_lock().map_err(|_| "A recording is already open")?;
    let control = Control::bind("record")?;
    media_ping();
    let monitors = capture::monitors()?;
    let monitor = capture::focused(&monitors)?;
    let selection = if options.mode == "screen" {
        None
    } else {
        let selected = capture::pick_until(options.mode, || {
            control.message().as_deref() == Some("stop")
        })?;
        let Some(selected) = selected else {
            return Ok(());
        };
        Some(selected.rect)
    };
    let fps = options
        .fps
        .unwrap_or((monitor.refresh_rate.round() as u32).clamp(1, 240));
    let directory = media_dir("recording_dir", "Recordings");
    fs::create_dir_all(&directory)?;
    let target = directory.join(filename("Recording", "mp4")?);
    let temporary = tempfile::tempdir_in(&directory)?;
    let path = temporary.path().join("recording.mp4");
    let mut webcam = options
        .camera
        .map(|device| Webcam::open(device, selection.unwrap_or_else(|| monitor.rect())))
        .transpose()?;
    if interrupted() || control.message().as_deref() == Some("stop") {
        return Ok(());
    }
    let mut attempt = if options.codec != "vp9" && options.quality != "lossless" {
        wait_recorder(
            &mut gpu_command(&options, monitor, selection, fps, &path),
            &control,
            &mut webcam,
            &path,
        )
    } else {
        Ok(Attempt::Unavailable(
            "Recording options require the CPU encoder".into(),
        ))
    };
    if let Ok(Attempt::Unavailable(reason)) = &attempt {
        eprintln!("wabi-desktop: {reason}; using wf-recorder");
        if path.exists() {
            if playable(&path) {
                return save(&path, &target);
            }
            fs::remove_file(&path)?;
        }
        if interrupted() || control.message().as_deref() == Some("stop") {
            return Ok(());
        }
        let audio = AudioMix::for_wf(&options)?;
        attempt = wait_recorder(
            &mut wf_command(&options, monitor, selection, fps, &path, &audio),
            &control,
            &mut webcam,
            &path,
        );
    }
    drop(webcam);
    if playable(&path) {
        return save(&path, &target);
    }
    match attempt? {
        Attempt::Stopped => Ok(()),
        Attempt::Unavailable(error) => Err(error.into()),
        Attempt::Complete => Err("The recorder did not produce a playable video".into()),
    }
}

fn playable(path: &Path) -> bool {
    path.is_file()
        && text(
            Command::new("ffprobe")
                .args([
                    "-v",
                    "error",
                    "-select_streams",
                    "v:0",
                    "-show_entries",
                    "stream=codec_name",
                    "-of",
                    "csv=p=0",
                ])
                .arg(path),
        )
        .is_ok_and(|codecs| !codecs.is_empty())
}

fn save(path: &Path, target: &Path) -> Result {
    fs::hard_link(path, target)?;
    register_asset("recording", target)?;
    notify("Recording saved", &target.to_string_lossy());
    Ok(())
}

pub fn run(args: &[String]) -> Result {
    match args {
        [command, mode, options @ ..] if command == "start" => {
            let result = start(Options::parse(mode, options)?);
            media_ping();
            result
        }
        [command] if command == "status" => {
            println!("{}", serde_json::json!({ "is_recording": active()? }));
            Ok(())
        }
        [command] if command == "toggle" => {
            if active()? {
                send_control("record", "stop")
            } else {
                menu::run(&["record".into()])
            }
        }
        [command] if ["stop", "smaller", "larger"].contains(&command.as_str()) => {
            send_control("record", command)
        }
        _ => Err("Use record start region|window|screen, stop, status, smaller, or larger".into()),
    }
}

pub fn active() -> Result<bool> {
    let lock = lock("record")?;
    match lock.try_lock() {
        Ok(()) => Ok(false),
        Err(fs::TryLockError::WouldBlock) => Ok(true),
        Err(fs::TryLockError::Error(error)) => Err(error.into()),
    }
}
