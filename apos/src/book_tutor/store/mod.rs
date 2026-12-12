//! SQLite store (bundled rusqlite, WAL): books, anchors, chunks with
//! FTS5 + int8 vectors, the global concept registry with prerequisite
//! edges, sessions/messages, the append-only event log that feeds
//! memory projections, per-concept BKT state, preferences, and hint
//! ladder state. One database file; no server, no container.
pub mod chunks;

use std::collections::HashMap;
use std::path::Path;

use anyhow::{Result, anyhow};
use rusqlite::{Connection, OptionalExtension, params};

use crate::book_tutor::store::chunks::ChunkDraft;

pub struct Store {
    conn: Connection,
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct BookRow {
    pub id: i64,
    pub title: String,
    pub author: String,
    pub format: String,
    pub source_path: String,
    pub content_hash: String,
    pub current_ord: u64,
    pub anchor_count: i64,
    pub chunk_count: i64,
    /// PDF ordinal minus printed folio (0 = uncalibrated).
    pub offset: i64,
    /// `engineering` | `literature` (ingest-detected, user-overridable).
    pub domain: String,
}

#[derive(Debug, Clone)]
pub struct VectorEntry {
    pub ord_end: u64,
    pub id: i64,
    pub parent_id: Option<i64>,
    pub vector: Vec<f32>,
}

pub struct PendingCheckpoint {
    pub concept_ids: Vec<i64>,
    pub chunk_ids: Vec<i64>,
    pub question: String,
    pub expected: String,
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct ChunkRow {
    pub id: i64,
    pub book_id: i64,
    pub parent_id: Option<i64>,
    pub ord_start: u64,
    pub ord_end: u64,
    pub label: String,
    pub heading_path: String,
    pub kind: String,
    pub text: String,
    /// (quantized int8 payload, dequantization scale); None for parents.
    pub embedding: Option<(Vec<i8>, f32)>,
    pub chapter_idx: i64,
    pub char_start: i64,
    pub char_end: i64,
    /// Deterministic extractive summary (parents only; "" for children).
    pub summary: String,
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct ConceptRow {
    pub id: i64,
    pub name: String,
    pub introduced_ord: u64,
    pub introduced_label: String,
    pub p_known: f64,
    pub observations: i64,
    pub hints_needed: i64,
    pub last_level: Option<i64>,
    pub misconception: Option<String>,
}

const SCHEMA: &str = r#"
CREATE TABLE IF NOT EXISTS books (
    id INTEGER PRIMARY KEY,
    title TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '',
    format TEXT NOT NULL,
    source_path TEXT NOT NULL,
    content_hash TEXT NOT NULL UNIQUE,
    current_ord INTEGER NOT NULL DEFAULT 1,
    offset INTEGER NOT NULL DEFAULT 0,
    domain TEXT NOT NULL DEFAULT 'engineering',
    active INTEGER NOT NULL DEFAULT 1,
    imported_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS book_id_floor (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    highest_id INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS embedding_indexes (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    version INTEGER NOT NULL,
    generation INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS anchors (
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    ord INTEGER NOT NULL,
    label TEXT NOT NULL,
    PRIMARY KEY (book_id, ord)
);
CREATE TABLE IF NOT EXISTS chunks (
    id INTEGER PRIMARY KEY,
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    parent_id INTEGER REFERENCES chunks(id) ON DELETE CASCADE,
    ord_start INTEGER NOT NULL,
    ord_end INTEGER NOT NULL,
    label TEXT NOT NULL,
    heading_path TEXT NOT NULL DEFAULT '',
    kind TEXT NOT NULL,
    text TEXT NOT NULL,
    embedding BLOB,
    emb_scale REAL,
    summary TEXT NOT NULL DEFAULT '',
    chapter_idx INTEGER NOT NULL DEFAULT 0,
    char_start INTEGER NOT NULL DEFAULT 0,
    char_end INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_chunks_book_kind ON chunks(book_id, kind);
CREATE INDEX IF NOT EXISTS idx_chunks_book_ord ON chunks(book_id, ord_start);
CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
    text, heading_path, book_id UNINDEXED
);
CREATE TABLE IF NOT EXISTS concepts (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    name_norm TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS book_concepts (
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    concept_id INTEGER NOT NULL REFERENCES concepts(id) ON DELETE CASCADE,
    introduced_ord INTEGER NOT NULL,
    introduced_label TEXT NOT NULL,
    PRIMARY KEY (book_id, concept_id)
);
CREATE TABLE IF NOT EXISTS concept_edges (
    concept_id INTEGER NOT NULL REFERENCES concepts(id) ON DELETE CASCADE,
    prereq_id INTEGER NOT NULL REFERENCES concepts(id) ON DELETE CASCADE,
    source TEXT NOT NULL,
    PRIMARY KEY (concept_id, prereq_id)
);
CREATE TABLE IF NOT EXISTS sessions (
    id INTEGER PRIMARY KEY,
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    title TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY,
    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
    role TEXT NOT NULL,
    body TEXT NOT NULL,
    citations_json TEXT NOT NULL DEFAULT '[]',
    hint_level INTEGER,
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY,
    ts TEXT NOT NULL DEFAULT (datetime('now')),
    kind TEXT NOT NULL,
    book_id INTEGER,
    concept_id INTEGER,
    payload_json TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE IF NOT EXISTS bkt (
    concept_id INTEGER PRIMARY KEY REFERENCES concepts(id) ON DELETE CASCADE,
    p_known REAL NOT NULL,
    observations INTEGER NOT NULL DEFAULT 0,
    hints_needed INTEGER NOT NULL DEFAULT 0,
    last_level INTEGER,
    misconception TEXT
);
CREATE TABLE IF NOT EXISTS ingest_jobs (
    id INTEGER PRIMARY KEY,
    book_id INTEGER REFERENCES books(id) ON DELETE CASCADE,
    content_hash TEXT NOT NULL,
    format TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'running',
    stage TEXT NOT NULL DEFAULT 'queued',
    done_chunks INTEGER NOT NULL DEFAULT 0,
    total_chunks INTEGER NOT NULL DEFAULT 0,
    error TEXT,
    started_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS preferences (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL,
    source TEXT NOT NULL DEFAULT 'explicit'
);
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(body, book_id UNINDEXED, session_id UNINDEXED);
CREATE TABLE IF NOT EXISTS pins (
    id INTEGER PRIMARY KEY,
    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
    chunk_id INTEGER NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    quote TEXT NOT NULL DEFAULT '',
    note TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS pending_checkpoints (
    session_id INTEGER PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
    concept_ids_json TEXT NOT NULL,
    chunk_ids_json TEXT NOT NULL,
    question TEXT NOT NULL DEFAULT '',
    expected TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS hint_state (
    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
    concept_id INTEGER NOT NULL DEFAULT 0,
    level INTEGER NOT NULL,
    PRIMARY KEY (session_id, concept_id)
);
"#;

fn backfill_messages_fts(conn: &Connection) -> Result<()> {
    let fts_count: i64 = conn.query_row("SELECT COUNT(*) FROM messages_fts", [], |r| r.get(0))?;
    if fts_count == 0 {
        conn.execute(
            "INSERT INTO messages_fts(rowid, body, book_id, session_id)
             SELECT m.id, m.body, s.book_id, s.id FROM messages m JOIN sessions s ON s.id = m.session_id",
            [],
        )?;
    }
    Ok(())
}

fn ensure_column(conn: &Connection, table: &str, column: &str, ddl: &str) -> Result<()> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
    let cols = stmt.query_map([], |row| row.get::<_, String>(1))?;
    for col in cols {
        if col? == column {
            return Ok(());
        }
    }
    conn.execute(&format!("ALTER TABLE {table} ADD COLUMN {ddl}"), [])?;
    Ok(())
}

fn ensure_offset_column(conn: &Connection) -> Result<()> {
    ensure_column(
        conn,
        "embedding_indexes",
        "generation",
        "generation INTEGER NOT NULL DEFAULT 0",
    )?;
    ensure_column(
        conn,
        "pending_checkpoints",
        "expected",
        "expected TEXT NOT NULL DEFAULT ''",
    )?;
    ensure_column(conn, "books", "offset", "offset INTEGER NOT NULL DEFAULT 0")?;
    ensure_column(conn, "books", "active", "active INTEGER NOT NULL DEFAULT 1")?;
    ensure_column(
        conn,
        "books",
        "domain",
        "domain TEXT NOT NULL DEFAULT 'engineering'",
    )?;
    ensure_column(
        conn,
        "chunks",
        "chapter_idx",
        "chapter_idx INTEGER NOT NULL DEFAULT 0",
    )?;
    ensure_column(
        conn,
        "chunks",
        "char_start",
        "char_start INTEGER NOT NULL DEFAULT 0",
    )?;
    ensure_column(
        conn,
        "chunks",
        "char_end",
        "char_end INTEGER NOT NULL DEFAULT 0",
    )?;
    ensure_column(
        conn,
        "chunks",
        "summary",
        "summary TEXT NOT NULL DEFAULT ''",
    )?;
    ensure_column(
        conn,
        "sessions",
        "summary",
        "summary TEXT NOT NULL DEFAULT ''",
    )?;
    ensure_column(
        conn,
        "bkt",
        "hints_needed",
        "hints_needed INTEGER NOT NULL DEFAULT 0",
    )?;
    ensure_column(conn, "bkt", "last_level", "last_level INTEGER")?;
    ensure_column(conn, "bkt", "misconception", "misconception TEXT")?;
    Ok(())
}

impl Store {
    pub fn open(path: &Path) -> Result<Self> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(path)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.execute_batch(SCHEMA)?;
        ensure_offset_column(&conn)?;
        backfill_messages_fts(&conn)?;
        Ok(Self { conn })
    }

    pub fn open_in_memory() -> Result<Self> {
        let conn = Connection::open_in_memory()?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.execute_batch(SCHEMA)?;
        Ok(Self { conn })
    }

    // ---- books -------------------------------------------------------

    pub fn upsert_book(
        &self,
        title: &str,
        author: &str,
        format: &str,
        source_path: &str,
        content_hash: &str,
        active: bool,
    ) -> Result<i64> {
        self.conn.execute(
            "INSERT INTO books (id, title, author, format, source_path, content_hash, active)
             VALUES (MAX(COALESCE((SELECT max(id) FROM books), 0),
                         COALESCE((SELECT highest_id FROM book_id_floor WHERE singleton = 1), 0)) + 1,
                     ?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(content_hash) DO UPDATE SET title=excluded.title,
                 author=excluded.author, source_path=excluded.source_path,
                 active=MAX(books.active, excluded.active)",
            params![title, author, format, source_path, content_hash, active],
        )?;
        self.book_id_by_hash(content_hash)
    }

    fn book_id_by_hash(&self, hash: &str) -> Result<i64> {
        Ok(self.conn.query_row(
            "SELECT id FROM books WHERE content_hash = ?1",
            params![hash],
            |row| row.get(0),
        )?)
    }

    /// Remove the book and its SQLite dependents as a single transaction.
    /// FTS tables and the event log need explicit cleanup.
    pub(crate) fn remove_book(&self, book: &BookRow) -> Result<bool> {
        let tx = self.conn.unchecked_transaction()?;
        let matches = tx
            .query_row(
                "SELECT 1 FROM books WHERE id = ?1 AND content_hash = ?2 AND source_path = ?3",
                params![book.id, book.content_hash, book.source_path],
                |_| Ok(()),
            )
            .optional()?
            .is_some();
        if !matches {
            return Ok(false);
        }
        tx.execute(
            "INSERT INTO book_id_floor (singleton, highest_id) VALUES (1, ?1)
             ON CONFLICT(singleton) DO UPDATE SET highest_id = max(highest_id, excluded.highest_id)",
            [book.id],
        )?;
        tx.execute("DELETE FROM messages_fts WHERE book_id = ?1", [book.id])?;
        tx.execute("DELETE FROM chunks_fts WHERE book_id = ?1", [book.id])?;
        tx.execute("DELETE FROM events WHERE book_id = ?1", [book.id])?;
        // Preserve learner mastery shared with surviving books.
        tx.execute(
            "DELETE FROM concepts WHERE id IN (
                SELECT concept_id FROM book_concepts WHERE book_id = ?1
                EXCEPT SELECT concept_id FROM book_concepts WHERE book_id <> ?1
            )",
            [book.id],
        )?;
        tx.execute("DELETE FROM books WHERE id = ?1", [book.id])?;
        tx.commit()?;
        Ok(true)
    }

    pub fn get_book(&self, id: i64) -> Result<BookRow> {
        self.conn
            .query_row(
                "SELECT b.id, b.title, b.author, b.format, b.source_path, b.content_hash,
                    b.current_ord,
                    (SELECT COUNT(*) FROM anchors a WHERE a.book_id = b.id),
                    (SELECT COUNT(*) FROM chunks c WHERE c.book_id = b.id),
                    b.offset, b.domain
             FROM books b WHERE b.id = ?1",
                params![id],
                row_to_book,
            )
            .map_err(|_| anyhow!("no book with id {id}"))
    }

    pub fn list_books(&self, active_only: bool) -> Result<Vec<BookRow>> {
        let mut stmt = self.conn.prepare(
            "SELECT b.id, b.title, b.author, b.format, b.source_path, b.content_hash,
                    b.current_ord,
                    (SELECT COUNT(*) FROM anchors a WHERE a.book_id = b.id),
                    (SELECT COUNT(*) FROM chunks c WHERE c.book_id = b.id),
                    b.offset, b.domain
             FROM books b WHERE NOT ?1 OR b.active ORDER BY b.title",
        )?;
        let rows = stmt.query_map([active_only], row_to_book)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn update_book_source(&self, id: i64, source_path: &str, active: bool) -> Result<()> {
        self.conn.execute(
            "UPDATE books SET source_path = ?2, active = MAX(active, ?3) WHERE id = ?1",
            params![id, source_path, active],
        )?;
        Ok(())
    }

    pub fn set_cursor(&self, book_id: i64, ord: u64) -> Result<String> {
        let label: String = self
            .conn
            .query_row(
                "SELECT label FROM anchors WHERE book_id = ?1 AND ord = ?2",
                params![book_id, ord as i64],
                |row| row.get(0),
            )
            .map_err(|_| anyhow!("book {book_id} has no anchor at position {ord}"))?;
        self.conn.execute(
            "UPDATE books SET current_ord = ?2 WHERE id = ?1",
            params![book_id, ord as i64],
        )?;
        Ok(label)
    }

    pub fn set_offset(&self, book_id: i64, offset: i64) -> Result<()> {
        self.conn.execute(
            "UPDATE books SET offset = ?2 WHERE id = ?1",
            params![book_id, offset],
        )?;
        Ok(())
    }

    /// Resolve a user-supplied cursor label (printed folio like "120" or
    /// "xiv", PDF page number, or anchor label) to an ordinal.
    pub fn resolve_anchor(&self, book_id: i64, label: &str) -> Result<Option<u64>> {
        let label = label.trim();
        if let Ok(ord) = self.conn.query_row(
            "SELECT ord FROM anchors WHERE book_id = ?1 AND label = ?2",
            params![book_id, label],
            |row| row.get::<_, i64>(0),
        ) {
            return Ok(Some(ord as u64));
        }
        if let Ok(n) = label.parse::<u64>() {
            // treat bare numbers as printed folio first (already tried via
            // label), then as PDF position, then via calibration offset
            if self.conn.query_row(
                "SELECT COUNT(*) FROM anchors WHERE book_id = ?1 AND ord = ?2",
                params![book_id, n as i64],
                |row| row.get::<_, i64>(0),
            )? > 0
            {
                // ambiguous when offset != 0: the folio reading wins if
                // calibration maps this printed page elsewhere
                let offset: i64 = self.conn.query_row(
                    "SELECT offset FROM books WHERE id = ?1",
                    params![book_id],
                    |row| row.get(0),
                )?;
                if offset != 0 {
                    if let Ok(ord) = self.conn.query_row(
                        "SELECT ord FROM anchors WHERE book_id = ?1 AND label = ?2",
                        params![book_id, label],
                        |row| row.get::<_, i64>(0),
                    ) {
                        return Ok(Some(ord as u64));
                    }
                    let target = n as i64 + offset;
                    if target >= 1
                        && self.conn.query_row(
                            "SELECT COUNT(*) FROM anchors WHERE book_id = ?1 AND ord = ?2",
                            params![book_id, target],
                            |row| row.get::<_, i64>(0),
                        )? > 0
                    {
                        return Ok(Some(target as u64));
                    }
                }
                return Ok(Some(n));
            }
            // printed folio through calibration when no anchor carries it
            let offset: i64 = self.conn.query_row(
                "SELECT offset FROM books WHERE id = ?1",
                params![book_id],
                |row| row.get(0),
            )?;
            if offset != 0 {
                let target = n as i64 + offset;
                if target >= 1
                    && self.conn.query_row(
                        "SELECT COUNT(*) FROM anchors WHERE book_id = ?1 AND ord = ?2",
                        params![book_id, target],
                        |row| row.get::<_, i64>(0),
                    )? > 0
                {
                    return Ok(Some(target as u64));
                }
            }
        }
        Ok(None)
    }

    pub fn anchors(&self, book_id: i64) -> Result<Vec<(u64, String)>> {
        let mut stmt = self
            .conn
            .prepare("SELECT ord, label FROM anchors WHERE book_id = ?1 ORDER BY ord")?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((row.get::<_, i64>(0)? as u64, row.get::<_, String>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    // ---- content replacement (ingest) --------------------------------

    /// Replace anchors/chunks for a book in one transaction. Embeddings
    /// arrive aligned with `drafts` (None for parents or hash mode off).
    pub fn embedding_index_version(&self, book_id: i64) -> Result<i64> {
        Ok(self
            .conn
            .query_row(
                "SELECT version FROM embedding_indexes WHERE book_id = ?1",
                [book_id],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or(1))
    }

    pub fn embedding_generation(&self, book_id: i64) -> Result<i64> {
        Ok(self
            .conn
            .query_row(
                "SELECT generation FROM embedding_indexes WHERE book_id = ?1",
                [book_id],
                |row| row.get(0),
            )
            .optional()?
            .unwrap_or(-1))
    }

    pub fn replace_content(
        &self,
        book_id: i64,
        anchors: &[(u64, String)],
        drafts: &[ChunkDraft],
        embeddings: &[Option<Vec<f32>>],
    ) -> Result<()> {
        let tx = self.conn.unchecked_transaction()?;
        self.anchor_legacy_citations(&self.get_book(book_id)?)?;
        tx.execute(
            "DELETE FROM chunks_fts WHERE book_id = ?1",
            params![book_id],
        )?;
        tx.execute(
            "DELETE FROM pending_checkpoints WHERE session_id IN
             (SELECT id FROM sessions WHERE book_id = ?1)",
            [book_id],
        )?;
        tx.execute("DELETE FROM chunks WHERE book_id = ?1", params![book_id])?;
        tx.execute("DELETE FROM anchors WHERE book_id = ?1", params![book_id])?;
        tx.execute(
            "DELETE FROM book_concepts WHERE book_id = ?1",
            params![book_id],
        )?;

        for (ord, label) in anchors {
            tx.execute(
                "INSERT INTO anchors (book_id, ord, label) VALUES (?1, ?2, ?3)",
                params![book_id, *ord as i64, label],
            )?;
        }

        let mut ids: Vec<i64> = Vec::with_capacity(drafts.len());
        for draft in drafts {
            let (blob, scale) = match embeddings.get(ids.len()) {
                Some(Some(vector)) => {
                    let (bytes, scale) = quantize(vector);
                    (Some(bytes), Some(scale))
                }
                _ => (None, None),
            };
            tx.execute(
                "INSERT INTO chunks (book_id, parent_id, ord_start, ord_end, label, heading_path, kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary)
                 VALUES (?1, NULL, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
                params![
                    book_id,
                    draft.ord_start as i64,
                    draft.ord_end as i64,
                    draft.label,
                    draft.heading_path,
                    draft.kind,
                    draft.text,
                    blob,
                    scale,
                    draft.chapter_idx as i64,
                    draft.char_start as i64,
                    draft.char_end as i64,
                    draft.summary
                ],
            )?;
            ids.push(tx.last_insert_rowid());
        }
        for (i, draft) in drafts.iter().enumerate() {
            if let Some(parent) = draft.parent_index {
                tx.execute(
                    "UPDATE chunks SET parent_id = ?2 WHERE id = ?1",
                    params![ids[i], ids[parent]],
                )?;
            }
        }
        // external-content FTS5: rebuild rows for this book
        tx.execute(
            "INSERT INTO chunks_fts(rowid, text, heading_path, book_id)
             SELECT id, text, heading_path, book_id FROM chunks WHERE book_id = ?1",
            params![book_id],
        )?;
        tx.execute(
            "INSERT INTO embedding_indexes (book_id, version) VALUES (?1, 2)
             ON CONFLICT(book_id) DO UPDATE SET version = excluded.version, generation = generation + 1",
            [book_id],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn chunk(&self, id: i64) -> Result<ChunkRow> {
        self.conn.query_row(
            "SELECT id, book_id, parent_id, ord_start, ord_end, label, heading_path, kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary
             FROM chunks WHERE id = ?1",
            params![id],
            row_to_chunk,
        ).map_err(|_| anyhow!("no chunk {id}"))
    }

    /// Dequantized child vectors (+ parent link) without chunk text:
    /// the vector-scan path must not drag every chunk's text along.
    pub fn child_vectors(&self, book_id: i64) -> Result<Vec<VectorEntry>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, parent_id, embedding, emb_scale, ord_end FROM chunks
             WHERE book_id = ?1 AND parent_id IS NOT NULL AND embedding IS NOT NULL ORDER BY id",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, Option<i64>>(1)?,
                row.get::<_, Vec<u8>>(2)?,
                row.get::<_, f32>(3)?,
                row.get::<_, i64>(4)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id, parent_id, bytes, scale, ord_end) = row?;
            let signed: Vec<i8> = bytes.iter().map(|b| *b as i8).collect();
            out.push(VectorEntry {
                ord_end: ord_end as u64,
                id,
                parent_id,
                vector: dequantize(&signed, scale),
            });
        }
        Ok(out)
    }

    pub fn chunks_of_book(&self, book_id: i64, children_only: bool) -> Result<Vec<ChunkRow>> {
        let sql = if children_only {
            "SELECT id, book_id, parent_id, ord_start, ord_end, label, heading_path, kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary
             FROM chunks WHERE book_id = ?1 AND parent_id IS NOT NULL ORDER BY id"
        } else {
            "SELECT id, book_id, parent_id, ord_start, ord_end, label, heading_path, kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary
             FROM chunks WHERE book_id = ?1 ORDER BY id"
        };
        let mut stmt = self.conn.prepare(sql)?;
        let rows = stmt.query_map(params![book_id], row_to_chunk)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn page_previews(&self, book_id: i64, ords: &[u64]) -> Result<Vec<(u64, String)>> {
        let mut preview = self.conn.prepare(
            "SELECT substr(text, 1, 480) FROM chunks
             WHERE book_id = ?1 AND ord_start <= ?2 AND ord_end >= ?2
             ORDER BY parent_id IS NULL, ord_start, char_start, id LIMIT 1",
        )?;
        let mut pages = Vec::new();
        for &ord in ords {
            let mut rows = preview.query(params![book_id, i64::try_from(ord)?])?;
            if let Some(row) = rows.next()? {
                pages.push((ord, row.get(0)?));
            }
        }
        Ok(pages)
    }

    pub fn reference_location(
        &self,
        book_id: i64,
        chunk_id: i64,
        quote: &str,
    ) -> Result<Option<(i64, u64, String)>> {
        let quote = quote.split_whitespace().collect::<Vec<_>>().join(" ");
        if quote.is_empty() {
            return Ok(None);
        }
        if let Ok(chunk) = self.chunk(chunk_id)
            && chunk.book_id == book_id
            && chunk
                .text
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .contains(&quote)
        {
            return Ok(Some((chunk.id, chunk.ord_start, chunk.label)));
        }
        // A reimport can change chunk ids and split an old chapter into new pages.
        let mut stmt = self.conn.prepare(
            "SELECT id, ord_start, label FROM chunks
             WHERE book_id = ?1 AND instr(replace(replace(replace(text, char(10), ' '),
                                                   char(13), ' '), char(9), ' '), ?2) > 0
             ORDER BY parent_id IS NULL, ord_start, char_start, id LIMIT 1",
        )?;
        let mut rows = stmt.query(params![book_id, quote])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };
        Ok(Some((
            row.get(0)?,
            u64::try_from(row.get::<_, i64>(1)?)?,
            row.get(2)?,
        )))
    }

    /// BM25 over child chunks of one book.
    pub fn fts_search(&self, book_id: i64, terms: &[String], limit: usize) -> Result<Vec<i64>> {
        self.fts_search_scoped(book_id, terms, limit, None)
    }

    pub fn fts_search_scoped(
        &self,
        book_id: i64,
        terms: &[String],
        limit: usize,
        scope: Option<(u64, bool)>,
    ) -> Result<Vec<i64>> {
        if terms.is_empty() {
            return Ok(Vec::new());
        }
        let query = terms
            .iter()
            .map(|t| format!("\"{}\"", t.replace('"', "")))
            .collect::<Vec<_>>()
            .join(" OR ");
        let mut stmt = self.conn.prepare(
            "SELECT rowid FROM chunks_fts
             WHERE chunks_fts MATCH ?1 AND book_id = ?2
               AND rowid IN (SELECT id FROM chunks WHERE book_id = ?2 AND parent_id IS NOT NULL
                 AND (?4 IS NULL OR ((ord_end <= ?4) = ?5)))
             ORDER BY bm25(chunks_fts) LIMIT ?3",
        )?;
        let rows = stmt.query_map(
            params![
                query,
                book_id,
                limit as i64,
                scope.map(|(ord, _)| ord as i64),
                scope.map(|(_, before)| before)
            ],
            |row| row.get::<_, i64>(0),
        )?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    // ---- concepts -----------------------------------------------------

    pub fn ensure_concept(&self, name: &str) -> Result<i64> {
        let display = name.trim();
        let norm = display.to_lowercase();
        self.conn.execute(
            "INSERT INTO concepts (name, name_norm) VALUES (?1, ?2)
             ON CONFLICT(name_norm) DO NOTHING",
            params![display, norm],
        )?;
        Ok(self.conn.query_row(
            "SELECT id FROM concepts WHERE name_norm = ?1",
            params![norm],
            |row| row.get(0),
        )?)
    }

    pub fn link_book_concept(
        &self,
        book_id: i64,
        concept_id: i64,
        ord: u64,
        label: &str,
    ) -> Result<()> {
        self.conn.execute(
            "INSERT INTO book_concepts (book_id, concept_id, introduced_ord, introduced_label)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(book_id, concept_id) DO UPDATE SET introduced_ord = excluded.introduced_ord,
                 introduced_label = excluded.introduced_label",
            params![book_id, concept_id, ord as i64, label],
        )?;
        Ok(())
    }

    pub fn forget_mastery(&self, name: &str) -> Result<bool> {
        let norm = name.trim().to_lowercase();
        let tx = self.conn.unchecked_transaction()?;
        let id: Option<i64> = tx
            .query_row(
                "SELECT id FROM concepts WHERE name_norm = ?1",
                [norm],
                |row| row.get(0),
            )
            .optional()?;
        let Some(id) = id else { return Ok(false) };
        tx.execute("DELETE FROM bkt WHERE concept_id = ?1", [id])?;
        tx.execute("DELETE FROM hint_state WHERE concept_id = ?1", [id])?;
        tx.execute(
            "DELETE FROM pending_checkpoints
             WHERE EXISTS (SELECT 1 FROM json_each(concept_ids_json) WHERE value = ?1)",
            [id],
        )?;
        tx.execute(
            "DELETE FROM events WHERE concept_id = ?1
             AND kind IN ('mastery.assess', 'mastery.auto', 'memory.post_turn')",
            [id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    pub fn due_reviews(&self, book_id: i64) -> Result<Vec<(String, String)>> {
        let mut stmt = self.conn.prepare(
            "WITH review AS (
                SELECT c.name, bc.introduced_label AS label,
                    COALESCE(b.p_known, 0) AS mastery,
                    COALESCE(
                        julianday((SELECT max(e.ts) FROM events e WHERE e.concept_id = c.id
                            AND e.kind IN ('mastery.assess', 'mastery.auto'))),
                        julianday(books.imported_at)
                    ) + CASE WHEN b.p_known >= 0.85 THEN 14
                             WHEN b.p_known >= 0.65 THEN 7
                             WHEN b.p_known >= 0.4 THEN 3 ELSE 1 END AS due
                FROM book_concepts bc
                JOIN books ON books.id = bc.book_id
                JOIN concepts c ON c.id = bc.concept_id
                LEFT JOIN bkt b ON b.concept_id = c.id
                WHERE bc.book_id = ?1 AND bc.introduced_ord BETWEEN 1 AND books.current_ord
            )
            SELECT name, label FROM review WHERE due <= julianday('now')
            ORDER BY due, mastery, name LIMIT 12",
        )?;
        let rows = stmt.query_map([book_id], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn add_prereq(&self, concept_id: i64, prereq_id: i64, source: &str) -> Result<()> {
        self.conn.execute(
            "INSERT INTO concept_edges (concept_id, prereq_id, source) VALUES (?1, ?2, ?3)
             ON CONFLICT DO NOTHING",
            params![concept_id, prereq_id, source],
        )?;
        Ok(())
    }

    pub fn book_concepts(&self, book_id: i64) -> Result<Vec<ConceptRow>> {
        let mut stmt = self.conn.prepare(
            "SELECT c.id, c.name, bc.introduced_ord, bc.introduced_label,
                    COALESCE(b.p_known, 0.0), COALESCE(b.observations, 0),
                    COALESCE(b.hints_needed, 0), b.last_level, b.misconception
             FROM book_concepts bc
             JOIN concepts c ON c.id = bc.concept_id
             LEFT JOIN bkt b ON b.concept_id = c.id
             WHERE bc.book_id = ?1
             ORDER BY bc.introduced_ord, c.name",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok(ConceptRow {
                id: row.get(0)?,
                name: row.get(1)?,
                introduced_ord: row.get::<_, i64>(2)? as u64,
                introduced_label: row.get(3)?,
                p_known: row.get(4)?,
                observations: row.get(5)?,
                hints_needed: row.get(6)?,
                last_level: row.get(7)?,
                misconception: row.get(8)?,
            })
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn all_concept_names(&self) -> Result<Vec<(i64, String)>> {
        let mut stmt = self
            .conn
            .prepare("SELECT id, name FROM concepts ORDER BY length(name) DESC")?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    // ---- BKT ----------------------------------------------------------

    pub fn get_bkt(&self, concept_id: i64) -> Result<(f64, i64)> {
        let row = self.conn.query_row(
            "SELECT p_known, observations FROM bkt WHERE concept_id = ?1",
            params![concept_id],
            |row| Ok((row.get::<_, f64>(0)?, row.get::<_, i64>(1)?)),
        );
        Ok(row.unwrap_or((f64::NAN, 0)))
    }

    pub fn set_bkt(&self, concept_id: i64, p_known: f64, observations: i64) -> Result<()> {
        self.conn.execute(
            "INSERT INTO bkt (concept_id, p_known, observations) VALUES (?1, ?2, ?3)
             ON CONFLICT(concept_id) DO UPDATE SET p_known = excluded.p_known,
                 observations = excluded.observations",
            params![concept_id, p_known, observations],
        )?;
        Ok(())
    }

    // ---- sessions / messages / events ---------------------------------

    pub fn new_session(&self, book_id: i64, title: &str) -> Result<i64> {
        self.conn.execute(
            "INSERT INTO sessions (book_id, title) VALUES (?1, ?2)",
            params![book_id, title],
        )?;
        Ok(self.conn.last_insert_rowid())
    }

    pub fn delete_session(&self, book_id: i64, session_id: i64) -> Result<bool> {
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "DELETE FROM messages_fts WHERE session_id = ?2
             AND EXISTS (SELECT 1 FROM sessions WHERE book_id = ?1 AND id = ?2)",
            params![book_id, session_id],
        )?;
        let deleted = tx.execute(
            "DELETE FROM sessions WHERE book_id = ?1 AND id = ?2",
            params![book_id, session_id],
        )?;
        tx.commit()?;
        Ok(deleted != 0)
    }

    pub fn list_sessions(&self, book_id: i64) -> Result<Vec<(i64, String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT s.id, COALESCE(
                 CASE WHEN trim(s.title) <> '' AND s.title NOT LIKE 'About this passage:%' THEN s.title END,
                 (SELECT substr(m.body, 1, 2400) FROM messages m
                  WHERE m.session_id = s.id AND m.role = 'user' ORDER BY m.id LIMIT 1),
                 ''), s.created_at
             FROM sessions s WHERE s.book_id = ?1 ORDER BY s.id DESC",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn add_message(
        &self,
        session_id: i64,
        role: &str,
        body: &str,
        citations_json: &str,
        hint_level: Option<i64>,
    ) -> Result<i64> {
        self.conn.execute(
            "INSERT INTO messages (session_id, role, body, citations_json, hint_level)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![session_id, role, body, citations_json, hint_level],
        )?;
        let message_id = self.conn.last_insert_rowid();
        self.conn.execute(
            "UPDATE sessions SET updated_at = datetime('now') WHERE id = ?1",
            params![session_id],
        )?;
        let book_id: Option<i64> = self
            .conn
            .query_row(
                "SELECT book_id FROM sessions WHERE id = ?1",
                params![session_id],
                |r| r.get(0),
            )
            .ok();
        if let Some(book_id) = book_id {
            let _ = self.conn.execute(
                "INSERT INTO messages_fts(rowid, body, book_id, session_id) VALUES (?1, ?2, ?3, ?4)",
                params![message_id, body, book_id, session_id],
            );
        }
        Ok(message_id)
    }

    pub fn session_messages(
        &self,
        session_id: i64,
    ) -> Result<Vec<(String, String, String, Option<i64>)>> {
        let mut stmt = self.conn.prepare(
            "SELECT role, body, citations_json, hint_level FROM messages WHERE session_id = ?1 ORDER BY id",
        )?;
        let rows = stmt.query_map(params![session_id], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })?;
        let book_id: Option<i64> = self
            .conn
            .query_row(
                "SELECT book_id FROM sessions WHERE id = ?1",
                [session_id],
                |row| row.get(0),
            )
            .optional()?;
        let book = book_id.map(|id| self.get_book(id)).transpose()?;
        let mut out = Vec::new();
        for row in rows {
            let (role, body, raw, level): (String, String, String, Option<i64>) = row?;
            let mut resolved = Vec::new();
            if let Some(book) = &book {
                for citation in
                    serde_json::from_str::<Vec<crate::book_tutor::tutor::verify::Citation>>(&raw)
                        .unwrap_or_default()
                {
                    if let Some(citation) = self.resolve_citation(book, u64::MAX, &citation)? {
                        resolved.push(citation);
                    }
                }
            }
            out.push((role, body, serde_json::to_string(&resolved)?, level));
        }
        Ok(out)
    }

    pub fn recent_messages(&self, session_id: i64, limit: usize) -> Result<Vec<(String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT role, body FROM messages WHERE session_id = ?1 ORDER BY id DESC LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![session_id, limit as i64], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        out.reverse();
        Ok(out)
    }

    pub fn record_event(
        &self,
        kind: &str,
        book_id: Option<i64>,
        concept_id: Option<i64>,
        payload_json: &str,
    ) -> Result<()> {
        self.conn.execute(
            "INSERT INTO events (kind, book_id, concept_id, payload_json) VALUES (?1, ?2, ?3, ?4)",
            params![kind, book_id, concept_id, payload_json],
        )?;
        Ok(())
    }

    pub fn recent_events(
        &self,
        book_id: i64,
        limit: usize,
    ) -> Result<Vec<(String, String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT ts, kind, payload_json FROM events
             WHERE book_id = ?1 OR book_id IS NULL ORDER BY id DESC LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![book_id, limit as i64], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    // ---- preferences & ladder -----------------------------------------

    pub fn set_pref(&self, key: &str, value: &str, source: &str) -> Result<()> {
        self.conn.execute(
            "INSERT INTO preferences (key, value, source) VALUES (?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, source = excluded.source",
            params![key, value, source],
        )?;
        Ok(())
    }

    pub fn prefs(&self) -> Result<HashMap<String, String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT key, value FROM preferences ORDER BY key")?;
        let rows = stmt.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let (k, v) = row?;
            out.insert(k, v);
        }
        Ok(out)
    }

    pub fn get_hint_level(&self, session_id: i64, concept_id: i64) -> Result<Option<u8>> {
        let row = self.conn.query_row(
            "SELECT level FROM hint_state WHERE session_id = ?1 AND concept_id = ?2",
            params![session_id, concept_id],
            |row| row.get::<_, i64>(0),
        );
        Ok(row.ok().map(|v| v.clamp(0, 5) as u8))
    }

    pub fn set_hint_level(&self, session_id: i64, concept_id: i64, level: u8) -> Result<()> {
        self.conn.execute(
            "INSERT INTO hint_state (session_id, concept_id, level) VALUES (?1, ?2, ?3)
             ON CONFLICT(session_id, concept_id) DO UPDATE SET level = excluded.level",
            params![session_id, concept_id, level],
        )?;
        Ok(())
    }

    pub fn set_pending_checkpoint(
        &self,
        session_id: i64,
        concept_ids: &[i64],
        chunk_ids: &[i64],
        question: &str,
        expected: &str,
    ) -> Result<()> {
        self.conn.execute(
            "INSERT INTO pending_checkpoints (session_id, concept_ids_json, chunk_ids_json, question, expected)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(session_id) DO UPDATE SET concept_ids_json = excluded.concept_ids_json,
                 chunk_ids_json = excluded.chunk_ids_json, question = excluded.question,
                 expected = excluded.expected,
                 created_at = datetime('now')",
            params![
                session_id,
                serde_json::to_string(concept_ids)?,
                serde_json::to_string(chunk_ids)?,
                question,
                expected
            ],
        )?;
        Ok(())
    }

    pub fn get_pending_checkpoint(&self, session_id: i64) -> Result<Option<PendingCheckpoint>> {
        let row = self.conn.query_row(
            "SELECT concept_ids_json, chunk_ids_json, question, expected FROM pending_checkpoints WHERE session_id = ?1",
            params![session_id],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                ))
            },
        ).optional()?;
        match row {
            Some((concepts, chunks, question, expected)) => Ok(Some(PendingCheckpoint {
                concept_ids: serde_json::from_str(&concepts)?,
                chunk_ids: serde_json::from_str(&chunks)?,
                question,
                expected,
            })),
            None => Ok(None),
        }
    }

    pub fn clear_pending_checkpoint(&self, session_id: i64) -> Result<()> {
        self.conn.execute(
            "DELETE FROM pending_checkpoints WHERE session_id = ?1",
            params![session_id],
        )?;
        Ok(())
    }
    pub fn book_by_hash(&self, hash: &str) -> Result<Option<i64>> {
        let row = self.conn.query_row(
            "SELECT id FROM books WHERE content_hash = ?1",
            params![hash],
            |row| row.get(0),
        );
        Ok(row.ok())
    }

    /// (anchors, chunks, parents) counts for dedup short-circuits.
    pub fn counts(&self, book_id: i64) -> Result<(i64, i64, i64)> {
        Ok((
            self.conn.query_row(
                "SELECT COUNT(*) FROM anchors WHERE book_id = ?1",
                params![book_id],
                |r| r.get(0),
            )?,
            self.conn.query_row(
                "SELECT COUNT(*) FROM chunks WHERE book_id = ?1",
                params![book_id],
                |r| r.get(0),
            )?,
            self.conn.query_row(
                "SELECT COUNT(*) FROM chunks WHERE book_id = ?1 AND parent_id IS NULL",
                params![book_id],
                |r| r.get(0),
            )?,
        ))
    }

    pub fn set_domain(&self, book_id: i64, domain: &str) -> Result<()> {
        self.conn.execute(
            "UPDATE books SET domain = ?2 WHERE id = ?1",
            params![book_id, domain],
        )?;
        Ok(())
    }

    pub fn start_ingest_job(&self, book_id: i64, hash: &str, format: &str) -> Result<i64> {
        let tx = self.conn.unchecked_transaction()?;
        // The caller holds the content lock, so another running job for
        // this hash was interrupted before it could record its exit.
        tx.execute(
            "UPDATE ingest_jobs SET status = 'interrupted', updated_at = datetime('now')
             WHERE content_hash = ?1 AND status = 'running'",
            [hash],
        )?;
        tx.execute(
            "INSERT INTO ingest_jobs (book_id, content_hash, format, status, stage) VALUES (?1, ?2, ?3, 'running', 'extracting')",
            params![book_id, hash, format],
        )?;
        let id = tx.last_insert_rowid();
        tx.commit()?;
        Ok(id)
    }

    pub fn update_ingest_job(&self, job_id: i64, stage: &str, done: i64, total: i64) -> Result<()> {
        self.conn.execute(
            "UPDATE ingest_jobs SET stage = ?2, done_chunks = ?3, total_chunks = ?4, updated_at = datetime('now') WHERE id = ?1",
            params![job_id, stage, done, total],
        )?;
        Ok(())
    }

    pub fn finish_ingest_job(&self, job_id: i64, status: &str, error: Option<&str>) -> Result<()> {
        self.conn.execute(
            "UPDATE ingest_jobs SET status = ?2, error = ?3, updated_at = datetime('now') WHERE id = ?1",
            params![job_id, status, error],
        )?;
        Ok(())
    }

    pub fn ingest_jobs(&self, book_id: i64) -> Result<Vec<(i64, String, String, i64, i64)>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, status, stage, done_chunks, total_chunks FROM ingest_jobs WHERE book_id = ?1 ORDER BY id DESC LIMIT 10",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// Record a hint outcome for the mastery ledger: bumps hints
    /// needed, stamps the level, stores (wrong) or keeps (correct)
    /// the misconception note.
    pub fn record_hint_outcome(
        &self,
        concept_id: i64,
        level: u8,
        misconception: Option<&str>,
    ) -> Result<()> {
        self.conn.execute(
            "INSERT INTO bkt (concept_id, p_known, observations, hints_needed, last_level, misconception)
             VALUES (?1, 0.1, 0, 1, ?2, ?3)
             ON CONFLICT(concept_id) DO UPDATE SET
                 hints_needed = bkt.hints_needed + 1,
                 last_level = excluded.last_level,
                 misconception = COALESCE(excluded.misconception, bkt.misconception)",
            params![concept_id, level as i64, misconception],
        )?;
        Ok(())
    }
    pub fn edit_message(&self, message_id: i64, body: &str) -> Result<()> {
        let affected = self.conn.execute(
            "UPDATE messages SET body = ?2, citations_json = '[]', hint_level = NULL WHERE id = ?1",
            params![message_id, body],
        )?;
        if affected == 0 {
            return Err(anyhow!("no message {message_id}"));
        }
        let _ = self.conn.execute(
            "UPDATE messages_fts SET body = ?2 WHERE rowid = ?1",
            params![message_id, body],
        );
        Ok(())
    }

    pub fn search_messages(
        &self,
        book_id: Option<i64>,
        query: &str,
        limit: usize,
    ) -> Result<Vec<(i64, i64, String, String, String)>> {
        let terms: Vec<String> = query
            .to_lowercase()
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| w.len() >= 2)
            .map(|w| format!("\"{}\"", w.replace('"', "")))
            .collect();
        if terms.is_empty() {
            return Ok(Vec::new());
        }
        let match_expr = terms.join(" OR ");
        let (sql, args): (&str, Vec<rusqlite::types::Value>) = match book_id {
            Some(id) => (
                "SELECT rowid, session_id, snippet(messages_fts, 0, '<', '>', '...', 12), '' , '' FROM messages_fts
                 WHERE messages_fts MATCH ?1 AND book_id = ?2 ORDER BY rowid DESC LIMIT ?3",
                vec![
                    rusqlite::types::Value::Text(match_expr),
                    rusqlite::types::Value::Integer(id),
                    rusqlite::types::Value::Integer(limit as i64),
                ],
            ),
            None => (
                "SELECT rowid, session_id, snippet(messages_fts, 0, '<', '>', '...', 12), '', '' FROM messages_fts
                 WHERE messages_fts MATCH ?1 ORDER BY rowid DESC LIMIT ?2",
                vec![
                    rusqlite::types::Value::Text(match_expr),
                    rusqlite::types::Value::Integer(limit as i64),
                ],
            ),
        };
        let mut stmt = self.conn.prepare(sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(args), |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
                String::new(),
                String::new(),
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (mid, sid, snippet, _, _) = row?;
            let (role, body): (String, String) = self.conn.query_row(
                "SELECT role, body FROM messages WHERE id = ?1",
                params![mid],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            out.push((mid, sid, role, snippet, body));
        }
        Ok(out)
    }

    fn anchor_legacy_citations(&self, book: &BookRow) -> Result<()> {
        use crate::book_tutor::tutor::verify::Citation;

        let mut stmt = self.conn.prepare(
            "SELECT m.id, m.citations_json FROM messages m JOIN sessions s ON s.id = m.session_id
             WHERE s.book_id = ?1 AND m.role = 'assistant' AND m.citations_json <> '[]'",
        )?;
        let rows = stmt.query_map([book.id], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut updates = Vec::new();
        for row in rows {
            let (id, raw) = row?;
            let Ok(mut citations) = serde_json::from_str::<Vec<Citation>>(&raw) else {
                continue;
            };
            let mut changed = false;
            for citation in citations
                .iter_mut()
                .filter(|citation| citation.anchor.is_none())
            {
                if let Some(mut resolved) = self.resolve_citation(book, u64::MAX, citation)? {
                    let chunk = self.chunk(resolved.chunk_id)?;
                    resolved.anchor_to(&book.content_hash, &chunk);
                    *citation = resolved;
                    changed = true;
                }
            }
            if changed {
                updates.push((id, serde_json::to_string(&citations)?));
            }
        }
        for (id, citations) in updates {
            self.conn.execute(
                "UPDATE messages SET citations_json = ?2 WHERE id = ?1",
                params![id, citations],
            )?;
        }
        Ok(())
    }

    /// Resolve a persisted citation against the current index. Chunk IDs
    /// are convenient within an index, but may be recycled on replacement.
    pub fn resolve_citation(
        &self,
        book: &BookRow,
        cursor: u64,
        citation: &crate::book_tutor::tutor::verify::Citation,
    ) -> Result<Option<crate::book_tutor::tutor::verify::Citation>> {
        use crate::book_tutor::tutor::verify::{Citation, normalize_ws, quote_hash};

        let quote = normalize_ws(&citation.quote);
        let matches = |chunk: &ChunkRow| {
            chunk.book_id == book.id
                && chunk.ord_end <= cursor
                && chunk.ord_start == chunk.ord_end
                && (quote.is_empty() || normalize_ws(&chunk.text).contains(&quote))
        };
        let Some(anchor) = &citation.anchor else {
            // Legacy citations can only be recovered when their original
            // row and quotation still agree.
            return Ok(self
                .chunk(citation.chunk_id)
                .ok()
                .filter(|chunk| {
                    !quote.is_empty() && chunk.label == citation.label && matches(chunk)
                })
                .map(|_| citation.clone()));
        };
        if anchor.book_hash != book.content_hash
            || anchor.ordinal > cursor
            || anchor.quote_hash != quote_hash(&citation.quote)
        {
            return Ok(None);
        }
        let mut stmt = self.conn.prepare(
            "SELECT id, book_id, parent_id, ord_start, ord_end, label, heading_path,
                    kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary
             FROM chunks WHERE book_id = ?1 AND ord_start = ?2 AND ord_end = ?2
                 AND kind = ?3 ORDER BY abs(char_start - ?4), id",
        )?;
        let rows = stmt.query_map(
            params![
                book.id,
                i64::try_from(anchor.ordinal)?,
                anchor.kind,
                anchor.offset
            ],
            row_to_chunk,
        )?;
        for row in rows {
            let chunk = row?;
            if matches(&chunk) {
                let mut resolved = Citation::new(&chunk, citation.quote.clone());
                resolved.anchor_to(&book.content_hash, &chunk);
                return Ok(Some(resolved));
            }
        }
        Ok(None)
    }

    pub fn tutor_context(&self, book: &BookRow, session_id: i64) -> Result<Vec<(String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT body, citations_json FROM messages
             WHERE session_id = ?1 AND role = 'assistant' AND hint_level BETWEEN 1 AND 2
             ORDER BY id DESC LIMIT 3",
        )?;
        let rows = stmt.query_map([session_id], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut turns = Vec::new();
        for row in rows {
            let (body, citations) = row?;
            if let Some(excerpt) =
                self.valid_explanation(book, book.current_ord, &body, &citations)?
            {
                turns.push(("assistant".to_owned(), excerpt));
            }
        }
        turns.reverse();
        Ok(turns)
    }

    fn valid_explanation(
        &self,
        book: &BookRow,
        cursor: u64,
        body: &str,
        raw_citations: &str,
    ) -> Result<Option<String>> {
        use crate::book_tutor::tutor::verify::Citation;
        let Ok(citations) = serde_json::from_str::<Vec<Citation>>(raw_citations) else {
            return Ok(None);
        };
        if citations.is_empty() {
            return Ok(None);
        }
        for citation in &citations {
            if self.resolve_citation(book, cursor, citation)?.is_none()
                || citation
                    .anchor
                    .as_ref()
                    .is_some_and(|anchor| anchor.kind == "figure")
            {
                return Ok(None);
            }
        }
        let excerpt = body.split("\n\nCheck yourself:").next().unwrap_or_default();
        let excerpt = if excerpt.starts_with("Signpost:") {
            excerpt.split_once("\n\n").map_or("", |(_, text)| text)
        } else {
            excerpt
        };
        Ok((!excerpt.is_empty()).then(|| excerpt.to_owned()))
    }

    pub fn relevant_explanations(
        &self,
        book_id: i64,
        cursor: u64,
        question: &str,
    ) -> Result<Vec<(String, String)>> {
        let book = self.get_book(book_id)?;
        let mut result = Vec::new();
        let query = crate::book_tutor::retrieve::tokenize_query(question).join(" ");
        for (message_id, _, role, _, body) in self.search_messages(Some(book_id), &query, 16)? {
            if role != "assistant" {
                continue;
            }
            let (raw, level): (String, Option<i64>) = self.conn.query_row(
                "SELECT citations_json, hint_level FROM messages WHERE id = ?1",
                [message_id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?;
            if level.is_none_or(|level| level > 2) {
                continue;
            }
            if let Some(excerpt) = self.valid_explanation(&book, cursor, &body, &raw)? {
                result.push((role, excerpt));
            }
            if result.len() == 3 {
                break;
            }
        }
        Ok(result)
    }

    pub fn pin_citation(
        &self,
        session_id: i64,
        chunk_id: i64,
        label: &str,
        quote: &str,
        note: &str,
    ) -> Result<i64> {
        self.conn.execute(
            "INSERT INTO pins (session_id, chunk_id, label, quote, note) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![session_id, chunk_id, label, quote, note],
        )?;
        Ok(self.conn.last_insert_rowid())
    }

    pub fn unpin(&self, pin_id: i64) -> Result<()> {
        self.conn
            .execute("DELETE FROM pins WHERE id = ?1", params![pin_id])?;
        Ok(())
    }

    pub fn pins(&self, session_id: i64) -> Result<Vec<(i64, i64, String, String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, chunk_id, label, quote, note FROM pins WHERE session_id = ?1 ORDER BY id",
        )?;
        let rows = stmt.query_map(params![session_id], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// Copy a session up to (and including) a message id into a new
    /// branched session on the same book.
    pub fn branch_session(&self, session_id: i64, upto_message_id: Option<i64>) -> Result<i64> {
        let (book_id, title): (i64, String) = self
            .conn
            .query_row(
                "SELECT book_id, title FROM sessions WHERE id = ?1",
                params![session_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .map_err(|_| anyhow!("no session {session_id}"))?;
        let mut stmt = self.conn.prepare(
            "SELECT role, body, citations_json, hint_level FROM messages WHERE session_id = ?1 AND (?2 IS NULL OR id <= ?2) ORDER BY id",
        )?;
        let rows = stmt.query_map(params![session_id, upto_message_id], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, Option<i64>>(3)?,
            ))
        })?;
        let mut copied: Vec<(String, String, String, Option<i64>)> = Vec::new();
        for row in rows {
            copied.push(row?);
        }
        drop(stmt);
        let branch_id = self.new_session(book_id, &format!("{title} (branch)"))?;
        for (role, body, citations, level) in &copied {
            self.add_message(branch_id, role, body, citations, *level)?;
        }
        // Carry conversation state so the branch continues seamlessly:
        // rolling summary + per-concept ladder levels always; the
        // pending checkpoint only on a full (untruncated) branch,
        // since it belongs to the last copied message.
        let summary = self.session_summary(session_id)?;
        self.set_session_summary(branch_id, &summary)?;
        self.conn.execute(
            "INSERT INTO hint_state (session_id, concept_id, level)
             SELECT ?1, concept_id, level FROM hint_state WHERE session_id = ?2",
            params![branch_id, session_id],
        )?;
        if upto_message_id.is_none() {
            self.conn.execute(
                "INSERT INTO pending_checkpoints (session_id, concept_ids_json, chunk_ids_json, question, expected)
                 SELECT ?1, concept_ids_json, chunk_ids_json, question, expected FROM pending_checkpoints WHERE session_id = ?2",
                params![branch_id, session_id],
            )?;
        }
        Ok(branch_id)
    }

    pub fn session_summary(&self, session_id: i64) -> Result<String> {
        Ok(self
            .conn
            .query_row(
                "SELECT summary FROM sessions WHERE id = ?1",
                params![session_id],
                |r| r.get(0),
            )
            .unwrap_or_default())
    }

    pub fn set_session_summary(&self, session_id: i64, summary: &str) -> Result<()> {
        self.conn.execute(
            "UPDATE sessions SET summary = ?2 WHERE id = ?1",
            params![session_id, summary],
        )?;
        Ok(())
    }

    /// (ts, ord) cursor-movement events for pace computation.
    pub fn cursor_events(&self, book_id: i64) -> Result<Vec<(String, u64)>> {
        let mut stmt = self.conn.prepare(
            "SELECT ts, payload_json FROM events WHERE book_id = ?1 AND kind = 'cursor.moved' ORDER BY id",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (ts, payload) = row?;
            if let Ok(value) = serde_json::from_str::<serde_json::Value>(&payload) {
                if let Some(ord) = value["ord"].as_u64() {
                    out.push((ts, ord));
                }
            }
        }
        Ok(out)
    }

    /// Concepts mastered (p >= 0.9) that also appear in other books.
    pub fn mastered_elsewhere(&self, exclude_book_id: i64) -> Result<Vec<(String, String, f64)>> {
        let mut stmt = self.conn.prepare(
            "SELECT c.name, b.title, bk.p_known
             FROM concepts c
             JOIN book_concepts bc ON bc.concept_id = c.id
             JOIN books b ON b.id = bc.book_id
             JOIN bkt bk ON bk.concept_id = c.id
             WHERE bc.book_id != ?1 AND bk.p_known >= 0.9
             ORDER BY bk.p_known DESC LIMIT 10",
        )?;
        let rows = stmt.query_map(params![exclude_book_id], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
    pub fn all_pins_for_book(
        &self,
        book_id: i64,
    ) -> Result<Vec<(i64, i64, String, String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT p.id, p.session_id, p.label, p.quote, p.note
             FROM pins p JOIN sessions s ON s.id = p.session_id
             WHERE s.book_id = ?1 ORDER BY p.id",
        )?;
        let rows = stmt.query_map(params![book_id], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
    pub fn concept_edges(&self) -> Result<Vec<(i64, i64)>> {
        let mut stmt = self
            .conn
            .prepare("SELECT concept_id, prereq_id FROM concept_edges")?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
    pub fn figure_chunk(&self, book_id: i64, ord: u64) -> Result<Option<ChunkRow>> {
        // Figure blocks merge into surrounding paragraph chunks during
        // chunking, so match the figure marker text in child chunks
        // whose page span covers the requested page.
        let row = self.conn.query_row(
            "SELECT id, book_id, parent_id, ord_start, ord_end, label, heading_path, kind, text, embedding, emb_scale, chapter_idx, char_start, char_end, summary
             FROM chunks WHERE book_id = ?1 AND parent_id IS NOT NULL AND ord_start <= ?2 AND ord_end >= ?2
               AND (kind = 'figure' OR text LIKE '%[figure/diagram on this page:%') ORDER BY id LIMIT 1",
            params![book_id, ord as i64],
            row_to_chunk,
        );
        Ok(row.ok())
    }

    pub fn update_chunk_text(
        &self,
        chunk_id: i64,
        text: &str,
        embedding: Option<&[f32]>,
    ) -> Result<()> {
        let (blob, scale) = match embedding {
            Some(vector) => {
                let (bytes, scale) = quantize(vector);
                (Some(bytes), Some(scale))
            }
            None => (None, None),
        };
        match embedding {
            Some(_) => {
                self.conn.execute(
                    "UPDATE chunks SET text = ?2, embedding = ?3, emb_scale = ?4 WHERE id = ?1",
                    params![chunk_id, text, blob, scale],
                )?;
            }
            None => {
                self.conn.execute(
                    "UPDATE chunks SET text = ?2 WHERE id = ?1",
                    params![chunk_id, text],
                )?;
            }
        }
        let _ = self.conn.execute(
            "UPDATE chunks_fts SET text = ?2 WHERE rowid = ?1",
            params![chunk_id, text],
        );
        Ok(())
    }
    /// (heading_path, label) of parent sections beyond a cursor,
    /// without dragging chunk text over the wire.
    pub fn section_signposts(
        &self,
        book_id: i64,
        after_ord: u64,
        limit: usize,
    ) -> Result<Vec<(String, String)>> {
        let mut stmt = self.conn.prepare(
            "SELECT heading_path, label FROM chunks
             WHERE book_id = ?1 AND parent_id IS NULL AND ord_start > ?2
             ORDER BY ord_start LIMIT ?3",
        )?;
        let rows = stmt.query_map(params![book_id, after_ord as i64, limit as i64], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
}

fn row_to_book(row: &rusqlite::Row<'_>) -> rusqlite::Result<BookRow> {
    Ok(BookRow {
        id: row.get(0)?,
        title: row.get(1)?,
        author: row.get(2)?,
        format: row.get(3)?,
        source_path: row.get(4)?,
        content_hash: row.get(5)?,
        current_ord: row.get::<_, i64>(6)? as u64,
        anchor_count: row.get(7)?,
        chunk_count: row.get(8)?,
        offset: row.get(9)?,
        domain: row.get(10)?,
    })
}

fn row_to_chunk(row: &rusqlite::Row<'_>) -> rusqlite::Result<ChunkRow> {
    let embedding: Option<Vec<u8>> = row.get(9)?;
    let scale: Option<f32> = row.get(10)?;
    Ok(ChunkRow {
        id: row.get(0)?,
        book_id: row.get(1)?,
        parent_id: row.get(2)?,
        ord_start: row.get::<_, i64>(3)? as u64,
        ord_end: row.get::<_, i64>(4)? as u64,
        label: row.get(5)?,
        heading_path: row.get(6)?,
        kind: row.get(7)?,
        text: row.get(8)?,
        embedding: embedding.zip(scale).map(|(bytes, scale)| {
            let values = bytes.iter().map(|b| *b as i8).collect();
            (values, scale)
        }),
        chapter_idx: row.get(11)?,
        char_start: row.get(12)?,
        char_end: row.get(13)?,
        summary: row.get(14)?,
    })
}

/// Majority vote for the calibration offset (ord - printed) across
/// anchors whose labels are bare numbers. Needs >= 3 agreeing anchors.
pub fn majority_offset(anchors: &[(u64, String)]) -> Option<i64> {
    let mut votes: std::collections::HashMap<i64, usize> = std::collections::HashMap::new();
    for (ord, label) in anchors {
        if let Ok(printed) = label.trim().parse::<i64>() {
            if printed > 0 {
                *votes.entry(*ord as i64 - printed).or_default() += 1;
            }
        }
    }
    let (offset, count) = votes.into_iter().max_by_key(|(_, c)| *c)?;
    (count >= 3 && offset != 0).then_some(offset)
}

/// Per-vector symmetric int8 quantization: max-abs -> 127.
pub fn quantize(vector: &[f32]) -> (Vec<u8>, f32) {
    let max_abs = vector.iter().fold(0f32, |m, v| m.max(v.abs()));
    let scale = if max_abs > 0.0 { max_abs / 127.0 } else { 1.0 };
    let bytes = vector
        .iter()
        .map(|v| ((v / scale).round().clamp(-127.0, 127.0) as i8) as u8)
        .collect();
    (bytes, scale)
}

pub fn dequantize(bytes: &[i8], scale: f32) -> Vec<f32> {
    bytes.iter().map(|b| *b as f32 * scale).collect()
}

pub fn cosine(a: &[f32], b: &[f32]) -> f32 {
    let (mut dot, mut na, mut nb) = (0f32, 0f32, 0f32);
    for (x, y) in a.iter().zip(b.iter()) {
        dot += x * y;
        na += x * x;
        nb += y * y;
    }
    if na == 0.0 || nb == 0.0 {
        0.0
    } else {
        dot / (na.sqrt() * nb.sqrt())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn review_queue_uses_attempts_and_respects_reading_position() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let store = Store::open(&dir.path().join("library.db"))?;
        let book = store.upsert_book("Book", "", "pdf", "book.pdf", "hash", true)?;
        store.replace_content(book, &[(1, "1".into()), (2, "2".into())], &[], &[])?;
        store.conn.execute(
            "UPDATE books SET imported_at = '2000-01-01' WHERE id = ?1",
            [book],
        )?;
        let readable = store.ensure_concept("Replication")?;
        let future = store.ensure_concept("Consensus")?;
        store.link_book_concept(book, readable, 1, "1")?;
        store.link_book_concept(book, future, 2, "2")?;
        assert_eq!(
            store.due_reviews(book)?,
            vec![("Replication".into(), "1".into())]
        );
        store.record_event("mastery.assess", Some(book), Some(readable), "{}")?;
        assert!(store.due_reviews(book)?.is_empty());
        store.set_cursor(book, 2)?;
        assert_eq!(
            store.due_reviews(book)?,
            vec![("Consensus".into(), "2".into())]
        );
        store.set_bkt(readable, 0.9, 3)?;
        assert!(store.forget_mastery("Replication")?);
        assert_eq!(store.get_bkt(readable)?.1, 0);
        Ok(())
    }

    #[test]
    fn delete_chat_removes_its_messages_and_search_index_for_the_owner_book() -> Result<()> {
        let store = Store::open(Path::new(":memory:"))?;
        store.conn.execute_batch(
            "INSERT INTO books (id, title, format, source_path, content_hash)
             VALUES (1, 'Book', 'epub', '/book.epub', 'hash');",
        )?;
        let removed = store.new_session(1, "Remove this")?;
        let keep = store.new_session(1, "Keep this")?;
        store.add_message(removed, "user", "Removed text", "[]", None)?;
        store.add_message(keep, "user", "Keep this text", "[]", None)?;
        assert!(!store.delete_session(2, removed)?);
        assert_eq!(store.session_messages(removed)?.len(), 1);
        assert!(store.delete_session(1, removed)?);
        assert!(store.session_messages(removed)?.is_empty());
        assert!(store.search_messages(Some(1), "Removed", 10)?.is_empty());
        assert_eq!(store.search_messages(Some(1), "Keep", 10)?.len(), 1);
        assert!(!store.delete_session(1, removed)?);
        Ok(())
    }

    #[test]
    fn chat_history_titles_use_the_first_question_for_untitled_sessions() -> Result<()> {
        let store = Store::open(Path::new(":memory:"))?;
        store.conn.execute_batch(
            "INSERT INTO books (id, title, format, source_path, content_hash)
             VALUES (1, 'Book', 'epub', '/book.epub', 'hash');",
        )?;
        let session = store.new_session(1, "")?;
        store.add_message(session, "user", "First question", "[]", None)?;
        store.add_message(session, "user", "Later question", "[]", None)?;
        let named = store.new_session(1, "Saved title")?;
        let chats = store.list_sessions(1)?;
        assert_eq!((chats[0].0, chats[0].1.as_str()), (named, "Saved title"));
        assert_eq!(
            (chats[1].0, chats[1].1.as_str()),
            (session, "First question")
        );
        Ok(())
    }

    #[test]
    fn page_previews_prefer_local_text_and_leave_empty_pages_empty() -> Result<()> {
        let store = Store::open(Path::new(":memory:"))?;
        store.conn.execute_batch(
            "INSERT INTO books (id, title, format, source_path, content_hash)
             VALUES (1, 'A Book', 'epub', '/book.epub', 'hash');
             INSERT INTO chunks (id, book_id, parent_id, ord_start, ord_end, label, kind, text)
             VALUES (1, 1, NULL, 1, 2, 'Chapter', 'parent', 'Chapter text'),
                    (2, 1, 1, 2, 2, 'Chapter · 2', 'paragraph', 'Second page text');",
        )?;
        assert_eq!(
            store.page_previews(1, &[1, 2, 3])?,
            vec![(1, "Chapter text".into()), (2, "Second page text".into())]
        );
        assert_eq!(
            store.reference_location(1, 999, "Second page text")?,
            Some((2, 2, "Chapter · 2".into()))
        );
        assert_eq!(store.reference_location(1, 2, "Different quote")?, None);
        Ok(())
    }

    #[test]
    fn majority_offset_votes() {
        let anchors = vec![
            (114u64, "102".to_string()),
            (115, "103".into()),
            (116, "104".into()),
            (200, "200".into()),
        ];
        assert_eq!(majority_offset(&anchors), Some(12));
        assert_eq!(majority_offset(&anchors[..2]), None);
    }

    #[test]
    fn quantize_roundtrip_keeps_direction() {
        let v = vec![0.1f32, -0.5, 0.9, 0.0];
        let (bytes, scale) = quantize(&v);
        let signed: Vec<i8> = bytes.iter().map(|b| *b as i8).collect();
        let back = dequantize(&signed, scale);
        assert!(cosine(&v, &back) > 0.999);
    }
}
