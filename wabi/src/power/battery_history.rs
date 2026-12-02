use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};

use crate::battery::{BatterySnapshot, battery_state_dir};
use crate::{atomic_write_json, quickshell_dir, read_json};

const HOUR: i64 = 3600;
const DAY: i64 = 24 * HOUR;
// Avoid estimating over suspend or a stopped logger.
const MAX_SAMPLE_GAP: i64 = 13 * 60;

#[derive(Clone, Debug, Deserialize, Serialize)]
struct Sample {
    time: i64,
    level: f64,
    on_ac: bool,
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct HistoryHour {
    start: i64,
    level: Option<f64>,
    measured: bool,
    observed_seconds: i64,
    ac_seconds: i64,
    used: f64,
    gained: f64,
}

#[derive(Debug, Serialize)]
pub struct History {
    hours: Vec<HistoryHour>,
    used: Option<f64>,
    active_seconds: Option<i64>,
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs() as i64)
}

fn samples() -> Vec<Sample> {
    read_json(&battery_state_dir().join("history.json")).unwrap_or_default()
}

pub fn record(battery: &BatterySnapshot) -> std::io::Result<()> {
    let time = now();
    let mut history = samples();
    history.retain(|sample| sample.time > time - DAY - MAX_SAMPLE_GAP && sample.time < time);
    history.push(Sample {
        time,
        level: f64::from(battery.capacity),
        on_ac: battery.on_ac,
    });
    atomic_write_json(&battery_state_dir().join("history.json"), &history)
}

fn active_seconds(start: i64, end: i64) -> Option<i64> {
    let db = quickshell_dir().join("notif_popup/screentime.db");
    let connection = Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY).ok()?;
    let mut statement = connection
        .prepare("SELECT start_time, end_time FROM sessions WHERE end_time > ?1 AND start_time < ?2 ORDER BY start_time")
        .ok()?;
    let sessions = statement
        .query_map([start, end], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))
        })
        .ok()?;
    let mut last_end = start;
    let mut total = 0;
    for (from, to) in sessions.flatten() {
        let to = to.min(end);
        total += (to - from.max(last_end)).max(0);
        last_end = last_end.max(to);
    }
    Some(total)
}

fn summarize(samples: &[Sample], start: i64) -> Vec<HistoryHour> {
    let mut hours: Vec<_> = (0..24)
        .map(|hour| HistoryHour {
            start: start + hour * HOUR,
            ..HistoryHour::default()
        })
        .collect();
    for sample in samples {
        if let Some(hour) = hours.get_mut(((sample.time - start).div_euclid(HOUR)) as usize) {
            hour.level = Some(sample.level);
            hour.measured = true;
        }
    }
    for pair in samples.windows(2) {
        let [a, b] = [&pair[0], &pair[1]];
        let gap = b.time - a.time;
        if !(1..=MAX_SAMPLE_GAP).contains(&gap) {
            continue;
        }
        for hour in &mut hours {
            let from = a.time.max(hour.start);
            let to = b.time.min(hour.start + HOUR);
            if to <= from {
                continue;
            }
            let span = to - from;
            hour.observed_seconds += span;
            let delta = (b.level - a.level) * span as f64 / gap as f64;
            if a.on_ac == b.on_ac {
                if a.on_ac {
                    hour.ac_seconds += span;
                    hour.gained += delta.max(0.0);
                } else {
                    hour.used += (-delta).max(0.0);
                }
            }
            if !hour.measured {
                hour.level =
                    Some(a.level + (b.level - a.level) * (to - a.time) as f64 / gap as f64);
            }
        }
    }
    hours
}

pub fn history(battery: &BatterySnapshot) -> History {
    let end = now();
    let start = end - DAY;
    let mut samples = samples();
    samples.retain(|sample| sample.time < end);
    samples.push(Sample {
        time: end - 1,
        level: f64::from(battery.capacity),
        on_ac: battery.on_ac,
    });
    let hours = summarize(&samples, start);
    let used = hours
        .iter()
        .any(|hour| hour.observed_seconds > 0)
        .then(|| hours.iter().map(|hour| hour.used).sum());
    History {
        hours,
        used,
        active_seconds: active_seconds(start, end),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_usage_at_hour_boundaries_without_filling_sleep_gaps() {
        let samples = [
            Sample {
                time: 3300,
                level: 80.0,
                on_ac: false,
            },
            Sample {
                time: 3900,
                level: 76.0,
                on_ac: false,
            },
            Sample {
                time: 15000,
                level: 70.0,
                on_ac: true,
            },
            Sample {
                time: 15360,
                level: 72.0,
                on_ac: true,
            },
        ];
        let hours = summarize(&samples, 0);
        assert_eq!((hours[0].used, hours[1].used), (2.0, 2.0));
        assert_eq!(hours[2].level, None);
        assert_eq!((hours[4].gained, hours[4].ac_seconds), (2.0, 360));
    }
}
