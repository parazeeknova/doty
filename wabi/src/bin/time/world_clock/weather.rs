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
    description: &'static str,
}

#[derive(Serialize)]
pub struct LocalWeather {
    location: String,
    #[serde(flatten)]
    conditions: Weather,
}

#[derive(Default, Deserialize, Serialize)]
struct Cache {
    fetched_at: u64,
    cities: BTreeMap<String, (i16, u8)>,
}

fn conditions(code: u8) -> (&'static str, &'static str) {
    match code {
        0 => ("󰖨", "Clear"),
        1..=2 => ("󰖕", "Partly cloudy"),
        3 => ("󰖐", "Overcast"),
        45 | 48 => ("󰖑", "Fog"),
        51..=57 => ("󰖗", "Drizzle"),
        61..=67 => ("󰖗", "Rain"),
        71..=77 | 85..=86 => ("󰖘", "Snow"),
        80..=82 => ("󰖗", "Showers"),
        95..=99 => ("󰖓", "Thunderstorms"),
        _ => ("󰖐", "Conditions unavailable"),
    }
}

pub fn current<'a>(cities: impl Iterator<Item = &'a City>) -> BTreeMap<String, Weather> {
    current_for(cities, "fahrenheit", "world-clock-weather.json")
}

pub fn local(mut city: City) -> Option<LocalWeather> {
    if let Some(config_path) = env::var_os("XDG_CONFIG_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|value| PathBuf::from(value).join(".config")))
    {
        #[derive(Deserialize)]
        struct Location {
            name: String,
            latitude: f64,
            longitude: f64,
        }
        let location: Option<Location> =
            load_json_with_default(&config_path.join("doty/weather.json"));
        if let Some(location) = location
            && !location.name.trim().is_empty()
            && (-90.0..=90.0).contains(&location.latitude)
            && (-180.0..=180.0).contains(&location.longitude)
        {
            city.zone = format!("{:.4},{:.4}", location.latitude, location.longitude);
            city.label = location.name;
            city.coordinates = Some([location.latitude, location.longitude]);
        }
    }

    let conditions =
        current_for(std::iter::once(&city), "celsius", "local-weather.json").remove(&city.zone)?;
    Some(LocalWeather {
        location: city.label,
        conditions,
    })
}

fn current_for<'a>(
    cities: impl Iterator<Item = &'a City>,
    unit: &str,
    cache_file: &str,
) -> BTreeMap<String, Weather> {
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
        .map(|directory| directory.join("doty").join(cache_file));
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
            "https://api.open-meteo.com/v1/forecast?current=temperature_2m,weather_code&temperature_unit={unit}&latitude={latitudes}&longitude={longitudes}"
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
            let (glyph, description) = conditions(code);
            Some((
                zone.clone(),
                Weather {
                    temperature,
                    glyph,
                    description,
                },
            ))
        })
        .collect()
}
