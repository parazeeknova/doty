use serde::{Deserialize, Serialize};
use std::fs::{self, OpenOptions};
use std::io::{self, BufRead, BufReader};
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::mpsc::{Receiver, sync_channel};
use std::thread;
use std::time::{Duration, Instant};
use wabi::battery::{BatterySnapshot, battery_state_dir, find_battery_dir, read_battery};
use wabi::battery_alerts::Alerts;
use wabi::battery_charge::reconcile_charge;
use wabi::power_lid::Lid;
use wabi::{atomic_write_json, quickshell_dir, read_json};

#[derive(Serialize, Deserialize)]
#[serde(default)]
struct Settings {
    automation_enabled: bool,
    low_battery_threshold: u8,
    low_profile: String,
    bat_profile: String,
    ac_profile: String,
    bat_screen_brightness: u8,
    bat_kbd_brightness: u8,
    ac_screen_brightness: u8,
    ac_kbd_brightness: u8,
    low_screen_brightness: u8,
    low_kbd_brightness: u8,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            automation_enabled: true,
            low_battery_threshold: 25,
            low_profile: "Quiet".into(),
            bat_profile: "Balanced".into(),
            ac_profile: "Performance".into(),
            bat_screen_brightness: 70,
            bat_kbd_brightness: 33,
            ac_screen_brightness: 100,
            ac_kbd_brightness: 90,
            low_screen_brightness: 30,
            low_kbd_brightness: 0,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Source {
    Ac,
    Battery,
    Low,
}

impl Source {
    fn from_reading(battery: &BatterySnapshot, settings: &Settings) -> Self {
        if battery.on_ac {
            Self::Ac
        } else if battery.capacity < settings.low_battery_threshold.clamp(5, 95) {
            Self::Low
        } else {
            Self::Battery
        }
    }

    fn label(self) -> (&'static str, &'static str) {
        match self {
            Self::Ac => ("AC connected", "battery-charging"),
            Self::Battery => ("On battery", "battery"),
            Self::Low => ("Low battery", "battery-low"),
        }
    }
}

struct Preset {
    profile: String,
    screen: u8,
    keyboard: u8,
}

impl Settings {
    fn preset(&self, source: Source) -> Preset {
        let (profile, screen, keyboard) = match source {
            Source::Ac => (
                &self.ac_profile,
                self.ac_screen_brightness,
                self.ac_kbd_brightness,
            ),
            Source::Battery => (
                &self.bat_profile,
                self.bat_screen_brightness,
                self.bat_kbd_brightness,
            ),
            Source::Low => (
                &self.low_profile,
                self.low_screen_brightness,
                self.low_kbd_brightness,
            ),
        };
        Preset {
            profile: profile.clone(),
            screen: screen.clamp(5, 100),
            keyboard: keyboard.min(100),
        }
    }
}

fn successful(program: &str, args: &[&str]) -> bool {
    Command::new(program)
        .args(args)
        .status()
        .is_ok_and(|status| status.success())
}

fn set_keyboard_brightness(percent: u8) -> bool {
    let Some(device) = wabi::find_kbd_backlight_device() else {
        return true;
    };
    let max_path = Path::new("/sys/class/leds")
        .join(&device)
        .join("max_brightness");
    let Some(max) = wabi::read_trimmed(&max_path).and_then(|value| value.parse::<u32>().ok())
    else {
        return false;
    };
    let brightness = (max * u32::from(percent) + 50) / 100;
    successful(
        "brightnessctl",
        &["-d", &device, "set", &brightness.to_string()],
    )
}

#[derive(Default)]
struct AppliedPreset {
    profile: Option<String>,
    screen: Option<u8>,
    keyboard: Option<u8>,
}

impl AppliedPreset {
    fn apply(&mut self, preset: &Preset) {
        if self.profile.as_ref() != Some(&preset.profile)
            && successful("asusctl", &["profile", "set", &preset.profile])
        {
            self.profile = Some(preset.profile.clone());
        }
        if self.keyboard != Some(preset.keyboard) && set_keyboard_brightness(preset.keyboard) {
            self.keyboard = Some(preset.keyboard);
        }
        if self.screen != Some(preset.screen)
            && successful(
                "brightnessctl",
                &["--class=backlight", "set", &format!("{}%", preset.screen)],
            )
        {
            self.screen = Some(preset.screen);
        }
    }
}

fn power_events() -> Receiver<()> {
    let (sender, receiver) = sync_channel(1);
    if let Err(error) = wabi::power_lid::listen(sender.clone()) {
        eprintln!("Could not listen for lid events: {error}");
    }
    thread::spawn(move || {
        loop {
            let monitor = Command::new("udevadm")
                .args([
                    "monitor",
                    "--udev",
                    "--subsystem-match=power_supply",
                    "--subsystem-match=drm",
                ])
                .stdout(Stdio::piped())
                .spawn();
            if let Ok(mut monitor) = monitor {
                if let Some(stdout) = monitor.stdout.take() {
                    for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                        if line
                            .strip_prefix("UDEV")
                            .is_some_and(|event| event.trim_start().starts_with('['))
                        {
                            let _ = sender.try_send(());
                        }
                    }
                }
                let _ = monitor.wait();
            }
            thread::sleep(Duration::from_secs(3));
        }
    });
    receiver
}

fn main() -> io::Result<()> {
    let Some(battery_dir) = find_battery_dir() else {
        return Ok(());
    };
    let state_dir = battery_state_dir();
    fs::create_dir_all(&state_dir)?;
    let daemon_lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(state_dir.join("daemon.lock"))?;
    match daemon_lock.try_lock() {
        Ok(()) => {}
        Err(std::fs::TryLockError::WouldBlock) => return Ok(()),
        Err(std::fs::TryLockError::Error(error)) => return Err(error),
    }

    let settings_path = quickshell_dir().join("battery_popup/settings.json");
    let mut settings = read_json::<Settings>(&settings_path).unwrap_or_default();
    if !settings_path.exists() {
        let _ = atomic_write_json(&settings_path, &settings);
    }
    let mut source = None;
    let mut applied = AppliedPreset::default();
    let mut charge_error = String::new();
    let events = power_events();
    let mut alerts = Alerts::default();
    let mut lid = Lid::new();
    let mut lid_error = String::new();
    let mut offline_since = None;

    loop {
        if let Some(lid) = &mut lid {
            if let Err(error) = lid.refresh() {
                if lid_error != error.to_string() {
                    lid_error = error.to_string();
                    eprintln!("{lid_error}");
                }
            } else {
                lid_error.clear();
            }
        }
        if let Some(battery) = read_battery(&battery_dir) {
            alerts.update(&battery);
            if battery.on_ac {
                offline_since = None;
            } else {
                offline_since.get_or_insert_with(Instant::now);
            }
            let unplugged =
                offline_since.is_some_and(|since| since.elapsed() >= Duration::from_secs(2));
            if let Some(updated) = read_json(&settings_path) {
                settings = updated;
            }
            match reconcile_charge(&battery_dir, &battery, unplugged) {
                Ok(()) => charge_error.clear(),
                Err(error) if charge_error != error.to_string() => {
                    charge_error = error.to_string();
                    eprintln!("{charge_error}");
                }
                Err(_) => {}
            }

            if settings.automation_enabled {
                let current = Source::from_reading(&battery, &settings);
                let preset = settings.preset(current);
                if source != Some(current) {
                    applied = AppliedPreset::default();
                    if source.is_some() {
                        let (label, icon) = current.label();
                        let _ = Command::new("notify-send")
                            .args([
                                "Battery Automations",
                                &format!("{label} · {}% · {}", battery.capacity, preset.profile),
                                "-i",
                                icon,
                                "-t",
                                "3000",
                            ])
                            .status();
                    }
                    source = Some(current);
                }
                applied.apply(&preset);
            } else {
                source = None;
            }
        } else {
            offline_since = None;
        }
        let _ = events.recv_timeout(Duration::from_secs(3));
    }
}
