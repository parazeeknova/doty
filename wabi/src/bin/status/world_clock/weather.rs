use super::City;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::env;
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use wabi::settings::{load_json_with_default, save_json_atomic};

#[derive(Deserialize)]
struct Forecast {
    current: Option<Conditions>,
}

#[derive(Deserialize)]
struct Conditions {
    temperature_2m: f64,
    weather_code: u8,
}

#[derive(Serialize)]
pub struct Weather {
    temperature: i16,
    glyph: &'static str,
}

#[derive(Default, Deserialize, Serialize)]
struct Cache {
    fetched_at: u64,
    cities: BTreeMap<String, (i16, u8)>,
}

fn glyph(code: u8) -> &'static str {
    match code {
        0..=1 => "󰖨",
        2 => "󰖕",
        3 | 45 | 48 => "󰖐",
        71..=77 | 85..=86 => "󰖘",
        51..=67 | 80..=82 | 95..=99 => "󰖗",
        _ => "",
    }
}

pub fn current<'a>(cities: impl Iterator<Item = &'a City>) -> BTreeMap<String, Weather> {
    let cities: Vec<_> = cities
        .filter_map(|city| Some((&city.zone, city.coordinates?)))
        .collect();
    if cities.is_empty() {
        return BTreeMap::new();
    }

    let cache_path = env::var_os("XDG_CACHE_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|value| PathBuf::from(value).join(".cache")))
        .map(|directory| directory.join("doty/world-clock-weather.json"));
    let mut cache: Cache = cache_path
        .as_deref()
        .map(load_json_with_default)
        .unwrap_or_default();
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    if now.saturating_sub(cache.fetched_at) >= 900
        || cities
            .iter()
            .any(|(zone, _)| !cache.cities.contains_key(*zone))
    {
        let latitudes = cities
            .iter()
            .map(|(_, point)| format!("{:.4}", point[0]))
            .collect::<Vec<_>>()
            .join(",");
        let longitudes = cities
            .iter()
            .map(|(_, point)| format!("{:.4}", point[1]))
            .collect::<Vec<_>>()
            .join(",");
        let url = format!(
            "https://api.open-meteo.com/v1/forecast?current=temperature_2m,weather_code&temperature_unit=fahrenheit&latitude={latitudes}&longitude={longitudes}"
        );
        if let Ok(output) = Command::new("curl")
            .args(["-fsS", "--max-time", "8", &url])
            .output()
            && output.status.success()
            && let Ok(value) = serde_json::from_slice::<serde_json::Value>(&output.stdout)
        {
            let forecasts = if value.is_array() {
                serde_json::from_value::<Vec<Forecast>>(value)
            } else {
                serde_json::from_value::<Forecast>(value).map(|forecast| vec![forecast])
            };
            if let Ok(forecasts) = forecasts {
                cache.cities = cities
                    .iter()
                    .zip(forecasts)
                    .filter_map(|((zone, _), forecast)| {
                        let current = forecast.current?;
                        Some((
                            (*zone).clone(),
                            (current.temperature_2m.round() as i16, current.weather_code),
                        ))
                    })
                    .collect();
                cache.fetched_at = now;
                if let Some(path) = &cache_path {
                    let _ = save_json_atomic(path, &cache);
                }
            }
        }
    }
    cities
        .into_iter()
        .filter_map(|(zone, _)| {
            let (temperature, code) = *cache.cities.get(zone)?;
            Some((
                zone.clone(),
                Weather {
                    temperature,
                    glyph: glyph(code),
                },
            ))
        })
        .collect()
}
