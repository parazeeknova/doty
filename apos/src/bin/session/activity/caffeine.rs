use std::fs::{self, OpenOptions};
use std::io;
use std::path::Path;
use std::process::Command;

const SERVICE: &str = "apos-caffeine.service";

fn set_enabled(enable: bool) -> io::Result<()> {
    let operation = if enable { "start" } else { "stop" };
    let output = Command::new("systemctl")
        .args(["--user", operation, SERVICE])
        .output()?;
    if !output.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).trim(),
        ));
    }
    Ok(())
}

fn write_flag(path: &Path, enable: bool) -> io::Result<()> {
    if enable {
        fs::write(path, "")
    } else {
        fs::remove_file(path)
    }
}

fn toggle() -> io::Result<()> {
    let cache = apos::home_dir().join(".cache");
    fs::create_dir_all(&cache)?;
    let lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(cache.join("apos-caffeine.lock"))?;
    lock.lock()?;
    let flag = cache.join("caffeine-active");
    if std::env::args().nth(1).as_deref() == Some("restore") {
        return if flag.exists() {
            set_enabled(true)
        } else {
            Ok(())
        };
    }
    let enable = !flag.exists();
    write_flag(&flag, enable)?;
    if let Err(error) = set_enabled(enable) {
        write_flag(&flag, !enable)?;
        return Err(error);
    }
    let (message, kind) = if enable {
        ("caffeine on", "good")
    } else {
        ("caffeine off", "info")
    };
    let _ = Command::new(apos::quickshell_dir().join("osd/bin/osdctl"))
        .args(["show", message, kind, "1200"])
        .status();
    Ok(())
}

fn main() {
    if let Err(error) = toggle() {
        eprintln!("{error}");
        let _ = Command::new("notify-send")
            .args(["Caffeine", &error.to_string()])
            .status();
        std::process::exit(1);
    }
}
