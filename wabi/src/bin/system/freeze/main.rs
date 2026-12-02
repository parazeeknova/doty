mod report;
mod sample;

use std::io::{self, Write};
use std::process::ExitCode;

const USAGE: &str = "Usage: doty-freeze-sample [sample | report [current | previous]]";

fn write_sample() -> io::Result<()> {
    let mut output = io::stdout().lock();
    serde_json::to_writer(&mut output, &sample::collect())?;
    writeln!(output)?;
    output.flush()
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let args: Vec<_> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        [] | ["sample"] => match write_sample() {
            Ok(()) => ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("doty-freeze-sample: {error}");
                ExitCode::FAILURE
            }
        },
        ["report"] | ["report", "previous"] => report::print("-1"),
        ["report", "current"] => report::print("0"),
        ["--help" | "-h"] => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        _ => {
            eprintln!("{USAGE}");
            ExitCode::from(2)
        }
    }
}
