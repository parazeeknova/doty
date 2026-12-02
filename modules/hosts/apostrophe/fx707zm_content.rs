//! Stereo content processing driven by the OEM profile switches.

#[derive(Default)]
pub struct Controls {
    pub dialogue: f32,
    pub leveling: f32,
    pub spatial: f32,
    pub calibration: PlaybackCalibration,
}

#[derive(Clone, Copy, Default)]
pub enum PlaybackCalibration {
    #[default]
    Uncalibrated,
    Dynamic,
    Movies,
    Gaming,
    AuxDynamic,
}

// Windows C-Media speaker loopback, Dynamic vs. raw, using the same
// flat 20-tone probe at each level. Input is broadband RMS in dBFS.
// The last point tapers the gain away above the measured range.
const SPEAKER_DYNAMIC_CURVE: [(f32, f32); 9] = [
    (-77.13, 6.19),
    (-69.17, 6.14),
    (-57.13, 5.32),
    (-51.11, 3.88),
    (-45.09, 2.25),
    (-39.07, 1.39),
    (-35.55, 1.18),
    (-29.53, 1.05),
    (-16.0, 0.0),
];

// Windows Movies loopback, relative to the louder part of the gain curve.
// At very low levels, taper back to unity so silence does not keep the
// speaker leveler at its maximum gain.
const SPEAKER_MOVIES_CURVE: [(f32, f32); 9] = [
    (-90.0, 0.0),
    (-69.17, 15.65),
    (-63.15, 17.38),
    (-57.13, 18.35),
    (-51.11, 14.64),
    (-45.09, 5.87),
    (-35.55, 0.20),
    (-29.53, 0.0),
    (-16.0, 0.0),
];

// Windows Gaming broadband gain relative to the -29.53 dBFS probe.
// Above the measured range, taper the fixed EQ gain for loud game audio.
const SPEAKER_GAMING_CURVE: [(f32, f32); 8] = [
    (-90.0, 0.0),
    (-57.13, 14.25),
    (-51.11, 10.69),
    (-45.09, 5.95),
    (-35.55, 0.31),
    (-29.53, 0.0),
    (-15.0, -8.0),
    (-6.0, -11.0),
];

// Windows Dynamic loopback with a 3.5 mm headphone plugged into the shared codec.
const AUX_DYNAMIC_CURVE: [(f32, f32); 10] = [
    (-90.0, 0.0),
    (-69.17, 17.52),
    (-63.15, 18.19),
    (-57.13, 15.40),
    (-51.11, 10.72),
    (-45.09, 6.15),
    (-39.07, 1.69),
    (-35.55, 0.09),
    (-29.53, 0.0),
    (-16.0, 0.0),
];

const SPECTRAL_CORNERS: [f64; 4] = [140.0, 700.0, 3000.0, 10_500.0];
const PROBE_FREQUENCIES: [u32; 20] = [
    47, 141, 234, 328, 469, 656, 844, 1031, 1313, 1688, 2250, 3000, 3750, 4688, 5813, 7125, 9000,
    11250, 13875, 19688,
];

// Fits to equal-RMS Windows Dynamic captures relative to flat input.
// Left/right share a direct gain and four parallel low-pass mix gains.
// At -35.55 dBFS the bright response below 1 kHz was irregular, so that
// fit uses the bands from 1.3 kHz up.
const SPEAKER_SPECTRAL_CURVE: [(f32, [[f32; 5]; 2]); 4] = [
    (
        -57.13,
        [
            [0.1152, -0.1917, -0.0831, -0.0590, -0.0001],
            [-0.3241, -0.0231, 0.0233, 0.1084, 0.2816],
        ],
    ),
    (
        -45.09,
        [
            [0.6859, -0.0716, -0.1321, -0.2411, -0.3815],
            [-0.1917, 0.2179, 0.2280, 0.1271, 0.1092],
        ],
    ),
    (
        -35.55,
        [
            [0.4088, -0.0041, -0.0689, 0.0240, -0.3819],
            [-0.0264, 0.0025, 0.0402, 0.0265, 0.0098],
        ],
    ),
    (-16.0, [[0.0; 5]; 2]),
];

struct SpeakerSpectralEq {
    detector_alpha: f32,
    detector_low: [f32; 2],
    band_energy: [f32; 2],
    smoothed_energy: [f32; 2],
    detector_rate: f32,
    flat_contrast: f32,
    contrast_range: [f32; 2],
    filter_alpha: [f32; 4],
    filter_low: [[f32; 2]; 4],
    gain: [f32; 5],
    target: [f32; 5],
}

impl SpeakerSpectralEq {
    fn new(rate: f64, update_rate: f64) -> Self {
        let detector_alpha = coefficient(rate, 1200.0);
        // Calibrate the digital crossover to the same tones used for the
        // Windows transfer measurements, including rate-dependent warping.
        let contrast = |tilt| {
            let pole = 1.0 - f64::from(detector_alpha);
            let (mut low, mut high) = (0.0, 0.0);
            for frequency in PROBE_FREQUENCIES {
                let hz = f64::from(frequency);
                if hz >= rate * 0.5 {
                    break;
                }
                let distance = 2.0 * (std::f64::consts::PI * hz / rate).sin().powi(2);
                let weight =
                    (hz / 1100.0).powf(2.0 * tilt) / ((1.0 - pole).powi(2) + 2.0 * pole * distance);
                low += weight * (1.0 - pole).powi(2);
                high += weight * 2.0 * pole.powi(2) * distance;
            }
            (10.0 * (high / low).log10()) as f32
        };
        let flat_contrast = contrast(0.0);
        Self {
            detector_alpha,
            detector_low: [0.0; 2],
            band_energy: [0.0; 2],
            smoothed_energy: [0.0; 2],
            detector_rate: coefficient(update_rate, 0.75),
            flat_contrast,
            contrast_range: [
                flat_contrast - contrast(-0.38),
                contrast(0.38) - flat_contrast,
            ],
            filter_alpha: SPECTRAL_CORNERS.map(|hz| coefficient(rate, hz)),
            filter_low: [[0.0; 2]; 4],
            gain: [0.0; 5],
            target: [0.0; 5],
        }
    }

    fn process(&mut self, input: [f32; 2], gain_rate: f32) -> [f32; 2] {
        for (low, sample) in self.detector_low.iter_mut().zip(input) {
            *low += self.detector_alpha * (sample - *low);
            self.band_energy[0] += *low * *low;
            self.band_energy[1] += (sample - *low).powi(2);
        }
        for (gain, target) in self.gain.iter_mut().zip(self.target) {
            *gain += gain_rate * (target - *gain);
        }
        let mut output = input.map(|sample| sample * (1.0 + self.gain[0]));
        for (band, low) in self.filter_low.iter_mut().enumerate() {
            for channel in 0..2 {
                low[channel] += self.filter_alpha[band] * (input[channel] - low[channel]);
                output[channel] += low[channel] * self.gain[band + 1];
            }
        }
        output
    }

    fn update(&mut self, level: f32, frames: u32) {
        for (smoothed, sum) in self.smoothed_energy.iter_mut().zip(self.band_energy) {
            *smoothed += self.detector_rate * (sum / (2.0 * frames as f32) - *smoothed);
        }
        self.band_energy = [0.0; 2];
        let [low, high] = self.smoothed_energy.map(|energy| energy.max(1.0e-14));
        let contrast = 10.0 * (high / low).log10() - self.flat_contrast;
        let side = usize::from(contrast >= 0.0);
        let amount = (contrast.abs() / self.contrast_range[side].max(1.0)).min(1.0);
        let next = SPEAKER_SPECTRAL_CURVE.partition_point(|&(db, _)| db < level);
        let mute_fade = ((level + 90.0) / 12.0).clamp(0.0, 1.0);
        self.target = if next == 0 {
            SPEAKER_SPECTRAL_CURVE[0].1[side].map(|gain| gain * amount * mute_fade)
        } else if next == SPEAKER_SPECTRAL_CURVE.len() {
            [0.0; 5]
        } else {
            let (lo, lo_gain) = SPEAKER_SPECTRAL_CURVE[next - 1];
            let (hi, hi_gain) = SPEAKER_SPECTRAL_CURVE[next];
            let weight = (level - lo) / (hi - lo);
            std::array::from_fn(|i| {
                (lo_gain[side][i] + (hi_gain[side][i] - lo_gain[side][i]) * weight) * amount
            })
        };
    }
}

struct PlaybackGain {
    energy: f32,
    block_energy: f32,
    attack: f32,
    release: f32,
    gain: f32,
    gain_rate: f32,
    target: f32,
    frames: u32,
    update_interval: u32,
    equalizer: SpeakerSpectralEq,
}

impl PlaybackGain {
    fn new(rate: f64) -> Self {
        let update_interval = (rate * 0.005).round().max(1.0) as u32;
        let update_rate = rate / f64::from(update_interval);
        Self {
            energy: 0.0,
            block_energy: 0.0,
            attack: coefficient(update_rate, 4.0),
            release: coefficient(update_rate, 0.7),
            gain: 1.0,
            gain_rate: coefficient(rate, 9.0),
            target: 1.0,
            frames: 0,
            update_interval,
            equalizer: SpeakerSpectralEq::new(rate, update_rate),
        }
    }

    fn process(
        &mut self,
        input: [f32; 2],
        original: [f32; 2],
        profile: PlaybackCalibration,
    ) -> [f32; 2] {
        let (curve, corrected, detector): (&[(f32, f32)], [f32; 2], [f32; 2]) = match profile {
            PlaybackCalibration::Uncalibrated => return input,
            PlaybackCalibration::Dynamic => (
                &SPEAKER_DYNAMIC_CURVE,
                self.equalizer.process(input, self.gain_rate),
                input,
            ),
            PlaybackCalibration::Movies => (&SPEAKER_MOVIES_CURVE, input, original),
            PlaybackCalibration::Gaming => (&SPEAKER_GAMING_CURVE, input, original),
            PlaybackCalibration::AuxDynamic => (&AUX_DYNAMIC_CURVE, input, original),
        };
        let [left, right] = detector;
        let energy = 0.5 * (left * left + right * right);
        self.block_energy += energy;
        self.frames += 1;
        if self.frames == self.update_interval {
            let average = self.block_energy / self.update_interval as f32;
            let speed = if average > self.energy {
                self.attack
            } else {
                self.release
            };
            self.energy += speed * (average - self.energy);
            let db = 10.0 * self.energy.max(1.0e-12).log10();
            if matches!(profile, PlaybackCalibration::Dynamic) {
                self.equalizer.update(db, self.frames);
            }
            let next = curve.partition_point(|&(level, _)| level < db);
            let gain_db = if next == 0 {
                curve[0].1
            } else if next == curve.len() {
                curve[next - 1].1
            } else {
                let (low, low_gain) = curve[next - 1];
                let (high, high_gain) = curve[next];
                low_gain + (high_gain - low_gain) * (db - low) / (high - low)
            };
            self.target = 10.0_f32.powf(gain_db * 0.05);
            self.block_energy = 0.0;
            self.frames = 0;
        }
        self.gain += self.gain_rate * (self.target - self.gain);
        corrected.map(|sample| sample * self.gain)
    }
}

pub struct Content {
    pub rate: f64,
    speech_high: f32,
    speech_low: f32,
    cross_low: f32,
    envelope_rate: f32,
    level_rate: f32,
    mid_high: f32,
    mid_low: f32,
    speech_energy: f32,
    side_energy: f32,
    total_energy: f32,
    loudness_gain: f32,
    playback_gain: PlaybackGain,
    cross: [f32; 2],
    delay: [[f32; 2]; 256],
    delay_frames: usize,
    cursor: usize,
}

fn coefficient(rate: f64, frequency: f64) -> f32 {
    (-(-std::f64::consts::TAU * frequency / rate).exp_m1()) as f32
}

impl Content {
    pub fn new(rate: f64) -> Self {
        Self {
            rate,
            speech_high: coefficient(rate, 3400.0),
            speech_low: coefficient(rate, 300.0),
            cross_low: coefficient(rate, 1000.0),
            envelope_rate: coefficient(rate, 2.0),
            level_rate: coefficient(rate, 0.25),
            mid_high: 0.0,
            mid_low: 0.0,
            speech_energy: 0.0,
            side_energy: 0.0,
            total_energy: 0.0,
            loudness_gain: 1.0,
            playback_gain: PlaybackGain::new(rate),
            cross: [0.0; 2],
            delay: [[0.0; 2]; 256],
            delay_frames: ((rate * 0.00028).round() as usize).clamp(1, 256),
            cursor: 0,
        }
    }

    pub fn process(&mut self, left: f32, right: f32, controls: &Controls) -> [f32; 2] {
        let mut signal = [left, right];
        if controls.dialogue > 0.0 {
            // Estimate centered speech from speech-band vs. stereo difference energy.
            let mid = 0.5 * (left + right);
            let side = 0.5 * (left - right);
            self.mid_high += self.speech_high * (mid - self.mid_high);
            self.mid_low += self.speech_low * (mid - self.mid_low);
            let speech = self.mid_high - self.mid_low;
            self.speech_energy += self.envelope_rate * (speech * speech - self.speech_energy);
            self.side_energy += self.envelope_rate * (side * side - self.side_energy);
            let centered = self.speech_energy / (self.speech_energy + self.side_energy + 0.0001);
            for sample in &mut signal {
                *sample += speech * centered * controls.dialogue;
            }
        }
        if controls.leveling > 0.0 {
            // A gated, bounded RMS leveler aimed at the OEM's -20 dB target.
            let energy = 0.5 * (left * left + right * right);
            self.total_energy += self.level_rate * (energy - self.total_energy);
            let target = if self.total_energy > 0.00001 {
                (0.1 / self.total_energy.sqrt()).clamp(0.5, 1.5)
            } else {
                1.0
            };
            self.loudness_gain += self.level_rate * (target - self.loudness_gain);
            let gain = 1.0 + controls.leveling * (self.loudness_gain - 1.0);
            signal = signal.map(|sample| sample * gain);
        }
        signal = self
            .playback_gain
            .process(signal, [left, right], controls.calibration);
        if controls.spatial > 0.0 {
            // Delayed low-frequency crossfeed for stereo headphones.
            let [cross_left, cross_right] = self.delay[self.cursor];
            for (lowpassed, sample) in self.cross.iter_mut().zip(signal) {
                *lowpassed += self.cross_low * (sample - *lowpassed);
            }
            self.delay[self.cursor] = self.cross;
            self.cursor = (self.cursor + 1) % self.delay_frames;
            signal[0] = (signal[0] + controls.spatial * cross_right) / (1.0 + controls.spatial);
            signal[1] = (signal[1] + controls.spatial * cross_left) / (1.0 + controls.spatial);
        }
        signal
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disabled_controls_are_transparent() {
        let mut content = Content::new(48_000.0);
        assert_eq!(
            content.process(0.2, -0.5, &Controls::default()),
            [0.2, -0.5]
        );
    }

    #[test]
    fn speaker_dynamic_level_tracks_the_measurements_and_preserves_stereo() {
        let controls = Controls {
            calibration: PlaybackCalibration::Dynamic,
            ..Controls::default()
        };
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let mut content = Content::new(rate);
            for (level, expected) in [(-69.17, 6.14), (-51.11, 3.88), (-29.53, 1.05), (-10.0, 0.0)]
            {
                let left = 10.0_f32.powf(level * 0.05) * (8.0_f32 / 5.0).sqrt();
                let right = -0.5 * left;
                for _ in 0..rate as usize {
                    content.process(left, right, &controls);
                }
                let [out_left, out_right] = content.process(left, right, &controls);
                let gain_db = 20.0 * content.playback_gain.gain.log10();
                assert!((gain_db - expected).abs() < 0.05, "{rate} Hz: {gain_db} dB");
                assert_eq!(out_right, -0.5 * out_left);
            }
        }
    }

    #[test]
    fn speaker_dynamic_eq_matches_independent_equal_rms_probes() {
        // The ±0.19 tilt captures were held out of the coefficient fits.
        // Targets are the change at 13,875 Hz relative to 234 Hz.
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            for (tilt, expected) in [(-0.19, 0.97), (0.19, -0.97), (0.0, 0.0)] {
                let mut dynamic = PlaybackGain::new(rate);
                let powers = PROBE_FREQUENCIES.map(|hz| (f64::from(hz) / 1100.0).powf(tilt));
                let square_sum: f64 = powers.iter().map(|power| power * power).sum();
                let scale = 0.000_44 * (20.0 / square_sum).sqrt();
                let tones = [234, 13_875];
                let mut input = [[0.0_f64; 2]; 2];
                let mut output = [[0.0_f64; 2]; 2];
                for frame in 0..(rate as usize * 3) {
                    let t = frame as f64 / rate;
                    let sample = PROBE_FREQUENCIES
                        .iter()
                        .enumerate()
                        .map(|(i, &hz)| {
                            let phase = i as f64 * (i + 1) as f64 * 0.381_966;
                            powers[i] * (std::f64::consts::TAU * (t * f64::from(hz) + phase)).sin()
                        })
                        .sum::<f64>()
                        * scale;
                    let [left, right] = dynamic.process(
                        [sample as f32, -sample as f32],
                        [0.0; 2],
                        PlaybackCalibration::Dynamic,
                    );
                    assert_eq!(left, -right);
                    if frame >= rate as usize * 2 {
                        for (i, hz) in tones.into_iter().enumerate() {
                            let (sin, cos) = (std::f64::consts::TAU * t * f64::from(hz)).sin_cos();
                            input[i][0] += sample * sin;
                            input[i][1] += sample * cos;
                            output[i][0] += f64::from(left) * sin;
                            output[i][1] += f64::from(left) * cos;
                        }
                    }
                }
                let gain = std::array::from_fn::<_, 2, _>(|i| {
                    20.0 * (output[i][0].hypot(output[i][1]) / input[i][0].hypot(input[i][1]))
                        .log10()
                });
                assert!(
                    (gain[1] - gain[0] - expected).abs() < 0.3,
                    "{rate} Hz, {tilt}: {gain:?}"
                );
            }
        }
    }

    #[test]
    fn dialogue_lifts_centered_speech_band_and_leaves_side_signal_alone() {
        let mut center = Content::new(48_000.0);
        let mut side = Content::new(48_000.0);
        let control = Controls {
            dialogue: 0.5,
            ..Controls::default()
        };
        let mut input_energy = 0.0;
        let mut output_energy = 0.0;
        for sample in 0..24_000 {
            let input = 0.1 * (sample as f32 * std::f32::consts::TAU / 48.0).sin();
            let output = center.process(input, input, &control);
            assert_eq!(output[0], output[1]);
            assert_eq!(side.process(input, -input, &control), [input, -input]);
            input_energy += input * input;
            output_energy += output[0] * output[0];
        }
        assert!(output_energy > input_energy * 1.4);
    }

    #[test]
    fn crossfeed_arrives_after_the_configured_delay() {
        let mut content = Content::new(48_000.0);
        let controls = Controls {
            spatial: 0.2,
            ..Controls::default()
        };
        assert_eq!(content.process(1.0, 0.0, &controls)[1], 0.0);
        for _ in 1..content.delay_frames {
            assert_eq!(content.process(0.0, 0.0, &controls)[1], 0.0);
        }
        assert!(content.process(0.0, 0.0, &controls)[1] > 0.0);
    }
}
