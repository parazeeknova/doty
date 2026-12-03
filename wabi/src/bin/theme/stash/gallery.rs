use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::UNIX_EPOCH;

use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{Settings, files, index, models, pipeline, power};

const PAGE_SIZE: usize = 72;
const THUMB_SIZE: &str = "360x360>";

#[derive(Default, Deserialize)]
#[serde(default)]
struct Request {
    query: String,
    album: String,
    sensitive: bool,
    favorites: bool,
    semantic: bool,
    remember: bool,
    offset: usize,
}

#[derive(Serialize)]
struct Card {
    key: String,
    title: String,
    album: String,
    category: String,
    rating: String,
    width: u32,
    height: u32,
    favorite: bool,
    favorite_key: String,
    copyable: bool,
    thumb: Option<PathBuf>,
}

struct Image {
    card: Card,
    path: PathBuf,
    identity: String,
    keywords: String,
    id: Option<i64>,
}

impl Image {
    fn new(root: &Path, path: PathBuf, id: Option<i64>, sha: Option<&str>) -> Option<Self> {
        let relative = path.strip_prefix(root).ok()?;
        let title = path.file_stem()?.to_str()?.replace(['_', '-'], " ");
        let folders: Vec<_> = relative
            .parent()?
            .iter()
            .filter_map(|s| s.to_str())
            .collect();
        let category = folders.first().copied().unwrap_or("Stash");
        let album = folders
            .get(1)
            .filter(|name| {
                !matches!(
                    **name,
                    "NSFW" | "Unrated" | "Avatars" | "Mobile" | "Portraits" | "Low-Resolution"
                )
            })
            .map_or_else(
                || category.to_owned(),
                |folder| format!("{category}/{folder}"),
            );
        let relative = relative.to_str()?;
        let key = id.map_or_else(|| format!("file:{relative}"), |id| id.to_string());
        let identity = sha.map_or_else(|| key.clone(), str::to_owned);
        let keywords = relative.replace(['/', '_', '-'], " ");
        Some(Self {
            card: Card {
                key,
                title,
                album,
                category: category.to_owned(),
                rating: "uncertain".into(),
                width: 0,
                height: 0,
                favorite: false,
                favorite_key: identity.clone(),
                copyable: false,
                thumb: None,
            },
            path,
            identity,
            keywords,
            id,
        })
    }

    fn thumb_path(&self, cache: &Path) -> Option<PathBuf> {
        let mut hash = Sha256::new();
        hash.update(self.identity.as_bytes());
        if self.id.is_none() {
            let meta = fs::metadata(&self.path).ok()?;
            let modified = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
            hash.update(modified.as_nanos().to_le_bytes());
            hash.update(meta.len().to_le_bytes());
        }
        Some(cache.join(format!("{:x}.jpg", hash.finalize())))
    }
}

fn thumb_cache() -> PathBuf {
    wabi::wallpaper::thumbnail_cache().join("stash-gallery")
}

fn prepare_db(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS gallery_favorites (identity TEXT PRIMARY KEY);
         CREATE TABLE IF NOT EXISTS gallery_searches (
             query TEXT PRIMARY KEY COLLATE NOCASE, used INTEGER NOT NULL,
             model TEXT, embedding BLOB
         );",
    )?;
    Ok(())
}

fn supported(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| {
            matches!(
                ext.to_ascii_lowercase().as_str(),
                "jpg"
                    | "jpeg"
                    | "png"
                    | "webp"
                    | "avif"
                    | "gif"
                    | "tiff"
                    | "tif"
                    | "bmp"
                    | "heic"
                    | "heif"
                    | "jxl"
            )
        })
}

fn unmanaged(root: &Path, indexed: &HashSet<PathBuf>) -> Vec<Image> {
    let mut images = Vec::new();
    let mut pending = vec![root.to_owned()];
    while let Some(directory) = pending.pop() {
        let Ok(entries) = fs::read_dir(directory) else {
            continue;
        };
        for entry in entries.flatten() {
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if entry.file_name().as_encoded_bytes().starts_with(b".") {
                continue;
            }
            let path = entry.path();
            if kind.is_dir() {
                pending.push(path);
            } else if kind.is_file()
                && supported(&path)
                && !indexed.contains(&path)
                && let Some(image) = Image::new(root, path, None, None)
            {
                images.push(image);
            }
        }
    }
    images.sort_unstable_by(|a, b| a.path.cmp(&b.path));
    images
}

fn words(text: &str) -> impl Iterator<Item = &str> {
    text.split(|ch: char| !ch.is_alphanumeric())
        .filter(|word| !word.is_empty())
}

fn word_score(query: &str, text: &str) -> u16 {
    if text == query {
        return 6;
    }
    if text.starts_with(query) {
        return 5;
    }
    if query.len() < 3 {
        return 0;
    }
    if text.contains(query) {
        return 4;
    }
    // One edit or an adjacent transposition catches typos without matching
    // most words in a large library. Exact/prefix matches always rank first.
    if query.len() >= 4
        && query.is_ascii()
        && text.is_ascii()
        && query.len().abs_diff(text.len()) <= 1
    {
        let (short, long) = if query.len() <= text.len() {
            (query.as_bytes(), text.as_bytes())
        } else {
            (text.as_bytes(), query.as_bytes())
        };
        let prefix = short.iter().zip(long).take_while(|(a, b)| a == b).count();
        let a = &short[prefix..];
        let b = &long[prefix..];
        if (a.len() != b.len() && a == &b[1..])
            || (a.len() == b.len()
                && (a.get(1..) == b.get(1..)
                    || (a.len() >= 2 && a[0] == b[1] && a[1] == b[0] && a[2..] == b[2..])))
        {
            return 2;
        }
    }
    0
}

fn lexical(query: &[&str], image: &Image) -> f32 {
    if query.is_empty() {
        return 0.0;
    }
    let keywords = image.keywords.to_lowercase();
    let title = image.card.title.to_lowercase();
    let mut score = 0;
    for term in query {
        let title_score = words(&title)
            .map(|word| word_score(term, word))
            .max()
            .unwrap_or_default();
        let tag_score = words(&keywords)
            .map(|word| word_score(term, word))
            .max()
            .unwrap_or_default();
        let best = (title_score * 2).max(tag_score);
        if best == 0 {
            return 0.0;
        }
        score += best;
    }
    f32::from(score) / (12.0 * query.len() as f32)
}

fn model_family() -> &'static str {
    models::SIGLIP_VERSION
        .split_once("-prompts")
        .map_or(models::SIGLIP_VERSION, |(base, _)| base)
}

fn query_embedding(
    settings: &Settings,
    db: &Connection,
    query: &str,
) -> Result<(Vec<f32>, Option<&'static str>)> {
    if let Some(data) = db.query_row(
        "SELECT embedding FROM gallery_searches WHERE query=? AND model=? AND embedding IS NOT NULL",
        params![query, model_family()], |row| row.get::<_, Vec<u8>>(0)).optional()?
    {
        return Ok((index::vector(&data), None));
    }
    if !power::on_ac() {
        return Ok((
            Vec::new(),
            Some("Text matches · visual search is paused on battery"),
        ));
    }
    if ![models::SIGLIP_TEXT, models::SIGLIP_TOKENIZER]
        .iter()
        .all(|name| settings.models.join(name).is_file())
    {
        return Ok((
            Vec::new(),
            Some("Text matches · visual search model is not installed"),
        ));
    }
    match pipeline::text_embedding(query) {
        Ok(data) => {
            db.execute(
                "INSERT INTO gallery_searches VALUES (?, unixepoch(), ?, ?)
                 ON CONFLICT(query) DO UPDATE SET model=excluded.model, embedding=excluded.embedding",
                params![query, model_family(), index::bytes(&data)])?;
            Ok((data, None))
        }
        Err(error) => {
            eprintln!("Visual search: {error:#}");
            Ok((Vec::new(), Some("Text matches · visual search unavailable")))
        }
    }
}

fn list(settings: &Settings, db: &Connection, request: Request) -> Result<()> {
    let query: String = request.query.trim().chars().take(240).collect();
    if request.remember && !query.is_empty() && request.offset == 0 {
        db.execute(
            "INSERT INTO gallery_searches(query,used) VALUES (?,unixepoch())
                    ON CONFLICT(query) DO UPDATE SET used=excluded.used, query=excluded.query",
            [&query],
        )?;
    }
    let (embedding, status) = if request.semantic && !query.is_empty() {
        query_embedding(settings, db, &query)?
    } else {
        (Vec::new(), None)
    };
    if request.remember && request.offset == 0 {
        db.execute(
            "DELETE FROM gallery_searches WHERE query NOT IN
                    (SELECT query FROM gallery_searches ORDER BY used DESC, rowid DESC LIMIT 32)",
            [],
        )?;
    }
    let history = if request.offset == 0 {
        db.prepare("SELECT query FROM gallery_searches ORDER BY used DESC,rowid DESC LIMIT 10")?
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?
    } else {
        Vec::new()
    };
    let lower = query.to_lowercase();
    let terms: Vec<_> = words(&lower).take(24).collect();
    let mut images = Vec::new();
    let mut indexed = HashSet::new();
    let mut statement = db.prepare(
        "SELECT id,destination,sha256,category,rating,width,height,desktop,
         coalesce(json_extract(metadata,'$.description.subject'),''),
         coalesce(json_extract(metadata,'$.description.setting'),''),
         coalesce(json_extract(metadata,'$.description.mood'),''),
         coalesce(json_extract(metadata,'$.anime.tags.character'),''),
         coalesce(json_extract(metadata,'$.anime.tags.copyright'),'')
         FROM images WHERE state='ready' ORDER BY id DESC",
    )?;
    let mut rows = statement.query([])?;
    while let Some(row) = rows.next()? {
        let path = PathBuf::from(row.get::<_, String>(1)?);
        if !path.is_file() {
            continue;
        }
        let id = row.get(0)?;
        let sha: String = row.get(2)?;
        let Some(mut image) = Image::new(&settings.stash, path, Some(id), Some(&sha)) else {
            continue;
        };
        indexed.insert(image.path.clone());
        image.card.category = row.get(3)?;
        image.card.rating = row.get(4)?;
        image.card.width = row.get(5)?;
        image.card.height = row.get(6)?;
        image.card.copyable = row.get(7)?;
        if !terms.is_empty() {
            for col in 8..=10 {
                let term: String = row.get(col)?;
                image.keywords.push(' ');
                image.keywords.push_str(&term.replace('_', " "));
            }
            for col in 11..=12 {
                let tags: String = row.get(col)?;
                if let Ok(tags) = serde_json::from_str::<BTreeMap<String, f32>>(&tags) {
                    for (key, score) in tags {
                        if score >= 0.35 {
                            image.keywords.push(' ');
                            image.keywords.push_str(&key.replace('_', " "));
                        }
                    }
                }
            }
        }
        images.push(image);
    }
    if request.sensitive {
        images.extend(unmanaged(&settings.stash, &indexed));
    }
    let favorites = db
        .prepare("SELECT identity FROM gallery_favorites")?
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<HashSet<_>>>()?;
    let mut vectors = db.prepare(
        "SELECT embedding FROM images WHERE id=? AND (embedding_model=? OR embedding_model GLOB ?)",
    )?;
    let family_pattern = format!("{}-prompts[0-9]*", model_family());
    let mut albums = BTreeMap::<String, usize>::new();
    let mut results = Vec::new();
    for mut image in images {
        if !request.sensitive && image.card.rating != "safe" {
            continue;
        }
        image.card.favorite = favorites.contains(&image.identity);
        if request.favorites && !image.card.favorite {
            continue;
        }
        *albums.entry(image.card.album.clone()).or_default() += 1;
        if !request.album.is_empty() && request.album != image.card.album {
            continue;
        }
        let text = lexical(&terms, &image);
        let visual = if !embedding.is_empty()
            && let Some(id) = image.id
        {
            let data: Option<Vec<u8>> = vectors
                .query_row(params![id, model_family(), family_pattern], |row| {
                    row.get(0)
                })
                .optional()?
                .flatten();
            data.map_or(0.0, |data| cosine(&embedding, &index::vector(&data)))
        } else {
            0.0
        };
        if terms.is_empty() || text > 0.0 || visual > 0.045 {
            results.push((text + visual, image));
        }
    }
    if !terms.is_empty() {
        results.sort_by(|a, b| b.0.total_cmp(&a.0));
    }
    let count = results.len();
    let mut albums: Vec<_> = albums.into_iter().collect();
    albums.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    let cache = thumb_cache();
    let cards: Vec<_> = results
        .into_iter()
        .skip(request.offset)
        .take(PAGE_SIZE)
        .map(|(_, mut image)| {
            image.card.thumb = image.thumb_path(&cache).filter(|path| path.is_file());
            image.card
        })
        .collect();
    println!(
        "{}",
        serde_json::json!({"items":cards,"albums":albums,"count":count,
        "more":request.offset.saturating_add(cards.len()) < count,"history":history,"status":status})
    );
    Ok(())
}

fn cosine(a: &[f32], b: &[f32]) -> f32 {
    if a.len() != b.len() {
        return 0.0;
    }
    let (dot, aa, bb) = a
        .iter()
        .zip(b)
        .fold((0.0, 0.0, 0.0), |(dot, aa, bb), (x, y)| {
            (dot + x * y, aa + x * x, bb + y * y)
        });
    if aa > 0.0 && bb > 0.0 {
        dot / (aa * bb).sqrt()
    } else {
        0.0
    }
}

fn resolve(settings: &Settings, db: &Connection, key: &str) -> Result<Image> {
    let (path, id, sha) = if let Some(relative) = key.strip_prefix("file:") {
        let relative = Path::new(relative);
        ensure!(
            relative
                .components()
                .all(|part| matches!(part, Component::Normal(_))),
            "invalid Stash path"
        );
        (settings.stash.join(relative), None, None)
    } else {
        let id: i64 = key.parse()?;
        let (path, sha): (String, String) = db.query_row(
            "SELECT destination,sha256 FROM images WHERE id=? AND state='ready'",
            [id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        (PathBuf::from(path), Some(id), Some(sha))
    };
    let canonical = path.canonicalize()?;
    ensure!(
        canonical == path
            && canonical.starts_with(&settings.stash)
            && canonical.is_file()
            && supported(&path),
        "image is outside the Stash or no longer available"
    );
    Image::new(&settings.stash, path, id, sha.as_deref()).context("invalid image")
}

fn thumbnails(settings: &Settings, db: &Connection, keys: &[String]) -> Result<()> {
    let cache = thumb_cache();
    fs::create_dir_all(&cache)?;
    for key in keys.iter().take(12) {
        let outcome = (|| -> Result<PathBuf> {
            let item = resolve(settings, db, key)?;
            let thumb = item
                .thumb_path(&cache)
                .context("could not identify thumbnail")?;
            if !thumb.is_file() {
                let draft = tempfile::Builder::new()
                    .suffix(".jpg")
                    .tempfile_in(&cache)?;
                if item.id.is_some() {
                    ensure!(
                        files::digest(&item.path)? == item.identity,
                        "the saved image has changed"
                    );
                }
                let input = files::open(&item.path)?;
                let extension = item
                    .path
                    .extension()
                    .and_then(|value| value.to_str())
                    .context("missing format")?;
                let status = Command::new("magick")
                    .args([
                        "-limit", "thread", "1", "-limit", "time", "5", "-limit", "memory",
                        "96MiB", "-limit", "map", "192MiB", "-limit", "disk", "384MiB", "-limit",
                        "width", "24000", "-limit", "height", "24000",
                    ])
                    .arg(format!("{extension}:-[0]"))
                    .args([
                        "-auto-orient",
                        "-thumbnail",
                        THUMB_SIZE,
                        "-background",
                        "white",
                        "-alpha",
                        "remove",
                        "-strip",
                        "-quality",
                        "80",
                    ])
                    .arg(draft.path())
                    .stdin(input)
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()?;
                ensure!(
                    status.success() && draft.as_file().metadata()?.len() > 0,
                    "thumbnail generation failed"
                );
                draft.persist(thumb.clone())?;
            }
            Ok(thumb)
        })();
        println!(
            "{}",
            serde_json::json!({ "key": key, "path": outcome.ok() })
        );
    }
    Ok(())
}

pub fn run(settings: &mut Settings, args: &[String]) -> Result<()> {
    if settings.stash.exists() {
        settings.stash = settings.stash.canonicalize()?;
    }
    let db = index::open(&settings.database)?;
    prepare_db(&db)?;
    match args {
        [action, query] if action == "list" => list(settings, &db, serde_json::from_str(query)?),
        [action, keys @ ..] if action == "thumbs" => thumbnails(settings, &db, keys),
        [action, key] => {
            let _lock = settings.lock()?;
            let item = resolve(settings, &db, key)?;
            match action.as_str() {
                "favorite" => {
                    if db.execute(
                        "DELETE FROM gallery_favorites WHERE identity=?",
                        [&item.identity],
                    )? == 0
                    {
                        db.execute("INSERT INTO gallery_favorites VALUES (?)", [&item.identity])?;
                    }
                }
                "trash" => {
                    if item.id.is_some() {
                        ensure!(
                            files::digest(&item.path)? == item.identity,
                            "the saved image has changed"
                        );
                    }
                    ensure!(
                        Command::new("gio")
                            .args(["trash", "--"])
                            .arg(&item.path)
                            .status()?
                            .success(),
                        "could not move the image to Trash"
                    );
                }
                "copy" => {
                    let id = item
                        .id
                        .context("import the image before copying it to Doty")?;
                    let path = index::copy_to_doty(
                        &db,
                        id,
                        &wabi::dotfiles_dir().join("modules/backgrounds"),
                    )?;
                    println!("{}", path.display());
                }
                _ => anyhow::bail!("unknown gallery action"),
            }
            Ok(())
        }
        _ => anyhow::bail!("invalid gallery arguments"),
    }
}
