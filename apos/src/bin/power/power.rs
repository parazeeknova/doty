use std::env;
use std::fs;
use std::io;
use std::path::Path;
use std::process::Command;

fn run(program: &str, args: &[&str]) -> io::Result<()> {
    let output = Command::new(program).args(args).output()?;
    if output.status.success() {
        return Ok(());
    }
    let detail = String::from_utf8_lossy(&output.stderr);
    Err(io::Error::other(if detail.trim().is_empty() {
        format!("{program} failed ({})", output.status)
    } else {
        detail.trim().to_string()
    }))
}

fn encrypted_resume_ready() -> bool {
    let Some(resume) = apos::read_trimmed(Path::new("/proc/cmdline"))
        .and_then(|cmdline| {
            cmdline
                .split_whitespace()
                .find_map(|arg| arg.strip_prefix("resume=").map(str::to_owned))
        })
        .and_then(|device| fs::canonicalize(device).ok())
    else {
        return false;
    };
    let Some(name) = resume.file_name() else {
        return false;
    };
    let uuid = Path::new("/sys/class/block").join(name).join("dm/uuid");
    if !apos::read_trimmed(&uuid).is_some_and(|uuid| uuid.starts_with("CRYPT-LUKS")) {
        return false;
    }
    let Ok(swaps) = fs::read_to_string("/proc/swaps") else {
        return false;
    };
    swaps.lines().skip(1).any(|line| {
        line.split_whitespace()
            .next()
            .and_then(|name| fs::canonicalize(name).ok())
            .is_some_and(|device| device == resume)
    })
}

fn can_hibernate() -> bool {
    encrypted_resume_ready()
        && Command::new("busctl")
            .args([
                "--system",
                "call",
                "org.freedesktop.login1",
                "/org/freedesktop/login1",
                "org.freedesktop.login1.Manager",
                "CanHibernate",
            ])
            .output()
            .is_ok_and(|result| {
                result.status.success()
                    && matches!(
                        String::from_utf8_lossy(&result.stdout).trim(),
                        "s \"yes\"" | "s \"challenge\""
                    )
            })
}

fn perform(action: &str) -> io::Result<()> {
    match action {
        "lock" => {
            if !apos::power_lid::lock_session() {
                return Err(io::Error::other("Could not request a session lock"));
            }
            Ok(())
        }
        "lid-changed" => apos::power_lid::wake().or(Ok(())),
        "sleep" => run("systemctl", &["suspend"]),
        "hibernate" => {
            if !can_hibernate() {
                return Err(io::Error::other(
                    "Encrypted hibernation is unavailable in the running NixOS generation",
                ));
            }
            run("systemctl", &["hibernate"])
        }
        "reboot" | "poweroff" => run("systemctl", &[action]),
        "logout" => {
            if Command::new("uwsm")
                .args(["check", "is-active"])
                .status()
                .is_ok_and(|status| status.success())
            {
                run("uwsm", &["stop"])
            } else {
                run("hyprctl", &["dispatch", "hl.dsp.exit()"])
            }
        }
        _ => Err(io::Error::other(
            "Usage: apos_power <lock|sleep|hibernate|reboot|poweroff|logout>",
        )),
    }
}

fn main() {
    let action = env::args().nth(1).unwrap_or_default();
    if action == "can-hibernate" {
        println!("{}", can_hibernate());
    } else if let Err(error) = perform(&action) {
        eprintln!("{error}");
        let _ = Command::new("notify-send")
            .args(["Power action failed", &error.to_string()])
            .status();
        std::process::exit(1);
    }
}
