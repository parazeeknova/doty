# apos-book — local book tutor backend

Page-aware Socratic chat over locally indexed books. Everything runs
on-device: extraction, embeddings, reranking, groundedness checks and
generation. GPU/CPU sessions are created lazily and dropped when idle
(the daemon is the intended long-running surface; the CLI reloads
models per invocation, ~20s cold).

## Layout

```
src/book_tutor/
  config.rs        XDG paths (models/state/socket), APOS_BOOK_HOME override
  models/          unified weight store: manifest + verified downloads
  extract/         PDF (pdfium, lopdf fallback), EPUB, DjVu text layers
  store/           SQLite: books/anchors/chunks/concepts/sessions/events
                   chunks.rs = structure-aware hierarchical chunking
  ml/              ONNX wrappers: embed, rerank, guard (+ ort session mgmt)
  retrieve/        hybrid search (FTS5 + vectors, RRF, rerank) + spoiler partition
  tutor/           runtimes (llama-server, mistral.rs, extractive),
                   prompt/ladder, citation verification, router, BKT
  service/         App pipelines: ingest.rs (ingest + concepts), ask.rs
                   (ask + checkpoint grading), mod.rs (wiring, loaders)
  daemon.rs        Unix-socket JSON-RPC server + one-shot client
  memory.rs        MASTER_MEMORY.md rendering
src/bin/books/main.rs   apos-book CLI
tests/book_flow.rs      end-to-end tests (synthetic PDF/EPUB/DjVu, no downloads)
```

## Pipeline

1. **Ingest**: extract blocks anchored to reading position (PDF page,
   EPUB spine item, DjVu page) with printed-folio labels where the
   text layer carries them; TOC/index pages become tables, never
   headings. Chunk into sections (parents) + ≤380-word children.
   Embed children (heading path + text). Build the concept graph from
   headings (reading-order + structure prereq edges). Auto-calibrate
   printed→PDF offset by folio vote.
2. **Retrieve**: BM25 (FTS5) + int8 vector scan, RRF fusion, BGE
   rerank to top-5 — always scoped to the active book.
3. **Spoiler wall**: chunks past the cursor never enter the prompt;
   only later chapter/section titles + labels cross as signposts.
   Cursor resolves by printed folio, PDF ordinal, or calibration.
4. **Teach**: deterministic hint ladder (0 signpost … 5 full answer;
   5 only via explicit override). The model phrases; code decides
   the level. Checkpoint questions arm grading: the learner's next
   statement is guard-scored against the cited chunks and updates
   Bayesian Knowledge Tracing per concept before the next turn.
5. **Verify**: every step's citations must exist in the readable
   window, quote verbatim, match stored labels, and pass the
   groundedness guard. Unverified steps are dropped and logged;
   if none survive, the answer degrades to verbatim book excerpts.

## Models (one unified store)

`$XDG_DATA_HOME/apos/book-tutor/models`, downloaded on first use with
the wallpaper-stash verified-download contract (flock, size+SHA-256,
resumable curl, atomic rename), pinned by revision in
`models/mod.rs`:

| stage | model | runs |
|---|---|---|
| embed | EmbeddingGemma-300M ONNX int8 (512-dim MRL) | CPU |
| rerank | BGE-reranker-v2-m3 ONNX int8 | CPU |
| guard | hallucination-guard-base ONNX quantized | CPU |
| tutor | Qwen3.5-4B Q4_K_M GGUF | GPU on demand |
| router | Qwen3.5-0.8B Q4_K_M GGUF | reserved (rules router is default) |

Runtimes (`APOS_BOOK_RUNTIME`): `llama-server` (default; managed
subprocess, sleep = kill), `mistralrs` (embedded, feature
`book-tutor-mistralrs`, pinned git master — crates.io 0.8.1 panics on
the Qwen3.5 GGUF arch; calls are panic-wrapped), `extractive`
(verbatim excerpts only, zero downloads).

## Commands

```
apos-book models [status|download <stage|all>]
apos-book ingest <path> [--title T] [--author A]
apos-book books [--json] | book <id>
apos-book calibrate <id> <printed> <ord>
apos-book cursor <id> <label|--ord N>
apos-book search <id> <query…> [--top N] [--json]
apos-book ask <id> [flags] <question…> [--session N] [--level 0-5]
              [--override] [--runtime R] [--json]
apos-book sessions <id> | memory <id>
apos-book pref list|set <k> <v>
apos-book assess <concept…> --correct|--wrong [--book N]
apos-book concepts <id> | extract-concepts <id>
apos-book gpu | serve | rpc <method> '<json>'
```

Env: `APOS_BOOK_HOME` (test root), `APOS_BOOK_EMBEDDER=hash`,
`APOS_BOOK_RERANKER=overlap`, `APOS_BOOK_GUARD=off`,
`APOS_BOOK_RUNTIME`, `APOS_BOOK_IDLE_UNLOAD_SECS` (300),
`APOS_BOOK_CPU_IDLE_SECS` (600), `APOS_BOOK_GUARD_THRESHOLD` (0.55),
`APOS_BOOK_LLAMA_SERVER`, `APOS_BOOK_PDFIUM_LIB`, `APOS_BOOK_ORT` —
the hash/overlap/extractive combination runs the whole pipeline with
zero downloads (used by the integration tests).

## Storage

SQLite (WAL) at `$XDG_STATE_HOME/apos-book/library.db`: books,
anchors, chunks + FTS5, concepts/prereqs, sessions/messages, the
append-only `events` log behind `MASTER_MEMORY.md`, per-concept BKT,
preferences (explicit beats extracted), hint-ladder state, pending
checkpoints. Socket: `$XDG_RUNTIME_DIR/apos-book.sock` (0600).

## Testing

```
cargo test --features book-tutor            # unit + integration, no downloads
APOS_BOOK_TEST_PDF=~/path/to/book.pdf cargo test --features book-tutor -- --ignored real_book
```

Verified against K&R *The C Programming Language* 2e (289 pp):
pdfium extraction, TOC suppression (339→210 spurious concepts
removed), real-model ask with guard-verified steps dropped/kept per
step, both llama-server and mistral.rs runtimes generating
schema-valid hints on CPU (GPU paths packaged, same code).

Known limits: scanned PDFs/DjVu without a text layer are reported,
not OCR'd; TOC detection is heuristic; the docling.rs extractor spike
is still pending (the `extract` trait is the seam); mistral.rs GPU
builds are not yet packaged (llama-server CUDA is).
