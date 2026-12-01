use std::env;
use std::hash::{BuildHasher, RandomState};
use std::io::{self, IsTerminal};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, ExitCode};

const SPRITES: Option<&str> = option_env!("POKEFETCH_SPRITES");
const FASTFETCH: &str = match option_env!("POKEFETCH_FASTFETCH") {
    Some(path) => path,
    None => "fastfetch",
};

fn add_pokemon(command: &mut Command, directory: &Path) {
    let Ok(ids) = std::fs::read_to_string(directory.join("ids")) else {
        return;
    };
    let ids: Vec<_> = ids.lines().collect();
    if ids.is_empty() {
        return;
    }
    let pinned = env::var("POKE_FIJO").ok();
    let id = pinned
        .as_deref()
        .filter(|id| ids.contains(id))
        .unwrap_or_else(|| ids[RandomState::new().hash_one(()) as usize % ids.len()]);
    let term = env::var("TERM").unwrap_or_default();
    let in_multiplexer = env::var_os("TMUX").is_some() || env::var_os("STY").is_some();
    let animated = term == "xterm-kitty" && !in_multiplexer;

    if animated {
        command
            .arg("--kitty")
            .arg(directory.join(format!("{id}.gif")))
            .args([
                "--logo-height",
                "13",
                "--logo-preserve-aspect-ratio",
                "true",
                "--logo-animation-frame",
                "0",
                "--logo-position",
                "auto",
            ]);
    } else {
        command
            .arg("--file-raw")
            .arg(directory.join(format!("{id}.txt")));
    }
    command.args(["--logo-padding-top", "1", "--logo-padding-right", "3"]);
}

fn main() -> ExitCode {
    let mut command = Command::new(FASTFETCH);
    let args: Vec<_> = env::args_os().skip(1).collect();
    if args.is_empty()
        && io::stdout().is_terminal()
        && env::var_os("NO_COLOR").is_none()
        && env::var_os("TERM").is_some_and(|term| term != "dumb")
        && let Some(sprites) = SPRITES
    {
        add_pokemon(&mut command, Path::new(sprites));
    }
    let error = command.args(args).exec();
    eprintln!("fastfetch: {error}");
    ExitCode::FAILURE
}
