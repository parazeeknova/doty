use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant};

fn jack_route(driver: &Path) -> &'static str {
    let Some(entries) = fs::read_dir(driver).ok() else {
        return "unknown";
    };
    for device in entries.flatten() {
        let Ok(route) = fs::read_to_string(device.path().join("jack_route")) else {
            continue;
        };
        match route.trim() {
            "aux" => return "aux",
            "speaker" => return "speaker",
            _ => {}
        }
    }
    "unknown"
}

fn main() {
    let driver = env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/sys/bus/hid/drivers/doty-cmedia-jack"));
    let mut published = None;
    let mut refresh = Instant::now();
    loop {
        let route = jack_route(&driver);
        if (published != Some(route) || Instant::now() >= refresh)
            && Command::new("pw-metadata")
                .args(["-n", "doty-audio", "0", "jack-route", route, "Spa:String"])
                .output()
                .is_ok_and(|result| result.status.success() && !result.stdout.is_empty())
        {
            published = Some(route);
            refresh = Instant::now() + Duration::from_secs(10);
        }
        thread::sleep(Duration::from_millis(250));
    }
}
