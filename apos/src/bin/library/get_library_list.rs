// Lists the books (PDF and EPUB) under a library root for the Quickshell
// library popup. One JSON array on stdout: relative id, absolute path,
// title/author/pages from the PDF Info dictionary (lopdf) or the EPUB
// OPF metadata, category from the top-level folder or a local topic
// classifier, file size/mtime, reading minutes, plus cover art (first page
// rendered via pdftoppm, or the EPUB manifest cover, cached under
// ~/.cache/quickshell/library-covers) and its dominant non-white colour
// for the spine cloth. Every failure degrades to filename-derived values
// so a corrupt or metadata-less book still gets a spine.
//
// Subcommands: `fav <path> <0|1>` toggles a favourite (state file under
// ~/.local/state/apos/library/favorites.json), `move <path> <root>
// <category>` files the book into a category subfolder.

use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::env;
use std::fs;
use std::io::Read;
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
    minutes: u32,
    size_bytes: u64,
    modified: u64,
    cover: Option<String>,
    cover_color: Option<String>,
    favorite: bool,
}

fn favorites_path() -> PathBuf {
    if let Some(state) = env::var_os("XDG_STATE_HOME") {
        if !state.is_empty() {
            return PathBuf::from(state).join("apos/library/favorites.json");
        }
    }
    match env::var_os("HOME") {
        Some(home) => PathBuf::from(home).join(".local/state/apos/library/favorites.json"),
        None => PathBuf::from(".local/state/apos/library/favorites.json"),
    }
}

fn load_favorites() -> HashSet<String> {
    match fs::read_to_string(favorites_path()) {
        Ok(text) => serde_json::from_str::<Vec<String>>(&text)
            .unwrap_or_default()
            .into_iter()
            .collect(),
        Err(_) => HashSet::new(),
    }
}

fn save_favorites(favorites: &HashSet<String>) -> bool {
    let path = favorites_path();
    if let Some(parent) = path.parent()
        && fs::create_dir_all(parent).is_err()
    {
        return false;
    }
    let mut list: Vec<String> = favorites.iter().cloned().collect();
    list.sort();
    let text = match serde_json::to_string_pretty(&list) {
        Ok(text) => text,
        Err(_) => return false,
    };
    fs::write(&path, text).is_ok()
}

// Moves a PDF into the category subfolder of the library root
// ("Unsorted" means the root itself). Category is sanitised to a single
// folder name so a stray path can never escape the root.
fn move_book(path: &Path, root: &Path, category: &str) {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    if name.is_empty() || !path.starts_with(root) {
        return;
    }
    let mut folder: String = category
        .trim()
        .chars()
        .map(|c| if c == '/' || c == '\\' { '-' } else { c })
        .collect();
    if folder.is_empty()
        || folder == "."
        || folder == ".."
        || folder.eq_ignore_ascii_case("unsorted")
    {
        folder = String::new();
    }
    if folder.eq_ignore_ascii_case(".apos-duplicates") {
        return;
    }
    let dir = if folder.is_empty() {
        root.to_path_buf()
    } else {
        root.join(&folder)
    };
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    let dest = dir.join(&name);
    if dest != path {
        let _ = fs::rename(path, &dest);
    }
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

fn cover_key(path: &Path, size_bytes: u64, modified: u64) -> String {
    format!(
        "{:016x}",
        fnv_hash(&format!(
            "{}:{}:{}",
            path.to_string_lossy(),
            size_bytes,
            modified
        ))
    )
}

fn xml_text(xml: &str, tag: &str) -> String {
    let open = format!("<{tag}");
    let close = format!("</{tag}>");
    let Some(start) = xml.find(&open) else {
        return String::new();
    };
    let Some(gt) = xml[start..].find('>') else {
        return String::new();
    };
    let text_start = start + gt + 1;
    let Some(end) = xml[text_start..].find(&close) else {
        return String::new();
    };
    clean_title(&decode_entities(&xml[text_start..text_start + end]))
}

fn xml_attr(tag: &str, attr: &str) -> String {
    for quote in ['"', '\''] {
        let needle = format!("{attr}={quote}");
        if let Some(start) = tag.find(&needle) {
            let value_start = start + needle.len();
            if let Some(end) = tag[value_start..].find(quote) {
                return tag[value_start..value_start + end].to_string();
            }
        }
    }
    String::new()
}

fn xml_segment<'a>(xml: &'a str, tag: &str) -> &'a str {
    let open = format!("<{tag}");
    let close = format!("</{tag}>");
    match (xml.find(&open), xml.find(&close)) {
        (Some(start), Some(end)) if end > start => &xml[start..end],
        _ => "",
    }
}

fn strip_tags(html: &str) -> String {
    let mut cleaned = String::with_capacity(html.len());
    let mut in_tag = false;
    for ch in html.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ => {
                if !in_tag {
                    cleaned.push(ch);
                }
            }
        }
    }
    cleaned
}

fn count_words(html: &str) -> u64 {
    strip_tags(html).split_whitespace().count() as u64
}

fn xml_texts(xml: &str, tag: &str) -> Vec<String> {
    let open = format!("<{tag}");
    let close = format!("</{tag}>");
    let mut out = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find(&open) {
        let Some(gt) = rest[start..].find('>') else {
            break;
        };
        let text_start = start + gt + 1;
        let Some(end) = rest[text_start..].find(&close) else {
            break;
        };
        out.push(clean_title(&decode_entities(
            &rest[text_start..text_start + end],
        )));
        rest = &rest[text_start + end + close.len()..];
    }
    out
}

struct ManifestItem {
    id: String,
    href: String,
    media_type: String,
    properties: String,
}

// EPUB metadata via the OPF package document: dc:title/dc:creator, spine
// order as page count, word count over spine documents for reading
// minutes, and the manifest cover image extracted to the cover cache.
#[allow(clippy::type_complexity)]
fn epub_info(
    path: &Path,
    size_bytes: u64,
    modified: u64,
) -> (
    String,
    String,
    u32,
    u32,
    Option<String>,
    Option<String>,
    String,
) {
    let fallback = (
        String::new(),
        String::new(),
        0u32,
        0u32,
        None,
        None,
        String::new(),
    );
    let Ok(file) = fs::File::open(path) else {
        return fallback;
    };
    let mut archive = match zip::ZipArchive::new(file) {
        Ok(archive) => archive,
        Err(_) => return fallback,
    };

    let mut opf_path = "content.opf".to_string();
    if let Ok(mut container) = archive.by_name("META-INF/container.xml") {
        let mut text = String::new();
        if container.read_to_string(&mut text).is_ok() {
            let found = xml_attr(&text, "full-path");
            if !found.is_empty() {
                opf_path = found;
            }
        }
    }
    if archive.by_name(&opf_path).is_err() {
        for index in 0..archive.len() {
            if let Ok(entry) = archive.by_index(index)
                && entry.name().to_lowercase().ends_with(".opf")
            {
                opf_path = entry.name().to_string();
                break;
            }
        }
    }
    let opf_xml = {
        let mut opf = match archive.by_name(&opf_path) {
            Ok(opf) => opf,
            Err(_) => return fallback,
        };
        let mut text = String::new();
        if opf.read_to_string(&mut text).is_err() {
            return fallback;
        }
        text
    };

    let mut title = xml_text(&opf_xml, "dc:title");
    if title.is_empty() {
        title = xml_text(&opf_xml, "title");
    }
    let mut author = xml_text(&opf_xml, "dc:creator");
    if author.is_empty() {
        author = xml_text(&opf_xml, "creator");
    }
    let subject = {
        let mut parts = xml_texts(&opf_xml, "dc:subject");
        let description = xml_text(&opf_xml, "dc:description");
        if !description.is_empty() {
            parts.push(clean_title(&strip_tags(&description)));
        }
        parts.join(" ")
    };

    let opf_dir = match opf_path.rfind('/') {
        Some(pos) => opf_path[..=pos].to_string(),
        None => String::new(),
    };
    let resolve = |href: &str| -> String {
        let decoded = href.replace("%20", " ");
        let decoded = decoded.strip_prefix("./").unwrap_or(&decoded);
        format!("{opf_dir}{decoded}")
    };

    let manifest_xml = xml_segment(&opf_xml, "manifest");
    let mut items: Vec<ManifestItem> = Vec::new();
    let mut rest = manifest_xml;
    while let Some(start) = rest.find("<item") {
        let tag = &rest[start..];
        let Some(gt) = tag.find('>') else { break };
        let tag = &tag[..=gt];
        items.push(ManifestItem {
            id: xml_attr(tag, "id"),
            href: xml_attr(tag, "href"),
            media_type: xml_attr(tag, "media-type"),
            properties: xml_attr(tag, "properties"),
        });
        rest = &rest[start + gt + 1..];
    }

    let spine_xml = xml_segment(&opf_xml, "spine");
    let mut spine_ids: Vec<String> = Vec::new();
    let mut rest = spine_xml;
    while let Some(start) = rest.find("<itemref") {
        let tag = &rest[start..];
        let Some(gt) = tag.find('>') else { break };
        let idref = xml_attr(&tag[..=gt], "idref");
        if !idref.is_empty() {
            spine_ids.push(idref);
        }
        rest = &rest[start + gt + 1..];
    }
    let pages = spine_ids.len() as u32;

    let mut words: u64 = 0;
    for idref in &spine_ids {
        if words > 400_000 {
            break;
        }
        let Some(item) = items.iter().find(|item| &item.id == idref) else {
            continue;
        };
        if let Ok(mut doc) = archive.by_name(&resolve(&item.href)) {
            let mut text = String::new();
            let mut limited = doc.by_ref().take(2_000_000);
            if limited.read_to_string(&mut text).is_ok() {
                words += count_words(&text);
            }
        }
    }
    let minutes = if words > 0 {
        ((words / 230).clamp(3, 900)) as u32
    } else {
        0
    };

    // Cover: manifest cover-image first, else the first raster image.
    let cover_item = items
        .iter()
        .find(|item| item.properties.contains("cover-image"))
        .or_else(|| {
            items
                .iter()
                .find(|item| item.media_type.starts_with("image/"))
        });
    let (mut cover, mut cover_color) = (None, None);
    if let Some(item) = cover_item
        && let Ok(mut entry) = archive.by_name(&resolve(&item.href))
    {
        let ext = match item.media_type.as_str() {
            "image/png" => "png",
            "image/gif" => "gif",
            "image/webp" => "webp",
            "image/svg+xml" => "svg",
            _ => "jpg",
        };
        let dir = cover_cache_dir();
        if fs::create_dir_all(&dir).is_ok() {
            let dest = dir.join(format!("{}.{ext}", cover_key(path, size_bytes, modified)));
            let mut bytes = Vec::new();
            if entry.read_to_end(&mut bytes).is_ok()
                && bytes.len() <= 10_000_000
                && fs::write(&dest, &bytes).is_ok()
            {
                cover_color = dominant_color(&dest);
                cover = Some(dest.to_string_lossy().into_owned());
            }
        }
    }

    (title, author, pages, minutes, cover, cover_color, subject)
}

fn filename_parts(path: &Path) -> (String, String) {
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let spaced: String = stem
        .chars()
        .map(|c| if c == '_' || c == '-' { ' ' } else { c })
        .collect();
    let full = clean_title(&spaced);
    if full.ends_with(')') {
        if let Some(open) = full.rfind('(') {
            let inside = full[open + 1..full.len() - 1].trim();
            let is_year = inside.len() == 4 && inside.chars().all(|c| c.is_ascii_digit());
            let has_alpha = inside.chars().any(|c| c.is_alphabetic());
            if !inside.is_empty() && has_alpha && !is_year {
                return (clean_title(&full[..open]), clean_title(inside));
            }
        }
    }
    (full, String::new())
}

// Per-book metadata cache: parsing every EPUB (word counts) and PDF on
// each popup open took ~0.7s for 45 books. Keyed by path+size+mtime via
// cover_key, so changed files re-parse automatically.
#[derive(Serialize, Deserialize, Clone)]
struct CachedMeta {
    title: String,
    author: String,
    pages: u32,
    minutes: u32,
    cover: Option<String>,
    cover_color: Option<String>,
    #[serde(default)]
    subject: String,
}

fn meta_cache_path() -> PathBuf {
    cover_cache_dir().join("meta-cache-v3.json")
}

fn decode_entities(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&#39;", "'")
        .replace("&amp;", "&")
}

// ISBN-like titles (Calibre often stores the ISBN as dc:title) are not
// titles: reject so the filename fallback can provide the real name.
fn looks_like_isbn(title: &str) -> bool {
    let digits = title.chars().filter(|c| c.is_ascii_digit()).count();
    let non_space = title.chars().filter(|c| !c.is_whitespace()).count();
    digits >= 9 && non_space > 0 && digits * 4 >= non_space * 3
}

fn sort_key(title: &str) -> String {
    let lower = title.trim().to_lowercase();
    for article in ["the ", "a ", "an "] {
        if let Some(rest) = lower.strip_prefix(article) {
            return rest.trim_start().to_string();
        }
    }
    lower
}

fn load_meta_cache() -> HashMap<String, CachedMeta> {
    match fs::read_to_string(meta_cache_path()) {
        Ok(text) => serde_json::from_str(&text).unwrap_or_default(),
        Err(_) => HashMap::new(),
    }
}

fn save_meta_cache(cache: &HashMap<String, CachedMeta>) {
    let path = meta_cache_path();
    if let Some(parent) = path.parent()
        && fs::create_dir_all(parent).is_err()
    {
        return;
    }
    if let Ok(text) = serde_json::to_string(cache) {
        let _ = fs::write(&path, text);
    }
}

// Topic classification for books shelved loose in the library root:
// keyword scoring over title/author/subject/filename against the gloss
// topic hints. Books inside a subfolder keep their folder as category.
const TOPICS: &[(&str, &str, &[&str])] = &[
    (
        "ai",
        "AI",
        &[
            "artificial intelligence",
            "machine learning",
            "deep learning",
            "neural network",
            "language model",
            "large language model",
            "transformer",
            "gpt",
            "chatgpt",
            "llm",
            "artificial",
            "neural",
            "agents",
            "robotics",
        ],
    ),
    (
        "programming",
        "Programming",
        &[
            "programming",
            "programmer",
            "code",
            "coding",
            "python",
            "rust",
            "javascript",
            "golang",
            "software engineering",
            "open source",
            "command line",
            "linux",
            "algorithm",
            "algorithms",
            "computer science",
        ],
    ),
    (
        "security",
        "Security",
        &[
            "security",
            "privacy",
            "cryptography",
            "encryption",
            "hacking",
            "cybersecurity",
            "passwords",
        ],
    ),
    (
        "data",
        "Data",
        &[
            "data science",
            "analytics",
            "statistics",
            "statistical",
            "visualization",
            "dataset",
            "data",
        ],
    ),
    (
        "infra",
        "Infrastructure",
        &[
            "infrastructure",
            "cloud",
            "kubernetes",
            "docker",
            "devops",
            "servers",
            "distributed systems",
            "databases",
            "database",
            "gpu",
            "inference",
        ],
    ),
    (
        "startups",
        "Startups",
        &[
            "startup",
            "startups",
            "founder",
            "founders",
            "fundraising",
            "venture capital",
            "entrepreneur",
        ],
    ),
    (
        "money",
        "Money",
        &[
            "personal finance",
            "finance",
            "investing",
            "investment",
            "money",
            "wealth",
            "stock market",
            "trading",
        ],
    ),
    (
        "economics",
        "Economics",
        &[
            "economics",
            "economic",
            "trade",
            "macroeconomics",
            "markets",
            "labour",
            "labor",
            "inflation",
            "monetary",
            "banking",
        ],
    ),
    (
        "science",
        "Science",
        &[
            "physics",
            "biology",
            "chemistry",
            "mathematics",
            "maths",
            "space",
            "astronomy",
            "evolution",
            "universe",
            "science",
            "scientific",
        ],
    ),
    (
        "health",
        "Health",
        &[
            "health",
            "medicine",
            "medical",
            "fitness",
            "nutrition",
            "sleep",
            "diet",
            "longevity",
        ],
    ),
    (
        "mind",
        "Mind",
        &[
            "psychology",
            "psychological",
            "neuroscience",
            "behavior",
            "behaviour",
            "habits",
            "decision",
            "thinking",
            "consciousness",
            "mind",
        ],
    ),
    (
        "design",
        "Design",
        &[
            "design",
            "typography",
            "interface",
            "user experience",
            "ux",
            "architecture",
            "aesthetics",
        ],
    ),
    (
        "product",
        "Product",
        &[
            "product management",
            "product",
            "growth",
            "user research",
            "launches",
        ],
    ),
    (
        "business",
        "Business",
        &[
            "business",
            "strategy",
            "management",
            "companies",
            "corporate",
            "marketing",
            "negotiation",
            "sales",
        ],
    ),
    (
        "work",
        "Work & Careers",
        &[
            "careers",
            "career",
            "hiring",
            "leadership",
            "productivity",
            "remote work",
            "work",
            "jobs",
            "promotion",
        ],
    ),
    (
        "politics",
        "Politics & Society",
        &[
            "politics",
            "political",
            "government",
            "law",
            "society",
            "democracy",
            "power",
        ],
    ),
    (
        "history",
        "History",
        &[
            "history",
            "historical",
            "biography",
            "ancient",
            "century",
            "war",
            "empire",
            "civilization",
        ],
    ),
    (
        "philosophy",
        "Philosophy",
        &[
            "philosophy",
            "philosophical",
            "ethics",
            "stoicism",
            "stoic",
            "aurelius",
            "meaning",
            "religion",
        ],
    ),
    (
        "climate",
        "Climate & Energy",
        &[
            "climate",
            "energy",
            "environment",
            "environmental",
            "sustainability",
            "renewable",
        ],
    ),
    (
        "culture",
        "Culture",
        &[
            "culture", "art", "film", "music", "movies", "media", "games", "fiction", "novel",
        ],
    ),
    (
        "writing",
        "Writing",
        &[
            "writing",
            "writer",
            "storytelling",
            "journalism",
            "rhetoric",
            "argument",
            "persuasion",
            "influence",
            "language",
            "words",
        ],
    ),
    (
        "learning",
        "Learning",
        &[
            "education",
            "learning",
            "study",
            "memory",
            "teaching",
            "note-taking",
            "school",
        ],
    ),
    (
        "tech",
        "Tech & Internet",
        &[
            "internet",
            "technology",
            "tech",
            "platforms",
            "gadgets",
            "social media",
            "software",
        ],
    ),
    (
        "living",
        "Living",
        &[
            "living",
            "life",
            "happiness",
            "relationships",
            "attention",
            "essays",
            "travel",
            "time",
            "ikigai",
            "essentialism",
            "minimalism",
        ],
    ),
    ("unsorted", "Unsorted", &[]),
];

fn keyword_score(text: &str, keywords: &[&str]) -> u32 {
    let tokens: Vec<String> = text
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|t| !t.is_empty())
        .map(|t| t.to_string())
        .collect();
    let normalized = format!(" {} ", tokens.join(" "));
    let mut score = 0u32;
    for keyword in keywords {
        if keyword.contains(' ') || keyword.contains('-') {
            if normalized.contains(&format!(" {} ", keyword.replace('-', " "))) {
                score += 2;
            }
        } else if tokens.iter().any(|t| t == keyword) {
            score += 1;
        }
    }
    score
}

fn best_topic(score: impl Fn(&[&str]) -> u32, minimum: u32, margin: u32) -> Option<String> {
    let mut best = ("Unsorted", 0);
    let mut runner_up = 0;
    for (_, label, keywords) in TOPICS {
        let current = score(keywords);
        if current > best.1 {
            runner_up = best.1;
            best = (label, current);
        } else {
            runner_up = runner_up.max(current);
        }
    }
    (best.1 >= minimum && best.1.saturating_sub(runner_up) >= margin).then(|| best.0.to_owned())
}

fn classify_book(title: &str, author: &str, path: &Path, subject: &str, evidence: &str) -> String {
    let file_stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let primary = format!("{title} {author} {file_stem}");
    best_topic(
        |keywords| {
            let primary_score = keyword_score(&primary, keywords);
            let subject_score = keyword_score(subject, keywords);
            if primary_score == 0 && subject_score < 2 {
                return 0;
            }
            primary_score * 2 + subject_score
        },
        2,
        1,
    )
    .or_else(|| best_topic(|keywords| keyword_score(evidence, keywords), 5, 2))
    .unwrap_or_else(|| "Unsorted".into())
}

fn indexed_topic_evidence(root: &Path) -> rusqlite::Result<HashMap<PathBuf, String>> {
    let state = env::var_os("APOS_BOOK_HOME")
        .map(|home| PathBuf::from(home).join("state"))
        .or_else(|| env::var_os("XDG_STATE_HOME").map(PathBuf::from))
        .unwrap_or_else(|| apos::home_dir().join(".local/state"));
    let db = rusqlite::Connection::open_with_flags(
        state.join("apos-book/library.db"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let mut books = db.prepare(
        "SELECT b.id, b.source_path FROM books b JOIN embedding_indexes e ON e.book_id = b.id",
    )?;
    let mut passages = db.prepare(
        "WITH ordered AS (
             SELECT heading_path, substr(text, 1, 700) AS excerpt,
                    ntile(12) OVER (ORDER BY ord_start, char_start, id) AS section,
                    ord_start, char_start, id
             FROM chunks WHERE book_id = ?1 AND kind = 'paragraph' AND parent_id IS NOT NULL
         ), sampled AS (
             SELECT heading_path, excerpt,
                    row_number() OVER (PARTITION BY section ORDER BY ord_start, char_start, id) AS sample
             FROM ordered
         )
         SELECT heading_path, excerpt FROM sampled WHERE sample <= 3",
    )?;
    let mut result = HashMap::new();
    for row in books.query_map([], |row| {
        Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
    })? {
        let (book_id, source) = row?;
        let path = PathBuf::from(source);
        if path.parent() != Some(root) {
            continue;
        }
        let mut sample = String::new();
        for row in passages.query_map([book_id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })? {
            let (heading, excerpt) = row?;
            sample.push_str(&heading);
            sample.push(' ');
            sample.push_str(&excerpt);
            sample.push(' ');
        }
        result.insert(path, sample);
    }
    Ok(result)
}

fn book_for(
    root: &Path,
    path: &Path,
    favorites: &HashSet<String>,
    cache: &HashMap<String, CachedMeta>,
    evidence: &str,
) -> Option<(Book, Option<(String, CachedMeta)>)> {
    let meta = fs::metadata(path).ok()?;
    let relative = path.strip_prefix(root).unwrap_or(path);
    let id = relative.to_string_lossy().replace('\\', "/");

    let mut components = relative.components();
    let (folder_category, in_folder) = match (components.next(), components.next()) {
        (Some(first), Some(_)) => (first.as_os_str().to_string_lossy().into_owned(), true),
        _ => ("Unsorted".to_string(), false),
    };

    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0);

    let key = cover_key(path, meta.len(), modified);
    let path_text = path.to_string_lossy().into_owned();
    let favorite = favorites.contains(&path_text);
    if let Some(hit) = cache.get(&key) {
        let cover_ok = hit
            .cover
            .as_ref()
            .map(|c| Path::new(c).exists())
            .unwrap_or(true);
        if cover_ok {
            let category = if in_folder {
                folder_category
            } else {
                classify_book(&hit.title, &hit.author, path, &hit.subject, evidence)
            };
            return Some((
                Book {
                    id,
                    path: path_text,
                    title: hit.title.clone(),
                    author: hit.author.clone(),
                    category,
                    pages: hit.pages,
                    minutes: hit.minutes,
                    size_bytes: meta.len(),
                    modified,
                    cover: hit.cover.clone(),
                    cover_color: hit.cover_color.clone(),
                    favorite,
                },
                None,
            ));
        }
    }

    let is_epub = path
        .extension()
        .map(|e| e.to_string_lossy().eq_ignore_ascii_case("epub"))
        .unwrap_or(false);

    let (mut title, mut author, pages, mut minutes, cover, cover_color, subject) = if is_epub {
        let (t, a, p, m, c, cc, s) = epub_info(path, meta.len(), modified);
        (t, a, p, m, c, cc, s)
    } else {
        let mut t = String::new();
        let mut a = String::new();
        let mut p = 0u32;
        let mut s = String::new();
        if let Ok(pdf) = lopdf::Document::load_metadata(path) {
            if let Some(value) = pdf.title {
                t = clean_title(&value);
            }
            if let Some(value) = pdf.author {
                a = clean_title(&value);
            }
            let mut parts = Vec::new();
            if let Some(value) = pdf.subject {
                parts.push(clean_title(&value));
            }
            if let Some(value) = pdf.keywords {
                parts.push(clean_title(&value));
            }
            s = parts.join(" ");
            p = pdf.page_count;
        }
        let m = if p > 0 {
            (u64::from(p) * 2).clamp(3, 900) as u32
        } else {
            (meta.len() / 90_000).clamp(3, 240) as u32
        };
        let (c, cc) = cover_for(path, meta.len(), modified);
        (t, a, p, m, c, cc, s)
    };
    // Filename fallback, with a trailing "(Author)" parenthetical split
    // out: many files carry their only real title/author there (and some
    // EPUBs store the ISBN as dc:title with creator "Unknown").
    let (file_title, file_author) = filename_parts(path);
    if title.is_empty() || looks_like_isbn(&title) {
        title = file_title;
    }
    if author.is_empty() || author.eq_ignore_ascii_case("unknown") {
        author = if !file_author.is_empty() {
            file_author
        } else if author.eq_ignore_ascii_case("unknown") {
            String::new()
        } else {
            author
        };
    }
    if minutes == 0 {
        minutes = (meta.len() / 90_000).clamp(3, 240) as u32;
    }
    let entry = CachedMeta {
        title: title.clone(),
        author: author.clone(),
        pages,
        minutes,
        cover: cover.clone(),
        cover_color: cover_color.clone(),
        subject: subject.clone(),
    };
    let category = if in_folder {
        folder_category
    } else {
        classify_book(&title, &author, path, &subject, evidence)
    };
    let book = Book {
        id,
        path: path_text,
        title,
        author,
        category,
        pages,
        minutes,
        size_bytes: meta.len(),
        modified,
        cover,
        cover_color,
        favorite,
    };
    Some((book, Some((key, entry))))
}

fn collect_paths(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let mut paths: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
    paths.sort();
    for path in paths {
        let Ok(file_type) = fs::symlink_metadata(&path).map(|m| m.file_type()) else {
            continue;
        };
        let ext = path.extension().map(|e| e.to_string_lossy().to_lowercase());
        if file_type.is_dir()
            && path
                .file_name()
                .is_some_and(|name| name != ".apos-duplicates")
        {
            collect_paths(&path, out);
        } else if matches!(ext.as_deref(), Some("pdf") | Some("epub")) {
            out.push(path);
        }
    }
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("fav") && args.len() >= 3 {
        let mut favorites = load_favorites();
        if args[2] == "1" {
            favorites.insert(args[1].clone());
        } else {
            favorites.remove(&args[1]);
        }
        save_favorites(&favorites);
        return;
    }
    if args.first().map(String::as_str) == Some("move") && args.len() >= 4 {
        move_book(Path::new(&args[1]), Path::new(&args[2]), &args[3]);
        return;
    }

    let root = args.first().map(PathBuf::from).unwrap_or_else(default_root);
    let evidence_root = root.canonicalize().unwrap_or_else(|_| root.clone());
    let topic_evidence = indexed_topic_evidence(&evidence_root).unwrap_or_default();
    let favorites = load_favorites();
    let cache = load_meta_cache();

    let mut paths = Vec::new();
    if root.is_dir() {
        collect_paths(&root, &mut paths);
    }

    // Parse in parallel; the cache makes repeat scans near-instant.
    let threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .min(8)
        .max(1);
    let chunk_size = paths.len().div_ceil(threads).max(1);
    let mut books: Vec<Book> = Vec::new();
    let mut fresh: HashMap<String, CachedMeta> = HashMap::new();
    std::thread::scope(|scope| {
        let mut handles = Vec::new();
        for chunk in paths.chunks(chunk_size) {
            let root_ref = &root;
            let favorites_ref = &favorites;
            let cache_ref = &cache;
            let topic_evidence = &topic_evidence;
            let evidence_root = &evidence_root;
            handles.push(scope.spawn(move || {
                let mut local_books: Vec<Book> = Vec::new();
                let mut local_fresh: HashMap<String, CachedMeta> = HashMap::new();
                for path in chunk {
                    let evidence = path
                        .strip_prefix(root_ref)
                        .ok()
                        .and_then(|relative| topic_evidence.get(&evidence_root.join(relative)))
                        .map_or("", String::as_str);
                    if let Some((book, entry)) =
                        book_for(root_ref, path, favorites_ref, cache_ref, evidence)
                    {
                        if let Some((key, meta)) = entry {
                            local_fresh.insert(key, meta);
                        }
                        local_books.push(book);
                    }
                }
                (local_books, local_fresh)
            }));
        }
        for handle in handles {
            if let Ok((local_books, local_fresh)) = handle.join() {
                fresh.extend(local_fresh);
                books.extend(local_books);
            }
        }
    });
    if !fresh.is_empty() {
        let mut merged = cache;
        merged.extend(fresh);
        save_meta_cache(&merged);
    }
    books.sort_by(|a, b| {
        a.category
            .to_lowercase()
            .cmp(&b.category.to_lowercase())
            .then_with(|| sort_key(&a.title).cmp(&sort_key(&b.title)))
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
            .then_with(|| a.id.cmp(&b.id))
    });

    println!(
        "{}",
        serde_json::to_string(&books).unwrap_or_else(|_| "[]".to_string())
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn indexed_passages_categorize_loose_books_with_generic_metadata() {
        let path = Path::new("Untitled.epub");
        let passage =
            "Cryptography, encryption, password security, cybersecurity, privacy and passwords.";
        assert_eq!(classify_book("Untitled", "", path, "", passage), "Security");
        assert_eq!(
            classify_book("Python Programming", "", path, "", passage),
            "Programming"
        );
        assert_eq!(
            classify_book("Untitled", "", path, "", "One password."),
            "Unsorted"
        );
    }

    #[test]
    fn recovery_copies_are_excluded_from_the_shelf() -> anyhow::Result<()> {
        let root = tempfile::tempdir()?;
        let recovery = root.path().join(".apos-duplicates/copy-example");
        let book = root.path().join("Book.epub");
        fs::create_dir_all(&recovery)?;
        fs::write(recovery.join("Copy.epub"), "")?;
        fs::write(&book, "")?;
        let mut paths = Vec::new();
        collect_paths(root.path(), &mut paths);
        assert_eq!(paths, vec![book]);
        Ok(())
    }
}
