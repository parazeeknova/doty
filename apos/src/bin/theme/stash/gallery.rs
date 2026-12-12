use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, mpsc};
use std::time::{Duration, UNIX_EPOCH};

use anyhow::{Context, Result, ensure};
use apos::wallpaper::personal_wallpapers_dir;
use notify::event::{AccessKind, AccessMode, ModifyKind};
use notify::{Event, EventKind, RecursiveMode, Watcher};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{Settings, files, index, models, pipeline, power};

const PAGE_SIZE: usize = 72;
const THUMB_SIZE: &str = "360x360>";
const APOS_ALBUM: &str = "Apostrophe Wallpapers";

#[derive(Default, Deserialize)]
#[serde(default)]
struct Request {
    query: String,
    album: String,
    sensitive: bool,
    nsfw: bool,
    unrated: bool,
    favorites: bool,
    avatars: bool,
    semantic: bool,
    remember: bool,
    offset: usize,
    limit: Option<usize>,
}

impl Request {
    fn shows_rating(&self, rating: &str) -> bool {
        match rating {
            "safe" => true,
            "sensitive" => self.nsfw || self.sensitive,
            _ => self.unrated || self.sensitive,
        }
    }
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
    in_apos: bool,
    personal_copyable: bool,
    in_personal: bool,
    thumb: Option<PathBuf>,
}

#[derive(Serialize)]
struct GalleryItem {
    #[serde(flatten)]
    card: Card,
    path: PathBuf,
}

struct Image {
    card: Card,
    path: PathBuf,
    identity: String,
    keywords: String,
    id: Option<i64>,
    added: (i64, i64),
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
                in_apos: false,
                personal_copyable: false,
                in_personal: false,
                thumb: None,
            },
            path,
            identity,
            keywords,
            id,
            added: (0, 0),
        })
    }

    fn apos(root: &Path, path: PathBuf, identity: String) -> Option<Self> {
        let key = format!("apos:{}", path.file_name()?.to_str()?);
        let mut image = Self::new(root, path, None, Some(&identity))?;
        image.card.key = key;
        image.card.album = APOS_ALBUM.into();
        image.card.category = APOS_ALBUM.into();
        image.card.rating = "safe".into();
        image.card.in_apos = true;
        image.keywords.push_str(" apos wallpaper");
        Some(image)
    }

    fn fill_dimensions(&mut self, db: &Connection) -> Result<()> {
        if self.card.width == 0 || self.card.height == 0 {
            (self.card.width, self.card.height) = cached_dimensions(db, &self.path)?;
        }
        Ok(())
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
        let hash = apos::wallpaper::models::sha256_hex(hash.finalize().into());
        Some(cache.join(format!("{hash}.jpg")))
    }
}

fn thumb_cache() -> PathBuf {
    apos::wallpaper::thumbnail_cache().join("stash-gallery")
}

fn prepare_db(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS gallery_favorites (identity TEXT PRIMARY KEY);
         CREATE TABLE IF NOT EXISTS gallery_searches (
             query TEXT PRIMARY KEY COLLATE NOCASE, used INTEGER NOT NULL,
             model TEXT, embedding BLOB
         );
         CREATE TABLE IF NOT EXISTS gallery_file_hashes (
             path TEXT PRIMARY KEY, revision TEXT NOT NULL, sha256 TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS gallery_dimensions (
             path TEXT PRIMARY KEY, revision TEXT NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL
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

fn apos_root() -> PathBuf {
    apos::dotfiles_dir().join("modules/backgrounds")
}

fn apos_format(path: &Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| {
            matches!(
                extension.to_ascii_lowercase().as_str(),
                "jpg" | "jpeg" | "png" | "webp" | "gif"
            )
        })
}

fn file_revision(path: &Path) -> Result<String> {
    let metadata = fs::symlink_metadata(path)?;
    ensure!(metadata.is_file(), "expected a regular file");
    Ok(format!(
        "{}:{}:{}:{}:{}:{}:{}",
        metadata.dev(),
        metadata.ino(),
        metadata.len(),
        metadata.mtime(),
        metadata.mtime_nsec(),
        metadata.ctime(),
        metadata.ctime_nsec()
    ))
}

fn cached_digest(db: &Connection, path: &Path) -> Result<String> {
    let revision = file_revision(path)?;
    if let Some(hash) = db
        .query_row(
            "SELECT sha256 FROM gallery_file_hashes WHERE path=? AND revision=?",
            params![path.to_str(), revision],
            |row| row.get(0),
        )
        .optional()?
    {
        return Ok(hash);
    }
    let hash = files::digest(path)?;
    db.execute(
        "INSERT OR REPLACE INTO gallery_file_hashes VALUES (?,?,?)",
        params![path.to_str(), revision, hash],
    )?;
    Ok(hash)
}

fn cached_dimensions(db: &Connection, path: &Path) -> Result<(u32, u32)> {
    let Ok(revision) = file_revision(path) else {
        return Ok((0, 0));
    };
    if let Some(dimensions) = db
        .query_row(
            "SELECT width,height FROM gallery_dimensions WHERE path=? AND revision=?",
            params![path.to_str(), revision],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?
    {
        return Ok(dimensions);
    }
    let dimensions = read_dimensions(path).unwrap_or_default();
    db.execute(
        "INSERT OR REPLACE INTO gallery_dimensions VALUES (?,?,?,?)",
        params![path.to_str(), revision, dimensions.0, dimensions.1],
    )?;
    Ok(dimensions)
}

fn read_dimensions(path: &Path) -> Option<(u32, u32)> {
    let extension = path.extension()?.to_str()?;
    let output = Command::new("magick")
        .args([
            "identify",
            "-ping",
            "-limit",
            "thread",
            "1",
            "-limit",
            "time",
            "5",
            "-format",
            "%w %h %[orientation]",
        ])
        .arg(format!("{extension}:-[0]"))
        .stdin(files::open(path).ok()?)
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = std::str::from_utf8(&output.stdout).ok()?;
    let mut fields = text.split_ascii_whitespace();
    let width = fields.next()?.parse().ok()?;
    let height = fields.next()?.parse().ok()?;
    match fields.next() {
        Some("LeftTop" | "RightTop" | "RightBottom" | "LeftBottom") => Some((height, width)),
        _ => Some((width, height)),
    }
}

fn library_images(db: &Connection, directory: &Path) -> (BTreeMap<String, Image>, HashSet<u64>) {
    let mut by_hash = BTreeMap::new();
    let mut sizes = HashSet::new();
    let Ok(root) = directory.canonicalize() else {
        return (by_hash, sizes);
    };
    let Ok(entries) = fs::read_dir(&root) else {
        return (by_hash, sizes);
    };
    let mut paths: Vec<_> = entries
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| apos_format(path))
        .collect();
    paths.sort_unstable();
    for path in paths {
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !metadata.is_file() || path.to_str().is_none() {
            continue;
        }
        let Ok(hash) = cached_digest(db, &path) else {
            continue;
        };
        sizes.insert(metadata.len());
        if !by_hash.contains_key(&hash)
            && let Some(mut image) = Image::apos(&root, path, hash.clone())
        {
            image.added = (metadata.ctime(), metadata.ctime_nsec());
            by_hash.insert(hash, image);
        }
    }
    (by_hash, sizes)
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
                && let Ok(metadata) = entry.metadata()
                && let Some(mut image) = Image::new(root, path, None, None)
            {
                image.added = (metadata.ctime(), metadata.ctime_nsec());
                if image.path.strip_prefix(root).is_ok_and(|relative| {
                    relative
                        .iter()
                        .any(|part| part.eq_ignore_ascii_case("NSFW"))
                }) {
                    image.card.rating = "sensitive".into();
                }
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
    let mut statement = db.prepare(&format!(
        "SELECT id,destination,sha256,category,rating,width,height,desktop,
         coalesce(json_extract(metadata,'$.description.subject'),''),
         coalesce(json_extract(metadata,'$.description.setting'),''),
         coalesce(json_extract(metadata,'$.description.mood'),''),
         coalesce(json_extract(metadata,'$.anime.tags.character'),''),
         coalesce(json_extract(metadata,'$.anime.tags.copyright'),''),
         coalesce(json_extract(metadata,'$.identity.franchise'),''),
         coalesce(json_extract(metadata,'$.identity.character'),''),
         coalesce(json_extract(metadata,'$.wallhaven.title'),''),
         coalesce(json_extract(metadata,'$.wallhaven.tags'),'[]'),
         coalesce({}, 0)
         FROM images WHERE state='ready' ORDER BY id DESC",
        index::PERSONAL_COPY_ELIGIBLE
    ))?;
    let (personal, _) = library_images(db, &personal_wallpapers_dir());
    let mut rows = statement.query([])?;
    while let Some(row) = rows.next()? {
        let path = PathBuf::from(row.get::<_, String>(1)?);
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !metadata.is_file() {
            continue;
        }
        let id = row.get(0)?;
        let sha: String = row.get(2)?;
        let Some(mut image) = Image::new(&settings.stash, path, Some(id), Some(&sha)) else {
            continue;
        };
        indexed.insert(image.path.clone());
        image.added = (metadata.ctime(), metadata.ctime_nsec());
        image.card.category = row.get(3)?;
        image.card.rating = row.get(4)?;
        image.card.width = row.get(5)?;
        image.card.height = row.get(6)?;
        image.card.copyable = row.get(7)?;
        image.card.personal_copyable = row.get(17)?;
        image.card.in_personal = personal.contains_key(&image.identity);
        if !terms.is_empty() {
            for col in [8, 9, 10, 13, 14, 15] {
                let term: String = row.get(col)?;
                image.keywords.push(' ');
                image.keywords.push_str(&term.replace('_', " "));
            }
            let source_tags: String = row.get(16)?;
            for tag in serde_json::from_str::<Vec<String>>(&source_tags)? {
                image.keywords.push(' ');
                image.keywords.push_str(&tag);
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
    let (apos_map, apos_sizes) = library_images(db, &apos_root());
    let mut matched = HashSet::new();
    images.retain_mut(|image| {
        let Some(copy) = apos_map.get(&image.identity) else {
            return true;
        };
        if !matched.insert(image.identity.clone()) {
            return false;
        }
        image.card.in_apos = true;
        image.card.copyable = false;
        image.keywords.push(' ');
        image.keywords.push_str(&copy.keywords);
        true
    });
    if request.shows_rating("sensitive") || request.shows_rating("uncertain") {
        images.extend(
            unmanaged(&settings.stash, &indexed)
                .into_iter()
                .filter(|image| {
                    !(fs::metadata(&image.path)
                        .is_ok_and(|metadata| apos_sizes.contains(&metadata.len()))
                        && cached_digest(db, &image.path)
                            .is_ok_and(|hash| apos_map.contains_key(&hash)))
                }),
        );
    }
    let mut remaining: Vec<_> = apos_map
        .into_values()
        .filter(|image| !matched.contains(&image.identity))
        .collect();
    remaining.sort_unstable_by(|a, b| a.path.cmp(&b.path));
    images.extend(remaining);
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
    let mut total = 0;
    for mut image in images {
        if !request.shows_rating(&image.card.rating) {
            continue;
        }
        total += 1;
        image.card.favorite = favorites.contains(&image.identity);
        if request.favorites && !image.card.favorite {
            continue;
        }
        if request.avatars {
            image.fill_dimensions(db)?;
            if image.card.width == 0 || image.card.width > image.card.height {
                continue;
            }
        }
        *albums.entry(image.card.album.clone()).or_default() += 1;
        if image.card.in_apos && image.card.album != APOS_ALBUM {
            *albums.entry(APOS_ALBUM.into()).or_default() += 1;
        }
        if !request.album.is_empty()
            && request.album != image.card.album
            && !(request.album == APOS_ALBUM && image.card.in_apos)
        {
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
    // A search can spend time reading metadata after the initial directory scan.
    results.retain(|(_, image)| source_exists(&image.path));
    results.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| b.1.added.cmp(&a.1.added)));
    let count = results.len();
    let mut albums: Vec<_> = albums.into_iter().collect();
    albums.sort_by(|a, b| {
        (b.0 == APOS_ALBUM)
            .cmp(&(a.0 == APOS_ALBUM))
            .then_with(|| b.1.cmp(&a.1))
            .then_with(|| a.0.cmp(&b.0))
    });
    let cache = thumb_cache();
    let cards: Vec<_> = results
        .into_iter()
        .skip(request.offset)
        .take(request.limit.unwrap_or(PAGE_SIZE).max(PAGE_SIZE))
        .map(|(_, mut image)| {
            if !request.avatars {
                image.fill_dimensions(db)?;
            }
            image.card.thumb = image.thumb_path(&cache).filter(|path| path.is_file());
            Ok(GalleryItem {
                card: image.card,
                path: image.path,
            })
        })
        .collect::<Result<_>>()?;
    println!(
        "{}",
        serde_json::json!({"items":cards,"albums":albums,"count":count,"total":total,"review":true,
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

fn indexed_assets(db: &Connection) -> Result<Vec<(i64, String, String, String)>> {
    // WAL writes also come from search history and thumbnail metadata. Only
    // a change to published assets should refresh the gallery.
    Ok(db
        .prepare("SELECT id,destination,sha256,rating FROM images WHERE state='ready' ORDER BY id")?
        .query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })?
        .collect::<rusqlite::Result<_>>()?)
}

fn watch_gallery(settings: &Settings, db: &Connection) -> Result<()> {
    let state = settings
        .database
        .parent()
        .context("missing state directory")?
        .canonicalize()?;
    let database = state.join(
        settings
            .database
            .file_name()
            .context("missing index name")?,
    );
    let wal = database.with_extension("sqlite3-wal");
    let stash = &settings.stash;
    let apos_dir = apos_root();
    let apos_dir = apos_dir.canonicalize().unwrap_or(apos_dir);
    let personal = personal_wallpapers_dir();
    let personal = personal.canonicalize().unwrap_or(personal);
    let (sender, receiver) = mpsc::channel();
    let mut watcher = notify::recommended_watcher({
        let roots = [stash.clone(), apos_dir.clone(), personal.clone()];
        move |event: notify::Result<Event>| {
            let changes = match event {
                Ok(event) if !event.need_rescan() => {
                    let structure = matches!(
                        event.kind,
                        EventKind::Create(_)
                            | EventKind::Remove(_)
                            | EventKind::Modify(ModifyKind::Name(_))
                    );
                    let written = matches!(
                        event.kind,
                        EventKind::Access(AccessKind::Close(AccessMode::Write))
                    );
                    let assets = event.paths.iter().any(|path| {
                        roots.iter().any(|root| {
                            path.starts_with(root) && (structure || written && supported(path))
                                || structure && root.starts_with(path)
                        })
                    });
                    let index = (structure
                        || matches!(event.kind, EventKind::Modify(ModifyKind::Data(_))))
                        && event
                            .paths
                            .iter()
                            .any(|path| path == &database || path == &wal);
                    (assets, index)
                }
                _ => (true, true),
            };
            if changes.0 || changes.1 {
                let _ = sender.send(changes);
            }
        }
    })?;

    // Include each root's parent so a Stash or backgrounds directory that
    // appears while the popup is open can be watched as well.
    let mut watched = BTreeMap::new();
    let refresh_watches = |watcher: &mut notify::RecommendedWatcher,
                           watched: &mut BTreeMap<PathBuf, (RecursiveMode, u64, u64)>|
     -> Result<()> {
        let mut desired = BTreeMap::from([(state.clone(), RecursiveMode::NonRecursive)]);
        for (root, mode) in [
            (apos_dir.as_path(), RecursiveMode::NonRecursive),
            (personal.as_path(), RecursiveMode::NonRecursive),
            (stash.as_path(), RecursiveMode::Recursive),
        ] {
            if let Some(parent) = root.ancestors().skip(1).find(|path| path.is_dir()) {
                desired
                    .entry(parent.to_owned())
                    .or_insert(RecursiveMode::NonRecursive);
            }
            if root.is_dir() {
                desired.insert(root.to_owned(), mode);
            }
        }
        let mut next = BTreeMap::new();
        for (path, mode) in desired {
            let metadata = fs::metadata(&path)?;
            let watch = (mode, metadata.dev(), metadata.ino());
            if watched.remove(&path).as_ref() != Some(&watch) {
                let _ = watcher.unwatch(&path);
                watcher.watch(&path, mode)?;
            }
            next.insert(path, watch);
        }
        for path in watched.keys() {
            let _ = watcher.unwatch(path);
        }
        *watched = next;
        Ok(())
    };
    refresh_watches(&mut watcher, &mut watched)?;
    let mut indexed = indexed_assets(db)?;
    let mut output = io::stdout().lock();
    // Reconcile the list after the watches are installed, including on restart.
    writeln!(output, "changed")?;
    output.flush()?;
    loop {
        let (mut assets, mut index) = receiver.recv()?;
        std::thread::sleep(Duration::from_millis(80));
        for (files, database) in receiver.try_iter() {
            assets |= files;
            index |= database;
        }
        if assets {
            refresh_watches(&mut watcher, &mut watched)?;
        }
        let changed = if index {
            let latest = indexed_assets(db)?;
            let changed = indexed != latest;
            indexed = latest;
            changed
        } else {
            false
        };
        if assets || changed {
            writeln!(output, "changed")?;
            output.flush()?;
        }
    }
}

fn resolve(settings: &Settings, db: &Connection, key: &str) -> Result<Image> {
    if let Some(name) = key.strip_prefix("apos:") {
        let name = Path::new(name);
        ensure!(
            matches!(name.components().next(), Some(Component::Normal(_)))
                && name.components().count() == 1,
            "invalid Apostrophe wallpaper path"
        );
        let root = apos_root().canonicalize()?;
        let path = root.join(name);
        ensure!(
            apos_format(&path),
            "unsupported Apostrophe wallpaper format"
        );
        let hash = cached_digest(db, &path)?;
        return Image::apos(&root, path, hash).context("invalid Apostrophe wallpaper");
    }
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

fn source_exists(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|metadata| metadata.is_file())
}

fn source_missing(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<io::Error>()
        .is_some_and(|error| error.kind() == io::ErrorKind::NotFound)
        || matches!(
            error.downcast_ref::<rusqlite::Error>(),
            Some(rusqlite::Error::QueryReturnedNoRows)
        )
}

fn generate_thumbnail(
    path: &Path,
    thumb: &Path,
    cache: &Path,
    verify_sha: Option<&str>,
) -> Result<PathBuf> {
    if thumb.is_file() {
        return Ok(thumb.to_path_buf());
    }
    if let Some(expected_sha) = verify_sha {
        ensure!(
            files::digest(path)? == expected_sha,
            "the saved image has changed"
        );
    }
    let draft = tempfile::Builder::new().suffix(".jpg").tempfile_in(cache)?;
    let input = files::open(path)?;
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .context("missing format")?;
    let status = Command::new("magick")
        .args([
            "-limit",
            "thread",
            "2",
            "-limit",
            "time",
            "15",
            "-limit",
            "memory",
            "512MiB",
            "-limit",
            "map",
            "1GiB",
            "-limit",
            "disk",
            "2GiB",
            "-limit",
            "width",
            "24000",
            "-limit",
            "height",
            "24000",
            // Downsample large JPEGs during decoding, before allocating the pixel cache.
            "-define",
            "jpeg:size=720x720",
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
    if let Err(error) = draft.persist_noclobber(thumb) {
        if thumb.is_file() {
            return Ok(thumb.to_path_buf());
        }
        return Err(error.error.into());
    }
    Ok(thumb.to_path_buf())
}

fn thumbnails(settings: &Settings, db: &Connection, keys: &[String]) -> Result<()> {
    let cache = thumb_cache();
    fs::create_dir_all(&cache)?;
    let stdout = Mutex::new(io::stdout());
    let emit = |key: &str, path: Option<&Path>, missing: bool| {
        if let Ok(mut out) = stdout.lock() {
            let _ = writeln!(
                out,
                "{}",
                serde_json::json!({ "key": key, "path": path, "missing": missing })
            );
            let _ = out.flush();
        }
    };

    let mut pending = Vec::new();
    for key in keys.iter().take(16) {
        let item = match resolve(settings, db, key) {
            Ok(item) => item,
            Err(error) => {
                emit(key, None, source_missing(&error));
                continue;
            }
        };
        let Some(thumb) = item.thumb_path(&cache) else {
            emit(key, None, !source_exists(&item.path));
            continue;
        };
        if thumb.is_file() {
            emit(key, Some(&thumb), false);
            continue;
        }
        let verify_sha = if item.id.is_some() {
            if cached_digest(db, &item.path).ok().as_deref() == Some(item.identity.as_str()) {
                None
            } else {
                Some(item.identity)
            }
        } else {
            None
        };
        pending.push((key.as_str(), item.path, thumb, verify_sha));
    }

    if pending.is_empty() {
        return Ok(());
    }

    let workers = std::thread::available_parallelism()
        .map_or(4, |count| count.get().clamp(2, 6))
        .min(pending.len());
    let next = std::sync::atomic::AtomicUsize::new(0);
    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                loop {
                    let index = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    let Some((key, path, thumb, verify_sha)) = pending.get(index) else {
                        break;
                    };
                    let outcome =
                        generate_thumbnail(path, thumb, &cache, verify_sha.as_deref()).ok();
                    let missing = !source_exists(path);
                    emit(key, outcome.as_deref().filter(|_| !missing), missing);
                }
            });
        }
    });
    Ok(())
}

fn apply_wallpaper(settings: &Settings, db: &Connection, item: &Image) -> Result<PathBuf> {
    let path = {
        let _lock = settings.lock()?;
        if item.card.in_apos {
            item.path.clone()
        } else {
            let id = item
                .id
                .context("import the image before setting it as wallpaper")?;
            let (personal, _) = library_images(db, &personal_wallpapers_dir());
            let (apos_map, _) = library_images(db, &apos_root());
            if let Some(copy) = personal
                .get(&item.identity)
                .or_else(|| apos_map.get(&item.identity))
            {
                ensure!(
                    files::digest(&item.path)? == item.identity,
                    "the saved image has changed"
                );
                let eligible: bool = db.query_row(
                    "SELECT rating = 'safe' FROM images WHERE id=? AND state='ready'",
                    [id],
                    |row| row.get(0),
                )?;
                ensure!(eligible, "only safe images can be selected from Stash");
                copy.path.clone()
            } else {
                index::copy_to_apos(db, id, &apos_root())?
            }
        }
    };
    let status = Command::new(apos::dotfiles_dir().join("modules/scripts/set_wallpaper"))
        .arg("--commit")
        .arg(&path)
        .status()
        .context("could not launch the wallpaper setter")?;
    ensure!(status.success(), "wallpaper setter failed");

    let config = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| apos::home_dir().join(".config"));
    let watcher = config.join("quickshell/wallpaper_switcher/wallpaper_thumb_watcher");
    if let Err(error) = Command::new(watcher)
        .args(["--once", "--no-clean"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        eprintln!("Could not start the wallpaper watcher: {error}");
    }
    Ok(path)
}

fn trash_item(settings: &Settings, db: &Connection, key: &str) -> Result<bool> {
    let item = match resolve(settings, db, key) {
        Ok(item) => item,
        Err(error) if source_missing(&error) => return Ok(false),
        Err(error) => return Err(error),
    };
    if item.id.is_some() {
        let hash = match files::digest(&item.path) {
            Ok(hash) => hash,
            Err(error) if source_missing(&error) => return Ok(false),
            Err(error) => return Err(error),
        };
        ensure!(hash == item.identity, "the saved image has changed");
    }
    index::trash_file(&item.path)?;
    if let Some(id) = item.id {
        index::mark_trashed(db, id)?;
    }
    Ok(true)
}

pub fn run(settings: &mut Settings, args: &[String]) -> Result<()> {
    if settings.stash.exists() {
        settings.stash = settings.stash.canonicalize()?;
    }
    let db = index::open(&settings.database)?;
    prepare_db(&db)?;
    match args {
        [action] if action == "watch" => watch_gallery(settings, &db),
        [action, query] if action == "list" => list(settings, &db, serde_json::from_str(query)?),
        [action, keys @ ..] if action == "thumbs" => thumbnails(settings, &db, keys),
        [action, key] if action == "set" => {
            let item = resolve(settings, &db, key)?;
            let path = apply_wallpaper(settings, &db, &item)?;
            println!("{}", path.display());
            Ok(())
        }
        [action, key] => {
            let _lock = settings.lock()?;
            if let Ok(id) = key.parse() {
                index::recover_rating_move(&db, id)?;
            }
            if action == "trash" {
                if !trash_item(settings, &db, key)? {
                    println!("already-missing");
                }
                return Ok(());
            }
            let item = resolve(settings, &db, key)?;
            match action.as_str() {
                "mark-safe" | "mark-nsfw" => {
                    let id = item
                        .id
                        .context("import the image before reviewing its rating")?;
                    let rating = if action == "mark-safe" {
                        "safe"
                    } else {
                        "sensitive"
                    };
                    index::confirm_rating(&db, &settings.stash, id, rating)?;
                }
                "favorite" => {
                    if db.execute(
                        "DELETE FROM gallery_favorites WHERE identity=?",
                        [&item.identity],
                    )? == 0
                    {
                        db.execute("INSERT INTO gallery_favorites VALUES (?)", [&item.identity])?;
                    }
                }
                "copy" => {
                    let id = item
                        .id
                        .context("import the image before copying it to the wallpaper folder")?;
                    let path = index::copy_to_personal_wallpapers(&db, id)?;
                    println!("{}", path.display());
                }
                _ => anyhow::bail!("unknown gallery action"),
            }
            Ok(())
        }
        _ => anyhow::bail!("invalid gallery arguments"),
    }
}
