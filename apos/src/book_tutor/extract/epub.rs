//! EPUB extraction: container.xml -> OPF spine -> XHTML block scan.
//!
//! Spine files are *not* pages. Dense reflowable EPUBs routinely pack a
//! whole part, or a whole book, into a single XHTML file, so anchoring
//! one page per spine item hands the tutor a 100k-word "page". We split
//! each spine item into synthetic pages at part/chapter markers and at
//! `PAGE_TARGET_WORDS`, then anchor those pages instead. Labels carry
//! the part/chapter context (`PART I · III · 2`) or the first heading,
//! never an invented printed page number.

use std::io::{Cursor, Read, Seek};
use std::ops::Range;
use std::path::Path;

use anyhow::{Context, Result, anyhow};
use zip::ZipArchive;

use super::{Anchor, BlockKind, ExtractedBook, Extractor, RawBlock, collapse_ws, decode_entities};

mod reader;
pub use reader::Reader;

/// Prose words per synthetic EPUB page. 850 keeps a page comfortably
/// inside the tutor's grounded-passage budget while still feeling like
/// a real page (roughly 3-4 printed pages of dense prose).
const PAGE_TARGET_WORDS: usize = 850;

pub struct EpubExtractor;

impl Extractor for EpubExtractor {
    fn extract(&self, path: &Path) -> Result<ExtractedBook> {
        let data = std::fs::read(path).with_context(|| format!("reading {}", path.display()))?;
        extract_epub(&data)
    }
}

pub fn extract_epub(data: &[u8]) -> Result<ExtractedBook> {
    let mut zip = ZipArchive::new(Cursor::new(data)).context("opening EPUB zip")?;
    let (title, author, pages, warnings) = assemble(&mut zip)?;
    let mut book = ExtractedBook {
        title,
        author,
        warnings,
        split_chunks_at_anchor: true,
        ..Default::default()
    };
    for (idx, page) in pages.iter().enumerate() {
        let ord = idx as u64 + 1;
        let label = page.label();
        book.anchors.push(Anchor {
            ord,
            label: label.clone(),
        });
        for (kind, text) in &page.blocks {
            book.blocks.push(RawBlock {
                kind: kind.clone(),
                text: text.clone(),
                ord,
                label: label.clone(),
            });
        }
    }
    Ok(book)
}

type Assembly = (Option<String>, Option<String>, Vec<PageGroup>, Vec<String>);

fn assemble<R: Read + Seek>(zip: &mut ZipArchive<R>) -> Result<Assembly> {
    let container = read_zip_string(zip, "META-INF/container.xml")?;
    let opf_path = find_attribute(&container, "full-path")
        .ok_or_else(|| anyhow!("META-INF/container.xml has no rootfile full-path"))?;
    let opf_dir = Path::new(&opf_path)
        .parent()
        .map(|p| p.to_path_buf())
        .unwrap_or_default();
    let opf = read_zip_string(zip, &opf_path)?;
    let title = find_tag_text(&opf, "dc:title");
    let author = find_tag_text(&opf, "dc:creator");
    let manifest = parse_items(&opf);
    let spine = parse_spine(&opf);
    if spine.is_empty() {
        return Err(anyhow!("EPUB spine is empty"));
    }

    let mut warnings = Vec::new();
    let mut pages = PageAssembler::default();
    for (spine_idx, idref) in spine.iter().enumerate() {
        let Some(href) = manifest.get(idref) else {
            warnings.push(format!("spine item {idref} missing from manifest"));
            continue;
        };
        let item_path = join_href(&opf_dir, href);
        let Ok(xhtml) = read_zip_string(zip, &item_path) else {
            warnings.push(format!("cannot read spine item {item_path}"));
            continue;
        };
        let blocks = scan_blocks(&xhtml);
        if blocks.is_empty() {
            // Cover/divider spine items: no anchor, no empty page.
            continue;
        }
        // Headless books (e.g. Meditations) still need a stable label
        // per spine item; without a heading, fall back to its position.
        let fallback = blocks.iter().find_map(|block| {
            matches!(block.kind, BlockKind::Heading(_)).then(|| block.text.clone())
        });
        let first_page = pages.pages.len();
        pages.begin_spine(spine_idx + 1, fallback);
        for ScannedBlock { kind, text, range } in blocks {
            if text.is_empty() {
                continue;
            }
            match kind {
                BlockKind::Heading(1 | 2) => {
                    pages.set_part(text.clone());
                    pages.add(kind, text, range);
                }
                BlockKind::Heading(_) => {
                    pages.set_chapter(text.clone());
                    pages.add(kind, text, range);
                }
                _ if is_chapter_marker(&kind, &text) => {
                    // 1984 marks chapters with a standalone roman-numeral
                    // paragraph. Promote it to a heading so the heading
                    // path reads `PART I › III` without duplicating text.
                    pages.set_chapter(text.clone());
                    pages.add(BlockKind::Heading(3), text, range);
                }
                _ => pages.add_block(kind, text, range),
            }
        }
        pages.end_spine_item();
        let spine_pages = &mut pages.pages[first_page..];
        let body_start = xhtml
            .find("<body")
            .and_then(|start| find_tag_end(&xhtml[start..]).map(|end| start + end + 1))
            .unwrap_or(0);
        let body_end = xhtml.rfind("</body").unwrap_or(xhtml.len());
        for idx in 0..spine_pages.len() {
            let (previous, rest) = spine_pages.split_at_mut(idx);
            let (page, next) = rest.split_first_mut().unwrap();
            page.source.clone_from(&item_path);
            let overlaps_previous = previous
                .last()
                .is_some_and(|p| p.last_block_end > page.range.start);
            let overlaps_next = next
                .first()
                .is_some_and(|p| page.last_block_end > p.range.start);
            if overlaps_previous || overlaps_next {
                page.range.end = page.range.start;
                continue;
            }
            page.range.start = if idx == 0 {
                body_start.min(page.range.start)
            } else {
                page.range.start
            };
            page.range.end = next
                .first()
                .map_or(body_end.max(page.last_block_end), |p| p.range.start);
        }
    }

    if pages.pages.is_empty() {
        return Err(anyhow!("EPUB produced no text blocks"));
    }
    Ok((title, author, pages.pages, warnings))
}

#[derive(Debug)]
struct PageGroup {
    source: String,
    range: Range<usize>,
    last_block_end: usize,
    blocks: Vec<(BlockKind, String)>,
    part: Option<String>,
    chapter: Option<String>,
    /// Label used when the book has no part/chapter headings at all.
    fallback: Option<String>,
    /// 0-based page index inside the current part/chapter. The first
    /// page has no numeric suffix; later pages get ` · 2`, ` · 3`, …
    page_no: u64,
    words: usize,
}

impl PageGroup {
    fn has_content(&self) -> bool {
        self.blocks
            .iter()
            .any(|(kind, _)| !matches!(kind, BlockKind::Heading(_)))
    }

    fn label(&self) -> String {
        let base = match (&self.part, &self.chapter) {
            (Some(part), Some(chapter)) if !part.eq_ignore_ascii_case(chapter) => {
                format!("{part} · {chapter}")
            }
            (Some(part), _) => part.clone(),
            (None, Some(chapter)) => chapter.clone(),
            (None, None) => self
                .fallback
                .clone()
                .unwrap_or_else(|| "Section".to_string()),
        };
        if self.page_no > 0 {
            format!("{base} · {}", self.page_no + 1)
        } else {
            base
        }
    }
}

#[derive(Default)]
struct PageAssembler {
    pages: Vec<PageGroup>,
    current: Option<PageGroup>,
    part: Option<String>,
    chapter: Option<String>,
    fallback: Option<String>,
    page_no: u64,
}

impl PageAssembler {
    /// Start a spine item: numbering is local to it, and `fallback`
    /// labels files that carry no headings at all.
    fn begin_spine(&mut self, index: usize, first_heading: Option<String>) {
        self.flush();
        self.fallback = first_heading.or_else(|| Some(format!("Section {index}")));
        self.page_no = 0;
    }

    /// A level-1/2 heading starts a new part chapter. If the current
    /// page has prose, close it; if it only holds headings (a title page
    /// or a part opener), relabel that page instead of emitting an empty
    /// one.
    fn set_part(&mut self, text: String) {
        if self.part.as_deref() == Some(text.as_str()) {
            return;
        }
        match self.current.as_mut() {
            Some(page) if page.has_content() => self.flush(),
            Some(page) => {
                page.part = Some(text.clone());
                page.chapter = None;
                page.page_no = 0;
            }
            None => {}
        }
        self.part = Some(text);
        self.chapter = None;
        self.page_no = 0;
    }

    fn set_chapter(&mut self, text: String) {
        if self.chapter.as_deref() == Some(text.as_str()) {
            return;
        }
        match self.current.as_mut() {
            Some(page) if page.has_content() => self.flush(),
            Some(page) => {
                page.chapter = Some(text.clone());
                page.page_no = 0;
            }
            None => {}
        }
        self.chapter = Some(text);
        self.page_no = 0;
    }

    fn ensure_page(&mut self) {
        if self.current.is_none() {
            self.current = Some(PageGroup {
                source: String::new(),
                range: 0..0,
                last_block_end: 0,
                blocks: Vec::new(),
                part: self.part.clone(),
                chapter: self.chapter.clone(),
                fallback: self.fallback.clone(),
                page_no: self.page_no,
                words: 0,
            });
        }
    }

    fn add(&mut self, kind: BlockKind, text: String, range: Range<usize>) {
        let words = word_count(&text);
        if self
            .current
            .as_ref()
            .is_some_and(|page| page.words > 0 && page.words + words > PAGE_TARGET_WORDS)
        {
            self.flush();
            self.page_no += 1;
        }
        self.ensure_page();
        let page = self.current.as_mut().unwrap();
        if page.blocks.is_empty() {
            page.range.start = range.start;
        }
        page.last_block_end = range.end;
        page.words += words;
        page.blocks.push((kind, text));
    }

    fn add_block(&mut self, kind: BlockKind, text: String, range: Range<usize>) {
        // A single pathological paragraph must not swallow a page.
        if matches!(kind, BlockKind::Paragraph | BlockKind::ListItem)
            && word_count(&text) > PAGE_TARGET_WORDS
        {
            for piece in split_long_text(&text, PAGE_TARGET_WORDS) {
                self.add(BlockKind::Paragraph, piece, range.clone());
            }
        } else {
            self.add(kind, text, range);
        }
    }

    fn flush(&mut self) {
        if let Some(page) = self.current.take() {
            if !page.blocks.is_empty() {
                self.pages.push(page);
            }
        }
    }

    /// A spine boundary is a page boundary; `begin_spine` restarts the
    /// local page numbering.
    fn end_spine_item(&mut self) {
        self.flush();
    }
}

fn word_count(text: &str) -> usize {
    text.split_whitespace().count()
}

fn is_chapter_marker(kind: &BlockKind, text: &str) -> bool {
    if !matches!(kind, BlockKind::Paragraph | BlockKind::ListItem) {
        return false;
    }
    let text = text.trim();
    (1..=7).contains(&text.len())
        && text
            .chars()
            .all(|c| matches!(c, 'I' | 'V' | 'X' | 'L' | 'C' | 'D' | 'M'))
}

/// Split an oversized block at sentence boundaries, never mid-word.
fn split_long_text(text: &str, max_words: usize) -> Vec<String> {
    if word_count(text) <= max_words {
        return vec![text.to_string()];
    }
    let mut out = Vec::new();
    let mut current = String::new();
    let mut current_words = 0;
    for sentence in text.split_inclusive(|c: char| matches!(c, '.' | '!' | '?')) {
        let sentence = sentence.trim();
        if sentence.is_empty() {
            continue;
        }
        let words = word_count(sentence);
        if current_words > 0 && current_words + words > max_words {
            out.push(std::mem::take(&mut current).trim().to_string());
            current_words = 0;
        }
        if !current.is_empty() {
            current.push(' ');
        }
        current.push_str(sentence);
        current_words += words;
        if current_words >= max_words {
            out.push(std::mem::take(&mut current).trim().to_string());
            current_words = 0;
        }
    }
    if !current.trim().is_empty() {
        out.push(current.trim().to_string());
    }
    out
}

fn read_zip_string<R: Read + Seek>(zip: &mut ZipArchive<R>, name: &str) -> Result<String> {
    let mut file = zip
        .by_name(name)
        .with_context(|| format!("EPUB entry {name} missing"))?;
    let mut buf = String::new();
    file.read_to_string(&mut buf)
        .with_context(|| format!("reading EPUB entry {name}"))?;
    Ok(buf)
}

fn join_href(base: &Path, href: &str) -> String {
    let href = href.split('#').next().unwrap_or(href);
    let mut parts: Vec<&str> = base.iter().filter_map(|c| c.to_str()).collect();
    for part in href.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            other => parts.push(other),
        }
    }
    parts.join("/")
}

/// Value of the first `attr="..."` (or `'...'` or bare) in a fragment.
fn find_attribute(fragment: &str, attr: &str) -> Option<String> {
    let needle = format!("{attr}=");
    let start = fragment.find(&needle)? + needle.len();
    let rest = &fragment[start..];
    let mut chars = rest.chars();
    match chars.next()? {
        '"' => {
            let end = rest[1..].find('"')? + 1;
            Some(rest[1..end].to_string())
        }
        '\'' => {
            let end = rest[1..].find('\'')? + 1;
            Some(rest[1..end].to_string())
        }
        _ => {
            let end = rest.find(|c: char| c.is_whitespace() || c == '>' || c == '/')?;
            Some(rest[..end].to_string())
        }
    }
}

fn find_tag_text(xml: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}");
    let start = xml.find(&open)?;
    let gt = xml[start..].find('>')? + start;
    let text_start = gt + 1;
    let close = format!("</{tag}>");
    let end = xml[text_start..].find(&close)? + text_start;
    let stripped = strip_tags(&xml[text_start..end]);
    let text = collapse_ws(&decode_entities(&stripped));
    (!text.is_empty()).then_some(text)
}

fn strip_tags(xml: &str) -> String {
    let mut out = String::new();
    let mut in_tag = false;
    for c in xml.chars() {
        match c {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(c),
            _ => {}
        }
    }
    out
}

/// Parse `id -> href` from OPF `<item .../>` tags.
fn parse_items(opf: &str) -> std::collections::HashMap<String, String> {
    let mut map = std::collections::HashMap::new();
    for tag in all_tags(opf, "item") {
        if let (Some(id), Some(href)) = (find_attribute(&tag, "id"), find_attribute(&tag, "href")) {
            map.insert(id, href);
        }
    }
    map
}

fn parse_spine(opf: &str) -> Vec<String> {
    all_tags(opf, "itemref")
        .iter()
        .filter_map(|tag| find_attribute(tag, "idref"))
        .collect()
}

/// Every `<name ...>` tag as a substring (for attribute scanning).
fn all_tags(xml: &str, name: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = xml;
    loop {
        let Some(pos) = rest.find(&format!("<{name}")) else {
            break;
        };
        let after = &rest[pos..];
        // next char after the tag name must be ws, '/' or '>'
        let boundary = after.chars().nth(name.len() + 1);
        if !matches!(
            boundary,
            Some(' ') | Some('\t') | Some('\n') | Some('\r') | Some('/') | Some('>')
        ) {
            rest = &after[name.len() + 1..];
            continue;
        }
        let Some(end) = after.find('>') else { break };
        out.push(after[..=end].to_string());
        rest = &after[end + 1..];
    }
    out
}

struct ScannedBlock {
    kind: BlockKind,
    text: String,
    range: Range<usize>,
}

struct Collector {
    start: usize,
    kind: BlockKind,
    depth: usize,
    text: String,
}

fn block_kind(tag: &str) -> Option<BlockKind> {
    match tag {
        "h1" => Some(BlockKind::Heading(1)),
        "h2" => Some(BlockKind::Heading(2)),
        "h3" => Some(BlockKind::Heading(3)),
        "h4" => Some(BlockKind::Heading(4)),
        "h5" | "h6" => Some(BlockKind::Heading(5)),
        "p" | "blockquote" => Some(BlockKind::Paragraph),
        "li" => Some(BlockKind::ListItem),
        "pre" => Some(BlockKind::Code),
        "tr" => Some(BlockKind::Table),
        _ => None,
    }
}

/// Scan XHTML into blocks. Inline markup is stripped; nested block tags
/// increment a depth counter so a `<p>` inside an `<li>` stays one block.
fn scan_blocks(xhtml: &str) -> Vec<ScannedBlock> {
    let mut blocks = Vec::new();
    let mut current: Option<Collector> = None;
    let mut tokens = Tokenizer::new(xhtml);
    while !tokens.rest.is_empty() {
        let start = xhtml.len() - tokens.rest.len();
        let Some(token) = tokens.next() else { break };
        match token {
            Token::Text(text) => {
                if let Some(c) = &mut current {
                    c.text.push_str(&text);
                }
            }
            Token::Tag {
                name,
                closing,
                self_closing,
                ..
            } => {
                if name == "br" || name == "hr" {
                    if let Some(c) = &mut current {
                        c.text.push(if matches!(c.kind, BlockKind::Code) {
                            '\n'
                        } else {
                            ' '
                        });
                    }
                    continue;
                }
                if name == "img" && !closing {
                    if let Some(alt) = tokens.last_alt.take() {
                        if let Some(c) = &mut current {
                            c.text.push_str(&format!(" [figure: {alt}] "));
                        }
                    }
                    continue;
                }
                let kind = block_kind(&name);
                if closing {
                    // only block-level closers end/decrement a block;
                    // inline closers (</b>, </i>, ...) never do
                    if kind.is_some() {
                        if let Some(c) = &mut current {
                            if c.depth == 0 {
                                let finished = current.take().unwrap();
                                push_block(&mut blocks, finished, xhtml.len() - tokens.rest.len());
                            } else {
                                c.depth -= 1;
                            }
                        }
                    }
                    continue;
                }
                if self_closing {
                    continue;
                }
                match (&mut current, kind) {
                    (None, Some(kind)) => {
                        current = Some(Collector {
                            start,
                            kind,
                            depth: 0,
                            text: String::new(),
                        });
                    }
                    (Some(c), Some(_)) => {
                        c.depth += 1;
                        c.text.push(' ');
                    }
                    (Some(c), None) => {
                        if c.kind == BlockKind::Table && name == "td" {
                            c.text.push_str(" | ");
                        }
                    }
                    (None, None) => {}
                }
            }
        }
    }
    if let Some(c) = current {
        push_block(&mut blocks, c, xhtml.len());
    }
    blocks
}

fn push_block(blocks: &mut Vec<ScannedBlock>, collector: Collector, end: usize) {
    let decoded = decode_entities(&collector.text);
    let cleaned = match collector.kind {
        BlockKind::Code => decoded
            .lines()
            .map(|line| line.trim_end())
            .collect::<Vec<_>>()
            .join("\n")
            .trim()
            .to_string(),
        _ => collapse_ws(&decoded)
            .trim_matches(|c| c == '|' || c == ' ')
            .trim()
            .to_string(),
    };
    if !cleaned.is_empty() {
        blocks.push(ScannedBlock {
            kind: collector.kind,
            text: cleaned,
            range: collector.start..end,
        });
    }
}

enum Token<'a> {
    Text(String),
    Tag {
        name: String,
        closing: bool,
        self_closing: bool,
        raw: &'a str,
    },
}

/// Minimal tag/text tokenizer for XHTML fragments.
struct Tokenizer<'a> {
    rest: &'a str,
    last_alt: Option<String>,
}

impl<'a> Tokenizer<'a> {
    fn new(input: &'a str) -> Self {
        Self {
            rest: input,
            last_alt: None,
        }
    }
}

impl<'a> Iterator for Tokenizer<'a> {
    type Item = Token<'a>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.rest.is_empty() {
            return None;
        }
        if let Some(stripped) = self.rest.strip_prefix('<') {
            // comments and declarations
            if let Some(after) = stripped.strip_prefix("!--") {
                self.rest = match after.find("-->") {
                    Some(end) => &after[end + 3..],
                    None => "",
                };
                return Some(Token::Text(String::new()));
            }
            let Some(end) = find_tag_end(stripped) else {
                self.rest = "";
                return None;
            };
            let inside = &stripped[..end];
            self.rest = &stripped[end + 1..];
            let closing = inside.starts_with('/');
            let self_closing = inside.trim_end().ends_with('/');
            let name_src = inside.trim_start_matches('/');
            let name: String = name_src
                .chars()
                .take_while(|c| c.is_ascii_alphanumeric() || *c == ':')
                .collect::<String>()
                .to_lowercase();
            if name == "img" {
                self.last_alt = find_attribute(inside, "alt")
                    .map(|alt| collapse_ws(&decode_entities(&alt)))
                    .filter(|alt| !alt.is_empty());
            }
            return Some(Token::Tag {
                name,
                closing,
                self_closing,
                raw: inside,
            });
        }
        let end = self.rest.find('<').unwrap_or(self.rest.len());
        let text = &self.rest[..end];
        self.rest = &self.rest[end..];
        Some(Token::Text(text.to_string()))
    }
}

fn find_tag_end(inside: &str) -> Option<usize> {
    let mut quote: Option<char> = None;
    for (i, c) in inside.char_indices() {
        match quote {
            Some(q) if c == q => quote = None,
            Some(_) => {}
            None if c == '"' || c == '\'' => quote = Some(c),
            None if c == '>' => return Some(i),
            None => {}
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    fn synthetic_epub() -> Vec<u8> {
        let mut buf = Cursor::new(Vec::new());
        {
            let mut zip = zip::ZipWriter::new(&mut buf);
            let opts =
                SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
            zip.start_file("META-INF/container.xml", opts).unwrap();
            zip.write_all(b"<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>").unwrap();
            zip.start_file("OEBPS/content.opf", opts).unwrap();
            zip.write_all(br#"<?xml version="1.0"?><package><metadata><dc:title>Synthetic Book</dc:title><dc:creator>Ada Lovelace</dc:creator></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#).unwrap();
            zip.start_file("OEBPS/c1.xhtml", opts).unwrap();
            zip.write_all(b"<html><body><h1>Chapter One</h1><p>Pointers &amp; arrays.</p><pre>int *p;</pre></body></html>").unwrap();
            zip.start_file("OEBPS/c2.xhtml", opts).unwrap();
            zip.write_all(b"<html><body><h2>Memory</h2><p>Later content here.</p></body></html>")
                .unwrap();
            zip.finish().unwrap();
        }
        buf.into_inner()
    }

    #[test]
    fn epub_extracts_spine_anchors_and_blocks() {
        let book = extract_epub(&synthetic_epub()).unwrap();
        assert_eq!(book.title.as_deref(), Some("Synthetic Book"));
        assert_eq!(book.author.as_deref(), Some("Ada Lovelace"));
        assert!(book.split_chunks_at_anchor);
        assert_eq!(book.anchors.len(), 2);
        assert_eq!(book.anchors[0].label, "Chapter One");
        assert_eq!(book.anchors[1].label, "Memory");
        assert!(book.blocks.iter().any(|b| b.text.contains("int *p;")));
        assert!(
            book.blocks
                .iter()
                .any(|b| b.text.contains("Pointers & arrays."))
        );
        assert_eq!(book.blocks[0].ord, 1);
        assert_eq!(
            *book.blocks.last().unwrap(),
            RawBlock {
                kind: BlockKind::Paragraph,
                text: "Later content here.".to_string(),
                ord: 2,
                label: "Memory".to_string(),
            }
        );
    }

    #[test]
    fn epub_splits_dense_spine_items_into_pages() {
        let mut buf = Cursor::new(Vec::new());
        {
            let mut zip = zip::ZipWriter::new(&mut buf);
            let opts =
                SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
            zip.start_file("META-INF/container.xml", opts).unwrap();
            zip.write_all(b"<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>").unwrap();
            zip.start_file("OEBPS/content.opf", opts).unwrap();
            zip.write_all(br#"<?xml version="1.0"?><package><metadata><dc:title>Dense</dc:title></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#).unwrap();
            let mut body = String::from("<html><body><h2>PART I</h2><p>I</p>");
            let para = "word ".repeat(100);
            for _ in 0..10 {
                body.push_str("<p>");
                body.push_str(&para);
                body.push_str("</p>");
            }
            body.push_str("</body></html>");
            zip.start_file("OEBPS/c1.xhtml", opts).unwrap();
            zip.write_all(body.as_bytes()).unwrap();
            zip.finish().unwrap();
        }
        let book = extract_epub(&buf.into_inner()).unwrap();
        assert_eq!(book.anchors.len(), 2, "{:?}", book.anchors);
        assert_eq!(book.anchors[0].label, "PART I · I");
        assert_eq!(book.anchors[1].label, "PART I · I · 2");
        assert_eq!(book.blocks.first().unwrap().ord, 1);
        assert_eq!(book.blocks.last().unwrap().ord, 2);
        // The roman-numeral marker becomes a real heading block.
        assert!(
            book.blocks
                .iter()
                .any(|b| b.kind == BlockKind::Heading(3) && b.text == "I")
        );
        let words_on_page = |ord: u64| {
            book.blocks
                .iter()
                .filter(|b| b.ord == ord)
                .map(|b| b.text.split_whitespace().count())
                .sum::<usize>()
        };
        assert!(words_on_page(1) > 700 && words_on_page(1) < 1000);
        assert!(words_on_page(2) < 400);
    }

    #[test]
    fn epub_labels_headless_spine_items_by_position() {
        let mut buf = Cursor::new(Vec::new());
        {
            let mut zip = zip::ZipWriter::new(&mut buf);
            let opts =
                SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
            zip.start_file("META-INF/container.xml", opts).unwrap();
            zip.write_all(b"<?xml version=\"1.0\"?><container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>").unwrap();
            zip.start_file("OEBPS/content.opf", opts).unwrap();
            zip.write_all(br#"<?xml version="1.0"?><package><metadata><dc:title>Headless</dc:title></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#).unwrap();
            zip.start_file("OEBPS/c1.xhtml", opts).unwrap();
            zip.write_all(b"<html><body><p>First file, no headings at all.</p></body></html>")
                .unwrap();
            zip.start_file("OEBPS/c2.xhtml", opts).unwrap();
            zip.write_all(b"<html><body><p>Second file, still no headings.</p></body></html>")
                .unwrap();
            zip.finish().unwrap();
        }
        let book = extract_epub(&buf.into_inner()).unwrap();
        assert_eq!(book.anchors.len(), 2);
        assert_eq!(book.anchors[0].label, "Section 1");
        assert_eq!(book.anchors[1].label, "Section 2");
        assert_eq!(book.blocks[0].ord, 1);
        assert_eq!(book.blocks[1].ord, 2);
    }

    #[test]
    fn scan_blocks_handles_tables_and_nesting() {
        let blocks = scan_blocks(
            "<ul><li>first <b>item</b><ul><li>nested</li></ul></li></ul><table><tr><td>a</td><td>1</td></tr></table>",
        );
        assert!(
            blocks
                .iter()
                .any(|b| b.kind == BlockKind::ListItem && b.text.contains("first item nested"))
        );
        assert!(
            blocks
                .iter()
                .any(|b| b.kind == BlockKind::Table && b.text == "a | 1")
        );
    }
}
