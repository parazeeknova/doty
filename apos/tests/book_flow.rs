#![cfg(feature = "book-tutor")]
//! End-to-end backend tests with synthetic books (no model downloads:
//! hash embedder + overlap reranker + extractive runtime + guard off).
//! The real-model path is covered by the `#[ignore]` test at the bottom,
//! run manually against a real book (see README in the module docs).

use std::path::PathBuf;
use std::sync::Arc;

use apos::book_tutor::config::BookPaths;
use apos::book_tutor::daemon;
use apos::book_tutor::service::{App, AppConfig};
use apos::book_tutor::tutor::{GenRequest, TutorRuntime};

struct FakePostTurnRuntime;

impl TutorRuntime for FakePostTurnRuntime {
    fn generate(&self, _req: &GenRequest) -> anyhow::Result<String> {
        Ok("{\"transitions\":[{\"concept\":\"Chapter 1 Pointers\",\"correct\":true,\"note\":\"\"},{\"concept\":\"Invented Concept XYZ\",\"correct\":true,\"note\":\"\"}]}".to_string())
    }
    fn name(&self) -> &str {
        "fake-post-turn"
    }
}

fn test_app(root: &std::path::Path) -> App {
    let paths = BookPaths {
        models_dir: root.join("data/apos/book-tutor/models"),
        state_dir: root.join("state/apos-book"),
        runtime_dir: root.join("runtime"),
    };
    App::from_config(AppConfig::test_config(paths)).unwrap()
}

// ---- synthetic PDF --------------------------------------------------

fn pdf_escape(text: &str) -> String {
    text.replace('\\', "\\\\")
        .replace('(', "\\(")
        .replace(')', "\\)")
}

fn content_stream(lines: &[(&str, &str, i32, i32)]) -> String {
    // (font, text, font_size, y)
    let mut out = String::new();
    for (font, text, size, y) in lines {
        out.push_str(&format!(
            "BT /{font} {size} Tf 72 {y} Td ({}) Tj ET\n",
            pdf_escape(text)
        ));
    }
    out
}

fn synthetic_pdf(pages: &[Vec<(&str, &str, i32, i32)>]) -> Vec<u8> {
    // objects: 1 catalog, 2 pages, 3 font F1, 4 font F2, 5 font F3,
    // then per page: page obj + content obj
    let mut objects: Vec<String> = vec![
        "<< /Type /Catalog /Pages 2 0 R >>".to_string(),
        String::new(), // pages, filled below
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
            .to_string(),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"
            .to_string(),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>"
            .to_string(),
    ];
    let mut kids = Vec::new();
    let mut next_id = 6;
    for page in pages {
        let page_id = next_id;
        let content_id = next_id + 1;
        next_id += 2;
        kids.push(format!("{page_id} 0 R"));
        let stream = content_stream(page);
        objects.push(format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R >> >> /Contents {content_id} 0 R >>"
        ));
        objects.push(format!(
            "<< /Length {} >>\nstream\n{stream}endstream",
            stream.len()
        ));
    }
    objects[1] = format!(
        "<< /Type /Pages /Kids [{}] /Count {} >>",
        kids.join(" "),
        pages.len()
    );

    let mut pdf = String::from("%PDF-1.4\n");
    let mut offsets = Vec::new();
    for (i, obj) in objects.iter().enumerate() {
        offsets.push(pdf.len());
        pdf.push_str(&format!("{} 0 obj\n{obj}\nendobj\n", i + 1));
    }
    let xref_start = pdf.len();
    pdf.push_str(&format!("xref\n0 {}\n", objects.len() + 1));
    pdf.push_str("0000000000 65535 f \n");
    for offset in &offsets {
        pdf.push_str(&format!("{offset:010} 00000 n \n"));
    }
    pdf.push_str(&format!(
        "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref_start}\n%%EOF\n",
        objects.len() + 1
    ));
    pdf.into_bytes()
}

fn kr_like_pdf() -> Vec<u8> {
    synthetic_pdf(&[
        vec![
            ("F2", "Chapter 1 Pointers", 18, 720),
            (
                "F1",
                "A pointer is a variable that stores the address of an object.",
                11,
                690,
            ),
            (
                "F1",
                "Dangling pointers are a common source of bugs in C programs.",
                11,
                660,
            ),
            ("F3", "int *p = &x;", 10, 620),
        ],
        vec![
            ("F2", "Chapter 2 Lists", 18, 720),
            (
                "F1",
                "To reverse a linked list, walk the nodes and flip each next pointer.",
                11,
                690,
            ),
            (
                "F1",
                "Always keep the previous node before moving forward.",
                11,
                660,
            ),
        ],
    ])
}

// ---- synthetic EPUB -------------------------------------------------

fn synthetic_epub() -> Vec<u8> {
    use std::io::{Cursor, Write as _};
    use zip::write::SimpleFileOptions;
    let mut buf = Cursor::new(Vec::new());
    {
        let mut zip = zip::ZipWriter::new(&mut buf);
        let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        zip.start_file("META-INF/container.xml", opts).unwrap();
        zip.write_all(b"<container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>").unwrap();
        zip.start_file("OEBPS/content.opf", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0"?><package><metadata><dc:title>EPUB Fixture</dc:title></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#).unwrap();
        zip.start_file("OEBPS/c1.xhtml", opts).unwrap();
        zip.write_all(b"<html><body><h1>Sorting</h1><p>Quicksort partitions the array around a pivot element.</p></body></html>").unwrap();
        zip.finish().unwrap();
    }
    buf.into_inner()
}

// ---- synthetic DjVu -------------------------------------------------

fn synthetic_djvu() -> Vec<u8> {
    fn chunk(id: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(id);
        out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
        out.extend_from_slice(payload);
        out
    }
    let sexp = r#"(page 0 0 100 100 (column 0 0 100 100 (para 0 0 100 100 (line 0 0 90 20 (word 0 0 40 20 "Stack") (word 45 0 45 20 "overflow")))))"#;
    let mut text_payload = vec![1u8, 2, 0, 0];
    text_payload.extend_from_slice(sexp.as_bytes());
    let mut body = Vec::new();
    body.extend_from_slice(&chunk(b"INFO", &[0u8; 10]));
    body.extend_from_slice(&chunk(b"TEXT", &text_payload));
    let mut out = Vec::new();
    out.extend_from_slice(b"FORM");
    out.extend_from_slice(&((body.len() + 4) as u32).to_be_bytes());
    out.extend_from_slice(b"DJVU");
    out.extend_from_slice(&body);
    out
}

// ---- tests -----------------------------------------------------------

#[test]
fn full_pdf_flow_ingest_search_ask_spoiler_cursor() {
    let dir = tempfile::tempdir().unwrap();
    let pdf_path: PathBuf = dir.path().join("fixture.pdf");
    std::fs::write(&pdf_path, kr_like_pdf()).unwrap();
    let app = test_app(dir.path());

    let report = app
        .ingest(&pdf_path, Some("Fixture C"), Some("Test"))
        .unwrap();
    assert!(report.anchors >= 2, "anchors: {}", report.anchors);
    assert!(report.chunks >= 2, "chunks: {}", report.chunks);
    assert!(report.concepts >= 1, "concepts: {}", report.concepts);
    let book_id = report.book.id;

    let hits = app.search(book_id, "pointer address object", 3).unwrap();
    assert!(
        hits.iter()
            .any(|h| h.text.contains("pointer is a variable")),
        "search hits: {:?}",
        hits.iter().map(|h| &h.text).collect::<Vec<_>>()
    );

    // concept question at cursor page 1: grounded, cited, extractive
    let answer = app
        .ask(
            book_id,
            None,
            "what is a pointer?",
            None,
            Some("extractive"),
        )
        .unwrap();
    assert!(
        answer.rendered.contains("[p. 1"),
        "rendered: {}",
        answer.rendered
    );
    assert!(answer.rendered.contains("pointer is a variable"));
    assert_eq!(answer.source, "extractive");
    assert!(answer.session_id > 0);

    // spoiler wall: the linked-list reversal sentence lives on page 2,
    // beyond cursor 1 — it must not leak into the answer
    let spoiler = app
        .ask(
            book_id,
            None,
            "how do i reverse a linked list?",
            None,
            Some("extractive"),
        )
        .unwrap();
    assert!(
        !spoiler.rendered.contains("walk the nodes and flip"),
        "spoiler leak: {}",
        spoiler.rendered
    );
    assert!(
        spoiler.rendered.contains("Chapter 2"),
        "expected a signpost to the later chapter, got: {}",
        spoiler.rendered
    );

    // move cursor to page 2: the same question is now answerable
    let label = app.set_cursor_by_label(book_id, "2").unwrap();
    assert_eq!(label, "2");
    let now = app
        .ask(
            book_id,
            None,
            "how do i reverse a linked list?",
            None,
            Some("extractive"),
        )
        .unwrap();
    assert!(
        now.rendered.contains("walk the nodes and flip"),
        "expected the reversal sentence after cursor move: {}",
        now.rendered
    );

    // explicit override reaches level 5
    let over = app
        .ask(
            book_id,
            None,
            "show me everything now",
            Some(5),
            Some("extractive"),
        )
        .unwrap();
    assert_eq!(over.level, 5);

    // memory file exists and names the book
    let memory = std::fs::read_to_string(app.paths().master_memory_path()).unwrap();
    assert!(memory.contains("Fixture C"));
    assert!(memory.contains("Recent events"));
}

#[test]
fn guided_followups_keep_the_topic_and_references_survive_reindexing() {
    use apos::book_tutor::service::RuntimeChoice;
    use apos::book_tutor::tutor::verify::Citation;

    let dir = tempfile::tempdir().unwrap();
    let mut config = AppConfig::test_config(BookPaths {
        models_dir: dir.path().join("models"),
        state_dir: dir.path().join("state"),
        runtime_dir: dir.path().join("runtime"),
    });
    // Recall uses deterministic guidance with the ordinary generation policy.
    config.runtime = RuntimeChoice::LlamaServer;
    let app = App::from_config(config).unwrap();
    let source = dir.path().join("ledger.md");
    std::fs::write(&source, "# Replication\n\nThe amber ledger sends each write to followers. A write succeeds after exactly one follower confirms receipt. Only the leader accepts writes.").unwrap();
    let book = app.ingest(&source, None, None).unwrap().book;
    let first = app.ask(book.id, None,
        "How many followers confirm a write in the amber ledger? Give me a hint.",
        None, None).unwrap();
    assert_eq!(first.source, "guided-recall");
    assert!(!first.rendered.contains("exactly one"));
    let original = &first.hint.steps[0].citations[0];
    assert!(original.anchor.is_some());
    let followup = app.ask(book.id, Some(first.session_id), "Why?", None, None).unwrap();
    assert_eq!(followup.source, "guided-recall");
    assert_ne!(followup.rendered, first.rendered);
    let implementation = app.ask(book.id, None,
        "How do I implement a write function for the amber ledger? Only give me the first hint.",
        None, None).unwrap();
    assert_eq!(implementation.source, "guided-recall");
    let unsupported = app.ask(book.id, None,
        "What encryption algorithm does the amber ledger require?", None, None).unwrap();
    assert!(unsupported.abstained && unsupported.hint.steps.is_empty());

    let another = dir.path().join("other.md");
    std::fs::write(&another, "# Other book\n\nThis is a separate source.").unwrap();
    app.ingest(&another, None, None).unwrap();
    app.ingest_with(&source, None, None, true).unwrap();
    let messages = app.session_messages(first.session_id).unwrap();
    let restored: Vec<Citation> = serde_json::from_str(&messages[1].2).unwrap();
    assert_eq!(restored.len(), 1);
    assert_ne!(restored[0].chunk_id, original.chunk_id);
    assert_eq!(restored[0].label, original.label);
}

#[test]
fn checkpoint_grading_and_calibration() {
    let dir = tempfile::tempdir().unwrap();
    let pdf_path: PathBuf = dir.path().join("fixture.pdf");
    std::fs::write(&pdf_path, kr_like_pdf()).unwrap();
    let app = test_app(dir.path());
    let report = app
        .ingest(&pdf_path, Some("Fixture C"), Some("Test"))
        .unwrap();
    let book_id = report.book.id;

    // first hint arms a checkpoint question about the pointer concept
    let first = app
        .ask(
            book_id,
            None,
            "what is a pointer?",
            None,
            Some("extractive"),
        )
        .unwrap();
    assert!(first.hint.checkpoint_question.is_some());

    // answering it (statement, no '?') grades correct in test config
    // (guard off => support 1.0) and moves the BKT posterior up
    let before = app
        .concepts(book_id)
        .unwrap()
        .into_iter()
        .find(|c| c.name.contains("Pointer"))
        .map(|c| c.p_known)
        .unwrap_or(0.0);
    let _second = app
        .ask(
            book_id,
            Some(first.session_id),
            "a pointer stores the address of an object",
            None,
            Some("extractive"),
        )
        .unwrap();
    let after = app
        .concepts(book_id)
        .unwrap()
        .into_iter()
        .find(|c| c.name.contains("Pointer"))
        .map(|c| c.p_known)
        .unwrap_or(0.0);
    assert!(
        after > before,
        "BKT should rise after a correct checkpoint: {before} -> {after}"
    );

    // calibration: printed 0 == ord 2 in this 2-page fixture
    app.calibrate(book_id, 0, 2).unwrap();
    let label = app.set_cursor_by_label(book_id, "0").unwrap();
    assert_eq!(label, "2");
}

#[test]
fn markdown_ingest_and_dedup() {
    let dir = tempfile::tempdir().unwrap();
    let md_path = dir.path().join("notes.md");
    std::fs::write(
        &md_path,
        "# Sorting Notes\n\nQuicksort partitions around a pivot.\n\n```rust\nfn qsort(a: &mut [i32]) {}\n```\n\n- arrays\n- recursion\n",
    )
    .unwrap();
    let app = test_app(dir.path());
    let first = app.ingest(&md_path, None, None).unwrap();
    assert_eq!(first.book.title, "Sorting Notes");
    assert_eq!(first.book.domain, "engineering");
    let hits = app.search(first.book.id, "quicksort pivot", 3).unwrap();
    assert!(hits.iter().any(|h| h.text.contains("pivot")), "{hits:?}");

    // BLAKE3 dedup: identical bytes short-circuit to the same book
    let second = app.ingest(&md_path, None, None).unwrap();
    assert_eq!(second.book.id, first.book.id);
    assert!(
        second.warnings.iter().any(|w| w.contains("dedup")),
        "{:?}",
        second.warnings
    );
    // --force reindexes in place
    let third = app.ingest_with(&md_path, None, None, true).unwrap();
    assert_eq!(third.book.id, first.book.id);
    assert!(!third.warnings.iter().any(|w| w.contains("dedup")));
}

#[test]
fn chat_memory_search_pin_branch_edit() {
    let dir = tempfile::tempdir().unwrap();
    let pdf_path: PathBuf = dir.path().join("fixture.pdf");
    std::fs::write(&pdf_path, kr_like_pdf()).unwrap();
    let app = test_app(dir.path());
    let report = app
        .ingest(&pdf_path, Some("Fixture C"), Some("Test"))
        .unwrap();
    let answer = app
        .ask(
            report.book.id,
            None,
            "what is a pointer?",
            None,
            Some("extractive"),
        )
        .unwrap();

    // full-text search across chats
    let hits = app
        .search_messages(Some(report.book.id), "pointer")
        .unwrap();
    assert!(!hits.is_empty(), "chat search should find the pointer talk");

    // pin a citation from search results
    let chunk = app.search(report.book.id, "pointer address", 1).unwrap()[0].clone();
    let pin_id = app
        .pin_citation(answer.session_id, chunk.id, None, "key definition")
        .unwrap();
    let pins = app.pins(answer.session_id).unwrap();
    assert_eq!(pins.len(), 1);
    assert_eq!(pins[0].0, pin_id);
    assert_eq!(pins[0].2, chunk.label);

    // branch the session (summary + ladder state carry over)
    let branch_id = app.branch_session(answer.session_id, None).unwrap();
    assert_ne!(branch_id, answer.session_id);
    let source_summary = app.session_summary(answer.session_id).unwrap();
    assert!(
        !source_summary.is_empty(),
        "summary should exist after an ask"
    );
    assert_eq!(app.session_summary(branch_id).unwrap(), source_summary);
    assert_eq!(
        app.session_messages(branch_id).unwrap().len(),
        app.session_messages(answer.session_id).unwrap().len()
    );

    // edit a message and confirm FTS sees the edit
    let (first_msg_id, _, _) = {
        let store_hits = app
            .search_messages(Some(report.book.id), "pointer")
            .unwrap();
        (store_hits[0].0, store_hits[0].1, store_hits[0].2.clone())
    };
    app.edit_message(first_msg_id, "edited zebraquantum content")
        .unwrap();
    let edited = app
        .search_messages(Some(report.book.id), "zebraquantum")
        .unwrap();
    assert_eq!(edited.len(), 1);
    assert_eq!(edited[0].0, first_msg_id);

    app.unpin(pin_id).unwrap();
    assert!(app.pins(answer.session_id).unwrap().is_empty());
}

#[test]
fn post_turn_proposals_are_scoped_without_changing_mastery() {
    let dir = tempfile::tempdir().unwrap();
    let pdf_path: PathBuf = dir.path().join("fixture.pdf");
    std::fs::write(&pdf_path, kr_like_pdf()).unwrap();
    let app = test_app(dir.path());
    let report = app
        .ingest(&pdf_path, Some("Fixture C"), Some("Test"))
        .unwrap();
    let answer = app
        .ask(
            report.book.id,
            None,
            "what is a pointer?",
            None,
            Some("extractive"),
        )
        .unwrap();
    let pointer_p = |app: &App| {
        app.concepts(report.book.id)
            .unwrap()
            .into_iter()
            .find(|c| c.name == "Chapter 1 Pointers")
            .map(|c| c.p_known)
            .unwrap_or(0.0)
    };
    let before = pointer_p(&app);
    let applied = app
        .post_turn_update_with(answer.session_id, report.book.id, &FakePostTurnRuntime)
        .unwrap();
    assert_eq!(applied, 1, "only the readable concept is recorded");
    assert_eq!(pointer_p(&app), before, "model proposals cannot update mastery");
    let notes = app.export_notes(report.book.id).unwrap();
    assert!(notes.contains("Study notes"));
    assert!(notes.contains("Chapter 1 Pointers"));
}

#[test]
fn epub_ingest_and_ask() {
    let dir = tempfile::tempdir().unwrap();
    let epub_path = dir.path().join("fixture.epub");
    std::fs::write(&epub_path, synthetic_epub()).unwrap();
    let app = test_app(dir.path());
    let report = app.ingest(&epub_path, None, None).unwrap();
    assert_eq!(report.book.title, "EPUB Fixture");
    let answer = app
        .ask(
            report.book.id,
            None,
            "how does quicksort partition?",
            None,
            Some("extractive"),
        )
        .unwrap();
    assert!(answer.rendered.contains("pivot"), "{}", answer.rendered);
}

#[test]
fn djvu_ingest_and_search() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("fixture.djvu");
    std::fs::write(&path, synthetic_djvu()).unwrap();
    let app = test_app(dir.path());
    let report = app.ingest(&path, None, None).unwrap();
    let (ord, label) = app.cursor(report.book.id).unwrap();
    assert_eq!(ord, 1);
    assert_eq!(label, "DjVu p. 1");
    let hits = app.search(report.book.id, "stack overflow", 3).unwrap();
    assert!(hits.iter().any(|h| h.text.contains("Stack overflow")));
}

#[test]
fn daemon_rpc_round_trip() {
    use serde_json::json;
    let dir = tempfile::tempdir().unwrap();
    let pdf_path: PathBuf = dir.path().join("fixture.pdf");
    std::fs::write(&pdf_path, kr_like_pdf()).unwrap();
    let app = Arc::new(test_app(dir.path()));
    app.ingest(&pdf_path, Some("RPC Fixture"), None).unwrap();
    let socket = app.paths().socket_path();
    let server_app = app.clone();
    std::thread::spawn(move || {
        let _ = daemon::serve(server_app);
    });
    // wait for the socket to appear
    for _ in 0..50 {
        if socket.exists() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    let ping = daemon::rpc(&socket, "ping", json!({})).unwrap();
    assert_eq!(ping["pong"], true);
    let books = daemon::rpc(&socket, "books.list", json!({})).unwrap();
    assert_eq!(books.as_array().unwrap().len(), 1);
    let book_id = books[0]["id"].as_i64().unwrap();
    let asked = daemon::rpc(
        &socket,
        "chat.ask",
        json!({"book_id": book_id, "message": "what is a pointer?", "runtime": "extractive"}),
    )
    .unwrap();
    assert!(asked["rendered"].as_str().unwrap().contains("[p. 1"));
    // streaming mode: progress events precede the same final result
    let streamed = daemon::rpc(
        &socket,
        "chat.ask",
        json!({"book_id": book_id, "message": "what is a pointer?", "runtime": "extractive", "stream": true}),
    )
    .unwrap();
    assert!(streamed["rendered"].as_str().unwrap().contains("[p. 1"));
    // daemon status exposes the GPU watchdog state machine
    let status = daemon::rpc(&socket, "daemon.status", json!({})).unwrap();
    assert!(status["state"].is_string(), "{status}");
    assert!(
        status["socket"]
            .as_str()
            .unwrap()
            .contains("apostrophe-tutor.sock")
    );
    let warm = daemon::rpc(&socket, "daemon.warm", json!({})).unwrap();
    assert_eq!(warm["ok"], true);
    let err = daemon::rpc(&socket, "no.such.method", json!({}));
    assert!(err.is_err());
}

/// Real-book smoke test with real models (downloads on first run).
/// Run with: APOS_BOOK_TEST_PDF='~/Documents/Library/....pdf' \
///   cargo test -- --ignored real_book
#[test]
#[ignore]
fn real_book_ingest_and_ask() {
    let pdf = std::env::var("APOS_BOOK_TEST_PDF").expect("set APOS_BOOK_TEST_PDF");
    let pdf_path = PathBuf::from(pdf.replace('~', &std::env::var("HOME").unwrap()));
    let dir = tempfile::tempdir().unwrap();
    let paths = BookPaths {
        models_dir: dir.path().join("data/apos/book-tutor/models"),
        state_dir: dir.path().join("state/apos-book"),
        runtime_dir: dir.path().join("runtime"),
    };
    let config = AppConfig::from_env(paths);
    let app = App::from_config(config).unwrap();
    let report = app.ingest(&pdf_path, None, None).unwrap();
    assert!(report.chunks > 50, "chunks: {}", report.chunks);
    assert!(report.anchors > 10, "anchors: {}", report.anchors);
    eprintln!(
        "ingested {} anchors, {} chunks, warnings: {:?}",
        report.anchors, report.chunks, report.warnings
    );
    let hits = app.search(report.book.id, "pointer", 3).unwrap();
    assert!(!hits.is_empty());
    for hit in &hits {
        eprintln!(
            "[p. {}] {}",
            hit.label,
            hit.text.chars().take(120).collect::<String>()
        );
    }
}
