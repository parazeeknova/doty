#[cfg(feature = "book-tutor")]
pub mod book_tutor;
#[cfg(any(feature = "book-tutor", feature = "wallpaper-stash"))]
pub mod gpu;
mod power;
mod storage;
mod system;
pub mod wallpaper;

pub use power::{battery, battery_alerts, battery_charge, battery_history, power_lid};
pub use storage::{media_db, notif_store, settings, state_file};
pub use system::{command, external, file_search, keyboard_backlight, paths};

pub use battery::{BatterySnapshot, battery_snapshot, find_battery_dir};
pub use command::{run_cmd, run_cmd_with_stderr};
pub use external::{
    active_wifi_device, brightnessctl_percent, cidr_to_netmask, find_kbd_backlight_device,
    parse_percent, split_nmcli_t_line, wpctl_get_volume,
};
pub use paths::{cache_dir, dotfiles_dir, home_dir, presets_dir, quickshell_dir, state_dir};
pub use settings::{load_json_with_default, save_json_atomic};
pub use state_file::{atomic_write_json, print_json, read_json, read_trimmed};

pub fn round_to(value: f64, places: f64) -> f64 {
    (value * places).round() / places
}

const VOLUME_CURVE_EXP: f64 = 1.6;
const PW_CUBIC_EXP: f64 = 3.0;

// Map a Windows-style 0..100 perceptual percentage to PipeWire's internal
// cubic percentage so 5%..25% stays audible instead of collapsing to -36..-78 dB.
pub fn ui_vol_to_pw(ui_pct: i64) -> i64 {
    if ui_pct <= 0 {
        return 0;
    }
    if ui_pct > 100 {
        return ui_pct;
    }
    let ratio = ui_pct as f64 / 100.0;
    (ratio.powf(VOLUME_CURVE_EXP / PW_CUBIC_EXP) * 100.0).round() as i64
}

pub fn pw_vol_to_ui(pw_pct: i64) -> i64 {
    if pw_pct <= 0 {
        return 0;
    }
    if pw_pct > 100 {
        return pw_pct;
    }
    let ratio = pw_pct as f64 / 100.0;
    (ratio.powf(PW_CUBIC_EXP / VOLUME_CURVE_EXP) * 100.0).round() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn volume_curve_maps_low_percentages_cleanly() {
        assert_eq!(ui_vol_to_pw(0), 0);
        assert_eq!(ui_vol_to_pw(100), 100);
        assert_eq!(ui_vol_to_pw(25), 48);
        assert_eq!(pw_vol_to_ui(48), 25);
        assert_eq!(ui_vol_to_pw(10), 29);
        assert_eq!(pw_vol_to_ui(29), 10);
    }
}
