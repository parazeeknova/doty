use std::env;
use std::fs::File;
use std::io::{self, BufRead, BufReader, BufWriter, Write};

const CELL_WIDTH: usize = 12;
const CELL_HEIGHT: usize = 24;
const FRAME_COUNT: usize = 56;

// Terminal-cell rectangles in eighths, measured from the top left.
fn glyph(symbol: char) -> (usize, usize, usize, usize) {
    match symbol {
        '█' => (0, 0, 8, 8),
        '▀' => (0, 0, 8, 4),
        '▄' => (0, 4, 8, 8),
        '▌' => (0, 0, 4, 8),
        '▍' => (0, 0, 3, 8),
        '▎' => (0, 0, 2, 8),
        '▏' => (0, 0, 1, 8),
        '▂' => (0, 6, 8, 8),
        '▁' | '_' => (0, 7, 8, 8),
        _ => panic!("Unexpected ttfx glyph {symbol:?}"),
    }
}

fn read_frames(mut input: impl BufRead) -> io::Result<Vec<String>> {
    let mut frames = Vec::new();
    let mut header = String::new();
    while input.read_line(&mut header)? != 0 {
        let length = header
            .trim_end()
            .parse()
            .expect("Invalid ttfx frame length");
        let mut data = vec![0; length];
        input.read_exact(&mut data)?;
        let mut separator = [0];
        input.read_exact(&mut separator)?;
        assert_eq!(separator, [b'\n'], "Invalid ttfx frame separator");
        frames.push(String::from_utf8(data).expect("Invalid ttfx frame text"));
        header.clear();
    }
    Ok(frames)
}

fn render(frame: &str, foreground: [u8; 4], width: usize, height: usize) -> Vec<u8> {
    let mut pixels = vec![0; width * height * 4];
    for (row, line) in frame.split('\n').enumerate() {
        let mut color = foreground;
        let mut column = 0;
        let mut text = line;
        while !text.is_empty() {
            if let Some(sgr) = text.strip_prefix("\x1b[") {
                let (params, rest) = sgr.split_once('m').expect("Invalid ttfx SGR sequence");
                color = if params == "0" {
                    foreground
                } else {
                    let mut rgb = params
                        .strip_prefix("38;2;")
                        .expect("Expected a ttfx truecolor foreground")
                        .split(';')
                        .map(|value| value.parse::<u8>().expect("Invalid ttfx color"));
                    [
                        rgb.next().unwrap(),
                        rgb.next().unwrap(),
                        rgb.next().unwrap(),
                        255,
                    ]
                };
                text = rest;
                continue;
            }

            let symbol = text.chars().next().unwrap();
            text = &text[symbol.len_utf8()..];
            if symbol != ' ' {
                let (left, top, right, bottom) = glyph(symbol);
                let x = column * CELL_WIDTH;
                let y = row * CELL_HEIGHT;
                for pixel_y in y + top * CELL_HEIGHT / 8..y + bottom * CELL_HEIGHT / 8 {
                    for pixel_x in x + left * CELL_WIDTH / 8..x + right * CELL_WIDTH / 8 {
                        let offset = (pixel_y * width + pixel_x) * 4;
                        pixels[offset..offset + 4].copy_from_slice(&color);
                    }
                }
            }
            column += 1;
        }
    }
    pixels
}

fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    let columns = args
        .next()
        .expect("Expected columns")
        .parse::<usize>()
        .unwrap();
    let rows = args
        .next()
        .expect("Expected rows")
        .parse::<usize>()
        .unwrap();
    let hex = args.next().expect("Expected foreground color");
    let [red, green, blue] = [0, 2, 4].map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap());
    let foreground = [red, green, blue, 255];
    let width = columns * CELL_WIDTH;
    let height = rows * CELL_HEIGHT;

    let frames = read_frames(BufReader::new(io::stdin().lock()))?;
    assert!(frames.len() >= 2, "ttfx did not produce an animation");
    let count = frames.len().min(FRAME_COUNT);
    for index in 0..count {
        let frame = &frames[index * (frames.len() - 1) / (count - 1)];
        let mut file = BufWriter::new(File::create(format!("beams-{index}.pam"))?);
        write!(
            file,
            "P7\nWIDTH {width}\nHEIGHT {height}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
        )?;
        file.write_all(&render(frame, foreground, width, height))?;
        file.flush()?;
    }
    println!("{count}");
    Ok(())
}
