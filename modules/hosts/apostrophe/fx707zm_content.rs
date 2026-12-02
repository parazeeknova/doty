//! Stereo content processing driven by the OEM profile switches.

#[derive(Default)]
pub struct Controls {
    pub dialogue: f32,
    pub leveling: f32,
    pub spatial: f32,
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
