use std::env;

fn main() {
    let Some(color) = env::args().nth(1) else {
        eprintln!("Usage: kbd_aura <HEX_COLOR>");
        std::process::exit(1);
    };

    if let Err(error) = apos::keyboard_backlight::apply(&color) {
        eprintln!("Failed to apply keyboard backlight color: {error}");
        std::process::exit(1);
    }
}
