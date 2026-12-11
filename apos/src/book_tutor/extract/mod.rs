//! Book extraction: format-specific parsers producing one shared stream
//! of blocks anchored to a monotonic reading position (`ord`).
//!
//! - PDF: pdfium (layout-aware char stream) with a lopdf fallback.
//! - EPUB: spine-ordered XHTML block scan.
//! - DjVu: embedded text-layer S-expression parse (scanned DjVu without
//!   a text layer produces a warning, not silent garbage).

pub mod djvu;
pub mod epub;
pub mod markdown;
#[allow(unused_imports)]
pub mod pdf;

use std::path::{Path, PathBuf};

use anyhow::{Result, anyhow};

#[derive(Debug, Clone, PartialEq)]
pub enum BlockKind {
    Heading(u8),
    Paragraph,
    Code,
    Table,
    ListItem,
    FigureCaption,
    Ocr,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RawBlock {
    pub kind: BlockKind,
    pub text: String,
    /// 1-based anchor ordinal this block starts at.
    pub ord: u64,
    /// Precomputed display label for the anchor (printed folio, chapter…).
    pub label: String,
}

#[derive(Debug, Clone)]
pub struct Anchor {
    pub ord: u64,
    pub label: String,
}

#[derive(Debug, Clone, Default)]
pub struct ExtractedBook {
    pub title: Option<String>,
    pub author: Option<String>,
    pub anchors: Vec<Anchor>,
    pub blocks: Vec<RawBlock>,
    pub warnings: Vec<String>,
    /// Set by extractors that already grouped blocks into page-sized
    /// anchors (EPUB). The chunker must not merge blocks across `ord`
    /// boundaries, otherwise a "page" expands back into a whole spine
    /// item and blows the tutor's context budget.
    pub split_chunks_at_anchor: bool,
}

pub trait Extractor: Send + Sync {
    fn extract(&self, path: &Path) -> Result<ExtractedBook>;
}

/// Collapse runs of whitespace (used for prose blocks; code keeps layout).
pub fn collapse_ws(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub fn decode_entities(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        let tail = &rest[pos..];
        let Some(end) = tail.find(';') else {
            out.push_str(tail);
            break;
        };
        let entity = &tail[1..end];
        let decoded: Option<String> = match entity {
            "amp" => Some("&".to_string()),
            "lt" => Some("<".to_string()),
            "gt" => Some(">".to_string()),
            "quot" => Some("\"".to_string()),
            "apos" => Some("'".to_string()),
            "nbsp" => Some(" ".to_string()),
            _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                u32::from_str_radix(&entity[2..], 16)
                    .ok()
                    .and_then(char::from_u32)
                    .map(|c| c.to_string())
            }
            _ if entity.starts_with('#') => entity[1..]
                .parse::<u32>()
                .ok()
                .and_then(char::from_u32)
                .map(|c| c.to_string()),
            _ => None,
        };
        if let Some(decoded) = decoded {
            out.push_str(&decoded);
            rest = &tail[end + 1..];
        } else {
            out.push('&');
            rest = &tail[1..];
        }
    }
    out.push_str(rest);
    out
}

pub fn extractor_for(
    path: &Path,
    pdfium_lib: Option<PathBuf>,
    figures_dir: Option<PathBuf>,
) -> Result<Box<dyn Extractor>> {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_lowercase();
    match ext.as_str() {
        "pdf" => Ok(Box::new(pdf::PdfExtractor::new(pdfium_lib, figures_dir))),
        "epub" => Ok(Box::new(epub::EpubExtractor)),
        "djvu" | "djv" => Ok(Box::new(djvu::DjvuExtractor)),
        "md" | "markdown" => Ok(Box::new(markdown::MarkdownExtractor)),
        _ => Err(anyhow!(
            "unsupported book format '.{ext}' (expected pdf, epub, djvu or markdown)"
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entities_decode() {
        assert_eq!(
            decode_entities("a &amp; b &lt;x&gt; &#65; &#x42; &nbsp;c &unknown;"),
            "a & b <x> A B  c &unknown;"
        );
    }
}
