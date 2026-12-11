//! Reader presentation from original EPUB markup, using the text index's
//! page boundaries so existing reading positions and citations still work.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use zip::ZipArchive;

use super::{
    BlockKind, PageGroup, Token, Tokenizer, assemble, decode_entities, join_href, read_zip_string,
};
use crate::wallpaper::Revision;

const MAX_IMAGE_BYTES: u64 = 24 * 1024 * 1024;

pub struct Reader {
    path: PathBuf,
    revision: Revision,
    zip: ZipArchive<File>,
    pages: Vec<PageGroup>,
}

impl Reader {
    pub fn open(path: &Path, revision: Revision) -> Result<Self> {
        let mut zip = ZipArchive::new(File::open(path)?)?;
        let (_, _, pages, _) = assemble(&mut zip)?;
        Ok(Self {
            path: path.into(),
            revision,
            zip,
            pages,
        })
    }

    pub fn matches(&self, path: &Path, revision: Revision) -> bool {
        self.path == path && self.revision == revision
    }

    pub fn page(&mut self, ord: u64, label: &str, assets: &Path) -> Result<Option<String>> {
        let Some(page) = ord
            .checked_sub(1)
            .and_then(|index| self.pages.get(index as usize))
        else {
            return Ok(None);
        };
        if page.label() != label {
            return Ok(None);
        }
        if page.range.is_empty() {
            return Ok(Some(text_page(page)));
        }
        let xhtml = read_zip_string(&mut self.zip, &page.source)?;
        let base = Path::new(&page.source)
            .parent()
            .unwrap_or_else(|| Path::new(""));
        let fragment = xhtml
            .get(page.range.clone())
            .context("invalid EPUB page boundaries")?;
        let styles = page_styles(&xhtml, &mut self.zip, base);
        let html = render(fragment, &mut self.zip, base, assets, &styles);
        Ok(Some(html))
    }
}

fn text_page(page: &PageGroup) -> String {
    let mut html = String::new();
    for (kind, text) in &page.blocks {
        let tag = match kind {
            BlockKind::Heading(_) => "h2",
            BlockKind::Code => "pre",
            _ => "p",
        };
        let _ = write!(html, "<{tag}>{}</{tag}>", escape(text));
    }
    html
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn render(
    fragment: &str,
    zip: &mut ZipArchive<File>,
    base: &Path,
    assets: &Path,
    styles: &HashMap<String, String>,
) -> String {
    let mut html = String::new();
    let mut open = Vec::new();
    let mut hidden = None;
    let mut tokens = Tokenizer::new(fragment);
    while !tokens.rest.is_empty() {
        let start = tokens.rest;
        let Some(token) = tokens.next() else { break };
        match token {
            Token::Text(text) if hidden.is_none() => {
                html.push_str(&escape(&decode_entities(&text)).replace('\u{a0}', "&nbsp;"));
            }
            Token::Tag {
                name,
                closing,
                self_closing,
                raw,
            } => {
                let name = name.rsplit(':').next().unwrap_or("");
                if let Some(tag) = hidden {
                    if closing && name == tag {
                        hidden = None;
                    }
                    continue;
                }
                if matches!(
                    name,
                    "head" | "script" | "style" | "object" | "iframe" | "math"
                ) {
                    if !closing && !self_closing {
                        hidden = Some(match name {
                            "head" => "head",
                            "script" => "script",
                            "style" => "style",
                            "object" => "object",
                            "iframe" => "iframe",
                            _ => "math",
                        });
                    }
                    continue;
                }
                if !closing && !self_closing && name == "svg" {
                    let consumed = render_inline_svg(start, &mut tokens, zip, base, assets);
                    html.push_str(&consumed);
                    continue;
                }
                if !closing && matches!(name, "img" | "image") {
                    html.push_str(&image_tag(raw, zip, base, assets));
                    continue;
                }
                let tag = match name {
                    "h1" => "h1",
                    "h2" => "h2",
                    "h3" => "h3",
                    "h4" => "h4",
                    "h5" => "h5",
                    "h6" => "h6",
                    "p" => "p",
                    "span" => "span",
                    "div" => "div",
                    "blockquote" => "blockquote",
                    "pre" => "pre",
                    "code" => "code",
                    "em" => "em",
                    "strong" => "strong",
                    "i" => "i",
                    "b" => "b",
                    "u" => "u",
                    "s" => "s",
                    "sup" => "sup",
                    "sub" => "sub",
                    "ul" => "ul",
                    "ol" => "ol",
                    "li" => "li",
                    "table" => "table",
                    "tr" => "tr",
                    "td" => "td",
                    "th" => "th",
                    "dl" => "dl",
                    "dt" => "dt",
                    "dd" => "dd",
                    "br" => "br",
                    "hr" => "hr",
                    "figcaption" | "caption" => "p",
                    "tt" | "kbd" | "samp" => "code",
                    _ => continue,
                };
                if closing {
                    if let Some(index) = open.iter().rposition(|value| *value == tag) {
                        close_tags(&mut html, &mut open, index);
                    }
                    continue;
                }
                if tag == "li" && !open.iter().any(|tag| matches!(*tag, "ul" | "ol")) {
                    html.push_str("<ul>");
                    open.push("ul");
                } else if tag == "tr" && !open.contains(&"table") {
                    html.push_str("<table>");
                    open.push("table");
                }
                html.push('<');
                html.push_str(tag);
                let mut style = String::new();
                if let Some(classes) = attribute(raw, "class") {
                    for class in classes.split_whitespace() {
                        if let Some(declarations) = styles.get(class) {
                            style.push_str(declarations);
                        }
                    }
                }
                if let Some(inline) = attribute(raw, "style") {
                    style.push_str(&safe_style(&inline));
                }
                if !style.is_empty() {
                    let _ = write!(html, " style=\"{style}\"");
                }
                if tag == "table" {
                    html.push_str(" border=\"1\" cellspacing=\"0\" cellpadding=\"5\"");
                } else if matches!(tag, "td" | "th") {
                    for attr in ["colspan", "rowspan"] {
                        if let Some(value) = attribute(raw, attr)
                            .and_then(|s| s.parse::<u16>().ok())
                            .filter(|n| (1..=100).contains(n))
                        {
                            let _ = write!(html, " {attr}=\"{value}\"");
                        }
                    }
                }
                if matches!(tag, "br" | "hr") {
                    html.push_str("/>");
                } else {
                    html.push('>');
                    open.push(tag);
                    if self_closing {
                        let depth = open.len() - 1;
                        close_tags(&mut html, &mut open, depth);
                    }
                }
            }
            _ => {}
        }
    }
    close_tags(&mut html, &mut open, 0);
    html
}

fn close_tags(html: &mut String, open: &mut Vec<&str>, depth: usize) {
    while open.len() > depth {
        let _ = write!(html, "</{}>", open.pop().unwrap());
    }
}

fn attribute(raw: &str, wanted: &str) -> Option<String> {
    let mut rest = raw.split_once(char::is_whitespace)?.1;
    loop {
        rest = rest.trim_start();
        let end = rest
            .find(|ch: char| ch == '=' || ch.is_whitespace())
            .unwrap_or(rest.len());
        if end == 0 {
            return None;
        }
        let name = &rest[..end];
        rest = rest[end..].trim_start();
        let Some(value) = rest.strip_prefix('=') else {
            continue;
        };
        rest = value.trim_start();
        let first = rest.chars().next()?;
        let (value, tail) = if matches!(first, '\'' | '"') {
            rest[1..].split_once(first)?
        } else {
            let end = rest.find(char::is_whitespace).unwrap_or(rest.len());
            rest.split_at(end)
        };
        if name.eq_ignore_ascii_case(wanted) {
            return Some(decode_entities(value));
        }
        rest = tail;
    }
}

fn image_tag(raw: &str, zip: &mut ZipArchive<File>, base: &Path, assets: &Path) -> String {
    let alt = attribute(raw, "alt").unwrap_or_default();
    let Some(href) = ["src", "href", "xlink:href"]
        .iter()
        .find_map(|name| attribute(raw, name))
    else {
        return escape(&alt);
    };
    let Some(index) = archive_member(zip, base, &href) else {
        return escape(&alt);
    };
    let Ok(mut file) = zip.by_index(index) else {
        return escape(&alt);
    };
    if file.size() > MAX_IMAGE_BYTES {
        return escape(&alt);
    }
    let mut bytes = Vec::new();
    if file
        .by_ref()
        .take(MAX_IMAGE_BYTES + 1)
        .read_to_end(&mut bytes)
        .is_err()
        || bytes.len() as u64 > MAX_IMAGE_BYTES
    {
        return escape(&alt);
    }
    save_image(&bytes, assets, &alt).unwrap_or_else(|| escape(&alt))
}

fn archive_member(zip: &ZipArchive<File>, base: &Path, href: &str) -> Option<usize> {
    if href.contains([':', '\\']) || href.starts_with("//") {
        return None;
    }
    let href = href.split(['?', '#']).next()?;
    zip.index_for_name(&join_href(base, &percent_decode(href)))
        .or_else(|| zip.index_for_name(&join_href(base, href)))
}

fn page_styles(xhtml: &str, zip: &mut ZipArchive<File>, base: &Path) -> HashMap<String, String> {
    let mut styles = HashMap::<String, String>::new();
    let head = xhtml.split_once("</head").map_or("", |(head, _)| head);
    let mut embedded = String::new();
    let mut in_style = false;
    for token in Tokenizer::new(head) {
        match token {
            Token::Tag {
                name,
                raw,
                closing: false,
                ..
            } if name == "link" => {
                if attribute(raw, "rel").is_some_and(|rel| rel.eq_ignore_ascii_case("stylesheet"))
                    && let Some(href) = attribute(raw, "href")
                    && let Some(index) = archive_member(zip, base, &href)
                    && let Ok(mut file) = zip.by_index(index)
                    && file.size() <= 256 * 1024
                {
                    let mut css = String::new();
                    if file
                        .by_ref()
                        .take(256 * 1024)
                        .read_to_string(&mut css)
                        .is_ok()
                    {
                        add_styles(&mut styles, &css);
                    }
                }
            }
            Token::Tag { name, closing, .. } if name == "style" => {
                in_style = !closing;
                if closing {
                    add_styles(&mut styles, &embedded);
                    embedded.clear();
                }
            }
            Token::Text(content) if in_style => embedded.push_str(&content),
            _ => {}
        }
    }
    styles
}

fn add_styles(styles: &mut HashMap<String, String>, mut css: &str) {
    while let Some((selector, rest)) = css.split_once('{') {
        let Some((declarations, tail)) = rest.split_once('}') else {
            break;
        };
        css = tail;
        let style = safe_style(declarations);
        if style.is_empty() {
            continue;
        }
        for selector in selector.split(',') {
            let selector = selector.trim();
            let Some((tag, class)) = selector.split_once('.') else {
                continue;
            };
            if tag.chars().all(|c| c.is_ascii_alphanumeric())
                && !class.is_empty()
                && class
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
            {
                styles.entry(class.into()).or_default().push_str(&style);
            }
        }
    }
}

fn safe_style(declarations: &str) -> String {
    let mut style = String::new();
    for declaration in declarations.split(';') {
        let Some((key, value)) = declaration.split_once(':') else {
            continue;
        };
        let (key, value) = (key.trim(), value.trim());
        let allowed = match key {
            "font-weight" => matches!(
                value,
                "normal" | "bold" | "bolder" | "500" | "600" | "700" | "800" | "900"
            ),
            "font-style" => matches!(value, "normal" | "italic" | "oblique"),
            "text-align" => matches!(value, "left" | "right" | "center" | "justify"),
            "text-decoration" => matches!(value, "none" | "underline" | "line-through"),
            "vertical-align" => matches!(value, "baseline" | "sub" | "super"),
            "font-variant" => matches!(value, "small-caps" | "normal"),
            _ => false,
        };
        if allowed {
            let _ = write!(style, "{key}:{value};");
        }
    }
    style
}

fn percent_decode(path: &str) -> String {
    let mut output = Vec::with_capacity(path.len());
    let bytes = path.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%'
            && let Some(hex) = bytes.get(index + 1..index + 3)
            && let (Some(high), Some(low)) =
                ((hex[0] as char).to_digit(16), (hex[1] as char).to_digit(16))
        {
            output.push((high * 16 + low) as u8);
            index += 3;
        } else {
            output.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8_lossy(&output).into_owned()
}

fn render_inline_svg(
    start: &str,
    tokens: &mut Tokenizer<'_>,
    zip: &mut ZipArchive<File>,
    base: &Path,
    assets: &Path,
) -> String {
    let mut depth = 1;
    let mut wrapped_images = String::new();
    while let Some(token) = tokens.next() {
        if let Token::Tag {
            name,
            closing,
            self_closing,
            raw,
        } = token
        {
            let name = name.rsplit(':').next().unwrap_or("");
            if name == "svg" && !self_closing {
                if closing {
                    depth -= 1;
                    if depth == 0 {
                        let svg = &start[..start.len() - tokens.rest.len()];
                        return save_image(svg.as_bytes(), assets, "").unwrap_or(wrapped_images);
                    }
                } else {
                    depth += 1;
                }
            } else if name == "image" && !closing {
                wrapped_images.push_str(&image_tag(raw, zip, base, assets));
            }
        }
    }
    wrapped_images
}

fn static_svg(bytes: &[u8]) -> bool {
    let Ok(text) = std::str::from_utf8(bytes) else {
        return false;
    };
    let text = text.to_ascii_lowercase();
    // Permit static vector drawings. Linked raster wrappers are handled
    // separately by resolving their images within the EPUB archive.
    bytes.len() <= 2 * 1024 * 1024
        && text.contains("<svg")
        && ![
            "<!doctype",
            "<!entity",
            "<script",
            "foreignobject",
            "href",
            "url(",
            "@import",
        ]
        .iter()
        .any(|s| text.contains(s))
}

fn save_image(bytes: &[u8], assets: &Path, alt: &str) -> Option<String> {
    let (ext, width) = match image::guess_format(bytes) {
        Ok(
            format @ (image::ImageFormat::Png
            | image::ImageFormat::Jpeg
            | image::ImageFormat::Gif
            | image::ImageFormat::WebP),
        ) => {
            let width = image::ImageReader::with_format(std::io::Cursor::new(bytes), format)
                .into_dimensions()
                .map_or(480, |(width, _)| width);
            (format.extensions_str()[0], width)
        }
        _ if static_svg(bytes) => ("svg", 480),
        _ => return None,
    };
    let path = assets.join(format!("{}.{ext}", blake3::hash(bytes)));
    if !path.is_file() {
        crate::state_file::atomic_write(&path, bytes).ok()?;
    }
    let url = url::Url::from_file_path(path).ok()?;
    Some(format!(
        "<img src=\"{}\" alt=\"{}\" width=\"{}\"/>",
        escape(url.as_str()),
        escape(alt),
        width.clamp(1, 1600)
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Cursor, Write};
    use zip::write::SimpleFileOptions;

    #[test]
    fn preview_keeps_structure_and_embedded_art_on_indexed_pages() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("fixture.epub");
        let mut epub = zip::ZipWriter::new(File::create(&path)?);
        let options = SimpleFileOptions::default();
        let chapter = concat!(
            r#"<html><head><link rel="stylesheet" href="../style.css"/></head><body>"#,
            r#"<h1>Part One</h1><p>A <span class="emphasis">formatted</span> introduction.</p>"#,
            r#"<blockquote><p>A quotation.</p></blockquote><ol><li>First item</li></ol>"#,
            r#"<figure><img src="../images/First%20diagram.png" alt="An example"/>"#,
            r#"<figcaption>First diagram</figcaption></figure>"#,
            r#"<table><tr><th>Label</th><td>Value</td></tr></table>"#,
            r#"<script>UNWANTED</script><img src="https://example.com/image.png"/>"#,
            r#"<h2>Part Two</h2><p>A second page.</p>"#,
            r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="20"/></svg>"#,
            r#"</body></html>"#,
        );
        for (entry, contents) in [
            (
                "META-INF/container.xml",
                r#"<container><rootfile full-path="content.opf"/></container>"#,
            ),
            (
                "content.opf",
                r#"<package><manifest><item id="c" href="text/chapter.xhtml"/></manifest><spine><itemref idref="c"/></spine></package>"#,
            ),
            ("text/chapter.xhtml", chapter),
            (
                "style.css",
                ".emphasis { font-style: italic; color:red; background:url(remote.png) }",
            ),
        ] {
            epub.start_file(entry, options)?;
            epub.write_all(contents.as_bytes())?;
        }
        let mut png = Cursor::new(Vec::new());
        image::RgbImage::new(8, 4).write_to(&mut png, image::ImageFormat::Png)?;
        epub.start_file("images/First diagram.png", options)?;
        epub.write_all(&png.into_inner())?;
        epub.finish()?;

        let index = super::super::extract_epub(&std::fs::read(&path)?)?;
        let mut reader = Reader::open(&path, Revision::read(&path)?)?;
        let images = temp.path().join("images");
        let first = reader.page(1, &index.anchors[0].label, &images)?.unwrap();
        assert!(first.contains("<span style=\"font-style:italic;\">formatted</span>"));
        assert!(
            first.contains("<blockquote>") && first.contains("<ol>") && first.contains("<table ")
        );
        assert!(first.contains(".png\" alt=\"An example\" width=\"8\""));
        assert!(
            !first.contains("UNWANTED")
                && !first.contains("example.com")
                && !first.contains("Part Two")
        );
        let second = reader.page(2, &index.anchors[1].label, &images)?.unwrap();
        assert!(
            second.contains("Part Two")
                && second.contains(".svg\"")
                && !second.contains("Part One")
        );
        assert_eq!(std::fs::read_dir(&images)?.count(), 2);
        Ok(())
    }
}
