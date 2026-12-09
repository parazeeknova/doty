use serde::Serialize;

const CENTER: f64 = 64.0;
const RADIUS: f64 = 60.0;

pub struct Globe {
    coastlines: Vec<Vec<f64>>,
    grid: Vec<Vec<f64>>,
}

#[derive(Serialize)]
pub struct Marker<'a> {
    pub zone: &'a str,
    pub point: [f32; 2],
}

#[derive(Serialize)]
pub struct Frame<'a> {
    grid: Vec<Vec<[f32; 2]>>,
    land: Vec<Vec<[f32; 2]>>,
    markers: Vec<Marker<'a>>,
    silhouette: Vec<Vec<[f32; 2]>>,
}

struct Projection {
    longitude: f64,
    sin_latitude: f64,
    cos_latitude: f64,
}

impl Projection {
    fn point(&self, lat: f64, lon: f64) -> (f64, f64, f64) {
        let (sin_lat, cos_lat) = lat.to_radians().sin_cos();
        let (sin_lon, cos_lon) = (lon - self.longitude).to_radians().sin_cos();
        let front = cos_lat * cos_lon;
        (
            cos_lat * sin_lon,
            self.sin_latitude * front - self.cos_latitude * sin_lat,
            self.sin_latitude * sin_lat + self.cos_latitude * front,
        )
    }

    fn paths(&self, lines: &[Vec<f64>]) -> Vec<Vec<[f32; 2]>> {
        let mut paths = Vec::new();
        for line in lines {
            let mut path = Vec::new();
            let mut previous: Option<(f64, f64, f64)> = None;
            for &[longitude, latitude] in line.as_chunks::<2>().0 {
                let point = self.point(latitude, longitude);
                if let Some(last) = previous
                    && (last.2 >= 0.0) != (point.2 >= 0.0)
                {
                    let t = last.2 / (last.2 - point.2);
                    let x = last.0 + (point.0 - last.0) * t;
                    let y = last.1 + (point.1 - last.1) * t;
                    let length = x.hypot(y).max(f64::EPSILON);
                    path.push(pixels(x / length, y / length));
                }
                if point.2 >= 0.0 {
                    path.push(pixels(point.0, point.1));
                } else if path.len() > 1 {
                    paths.push(std::mem::take(&mut path));
                } else {
                    path.clear();
                }
                previous = Some(point);
            }
            if path.len() > 1 {
                paths.push(path);
            }
        }
        paths
    }

    fn silhouette(&self, lines: &[Vec<f64>]) -> Vec<Vec<[f32; 2]>> {
        lines
            .iter()
            .filter(|line| line.len() >= 40)
            .filter_map(|ring| {
                let mut points = Vec::new();
                let mut previous = self.point(ring[ring.len() - 1], ring[ring.len() - 2]);
                for &[longitude, latitude] in ring.as_chunks::<2>().0 {
                    let point = self.point(latitude, longitude);
                    if (previous.2 >= 0.0) != (point.2 >= 0.0) {
                        let t = previous.2 / (previous.2 - point.2);
                        let x = previous.0 + (point.0 - previous.0) * t;
                        let y = previous.1 + (point.1 - previous.1) * t;
                        let angle = y.atan2(x);
                        points.push((angle.cos(), angle.sin(), Some(angle)));
                    }
                    if point.2 >= 0.0 {
                        points.push((point.0, point.1, None));
                    }
                    previous = point;
                }
                if points.len() < 3 {
                    return None;
                }
                let mut path = Vec::new();
                for (index, &(x, y, edge)) in points.iter().enumerate() {
                    path.push(pixels(x, y));
                    let next = points[(index + 1) % points.len()].2;
                    if let (Some(start), Some(end)) = (edge, next) {
                        let pi = std::f64::consts::PI;
                        let delta = (end - start + pi).rem_euclid(2.0 * pi) - pi;
                        let steps = (delta.abs() / 0.15).ceil() as usize;
                        for i in 1..steps {
                            let angle = start + delta * i as f64 / steps as f64;
                            path.push(pixels(angle.cos(), angle.sin()));
                        }
                    }
                }
                Some(path)
            })
            .collect()
    }
}

fn pixels(x: f64, y: f64) -> [f32; 2] {
    [
        (((CENTER + x * RADIUS) * 100.0).round() / 100.0) as f32,
        (((CENTER + y * RADIUS) * 100.0).round() / 100.0) as f32,
    ]
}

impl Globe {
    pub fn new() -> Self {
        // Natural Earth 110m coastlines (public domain), from Omarchy's Elsewhen data.
        let coastlines = serde_json::from_str(include_str!("coastlines.json"))
            .expect("bundled world clock coastlines");
        let mut grid = Vec::new();
        for lon in (-180..180).step_by(30) {
            grid.push(
                (-90..=90)
                    .step_by(6)
                    .flat_map(|lat| [f64::from(lon), f64::from(lat)])
                    .collect(),
            );
        }
        for lat in (-60..=60).step_by(30) {
            grid.push(
                (-180..=180)
                    .step_by(6)
                    .flat_map(|lon| [f64::from(lon), f64::from(lat)])
                    .collect(),
            );
        }
        Self { coastlines, grid }
    }

    pub fn frame<'a>(
        &self,
        longitude: f64,
        latitude: f64,
        cities: impl Iterator<Item = (&'a str, [f64; 2])>,
    ) -> Frame<'a> {
        let (sin_latitude, cos_latitude) = latitude.clamp(-75.0, 75.0).to_radians().sin_cos();
        let projection = Projection {
            longitude,
            sin_latitude,
            cos_latitude,
        };
        let markers = cities
            .filter_map(|(zone, [lat, lon])| {
                let (x, y, depth) = projection.point(lat, lon);
                (depth >= 0.0).then(|| Marker {
                    zone,
                    point: pixels(x, y),
                })
            })
            .collect();
        Frame {
            grid: projection.paths(&self.grid),
            land: projection.paths(&self.coastlines),
            markers,
            silhouette: projection.silhouette(&self.coastlines),
        }
    }
}
