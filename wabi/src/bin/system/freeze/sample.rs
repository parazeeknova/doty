use serde::Serialize;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

const MEMORY_FIELDS: &[&str] = &[
    "MemTotal",
    "MemAvailable",
    "SwapTotal",
    "SwapFree",
    "Dirty",
    "Writeback",
];
const VM_FIELDS: &[&str] = &[
    "oom_kill",
    "pswpin",
    "pswpout",
    "pgmajfault",
    "pgscan_direct",
    "pgscan_kswapd",
];

fn read(path: &Path) -> Option<String> {
    const LIMIT: u64 = 1024 * 1024;
    let mut text = String::new();
    File::open(path)
        .ok()?
        .take(LIMIT + 1)
        .read_to_string(&mut text)
        .ok()?;
    (text.len() as u64 <= LIMIT).then_some(text)
}

fn load(text: &str) -> Option<Value> {
    let mut cols = text.split_whitespace();
    let averages: Vec<f64> = cols
        .by_ref()
        .take(3)
        .map(str::parse)
        .collect::<Result<_, _>>()
        .ok()?;
    if averages.len() != 3 || averages.iter().any(|n| !n.is_finite()) {
        return None;
    }
    let (runnable, tasks) = cols.next()?.split_once('/')?;
    Some(json!({
        "averages": averages,
        "runnable": runnable.parse::<u64>().ok()?,
        "tasks": tasks.parse::<u64>().ok()?,
    }))
}

fn numbers(text: &str, keys: &[&'static str]) -> BTreeMap<&'static str, u64> {
    text.lines()
        .filter_map(|line| {
            let mut cols = line.split_whitespace();
            let name = cols.next()?.trim_end_matches(':');
            let key = keys.iter().copied().find(|&key| key == name)?;
            Some((key, cols.next()?.parse().ok()?))
        })
        .collect()
}

fn cpu(text: &str) -> Option<Value> {
    let mut cols = text.lines().next()?.split_whitespace();
    if cols.next()? != "cpu" {
        return None;
    }
    let mut ticks = BTreeMap::new();
    // Guest and guest_nice are already counted in user and nice.
    for (name, value) in [
        "user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal",
    ]
    .into_iter()
    .zip(cols)
    {
        ticks.insert(name, value.parse::<u64>().ok()?);
    }
    (ticks.len() >= 4).then(|| {
        json!({
            "ticks": ticks,
            "processes": numbers(text, &["procs_running", "procs_blocked"]),
        })
    })
}

#[derive(Serialize)]
struct Pressure {
    avg10: f64,
    avg60: f64,
    avg300: f64,
    total_us: u64,
}

fn pressure(text: &str, include_full: bool) -> BTreeMap<&'static str, Pressure> {
    text.lines()
        .filter_map(|line| {
            let (kind, fields) = line.split_once(' ')?;
            let kind = match kind {
                "some" => "some",
                "full" if include_full => "full",
                _ => return None,
            };
            let fields: BTreeMap<_, _> = fields
                .split_whitespace()
                .filter_map(|field| field.split_once('='))
                .collect();
            let average = |key| {
                fields
                    .get(key)?
                    .parse::<f64>()
                    .ok()
                    .filter(|n| n.is_finite())
            };
            Some((
                kind,
                Pressure {
                    avg10: average("avg10")?,
                    avg60: average("avg60")?,
                    avg300: average("avg300")?,
                    total_us: fields.get("total")?.parse().ok()?,
                },
            ))
        })
        .collect()
}

#[derive(Serialize)]
struct Disk {
    reads_completed: u64,
    sectors_read: u64,
    read_ms: u64,
    writes_completed: u64,
    sectors_written: u64,
    write_ms: u64,
    inflight: u64,
    io_ms: u64,
    weighted_io_ms: u64,
}

fn disk(line: &str) -> Option<(&str, Disk)> {
    let mut cols = line.split_whitespace().skip(2);
    let name = cols.next()?;
    let mut fields = [0; 11];
    for field in &mut fields {
        *field = cols.next()?.parse().ok()?;
    }
    Some((
        name,
        Disk {
            reads_completed: fields[0],
            sectors_read: fields[2],
            read_ms: fields[3],
            writes_completed: fields[4],
            sectors_written: fields[6],
            write_ms: fields[7],
            inflight: fields[8],
            io_ms: fields[9],
            weighted_io_ms: fields[10],
        },
    ))
}

fn disks<'a>(text: &'a str, sys: &Path) -> BTreeMap<&'a str, Disk> {
    text.lines()
        .filter_map(disk)
        .filter(|(name, _)| {
            fs::read_link(sys.join("block").join(name)).is_ok_and(|path| {
                path.starts_with("../devices") && !path.starts_with("../devices/virtual")
            })
        })
        .collect()
}

fn cpu_temperature(sys: &Path) -> Option<i64> {
    fs::read_dir(sys.join("class/hwmon"))
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            matches!(
                read(&path.join("name")).as_deref().map(str::trim),
                Some("coretemp" | "k10temp")
            )
        })
        .flat_map(|path| fs::read_dir(path).into_iter().flatten().flatten())
        .filter(|entry| {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            name.starts_with("temp") && name.ends_with("_input")
        })
        .filter_map(|entry| read(&entry.path())?.trim().parse().ok())
        .max()
}

pub fn collect() -> Value {
    snapshot(Path::new("/proc"), Path::new("/sys"))
}

fn snapshot(proc: &Path, sys: &Path) -> Value {
    let uptime = read(&proc.join("uptime"))
        .and_then(|text| text.split_whitespace().next()?.parse::<f64>().ok());
    let meminfo = read(&proc.join("meminfo"));
    let vmstat = read(&proc.join("vmstat"));
    let diskstats = read(&proc.join("diskstats"));
    let pressure = ["cpu", "memory", "io"].map(|resource| {
        read(&proc.join("pressure").join(resource)).map(|text| pressure(&text, resource != "cpu"))
    });
    json!({
        "schema": 1,
        "uptime_seconds": uptime,
        "load": read(&proc.join("loadavg")).as_deref().and_then(load),
        "cpu": read(&proc.join("stat")).as_deref().and_then(cpu),
        "memory_kib": meminfo.as_deref().map(|text| numbers(text, MEMORY_FIELDS)),
        "vm_counters": vmstat.as_deref().map(|text| numbers(text, VM_FIELDS)),
        "pressure": { "cpu": pressure[0], "memory": pressure[1], "io": pressure[2] },
        "disks": diskstats.as_deref().map(|text| disks(text, sys)),
        "cpu_max_temp_millicelsius": cpu_temperature(sys),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tolerates_partial_snapshots_and_keeps_zero_distinct_from_missing() {
        let root = tempfile::tempdir().unwrap();
        let proc = root.path();
        fs::create_dir(proc.join("pressure")).unwrap();
        fs::write(proc.join("loadavg"), "0.20 0.04 0.01 2/500 123\n").unwrap();
        fs::write(
            proc.join("meminfo"),
            "MemAvailable: 1234 kB\nSwapFree: 0 kB\n",
        )
        .unwrap();
        fs::write(proc.join("vmstat"), "oom_kill 0\npgmajfault 99\n").unwrap();
        fs::write(
            proc.join("pressure/cpu"),
            "some avg10=0.20 avg60=0.00 avg300=0.00 total=123\nfull avg10=0.00\n",
        )
        .unwrap();
        let result = snapshot(proc, root.path());
        assert_eq!(result["load"]["runnable"], 2);
        assert_eq!(result["memory_kib"]["SwapFree"], 0);
        assert_eq!(result["vm_counters"]["oom_kill"], 0);
        assert_eq!(result["pressure"]["cpu"]["some"]["total_us"], 123);
        assert!(result["pressure"]["cpu"]["full"].is_null());
        assert!(result["pressure"]["memory"].is_null());
        assert!(result["disks"].is_null());
    }

    #[test]
    fn parses_disk_counters_without_using_optional_trailing_fields() {
        let (name, disk) = disk("259 0 nvme0n1 1 2 3 4 5 6 7 8 9 10 11 12").unwrap();
        assert_eq!(name, "nvme0n1");
        assert_eq!(disk.sectors_read, 3);
        assert_eq!(disk.inflight, 9);
        assert_eq!(disk.weighted_io_ms, 11);
        assert!(super::disk("259 0 nvme0n1 1 2 3").is_none());
    }
}
