//! EPUB extraction: container.xml -> OPF spine -> XHTML block scan.
//! Anchors are spine items (`ord` = spine position); the label is the
//! first heading inside the item, so citations read as chapters, never
//! as invented page numbers.

use std::io::{Cursor, Read};
use std::path::Path;

use anyhow::{Context, Result, anyhow};
use zip::ZipArchive;

use super::{Anchor, BlockKind, ExtractedBook, Extractor, RawBlock, collapse_ws, decode_entities};

pub struct EpubExtractor;

impl Extractor for EpubExtractor {
    fn extract(&self, path: &Path) -> Result<ExtractedBook> {
        let data = std::fs::read(path).with_context(|| format!("reading {}", path.display()))?;
        extract_epub(&data)
    }
}

pub fn extract_epub(data: &[u8]) -> Result<ExtractedBook> {
    let mut zip = ZipArchive::new(Cursor::new(data)).context("opening EPUB zip")?;
    let container = read_zip_string(&mut zip, "META-INF/container.xml")?;
    let opf_path = find_attribute(&container, "full-path")
        .ok_or_else(|| anyhow!("META-INF/container.xml has no rootfile full-path"))?;
    let opf_dir = Path::new(&opf_path)
        .parent()
        .map(|p| p.to_path_buf())
        .unwrap_or_default();
    let opf = read_zip_string(&mut zip, &opf_path)?;
    let title = find_tag_text(&opf, "dc:title");
    let manifest = parse_items(&opf);
    let spine = parse_spine(&opf);
    if spine.is_empty() {
        return Err(anyhow!("EPUB spine is empty"));
    }

    let mut book = ExtractedBook {
        title,
        ..Default::default()
    };
    for (idx, idref) in spine.iter().enumerate() {
        let Some(href) = manifest.get(idref) else {
            book.warnings
                .push(format!("spine item {idref} missing from manifest"));
            continue;
        };
        let item_path = join_href(&opf_dir, href);
        let Ok(xhtml) = read_zip_string(&mut zip, &item_path) else {
            book.warnings
                .push(format!("cannot read spine item {item_path}"));
            continue;
        };
        let blocks = scan_blocks(&xhtml);
        let heading_label = blocks.iter().find_map(|(kind, text)| {
            matches!(kind, BlockKind::Heading(1) | BlockKind::Heading(2)).then(|| text.clone())
        });
        let ord = idx as u64 + 1;
        let label = heading_label.unwrap_or_else(|| format!("Section {}", idx + 1));
        book.anchors.push(Anchor {
            ord,
            label: label.clone(),
        });
        for (kind, text) in blocks {
            if text.is_empty() {
                continue;
            }
            book.blocks.push(RawBlock {
                kind,
                text,
                ord,
                label: label.clone(),
            });
        }
    }
    if book.blocks.is_empty() {
        return Err(anyhow!("EPUB produced no text blocks"));
    }
    Ok(book)
}

fn read_zip_string(zip: &mut ZipArchive<Cursor<&[u8]>>, name: &str) -> Result<String> {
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
    let start = xml.find(&open)? + xml.find('>').map(|_| ()).map_or(0usize, |_| 0);
    let _ = start;
    let gt = xml[xml.find(&open)?..].find('>').unwrap() + xml.find(&open)?;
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

struct Collector {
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
pub fn scan_blocks(xhtml: &str) -> Vec<(BlockKind, String)> {
    let mut blocks = Vec::new();
    let mut current: Option<Collector> = None;
    let mut tokens = Tokenizer::new(xhtml);
    while let Some(token) = tokens.next() {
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
                                push_block(&mut blocks, finished);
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
        push_block(&mut blocks, c);
    }
    blocks
}

fn push_block(blocks: &mut Vec<(BlockKind, String)>, collector: Collector) {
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
        blocks.push((collector.kind, cleaned));
    }
}

enum Token {
    Text(String),
    Tag {
        name: String,
        closing: bool,
        self_closing: bool,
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

impl Iterator for Tokenizer<'_> {
    type Item = Token;

    fn next(&mut self) -> Option<Token> {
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
                return self.next();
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
                .take_while(|c| c.is_ascii_alphanumeric())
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
            zip.write_all(br#"<?xml version="1.0"?><package><metadata><dc:title>Synthetic Book</dc:title></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#).unwrap();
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
    fn scan_blocks_handles_tables_and_nesting() {
        let blocks = scan_blocks(
            "<ul><li>first <b>item</b><ul><li>nested</li></ul></li></ul><table><tr><td>a</td><td>1</td></tr></table>",
        );
        assert!(
            blocks
                .iter()
                .any(|(k, t)| *k == BlockKind::ListItem && t.contains("first item nested"))
        );
        assert!(
            blocks
                .iter()
                .any(|(k, t)| *k == BlockKind::Table && t == "a | 1")
        );
    }
}
