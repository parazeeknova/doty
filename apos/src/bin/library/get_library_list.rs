// Lists the PDFs under a library root for the Quickshell library popup.
// One JSON array on stdout: relative id, absolute path, title/author/pages
// from the PDF Info dictionary (lopdf metadata-only load), category = the
// top-level subfolder the file lives in ("Unsorted" at the root), file
// size/mtime, plus the rendered first page (pdftoppm, cached under
// ~/.cache/quickshell/library-covers) and its dominant non-white colour
// for the spine cloth. Every failure degrades to filename-derived values
// so a corrupt or metadata-less PDF still gets a spine.

use serde::Serialize;
use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::UNIX_EPOCH;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Book {
    id: String,
    path: String,
    title: String,
    author: String,
    category: String,
    pages: u32,
    size_bytes: u64,
    modified: u64,
    cover: Option<String>,
    cover_color: Option<String>,
}

fn default_root() -> PathBuf {
    match env::var_os("HOME") {
        Some(home) => PathBuf::from(home).join("Documents/Library"),
        None => PathBuf::from("Documents/Library"),
    }
}

fn clean_title(value: &str) -> String {
    value.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn cover_cache_dir() -> PathBuf {
    if let Some(cache) = env::var_os("XDG_CACHE_HOME") {
        if !cache.is_empty() {
            return PathBuf::from(cache).join("quickshell/library-covers");
        }
    }
    match env::var_os("HOME") {
        Some(home) => PathBuf::from(home).join(".cache/quickshell/library-covers"),
        None => PathBuf::from(".cache/quickshell/library-covers"),
    }
}

fn fnv_hash(text: &str) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

// Dominant non-white colour of the first page, used as the spine cloth.
// Buckets of 16 levels per channel; near-white (the usual page background)
// is skipped, saturated buckets score higher.
fn dominant_color(png_path: &Path) -> Option<String> {
    let img = image::open(png_path).ok()?.to_rgb8();
    let mut buckets: HashMap<(u8, u8, u8), u32> = HashMap::new();
    for pixel in img.pixels() {
        let [r, g, b] = pixel.0;
        if r >= 232 && g >= 232 && b >= 232 {
            continue;
        }
        *buckets.entry((r >> 4, g >> 4, b >> 4)).or_insert(0) += 1;
    }
    let mut best: Option<((u8, u8, u8), f32)> = None;
    for (bucket, count) in buckets {
        let (r, g, b) = bucket;
        let center = |v: u8| u32::from((v << 4) + 8);
        let (cr, cg, cb) = (center(r), center(g), center(b));
        let max = cr.max(cg).max(cb).max(1);
        let saturation = (max - cr.min(cg).min(cb)) as f32 / max as f32;
        let score = count as f32 * (0.45 + saturation);
        if best.is_none_or(|(_, best_score)| score > best_score) {
            best = Some((bucket, score));
        }
    }
    let (bucket, _) = best?;
    let center = |v: u8| (v << 4) + 8;
    Some(format!(
        "#{:02x}{:02x}{:02x}",
        center(bucket.0),
        center(bucket.1),
        center(bucket.2)
    ))
}

// Renders page 1 at low resolution into the cover cache (named by path,
// size and mtime so a changed file re-renders). Returns (cover, colour).
fn cover_for(path: &Path, size_bytes: u64, modified: u64) -> (Option<String>, Option<String>) {
    let dir = cover_cache_dir();
    if fs::create_dir_all(&dir).is_err() {
        return (None, None);
    }
    let key = format!(
        "{:016x}",
        fnv_hash(&format!(
            "{}:{}:{}",
            path.to_string_lossy(),
            size_bytes,
            modified
        ))
    );
    let png = dir.join(format!("{key}.png"));
    if !png.exists() {
        let prefix = dir.join(&key);
        let rendered = Command::new("pdftoppm")
            .args([
                "-png",
                "-r",
                "36",
                "-f",
                "1",
                "-l",
                "1",
                "-singlefile",
                &path.to_string_lossy(),
                &prefix.to_string_lossy(),
            ])
            .output();
        match rendered {
            Ok(out) if out.status.success() && png.exists() => {}
            _ => return (None, None),
        }
    }
    let color = dominant_color(&png);
    (Some(png.to_string_lossy().into_owned()), color)
}

fn filename_title(path: &Path) -> String {
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let spaced: String = stem
        .chars()
        .map(|c| if c == '_' || c == '-' { ' ' } else { c })
        .collect();
    let title = clean_title(&spaced);
    if title.is_empty() {
        "Untitled".to_string()
    } else {
        title
    }
}

fn book_for(root: &Path, path: &Path) -> Option<Book> {
    let meta = fs::metadata(path).ok()?;
    let relative = path.strip_prefix(root).unwrap_or(path);
    let id = relative.to_string_lossy().replace('\\', "/");

    let mut components = relative.components();
    let category = match (components.next(), components.next()) {
        (Some(first), Some(_)) => first.as_os_str().to_string_lossy().into_owned(),
        _ => "Unsorted".to_string(),
    };

    let (mut title, mut author, mut pages) = (String::new(), String::new(), 0u32);
    if let Ok(pdf) = lopdf::Document::load_metadata(path) {
        if let Some(value) = pdf.title {
            title = clean_title(&value);
        }
        if let Some(value) = pdf.author {
            author = clean_title(&value);
        }
        pages = pdf.page_count;
    }
    if title.is_empty() {
        title = filename_title(path);
    }

    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0);

    let (cover, cover_color) = cover_for(path, meta.len(), modified);

    Some(Book {
        id,
        path: path.to_string_lossy().into_owned(),
        title,
        author,
        category,
        pages,
        size_bytes: meta.len(),
        modified,
        cover,
        cover_color,
    })
}

fn walk(root: &Path, dir: &Path, out: &mut Vec<Book>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let mut paths: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
    paths.sort();
    for path in paths {
        let Ok(file_type) = fs::symlink_metadata(&path).map(|m| m.file_type()) else {
            continue;
        };
        let is_pdf = path
            .extension()
            .map(|e| e.to_string_lossy().eq_ignore_ascii_case("pdf"))
            .unwrap_or(false);
        if file_type.is_dir() {
            walk(root, &path, out);
        } else if is_pdf && let Some(book) = book_for(root, &path) {
            out.push(book);
        }
    }
}

fn main() {
    let root = env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(default_root);

    let mut books = Vec::new();
    if root.is_dir() {
        walk(&root, &root, &mut books);
    }
    books.sort_by(|a, b| {
        a.category
            .to_lowercase()
            .cmp(&b.category.to_lowercase())
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
            .then_with(|| a.id.cmp(&b.id))
    });

    println!(
        "{}",
        serde_json::to_string(&books).unwrap_or_else(|_| "[]".to_string())
    );
}
