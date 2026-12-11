//! PDF extraction.
//!
//! Primary path: pdfium via `pdfium-render` - a layout-aware character
//! stream (origin, font size, fixed-pitch flag) grouped into lines, then
//! classified into headings / code / paragraphs / tables, with printed
//! folios read from page-edge lines for dual PDF/printed pagination.
//! Fallback: lopdf plain-text extraction when no pdfium library can be
//! bound (headings then come from numbering heuristics only). The
//! fallback is recorded in `warnings` so degraded ingest is visible.

use std::path::{Path, PathBuf};

use anyhow::{Result, anyhow};
use regex::Regex;

use super::{Anchor, BlockKind, ExtractedBook, Extractor, RawBlock, collapse_ws};

pub struct PdfExtractor {
    lib: Option<PathBuf>,
    /// Where rendered figure pages are written (state dir/pages).
    figures_dir: Option<PathBuf>,
}

#[cfg(feature = "book-tutor")]
fn recognize_page(path: &Path) -> Result<String> {
    let binary = std::env::var_os("APOS_BOOK_OCR").unwrap_or_else(|| "tesseract".into());
    let language = std::env::var("APOS_BOOK_OCR_LANG").unwrap_or_else(|_| "eng".into());
    let result = std::process::Command::new(binary)
        .arg(path)
        .args(["stdout", "-l", &language, "--psm", "3"])
        .env("OMP_THREAD_LIMIT", "2")
        .output()?;
    anyhow::ensure!(result.status.success(), "OCR exited with {}", result.status);
    Ok(String::from_utf8(result.stdout)?.trim().to_owned())
}

impl PdfExtractor {
    pub fn new(lib: Option<PathBuf>, figures_dir: Option<PathBuf>) -> Self {
        Self { lib, figures_dir }
    }
}

/// Figure-bearing page heuristic from pdfium object counts:
/// any raster image / form XObject, or a dense vector drawing
/// (architecture diagrams) on a text-light page.
pub fn is_figure_page(images: usize, forms: usize, vector_paths: usize, text_chars: usize) -> bool {
    images > 0 || forms > 0 || (vector_paths >= 120 && text_chars < 4000)
}

impl Extractor for PdfExtractor {
    fn extract(&self, path: &Path) -> Result<ExtractedBook> {
        #[cfg(feature = "book-tutor")]
        {
            match self.extract_pdfium(path) {
                Ok(book) => return Ok(book),
                Err(err) => {
                    let mut book = self.extract_lopdf(path)?;
                    book.warnings.insert(
                        0,
                        format!("pdfium extraction unavailable ({err}); used lopdf fallback"),
                    );
                    return Ok(book);
                }
            }
        }
        #[cfg(not(feature = "book-tutor"))]
        {
            self.extract_lopdf(path)
        }
    }
}

fn folio_regex() -> &'static Regex {
    // printed folio: bare arabic or lowercase roman numeral on its own line
    static RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^\s*(\d{1,4}|[ivxlcdm]{1,7})\s*$").unwrap())
}

fn toc_shape_re() -> &'static Regex {
    static RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"^(\d+(\.\d+){0,2}\s+[A-Z]|Chapter\s+\d+\s+-|Appendix\s+[A-Z]\s+-)").unwrap()
    })
}

fn toc_prefix_re() -> &'static Regex {
    static RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"^(\d+(\.\d+)*\b|Chapter\b|Appendix\b|[A-Z][A-Za-z ]{2,30}\b)").unwrap()
    })
}

fn roman_re() -> &'static Regex {
    static RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"^m{0,3}(cm|cd|d?c{0,3})(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})$").unwrap()
    })
}

fn numbered_heading_re() -> &'static Regex {
    static RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^(\d+(?:\.\d+)*)\.?\s+[A-Z]").unwrap())
}

fn is_folio_line(text: &str, re: &Regex) -> Option<String> {
    let m = re.captures(text)?;
    Some(m[1].to_string())
}

/// Folio carried by a running header/footer line, e.g. `Chapter 5  102`
/// or `103  Pointers and Arrays` (short line, bare number at either end).
fn header_folio(text: &str) -> Option<String> {
    let words: Vec<&str> = text.split_whitespace().collect();
    if words.is_empty() || words.len() > 7 {
        return None;
    }
    // running headers are plain words/digits; code lines never are
    if text.chars().any(|c| "=;()[]{}*&<>#@/\\".contains(c)) {
        return None;
    }
    let first = words[0].trim_matches(|c: char| !c.is_alphanumeric());
    let last = words[words.len() - 1].trim_matches(|c: char| !c.is_alphanumeric());
    let roman_re = roman_re();
    for token in [first, last] {
        let digits = !token.is_empty()
            && token.len() <= 4
            && token.chars().all(|c| c.is_ascii_digit())
            && token.parse::<u32>().is_ok_and(|n| n > 0);
        // single-letter roman tokens (x, v, c…) are far more often code
        // or prose than folios; front-matter headers carry ii/iii/iv/xiv
        let roman = token.len() >= 2 && roman_re.is_match(token);
        if digits || roman {
            return Some(token.to_string());
        }
    }
    None
}

#[cfg(feature = "book-tutor")]
struct CharCell {
    x: f32,
    /// right edge of the glyph's tight bounds
    right: f32,
    y: f32,
    ch: char,
    size: f32,
    mono: bool,
    bold: bool,
}

#[cfg(feature = "book-tutor")]
impl PdfExtractor {
    fn render_figure_page(
        &self,
        page: &pdfium_render::prelude::PdfPage<'_>,
        ord: u64,
    ) -> Option<PathBuf> {
        use pdfium_render::prelude::*;
        let dir = self.figures_dir.as_ref()?;
        std::fs::create_dir_all(dir).ok()?;
        let out = dir.join(format!("page-{ord}.jpg"));
        if out.is_file() && out.metadata().is_ok_and(|m| m.len() > 0) {
            return Some(out);
        }
        let config = PdfRenderConfig::new()
            .set_target_width(1200)
            .set_maximum_height(1600)
            .use_grayscale_rendering(true);
        let bitmap = page.render_with_config(&config).ok()?;
        let image = bitmap.as_image().ok()?;
        // Publish only a complete JPEG. An interrupted render must not
        // leave an apparently valid cache entry for OCR or transcription.
        let temporary = tempfile::NamedTempFile::new_in(dir).ok()?;
        image
            .into_rgb8()
            .save_with_format(temporary.path(), image::ImageFormat::Jpeg)
            .ok()?;
        temporary.persist(&out).ok()?;
        Some(out)
    }

    fn extract_pdfium(&self, path: &Path) -> Result<ExtractedBook> {
        use pdfium_render::prelude::*;

        let from_env = std::env::var_os("APOS_BOOK_PDFIUM_LIB").map(PathBuf::from);
        let binding = match self.lib.as_ref().or(from_env.as_ref()) {
            Some(lib_path) => Pdfium::bind_to_library(lib_path.as_path()),
            None => Pdfium::bind_to_system_library(),
        };
        let pdfium = Pdfium::new(binding.map_err(|e| anyhow!("binding pdfium: {e:?}"))?);
        let document = pdfium
            .load_pdf_from_file(path, None)
            .map_err(|e| anyhow!("loading pdf: {e:?}"))?;
        let page_count = document.pages().len();
        let folio_re = folio_regex();

        let mut pages_lines: Vec<Vec<(String, f32, bool, bool, usize)>> = Vec::new();
        let mut ocr_pages = Vec::new();
        let mut ocr_warnings = Vec::new();
        let mut figures: Vec<(u64, usize, usize, usize, Option<PathBuf>)> = Vec::new();
        for i in 0..page_count {
            let page = document
                .pages()
                .get(i)
                .map_err(|e| anyhow!("page {i}: {e:?}"))?;
            let text_page = page.text().map_err(|e| anyhow!("page {i} text: {e:?}"))?;
            let mut cells: Vec<CharCell> = Vec::new();
            for ch in text_page.chars().iter() {
                let Some(c) = ch.unicode_char() else {
                    continue;
                };
                if c == '\0' {
                    continue;
                }
                let (x, y) = ch.origin().map_err(|e| anyhow!("char origin: {e:?}"))?;
                let name = ch.font_name();
                let right = ch
                    .tight_bounds()
                    .map(|b| b.left().value + b.width().value)
                    .unwrap_or(x.value + ch.scaled_font_size().value * 0.5);
                cells.push(CharCell {
                    x: x.value,
                    right,
                    y: y.value,
                    ch: c,
                    size: ch.scaled_font_size().value.max(1.0),
                    mono: ch.font_is_fixed_pitch()
                        || name.contains("Courier")
                        || name.contains("Mono"),
                    bold: name.contains("Bold"),
                });
            }
            let text_chars: usize = cells.iter().map(|c| c.ch.len_utf8()).sum();
            let lines = group_lines(cells);
            pages_lines.push(lines);

            // Figure detection from page objects (raster images, form
            // XObjects, dense vector paths = diagrams).
            let mut images = 0usize;
            let mut forms = 0usize;
            let mut paths = 0usize;
            for object in page.objects().iter() {
                match object.object_type() {
                    PdfPageObjectType::Image => images += 1,
                    PdfPageObjectType::XObjectForm => forms += 1,
                    PdfPageObjectType::Path => paths += 1,
                    _ => {}
                }
            }
            let has_figure = is_figure_page(images, forms, paths, text_chars);
            let needs_ocr = text_chars < 40 && (images > 0 || forms > 0 || paths > 40);
            if has_figure || needs_ocr {
                let ord = i as u64 + 1;
                let rendered = self.render_figure_page(&page, ord);
                if needs_ocr {
                    match rendered.as_deref().map(recognize_page).transpose() {
                        Ok(Some(text)) if !text.is_empty() => ocr_pages.push((ord, text)),
                        Ok(_) => ocr_warnings.push(format!("PDF page {ord}: OCR produced no text")),
                        Err(error) => {
                            ocr_warnings.push(format!("PDF page {ord}: OCR failed ({error})"))
                        }
                    }
                }
                if has_figure {
                    figures.push((ord, images, forms, paths, rendered));
                }
            }
        }

        let mut book = assemble_pdf_book(pages_lines, &folio_re);
        book.warnings.extend(ocr_warnings);
        for (ord, text) in ocr_pages {
            let label = book
                .anchors
                .iter()
                .find(|a| a.ord == ord)
                .map(|a| a.label.clone())
                .unwrap_or_else(|| ord.to_string());
            book.blocks.push(RawBlock {
                kind: BlockKind::Ocr,
                text,
                ord,
                label: format!("{label}, OCR"),
            });
        }
        for (ord, images, forms, paths, rendered) in figures {
            let label = book
                .anchors
                .iter()
                .find(|a| a.ord == ord)
                .map(|a| a.label.clone())
                .unwrap_or_else(|| ord.to_string());
            let where_text = match &rendered {
                Some(rendered) => format!(" rendered page: {}", rendered.display()),
                None => " (page render unavailable)".to_string(),
            };
            book.blocks.push(RawBlock {
                kind: BlockKind::FigureCaption,
                text: format!(
                    "[figure/diagram on this page: {images} images, {forms} form objects, {paths} vector paths;{where_text}]"
                ),
                ord,
                label,
            });
        }
        book.blocks.sort_by_key(|b| b.ord);
        Ok(book)
    }
}

#[cfg(feature = "book-tutor")]
fn group_lines(mut cells: Vec<CharCell>) -> Vec<(String, f32, bool, bool, usize)> {
    // reading order: top of page first (pdfium y grows upward), then left->right
    cells.sort_by(|a, b| {
        b.y.partial_cmp(&a.y)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(a.x.partial_cmp(&b.x).unwrap_or(std::cmp::Ordering::Equal))
    });
    let mut lines: Vec<(f32, Vec<CharCell>)> = Vec::new();
    for cell in cells {
        match lines.last_mut() {
            Some((y, row)) if (cell.y - *y).abs() <= 1.8 => row.push(cell),
            _ => lines.push((cell.y, vec![cell])),
        }
    }
    let mut out = Vec::new();
    for (_, mut row) in lines {
        row.sort_by(|a, b| a.x.partial_cmp(&b.x).unwrap_or(std::cmp::Ordering::Equal));
        let size = row.iter().map(|c| c.size).fold(0f32, f32::max);
        let mono = row.iter().any(|c| c.mono);
        let bold = row.iter().filter(|c| c.bold).count() * 2 > row.len();
        // column breaks: unusually large inter-glyph gaps (table cells)
        let mut gaps: Vec<f32> = vec![0.0];
        for pair in row.windows(2) {
            gaps.push(pair[1].x - pair[0].right);
        }
        let segments = if mono {
            1
        } else {
            1 + gaps.iter().filter(|g| **g > size * 1.1).count()
        };
        let mut text = String::new();
        let mut prev: Option<&CharCell> = None;
        for (idx, cell) in row.iter().enumerate() {
            if let Some(prev_cell) = prev {
                // real inter-glyph gap from tight bounds, not origin delta:
                // proportional letters vary too much for a size heuristic
                let gap = gaps[idx];
                if !mono && segments >= 3 && gap > prev_cell.size * 1.1 {
                    text = text.trim_end().to_string();
                    text.push_str(" | ");
                } else if cell.mono && prev_cell.mono {
                    let spaces = (gap / (prev_cell.size * 0.6)).round().clamp(0.0, 16.0) as usize;
                    for _ in 0..spaces.max(if gap > prev_cell.size * 0.2 { 1 } else { 0 }) {
                        if !text.is_empty() {
                            text.push(' ');
                        }
                    }
                } else if gap > prev_cell.size * 0.16 && !text.ends_with(' ') && !text.is_empty() {
                    text.push(' ');
                }
            }
            text.push(cell.ch);
            prev = Some(cell);
        }
        let text = text.trim().to_string();
        if !text.is_empty() {
            out.push((text, size, mono, bold, segments));
        }
    }
    out
}

/// Does a line look like a table-of-contents entry?
/// (`3.7 Break and Continue  61`, dot leaders, `Chapter 5 - …  95`)
fn toc_entry(text: &str) -> bool {
    let t = text.trim();
    if t.is_empty() || t.len() > 110 {
        return false;
    }
    if t.contains("....") {
        return true;
    }
    let Some(last) = t.split_whitespace().last() else {
        return false;
    };
    let last_clean = last.trim_matches(|c: char| !c.is_alphanumeric());
    let trailing_num = !last_clean.is_empty()
        && last_clean.len() <= 4
        && last_clean.chars().all(|c| c.is_ascii_digit());
    // numberless TOCs (scans cropped of folios): sequential numbered
    // heading shapes dominate the page
    if toc_shape_re().is_match(t) {
        return true;
    }
    if !trailing_num {
        return false;
    }
    t.contains(" - ") || toc_prefix_re().is_match(t) || t.split_whitespace().count() >= 3
}

fn is_toc_page(texts: &[&str]) -> bool {
    let nonempty: Vec<&&str> = texts.iter().filter(|t| !t.trim().is_empty()).collect();
    if nonempty.len() < 5 {
        return false;
    }
    let hits = nonempty.iter().filter(|t| toc_entry(t)).count();
    hits >= 4 && (hits as f32 / nonempty.len() as f32) >= 0.35
}

/// Shared assembly for the pdfium path: lines are (text, font size, mono, bold, segments).
fn assemble_pdf_book(
    pages: Vec<Vec<(String, f32, bool, bool, usize)>>,
    folio_re: &Regex,
) -> ExtractedBook {
    // body size = most common line size (char-weighted median approx)
    let mut sizes: Vec<f32> = pages
        .iter()
        .flat_map(|lines| lines.iter().map(|l| l.1))
        .collect();
    sizes.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let body_size = if sizes.is_empty() {
        10.0
    } else {
        sizes[sizes.len() / 2].max(6.0)
    };

    let mut book = ExtractedBook::default();
    let mut paragraph = String::new();
    let mut para_ord = 0u64;
    let mut para_label = String::new();
    let mut code_lines: Vec<String> = Vec::new();
    let mut code_ord = 0u64;
    let mut code_label = String::new();
    let mut table_rows: Vec<String> = Vec::new();
    let mut table_ord = 0u64;
    let mut table_label = String::new();

    // Buffers are attributed to where they STARTED, not to the page
    // whose heading/code happens to flush them.
    macro_rules! flush_para {
        () => {
            if !paragraph.trim().is_empty() {
                book.blocks.push(RawBlock {
                    kind: BlockKind::Paragraph,
                    text: std::mem::take(&mut paragraph),
                    ord: para_ord,
                    label: para_label.clone(),
                });
            }
        };
    }
    macro_rules! flush_code {
        () => {
            if !code_lines.is_empty() {
                book.blocks.push(RawBlock {
                    kind: BlockKind::Code,
                    text: code_lines.join("\n"),
                    ord: code_ord,
                    label: code_label.clone(),
                });
                code_lines.clear();
            }
        };
    }
    macro_rules! flush_table {
        () => {
            if !table_rows.is_empty() {
                book.blocks.push(RawBlock {
                    kind: BlockKind::Table,
                    text: table_rows.join("\n"),
                    ord: table_ord,
                    label: table_label.clone(),
                });
                table_rows.clear();
            }
        };
    }

    for (page_idx, lines) in pages.iter().enumerate() {
        let ord = page_idx as u64 + 1;
        // printed folio from the first/last two lines of the page
        let mut folio: Option<String> = None;
        for candidate in lines.iter().take(2).chain(lines.iter().rev().take(2)) {
            if let Some(f) =
                is_folio_line(&candidate.0, folio_re).or_else(|| header_folio(&candidate.0))
            {
                folio = Some(f);
                break;
            }
        }
        let label = folio.unwrap_or_else(|| ord.to_string());
        book.anchors.push(Anchor {
            ord,
            label: label.clone(),
        });

        let page_texts: Vec<&str> = lines.iter().map(|l| l.0.as_str()).collect();
        if is_toc_page(&page_texts) {
            // TOC pages are tables, not curriculum: no headings (they
            // would pollute the concept graph), no prose paragraphs.
            flush_para!();
            flush_code!();
            for (text, ..) in lines {
                let trimmed = text.trim();
                if trimmed.is_empty() {
                    continue;
                }
                if table_rows.is_empty() {
                    table_ord = ord;
                    table_label = label.clone();
                }
                table_rows.push(trimmed.to_string());
            }
            flush_table!();
            continue;
        }

        for (line_idx, (text, size, mono, bold, segments)) in lines.iter().enumerate() {
            let edge_folio = (line_idx < 2 || line_idx + 2 >= lines.len())
                && ((is_folio_line(text, folio_re).is_some() && text.trim().len() <= 6)
                    || header_folio(text).is_some());
            if edge_folio {
                continue;
            }
            let ratio = size / body_size;
            let heading_level = classify_heading(text, ratio, *bold);
            let is_code = *mono && text.trim().len() >= 2;
            if let Some(level) = heading_level {
                flush_para!();
                flush_code!();
                flush_table!();
                book.blocks.push(RawBlock {
                    kind: BlockKind::Heading(level),
                    text: collapse_ws(text),
                    ord,
                    label: label.clone(),
                });
            } else if is_code {
                flush_para!();
                flush_table!();
                if code_lines.is_empty() {
                    code_ord = ord;
                    code_label = label.clone();
                }
                code_lines.push(text.clone());
            } else if *segments >= 3 && text.trim().len() <= 180 {
                flush_para!();
                flush_code!();
                if table_rows.is_empty() {
                    table_ord = ord;
                    table_label = label.clone();
                }
                table_rows.push(text.clone());
            } else {
                flush_code!();
                flush_table!();
                if paragraph.is_empty() {
                    para_ord = ord;
                    para_label = label.clone();
                } else {
                    paragraph.push(' ');
                }
                paragraph.push_str(&collapse_ws(text));
            }
        }
        // page break: code blocks do not survive it, paragraphs may wrap
        flush_code!();
        flush_table!();
    }
    flush_para!();
    flush_table!();
    book
}

fn classify_heading(text: &str, ratio: f32, bold: bool) -> Option<u8> {
    let len = text.trim().len();
    if len == 0 || len > 140 || text.ends_with('.') && ratio < 1.2 {
        return None;
    }
    if let Some(caps) = numbered_heading_re().captures(text) {
        let depth = caps[1].split('.').count() as u8;
        return Some(depth.min(3));
    }
    if ratio >= 1.7 {
        return Some(1);
    }
    if ratio >= 1.35 {
        return Some(2);
    }
    if ratio >= 1.22 && len <= 120 {
        return Some(3);
    }
    if bold && ratio >= 1.08 && len <= 90 && text.split_whitespace().count() <= 8 {
        return Some(3);
    }
    None
}

impl PdfExtractor {
    fn extract_lopdf(&self, path: &Path) -> Result<ExtractedBook> {
        let document = lopdf::Document::load(path)
            .map_err(|e| anyhow!("lopdf loading {}: {e}", path.display()))?;
        let mut pages_map = document.get_pages();
        let mut page_numbers: Vec<u32> = pages_map.keys().copied().collect();
        page_numbers.sort_unstable();
        let folio_re = folio_regex();
        let mut book = ExtractedBook::default();
        let mut paragraph = String::new();
        let mut para_ord = 0u64;
        let mut para_label = String::new();

        for (idx, page_number) in page_numbers.iter().enumerate() {
            let ord = idx as u64 + 1;
            let text = document.extract_text(&[*page_number]).unwrap_or_default();
            let lines: Vec<&str> = text.lines().collect();
            let mut folio: Option<String> = None;
            for candidate in lines.iter().take(2).chain(lines.iter().rev().take(2)) {
                if let Some(f) =
                    is_folio_line(candidate, &folio_re).or_else(|| header_folio(candidate))
                {
                    folio = Some(f);
                    break;
                }
            }
            let label = folio.unwrap_or_else(|| ord.to_string());
            book.anchors.push(Anchor {
                ord,
                label: label.clone(),
            });
            let _ = &mut pages_map;

            if is_toc_page(&lines) {
                if !paragraph.trim().is_empty() {
                    book.blocks.push(RawBlock {
                        kind: BlockKind::Paragraph,
                        text: std::mem::take(&mut paragraph),
                        ord: para_ord,
                        label: para_label.clone(),
                    });
                }
                let rows: Vec<String> = lines
                    .iter()
                    .map(|l| l.trim().to_string())
                    .filter(|l| !l.is_empty())
                    .collect();
                if !rows.is_empty() {
                    book.blocks.push(RawBlock {
                        kind: BlockKind::Table,
                        text: rows.join("\n"),
                        ord,
                        label: label.clone(),
                    });
                }
                continue;
            }

            for (line_idx, line) in lines.iter().enumerate() {
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let edge = line_idx < 2 || line_idx + 2 >= lines.len();
                if (trimmed.len() <= 6 && is_folio_line(trimmed, &folio_re).is_some())
                    || (edge && header_folio(trimmed).is_some())
                {
                    continue;
                }
                if let Some(level) = classify_heading_loose(trimmed) {
                    if !paragraph.trim().is_empty() {
                        book.blocks.push(RawBlock {
                            kind: BlockKind::Paragraph,
                            text: std::mem::take(&mut paragraph),
                            ord: para_ord,
                            label: para_label.clone(),
                        });
                    }
                    book.blocks.push(RawBlock {
                        kind: BlockKind::Heading(level),
                        text: collapse_ws(trimmed),
                        ord,
                        label: label.clone(),
                    });
                } else {
                    if paragraph.is_empty() {
                        para_ord = ord;
                        para_label = label.clone();
                    } else {
                        paragraph.push(' ');
                    }
                    paragraph.push_str(&collapse_ws(trimmed));
                }
            }
        }
        if !paragraph.trim().is_empty() {
            book.blocks.push(RawBlock {
                kind: BlockKind::Paragraph,
                text: paragraph,
                ord: para_ord,
                label: para_label,
            });
        }
        if book.blocks.is_empty() {
            return Err(anyhow!("PDF produced no text (scanned PDF needs OCR)"));
        }
        Ok(book)
    }
}

fn classify_heading_loose(text: &str) -> Option<u8> {
    if let Some(caps) = numbered_heading_re().captures(text) {
        let depth = caps[1].split('.').count() as u8;
        return Some(depth.min(3));
    }
    static CHAPTER_RE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    let chapter = CHAPTER_RE.get_or_init(|| Regex::new(r"(?i)^chapter\s+\d+").unwrap());
    if chapter.is_match(text) && text.len() < 90 {
        return Some(1);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folio_detection() {
        let re = folio_regex();
        assert_eq!(is_folio_line("42", &re).as_deref(), Some("42"));
        assert_eq!(is_folio_line("  xiv  ", &re).as_deref(), Some("xiv"));
        assert_eq!(is_folio_line("hello world", &re), None);
    }

    #[test]
    fn toc_pages_are_detected() {
        let toc = [
            "1.1 Getting Started 12",
            "1.2 Variables and Arithmetic 14",
            "Chapter 2 - Types and Operators 36",
            "3.7 Break and Continue 61",
            "Appendix A - Reference Manual 191",
            "",
        ];
        assert!(is_toc_page(&toc));
        assert!(toc_entry("1.1 Getting Started 12"));
        assert!(toc_entry("Some Title ................ 42"));
        let prose = [
            "This chapter introduces pointers and arrays in C.",
            "The result is stored in the variable x.",
            "We used printf in the previous chapter for output.",
            "Another sentence with a number 42 in the middle of it all.",
            "And a final ordinary line of body text follows here.",
        ];
        assert!(!is_toc_page(&prose));
    }

    #[cfg(feature = "book-tutor")]
    #[test]
    fn table_rows_get_segment_pipes() {
        let cell = |x: f32, ch: char| CharCell {
            x,
            right: x + 4.0,
            y: 100.0,
            ch,
            size: 10.0,
            mono: false,
            bold: false,
        };
        let mut cells = Vec::new();
        // "a", then a wide column gap, "b", wide gap, "c"
        cells.push(cell(0.0, 'a'));
        cells.push(cell(30.0, 'b'));
        cells.push(cell(60.0, 'c'));
        let lines = group_lines(cells);
        assert_eq!(lines.len(), 1);
        assert_eq!(lines[0].4, 3, "segments: {:?}", lines[0]);
        assert_eq!(lines[0].0, "a | b | c");
    }

    #[test]
    fn figure_page_heuristic() {
        assert!(is_figure_page(1, 0, 0, 5000));
        assert!(is_figure_page(0, 2, 0, 5000));
        assert!(is_figure_page(0, 0, 300, 1000));
        assert!(!is_figure_page(0, 0, 300, 9000));
        assert!(!is_figure_page(0, 0, 10, 100));
    }

    #[test]
    fn heading_classification() {
        assert_eq!(classify_heading("1.1 Getting Started", 1.0, false), Some(2));
        assert_eq!(classify_heading("3.2.1 Deep Dive", 1.0, false), Some(3));
        assert_eq!(
            classify_heading("Some body sentence here.", 1.0, false),
            None
        );
        assert_eq!(classify_heading("A Big Chapter Title", 1.9, false), Some(1));
    }
}
