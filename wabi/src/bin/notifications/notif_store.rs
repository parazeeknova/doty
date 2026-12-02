use std::io::{self, BufRead};
use wabi::notif_store::{WriteRequest, commit_and_prune, default_state_dir, load_and_prune};
use wabi::print_json;

fn main() {
    let dir = default_state_dir();
    let cmd = std::env::args().nth(1).unwrap_or_else(|| "load".to_string());

    match cmd.as_str() {
        "load" | "prune" => match load_and_prune(&dir, true) {
            Ok(state) => print_json(&state),
            Err(err) => {
                eprintln!("notif_store {cmd}: {err}");
                std::process::exit(1);
            }
        },
        "write" => {
            let mut line = String::new();
            let stdin = io::stdin();
            let mut reader = stdin.lock();
            if let Err(err) = reader.read_line(&mut line) {
                eprintln!("notif_store write read: {err}");
                std::process::exit(1);
            }
            let req: WriteRequest = match serde_json::from_str(line.trim()) {
                Ok(parsed) => parsed,
                Err(err) => {
                    eprintln!("notif_store write json: {err}");
                    std::process::exit(1);
                }
            };
            match commit_and_prune(&dir, req) {
                Ok(state) => print_json(&state),
                Err(err) => {
                    eprintln!("notif_store write commit: {err}");
                    std::process::exit(1);
                }
            }
        }
        other => {
            eprintln!("Usage: notif_store [load|prune|write] (got '{other}')");
            std::process::exit(2);
        }
    }
}
