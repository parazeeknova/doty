use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;

use crate::battery::BatterySnapshot;

#[derive(Default)]
pub struct Alerts {
    on_ac: Option<bool>,
    was_full: bool,
    severity: u8,
    warned: bool,
}

impl Alerts {
    pub fn update(&mut self, battery: &BatterySnapshot) {
        let full = battery.on_ac && !battery.holding_charge() && battery.status == "Full";
        if let Some(was_ac) = self.on_ac {
            if was_ac != battery.on_ac {
                let (label, kind) = if battery.on_ac {
                    ("AC connected", "good")
                } else {
                    ("on battery", "warn")
                };
                let sent = Command::new("timeout")
                    .args([
                        "1s",
                        "quickshell",
                        "-c",
                        "osd",
                        "ipc",
                        "call",
                        "osd",
                        "powerSourceChanged",
                    ])
                    .arg(battery.on_ac.to_string())
                    .arg(battery.capacity.to_string())
                    .output()
                    .is_ok_and(|output| output.status.success());
                if !sent {
                    osd(label, kind, "1200");
                }
            } else if full && !self.was_full {
                osd("battery full", "good", "1500");
            }
        }
        self.on_ac = Some(battery.on_ac);
        self.was_full = full;
        let capacity = battery.capacity;
        let (severity, label, timeout) = alert_level(capacity);
        if battery.on_ac {
            self.severity = self.severity.min(severity);
            if capacity > 10 {
                self.warned = false;
            }
            return;
        }
        if severity > self.severity {
            osd(&format!("{label} {capacity}%"), "bad", timeout);
            self.severity = severity;
        }
        if capacity <= 10 && !self.warned {
            self.warned = true;
            std::thread::spawn(move || low_alert(capacity));
        }
    }
}

fn alert_level(capacity: u8) -> (u8, &'static str, &'static str) {
    match capacity {
        0..=5 => (3, "battery dying", "4000"),
        6..=15 => (2, "critical battery", "3000"),
        16..=30 => (1, "low battery", "2500"),
        _ => (0, "", ""),
    }
}

fn osd(label: &str, kind: &str, timeout: &str) {
    let _ = Command::new(crate::quickshell_dir().join("osd/bin/osdctl"))
        .args(["show", label, kind, timeout])
        .status();
}

fn low_alert(capacity: u8) {
    if let Some(sound) = std::env::var_os("DOTY_BATTERY_LOW_SOUND") {
        let _ = Command::new("pw-play").arg(sound).status();
    }

    let dir = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::home_dir().join(".config"))
        .join("doty/battery-low.d");
    let Ok(hooks) = fs::read_dir(dir) else { return };
    let mut paths: Vec<_> = hooks.flatten().map(|entry| entry.path()).collect();
    paths.sort();
    for path in paths {
        if fs::metadata(&path)
            .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
        {
            let _ = Command::new(path).arg(capacity.to_string()).status();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_only_the_most_urgent_crossed_threshold() {
        for (capacity, expected) in [(31, 0), (30, 1), (16, 1), (15, 2), (6, 2), (5, 3), (0, 3)] {
            assert_eq!(alert_level(capacity).0, expected);
        }
    }
}
