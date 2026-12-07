use std::env;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

const SYSFS_DRIVER: &str = "/sys/bus/hid/drivers/apos-cmedia-jack";
const HIDRAW_PATH: &str = "/dev/cmedia-jack-hidraw";

fn parse_sysfs_route(raw: &str) -> Option<&'static str> {
    match raw.trim() {
        "aux" => Some("aux"),
        "speaker" => Some("speaker"),
        _ => None,
    }
}

fn parse_hid_report(buf: &[u8]) -> Option<&'static str> {
    if buf.len() >= 3 && buf[0] == 0xf0 && buf[1] == 0x00 {
        // Insertion first reports 1, then 3 after impedance sense settles.
        return match buf[2] {
            0 => Some("speaker"),
            1 | 3 => Some("aux"),
            _ => None,
        };
    }
    None
}

fn sysfs_route(driver: &Path) -> Option<&'static str> {
    let entries = fs::read_dir(driver).ok()?;
    for device in entries.flatten() {
        let Ok(route) = fs::read_to_string(device.path().join("jack_route")) else {
            continue;
        };
        if let Some(parsed) = parse_sysfs_route(&route) {
            return Some(parsed);
        }
    }
    None
}

fn spawn_hidraw_reader(tx: mpsc::Sender<&'static str>, hidraw_path: PathBuf) {
    thread::spawn(move || {
        let mut buf = [0u8; 64];
        loop {
            let Ok(mut file) = File::open(&hidraw_path) else {
                thread::sleep(Duration::from_millis(500));
                continue;
            };
            loop {
                match file.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        if let Some(route) = parse_hid_report(&buf[..n]) {
                            let _ = tx.send(route);
                        }
                    }
                }
            }
            thread::sleep(Duration::from_millis(500));
        }
    });
}

fn publish_route(route: &str) -> bool {
    Command::new("pw-metadata")
        .args(["-n", "apos-audio", "0", "jack-route", route, "Spa:String"])
        .output()
        .is_ok_and(|result| result.status.success() && !result.stdout.is_empty())
}

fn main() {
    let driver = env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(SYSFS_DRIVER));
    let hidraw = env::args_os()
        .nth(2)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(HIDRAW_PATH));

    let (tx, rx) = mpsc::channel();
    spawn_hidraw_reader(tx, hidraw);

    let mut hid_route: Option<&'static str> = None;
    let mut published: Option<&'static str> = None;
    let mut refresh = Instant::now();

    loop {
        while let Ok(next) = rx.try_recv() {
            hid_route = Some(next);
        }

        let route = sysfs_route(&driver).or(hid_route).unwrap_or("unknown");
        if (published != Some(route) || Instant::now() >= refresh) && publish_route(route) {
            published = Some(route);
            refresh = Instant::now() + Duration::from_secs(10);
        }

        match rx.recv_timeout(Duration::from_millis(250)) {
            Ok(next) => hid_route = Some(next),
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => thread::sleep(Duration::from_millis(250)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cmedia_f0_reports() {
        assert_eq!(parse_hid_report(&[0xf0, 0x00, 0x00, 0x00]), Some("speaker"));
        assert_eq!(parse_hid_report(&[0xf0, 0x00, 0x01, 0x00]), Some("aux"));
        assert_eq!(parse_hid_report(&[0xf0, 0x00, 0x03, 0x00]), Some("aux"));
        assert_eq!(parse_hid_report(&[0xf0, 0x01, 0x01, 0x00]), None);
        assert_eq!(parse_hid_report(&[0x02, 0x00, 0x01]), None);
        assert_eq!(parse_hid_report(&[0xf0, 0x00]), None);
    }

    #[test]
    fn parses_sysfs_values() {
        assert_eq!(parse_sysfs_route("aux\n"), Some("aux"));
        assert_eq!(parse_sysfs_route("speaker\n"), Some("speaker"));
        assert_eq!(parse_sysfs_route("unknown\n"), None);
    }
}
