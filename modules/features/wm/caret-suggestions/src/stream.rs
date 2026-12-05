use std::io::{self, BufRead, Write};

use anyhow::Result;
use serde::Deserialize;

use crate::predictor::{PersonalWords, Predictor, Request, Surrounding};

#[derive(Deserialize)]
struct Input {
    text: String,
    cursor: usize,
}

pub fn run() -> Result<()> {
    let predictor = Predictor::new();
    let personal = PersonalWords::default();
    let mut output = io::stdout().lock();
    for line in io::stdin().lock().lines() {
        let line = line?;
        let slots = serde_json::from_str::<Input>(&line)
            .ok()
            .and_then(|input| {
                let snapshot = Surrounding {
                    text: input.text,
                    cursor: input.cursor,
                    anchor: input.cursor,
                };
                Request::new(&snapshot).map(|request| predictor.predict(&request, &personal))
            })
            .unwrap_or_default();
        serde_json::to_writer(&mut output, &slots)?;
        writeln!(output)?;
        output.flush()?;
    }
    Ok(())
}
