use std::fs::{self, File};
use std::io::{self, Read, Seek, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};

use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};

use crate::identity::{Identity, Origin};
use crate::{Settings, files, index};

const IMAGE_LIMIT: u64 = 256 * 1024 * 1024;
const METADATA_LIMIT: u64 = 1024 * 1024;

#[derive(Debug, Deserialize, Serialize)]
pub struct Source {
    pub id: String,
    pub category: String,
    pub purity: String,
    pub title: Option<String>,
    pub tags: Vec<String>,
    #[serde(default)]
    pub identity: Option<Identity>,
}

impl Source {
    pub fn is_anime(&self) -> bool {
        self.category == "anime"
    }

    pub fn has_tag(&self, key: &str) -> bool {
        self.tags.iter().any(|tag| {
            let mut words = tag.split([' ', '_', '-']);
            key.split([' ', '_', '-']).all(|key| {
                words
                    .next()
                    .is_some_and(|word| word.eq_ignore_ascii_case(key))
            }) && words.next().is_none()
        })
    }
}

#[derive(Deserialize)]
struct Response {
    data: Wallpaper,
}

#[derive(Deserialize)]
struct Wallpaper {
    id: String,
    category: String,
    purity: String,
    path: String,
    file_size: u64,
    tags: Vec<Tag>,
}

#[derive(Deserialize)]
struct Tag {
    name: String,
    category: String,
}

fn valid_id(id: &str) -> bool {
    id.len() == 6
        && id
            .bytes()
            .all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit())
}

impl Wallpaper {
    fn identity(&self) -> Option<Identity> {
        let unique_tag = |categories: &[&str]| {
            let mut tags = self.tags.iter().filter(|tag| {
                categories.contains(&tag.category.as_str())
                    && !["anime", "manga"]
                        .iter()
                        .any(|generic| tag.name.eq_ignore_ascii_case(generic))
            });
            let first = tags.next()?;
            tags.next().is_none().then_some(first.name.as_str())
        };
        let franchise = unique_tag(&["Anime & Manga", "Television", "Video Games"])?;
        Identity::new(
            franchise,
            unique_tag(&["Fictional Characters"]),
            Origin::SourceTags,
        )
        .ok()
    }

    fn extension(&self, id: &str) -> Result<&str> {
        ensure!(self.id == id, "Wallhaven returned a different wallpaper ID");
        let stem = format!("https://w.wallhaven.cc/full/{}/wallhaven-{id}.", &id[..2]);
        let extension = self.path.strip_prefix(&stem).unwrap_or("");
        ensure!(
            matches!(extension, "jpg" | "jpeg" | "png" | "webp"),
            "Wallhaven returned an unexpected image URL"
        );
        ensure!(
            (1..=IMAGE_LIMIT).contains(&self.file_size),
            "Wallhaven image exceeds the processing size limit or is empty"
        );
        Ok(extension)
    }
}

fn api_key() -> Result<Option<String>> {
    let fallback = crate::path("XDG_CONFIG_HOME", wabi::home_dir().join(".config"))
        .join("doty/wallpaper-stash/wallhaven-api-key");
    let path = crate::path("STASH_WALLHAVEN_API_KEY_FILE", fallback);
    let file = match files::open(&path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error).context("opening Wallhaven API key file"),
    };
    ensure!(
        file.metadata()?.is_file(),
        "expected a regular Wallhaven API key file"
    );
    let mut key = String::new();
    file.take(1025).read_to_string(&mut key)?;
    let key = key.trim();
    ensure!(
        !key.is_empty() && key.len() <= 1024 && key.bytes().all(|byte| byte.is_ascii_graphic()),
        "invalid Wallhaven API key file"
    );
    Ok(Some(key.into()))
}

fn download(url: &str, output: &File, limit: u64, key: Option<&str>) -> Result<()> {
    let mut command = Command::new("curl");
    command
        .args([
            "--disable",
            "--fail",
            "--silent",
            "--show-error",
            "--proto",
            "=https",
            "--connect-timeout",
            "15",
            "--max-time",
            "180",
            "--max-filesize",
        ])
        .arg(limit.to_string())
        .arg(url)
        .stdout(output.try_clone()?)
        .stdin(Stdio::null());
    if key.is_some() {
        command.args(["--header", "@-"]).stdin(Stdio::piped());
    }
    let mut child = command.spawn().context("starting curl")?;
    let header_result = if let Some(key) = key {
        writeln!(
            child.stdin.take().context("opening curl stdin")?,
            "X-API-Key: {key}"
        )
    } else {
        Ok(())
    };
    let status = child.wait()?;
    header_result?;
    ensure!(status.success(), "Wallhaven request failed ({status})");
    ensure!(
        output.metadata()?.len() <= limit,
        "Wallhaven response exceeds the size limit"
    );
    Ok(())
}

pub fn enqueue(settings: &Settings, id: &str, title: Option<&str>) -> Result<PathBuf> {
    ensure!(valid_id(id), "expected a six-character Wallhaven ID");
    let mut transfer = crate::activity::Transfer::new(settings).ok();
    let mut activity = crate::activity::Download {
        pid: std::process::id(),
        name: title
            .and_then(|title| title.split('|').next())
            .map(str::trim)
            .filter(|title| !title.is_empty())
            .unwrap_or(id)
            .into(),
        received: 0,
        total: None,
        source: None,
    };
    if let Some(transfer) = &mut transfer {
        transfer.update(&activity);
        transfer.fetch_preview(&format!(
            "https://th.wallhaven.cc/small/{}/{id}.jpg",
            &id[..2]
        ));
    }
    let mut metadata = tempfile::tempfile()?;
    download(
        &format!("https://wallhaven.cc/api/v1/w/{id}"),
        &metadata,
        METADATA_LIMIT,
        api_key()?.as_deref(),
    )
    .context("fetching wallpaper details (restricted wallpapers require a Wallhaven API key)")?;
    metadata.rewind()?;
    let Response { data } =
        serde_json::from_reader(metadata).context("reading Wallhaven details")?;
    let extension = data.extension(id)?.to_owned();

    ensure!(
        settings.inbox.is_absolute(),
        "inbox must be an absolute path"
    );
    fs::create_dir_all(&settings.inbox)?;
    let inbox = settings.inbox.canonicalize()?;
    let temp = tempfile::Builder::new()
        .prefix(".wallhaven-")
        .tempfile_in(&inbox)?;
    if let Some(transfer) = &transfer {
        activity.total = Some(data.file_size);
        activity.source = Some(temp.path().to_owned());
        transfer.update(&activity);
    }
    download(&data.path, temp.as_file(), data.file_size, None)
        .context("downloading original wallpaper")?;
    ensure!(
        temp.as_file().metadata()?.len() == data.file_size
            && files::format(temp.path())?
                .0
                .eq_ignore_ascii_case(match extension.as_str() {
                    "jpg" | "jpeg" => "JPEG",
                    extension => extension,
                }),
        "Wallhaven download does not match the advertised image"
    );
    temp.as_file().sync_all()?;
    let identity = data.identity();
    let source = Source {
        id: data.id,
        category: data.category,
        purity: data.purity,
        title: title
            .map(|title| title.trim().chars().take(240).collect())
            .filter(|title: &String| !title.is_empty()),
        tags: data.tags.into_iter().map(|tag| tag.name).collect(),
        identity,
    };
    let sha = files::digest(temp.path())?;
    let db = index::open(&settings.database)?;
    // Commit the metadata before exposing the image to the inbox watcher.
    index::save_wallhaven(&db, &sha, &source)?;

    let mut temp = temp;
    for number in 1.. {
        let stem = if number == 1 {
            format!("wallhaven-{id}")
        } else {
            format!("wallhaven-{id}_{number}")
        };
        let path = inbox.join(format!("{stem}.{extension}"));
        match temp.persist_noclobber(&path) {
            Ok(_) => {
                File::open(&inbox)?.sync_all()?;
                return Ok(path);
            }
            Err(error) if error.error.kind() == io::ErrorKind::AlreadyExists => temp = error.file,
            Err(error) => return Err(error.error.into()),
        }
    }
    unreachable!()
}
