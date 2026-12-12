use std::ffi::{OsStr, OsString};
use std::fs;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Value, json};

use crate::duplicates::{Fingerprint, Kind, Match};
use crate::files::{ImageInfo, copy_verified, digest, move_verified};
use crate::identity::{Identity, Origin};
use crate::models;
use crate::policy::{Classification, General, Route};

pub fn open(path: &Path) -> Result<Connection> {
    fs::create_dir_all(path.parent().context("missing database directory")?)?;
    let db = Connection::open(path)?;
    db.busy_timeout(Duration::from_secs(5))?;
    db.execute_batch(
        "
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = FULL;
        CREATE TABLE IF NOT EXISTS images (
            id INTEGER PRIMARY KEY,
            sha256 TEXT NOT NULL,
            original BLOB NOT NULL,
            destination TEXT NOT NULL,
            state TEXT NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            bytes INTEGER NOT NULL,
            modified INTEGER,
            format TEXT NOT NULL,
            category TEXT NOT NULL,
            rating TEXT NOT NULL,
            desktop INTEGER NOT NULL,
            metadata TEXT NOT NULL,
            embedding BLOB,
            embedding_model TEXT,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );
        CREATE INDEX IF NOT EXISTS images_state_category ON images(state, category, desktop);
        CREATE INDEX IF NOT EXISTS images_hash ON images(sha256);
        CREATE UNIQUE INDEX IF NOT EXISTS images_destination ON images(destination)
            WHERE state IN ('ready', 'moving', 'undoing', 'requeueing');
        CREATE TABLE IF NOT EXISTS image_fingerprints (
            image_id INTEGER PRIMARY KEY REFERENCES images(id),
            data BLOB
        );
        CREATE TABLE IF NOT EXISTS pending_siglip (
            sha256 TEXT NOT NULL,
            model TEXT NOT NULL,
            scores TEXT NOT NULL,
            embedding BLOB NOT NULL,
            PRIMARY KEY (sha256, model)
        );
        CREATE TABLE IF NOT EXISTS confirmed_ratings (
            sha256 TEXT PRIMARY KEY,
            rating TEXT NOT NULL CHECK (rating IN ('safe','sensitive'))
        );
        CREATE TABLE IF NOT EXISTS rating_moves (
            image_id INTEGER PRIMARY KEY REFERENCES images(id),
            destination TEXT NOT NULL UNIQUE,
            rating TEXT NOT NULL CHECK (rating IN ('safe','sensitive')),
            directory TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS confirmed_identities (
            sha256 TEXT PRIMARY KEY,
            franchise TEXT NOT NULL,
            character TEXT
        );
        CREATE TABLE IF NOT EXISTS wallhaven_sources (
            sha256 TEXT PRIMARY KEY,
            metadata TEXT NOT NULL
        );
    ",
    )?;
    Ok(db)
}

pub fn save_wallhaven(db: &Connection, sha: &str, source: &crate::wallhaven::Source) -> Result<()> {
    db.execute(
        "INSERT INTO wallhaven_sources VALUES (?, ?) ON CONFLICT(sha256) DO NOTHING",
        params![sha, serde_json::to_string(source)?],
    )?;
    Ok(())
}

pub fn wallhaven(db: &Connection, sha: &str) -> Result<Option<crate::wallhaven::Source>> {
    let metadata: Option<String> = db
        .query_row(
            "SELECT metadata FROM wallhaven_sources WHERE sha256 = ?",
            [sha],
            |row| row.get(0),
        )
        .optional()?;
    Ok(metadata.as_deref().map(serde_json::from_str).transpose()?)
}

pub fn confirm_identity(db: &Connection, id: i64, identity: &Identity) -> Result<()> {
    let image = entry(db, id)?;
    ensure!(
        image.state == "ready" && digest(&image.destination)? == image.sha,
        "the saved image changed"
    );
    let transaction = db.unchecked_transaction()?;
    transaction.execute(
        "INSERT INTO confirmed_identities VALUES (?, ?, ?)
         ON CONFLICT(sha256) DO UPDATE SET franchise=excluded.franchise, character=excluded.character",
        params![image.sha, identity.franchise, identity.character],
    )?;
    transaction.execute(
        "UPDATE images SET metadata=json_set(metadata,'$.identity',json(?))
         WHERE sha256=? AND state='ready'",
        params![serde_json::to_string(identity)?, image.sha],
    )?;
    transaction.commit()?;
    Ok(())
}

pub fn confirmed_identity(db: &Connection, sha: &str) -> Result<Option<Identity>> {
    Ok(db
        .query_row(
            "SELECT franchise,character FROM confirmed_identities WHERE sha256=?",
            [sha],
            |row| {
                Ok(Identity {
                    franchise: row.get(0)?,
                    character: row.get(1)?,
                    origin: Origin::Confirmed,
                })
            },
        )
        .optional()?)
}

pub fn reference_identity(db: &Connection, target: &[f32], sha: &str) -> Result<Option<Identity>> {
    use std::collections::HashSet;
    let mut statement = db.prepare(
        "SELECT c.sha256,c.franchise,c.character,i.embedding FROM confirmed_identities c
         JOIN images i ON i.sha256=c.sha256
         WHERE i.state='ready' AND i.embedding_model GLOB ? AND c.sha256<>?
         ORDER BY i.id DESC",
    )?;
    let model = models::SIGLIP_VERSION.split("-prompts").next().unwrap();
    let mut rows = statement.query(params![format!("{model}-prompts[0-9]*"), sha])?;
    let norm = target.iter().map(|v| v * v).sum::<f32>().sqrt();
    if norm == 0.0 {
        return Ok(None);
    }
    let mut seen = HashSet::new();
    let mut matches = Vec::<(f32, String, Option<String>)>::new();
    while let Some(row) = rows.next()? {
        if !seen.insert(row.get::<_, String>(0)?) {
            continue;
        }
        let data = row.get::<_, Vec<u8>>(3)?;
        let embedding = vector(&data);
        if embedding.len() != target.len() {
            continue;
        }
        let other_norm = embedding.iter().map(|v| v * v).sum::<f32>().sqrt();
        if other_norm > 0.0 {
            let dot = target
                .iter()
                .zip(embedding)
                .map(|(a, b)| a * b)
                .sum::<f32>();
            matches.push((dot / (norm * other_norm), row.get(1)?, row.get(2)?));
        }
    }
    matches.sort_unstable_by(|a, b| b.0.total_cmp(&a.0));
    let [
        (best, franchise, character),
        (second, supporting, other_character),
        ..,
    ] = matches.as_slice()
    else {
        return Ok(None);
    };
    if best.is_nan()
        || *second < 0.90
        || franchise != supporting
        || matches
            .iter()
            .any(|(score, other, _)| other != franchise && second - score < 0.05)
    {
        return Ok(None);
    }
    Ok(Some(Identity {
        franchise: franchise.clone(),
        character: character.clone().filter(|_| character == other_character),
        origin: Origin::References,
    }))
}

pub fn confirmed_rating(db: &Connection, sha: &str) -> Result<Option<crate::policy::Rating>> {
    let rating: Option<String> = db
        .query_row(
            "SELECT rating FROM confirmed_ratings WHERE sha256=?",
            [sha],
            |row| row.get(0),
        )
        .optional()?;
    rating
        .map(|value| serde_json::from_value(json!(value)).map_err(Into::into))
        .transpose()
}

pub fn confirm_rating(db: &Connection, root: &Path, id: i64, rating: &str) -> Result<()> {
    let image = entry(db, id)?;
    ensure!(
        image.state == "ready" && digest(&image.destination)? == image.sha,
        "the saved image changed"
    );
    let relative = image.destination.strip_prefix(root)?;
    let mut directory: PathBuf = relative.parent().context("missing image folder")?.into();
    let suitability = directory
        .file_name()
        .filter(|name| {
            matches!(
                name.to_str(),
                Some("Avatars" | "Mobile" | "Portraits" | "Low-Resolution")
            )
        })
        .map(OsStr::to_owned);
    if suitability.is_some() {
        directory.pop();
    }
    if directory.ends_with("Unrated") || directory.ends_with("NSFW") {
        directory.pop();
    }
    if rating == "sensitive" {
        directory.push("NSFW");
    }
    if let Some(suitability) = suitability {
        directory.push(suitability);
    }

    let target = root.join(&directory);
    fs::create_dir_all(&target)?;
    ensure!(
        target.canonicalize()? == target,
        "stash directory contains a symlink"
    );
    let stem = relative
        .file_stem()
        .and_then(OsStr::to_str)
        .context("missing image name")?;
    let extension = relative
        .extension()
        .and_then(OsStr::to_str)
        .context("missing image extension")?;
    let mut destination = image.destination.clone();
    if image.destination.parent() != Some(&target) {
        for number in 0.. {
            let candidate = target.join(format!("{stem}{}.{extension}", collision_suffix(number)));
            let reserved: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM images WHERE destination = ?1
                    AND state IN ('ready','moving','undoing','requeueing')
                    UNION ALL SELECT 1 FROM rating_moves WHERE destination = ?1)",
                [candidate.to_str()],
                |row| row.get(0),
            )?;
            if !reserved {
                match candidate.symlink_metadata() {
                    Ok(_) => (),
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                        destination = candidate;
                        break;
                    }
                    Err(error) => return Err(error.into()),
                }
            }
        }
    }
    db.execute(
        "INSERT INTO rating_moves VALUES (?, ?, ?, ?)",
        params![id, destination.to_str(), rating, directory.to_str()],
    )?;
    finish_rating_move(db, id, &image, &destination, rating, &directory)
}

fn finish_rating_move(
    db: &Connection,
    id: i64,
    image: &Entry,
    destination: &Path,
    rating: &str,
    directory: &Path,
) -> Result<()> {
    if image.destination != destination
        && let Err(error) = move_verified(&image.destination, destination, &image.sha)
    {
        if digest(&image.destination).is_ok_and(|hash| hash == image.sha)
            && !digest(destination).is_ok_and(|hash| hash == image.sha)
        {
            db.execute("DELETE FROM rating_moves WHERE image_id = ?", [id])?;
        }
        return Err(error);
    }
    let transaction = db.unchecked_transaction()?;
    transaction.execute(
        "INSERT INTO confirmed_ratings VALUES (?, ?) ON CONFLICT(sha256) DO UPDATE SET rating=excluded.rating",
        params![image.sha, rating],
    )?;
    transaction.execute(
        "UPDATE images SET rating = ?1, destination = ?2,
         desktop = CASE WHEN ?1 = 'safe'
           AND json_extract(metadata,'$.route.suitability') = 'desktop'
           AND (json_extract(metadata,'$.route.review_reason') IS NULL
                OR json_extract(metadata,'$.route.review_reason') = 'uncertain content rating')
           AND format IN ('jpg','jpeg','png','webp') THEN 1 ELSE 0 END,
         metadata = json_set(metadata, '$.confirmed_rating', ?1, '$.route.rating', ?1,
           '$.route.directory', ?3, '$.route.review_reason',
           CASE WHEN json_extract(metadata,'$.route.review_reason') = 'uncertain content rating'
                THEN NULL ELSE json_extract(metadata,'$.route.review_reason') END)
         WHERE id = ?4 AND state = 'ready'",
        params![rating, destination.to_str(), directory.to_str(), id],
    )?;
    transaction.execute("DELETE FROM rating_moves WHERE image_id = ?", [id])?;
    transaction.commit()?;
    Ok(())
}

pub fn recover_rating_move(db: &Connection, id: i64) -> Result<()> {
    let pending = db
        .query_row(
            "SELECT destination, rating, directory FROM rating_moves WHERE image_id = ?",
            [id],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                ))
            },
        )
        .optional()?;
    if let Some((destination, rating, directory)) = pending {
        finish_rating_move(
            db,
            id,
            &entry(db, id)?,
            Path::new(&destination),
            &rating,
            Path::new(&directory),
        )?;
    }
    Ok(())
}

pub fn update_content_rating(db: &Connection, id: i64, rating: &str, score: f32) -> Result<()> {
    db.execute(
        "UPDATE images SET rating=?1,
         desktop = CASE WHEN ?1='safe'
           AND json_extract(metadata,'$.route.suitability')='desktop'
           AND (json_extract(metadata,'$.route.review_reason') IS NULL
                OR json_extract(metadata,'$.route.review_reason')='uncertain content rating')
           AND format IN ('jpg','jpeg','png','webp') THEN 1 ELSE 0 END,
         metadata=json_set(metadata,'$.marqo_nsfw',?2,'$.models.marqo',?3,'$.route.rating',?1)
         WHERE id=?4 AND state='ready' AND sha256 NOT IN (SELECT sha256 FROM confirmed_ratings)",
        params![rating, score, models::MARQO_VERSION, id],
    )?;
    Ok(())
}

pub(crate) fn bytes(vector: &[f32]) -> Vec<u8> {
    vector.iter().flat_map(|f| f.to_le_bytes()).collect()
}

pub(crate) fn vector(bytes: &[u8]) -> Vec<f32> {
    bytes
        .chunks_exact(4)
        .map(|v| f32::from_le_bytes([v[0], v[1], v[2], v[3]]))
        .collect()
}

pub fn cached(db: &Connection, hash: &str) -> Result<Option<General>> {
    let row = db
        .query_row(
            "SELECT scores, embedding FROM pending_siglip WHERE sha256 = ? AND model = ?",
            params![hash, models::SIGLIP_VERSION],
            |row| Ok((row.get::<_, String>(0)?, row.get::<_, Vec<u8>>(1)?)),
        )
        .optional()?;
    row.map(|(json, embedding)| -> Result<General> {
        let mut general: General = serde_json::from_str(&json)?;
        general.embedding = vector(&embedding);
        Ok(general)
    })
    .transpose()
}

fn general_scores(general: &General) -> Value {
    json!({
        "categories":general.categories, "details":general.details, "attributes":general.attributes,
        "semantic":general.semantic, "color":general.color, "embedding":[]
    })
}

pub fn cache(db: &Connection, hash: &str, general: &General) -> Result<()> {
    db.execute(
        "INSERT OR REPLACE INTO pending_siglip VALUES (?, ?, ?, ?)",
        params![
            hash,
            models::SIGLIP_VERSION,
            general_scores(general).to_string(),
            bytes(&general.embedding)
        ],
    )?;
    Ok(())
}

pub fn excluded(db: &Connection, path: &Path, hash: &str) -> Result<bool> {
    Ok(db.query_row("SELECT EXISTS(SELECT 1 FROM images WHERE original = ? AND sha256 = ? AND state IN ('undone','moving','undoing','requeueing'))",
        params![path.as_os_str().as_bytes(), hash], |row| row.get(0))?)
}

fn collision_suffix(number: usize) -> String {
    if number == 0 {
        String::new()
    } else {
        format!("_version_{}", number + 1)
    }
}

fn destination(
    db: &Connection,
    root: &Path,
    route: &Route,
    result: &Classification,
    info: &ImageInfo,
) -> Result<PathBuf> {
    let directory = root.join(&route.directory);
    fs::create_dir_all(&directory)?;
    ensure!(
        directory.canonicalize()? == directory,
        "stash directory contains a symlink"
    );
    let qualified = route
        .name_qualifier
        .as_ref()
        .map(|color| format!("{color}_{}", route.name));
    let stem = format!("_{}_", route.name);
    let details: Vec<_> = crate::policy::name_details(result, &route.category)
        .into_iter()
        .filter(|detail| !stem.contains(&format!("_{detail}_")))
        .collect();
    let with_detail = details
        .first()
        .map(|detail| format!("{}_{detail}", route.name));
    let fallback = with_detail.as_deref().unwrap_or(&route.name);
    let candidates = std::iter::once(route.name.clone())
        .chain(with_detail.iter().cloned())
        .chain(with_detail.iter().flat_map(|stem| {
            details
                .iter()
                .skip(1)
                .map(move |detail| format!("{stem}_{detail}"))
        }))
        .chain(
            details
                .iter()
                .skip(1)
                .map(|detail| format!("{}_{detail}", route.name)),
        )
        .chain(qualified)
        .chain((1..).map(|number| format!("{fallback}{}", collision_suffix(number))));
    for name in candidates {
        let path = directory.join(format!("{name}.{}", info.extension));
        let occupied: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM images WHERE destination GLOB ?1 AND state IN ('ready','moving','undoing','requeueing')
                UNION ALL SELECT 1 FROM rating_moves WHERE destination GLOB ?1)",
            [format!("*/{name}.*")], |row| row.get(0))?;
        if !occupied && path.symlink_metadata().is_err() {
            return Ok(path);
        }
    }
    unreachable!()
}

pub fn store(
    db: &Connection,
    from: &Path,
    root: &Path,
    info: &ImageInfo,
    result: &Classification,
    route: &Route,
    fingerprint: Option<&Fingerprint>,
    duplicate: Option<&Match>,
) -> Result<Published> {
    let destination = destination(db, root, route, result, info)?;
    let (subject, setting) = crate::policy::describe(result, route.detail.as_deref());
    let metadata = json!({
        "route":route,
        "duplicate":duplicate,
        "description":{"subject":subject,"setting":setting,"mood":crate::policy::mood(result)},
        "general":result.general.as_ref().map(general_scores),
        "anime":result.anime,
        "fallback_anime":result.fallback_anime,
        "identity":result.identity,
        "wallhaven":result.wallhaven,
        "marqo_nsfw":result.marqo_nsfw,
        "confirmed_rating":result.confirmed_rating,
        "models": {
            "siglip":result.general.as_ref().map(|_| models::SIGLIP_VERSION),
            "pixai":result.anime.as_ref().map(|_| models::PIXAI_VERSION),
            "camie":result.fallback_anime.as_ref().map(|_| models::CAMIE_VERSION),
            "marqo":result.marqo_nsfw.map(|_| models::MARQO_VERSION)
        }
    });
    let embedding = result.general.as_ref().map(|g| bytes(&g.embedding));
    let rating = serde_json::to_value(&route.rating)?;
    let desktop =
        route.desktop && matches!(info.extension.as_str(), "jpg" | "jpeg" | "png" | "webp");
    let transaction = db.unchecked_transaction()?;
    transaction.execute(
        "INSERT INTO images (sha256, original, destination, state, width, height, bytes, modified,
        format, category, rating, desktop, metadata, embedding, embedding_model)
        VALUES (?, ?, ?, 'moving', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        params![
            info.sha256,
            from.as_os_str().as_bytes(),
            destination.to_str(),
            info.width,
            info.height,
            i64::try_from(info.bytes)?,
            info.modified.map(i64::try_from).transpose()?,
            info.extension,
            route.category,
            rating.as_str(),
            desktop,
            metadata.to_string(),
            embedding,
            result.general.as_ref().map(|_| models::SIGLIP_VERSION),
        ],
    )?;
    let id = transaction.last_insert_rowid();
    save_fingerprint(&transaction, id, fingerprint)?;
    transaction.commit()?;
    finish(db, id)?;
    if let Err(error) = db.execute(
        "DELETE FROM pending_siglip WHERE sha256 = ?",
        [&info.sha256],
    ) {
        eprintln!("Could not clear cached SigLIP results for image {id}: {error}");
    }
    println!("[{id}] {}", destination.display());
    Ok(Published {
        id,
        destination,
        desktop,
        review: route.review_reason.is_some(),
    })
}

pub struct Published {
    pub id: i64,
    pub destination: PathBuf,
    pub desktop: bool,
    pub review: bool,
}

fn published(db: &Connection, id: i64) -> Result<Published> {
    Ok(db.query_row(
        "SELECT destination, desktop, json_extract(metadata, '$.route.review_reason') IS NOT NULL
         FROM images WHERE id = ? AND state = 'ready'",
        [id],
        |row| {
            Ok(Published {
                id,
                destination: PathBuf::from(row.get::<_, String>(0)?),
                desktop: row.get(1)?,
                review: row.get(2)?,
            })
        },
    )?)
}

pub fn saved_path(db: &Connection, id: i64) -> Result<PathBuf> {
    Ok(published(db, id)
        .context("image is no longer in the stash")?
        .destination)
}

pub fn copy_to_apos(db: &Connection, id: i64, library: &Path) -> Result<PathBuf> {
    let item = published(db, id).context("image is no longer in the stash")?;
    ensure!(
        item.desktop,
        "only safe desktop wallpapers can be copied to Apostrophe"
    );
    copy_to_library(db, id, library)
}

pub const PERSONAL_COPY_ELIGIBLE: &str = "(desktop = 1 OR (
    rating = 'sensitive'
    AND format IN ('jpg', 'jpeg', 'png', 'webp')
    AND json_extract(metadata, '$.route.suitability') = 'desktop'
    AND json_extract(metadata, '$.route.review_reason') IS NULL
))";

pub fn copy_to_personal_wallpapers(db: &Connection, id: i64) -> Result<PathBuf> {
    let eligible: bool = db.query_row(
        &format!(
            "SELECT coalesce({PERSONAL_COPY_ELIGIBLE}, 0)
            FROM images WHERE id = ? AND state = 'ready'"
        ),
        [id],
        |row| row.get(0),
    )?;
    ensure!(
        eligible,
        "only desktop wallpapers can be copied to the wallpaper folder"
    );
    let library = apos::wallpaper::personal_wallpapers_dir();
    fs::create_dir_all(&library)
        .with_context(|| format!("Could not create {}", library.display()))?;
    copy_to_library(db, id, &library)
}

fn copy_to_library(db: &Connection, id: i64, library: &Path) -> Result<PathBuf> {
    let entry = entry(db, id)?;
    let library = library
        .canonicalize()
        .with_context(|| format!("Wallpaper directory {} is unavailable", library.display()))?;
    let stem = entry
        .destination
        .file_stem()
        .and_then(OsStr::to_str)
        .context("missing image name")?;
    let extension = entry
        .destination
        .extension()
        .and_then(OsStr::to_str)
        .context("missing image extension")?;
    ensure!(
        digest(&entry.destination)? == entry.sha,
        "the saved image has changed"
    );
    for number in 0.. {
        let path = library.join(format!("{stem}{}.{extension}", collision_suffix(number)));
        if path.symlink_metadata().is_ok() {
            if digest(&path).is_ok_and(|hash| hash == entry.sha) {
                return Ok(path);
            }
            continue;
        }
        match copy_verified(&entry.destination, &path, &entry.sha) {
            Ok(()) => return Ok(path),
            Err(error)
                if error.chain().any(|cause| {
                    cause
                        .downcast_ref::<std::io::Error>()
                        .is_some_and(|cause| cause.kind() == std::io::ErrorKind::AlreadyExists)
                }) =>
            {
                if digest(&path).is_ok_and(|hash| hash == entry.sha) {
                    return Ok(path);
                }
            }
            Err(error) => return Err(error),
        }
    }
    unreachable!()
}

#[derive(Debug)]
struct Entry {
    original: PathBuf,
    destination: PathBuf,
    state: String,
    sha: String,
}

fn entry(db: &Connection, id: i64) -> Result<Entry> {
    Ok(db.query_row(
        "SELECT original, destination, state, sha256 FROM images WHERE id = ?",
        [id],
        |row| {
            Ok(Entry {
                original: PathBuf::from(OsString::from_vec(row.get(0)?)),
                destination: PathBuf::from(row.get::<_, String>(1)?),
                state: row.get(2)?,
                sha: row.get(3)?,
            })
        },
    )?)
}

fn finish(db: &Connection, id: i64) -> Result<()> {
    let Entry {
        original,
        destination,
        state,
        sha,
    } = entry(db, id)?;
    let (from, to, next) = match state.as_str() {
        "moving" => (&original, &destination, "ready"),
        "undoing" => (&destination, &original, "undone"),
        "requeueing" => (&destination, &original, "requeued"),
        _ => return Ok(()),
    };
    if let Err(err) = move_verified(from, to, &sha) {
        let still_original = digest(from).ok().as_deref() == Some(&sha);
        let occupied = to.symlink_metadata().is_ok() && digest(to).ok().as_deref() != Some(&sha);
        if (state == "moving" && occupied && still_original)
            || (state == "moving" && !to.exists() && !still_original)
        {
            db.execute("UPDATE images SET state = 'cancelled' WHERE id = ?", [id])?;
        } else if state != "moving" && occupied && still_original {
            db.execute("UPDATE images SET state = 'ready' WHERE id = ?", [id])?;
        }
        return Err(err);
    }
    db.execute(
        "UPDATE images SET state = ? WHERE id = ?",
        params![next, id],
    )?;
    Ok(())
}

pub fn recover(db: &Connection) -> Result<Vec<Published>> {
    let pending = db
        .prepare("SELECT image_id FROM rating_moves")?
        .query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    for id in pending {
        if let Err(error) = recover_rating_move(db, id) {
            eprintln!("Rating move {id} is pending: {error:#}");
        }
    }
    let mut query = db.prepare(
        "SELECT id, state = 'moving' FROM images WHERE state IN ('moving','undoing','requeueing')",
    )?;
    let entries = query
        .query_map([], |row| Ok((row.get(0)?, row.get::<_, bool>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut recovered = Vec::new();
    for (id, importing) in entries {
        match finish(db, id) {
            Ok(()) if importing => recovered.push(published(db, id)?),
            Ok(()) => (),
            Err(error) => eprintln!("Move {id} is pending: {error:#}"),
        }
    }
    Ok(recovered)
}

pub fn restore(db: &Connection, id: i64, reclassify: bool) -> Result<()> {
    let image = entry(db, id)?;
    if reclassify && image.state == "undone" {
        ensure!(
            digest(&image.original)? == image.sha,
            "restored input has changed"
        );
        db.execute("UPDATE images SET state = 'requeued' WHERE id = ?", [id])?;
        return Ok(());
    }
    ensure!(
        image.state == "ready",
        "image {id} is in state {}",
        image.state
    );
    ensure!(
        image.original.symlink_metadata().is_err(),
        "original path already exists"
    );
    ensure!(
        digest(&image.destination)? == image.sha,
        "indexed image has changed"
    );
    db.execute(
        "UPDATE images SET state = ? WHERE id = ?",
        params![if reclassify { "requeueing" } else { "undoing" }, id],
    )?;
    finish(db, id)?;
    println!("{}", image.original.display());
    Ok(())
}

pub fn list(db: &Connection, terms: &[String]) -> Result<()> {
    let mut query = db.prepare("SELECT id, destination, category, rating, metadata FROM images WHERE state = 'ready' ORDER BY id DESC")?;
    let rows = query.query_map([], |row| {
        Ok((
            row.get::<_, i64>(0)?,
            row.get::<_, String>(1)?,
            row.get::<_, String>(2)?,
            row.get::<_, String>(3)?,
            row.get::<_, String>(4)?,
        ))
    })?;
    let needles: Vec<_> = terms.iter().map(|s| s.to_lowercase()).collect();
    for row in rows {
        let (id, path, category, rating, metadata) = row?;
        let metadata: Value = serde_json::from_str(&metadata)?;
        let mut fields = vec![path.as_str(), category.as_str(), rating.as_str()];
        for pointer in [
            "/general/color",
            "/description/subject",
            "/description/scene",
            "/description/setting",
            "/description/mood",
            "/route/detail",
            "/route/suitability",
            "/identity/franchise",
            "/identity/character",
            "/wallhaven/title",
        ] {
            if let Some(value) = metadata.pointer(pointer).and_then(Value::as_str) {
                fields.push(value);
            }
        }
        if let Some(tags) = metadata
            .pointer("/wallhaven/tags")
            .and_then(Value::as_array)
        {
            fields.extend(tags.iter().filter_map(Value::as_str));
        }
        if let Some(groups) = metadata.pointer("/anime/tags").and_then(Value::as_object) {
            fields.extend(
                groups
                    .values()
                    .filter_map(Value::as_object)
                    .flat_map(|tags| tags.keys().map(String::as_str)),
            );
        }
        let haystack = fields.join(" ").to_lowercase();
        if needles.iter().all(|s| {
            haystack.contains(s)
                || haystack.contains(&s.replace(' ', "_"))
                || haystack.contains(&s.replace(' ', "-"))
        }) {
            println!("{id}\t{category}\t{rating}\t{path}");
        }
    }
    Ok(())
}

pub fn show(db: &Connection, id: i64) -> Result<()> {
    let value: String = db.query_row("SELECT json_object('id',id,'sha256',sha256,'destination',destination,
        'state',state,'width',width,'height',height,'bytes',bytes,'modified',modified,'format',format,
        'created_at',created_at,'classification',json(metadata)) FROM images WHERE id = ?", [id], |row| row.get(0))?;
    let mut value: Value = serde_json::from_str(&value)?;
    value["original"] = json!(entry(db, id)?.original.to_string_lossy());
    println!("{}", serde_json::to_string_pretty(&value)?);
    Ok(())
}

pub fn similar(db: &Connection, id: i64) -> Result<()> {
    let existing = entry(db, id)?;
    let (embedding, model): (Vec<u8>, String) = db
        .query_row(
            "SELECT embedding, embedding_model FROM images WHERE id = ?",
            [id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .context("image has no embedding")?;
    nearest(db, &vector(&embedding), &model, Some((id, &existing.sha)))
}

pub fn nearest(
    db: &Connection,
    target: &[f32],
    model: &str,
    exclude: Option<(i64, &str)>,
) -> Result<()> {
    let mut query = db.prepare(
        "SELECT id, destination, embedding, sha256 FROM images
        WHERE state = 'ready' AND (embedding_model = ? OR embedding_model GLOB ?)",
    )?;
    let target_norm = target.iter().map(|v| v * v).sum::<f32>().sqrt();
    let mut ranked = Vec::new();
    // Prompt revisions change classification scores but use the same encoders.
    let base_model = model.split_once("-prompts").map_or(model, |(base, _)| base);
    let compatible_models = format!("{base_model}-prompts[0-9]*");
    for row in query.query_map(params![base_model, compatible_models], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, Vec<u8>>(2)?,
            r.get::<_, String>(3)?,
        ))
    })? {
        let (id, path, data, sha) = row?;
        if exclude.is_some_and(|(source, _)| id == source) {
            continue;
        }
        let embedding = vector(&data);
        if embedding.len() != target.len() {
            continue;
        }
        let norm = embedding.iter().map(|v| v * v).sum::<f32>().sqrt();
        if norm > 0.0 && target_norm > 0.0 {
            let similarity = embedding
                .iter()
                .zip(target)
                .map(|(a, b)| a * b)
                .sum::<f32>()
                / (norm * target_norm);
            ranked.push((
                similarity,
                id,
                path,
                exclude.is_some_and(|(_, original)| original == sha),
            ));
        }
    }
    ranked.sort_unstable_by(|a, b| b.0.total_cmp(&a.0));
    for (score, id, path, duplicate) in ranked.into_iter().take(20) {
        let label = if duplicate { "exact" } else { "semantic" };
        println!("{id}\t{score:.4}\t{label}\t{path}");
    }
    Ok(())
}

pub fn pick(db: &Connection, category: &str, current: Option<&OsStr>) -> Result<PathBuf> {
    let mut query = db.prepare(
        "SELECT destination FROM images WHERE state = 'ready' AND desktop = 1
        AND (? = '' OR category = ? COLLATE NOCASE) ORDER BY RANDOM()",
    )?;
    let paths = query.query_map([category, category], |r| {
        r.get::<_, String>(0).map(PathBuf::from)
    })?;
    let mut same = None;
    for path in paths {
        let path = path?;
        if !path.is_file() {
            continue;
        }
        if Some(path.as_os_str()) != current {
            return Ok(path);
        }
        same = Some(path);
    }
    same.context("no eligible desktop wallpaper in the stash")
}

fn save_fingerprint(db: &Connection, id: i64, fingerprint: Option<&Fingerprint>) -> Result<()> {
    db.execute(
        "INSERT OR REPLACE INTO image_fingerprints VALUES (?, ?)",
        params![id, fingerprint.map(Fingerprint::encode)],
    )?;
    Ok(())
}

pub fn duplicate(
    db: &Connection,
    info: &ImageInfo,
    fingerprint: Option<&Fingerprint>,
) -> Result<Option<Match>> {
    find_duplicate(
        db,
        &info.sha256,
        (info.width, info.height),
        fingerprint,
        i64::MAX,
        true,
    )
}

fn find_duplicate(
    db: &Connection,
    hash: &str,
    size: (u32, u32),
    fingerprint: Option<&Fingerprint>,
    before: i64,
    verify: bool,
) -> Result<Option<Match>> {
    let mut exact = db.prepare(
        "SELECT id, destination FROM images WHERE state = 'ready' AND sha256 = ? AND id < ?
        ORDER BY json_extract(metadata, '$.duplicate.kind') IS NOT NULL, id",
    )?;
    for row in exact.query_map(params![hash, before], |r| {
        Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
    })? {
        let (id, path) = row?;
        if !verify || digest(Path::new(&path)).is_ok_and(|value| value == hash) {
            return Ok(Some(Match {
                existing_id: id,
                kind: Kind::Exact,
                perceptual_distance: None,
            }));
        }
    }
    let Some(fingerprint) = fingerprint else {
        return Ok(None);
    };
    let mut query = db.prepare(
        "SELECT id, destination, width, height, data, sha256
        FROM images JOIN image_fingerprints ON image_id = id
        WHERE state = 'ready' AND id < ? AND data IS NOT NULL
        AND json_extract(metadata, '$.duplicate.kind') IS NULL",
    )?;
    let mut best = None;
    for row in query.query_map([before], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            (r.get::<_, u32>(2)?, r.get::<_, u32>(3)?),
            r.get::<_, Vec<u8>>(4)?,
            r.get::<_, String>(5)?,
        ))
    })? {
        let (id, path, dimensions, data, sha) = row?;
        if let Some(other) = Fingerprint::decode(&data)
            && let Some(distance) = fingerprint.distance(&other, size, dimensions)
            && best
                .as_ref()
                .is_none_or(|previous: &Match| previous.perceptual_distance > Some(distance))
            && (!verify || digest(Path::new(&path)).is_ok_and(|value| value == sha))
        {
            best = Some(Match {
                existing_id: id,
                kind: Kind::Near,
                perceptual_distance: Some(distance),
            });
        }
    }
    Ok(best)
}

#[derive(Clone, Debug)]
struct ExactCopy {
    id: i64,
    path: PathBuf,
    hash: String,
}

fn verified_copy(copy: &ExactCopy, root: &Path) -> bool {
    copy.path.starts_with(root)
        && fs::canonicalize(&copy.path).is_ok_and(|resolved| resolved == copy.path)
        && digest(&copy.path).is_ok_and(|hash| hash == copy.hash)
}

fn exact_cleanup_plan(
    db: &Connection,
    root: &Path,
    protected: &[PathBuf],
) -> Result<Vec<(ExactCopy, ExactCopy)>> {
    // Prefer keeping the current wallpaper, then desktop images outside
    // review, then the oldest indexed copy. Verify each file on disk.
    let mut query = db.prepare(
        "SELECT id, destination, sha256 FROM images
         WHERE state = 'ready' AND sha256 IN (
             SELECT sha256 FROM images WHERE state = 'ready' GROUP BY sha256 HAVING count(*) > 1
         )
         ORDER BY sha256, desktop DESC,
             json_extract(metadata, '$.duplicate.kind') IS NOT NULL, id",
    )?;
    let mut groups = std::collections::BTreeMap::<String, Vec<ExactCopy>>::new();
    for row in query.query_map([], |row| {
        Ok(ExactCopy {
            id: row.get(0)?,
            path: PathBuf::from(row.get::<_, String>(1)?),
            hash: row.get(2)?,
        })
    })? {
        let copy = row?;
        if verified_copy(&copy, root) {
            groups.entry(copy.hash.clone()).or_default().push(copy);
        }
    }

    let mut plan = Vec::new();
    for mut copies in groups.into_values() {
        if let Some(i) = copies
            .iter()
            .position(|copy| protected.contains(&copy.path))
        {
            // Keep the existing preference order for the rest of the group.
            let current = copies.remove(i);
            copies.insert(0, current);
        }
        let mut copies = copies.into_iter();
        let Some(keeper) = copies.next() else {
            continue;
        };
        for extra in copies.filter(|copy| !protected.contains(&copy.path)) {
            plan.push((keeper.clone(), extra));
        }
    }
    Ok(plan)
}

pub fn trash_file(path: &Path) -> Result<()> {
    let result = std::process::Command::new("gio")
        .args(["trash", "--force", "--"])
        .arg(path)
        .output()
        .context("Could not start GIO to move the file to Trash")?;
    ensure!(
        result.status.success(),
        "could not move {} to Trash: {}",
        path.display(),
        String::from_utf8_lossy(&result.stderr).trim()
    );
    if let Err(error) = apos::wallpaper::cleanup_deleted_wallpaper(path) {
        eprintln!(
            "Could not clear generated wallpaper files for {}: {error}",
            path.display()
        );
    }
    Ok(())
}

pub fn mark_trashed(db: &Connection, id: i64) -> Result<()> {
    let tx = db.unchecked_transaction()?;
    tx.execute(
        "UPDATE images SET state = 'trashed', embedding = NULL, embedding_model = NULL
         WHERE id = ?1 AND state = 'ready'",
        [id],
    )?;
    tx.execute("DELETE FROM image_fingerprints WHERE image_id = ?1", [id])?;
    tx.commit()?;
    Ok(())
}

fn protected_wallpaper_paths() -> Vec<PathBuf> {
    let mut protected = apos::wallpaper::applied_wallpaper_paths();
    if let Ok(path) = fs::read(apos::home_dir().join(".cache/last_wallpaper"))
        && !path.is_empty()
    {
        protected.push(PathBuf::from(OsString::from_vec(path)));
    }
    protected
}

fn trash_verified_copy(
    db: &Connection,
    root: &Path,
    keeper: &ExactCopy,
    extra: &ExactCopy,
    trash: &impl Fn(&Path) -> Result<()>,
) -> Result<bool> {
    if !verified_copy(keeper, root)
        || !verified_copy(extra, root)
        || protected_wallpaper_paths().contains(&extra.path)
    {
        eprintln!(
            "Skipping changed or active duplicate {}",
            extra.path.display()
        );
        return Ok(false);
    }
    trash(&extra.path)?;
    mark_trashed(db, extra.id)?;
    Ok(true)
}

fn apply_exact_cleanup(
    db: &Connection,
    root: &Path,
    plan: Vec<(ExactCopy, ExactCopy)>,
    trash: impl Fn(&Path) -> Result<()>,
) -> Result<usize> {
    let mut moved = 0;
    let mut failed = 0;
    for (keeper, extra) in plan {
        match trash_verified_copy(db, root, &keeper, &extra, &trash) {
            Ok(true) => moved += 1,
            Ok(false) => {}
            Err(error) if error.is::<crate::power::AcRequired>() => return Err(error),
            Err(error) => {
                failed += 1;
                eprintln!("Could not clean up {}: {error:#}", extra.path.display());
            }
        }
    }
    ensure!(
        failed == 0,
        "Moved {moved} exact duplicate(s) to Trash, but {failed} could not be cleaned up."
    );
    Ok(moved)
}

fn trash_on_ac(path: &Path) -> Result<()> {
    crate::power::require_ac()?;
    trash_file(path)
}

pub fn auto_cleanup_exact_duplicates(db: &Connection, root: &Path) -> Result<usize> {
    let plan = exact_cleanup_plan(db, root, &protected_wallpaper_paths())?;
    apply_exact_cleanup(db, root, plan, trash_on_ac)
}

pub fn trash_imported_exact_copy(
    db: &Connection,
    root: &Path,
    saved: &Published,
    matched: &Match,
    expected_hash: &str,
) -> Result<bool> {
    if matched.kind != Kind::Exact {
        return Ok(false);
    }
    let existing = entry(db, matched.existing_id)?;
    if existing.state != "ready" || existing.sha != expected_hash {
        return Ok(false);
    }
    let keeper = ExactCopy {
        id: matched.existing_id,
        path: existing.destination,
        hash: existing.sha,
    };
    let extra = ExactCopy {
        id: saved.id,
        path: saved.destination.clone(),
        hash: expected_hash.into(),
    };
    trash_verified_copy(db, root, &keeper, &extra, &trash_on_ac)
}

pub fn cleanup_exact_duplicates(db: &Connection, root: &Path, apply: bool) -> Result<()> {
    let root = root.canonicalize().context("opening Wallpaper Stash")?;
    let protected = protected_wallpaper_paths();
    let plan = exact_cleanup_plan(db, &root, &protected)?;
    for (keeper, extra) in &plan {
        println!(
            "keep {} ({}), trash {} ({})",
            keeper.path.display(),
            keeper.id,
            extra.path.display(),
            extra.id
        );
    }
    if apply {
        println!(
            "Moved {} exact duplicate(s) to Trash.",
            apply_exact_cleanup(db, &root, plan, trash_file)?
        );
    } else {
        println!(
            "{} exact duplicate(s) eligible. Pass --apply to move them to Trash.",
            plan.len()
        );
    }
    Ok(())
}

pub fn duplicate_report(db: &Connection) -> Result<()> {
    let mut pending = db.prepare("SELECT id, destination, sha256, metadata FROM images
        LEFT JOIN image_fingerprints ON image_id = id WHERE state = 'ready' AND image_id IS NULL ORDER BY id")?;
    let scratch = tempfile::tempdir()?;
    let preview = scratch.path().join("preview.png");
    for row in pending.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
        ))
    })? {
        crate::power::require_ac()?;
        let (id, path, sha, metadata) = row?;
        let metadata: Value = serde_json::from_str(&metadata)?;
        if metadata
            .pointer("/route/review_reason")
            .and_then(Value::as_str)
            .is_some_and(|reason| reason.contains("multi-frame"))
        {
            save_fingerprint(db, id, None)?;
            continue;
        }
        let fingerprint = match crate::files::prepare(Path::new(&path), &preview) {
            Ok((info, None)) if info.sha256 == sha => Some(Fingerprint::read(&preview)?),
            Err(error) if error.is::<crate::power::AcRequired>() => return Err(error),
            _ => None,
        };
        save_fingerprint(db, id, fingerprint.as_ref())?;
    }
    let mut query = db.prepare("SELECT id, sha256, width, height, data, destination
        FROM images LEFT JOIN image_fingerprints ON image_id = id WHERE state = 'ready' ORDER BY id")?;
    for row in query.query_map([], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, String>(1)?,
            (r.get::<_, u32>(2)?, r.get::<_, u32>(3)?),
            r.get::<_, Option<Vec<u8>>>(4)?,
            r.get::<_, String>(5)?,
        ))
    })? {
        let (id, hash, size, data, path) = row?;
        let fingerprint = data.as_deref().and_then(Fingerprint::decode);
        if let Some(matched) = find_duplicate(db, &hash, size, fingerprint.as_ref(), id, false)? {
            println!(
                "{id}\t{}\t{}\t{path}",
                matched.existing_id,
                if matched.kind == Kind::Exact {
                    "exact"
                } else {
                    "near"
                }
            );
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::policy::{Anime, route};

    #[test]
    fn manual_exact_cleanup_keeps_live_canonical_copy_and_ignores_changed_files() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path().canonicalize()?.join("stash");
        fs::create_dir(&root)?;
        let db = open(&temp.path().join("index.sqlite3"))?;
        let insert = |name: &str, contents: &[u8], desktop: bool| -> Result<ExactCopy> {
            let path = root.join(name);
            fs::write(&path, contents)?;
            let hash = digest(&path)?;
            db.execute(
                "INSERT INTO images (sha256, original, destination, state, width, height, bytes,
                 format, category, rating, desktop, metadata, embedding, embedding_model)
                 VALUES (?1, X'00', ?2, 'ready', 1, 1, ?3, 'png', 'Other', 'safe', ?4, '{}', X'00', 'test')",
                params![hash, path.to_str(), i64::try_from(contents.len())?, desktop],
            )?;
            Ok(ExactCopy {
                id: db.last_insert_rowid(),
                path,
                hash,
            })
        };
        let review = insert("review.png", b"identical bytes", false)?;
        let canonical = insert("canonical.png", b"identical bytes", true)?;
        let extra = insert("extra.png", b"identical bytes", false)?;
        let stale = insert("changed.png", b"identical bytes", false)?;
        let near = insert("near.png", b"similar pixels", false)?;
        db.execute(
            "UPDATE images SET metadata = ?1 WHERE id = ?2",
            params![json!({"duplicate":{"kind":"near"}}).to_string(), near.id],
        )?;
        fs::write(&stale.path, b"changed after import")?;

        let plan = exact_cleanup_plan(&db, &root, std::slice::from_ref(&review.path))?;
        assert_eq!(plan.len(), 2);
        assert!(plan.iter().all(|(keep, _)| keep.id == review.id));
        let plan = exact_cleanup_plan(&db, &root, &[])?;
        assert_eq!(plan.len(), 2);
        assert!(plan.iter().all(|(keep, _)| keep.id == canonical.id));
        assert!(
            review.path.exists() && extra.path.exists(),
            "planning must not move anything"
        );

        // Revalidate after planning to catch a changed file before Trash.
        fs::write(&extra.path, b"replaced after preview")?;
        let trashed = temp.path().join("Trash");
        fs::create_dir(&trashed)?;
        let moved = apply_exact_cleanup(&db, &root, plan, |path| {
            fs::rename(path, trashed.join(path.file_name().unwrap()))?;
            Ok(())
        })?;
        assert_eq!(moved, 1);
        assert!(canonical.path.exists() && near.path.exists() && extra.path.exists());
        assert!(trashed.join("review.png").exists());
        let state: (String, bool) = db.query_row(
            "SELECT state, embedding IS NULL FROM images WHERE id = ?1",
            [review.id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        assert_eq!(state, ("trashed".into(), true));
        Ok(())
    }

    #[test]
    fn name_collisions_use_scene_and_clothing_before_numbered_versions() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path().join("stash");
        let db = open(&temp.path().join("index.sqlite3"))?;
        let info = ImageInfo {
            width: 4096,
            height: 2304,
            extension: "png".into(),
            sha256: "0123456789abcdef".into(),
            bytes: 1,
            modified: None,
        };
        let mut classification = Classification {
            general: Some(General {
                categories: [("Anime".into(), -2.0)].into(),
                color: "brown".into(),
                semantic: [
                    ("a street with buildings or pedestrians".into(), -4.79),
                    ("a narrow alley between buildings".into(), -4.95),
                    ("an urban street or skyline".into(), -6.0),
                ]
                .into(),
                ..Default::default()
            }),
            anime: Some(Anime {
                tags: [(
                    "general".into(),
                    [("1girl".into(), 0.99), ("blue_dress".into(), 0.92)].into(),
                )]
                .into(),
            }),
            ..Default::default()
        };
        let route = route(&classification, info.width, info.height);
        for expected in [
            "brown_girl.png",
            "brown_girl_street.png",
            "brown_girl_street_blue_dress.png",
            "brown_girl_blue_dress.png",
            "brown_girl_street_version_2.png",
        ] {
            let path = destination(&db, &root, &route, &classification, &info)?;
            assert_eq!(path.file_name(), Some(OsStr::new(expected)));
            fs::write(path, b"occupied")?;
        }
        classification.general.as_mut().unwrap().semantic.insert(
            "the interior of a convenience store, shop, or supermarket".into(),
            -2.0,
        );
        let path = destination(&db, &root, &route, &classification, &info)?;
        assert_eq!(path.file_name(), Some(OsStr::new("brown_girl_store.png")));
        Ok(())
    }

    #[test]
    fn recovery_collision_and_undo_preserve_both_files() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path().join("stash");
        let input = temp.path().join("input");
        fs::create_dir(&input)?;
        let source = input.join("original.jpg");
        fs::write(&source, b"original bytes")?;
        let db = open(&temp.path().join("state/index.sqlite3"))?;
        let info = ImageInfo {
            width: 1920,
            height: 1080,
            extension: "jpg".into(),
            sha256: digest(&source)?,
            bytes: 14,
            modified: None,
        };
        let classification = Classification::default();
        let route = route(&classification, 1920, 1080);
        let occupied = root.join(format!("Review/{}.jpg", route.name));
        fs::create_dir_all(occupied.parent().unwrap())?;
        fs::write(&occupied, b"unrelated bytes")?;

        store(
            &db,
            &source,
            &root,
            &info,
            &classification,
            &route,
            None,
            None,
        )?;
        let stored = entry(&db, 1)?.destination;
        assert_ne!(stored, occupied);
        assert_eq!(
            stored.file_stem().and_then(OsStr::to_str),
            Some(format!("{}_version_2", route.name).as_str())
        );
        assert_eq!(fs::read(&stored)?, b"original bytes");
        assert!(!source.exists());

        // Simulate a process exit after the move and before the SQLite update.
        db.execute("UPDATE images SET state = 'moving' WHERE id = 1", [])?;
        recover(&db)?;
        assert_eq!(entry(&db, 1)?.state, "ready");

        restore(&db, 1, false)?;
        assert_eq!(fs::read(&source)?, b"original bytes");
        assert_eq!(fs::read(&occupied)?, b"unrelated bytes");
        assert!(excluded(&db, &source, &info.sha256)?);
        restore(&db, 1, true)?;
        assert!(!excluded(&db, &source, &info.sha256)?);
        Ok(())
    }
}
