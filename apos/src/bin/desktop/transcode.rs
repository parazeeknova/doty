use super::*;

fn ascii(args: &[String]) -> Result {
    let mut paths = Vec::new();
    let mut width = 80;
    let mut height = 26;
    let mut symbols = "ascii";
    let mut invert = false;
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--width" => width = args.next().ok_or("Missing width")?.parse()?,
            "--height" => height = args.next().ok_or("Missing height")?.parse()?,
            "--mode" => {
                symbols = match args.next().map(String::as_str) {
                    Some("ascii") => "ascii",
                    Some("braille") => "braille",
                    Some("block") => "block",
                    _ => return Err("Choose ascii, braille, or block".into()),
                };
            }
            "--invert" => invert = true,
            path if path == "-" || !path.starts_with('-') => paths.push(path),
            flag => return Err(format!("Invalid ASCII conversion option {flag}").into()),
        }
    }
    if paths.len() > 2 || !(1..=400).contains(&width) || !(1..=200).contains(&height) {
        return Err(
            "Use transcode ascii [IMAGE [OUTPUT]] with width 1–400 and height 1–200".into(),
        );
    }
    let path = match paths.first() {
        Some(file) => Some(PathBuf::from(file)),
        None => menu::file(Some(&home().join("Pictures")))?,
    };
    let Some(path) = path else { return Ok(()) };
    if !mime(&path)?.starts_with("image/") {
        return Err("Choose an image for ASCII conversion".into());
    }
    let mut command = Command::new("chafa");
    command.args([
        "--format=symbols",
        &format!("--symbols={symbols}"),
        "--colors=none",
        &format!("--size={width}x{height}"),
    ]);
    if invert {
        command.arg("--invert");
    }
    let data = bytes(command.arg("--").arg(path))?;
    match paths.get(1).copied() {
        Some("-") => io::stdout().write_all(&data)?,
        Some(output) => {
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(output)?;
            file.write_all(&data)?;
            println!("{output}");
        }
        None => {
            copy(&data, "text/plain;charset=utf-8", false)?;
            if io::IsTerminal::is_terminal(&io::stdout()) {
                io::stdout().write_all(&data)?;
            }
            notify("ASCII art", "Copied to clipboard");
        }
    }
    Ok(())
}

fn convert(path: &Path, format: &str, resolution: &str, image: bool) -> Result {
    let absolute = path.canonicalize()?;
    let directory = absolute
        .parent()
        .ok_or("The input has no parent directory")?;
    let stem = absolute
        .file_stem()
        .ok_or("The input has no filename")?
        .to_string_lossy();
    let target = directory.join(format!("{stem}-{resolution}.{format}"));
    if target.exists() {
        return Err(format!("{} already exists", target.display()).into());
    }
    let temp = tempfile::tempdir_in(directory)?;
    let output = temp.path().join(format!("converted.{format}"));
    let mut command = if image {
        let size = match resolution {
            "high" => "3160x3160>",
            "medium" => "2160x2160>",
            "low" => "1080x1080>",
            _ => return Err("Choose high, medium, or low for images".into()),
        };
        let mut command = Command::new("magick");
        command.arg(format!("{}[0]", absolute.display())).args([
            "-auto-orient",
            "-resize",
            size,
            "-strip",
        ]);
        if format == "jpg" {
            command.args(["-quality", "85"]);
        }
        command
    } else {
        let (large, small) = match resolution {
            "4k" => (3840, 2160),
            "1080p" => (1920, 1080),
            "720p" => (1280, 720),
            _ => return Err("Choose 4k, 1080p, or 720p for videos".into()),
        };
        let scale = format!(
            "scale=w='min(iw,if(gte(iw,ih),{large},{small}))':h='min(ih,if(gte(iw,ih),{small},{large}))':force_original_aspect_ratio=decrease:force_divisible_by=2"
        );
        let mut command = Command::new("ffmpeg");
        command
            .args(["-nostdin", "-v", "error", "-i"])
            .arg(&absolute);
        if format == "gif" {
            command.args([
                "-an",
                "-filter_complex",
                &format!("fps=15,{scale},split[a][b];[a]palettegen[p];[b][p]paletteuse"),
            ]);
        } else {
            command.args([
                "-map",
                "0:v:0",
                "-map",
                "0:a?",
                "-vf",
                &scale,
                "-c:v",
                "libx264",
                "-preset",
                "medium",
                "-crf",
                "22",
                "-pix_fmt",
                "yuv420p",
                "-c:a",
                "aac",
                "-movflags",
                "+faststart",
            ]);
        }
        command
    };
    bytes(command.arg(&output))?;
    fs::hard_link(output, &target)?;
    println!("{}", target.display());
    notify("Conversion saved", &target.to_string_lossy());
    Ok(())
}

pub fn run(args: &[String]) -> Result {
    if let [action, options @ ..] = args
        && action == "ascii"
    {
        return ascii(options);
    }
    let (directory, args) = match args {
        [flag, dir, rest @ ..] if flag == "--path" => (Some(Path::new(dir)), rest),
        _ => (None, args),
    };
    if args.len() > 3 {
        return Err("Use transcode [FILE [FORMAT [RESOLUTION]]]".into());
    }
    let path = match args.first() {
        Some(path) => Some(PathBuf::from(path)),
        None => menu::images(directory)?,
    };
    let Some(path) = path else { return Ok(()) };
    let mime = mime(&path)?;
    let image = mime.starts_with("image/");
    if !image && !mime.starts_with("video/") {
        return Err("Choose an image or a video".into());
    }
    let formats = if image {
        ["jpg", "png"]
    } else {
        ["mp4", "gif"]
    };
    let resolutions = if image {
        ["high", "medium", "low"]
    } else {
        ["4k", "1080p", "720p"]
    };
    let format = match args.get(1) {
        Some(format) if formats.contains(&format.as_str()) => format,
        Some(_) => return Err(format!("Choose {} or {}", formats[0], formats[1]).into()),
        None => {
            let Some(index) = menu::select("Output format", &formats)? else {
                return Ok(());
            };
            formats[index]
        }
    };
    let resolution = match args.get(2) {
        Some(resolution) => resolution,
        None => {
            let Some(index) = menu::select("Resolution", &resolutions)? else {
                return Ok(());
            };
            resolutions[index]
        }
    };
    convert(&path, format, resolution, image)
}
