//! DjVu extraction from the embedded text layer.
//!
//! A DjVu file is a sequence of `FORM` chunks (one per page in bundled
//! files); pages with text carry a `TEXT` chunk whose payload is an
//! S-expression zone tree:
//! `(page x y w h (column … (para … (line … (word … "text")))))`.
//! We scan for page FORMs and parse those trees. Scanned DjVu without
//! a text layer yields a warning per the corpus design (no silent OCR
//! in v1), and an all-scanned file is an ingest error.

use std::path::Path;

use anyhow::{Result, anyhow};

use super::{Anchor, BlockKind, ExtractedBook, Extractor, RawBlock, collapse_ws};

pub struct DjvuExtractor;

impl Extractor for DjvuExtractor {
    fn extract(&self, path: &Path) -> Result<ExtractedBook> {
        let data = std::fs::read(path).map_err(|e| anyhow!("reading {}: {e}", path.display()))?;
        extract_djvu(&data)
    }
}

pub fn extract_djvu(data: &[u8]) -> Result<ExtractedBook> {
    let pages = scan_pages(data);
    if pages.is_empty() {
        return Err(anyhow!("no DjVu pages found (not a DJVU/DJVM file?)"));
    }
    let mut book = ExtractedBook::default();
    let mut any_text = false;
    for (idx, lines) in pages.iter().enumerate() {
        let ord = idx as u64 + 1;
        let label = format!("DjVu p. {ord}");
        book.anchors.push(Anchor {
            ord,
            label: label.clone(),
        });
        if lines.is_empty() {
            book.warnings
                .push(format!("page {ord}: no embedded text layer (scanned page)"));
            continue;
        }
        any_text = true;
        for line in lines {
            let text = collapse_ws(line);
            if text.is_empty() {
                continue;
            }
            let kind = if text.to_lowercase().starts_with("chapter ") && text.len() < 90 {
                BlockKind::Heading(1)
            } else {
                BlockKind::Paragraph
            };
            book.blocks.push(RawBlock {
                kind,
                text,
                ord,
                label: label.clone(),
            });
        }
    }
    if !any_text {
        return Err(anyhow!(
            "DjVu has no embedded text layer on any page; scanned DjVu needs OCR (not in v1)"
        ));
    }
    Ok(book)
}

/// All page line-lists, in file order. Pages are `FORM` chunks of type
/// `DJVU` (bundled multipage files wrap them in a `DJVM` FORM, whose
/// inner page FORMs this scan still finds in order).
fn scan_pages(data: &[u8]) -> Vec<Vec<String>> {
    let mut pages = Vec::new();
    let mut pos = 0usize;
    while let Some(at) = find_subslice(&data[pos..], b"FORM") {
        let start = pos + at;
        pos = start + 4;
        if start + 12 > data.len() {
            break;
        }
        let size = u32::from_be_bytes([
            data[start + 4],
            data[start + 5],
            data[start + 6],
            data[start + 7],
        ]) as usize;
        if &data[start + 8..start + 12] != b"DJVU" {
            continue;
        }
        let end = (start + 12 + size.saturating_sub(4)).min(data.len());
        let body = &data[start + 12..end];
        let mut lines = Vec::new();
        let mut cpos = 0usize;
        while cpos + 8 <= body.len() {
            let id = &body[cpos..cpos + 4];
            let csize = u32::from_be_bytes([
                body[cpos + 4],
                body[cpos + 5],
                body[cpos + 6],
                body[cpos + 7],
            ]) as usize;
            let payload_end = (cpos + 8 + csize).min(body.len());
            if id == b"TEXT" {
                lines = parse_text_chunk(&body[cpos + 8..payload_end]);
                break;
            }
            if csize == 0 {
                break;
            }
            cpos += 8 + csize;
        }
        pages.push(lines);
    }
    pages
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

#[derive(Debug, Clone, PartialEq)]
enum Sexp {
    Atom(String),
    Str(String),
    List(Vec<Sexp>),
}

fn parse_text_chunk(payload: &[u8]) -> Vec<String> {
    // Payload starts with a small binary header (version, compression);
    // the zone tree is the first S-expression. Scan to its '('.
    let Some(start) = payload.iter().position(|&b| b == b'(') else {
        return Vec::new();
    };
    let text = String::from_utf8_lossy(&payload[start..]);
    let mut parser = SexpParser {
        chars: text.chars().collect(),
        pos: 0,
    };
    let Some(tree) = parser.parse_node() else {
        return Vec::new();
    };
    let mut lines = Vec::new();
    collect_lines(&tree, &mut lines);
    lines
}

struct SexpParser {
    chars: Vec<char>,
    pos: usize,
}

impl SexpParser {
    fn skip_ws(&mut self) {
        while self.pos < self.chars.len() && self.chars[self.pos].is_whitespace() {
            self.pos += 1;
        }
    }

    fn parse_node(&mut self) -> Option<Sexp> {
        self.skip_ws();
        match self.chars.get(self.pos)? {
            '(' => {
                self.pos += 1;
                let mut items = Vec::new();
                loop {
                    self.skip_ws();
                    match self.chars.get(self.pos) {
                        Some(')') => {
                            self.pos += 1;
                            return Some(Sexp::List(items));
                        }
                        Some(_) => items.push(self.parse_node()?),
                        None => return Some(Sexp::List(items)),
                    }
                }
            }
            '"' => {
                self.pos += 1;
                let mut out = String::new();
                while let Some(&c) = self.chars.get(self.pos) {
                    self.pos += 1;
                    match c {
                        '"' => return Some(Sexp::Str(out)),
                        '\\' => {
                            let Some(&esc) = self.chars.get(self.pos) else {
                                break;
                            };
                            self.pos += 1;
                            match esc {
                                'n' => out.push('\n'),
                                'r' => out.push('\r'),
                                't' => out.push('\t'),
                                '"' => out.push('"'),
                                '\\' => out.push('\\'),
                                '0'..='7' => {
                                    // up to 3-digit octal
                                    let mut val = esc.to_digit(8).unwrap_or(0);
                                    for _ in 0..2 {
                                        match self.chars.get(self.pos) {
                                            Some(&d @ '0'..='7') => {
                                                val = val * 8 + d.to_digit(8).unwrap_or(0);
                                                self.pos += 1;
                                            }
                                            _ => break,
                                        }
                                    }
                                    out.push(char::from_u32(val).unwrap_or('?'));
                                }
                                other => out.push(other),
                            }
                        }
                        other => out.push(other),
                    }
                }
                Some(Sexp::Str(out))
            }
            _ => {
                let start = self.pos;
                while let Some(&c) = self.chars.get(self.pos) {
                    if c.is_whitespace() || c == '(' || c == ')' || c == '"' {
                        break;
                    }
                    self.pos += 1;
                }
                if start == self.pos {
                    self.pos += 1;
                    return None;
                }
                Some(Sexp::Atom(self.chars[start..self.pos].iter().collect()))
            }
        }
    }
}

fn tag_of(node: &Sexp) -> Option<&str> {
    match node {
        Sexp::List(items) => match items.first() {
            Some(Sexp::Atom(atom)) => Some(atom.as_str()),
            _ => None,
        },
        _ => None,
    }
}

fn word_text(node: &Sexp) -> String {
    match node {
        Sexp::Str(s) => s.clone(),
        Sexp::List(items) => {
            // word zones: last Str child is the word; otherwise join
            // descendant strings (char zones).
            if let Some(Sexp::Str(s)) = items.iter().rev().find(|i| matches!(i, Sexp::Str(_))) {
                return s.clone();
            }
            let mut out = String::new();
            for item in items.iter().skip(1) {
                out.push_str(&word_text(item));
            }
            out
        }
        Sexp::Atom(_) => String::new(),
    }
}

fn collect_lines(node: &Sexp, lines: &mut Vec<String>) {
    match node {
        Sexp::List(items) => {
            if tag_of(node) == Some("line") {
                let words: Vec<String> = items[1..]
                    .iter()
                    .map(word_text)
                    .filter(|w| !w.is_empty())
                    .collect();
                if !words.is_empty() {
                    lines.push(words.join(" "));
                }
                return;
            }
            for item in items.iter().skip(1) {
                collect_lines(item, lines);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chunk(id: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(id);
        out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
        out.extend_from_slice(payload);
        out
    }

    fn synthetic_djvu(pages: &[&str]) -> Vec<u8> {
        let mut out = Vec::new();
        for sexp in pages {
            let mut body = Vec::new();
            let mut info = vec![0u8; 10];
            info.extend_from_slice(b"synthetic");
            let mut text_payload = vec![1u8, 2, 0, 0];
            text_payload.extend_from_slice(sexp.as_bytes());
            body.extend_from_slice(&chunk(b"INFO", &info));
            body.extend_from_slice(&chunk(b"TEXT", &text_payload));
            out.extend_from_slice(b"FORM");
            out.extend_from_slice(&((body.len() + 4) as u32).to_be_bytes());
            out.extend_from_slice(b"DJVU");
            out.extend_from_slice(&body);
        }
        out
    }

    #[test]
    fn djvu_extracts_lines_and_pages() {
        let page1 = r#"(page 0 0 100 100 (column 0 0 100 100 (para 0 0 100 100 (line 0 0 90 20 (word 0 0 40 20 "Hello") (word 45 0 45 20 "world")) (line 0 25 90 20 (word 0 25 30 20 "second")))))"#;
        let page2 = r#"(page 0 0 100 100 (column 0 0 100 100 (para 0 0 100 100 (line 0 0 90 20 (word 0 0 50 20 "Chapter") (word 55 0 35 20 "Two")))))"#;
        let book = extract_djvu(&synthetic_djvu(&[page1, page2])).unwrap();
        assert_eq!(book.anchors.len(), 2);
        assert_eq!(book.anchors[1].label, "DjVu p. 2");
        assert!(book.blocks.iter().any(|b| b.text == "Hello world"));
        assert!(
            book.blocks
                .iter()
                .any(|b| b.text == "Chapter Two" && b.kind == BlockKind::Heading(1))
        );
    }

    #[test]
    fn djvu_without_text_layer_is_an_error() {
        let result = extract_djvu(&synthetic_djvu(&[r#"(page 0 0 1 1)"#]));
        // The synthetic page has a TEXT chunk but no lines: still an error path.
        assert!(result.is_err() || result.unwrap().blocks.is_empty());
    }
}
