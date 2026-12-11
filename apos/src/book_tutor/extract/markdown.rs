//! Markdown extraction: headings, paragraphs, fenced code, pipe
//! tables, lists and blockquotes from plain-text Markdown. Anchors
//! start at each H1/H2; the first H1 is the book title.

use std::path::Path;

use anyhow::Result;

use super::{Anchor, BlockKind, ExtractedBook, Extractor, RawBlock, collapse_ws};

pub struct MarkdownExtractor;

impl Extractor for MarkdownExtractor {
    fn extract(&self, path: &Path) -> Result<ExtractedBook> {
        let text = std::fs::read_to_string(path)?;
        Ok(extract_markdown(&text))
    }
}

pub fn extract_markdown(text: &str) -> ExtractedBook {
    let mut book = ExtractedBook::default();
    let mut ord: u64 = 0;
    let mut label = "Front matter".to_string();
    let mut paragraph = String::new();
    let mut code: Vec<String> = Vec::new();
    let mut in_code = false;
    let mut table: Vec<String> = Vec::new();

    macro_rules! anchor {
        ($label:expr) => {{
            ord += 1;
            label = $label.to_string();
            book.anchors.push(Anchor {
                ord,
                label: label.clone(),
            });
        }};
    }
    macro_rules! flush_para {
        () => {
            if !paragraph.trim().is_empty() {
                if ord == 0 {
                    anchor!("Front matter".to_string());
                }
                book.blocks.push(RawBlock {
                    kind: BlockKind::Paragraph,
                    text: std::mem::take(&mut paragraph),
                    ord,
                    label: label.clone(),
                });
            }
        };
    }
    macro_rules! flush_code {
        () => {
            if !code.is_empty() {
                if ord == 0 {
                    anchor!("Front matter".to_string());
                }
                book.blocks.push(RawBlock {
                    kind: BlockKind::Code,
                    text: code.join("\n"),
                    ord,
                    label: label.clone(),
                });
                code.clear();
            }
        };
    }
    macro_rules! flush_table {
        () => {
            if !table.is_empty() {
                if ord == 0 {
                    anchor!("Front matter".to_string());
                }
                book.blocks.push(RawBlock {
                    kind: BlockKind::Table,
                    text: table.join("\n"),
                    ord,
                    label: label.clone(),
                });
                table.clear();
            }
        };
    }

    for raw_line in text.lines() {
        let line = raw_line.trim_end();
        let trimmed = line.trim();

        if trimmed.starts_with("```") {
            if in_code {
                flush_code!();
                in_code = false;
            } else {
                flush_para!();
                flush_table!();
                in_code = true;
            }
            continue;
        }
        if in_code {
            code.push(line.to_string());
            continue;
        }

        if let Some(heading) = parse_heading(trimmed) {
            flush_para!();
            flush_code!();
            flush_table!();
            let (level, text) = heading;
            if level <= 2 {
                anchor!(text.clone());
            } else if ord == 0 {
                anchor!("Front matter".to_string());
            }
            if level == 1 && book.title.is_none() {
                book.title = Some(text.clone());
            }
            book.blocks.push(RawBlock {
                kind: BlockKind::Heading(level),
                text,
                ord,
                label: label.clone(),
            });
            continue;
        }

        if trimmed.starts_with('|') && trimmed.ends_with('|') && trimmed.len() > 1 {
            flush_para!();
            let row = trimmed
                .trim_matches('|')
                .split('|')
                .map(|c| c.trim().to_string())
                .collect::<Vec<_>>()
                .join(" | ");
            if !row.chars().all(|c| c == '-' || c == '|' || c == ' ') {
                table.push(row);
            }
            continue;
        }
        flush_table!();

        if trimmed.is_empty() {
            flush_para!();
            continue;
        }

        if let Some(item) = list_item(trimmed) {
            flush_para!();
            if ord == 0 {
                anchor!("Front matter".to_string());
            }
            book.blocks.push(RawBlock {
                kind: BlockKind::ListItem,
                text: item,
                ord,
                label: label.clone(),
            });
            continue;
        }

        let text = trimmed
            .strip_prefix('>')
            .map(|t| t.trim())
            .unwrap_or(trimmed);
        if !paragraph.is_empty() {
            paragraph.push(' ');
        }
        paragraph.push_str(&collapse_ws(text));
    }
    flush_para!();
    flush_code!();
    flush_table!();
    book
}

fn parse_heading(line: &str) -> Option<(u8, String)> {
    let hashes = line.chars().take_while(|c| *c == '#').count();
    if hashes == 0 || hashes > 6 {
        return None;
    }
    let rest = &line[hashes..];
    if !rest.starts_with(' ') && !rest.is_empty() {
        return None;
    }
    let text = rest.trim().trim_end_matches('#').trim();
    if text.is_empty() {
        return None;
    }
    Some((hashes as u8, collapse_ws(text)))
}

fn list_item(line: &str) -> Option<String> {
    for prefix in ["- ", "* ", "+ "] {
        if let Some(rest) = line.strip_prefix(prefix) {
            return Some(collapse_ws(rest));
        }
    }
    let digits: usize = line.chars().take_while(|c| c.is_ascii_digit()).count();
    if digits > 0 {
        let rest = &line[digits..];
        if let Some(item) = rest.strip_prefix(". ").or_else(|| rest.strip_prefix(") ")) {
            return Some(collapse_ws(item));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_blocks_and_anchors() {
        let md = "# My Book\n\nIntro paragraph here.\n\n## Pointers\n\n```rust\nlet x = 1;\n```\n\n- first item\n- second item\n\n| a | b |\n|---|---|\n| 1 | 2 |\n";
        let book = extract_markdown(md);
        assert_eq!(book.title.as_deref(), Some("My Book"));
        assert_eq!(book.anchors.len(), 2);
        assert_eq!(book.anchors[1].label, "Pointers");
        assert!(
            book.blocks
                .iter()
                .any(|b| b.kind == BlockKind::Code && b.text.contains("let x"))
        );
        assert!(
            book.blocks
                .iter()
                .any(|b| b.kind == BlockKind::ListItem && b.text == "second item")
        );
        assert!(
            book.blocks
                .iter()
                .any(|b| b.kind == BlockKind::Table && b.text.contains("a | b"))
        );
        assert!(
            book.blocks
                .iter()
                .any(|b| b.text.contains("Intro paragraph"))
        );
    }
}
