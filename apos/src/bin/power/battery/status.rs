use std::io;
use std::process::Command;

use serde::Serialize;
use apos::battery_charge::{ChargeMode, charge_mode, set_charge_mode};
use apos::{BatterySnapshot, battery_snapshot, find_battery_dir, print_json};

#[derive(Serialize)]
struct FanCurve {
    name: String,
    enabled: bool,
    points: Vec<String>,
}

fn asusctl(args: &[&str]) -> Option<String> {
    let output = Command::new("asusctl").args(args).output().ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

fn fan_curves(profile: &str) -> Vec<FanCurve> {
    let Some(output) = asusctl(&["fan-curve", "--get-enabled"]) else {
        return Vec::new();
    };
    // This command reports the curves for the active platform profile.
    // Discard the result if the profile changed while we were querying it.
    if active_profile() != profile {
        return Vec::new();
    }
    output
        .lines()
        .filter_map(|line| {
            let (name, value) = line.split_once(": enabled: ")?;
            let (enabled, points) = value.split_once(',')?;
            Some(FanCurve {
                name: name.to_string(),
                enabled: enabled.trim() == "true",
                points: points.trim().split(',').map(str::to_string).collect(),
            })
        })
        .collect()
}

fn active_profile() -> String {
    asusctl(&["profile", "get"])
        .and_then(|output| {
            output.lines().find_map(|line| {
                line.strip_prefix("Active profile:")
                    .map(|suffix| suffix.trim().to_string())
            })
        })
        .unwrap_or_default()
}

#[derive(Serialize)]
struct BatteryResult {
    capacity: u8,
    status: String,
    on_ac: bool,
    holding: bool,
    health: Option<f64>,
    full_wh: Option<f64>,
    cycles: Option<u32>,
    power_w: Option<f64>,
    estimate_seconds: Option<u64>,
    charge_limit: Option<u8>,
    charge_mode: ChargeMode,
    active_profile: String,
    fans: Vec<FanCurve>,
    history: apos::battery_history::History,
    sleep: Option<serde_json::Value>,
}

fn report(battery: BatterySnapshot) {
    let profile = active_profile();
    let result = BatteryResult {
        holding: battery.holding_charge(),
        estimate_seconds: battery.estimate_seconds(),
        history: apos::battery_history::history(&battery),
        capacity: battery.capacity,
        status: battery.status,
        on_ac: battery.on_ac,
        health: battery.health,
        full_wh: battery.full_wh,
        cycles: battery.cycles,
        power_w: battery.power_w,
        charge_limit: battery.charge_limit,
        charge_mode: charge_mode(),
        fans: fan_curves(&profile),
        active_profile: profile,
        sleep: apos::read_json(std::path::Path::new("/run/apos-battery-sleep/last.json")),
    };
    print_json(&result);
}

fn notify(battery: BatterySnapshot) -> io::Result<()> {
    let status = if battery.holding_charge() {
        format!("Holding at {}%", battery.charge_limit.unwrap_or(80))
    } else if battery.on_ac && battery.status != "Charging" {
        "On AC power".to_string()
    } else {
        battery.status
    };
    let mut message = status;
    if let Some(size) = battery.full_wh {
        message.push_str(&format!(" · {size:.1} Wh"));
    }
    Command::new("notify-send")
        .args([
            "-i",
            if battery.on_ac {
                "battery-charging"
            } else {
                "battery"
            },
            &format!("Battery {}%", battery.capacity),
            &message,
        ])
        .status()?;
    Ok(())
}

fn run() -> io::Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.as_slice() {
        [] => {
            if let Some(battery) = battery_snapshot() {
                report(battery);
            } else {
                print_json(&serde_json::Value::Null);
            }
            Ok(())
        }
        [op] if op == "notify" => {
            notify(battery_snapshot().ok_or_else(|| io::Error::other("No system battery"))?)
        }
        [op, mode] if op == "charge" => {
            let mode = match mode.as_str() {
                "limited" => ChargeMode::Limited,
                "full" => ChargeMode::Full,
                "top_up" => ChargeMode::TopUp,
                _ => return Err(io::Error::other("Unknown charge mode")),
            };
            set_charge_mode(
                &find_battery_dir().ok_or_else(|| io::Error::other("No system battery"))?,
                mode,
            )
        }
        _ => Err(io::Error::other(
            "Usage: get_battery_status [notify | charge limited|full|top_up]",
        )),
    }
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
