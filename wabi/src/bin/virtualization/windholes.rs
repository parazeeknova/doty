use std::{
    env, io,
    process::{Command, ExitCode},
};

const MOUNT: &str = "home-parazeeknova-windholes.mount";
const AUTOMOUNT: &str = "home-parazeeknova-windholes.automount";

fn run() -> io::Result<bool> {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [] => Ok(Command::new("systemctl")
            .args([
                "--no-pager",
                "show",
                "--property=Id,ActiveState,SubState,Result",
                AUTOMOUNT,
                MOUNT,
            ])
            .status()?
            .success()),
        [action] if action == "retry" => {
            let mounted = Command::new("sudo")
                .args(["systemctl", "start", MOUNT])
                .status()?
                .success();
            if !mounted {
                eprintln!("Mount failed. Run: sudo journalctl -b -u {MOUNT}");
                eprintln!("For a hibernated or dirty volume, boot Windows, run chkdsk C: /f if needed, and perform a full shutdown before retrying.");
            }
            Ok(mounted)
        }
        _ => {
            eprintln!("Usage: windholes [retry]");
            Ok(false)
        }
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::FAILURE,
        Err(error) => {
            eprintln!("windholes: {error}");
            ExitCode::FAILURE
        }
    }
}
