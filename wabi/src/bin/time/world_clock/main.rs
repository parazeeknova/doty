mod daylight;
mod globe;
mod weather;

use serde::{Deserialize, Serialize};
use std::env;
use std::fs;
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use wabi::settings::{load_json_with_default, save_json_atomic};

const DEFAULT_ZONES: &[&str] = &[
    "Asia/Tokyo",
    "Europe/London",
    "America/New_York",
    "America/Los_Angeles",
    "Asia/Dubai",
    "Australia/Sydney",
];

#[derive(Clone, Serialize)]
struct City {
    zone: String,
    label: String,
    coordinates: Option<[f64; 2]>,
}

#[derive(Serialize)]
struct Clock {
    city: City,
    time: String,
    abbreviation: String,
    date_label: String,
    difference: String,
    daylight: Option<daylight::Daylight>,
    day: &'static str,
    local: bool,
}

#[derive(Clone)]
struct Reading {
    time: String,
    abbreviation: String,
    date: String,
    date_label: String,
    offset: i32,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Request {
    Refresh,
    Scrub {
        zone: String,
        fraction: f64,
        anchor: u64,
    },
    Search {
        query: String,
    },
    Add {
        zone: String,
    },
    Remove {
        zone: String,
    },
    Frame {
        longitude: f64,
        latitude: f64,
    },
}

#[derive(Serialize)]
#[serde(tag = "kind", content = "data", rename_all = "snake_case")]
enum Reply<'a> {
    Clocks(Vec<Clock>),
    Preview { clocks: Vec<Clock>, minutes: i32 },
    Matches(Vec<&'a City>),
    Frame(globe::Frame<'a>),
    Error(String),
}

struct App {
    catalog: Vec<City>,
    local: City,
    pinned: Vec<String>,
    file: PathBuf,
    globe: globe::Globe,
}

fn zone_root() -> &'static Path {
    ["/etc/zoneinfo", "/usr/share/zoneinfo"]
        .map(Path::new)
        .into_iter()
        .find(|root| root.join("zone.tab").is_file())
        .unwrap_or(Path::new("/usr/share/zoneinfo"))
}

fn city_for(zone: &str) -> City {
    City {
        zone: zone.into(),
        label: zone.rsplit('/').next().unwrap_or(zone).replace('_', " "),
        coordinates: None,
    }
}

fn coordinate(value: &str, degrees: usize) -> Option<f64> {
    let sign = if value.starts_with('-') { -1.0 } else { 1.0 };
    let raw = value.get(1..)?;
    let degrees_value = raw.get(..degrees)?.parse::<f64>().ok()?;
    let minutes = raw.get(degrees..degrees + 2)?.parse::<f64>().ok()?;
    let seconds = raw.get(degrees + 2..)?.parse::<f64>().unwrap_or(0.0);
    Some(sign * (degrees_value + minutes / 60.0 + seconds / 3600.0))
}

fn read_catalog(root: &Path) -> Vec<City> {
    let content = fs::read_to_string(root.join("zone.tab")).unwrap_or_default();
    let mut cities: Vec<_> = content
        .lines()
        .filter(|line| !line.starts_with('#'))
        .filter_map(|line| {
            let mut fields = line.split('\t');
            let position = fields.nth(1)?;
            let zone = fields.next()?;
            let separator = position.get(1..)?.find(['+', '-'])? + 1;
            let (lat, lon) = position.split_at(separator);
            let mut city = city_for(zone);
            city.coordinates = Some([coordinate(lat, 2)?, coordinate(lon, 3)?]);
            Some(city)
        })
        .collect();
    for zone in DEFAULT_ZONES {
        if !cities.iter().any(|city| city.zone == *zone) {
            cities.push(city_for(zone));
        }
    }
    cities.sort_by(|a, b| a.label.cmp(&b.label));
    cities
}

fn local_zone(root: &Path) -> String {
    let from_link = || {
        fs::read_link("/etc/localtime").ok().and_then(|path| {
            path.to_str()?
                .split_once("zoneinfo/")
                .map(|(_, zone)| zone.into())
        })
    };
    let from_systemd = || {
        let output = Command::new("timedatectl")
            .args(["show", "--property=Timezone", "--value"])
            .output()
            .ok()?;
        output
            .status
            .success()
            .then(|| String::from_utf8_lossy(&output.stdout).trim().into())
    };
    env::var("TZ")
        .ok()
        .filter(|zone| !zone.starts_with('/') && root.join(zone).is_file())
        .or_else(from_link)
        .or_else(from_systemd)
        .filter(|zone: &String| !zone.is_empty())
        .unwrap_or_else(|| "Local".into())
}

fn clock(zone: Option<&str>, stamp: &str) -> Option<Reading> {
    let mut command = Command::new("date");
    command.env("LC_ALL", "C");
    if let Some(zone) = zone {
        command.env("TZ", zone);
    }
    let output = command
        .args(["--date", stamp, "+%-I:%M %p\t%Z\t%F\t%a %b %-d\t%z"])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8(output.stdout).ok()?;
    let mut fields = text.trim_end().split('\t');
    let time = fields.next()?.into();
    let abbreviation = fields.next()?.into();
    let date = fields.next()?.into();
    let date_label = fields.next()?.into();
    let raw_offset = fields.next()?.parse::<i32>().ok()?;
    let offset = raw_offset / 100 * 60 + raw_offset % 100;
    Some(Reading {
        time,
        abbreviation,
        date,
        date_label,
        offset,
    })
}

fn offset_label(offset: i32) -> String {
    if offset == 0 {
        String::new()
    } else {
        let hours = (f64::from(offset) / 6.0).round() / 10.0;
        format!("{hours:+}h")
    }
}

fn now_seconds() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

impl App {
    fn new() -> io::Result<Self> {
        let root = zone_root();
        let catalog = read_catalog(root);
        let zone = local_zone(root);
        let local = catalog
            .iter()
            .find(|city| city.zone == zone)
            .cloned()
            .unwrap_or_else(|| city_for(&zone));
        let config = env::var_os("XDG_CONFIG_HOME")
            .filter(|path| !path.is_empty())
            .map(PathBuf::from)
            .or_else(|| env::var_os("HOME").map(|path| PathBuf::from(path).join(".config")))
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "No configuration directory"))?;
        let file = config.join("doty/world-clock.json");
        let saved: Option<Vec<String>> = load_json_with_default(&file);
        let pinned = saved
            .unwrap_or_else(|| {
                DEFAULT_ZONES
                    .iter()
                    .filter(|zone| **zone != local.zone)
                    .take(4)
                    .map(|zone| (*zone).into())
                    .collect()
            })
            .into_iter()
            .filter(|zone| catalog.iter().any(|city| &city.zone == zone))
            .collect();
        Ok(Self {
            catalog,
            local,
            pinned,
            file,
            globe: globe::Globe::new(),
        })
    }

    fn cities(&self) -> impl Iterator<Item = &City> {
        std::iter::once(&self.local).chain(self.pinned.iter().filter_map(|zone| {
            self.catalog
                .iter()
                .find(|city| &city.zone == zone && city.zone != self.local.zone)
        }))
    }

    fn clocks(&self) -> Vec<Clock> {
        self.clocks_at(now_seconds())
    }

    fn clocks_at(&self, seconds: u64) -> Vec<Clock> {
        let stamp = format!("@{seconds}");
        let local = clock(None, &stamp);
        self.cities()
            .map(|city| {
                let here = city.zone == self.local.zone;
                let reading = if here {
                    local.clone()
                } else {
                    clock(Some(&city.zone), &stamp)
                };
                let day = match (reading.as_ref(), local.as_ref()) {
                    (Some(reading), Some(local)) if reading.date > local.date => "Tomorrow",
                    (Some(reading), Some(local)) if reading.date < local.date => "Yesterday",
                    _ => "",
                };
                let difference = reading
                    .as_ref()
                    .zip(local.as_ref())
                    .map(|(reading, local)| offset_label(reading.offset - local.offset))
                    .unwrap_or_default();
                let daylight = reading
                    .as_ref()
                    .map(|reading| daylight::for_city(seconds, reading.offset, city.coordinates));
                Clock {
                    city: city.clone(),
                    time: reading
                        .as_ref()
                        .map_or_else(|| "—".into(), |reading| reading.time.clone()),
                    abbreviation: reading
                        .as_ref()
                        .map_or_else(String::new, |reading| reading.abbreviation.clone()),
                    date_label: reading.map_or_else(String::new, |reading| reading.date_label),
                    difference,
                    daylight,
                    day,
                    local: here,
                }
            })
            .collect()
    }

    fn scrub(&self, zone: &str, fraction: f64, anchor: u64) -> Reply<'_> {
        let now = now_seconds();
        let anchor = anchor.min(now);
        let zone = self.cities().find(|city| city.zone == zone);
        let reading = zone.and_then(|city| clock(Some(&city.zone), &format!("@{anchor}")));
        let Some(reading) = reading else {
            return Reply::Preview {
                clocks: self.clocks(),
                minutes: 0,
            };
        };
        let local_seconds = (anchor as i64 + i64::from(reading.offset) * 60).rem_euclid(86400);
        let target_minute = (fraction.clamp(0.0, 1.0) * 1440.0).round() as i32;
        let offset = target_minute - (local_seconds / 60) as i32;
        let minutes = (offset + 719).rem_euclid(1440) - 719;
        let preview = (anchor - anchor % 60).saturating_add_signed(i64::from(minutes) * 60);
        Reply::Preview {
            clocks: self.clocks_at(preview),
            minutes,
        }
    }

    fn update_pinned(&mut self, zone: String, add: bool) -> io::Result<()> {
        let mut pinned = self.pinned.clone();
        if add {
            if zone == self.local.zone
                || pinned.contains(&zone)
                || !self.catalog.iter().any(|city| city.zone == zone)
            {
                return Ok(());
            }
            pinned.push(zone);
        } else {
            pinned.retain(|item| item != &zone);
        }
        save_json_atomic(&self.file, &pinned)?;
        self.pinned = pinned;
        Ok(())
    }

    fn handle(&mut self, request: Request) -> Reply<'_> {
        match request {
            Request::Refresh => Reply::Clocks(self.clocks()),
            Request::Scrub {
                zone,
                fraction,
                anchor,
            } => self.scrub(&zone, fraction, anchor),
            Request::Search { query } => {
                let query = query.trim().to_lowercase().replace('_', " ");
                Reply::Matches(
                    self.catalog
                        .iter()
                        .filter(|city| {
                            city.zone != self.local.zone
                                && !self.pinned.contains(&city.zone)
                                && (city.label.to_lowercase().contains(&query)
                                    || city.zone.to_lowercase().replace('_', " ").contains(&query))
                        })
                        .take(6)
                        .collect(),
                )
            }
            Request::Add { zone } => match self.update_pinned(zone, true) {
                Ok(()) => Reply::Clocks(self.clocks()),
                Err(error) => Reply::Error(error.to_string()),
            },
            Request::Remove { zone } => match self.update_pinned(zone, false) {
                Ok(()) => Reply::Clocks(self.clocks()),
                Err(error) => Reply::Error(error.to_string()),
            },
            Request::Frame {
                longitude,
                latitude,
            } => Reply::Frame(
                self.globe.frame(
                    longitude,
                    latitude,
                    self.cities()
                        .filter_map(|city| Some((city.zone.as_str(), city.coordinates?))),
                ),
            ),
        }
    }
}

fn reply(output: &mut impl Write, data: &Reply<'_>) -> io::Result<()> {
    serde_json::to_writer(&mut *output, data)?;
    writeln!(output)?;
    output.flush()
}

fn main() -> io::Result<()> {
    let mode = env::args().nth(1);
    if mode.as_deref() == Some("--local-weather") {
        let root = zone_root();
        let zone = local_zone(root);
        let city = read_catalog(root)
            .into_iter()
            .find(|city| city.zone == zone)
            .unwrap_or_else(|| city_for(&zone));
        wabi::print_json(&weather::local(city));
        return Ok(());
    }
    let mut app = App::new()?;
    if mode.as_deref() == Some("--weather") {
        let reading = weather::current(app.cities().skip(1));
        wabi::print_json(&reading);
        return Ok(());
    }
    let mut output = io::stdout().lock();
    reply(&mut output, &Reply::Clocks(app.clocks()))?;
    for line in io::stdin().lock().lines() {
        let line = line?;
        let response = match serde_json::from_str::<Request>(&line) {
            Ok(request) => app.handle(request),
            Err(error) => Reply::Error(error.to_string()),
        };
        reply(&mut output, &response)?;
    }
    Ok(())
}
