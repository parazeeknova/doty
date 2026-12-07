use std::collections::BTreeSet;
use std::fs;
use std::io;
use std::path::Path;
use std::process::Command;

use serde::{Deserialize, Serialize};
use apos::{
    atomic_write_json, find_battery_dir, find_kbd_backlight_device, read_json, read_trimmed,
};

const RUN: &str = "/run/apos-battery-sleep";
const STATE: &str = "/var/lib/apos-battery-sleep";
const SUSPEND_STATS: &str = "/sys/power/suspend_stats";
const RESIDENCY: &str = "/sys/devices/system/cpu/cpuidle/low_power_idle_system_residency_us";

#[derive(Serialize, Deserialize)]
struct Sample {
    boottime: f64,
    awake: f64,
    battery: String,
    energy: Option<f64>,
    full: Option<f64>,
    on_ac: bool,
    mode: String,
    successes: Option<u64>,
    residency: Option<u64>,
}

#[derive(Serialize, Deserialize)]
struct Summary {
    seconds: u64,
    mode: String,
    on_ac: bool,
    drain_wh: Option<f64>,
    drain_percent: Option<f64>,
    watts: Option<f64>,
    s0ix: Option<f64>,
}

fn clock(id: libc::clockid_t) -> io::Result<f64> {
    let mut value = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // value points to initialized storage for the timespec returned by libc.
    if unsafe { libc::clock_gettime(id, &mut value) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(value.tv_sec as f64 + value.tv_nsec as f64 / 1e9)
}

fn number(path: &Path) -> Option<u64> {
    read_trimmed(path)?.parse().ok()
}

fn energy(dir: &Path, key: &str) -> Option<f64> {
    number(&dir.join(format!("energy_{key}")))
        .map(|energy| energy as f64 / 1e6)
        .or_else(|| {
            let charge = number(&dir.join(format!("charge_{key}")))?;
            let voltage = number(&dir.join("voltage_min_design")).filter(|&voltage| voltage > 0)?;
            Some(charge as f64 * voltage as f64 / 1e12)
        })
}

fn sample() -> io::Result<Option<Sample>> {
    let Some(dir) = find_battery_dir() else {
        return Ok(None);
    };
    let Some(battery) = apos::battery::read_battery(&dir) else {
        return Ok(None);
    };
    Ok(Some(Sample {
        boottime: clock(libc::CLOCK_BOOTTIME)?,
        awake: clock(libc::CLOCK_MONOTONIC)?,
        battery: dir
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned(),
        energy: energy(&dir, "now"),
        full: energy(&dir, "full"),
        on_ac: battery.on_ac,
        mode: read_trimmed(Path::new("/sys/power/mem_sleep"))
            .and_then(|modes| {
                modes
                    .split_whitespace()
                    .find_map(|mode| mode.strip_prefix('[')?.strip_suffix(']').map(str::to_owned))
            })
            .unwrap_or_else(|| "suspend".into()),
        successes: number(&Path::new(SUSPEND_STATS).join("success")),
        residency: number(Path::new(RESIDENCY)),
    }))
}

fn summarize(
    before: Sample,
    after: Sample,
    hibernated: bool,
    hardware_sleep: Option<u64>,
) -> Option<Summary> {
    if before.battery != after.battery {
        return None;
    }
    let wall = after.boottime - before.boottime;
    let elapsed = wall - (after.awake - before.awake);
    if elapsed < 1.0
        || (!hibernated
            && before
                .successes
                .zip(after.successes)
                .is_some_and(|(old, new)| old >= new))
    {
        return None;
    }

    let on_ac = before.on_ac || after.on_ac;
    let drain_wh = (!on_ac)
        .then(|| {
            before
                .energy
                .zip(after.energy)
                .map(|(start, end)| (start - end).max(0.0))
        })
        .flatten();
    let drain_percent = drain_wh
        .zip(before.full.filter(|&full| full > 0.0))
        .map(|(drain, full)| drain * 100.0 / full);
    let watts = drain_wh
        .filter(|_| elapsed >= 300.0)
        .map(|drain| drain * 3600.0 / elapsed);
    let mode = if hibernated {
        "hibernate".into()
    } else {
        before.mode
    };
    let mut s0ix = None;
    if mode == "s2idle" {
        let residency_delta = before
            .residency
            .zip(after.residency)
            .and_then(|(before, after)| after.checked_sub(before));
        s0ix = [hardware_sleep, residency_delta]
            .into_iter()
            .flatten()
            .map(|value| value as f64 / (elapsed * 10_000.0))
            .find(|value| *value <= 105.0)
            .map(|value| value.min(100.0));
    }
    Some(Summary {
        seconds: elapsed.round() as u64,
        mode,
        on_ac,
        drain_wh,
        drain_percent,
        watts,
        s0ix,
    })
}

fn unmount_gvfs() -> Vec<u32> {
    let mounts = fs::read_to_string("/proc/self/mounts").unwrap_or_default();
    let mut users = BTreeSet::new();
    for line in mounts.lines() {
        let mut fields = line.split_whitespace().skip(1);
        let (Some(mountpoint), Some("fuse.gvfsd-fuse")) = (fields.next(), fields.next()) else {
            continue;
        };
        // Only touch the normal GVFS mount at /run/user/<uid>/gvfs.
        let Some(uid) = mountpoint
            .strip_prefix("/run/user/")
            .and_then(|path| path.strip_suffix("/gvfs"))
            .and_then(|id| id.parse::<u32>().ok())
        else {
            continue;
        };
        if Command::new("umount")
            .args(["--lazy", "--", mountpoint])
            .status()
            .is_ok_and(|status| status.success())
        {
            users.insert(uid);
        }
    }
    users.into_iter().collect()
}

fn restore_services(users: Vec<u32>) {
    let _ = Command::new("systemctl")
        .args(["--no-block", "try-restart", "fprintd.service"])
        .status();
    for uid in users {
        let runtime = format!("/run/user/{uid}");
        if !Path::new(&runtime).join("bus").exists() {
            continue;
        }
        let _ = Command::new("systemd-run")
            .args([
                "--quiet",
                "--no-block",
                "--collect",
                "--on-active=3s",
                &format!("--uid={uid}"),
                &format!("--setenv=XDG_RUNTIME_DIR={runtime}"),
                &format!("--setenv=DBUS_SESSION_BUS_ADDRESS=unix:path={runtime}/bus"),
                "/run/current-system/sw/bin/systemctl",
                "--user",
                "try-restart",
                "gvfs-daemon.service",
            ])
            .status();
    }
}

fn remove(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

fn before() -> io::Result<()> {
    let runtime = Path::new(RUN);
    remove(&runtime.join("hibernate"))?;
    let baseline = runtime.join("before.json");
    remove(&baseline)?;
    let users = unmount_gvfs();
    atomic_write_json(&runtime.join("gvfs.json"), &users)?;
    if let Some(sample) = sample()? {
        atomic_write_json(&baseline, &sample)?;
    }
    Ok(())
}

fn after() -> io::Result<()> {
    let runtime = Path::new(RUN);
    let gvfs = runtime.join("gvfs.json");
    restore_services(read_json(&gvfs).unwrap_or_default());
    remove(&gvfs)?;
    let baseline = runtime.join("before.json");
    let before = read_json(&baseline);
    remove(&baseline)?;
    let hibernate = runtime.join("hibernate");
    let hibernated = hibernate.exists();
    remove(&hibernate)?;
    let (Some(before), Some(after)) = (before, sample()?) else {
        return Ok(());
    };
    let hardware_sleep =
        number(&Path::new(SUSPEND_STATS).join("last_hw_sleep")).filter(|&value| value > 0);
    if let Some(summary) = summarize(before, after, hibernated, hardware_sleep) {
        atomic_write_json(&runtime.join("last.json"), &summary)?;
        let history_file = Path::new(STATE).join("history.json");
        let mut history: Vec<(u64, Summary)> = read_json(&history_file).unwrap_or_default();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        history.push((now, summary));
        if history.len() > 50 {
            history.drain(..history.len() - 50);
        }
        atomic_write_json(&history_file, &history)?;
    }
    Ok(())
}

fn hibernate_keyboard(prepare: bool) -> io::Result<()> {
    let runtime = Path::new(RUN);
    let saved = runtime.join("keyboard.json");
    if prepare {
        fs::write(runtime.join("hibernate"), "")?;
    }
    let Some(device) = find_kbd_backlight_device() else {
        return Ok(());
    };
    let brightness = Path::new("/sys/class/leds").join(device).join("brightness");
    if prepare {
        remove(&saved)?;
        if let Some(value) = number(&brightness).filter(|&value| value > 0) {
            atomic_write_json(&saved, &value)?;
            fs::write(brightness, "0")?;
        }
    } else if let Some(value) = read_json::<u64>(&saved) {
        fs::write(brightness, value.to_string())?;
        remove(&saved)?;
    }
    Ok(())
}

fn main() -> io::Result<()> {
    match std::env::args().nth(1).as_deref() {
        Some("before") => before(),
        Some("after") => after(),
        Some("hibernate-before") => hibernate_keyboard(true),
        Some("hibernate-after") => hibernate_keyboard(false),
        _ => Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "usage: apos-sleep before|after|hibernate-before|hibernate-after",
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn point(boot: f64, awake: f64, energy: f64, ac: bool, count: u64, residency: u64) -> Sample {
        Sample {
            boottime: boot,
            awake,
            battery: "BAT1".into(),
            energy: Some(energy),
            full: Some(60.0),
            on_ac: ac,
            mode: "s2idle".into(),
            successes: Some(count),
            residency: Some(residency),
        }
    }

    #[test]
    fn reports_battery_drain_and_hardware_residency() {
        let before = point(1000.0, 500.0, 48.0, false, 5, 20000);
        let after = point(1610.0, 510.0, 47.0, false, 6, 420020000);
        let sleep = summarize(before, after, false, None).unwrap();
        assert_eq!(sleep.seconds, 600);
        assert_eq!(sleep.watts, Some(6.0));
        assert_eq!(sleep.s0ix, Some(70.0));
    }

    #[test]
    fn ignores_failed_suspend_and_handles_hibernate_without_suspend_counter() {
        let before = || point(1000.0, 500.0, 48.0, true, 5, 20000);
        let after = || point(1610.0, 510.0, 47.0, true, 5, 20000);
        assert!(summarize(before(), after(), false, None).is_none());
        let sleep = summarize(before(), after(), true, None).unwrap();
        assert_eq!(sleep.mode, "hibernate");
        assert_eq!(sleep.watts, None);
        assert_eq!(sleep.s0ix, None);
    }
}
