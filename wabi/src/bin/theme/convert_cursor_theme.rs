use image::{DynamicImage, RgbaImage, codecs::ico::IcoDecoder, imageops};
use std::error::Error;
use std::fmt::Write as _;
use std::fs;
use std::io::{BufWriter, Cursor, Write};
use std::os::unix::fs::symlink;
use std::path::Path;

type Result<T> = std::result::Result<T, Box<dyn Error>>;

const SHAPES: &[(&str, &str)] = &[
    ("normal", "left_ptr default arrow left-ptr top_left_arrow"),
    (
        "help",
        "help question_arrow left_ptr_help whats_this 5c6cd98b3f3ebcb1f9c7f1c204630408 d9ce0ab605698f320427677b458ad60b",
    ),
    (
        "work",
        "progress left_ptr_watch half-busy 00000000000000020006000e7e9ffc3f 08e8e1c95fe2fc01f976f1e063a24ccd 3ecb610c1bf2410f44200f48c40d3599",
    ),
    ("busy", "wait watch"),
    ("precision", "crosshair cross tcross cell plus"),
    ("text", "text xterm ibeam vertical-text"),
    ("hand", "grab openhand open-hand"),
    (
        "unavailable",
        "not-allowed no-drop forbidden circle crossed_circle dnd-none 03b6e0fcb3499374a867c041f52298f0",
    ),
    (
        "vert",
        "ns-resize n-resize s-resize size_ver v_double_arrow sb_v_double_arrow row-resize split_v top_side bottom_side 00008160000006810000408080010102",
    ),
    (
        "horz",
        "ew-resize e-resize w-resize size_hor h_double_arrow sb_h_double_arrow col-resize split_h left_side right_side",
    ),
    (
        "dgn1",
        "nwse-resize nw-resize se-resize top_left_corner bottom_right_corner ul_angle lr_angle size_fdiag",
    ),
    (
        "dgn2",
        "nesw-resize ne-resize sw-resize top_right_corner bottom_left_corner ur_angle ll_angle size_bdiag",
    ),
    (
        "move",
        "move all-scroll size_all fleur grabbing closedhand dnd-move 4498f0e0c1937ffe01fd06f973665830 9081237383d90e509aa00f00170e968f fcf21c00b30f7e3f83fe0dfd12e71cff",
    ),
    ("alt", "up_arrow center_ptr context-menu"),
    (
        "link",
        "pointer hand1 hand2 pointing_hand link alias dnd-link 9d800788f1b08800ae810202380a0822 e29285e634086352946a0e7090d73106 3085a0e285430894940527032f8b26df 640fb0e74195791501fd1ed57b41487f a2a266d0498c3104214a47bd64ab0fc8",
    ),
    (
        "location",
        "pin location copy dnd-copy 1081e37283d90000800003c07f3ef6bf 6407b0e94181790501fd1e167b474872 b66166c04f8c3109214a4fbd64a50fc8",
    ),
    ("person", "person zoom-in zoom-out"),
];

fn u16_at(bytes: &[u8], offset: usize) -> u16 {
    u16::from_le_bytes(bytes[offset..offset + 2].try_into().unwrap())
}

fn u32_at(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap())
}

fn chunks(mut data: &[u8]) -> Result<Vec<(&[u8], &[u8])>> {
    let mut chunks = Vec::new();
    while !data.is_empty() {
        if data.len() < 8 {
            return Err("Incomplete RIFF chunk header".into());
        }
        let length = u32_at(data, 4) as usize;
        let end = 8 + length;
        chunks.push((&data[..4], data.get(8..end).ok_or("Incomplete RIFF chunk")?));
        data = data.get(end + length % 2..).ok_or("Missing RIFF padding")?;
    }
    Ok(chunks)
}

fn animation(data: &[u8]) -> Result<Vec<(&[u8], u32)>> {
    if data.get(..4) != Some(b"RIFF") || data.get(8..12) != Some(b"ACON") {
        return Err("Expected Windows ANI data".into());
    }
    let chunks = chunks(&data[12..])?;
    let find = |name: &[u8]| {
        chunks
            .iter()
            .find_map(|(tag, value)| (*tag == name).then_some(*value))
    };
    let header = find(b"anih")
        .filter(|value| value.len() >= 36)
        .ok_or("Missing ANI header")?;
    let frame_list = chunks
        .iter()
        .find_map(|(tag, value)| {
            (*tag == b"LIST")
                .then(|| value.strip_prefix(b"fram"))
                .flatten()
        })
        .ok_or("Missing ANI frames")?;
    let frames: Vec<_> = self::chunks(frame_list)?
        .into_iter()
        .filter_map(|(tag, value)| (tag == b"icon").then_some(value))
        .collect();
    let steps = u32_at(header, 8) as usize;
    let default_rate = u32_at(header, 28);
    let sequence = find(b"seq ");
    let rates = find(b"rate");
    if [sequence, rates]
        .into_iter()
        .flatten()
        .any(|table| table.len() != steps * 4)
    {
        return Err("Invalid ANI animation table length".into());
    }
    (0..steps)
        .map(|step| {
            let index = sequence.map_or(step, |table| u32_at(table, step * 4) as usize);
            let ticks = rates.map_or(default_rate, |table| u32_at(table, step * 4));
            let millis = ((u64::from(ticks) * 1000 + 30) / 60).clamp(1, u64::from(u32::MAX)) as u32;
            Ok((*frames.get(index).ok_or("Invalid ANI frame index")?, millis))
        })
        .collect()
}

struct Frame {
    image: RgbaImage,
    hotspot: (f64, f64),
    delay: u32,
}

fn cursor_frame(data: &[u8], size: u32, delay: u32) -> Result<Frame> {
    if data.len() < 6 || u16_at(data, 2) != 2 {
        return Err("Expected a CUR frame with a hotspot".into());
    }
    let directory_length = 6 + usize::from(u16_at(data, 4)) * 16;
    let dimension = |value: u8| if value == 0 { 256 } else { u32::from(value) };
    let entry = data
        .get(6..directory_length)
        .ok_or("Incomplete CUR directory")?
        .as_chunks::<16>()
        .0
        .iter()
        .min_by_key(|entry| {
            let width = dimension(entry[0]);
            (width.abs_diff(size), std::cmp::Reverse(width))
        })
        .ok_or("Empty CUR directory")?;

    let (width, height) = (dimension(entry[0]), dimension(entry[1]));
    let offset = u32_at(entry, 12) as usize;
    let length = u32_at(entry, 8) as usize;
    let bitmap = data
        .get(offset..offset + length)
        .ok_or("Incomplete CUR bitmap")?;
    // A one-entry ICO lets the decoder handle both indexed and true-color
    // bitmaps and their transparency masks. The CUR hotspot stays separate.
    let mut icon = Vec::with_capacity(22 + length);
    icon.extend_from_slice(&[0, 0, 1, 0, 1, 0]);
    icon.extend_from_slice(&entry[..4]);
    icon.extend_from_slice(&[1, 0, 0, 0]);
    icon.extend_from_slice(&entry[8..12]);
    icon.extend_from_slice(&22_u32.to_le_bytes());
    icon.extend_from_slice(bitmap);
    let image = DynamicImage::from_decoder(IcoDecoder::new(Cursor::new(icon))?)?.into_rgba8();
    Ok(Frame {
        image: if width == size && height == size {
            image
        } else {
            imageops::resize(&image, size, size, imageops::FilterType::Lanczos3)
        },
        hotspot: (
            f64::from(u16_at(entry, 4)) / f64::from(width),
            f64::from(u16_at(entry, 6)) / f64::from(height),
        ),
        delay,
    })
}

fn write_numbers(output: &mut impl Write, values: &[u32]) -> std::io::Result<()> {
    for value in values {
        output.write_all(&value.to_le_bytes())?;
    }
    Ok(())
}

fn write_xcursor(path: &Path, frames: &[Frame]) -> Result<()> {
    const IMAGE_TYPE: u32 = 0xFFFD_0002;
    let mut output = BufWriter::new(fs::File::create(path)?);
    output.write_all(b"Xcur")?;
    write_numbers(&mut output, &[16, 0x10000, frames.len() as u32])?;
    let mut offset = 16 + 12 * frames.len() as u32;
    for frame in frames {
        let size = frame.image.width();
        write_numbers(&mut output, &[IMAGE_TYPE, size, offset])?;
        offset += 36 + size * size * 4;
    }
    for frame in frames {
        let size = frame.image.width();
        let hotspot = |value: f64| {
            (value * f64::from(size))
                .round()
                .clamp(0.0, f64::from(size - 1)) as u32
        };
        write_numbers(
            &mut output,
            &[
                36,
                IMAGE_TYPE,
                size,
                1,
                size,
                size,
                hotspot(frame.hotspot.0),
                hotspot(frame.hotspot.1),
                frame.delay,
            ],
        )?;
        for pixel in frame.image.pixels() {
            let [r, g, b, a] = pixel.0;
            let premultiply = |value| ((u16::from(value) * u16::from(a) + 127) / 255) as u8;
            output.write_all(&[premultiply(b), premultiply(g), premultiply(r), a])?;
        }
    }
    output.flush()?;
    Ok(())
}

fn convert(theme: &str, source: &Path, xcursor: &Path, hyprcursor: &Path) -> Result<()> {
    let cursors = xcursor.join("cursors");
    fs::create_dir_all(&cursors)?;
    fs::write(
        xcursor.join("index.theme"),
        format!("[Icon Theme]\nName={theme}\nInherits=capitaine-cursors\n"),
    )?;
    fs::create_dir_all(hyprcursor)?;
    fs::write(
        hyprcursor.join("manifest.hl"),
        format!("name = {theme}\nversion = 1\ncursors_directory = hyprcursors\n"),
    )?;

    for (role, names) in SHAPES {
        let mut names = names.split_whitespace();
        let name = names.next().unwrap();
        let data = fs::read(source.join(format!("{role}.ani")))?;
        let animation = animation(&data)?;
        let mut frames = Vec::new();
        for size in [24, 28, 32, 48, 56, 64] {
            for &(data, delay) in &animation {
                frames.push(cursor_frame(data, size, delay)?);
            }
        }
        write_xcursor(&cursors.join(name), &frames)?;

        let shape = hyprcursor.join("hyprcursors").join(name);
        fs::create_dir_all(&shape)?;
        // Hyprcursor stores one normalized hotspot per shape. Use the 32px frame.
        let (x, y) = frames
            .iter()
            .find(|frame| frame.image.width() == 32)
            .ok_or("Empty ANI animation")?
            .hotspot;
        let mut meta = format!("hotspot_x = {x}\nhotspot_y = {y}\nresize_algorithm = bilinear\n");
        for alias in names {
            symlink(name, cursors.join(alias))?;
            writeln!(meta, "define_override = {alias}")?;
        }
        for (index, frame) in frames.iter().enumerate() {
            let filename = format!("{index}.png");
            frame.image.save(shape.join(&filename))?;
            writeln!(
                meta,
                "define_size = {}, {filename}, {}",
                frame.image.width(),
                frame.delay
            )?;
        }
        fs::write(shape.join("meta.hl"), meta)?;
    }
    Ok(())
}

fn main() -> Result<()> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let [theme, source, xcursor, hyprcursor] = args.as_slice() else {
        return Err(
            "Usage: convert_cursor_theme THEME ANI_DIRECTORY XCURSOR_DIRECTORY HYPRCURSOR_DIRECTORY".into(),
        );
    };
    let theme = theme.to_str().ok_or("Expected a UTF-8 theme name")?;
    convert(
        theme,
        Path::new(source),
        Path::new(xcursor),
        Path::new(hyprcursor),
    )
}
