use std::f64::consts::PI;
use std::path::Path;

use anyhow::Result;
use image::{DynamicImage, imageops::FilterType};
use serde::Serialize;

const SIDE: usize = 32;
const COLOR_SIZE: usize = 8 * 8 * 3;

#[derive(Clone, Copy, Debug, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Exact,
    Near,
}

#[derive(Clone, Debug, Serialize)]
pub struct Match {
    pub existing_id: i64,
    pub kind: Kind,
    pub perceptual_distance: Option<u32>,
}

pub struct Fingerprint {
    perceptual: u64,
    gradient: u64,
    colors: [u8; COLOR_SIZE],
}

impl Fingerprint {
    pub fn read(preview: &Path) -> Result<Self> {
        Ok(Self::compute(&image::open(preview)?))
    }

    fn compute(image: &DynamicImage) -> Self {
        let thumbnail = image.resize_exact(SIDE as u32, SIDE as u32, FilterType::Triangle);
        let gray = thumbnail.to_luma8();
        let basis: [[f64; SIDE]; 8] = std::array::from_fn(|frequency| {
            std::array::from_fn(|position| {
                (PI * (position as f64 + 0.5) * frequency as f64 / SIDE as f64).cos()
            })
        });
        let horizontal: [[f64; 8]; SIDE] = std::array::from_fn(|row| {
            std::array::from_fn(|frequency| {
                (0..SIDE)
                    .map(|column| {
                        f64::from(gray.as_raw()[row * SIDE + column]) * basis[frequency][column]
                    })
                    .sum()
            })
        });
        let coefficients: [f64; 63] = std::array::from_fn(|offset| {
            let index = offset + 1;
            let coefficient: f64 = (0..SIDE)
                .map(|row| horizontal[row][index % 8] * basis[index / 8][row])
                .sum();
            (coefficient / 32.0).round()
        });
        let mut ordered = coefficients;
        ordered.sort_unstable_by(f64::total_cmp);
        let median = ordered[31];
        let perceptual = coefficients
            .iter()
            .fold(0, |hash, &value| (hash << 1) | u64::from(value > median));

        let gradient_image = image::imageops::resize(&gray, 9, 8, FilterType::Triangle);
        let gradient = gradient_image
            .as_raw()
            .chunks_exact(9)
            .flat_map(|row| row.windows(2))
            .fold(0, |hash, pair| {
                (hash << 1) | u64::from(pair[0].saturating_sub(pair[1]) > 2)
            });
        let colors = thumbnail
            .resize_exact(8, 8, FilterType::Triangle)
            .into_rgb8()
            .into_raw()
            .try_into()
            .expect("8 × 8 RGB image");
        Self {
            perceptual,
            gradient,
            colors,
        }
    }

    pub fn encode(&self) -> Vec<u8> {
        let mut output = Vec::with_capacity(16 + COLOR_SIZE);
        output.extend(self.perceptual.to_le_bytes());
        output.extend(self.gradient.to_le_bytes());
        output.extend(self.colors);
        output
    }

    pub fn decode(data: &[u8]) -> Option<Self> {
        Some(Self {
            perceptual: u64::from_le_bytes(data.get(..8)?.try_into().ok()?),
            gradient: u64::from_le_bytes(data.get(8..16)?.try_into().ok()?),
            colors: data.get(16..)?.try_into().ok()?,
        })
    }

    pub fn distance(&self, other: &Self, size: (u32, u32), other_size: (u32, u32)) -> Option<u32> {
        let left = u64::from(size.0) * u64::from(other_size.1);
        let right = u64::from(other_size.0) * u64::from(size.1);
        if left == 0 || right == 0 || left.abs_diff(right) as f64 / left.max(right) as f64 > 0.025 {
            return None;
        }
        let perceptual = (self.perceptual ^ other.perceptual).count_ones();
        let gradient = (self.gradient ^ other.gradient).count_ones();
        let color_error: usize = self
            .colors
            .iter()
            .zip(other.colors)
            .map(|(&a, b)| usize::from(a.abs_diff(b)))
            .sum();
        (perceptual <= 8 && gradient <= 8 && color_error <= COLOR_SIZE * 10).then_some(perceptual)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgb, RgbImage};

    #[test]
    fn matches_resized_images_without_merging_other_colors_or_crops() {
        let original = DynamicImage::ImageRgb8(RgbImage::from_fn(192, 128, |x, y| {
            Rgb([(x * y / 113) as u8, (x * 2) as u8, (y * 2) as u8])
        }));
        let scaled = original.resize_exact(96, 64, FilterType::Triangle);
        let source = Fingerprint::compute(&original);
        let candidate = Fingerprint::decode(&Fingerprint::compute(&scaled).encode()).unwrap();
        assert!(source.distance(&candidate, (192, 128), (96, 64)).is_some());
        assert!(source.distance(&candidate, (192, 128), (96, 60)).is_none());
        let changed = Fingerprint::compute(&original.huerotate(150));
        assert!(source.distance(&changed, (192, 128), (192, 128)).is_none());
    }
}
