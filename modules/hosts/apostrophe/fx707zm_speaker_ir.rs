use std::env;
use std::f64::consts::{LN_10, TAU};
use std::fs::File;
use std::io::{self, BufWriter, Write};
use std::path::Path;

const RATE: u32 = 48_000;
const LENGTH: usize = 4096;

// USB_VID_0B05_PID_6205.xml, internal_speaker at 48 kHz.
const FREQUENCIES: [f64; 20] = [
    47., 141., 234., 328., 469., 656., 844., 1031., 1313., 1688., 2250., 3000., 3750., 4688.,
    5813., 7125., 9000., 11250., 13875., 19688.,
];
const OPTIMIZER: [i16; 20] = [
    0, 0, 0, 50, 19, 72, 72, 75, 29, 112, 29, 43, 0, 69, 118, 50, 62, 115, 115, 118,
];
const CINEMA: [i16; 20] = [
    0, 69, 134, 141, 147, 141, 72, 75, 29, 91, 29, 43, 0, 69, 102, 50, 138, 158, 171, 171,
];
// Louder Windows Movies probe, compensated for the Linux high-pass and
// dialogue stage. Keep the correction bounded in the lowest bands.
const MOVIES: [i16; 20] = [
    0, 128, 128, 142, 117, 97, 91, 87, 85, 81, 74, 71, 74, 81, 81, 78, 67, 57, 58, 68,
];
const VOICE: [i16; 20] = [
    -139, -102, -93, -10, 19, 72, 72, 75, 29, 112, 29, 43, 0, 69, 118, 19, -66, -90, -77, -83,
];
// Generic headphone VLLDP curves. Large and Default use the same values.
const HEADPHONES: [i16; 20] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 6, 8, 10, 12, 12, 14, 16,
];
const HEADPHONES_SMALL: [i16; 20] = [
    -16, 16, 32, 32, 32, 48, 48, 32, -16, -96, -64, -62, -60, -90, -56, -4, -4, -4, -2, -16,
];
const HEADPHONES_MEDIUM: [i16; 20] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 4, 6, 8, 12, 12, 12, 14, 0,
];
const BALANCED_IEQ: [i16; 20] = [
    157, 167, 218, 218, 203, 188, 192, 192, 205, 213, 218, 209, 193, 159, 134, 97, 71, 22, -90,
    -283,
];
const DETAILED_IEQ: [i16; 20] = [
    150, 142, 188, 216, 189, 195, 202, 199, 210, 225, 230, 236, 235, 235, 214, 165, 112, 49, -24,
    -217,
];
const WARM_IEQ: [i16; 20] = [
    114, 146, 183, 169, 170, 128, 103, 90, 98, 126, 127, 140, 96, 85, 80, 66, 38, -32, -132, -275,
];

fn log_magnitude(curve: &[i16; 20], target: &[i16; 20], ieq: f64) -> Vec<f64> {
    let frequencies = FREQUENCIES.map(f64::ln);
    let gains = std::array::from_fn::<_, 20, _>(|band| {
        (f64::from(curve[band]) + ieq * f64::from(target[band])) / 16.0
    });
    let peak = gains.iter().copied().fold(f64::NEG_INFINITY, f64::max);

    (0..=LENGTH / 2)
        .map(|bin| {
            let frequency = (bin as f64 * f64::from(RATE) / LENGTH as f64)
                .max(FREQUENCIES[0])
                .ln();
            let upper = frequencies.partition_point(|&center| center <= frequency);
            let gain = if upper == frequencies.len() {
                gains[upper - 1]
            } else {
                let lower = upper - 1;
                let fraction =
                    (frequency - frequencies[lower]) / (frequencies[upper] - frequencies[lower]);
                gains[lower] + fraction * (gains[upper] - gains[lower])
            };
            (gain - peak) * LN_10 / 20.0
        })
        .collect()
}

fn minimum_phase_ir(curve: &[i16; 20], target: &[i16; 20], ieq: f64) -> Vec<f64> {
    let magnitude = log_magnitude(curve, target, ieq);
    let half = LENGTH / 2;
    // The real cepstrum is even. Folding its negative-time side into the
    // positive-time side gives the phase of the causal minimum-phase filter.
    let folded_cepstrum: Vec<_> = (1..half)
        .map(|sample| {
            let angle = TAU * sample as f64 / LENGTH as f64;
            let middle: f64 = (1..half)
                .map(|bin| 2.0 * magnitude[bin] * (angle * bin as f64).cos())
                .sum();
            let nyquist = magnitude[half] * (-1.0_f64).powi(sample as i32);
            2.0 * (magnitude[0] + middle + nyquist) / LENGTH as f64
        })
        .collect();
    let spectrum: Vec<_> = (1..half)
        .map(|bin| {
            let angle = TAU * bin as f64 / LENGTH as f64;
            let phase: f64 = folded_cepstrum
                .iter()
                .enumerate()
                .map(|(index, value)| -value * (angle * (index + 1) as f64).sin())
                .sum();
            (magnitude[bin].exp(), phase)
        })
        .collect();
    // This runs once at build time. Using the direct transforms keeps the
    // generator dependency-free and the PipeWire runtime on its native FFT.
    (0..LENGTH)
        .map(|sample| {
            let angle = TAU * sample as f64 / LENGTH as f64;
            let middle: f64 = spectrum
                .iter()
                .enumerate()
                .map(|(index, (amplitude, phase))| {
                    2.0 * amplitude * (angle * (index + 1) as f64 + phase).cos()
                })
                .sum();
            let nyquist = magnitude[half].exp() * (-1.0_f64).powi(sample as i32);
            (magnitude[0].exp() + middle + nyquist) / LENGTH as f64
        })
        .collect()
}

fn write_wave(path: &Path, impulse: &[f64]) -> io::Result<()> {
    let mut output = BufWriter::new(File::create(path)?);
    let data_size = impulse.len() as u32 * 4;
    output.write_all(b"RIFF")?;
    output.write_all(&(36 + data_size).to_le_bytes())?;
    output.write_all(b"WAVEfmt ")?;
    output.write_all(&16_u32.to_le_bytes())?;
    output.write_all(&1_u16.to_le_bytes())?; // PCM
    output.write_all(&1_u16.to_le_bytes())?; // Mono impulse, shared by both channels
    output.write_all(&RATE.to_le_bytes())?;
    output.write_all(&(RATE * 4).to_le_bytes())?;
    output.write_all(&4_u16.to_le_bytes())?;
    output.write_all(&32_u16.to_le_bytes())?;
    output.write_all(b"data")?;
    output.write_all(&data_size.to_le_bytes())?;
    for sample in impulse {
        let pcm = (sample * f64::from(i32::MAX)).round() as i32;
        output.write_all(&pcm.to_le_bytes())?;
    }
    output.flush()
}

fn main() -> io::Result<()> {
    let mut args = env::args_os().skip(1);
    let usage = || {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            "usage: fx707zm-speaker-ir <speaker|cinema|movies|voice|headphones|headphones-small|headphones-medium> <balanced|detailed|warm> <IEQ percent> <output.wav>",
        )
    };
    let curve = match args.next().as_deref().and_then(std::ffi::OsStr::to_str) {
        Some("speaker") => &OPTIMIZER,
        Some("cinema") => &CINEMA,
        Some("movies") => &MOVIES,
        Some("voice") => &VOICE,
        Some("headphones") => &HEADPHONES,
        Some("headphones-small") => &HEADPHONES_SMALL,
        Some("headphones-medium") => &HEADPHONES_MEDIUM,
        _ => return Err(usage()),
    };
    let target = match args.next().as_deref().and_then(std::ffi::OsStr::to_str) {
        Some("balanced") => &BALANCED_IEQ,
        Some("detailed") => &DETAILED_IEQ,
        Some("warm") => &WARM_IEQ,
        _ => return Err(usage()),
    };
    let ieq = args
        .next()
        .and_then(|value| value.to_str()?.parse::<u8>().ok())
        .filter(|percent| *percent <= 100)
        .ok_or_else(usage)?;
    let path = args.next().ok_or_else(usage)?;
    if args.next().is_some() {
        return Err(usage());
    }
    write_wave(
        Path::new(&path),
        &minimum_phase_ir(curve, target, f64::from(ieq) / 100.0),
    )
}
