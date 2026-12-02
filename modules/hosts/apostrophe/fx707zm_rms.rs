//! Stereo RMS limiter for the CM6549 playback endpoint.

use std::ffi::{c_char, c_void};
use std::ptr;

mod fx707zm_content;
use fx707zm_content::{Content, Controls, PlaybackCalibration};

// CMEffectAPO_6549.dll's CVrmsLimiterLib scales the Windows Level and
// PreGain values by 1/100. The live FX707ZM endpoint uses 64 and 100.
const THRESHOLD: f32 = 0.64;
const RELEASE_WINDOWS: u32 = 40; // 4000 ms / 100 ms

struct Limiter {
    window: u32,
    frames: u32,
    energy: [f64; 2],
    gain: f32,
    target: f32,
    release_step: f32,
}

impl Limiter {
    fn new(rate: f64) -> Self {
        Self {
            window: ((rate / 10.0) as u32).max(1),
            frames: 0,
            energy: [0.0; 2],
            gain: 1.0,
            target: 1.0,
            release_step: 0.0,
        }
    }

    fn process(&mut self, left: f32, right: f32) -> [f32; 2] {
        let input = [left, right];
        for (energy, sample) in self.energy.iter_mut().zip(input) {
            *energy += f64::from(sample).powi(2);
        }
        // Apply the previous window's gain ramp while measuring this one.
        self.frames += 1;
        let fraction = self.frames as f32 / self.window as f32;
        let gain = self.gain + (self.target - self.gain) * fraction;
        if self.frames == self.window {
            let rms = (self.energy[0].max(self.energy[1]) / f64::from(self.window)).sqrt() as f32;
            let wanted = THRESHOLD / rms.max(THRESHOLD);
            self.gain = self.target;
            if wanted <= self.gain {
                self.target = wanted;
                self.release_step = 0.0;
            } else {
                if self.release_step == 0.0 {
                    self.release_step = (1.0 - self.gain) / RELEASE_WINDOWS as f32;
                }
                self.target = (self.gain + self.release_step).min(wanted);
                if self.target == wanted {
                    self.release_step = 0.0;
                }
            }
            self.energy = [0.0; 2];
            self.frames = 0;
        }
        input.map(|sample| sample * gain)
    }
}

enum Effect {
    Limiter(Limiter),
    Content(Box<Content>),
}

struct Instance {
    ports: [*mut f32; 8],
    effect: Effect,
}

// LV2 core ABI. The host connects planar f32 buffers for the current block.
#[repr(C)]
pub struct Descriptor {
    uri: *const c_char,
    instantiate:
        extern "C" fn(*const Self, f64, *const c_char, *const *const c_void) -> *mut Instance,
    connect_port: unsafe extern "C" fn(*mut Instance, u32, *mut c_void),
    activate: unsafe extern "C" fn(*mut Instance),
    run: unsafe extern "C" fn(*mut Instance, u32),
    deactivate: Option<unsafe extern "C" fn(*mut Instance)>,
    cleanup: unsafe extern "C" fn(*mut Instance),
    extension_data: Option<extern "C" fn(*const c_char) -> *const c_void>,
}

// The descriptor is immutable and its URI points at a static C string.
unsafe impl Sync for Descriptor {}

extern "C" fn instantiate(
    descriptor: *const Descriptor,
    rate: f64,
    _: *const c_char,
    _: *const *const c_void,
) -> *mut Instance {
    let effect = if ptr::eq(descriptor, &CONTENT_DESCRIPTOR) {
        Effect::Content(Box::new(Content::new(rate)))
    } else {
        Effect::Limiter(Limiter::new(rate))
    };
    Box::into_raw(Box::new(Instance {
        ports: [ptr::null_mut(); 8],
        effect,
    }))
}

unsafe extern "C" fn connect_port(instance: *mut Instance, port: u32, data: *mut c_void) {
    if let Some(slot) = unsafe { &mut *instance }.ports.get_mut(port as usize) {
        *slot = data.cast();
    }
}

unsafe extern "C" fn activate(instance: *mut Instance) {
    match &mut unsafe { &mut *instance }.effect {
        Effect::Limiter(limiter) => {
            *limiter = Limiter {
                frames: 0,
                energy: [0.0; 2],
                gain: 1.0,
                target: 1.0,
                release_step: 0.0,
                ..*limiter
            }
        }
        Effect::Content(content) => **content = Content::new(content.rate),
    }
}

unsafe extern "C" fn run(instance: *mut Instance, frames: u32) {
    let instance = unsafe { &mut *instance };
    let [
        left,
        right,
        out_left,
        out_right,
        dialogue,
        leveling,
        spatial,
        dynamic_level,
    ] = instance.ports;
    if [left, right, out_left, out_right]
        .iter()
        .any(|port| port.is_null())
    {
        return;
    }
    let control = |port: *mut f32, max| {
        if port.is_null() {
            0.0
        } else {
            unsafe { (*port).clamp(0.0, max) }
        }
    };
    let controls = Controls {
        dialogue: control(dialogue, 0.6),
        leveling: control(leveling, 1.0),
        spatial: control(spatial, 0.3),
        calibration: match control(dynamic_level, 4.0).round() as u8 {
            1 => PlaybackCalibration::Dynamic,
            2 => PlaybackCalibration::Movies,
            3 => PlaybackCalibration::Gaming,
            4 => PlaybackCalibration::AuxDynamic,
            _ => PlaybackCalibration::Uncalibrated,
        },
    };
    for frame in 0..frames as usize {
        // Read both inputs before writing so in-place processing works.
        unsafe {
            let (left, right) = (*left.add(frame), *right.add(frame));
            let [l, r] = match &mut instance.effect {
                Effect::Limiter(limiter) => limiter.process(left, right),
                Effect::Content(content) => content.process(left, right, &controls),
            };
            *out_left.add(frame) = l;
            *out_right.add(frame) = r;
        }
    }
}

unsafe extern "C" fn cleanup(instance: *mut Instance) {
    drop(unsafe { Box::from_raw(instance) });
}

const RMS_DESCRIPTOR: Descriptor = Descriptor {
    uri: c"urn:doty:fx707zm:rms".as_ptr(),
    instantiate,
    connect_port,
    activate,
    run,
    deactivate: None,
    cleanup,
    extension_data: None,
};
static CONTENT_DESCRIPTOR: Descriptor = Descriptor {
    uri: c"urn:doty:fx707zm:content".as_ptr(),
    ..RMS_DESCRIPTOR
};
static LIMITER_DESCRIPTOR: Descriptor = RMS_DESCRIPTOR;

#[unsafe(no_mangle)]
pub extern "C" fn lv2_descriptor(index: u32) -> *const Descriptor {
    match index {
        0 => &LIMITER_DESCRIPTOR,
        1 => &CONTENT_DESCRIPTOR,
        _ => ptr::null(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loud_channel_limits_both_channels_and_gain_recovers() {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let mut limiter = Limiter::new(rate);
            for _ in 0..2 * limiter.window {
                limiter.process(1.0, 0.25);
            }
            let [left, right] = limiter.process(1.0, 0.25);
            assert!((left - THRESHOLD).abs() < 0.00001);
            assert!((right - THRESHOLD * 0.25).abs() < 0.00001);
            for _ in 0..(RELEASE_WINDOWS + 1) * limiter.window {
                limiter.process(0.05, 0.05);
            }
            assert!((limiter.process(0.05, 0.05)[0] - 0.05).abs() < 0.00001);
        }
    }
}
