//! Stereo content processing driven by the OEM profile switches.

#[derive(Default)]
pub struct Controls {
    pub dialogue: f32,
    pub leveling: f32,
    pub spatial: f32,
    pub speaker_dynamic_level: bool,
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

struct SpeakerDynamicLevel {
    energy: f32,
    block_energy: f32,
    attack: f32,
    release: f32,
    gain: f32,
    gain_rate: f32,
    target: f32,
    frames: u32,
    update_interval: u32,
}

impl SpeakerDynamicLevel {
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
        }
    }

    fn process(&mut self, energy: f32) -> f32 {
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
            let next = SPEAKER_DYNAMIC_CURVE.partition_point(|&(level, _)| level < db);
            let gain_db = if next == 0 {
                SPEAKER_DYNAMIC_CURVE[0].1
            } else if next == SPEAKER_DYNAMIC_CURVE.len() {
                0.0
            } else {
                let (low, low_gain) = SPEAKER_DYNAMIC_CURVE[next - 1];
                let (high, high_gain) = SPEAKER_DYNAMIC_CURVE[next];
                low_gain + (high_gain - low_gain) * (db - low) / (high - low)
            };
            self.target = 10.0_f32.powf(gain_db * 0.05);
            self.block_energy = 0.0;
            self.frames = 0;
        }
        self.gain += self.gain_rate * (self.target - self.gain);
        self.gain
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
    speaker_dynamic: SpeakerDynamicLevel,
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
            speaker_dynamic: SpeakerDynamicLevel::new(rate),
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
        if controls.speaker_dynamic_level {
            let gain = self
                .speaker_dynamic
                .process(0.5 * (left * left + right * right));
            signal = signal.map(|sample| sample * gain);
        }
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
            speaker_dynamic_level: true,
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
                let gain_db = 20.0 * (out_left / left).log10();
                assert!((gain_db - expected).abs() < 0.05, "{rate} Hz: {gain_db} dB");
                assert_eq!(out_right, -0.5 * out_left);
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
