//! Find the accent outline in a real compositor screenshot.

use std::env;
use std::ffi::OsStr;
use std::io::{self, ErrorKind};
use std::process::Command;

fn convert(image: &OsStr, args: &[&str]) -> io::Result<Vec<u8>> {
    let output = Command::new("magick").arg(image).args(args).output()?;
    if !output.status.success() {
        return Err(io::Error::other(
            String::from_utf8_lossy(&output.stderr).into_owned(),
        ));
    }
    Ok(output.stdout)
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let image = env::args_os()
        .nth(1)
        .ok_or_else(|| io::Error::new(ErrorKind::InvalidInput, "Expected a screenshot path"))?;
    let geometry = convert(&image, &["-format", "%w", "info:"])?;
    let width: usize = std::str::from_utf8(&geometry)?.parse()?;
    let row_size = width
        .checked_mul(3)
        .filter(|&size| size > 0)
        .ok_or_else(|| io::Error::new(ErrorKind::InvalidData, "Invalid screenshot width"))?;
    let pixels = convert(&image, &["-alpha", "off", "-depth", "8", "rgb:-"])?;

    let rows = pixels.chunks_exact(row_size);
    for (y, row) in rows.clone().enumerate() {
        let mut x = 0;
        for run in row.as_chunks::<3>().0.chunk_by(|a, b| a == b) {
            if run.len() >= 96
                && run[0] == [0xff, 0x00, 0xff]
                && let Some(middle) = rows.clone().nth(y + 12)
                && let Some(center_right) = middle.as_chunks::<3>().0[x..x + run.len()]
                    .iter()
                    .rposition(|pixel| *pixel == [0x00, 0x80, 0xff])
            {
                println!("{} {} {}", x + center_right, y + 12, run.len());
                return Ok(());
            }
            x += run.len();
        }
    }
    Err(io::Error::new(
        ErrorKind::NotFound,
        "Did not find the caret popup accent border",
    )
    .into())
}
