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

    for (y, row) in pixels.chunks_exact(row_size).enumerate() {
        let mut matches = row
            .as_chunks::<3>()
            .0
            .iter()
            .enumerate()
            .filter_map(|(x, pixel)| (*pixel == [0xff, 0x00, 0xff]).then_some(x));
        if let Some(left) = matches.next()
            && let (count, Some(right)) = matches.fold((1, None), |(n, _), x| (n + 1, Some(x)))
            && count >= 210
            && right - left == 215
        {
            println!("{} {}", (left + right) / 2, y + 12);
            return Ok(());
        }
    }
    Err(io::Error::new(
        ErrorKind::NotFound,
        "Did not find the caret popup accent border",
    )
    .into())
}
