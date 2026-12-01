use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::{Deserialize, Serialize};

use crate::battery::{BatterySnapshot, battery_state_dir};
use crate::state_file::{atomic_write_json, read_trimmed};

const SAVER_LIMIT: u8 = 80;

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ChargeMode {
    #[default]
    Limited,
    Full,
    TopUp,
}

pub fn charge_mode() -> ChargeMode {
    let path = battery_state_dir().join("charge-mode.json");
    match fs::read(&path) {
        Ok(data) => serde_json::from_slice(&data).unwrap_or_default(),
        Err(_) => ChargeMode::default(),
    }
}

fn lock_state() -> io::Result<(File, PathBuf)> {
    let dir = battery_state_dir();
    fs::create_dir_all(&dir)?;
    let lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(dir.join("charge.lock"))?;
    lock.lock()?;
    Ok((lock, dir.join("charge-mode.json")))
}

fn apply_limit(dir: &Path, limit: u8) -> io::Result<()> {
    let path = dir.join("charge_control_end_threshold");
    let current = || read_trimmed(&path).and_then(|value| value.parse::<u8>().ok());
    let Some(previous) = current() else {
        return Err(io::Error::other("Hardware charge limiting is unavailable"));
    };
    if previous == limit {
        return Ok(());
    }

    let output = Command::new("asusctl")
        .args(["battery", "limit", &limit.to_string()])
        .output()?;
    if !output.status.success() || current() != Some(limit) {
        let error = String::from_utf8_lossy(&output.stderr);
        return Err(io::Error::other(format!(
            "ASUS charge limit could not be set to {limit}%. {}",
            error.trim()
        )));
    }
    Ok(())
}

fn limit_for(mode: ChargeMode) -> u8 {
    match mode {
        ChargeMode::Limited => SAVER_LIMIT,
        ChargeMode::Full | ChargeMode::TopUp => 100,
    }
}

pub fn set_charge_mode(dir: &Path, mode: ChargeMode) -> io::Result<()> {
    let (_lock, path) = lock_state()?;
    let old = charge_mode();
    if mode == ChargeMode::TopUp {
        let battery = crate::battery::read_battery(dir)
            .ok_or_else(|| io::Error::other("Battery readings are unavailable"))?;
        if old != ChargeMode::Limited || !battery.on_ac || battery.capacity >= 100 {
            return Err(io::Error::other(
                "Top-up requires the 80% limit, AC power and a battery below 100%",
            ));
        }
    }
    atomic_write_json(&path, &mode)?;
    if let Err(error) = apply_limit(dir, limit_for(mode)) {
        atomic_write_json(&path, &old)?;
        return Err(error);
    }
    Ok(())
}

// The normal limit is always recoverable from the persisted mode, including
// after NixOS reapplies its ASUS config or the daemon is restarted.
pub fn reconcile_charge(dir: &Path, battery: &BatterySnapshot, unplugged: bool) -> io::Result<()> {
    if battery.charge_limit.is_none() {
        return Ok(());
    }
    let (_lock, path) = lock_state()?;
    let mode = charge_mode();
    let finished = mode == ChargeMode::TopUp
        && crate::battery::read_battery(dir).is_some_and(|fresh| {
            top_up_finished(unplugged && !fresh.on_ac, fresh.capacity, &fresh.status)
        });
    let desired = if finished { ChargeMode::Limited } else { mode };
    apply_limit(dir, limit_for(desired))?;
    if finished {
        atomic_write_json(&path, &desired)?;
    }
    Ok(())
}

fn top_up_finished(unplugged: bool, capacity: u8, status: &str) -> bool {
    unplugged || (capacity == 100 && status != "Charging")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn top_up_rearms_only_after_full_charge_or_stable_unplug() {
        assert!(!top_up_finished(false, 83, "Charging"));
        assert!(!top_up_finished(false, 100, "Charging"));
        assert!(top_up_finished(false, 100, "Full"));
        assert!(top_up_finished(true, 83, "Discharging"));
        assert_eq!(limit_for(ChargeMode::Limited), 80);
        assert_eq!(limit_for(ChargeMode::TopUp), 100);
        assert_eq!(limit_for(ChargeMode::Full), 100);
    }
}
