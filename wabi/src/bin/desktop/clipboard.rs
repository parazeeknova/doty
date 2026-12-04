use super::*;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;

fn id(entry: &str) -> Result<&str> {
    let id = entry.split('\t').next().unwrap_or_default();
    if id.is_empty() || !id.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err("Invalid clipboard history entry".into());
    }
    Ok(id)
}

fn cliphist(action: &str, entry: &str) -> Result<Vec<u8>> {
    let output = with_input(
        Command::new("cliphist").arg(action),
        format!("{}\t\n", id(entry)?).as_bytes(),
    )?;
    if !output.status.success() {
        return Err("Clipboard entry is no longer available".into());
    }
    Ok(output.stdout)
}

fn entries() -> Result<String> {
    Ok(String::from_utf8_lossy(&bytes(Command::new("cliphist").arg("list"))?).into_owned())
}

fn entry_choice() -> Result<Option<String>> {
    let listed = entries()?;
    let rows: Vec<_> = listed.lines().collect();
    let labels: Vec<_> = rows
        .iter()
        .map(|row| row.split_once('\t').map_or(*row, |(_, label)| label))
        .collect();
    Ok(menu::select("Clipboard history", &labels)?.map(|index| rows[index].to_owned()))
}

fn data_type(data: &[u8]) -> Result<String> {
    if std::str::from_utf8(data).is_ok_and(|text| !text.contains('\0')) {
        return Ok("text/plain;charset=utf-8".into());
    }
    let output = with_input(Command::new("file").args(["-b", "--mime-type", "-"]), data)?;
    if !output.status.success() {
        return Err("Could not identify clipboard data".into());
    }
    Ok(String::from_utf8(output.stdout)?.trim().into())
}

fn cache() -> Result<PathBuf> {
    private_dir(runtime()?.join("clipboard"))
}

fn previews() -> Result {
    let directory = cache()?;
    let listed = entries()?;
    let image_rows: Vec<_> = listed
        .lines()
        .filter(|row| row.contains("[[ binary data"))
        .take(50)
        .collect();
    let current: std::collections::HashSet<_> =
        image_rows.iter().filter_map(|row| id(row).ok()).collect();
    for file in fs::read_dir(&directory)?.flatten() {
        let path = file.path();
        if path.extension().is_some_and(|ext| ext == "png")
            && path
                .file_stem()
                .and_then(|name| name.to_str())
                .is_some_and(|name| !current.contains(name))
        {
            let _ = fs::remove_file(path);
        }
    }
    for row in image_rows {
        let Ok(identifier) = id(row) else { continue };
        let Ok(data) = cliphist("decode", row) else {
            continue;
        };
        if !data_type(&data)?.starts_with("image/") {
            continue;
        }
        let target = directory.join(format!("{identifier}.png"));
        // Build bounded thumbnails instead of leaving full clipboard images in /tmp.
        let image = with_input(
            Command::new("magick").args([
                "-[0]",
                "-auto-orient",
                "-thumbnail",
                "560x420>",
                "png:-",
            ]),
            &data,
        )?;
        if image.status.success() {
            let mut tmp = tempfile::NamedTempFile::new_in(&directory)?;
            tmp.write_all(&image.stdout)?;
            tmp.persist(target)?;
        }
    }
    println!("{}", directory.display());
    Ok(())
}

fn open(entry: &str) -> Result {
    let data = cliphist("decode", entry)?;
    let mime = data_type(&data)?;
    if mime.starts_with("text/") {
        let text = std::str::from_utf8(&data)?.trim();
        if (text.starts_with("https://") || text.starts_with("http://"))
            && !text.chars().any(char::is_whitespace)
        {
            return open_uri(text);
        }
    }
    let suffix = if mime.starts_with("text/") {
        ".txt"
    } else {
        image_suffix(&mime)
            .ok_or("Only images, URLs, and text can be opened from clipboard history")?
    };
    let path = save_entry(&data, suffix)?;
    if suffix == ".txt"
        && let Some(editor) = std::env::var_os("VISUAL").or_else(|| std::env::var_os("EDITOR"))
    {
        let program = Path::new(&editor)
            .file_name()
            .and_then(|name| name.to_str());
        let mut command = if matches!(
            program,
            Some("vim" | "vi" | "nvim" | "nano" | "hx" | "helix" | "micro")
        ) {
            let mut terminal = Command::new("xdg-terminal-exec");
            terminal.arg(&editor);
            terminal
        } else {
            Command::new(&editor)
        };
        if command.arg(&path).stdin(Stdio::null()).spawn().is_ok() {
            return Ok(());
        }
    }
    open_uri(path.to_string_lossy().as_ref())
}

fn image_suffix(mime: &str) -> Option<&'static str> {
    Some(match mime {
        "image/png" => ".png",
        "image/jpeg" => ".jpg",
        "image/gif" => ".gif",
        "image/webp" => ".webp",
        "image/bmp" => ".bmp",
        "image/tiff" => ".tiff",
        "image/heic" | "image/heif" => ".heic",
        "image/avif" => ".avif",
        _ => return None,
    })
}

fn save_entry(data: &[u8], suffix: &str) -> Result<PathBuf> {
    let directory = private_dir(runtime()?.join("clipboard-open"))?;
    let mut tmp = tempfile::Builder::new()
        .prefix("clipboard-")
        .suffix(suffix)
        .tempfile_in(directory)?;
    tmp.write_all(data)?;
    let (_, path) = tmp.keep()?;
    Ok(path)
}

fn copy_location(entry: &str) -> Result {
    let data = cliphist("decode", entry)?;
    let mime = data_type(&data)?;
    let Some(suffix) = image_suffix(&mime) else {
        return copy(&data, &mime, false);
    };
    let path = match wabi::media_db::screenshot_for_bytes(&wabi::media_db::open()?, &data)? {
        Some(path) => path,
        None => save_entry(&data, suffix)?,
    };
    copy(
        path.as_os_str().as_bytes(),
        "text/plain;charset=utf-8",
        false,
    )
}

fn open_uri(value: &str) -> Result {
    Command::new("xdg-open")
        .arg(value)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    Ok(())
}

fn paste(copy_only: bool) -> Result {
    if !copy_only {
        std::thread::sleep(std::time::Duration::from_millis(120));
        text(Command::new("hyprctl").args(["eval", "wabi_clipboard_paste()"]))?;
    }
    Ok(())
}

fn file_uri(path: &Path) -> Result<String> {
    let path = path.canonicalize()?;
    let mut uri = String::from("file://");
    for &byte in path.as_os_str().as_bytes() {
        if byte.is_ascii_alphanumeric() || b"/-._~".contains(&byte) {
            uri.push(char::from(byte));
        } else {
            use std::fmt::Write as _;
            write!(uri, "%{byte:02X}")?;
        }
    }
    Ok(uri)
}

fn paste_mode(kind: &str, args: &[String]) -> Result {
    let mut args = args;
    let mut copy_only = false;
    let mut as_link = false;
    while let Some((flag, rest)) = args.split_first() {
        match flag.as_str() {
            "--copy-only" => copy_only = true,
            "--as-link" if kind == "paste-file" => as_link = true,
            _ => break,
        }
        args = rest;
    }
    if args.len() > 1 {
        return Err("Pass one clipboard value".into());
    }
    let input = args.first();
    if kind == "paste-file" {
        let path = match input {
            Some(path) => Some(path.into()),
            None => menu::file(None)?,
        };
        let Some(path) = path else { return Ok(()) };
        if as_link {
            copy(
                format!("{}\r\n", file_uri(&path)?).as_bytes(),
                "text/uri-list",
                false,
            )?;
        } else {
            let path = path.canonicalize()?;
            if !path.is_file() {
                return Err("Choose a regular file".into());
            }
            let status = Command::new("wl-copy")
                .args(["--type", &mime(&path)?])
                .stdin(File::open(path)?)
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()?;
            if !status.success() {
                return Err("Could not copy the file to the clipboard".into());
            }
        }
        return paste(copy_only);
    }
    let data = {
        let data = match input {
            Some(text) => text.as_bytes().to_vec(),
            None if !std::io::IsTerminal::is_terminal(&io::stdin()) => {
                let mut data = Vec::new();
                io::stdin().read_to_end(&mut data)?;
                if data.is_empty() {
                    let Some(entry) = entry_choice()? else {
                        return Ok(());
                    };
                    cliphist("decode", &entry)?
                } else {
                    data
                }
            }
            None => {
                let Some(entry) = entry_choice()? else {
                    return Ok(());
                };
                cliphist("decode", &entry)?
            }
        };
        if !data_type(&data)?.starts_with("text/") {
            return Err("Select a text entry".into());
        }
        data
    };
    copy(&data, "text/plain;charset=utf-8", false)?;
    paste(copy_only)
}

pub fn run(args: &[String]) -> Result {
    match args {
        [action] if action == "watch" => {
            // wl-paste sets this before invoking each watcher.
            if std::env::var("CLIPBOARD_STATE").as_deref() == Ok("sensitive") {
                return Ok(());
            }
            if !Command::new("cliphist").arg("store").status()?.success() {
                return Err("Could not store clipboard entry".into());
            }
            Ok(())
        }
        [action] if action == "history" => menu::popup("clipboard_popup"),
        [action] if action == "list" => {
            print!("{}", entries()?);
            Ok(())
        }
        [action] if action == "previews" => previews(),
        [action] if action == "open" => entry_choice()?.map_or(Ok(()), |entry| open(&entry)),
        [action, entry] if action == "open" => open(entry),
        [action, entry] if action == "copy" => {
            let data = cliphist("decode", entry)?;
            let mime = data_type(&data)?;
            copy(&data, &mime, false)?;
            Ok(())
        }
        [action, entry] if action == "copy-location" => copy_location(entry),
        [action, entry] if action == "delete" => {
            cliphist("delete", entry)?;
            Ok(())
        }
        [action, entry] if action == "decode" => {
            io::stdout().write_all(&cliphist("decode", entry)?)?;
            Ok(())
        }
        [action] if action == "wipe" => {
            bytes(Command::new("cliphist").arg("wipe"))?;
            Ok(())
        }
        [action, rest @ ..] if matches!(action.as_str(), "paste-text" | "paste-file") => {
            paste_mode(action, rest)
        }
        _ => Err("Use clipboard history, copy, open, paste-text, or paste-file".into()),
    }
}
