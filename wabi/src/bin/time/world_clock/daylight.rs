use serde::Serialize;

const DAY: f64 = 86400.0;

#[derive(Serialize)]
pub struct Daylight {
    pub progress: f64,
    pub spans: Vec<[f64; 2]>,
    pub lit: bool,
    pub phase: f64,
}

fn sun_position(timestamp: f64) -> (f64, f64) {
    let days = timestamp / DAY - 10957.5;
    let mean_lon = (280.460 + 0.9856474 * days).rem_euclid(360.0);
    let anomaly = (357.528 + 0.9856003 * days).to_radians();
    let ecliptic_lon =
        (mean_lon + 1.915 * anomaly.sin() + 0.020 * (2.0 * anomaly).sin()).to_radians();
    let tilt = (23.44 - 0.0000004 * days).to_radians();
    let (sin_lon, cos_lon) = ecliptic_lon.sin_cos();
    let declination = (tilt.sin() * sin_lon).asin();
    let right_ascension = (tilt.cos() * sin_lon).atan2(cos_lon).to_degrees();
    let correction = (mean_lon - right_ascension + 180.0).rem_euclid(360.0) - 180.0;
    let longitude = 180.0 - timestamp.rem_euclid(DAY) / 240.0 - correction;
    (declination, longitude)
}

pub fn for_city(seconds: u64, offset_minutes: i32, coordinates: Option<[f64; 2]>) -> Daylight {
    let now = seconds as f64;
    let phase = ((now / DAY + 2440587.5 - 2451550.1) / 29.530588853).rem_euclid(1.0);
    let progress = (now + f64::from(offset_minutes) * 60.0).rem_euclid(DAY) / DAY;
    let Some([latitude, longitude]) = coordinates else {
        return Daylight {
            progress,
            spans: Vec::new(),
            lit: false,
            phase,
        };
    };

    let midnight = now - progress * DAY;
    let mut noon = midnight + DAY / 2.0;
    for _ in 0..3 {
        let (_, solar_longitude) = sun_position(noon);
        noon += ((solar_longitude - longitude + 180.0).rem_euclid(360.0) - 180.0) * 240.0;
    }
    let (declination, _) = sun_position(noon);
    let latitude = latitude.to_radians();
    let horizon = (-0.833_f64).to_radians();
    let cos_hour_angle =
        (horizon.sin() - latitude.sin() * declination.sin()) / (latitude.cos() * declination.cos());
    let spans = if cos_hour_angle <= -1.0 {
        vec![[0.0, 1.0]]
    } else if cos_hour_angle >= 1.0 {
        Vec::new()
    } else {
        let half_day = cos_hour_angle.acos().to_degrees() * 240.0;
        [-DAY, 0.0, DAY]
            .into_iter()
            .filter_map(|shift| {
                let start = ((noon - midnight - half_day + shift) / DAY).clamp(0.0, 1.0);
                let end = ((noon - midnight + half_day + shift) / DAY).clamp(0.0, 1.0);
                (end > start).then_some([start, end])
            })
            .collect()
    };
    let lit = spans
        .iter()
        .any(|[start, end]| progress >= *start && progress < *end);
    Daylight {
        progress,
        spans,
        lit,
        phase,
    }
}
