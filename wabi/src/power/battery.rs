use std::fs;
use std::path::{Path, PathBuf};

use crate::state_file::read_trimmed;

#[derive(Clone, Debug)]
pub struct BatterySnapshot {
    pub capacity: u8,
    pub status: String,
    pub on_ac: bool,
    pub full_wh: Option<f64>,
    pub health: Option<f64>,
    pub cycles: Option<u32>,
    pub power_w: Option<f64>,
    pub charge_limit: Option<u8>,
    full: f64,
    now: f64,
    rate: f64,
}

pub fn find_battery_dir() -> Option<PathBuf> {
    let mut batteries: Vec<_> = supplies()
        .filter(|path| {
            read_trimmed(&path.join("type")).as_deref() == Some("Battery")
                && read_trimmed(&path.join("present")).as_deref() != Some("0")
                && read_trimmed(&path.join("scope")).as_deref() != Some("Device")
        })
        .collect();
    batteries.sort();
    batteries.into_iter().next()
}

fn supplies() -> impl Iterator<Item = PathBuf> {
    fs::read_dir("/sys/class/power_supply")
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
}

pub fn ac_online() -> Option<bool> {
    let mut found = false;
    for path in supplies() {
        let kind = read_trimmed(&path.join("type"));
        let scope = read_trimmed(&path.join("scope"));
        if matches!(kind.as_deref(), Some("Mains" | "ADP"))
            || (scope.as_deref() == Some("System")
                && kind.as_deref().is_some_and(|kind| kind.starts_with("USB")))
        {
            match read_trimmed(&path.join("online")).as_deref() {
                Some("1") => return Some(true),
                Some("0") => found = true,
                _ => {}
            }
        }
    }
    found.then_some(false)
}

pub fn battery_snapshot() -> Option<BatterySnapshot> {
    read_battery(&find_battery_dir()?)
}

pub fn read_battery(dir: &Path) -> Option<BatterySnapshot> {
    let attr = |name| read_trimmed(&dir.join(name));
    let number = |name| {
        attr(name)
            .and_then(|value| value.parse::<u64>().ok())
            .map(|n| n as f64)
    };
    let capacity = attr("capacity")?.parse::<u8>().ok()?.min(100);
    let status = attr("status").unwrap_or_else(|| "Unknown".to_string());
    let on_ac = ac_online().unwrap_or(matches!(
        status.as_str(),
        "Charging" | "Full" | "Not charging"
    ));

    let (full, design, now, rate, watts, wh_factor) =
        if let Some(full) = number("energy_full").filter(|full| *full > 0.0) {
            let power = number("power_now");
            (
                full,
                number("energy_full_design"),
                number("energy_now"),
                power,
                power.map(|w| w / 1e6),
                Some(1e-6),
            )
        } else {
            let current = number("current_now");
            let voltage = number("voltage_now");
            let design_voltage = number("voltage_min_design").filter(|value| *value > 0.0);
            (
                number("charge_full").unwrap_or(0.0),
                number("charge_full_design"),
                number("charge_now"),
                current,
                voltage.zip(current).map(|(v, a)| v * a / 1e12),
                design_voltage.or(voltage).map(|v| v / 1e12),
            )
        };

    Some(BatterySnapshot {
        capacity,
        status,
        on_ac,
        full_wh: wh_factor.filter(|_| full > 0.0).map(|factor| full * factor),
        health: design
            .filter(|design| full > 0.0 && *design > 0.0)
            .map(|d| 100.0 * full / d),
        cycles: attr("cycle_count").and_then(|value| value.parse().ok()),
        power_w: watts,
        charge_limit: attr("charge_control_end_threshold")
            .and_then(|value| value.parse().ok())
            .filter(|limit| (20..=100).contains(limit)),
        full,
        now: now.unwrap_or(0.0),
        rate: rate.unwrap_or(0.0),
    })
}

impl BatterySnapshot {
    pub fn estimate_seconds(&self) -> Option<u64> {
        if self.rate <= 0.0 || self.full <= 0.0 || self.now <= 0.0 {
            return None;
        }
        let amount = match (self.status.as_str(), self.on_ac) {
            ("Charging", true) => {
                let target = f64::from(self.charge_limit.unwrap_or(100)) / 100.0;
                (self.full * target - self.now).max(0.0)
            }
            ("Discharging", false) => self.now,
            _ => return None,
        };
        let seconds = 3600.0 * amount / self.rate;
        (seconds >= 60.0).then_some(seconds as u64)
    }

    pub fn holding_charge(&self) -> bool {
        self.on_ac
            && self.status != "Charging"
            && self
                .charge_limit
                .is_some_and(|limit| limit < 100 && self.capacity >= limit.saturating_sub(1))
    }
}

pub fn battery_state_dir() -> PathBuf {
    std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| crate::home_dir().join(".local/state"))
        .join("doty/battery")
}
