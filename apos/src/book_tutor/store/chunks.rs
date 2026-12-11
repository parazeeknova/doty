//! Structure-aware hierarchical chunking.
//!
//! Blocks keep their document structure: a *section* (parent) chunk per
//! heading section, and *child* chunks of at most ~380 words that never
//! split a heading, code block, or table row. Children carry their
//! heading path and anchor span; parents are expanded into the tutor
//! context when a child matches.

use crate::book_tutor::extract::{BlockKind, ExtractedBook};

pub const CHILD_MAX_WORDS: usize = 380;
pub const PARENT_MAX_WORDS: usize = 1_600;

#[derive(Debug, Clone, PartialEq)]
pub struct ChunkDraft {
    pub ord_start: u64,
    pub ord_end: u64,
    pub label: String,
    pub heading_path: String,
    pub kind: String,
    pub text: String,
    /// Index into the returned vec of the parent section chunk (None for parents).
    pub parent_index: Option<usize>,
    pub is_parent: bool,
    /// 1-based chapter (level-1 heading) index; 0 before chapter 1.
    pub chapter_idx: u64,
    /// Byte offsets within the parent section text (0..len for parents).
    pub char_start: usize,
    pub char_end: usize,
    /// Deterministic extractive summary for parents (heading + first
    /// sentence of each block, capped); empty for children.
    pub summary: String,
}

fn word_count(text: &str) -> usize {
    text.split_whitespace().count()
}

fn split_sentences(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    for sentence in text.split_inclusive(|c: char| c == '.' || c == '!' || c == '?') {
        current.push_str(sentence);
        if word_count(&current) >= 40 {
            out.push(current.trim().to_string());
            current.clear();
        }
    }
    if !current.trim().is_empty() {
        out.push(current.trim().to_string());
    }
    out
}

struct Section {
    chapter_idx: u64,
    heading_path: Vec<String>,
    ord_start: u64,
    ord_end: u64,
    label: String,
    blocks: Vec<(BlockKind, String, u64, String)>,
}

impl Section {
    fn words(&self) -> usize {
        self.blocks.iter().map(|b| word_count(&b.1)).sum()
    }
}

pub fn chunk_book(book: &ExtractedBook) -> Vec<ChunkDraft> {
    // 1. group blocks into sections split at headings and oversize
    let mut sections: Vec<Section> = Vec::new();
    let mut path: Vec<String> = Vec::new();
    let mut chapter_counter: u64 = 0;
    let mut current: Option<Section> = None;

    let flush = |current: &mut Option<Section>, sections: &mut Vec<Section>| {
        if let Some(section) = current.take() {
            if !section.blocks.is_empty() {
                sections.push(section);
            }
        }
    };

    let mut last_ord = 0u64;
    for block in &book.blocks {
        // Extractors with synthetic pages (EPUB) use `ord` as a hard page
        // boundary. Never let a parent or child section straddle it.
        if book.split_chunks_at_anchor && last_ord != 0 && block.ord != last_ord {
            flush(&mut current, &mut sections);
        }
        last_ord = block.ord;
        match &block.kind {
            BlockKind::Heading(level) => {
                let level = (*level as usize).max(1);
                path.truncate(level - 1);
                while path.len() < level - 1 {
                    path.push(String::new());
                }
                path.push(block.text.clone());
                if level == 1 {
                    chapter_counter += 1;
                }
                flush(&mut current, &mut sections);
                current = Some(Section {
                    chapter_idx: chapter_counter,
                    heading_path: path.clone(),
                    ord_start: block.ord,
                    ord_end: block.ord,
                    label: block.label.clone(),
                    blocks: Vec::new(),
                });
            }
            _ => {
                if current.is_none() {
                    current = Some(Section {
                        chapter_idx: chapter_counter,
                        heading_path: path.clone(),
                        ord_start: block.ord,
                        ord_end: block.ord,
                        label: block.label.clone(),
                        blocks: Vec::new(),
                    });
                }
                let section = current.as_mut().unwrap();
                section.ord_end = block.ord;
                section.blocks.push((
                    block.kind.clone(),
                    block.text.clone(),
                    block.ord,
                    block.label.clone(),
                ));
                if section.words() >= PARENT_MAX_WORDS || section.blocks.len() >= 60 {
                    flush(&mut current, &mut sections);
                }
            }
        }
    }
    flush(&mut current, &mut sections);

    // 2. emit parent then children per section
    let mut drafts: Vec<ChunkDraft> = Vec::new();
    for section in &sections {
        let heading_path = section
            .heading_path
            .iter()
            .filter(|p| !p.is_empty())
            .cloned()
            .collect::<Vec<_>>()
            .join(" › ");
        let block_offsets: Vec<usize> = {
            let mut offsets = Vec::with_capacity(section.blocks.len());
            let mut acc = 0usize;
            for block in &section.blocks {
                offsets.push(acc);
                acc += block.1.len() + 1;
            }
            offsets
        };
        let parent_index = drafts.len();
        let parent_text = section
            .blocks
            .iter()
            .map(|b| b.1.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        let parent_len = parent_text.len();
        let parent_summary = {
            let mut summary = String::new();
            if !heading_path.is_empty() {
                summary.push_str(&heading_path);
                summary.push_str(" — ");
            }
            for block in &section.blocks {
                if let Some(first) = split_sentences(&block.1).into_iter().next() {
                    summary.push_str(&first);
                    summary.push(' ');
                }
                if summary.len() >= 700 {
                    break;
                }
            }
            summary.chars().take(800).collect::<String>()
        };
        drafts.push(ChunkDraft {
            ord_start: section.ord_start,
            ord_end: section.ord_end,
            label: section.label.clone(),
            heading_path: heading_path.clone(),
            kind: "section".to_string(),
            text: parent_text,
            parent_index: None,
            is_parent: true,
            chapter_idx: section.chapter_idx,
            char_start: 0,
            char_end: parent_len,
            summary: parent_summary,
        });

        let mut buffer: Vec<(BlockKind, String, u64, String, usize)> = Vec::new();
        let mut buffer_words = 0usize;
        let emit = |drafts: &mut Vec<ChunkDraft>,
                    buffer: &mut Vec<(BlockKind, String, u64, String, usize)>,
                    buffer_words: &mut usize,
                    heading_path: &str,
                    parent_index: usize| {
            if buffer.is_empty() {
                return;
            }
            let text = buffer
                .iter()
                .map(|b| b.1.as_str())
                .collect::<Vec<_>>()
                .join("\n");
            let first = &buffer[0];
            let last = buffer.last().unwrap();
            let kind = buffer
                .iter()
                .find(|b| b.0 != BlockKind::Paragraph)
                .map(|b| kind_name(&b.0).to_string())
                .unwrap_or_else(|| "paragraph".to_string());
            drafts.push(ChunkDraft {
                ord_start: first.2,
                ord_end: last.2,
                label: first.3.clone(),
                heading_path: heading_path.to_string(),
                kind,
                text,
                parent_index: Some(parent_index),
                is_parent: false,
                chapter_idx: section.chapter_idx,
                char_start: first.4,
                char_end: last.4 + last.1.len(),
                summary: String::new(),
            });
            buffer.clear();
            *buffer_words = 0;
        };

        for (block_idx, block) in section.blocks.iter().enumerate() {
            let (kind, text, _, _) = block;
            let block_offset = block_offsets[block_idx];
            let words = word_count(text);
            if buffer.first().is_some_and(|b| b.2 != block.2) {
                emit(
                    &mut drafts,
                    &mut buffer,
                    &mut buffer_words,
                    &heading_path,
                    parent_index,
                );
            }
            if matches!(kind, BlockKind::Ocr | BlockKind::FigureCaption)
                || buffer
                    .first()
                    .is_some_and(|b| matches!(b.0, BlockKind::Ocr | BlockKind::FigureCaption))
            {
                emit(
                    &mut drafts,
                    &mut buffer,
                    &mut buffer_words,
                    &heading_path,
                    parent_index,
                );
            }
            let atomic = matches!(
                kind,
                BlockKind::Code | BlockKind::Table | BlockKind::FigureCaption | BlockKind::Ocr
            );
            if atomic {
                if !buffer.is_empty() && buffer_words + words > CHILD_MAX_WORDS {
                    emit(
                        &mut drafts,
                        &mut buffer,
                        &mut buffer_words,
                        &heading_path,
                        parent_index,
                    );
                }
                buffer.push((
                    block.0.clone(),
                    block.1.clone(),
                    block.2,
                    block.3.clone(),
                    block_offset,
                ));
                buffer_words += words;
                // oversize atomic blocks stay whole (code must never split)
                if buffer_words >= CHILD_MAX_WORDS {
                    emit(
                        &mut drafts,
                        &mut buffer,
                        &mut buffer_words,
                        &heading_path,
                        parent_index,
                    );
                }
                continue;
            }
            if words > CHILD_MAX_WORDS {
                emit(
                    &mut drafts,
                    &mut buffer,
                    &mut buffer_words,
                    &heading_path,
                    parent_index,
                );
                for sentence_piece in split_sentences(text) {
                    let piece_words = word_count(&sentence_piece);
                    if piece_words > CHILD_MAX_WORDS {
                        let piece_start = block_offset + text.find(&sentence_piece).unwrap_or(0);
                        let piece_end = piece_start + sentence_piece.len();
                        drafts.push(ChunkDraft {
                            ord_start: block.2,
                            ord_end: block.2,
                            label: block.3.clone(),
                            heading_path: heading_path.clone(),
                            kind: kind_name(kind).to_string(),
                            text: sentence_piece,
                            parent_index: Some(parent_index),
                            is_parent: false,
                            chapter_idx: section.chapter_idx,
                            char_start: piece_start,
                            char_end: piece_end,
                            summary: String::new(),
                        });
                    } else {
                        if buffer_words + piece_words > CHILD_MAX_WORDS {
                            emit(
                                &mut drafts,
                                &mut buffer,
                                &mut buffer_words,
                                &heading_path,
                                parent_index,
                            );
                        }
                        buffer.push((
                            kind.clone(),
                            sentence_piece.clone(),
                            block.2,
                            block.3.clone(),
                            block_offset + text.find(&sentence_piece).unwrap_or(0),
                        ));
                        buffer_words += piece_words;
                    }
                }
                continue;
            }
            if !buffer.is_empty() && buffer_words + words > CHILD_MAX_WORDS {
                emit(
                    &mut drafts,
                    &mut buffer,
                    &mut buffer_words,
                    &heading_path,
                    parent_index,
                );
            }
            buffer.push((
                block.0.clone(),
                block.1.clone(),
                block.2,
                block.3.clone(),
                block_offset,
            ));
            buffer_words += words;
        }
        emit(
            &mut drafts,
            &mut buffer,
            &mut buffer_words,
            &heading_path,
            parent_index,
        );
    }
    drafts
}

pub fn kind_name(kind: &BlockKind) -> &'static str {
    match kind {
        BlockKind::Heading(_) => "heading",
        BlockKind::Paragraph => "paragraph",
        BlockKind::Code => "code",
        BlockKind::Table => "table",
        BlockKind::ListItem => "list",
        BlockKind::FigureCaption => "figure",
        BlockKind::Ocr => "ocr",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book_tutor::extract::{BlockKind as K, ExtractedBook, RawBlock};

    fn block(kind: K, text: &str, ord: u64, label: &str) -> RawBlock {
        RawBlock {
            kind,
            text: text.to_string(),
            ord,
            label: label.to_string(),
        }
    }

    #[test]
    fn chunking_keeps_structure_and_spans() {
        let mut book = ExtractedBook::default();
        book.blocks = vec![
            block(K::Heading(1), "Chapter 1", 1, "1"),
            block(K::Paragraph, "intro text here", 1, "1"),
            block(K::Heading(2), "Pointers", 2, "2"),
            block(K::Code, "int *p = &x;", 2, "2"),
            block(K::Paragraph, "more text", 3, "3"),
        ];
        let drafts = chunk_book(&book);
        let parents: Vec<_> = drafts.iter().filter(|d| d.is_parent).collect();
        let children: Vec<_> = drafts.iter().filter(|d| !d.is_parent).collect();
        assert_eq!(parents.len(), 2);
        assert!(parents[0].text.contains("intro text here"));
        assert!(children.iter().any(|c| c.heading_path.contains("Pointers")));
        assert!(
            children
                .iter()
                .any(|c| c.kind == "code" && c.text.contains("int *p"))
        );
        let pointer_child = children
            .iter()
            .find(|c| c.heading_path.contains("Pointers"))
            .unwrap();
        assert_eq!(pointer_child.label, "2");
        assert_eq!(pointer_child.ord_start, 2);
    }

    #[test]
    fn synthetic_page_anchors_never_span_chunks() {
        let mut book = ExtractedBook::default();
        book.split_chunks_at_anchor = true;
        book.blocks = vec![
            block(K::Heading(2), "PART I", 1, "PART I"),
            block(K::Paragraph, "first page text", 1, "PART I"),
            block(K::Paragraph, "second page text", 2, "PART I · 2"),
            block(K::Paragraph, "more second page", 2, "PART I · 2"),
        ];
        let drafts = chunk_book(&book);
        for draft in &drafts {
            assert_eq!(
                draft.ord_start, draft.ord_end,
                "chunk crossed a synthetic page boundary: {draft:?}"
            );
        }
        assert!(drafts.iter().any(|d| d.ord_start == 1));
        assert!(drafts.iter().any(|d| d.ord_start == 2));
    }

    #[test]
    fn oversize_paragraph_splits_at_sentences() {
        let sentence = "This is one sufficiently long sentence for testing chunk splits. ";
        let mut book = ExtractedBook::default();
        book.blocks = vec![
            block(K::Heading(1), "Long", 1, "1"),
            block(K::Paragraph, &sentence.repeat(200), 1, "1"),
        ];
        let drafts = chunk_book(&book);
        let children: Vec<_> = drafts.iter().filter(|d| !d.is_parent).collect();
        assert!(children.len() > 1);
        for child in &children {
            assert!(
                word_count(&child.text) <= CHILD_MAX_WORDS + 20,
                "{}",
                child.text.len()
            );
        }
    }
}
