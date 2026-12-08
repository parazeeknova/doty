use std::io;
use std::process::Command;

pub fn hex_to_rgb(hex: &str) -> Option<(u8, u8, u8)> {
    let hex = hex.strip_prefix('#').unwrap_or(hex);
    if hex.len() != 6 || !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return None;
    }
    Some((
        u8::from_str_radix(&hex[..2], 16).ok()?,
        u8::from_str_radix(&hex[2..4], 16).ok()?,
        u8::from_str_radix(&hex[4..], 16).ok()?,
    ))
}

fn tune_color(r: u8, g: u8, b: u8) -> String {
    let low = r.min(g).min(b);
    let range = r.max(g).max(b) - low;
    if range <= 5 {
        // Grayscale and near-neutral colors get a dim neutral light.
        return "181818".to_string();
    }

    // Remove most of the common white component, then scale the remaining
    // channels together so the wallpaper's hue stays intact on the LEDs.
    let channel = |value: u8| 12 + (u16::from(value - low) * 136 / u16::from(range));
    format!("{:02X}{:02X}{:02X}", channel(r), channel(g), channel(b))
}

pub fn apply(hex: &str) -> io::Result<()> {
    let (r, g, b) = hex_to_rgb(hex).ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            "expected a six-digit RGB color",
        )
    })?;
    let color = tune_color(r, g, b);
    let status = Command::new("asusctl")
        .args(["aura", "effect", "static", "--colour", &color])
        .status()?;
    if !status.success() {
        return Err(io::Error::other(format!("asusctl exited with {status}")));
    }
    println!(
        "Set keyboard backlight to #{color} from #{:02X}{:02X}{:02X}",
        r, g, b
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pastel_and_dark_colors_keep_their_hue_without_the_white_component() {
        assert_eq!(tune_color(245, 219, 228), "940C3B");
        assert_eq!(tune_color(18, 40, 62), "0C5094");
    }

    #[test]
    fn near_neutral_colors_stay_dim_and_invalid_hex_is_rejected() {
        assert_eq!(tune_color(249, 250, 253), "181818");
        assert_eq!(hex_to_rgb("#845c27"), Some((132, 92, 39)));
        assert_eq!(hex_to_rgb("aé123"), None);
        assert_eq!(hex_to_rgb("+11234"), None);
    }
}
