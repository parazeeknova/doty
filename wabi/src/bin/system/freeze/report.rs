use std::io::{self, Write};
use std::process::{Command, ExitCode};

fn journal_section(title: &str, boot: &str, lines: &str, args: &[&str]) -> bool {
    println!("\n== {title} ==");
    if let Err(error) = io::stdout().flush() {
        eprintln!("doty-freeze-sample: {error}");
        return false;
    }
    match Command::new("journalctl")
        .args([
            "--no-pager",
            "--output=short-monotonic",
            "--lines",
            lines,
            "--boot",
            boot,
        ])
        .args(args)
        .status()
    {
        Ok(status) if status.success() => true,
        Ok(status) => {
            eprintln!("journalctl failed for {title} ({status})");
            false
        }
        Err(error) => {
            eprintln!("Could not run journalctl for {title}: {error}");
            false
        }
    }
}

pub fn print(boot: &str) -> ExitCode {
    println!("Freeze diagnostics for boot {boot} (timestamps relative to boot)");
    let mut ok = journal_section(
        "Resource samples",
        boot,
        "120",
        &["_SYSTEMD_UNIT=doty-freeze-sample.service"],
    );
    ok &= journal_section(
        "Kernel warnings and errors",
        boot,
        "100",
        &["--dmesg", "--priority=warning"],
    );
    ok &= journal_section(
        "Application crashes and OOM kills",
        boot,
        "50",
        &[
            "MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1",
            "MESSAGE_ID=d989611b15e44c9dbf31e3c81256e4ed",
            "MESSAGE_ID=fe6faa94e7774663a0da52717891d8ef",
        ],
    );
    ok &= journal_section(
        "Sleep and hibernate events",
        boot,
        "40",
        &[
            "--unit=doty-battery-sleep.service",
            "--unit=systemd-suspend.service",
            "--unit=systemd-hibernate.service",
            "--unit=systemd-suspend-then-hibernate.service",
        ],
    );
    ok &= journal_section(
        "Persistent kernel records recovered on the current boot",
        "0",
        "40",
        &["--unit=systemd-pstore.service"],
    );
    ExitCode::from(u8::from(!ok))
}
