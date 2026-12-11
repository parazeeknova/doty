# apos-book — local book tutor backend

Page-aware Socratic chat over locally indexed books. Everything runs
on-device: extraction, embeddings, reranking, groundedness checks and
generation. The daemon (`apos-book serve`, systemd user service) is
the long-running surface: CPU ONNX sessions and the GPU tutor load
lazily and unload when idle (VRAM back to 0). The CLI reloads models
per invocation (~20s cold) — use the daemon for interactive work.

## Layout

```
src/book_tutor/
  config.rs        XDG paths (models/state/sockets), dual-socket names
  models/          unified weight store: manifest + verified downloads
  extract/         PDF (pdfium + lopdf fallback, figure rendering),
                   EPUB, DjVu text layers, Markdown
  store/           SQLite: books/anchors/chunks/concepts/sessions/
                   messages/pins/events/jobs (+ chunks.rs chunking)
  ml/              ONNX wrappers: embed, rerank, guard (+ ort sessions)
  retrieve/        hybrid search (FTS5 + vectors, RRF, rerank,
                   diversification) + spoiler partition
  tutor/           runtimes (llama-server, mistral.rs, extractive),
                   prompt/ladder/allocator, verification, router, BKT
  service/         App: mod.rs (wiring, GPU slot, loaders),
                   ingest.rs (ingest pipelines, concept extraction),
                   ask.rs (ask + checkpoint grading + post-turn),
                   bench.rs (throughput + recall self-benchmark)
  daemon.rs        tokio Unix-socket JSON-RPC (+alias socket, watchdog)
  memory.rs        MASTER_MEMORY.md + study-notes rendering
src/bin/books/main.rs   apos-book CLI
tests/book_flow.rs      end-to-end tests (synthetic PDF/EPUB/MD/DjVu)
```

## Pipeline

1. **Ingest** (job-ledgered, BLAKE3-deduped, `--force` reindexes):
   extract blocks anchored to reading position with printed-folio
   labels, chapter index and byte offsets; TOC/index pages become
   tables, never headings; figure pages render to JPEGs under
   `state/apos-book/pages/` and enter the stream as FigureCaption
   blocks. Chunk into sections + ≤380-word children embedded in
   batches with per-batch job checkpoints. Concept graph from the
   heading tree (reading-order + structure prereqs), folio-vote
   cursor calibration, domain detection (engineering/literature).
2. **Retrieve**: BM25 (FTS5) + int8 vector scan (cached dequantized
   vectors), RRF fusion, BGE rerank of 16 candidates on
   heading+snippet pairs, parent diversification (≤2/section),
   then the deterministic spoiler partition at the cursor:
   beyond-cursor content never loads into the prompt; only later
   titles/labels cross as signposts. Retrieved children expand to
   their section parents inside the readable window.
3. **Teach**: deterministic hint ladder (0 signpost … 5 full answer;
   5 only via explicit override) owned by code, not the model.
   Domain policy steers engineering scaffolding vs literature
   chronology. Deterministic 6,144-token allocator: passages
   admitted whole in rank order under a 4,000-token budget,
   rolling session summary + recent turns under 700.
4. **Verify**: every citation must exist in the readable window,
   quote verbatim, match its stored label, and pass the
   groundedness guard. Unverified steps are dropped and logged;
   if none survive (or retrieval confidence < 0.35, or free VRAM
   < 1200 MB), the answer degrades to verbatim book excerpts.
5. **Remember**: post-turn, checkpoint answers are guard-graded
   against cited chunks into BKT; hint outcomes record
   hints-needed/last-level/misconceptions. Optionally
   (`APOS_BOOK_POST_TURN_LLM=1` / Nix `postTurnLlm`) the 0.8B
   router proposes further transitions over the transcript —
   scoped to concepts the transcript touches, validated against
   the registry, deduped per turn, applied asynchronously by the
   daemon after the answer is sent.

## Models (one unified store)

`$XDG_DATA_HOME/apos/book-tutor/models`, downloaded on first use
with the wallpaper-stash verified-download contract (flock,
size+SHA-256, resumable curl, atomic rename), pinned by revision
in `models/mod.rs`:

| stage | model | runs |
|---|---|---|
| embed | EmbeddingGemma-300M ONNX int8 (512-dim MRL, ≤448 tok) | CPU |
| rerank | Ettin-68m ONNX quint8-AVX2 + Rust head (≤224 tok, snippet pairs) | CPU |
| guard | hallucination-guard-base ONNX quantized | CPU |
| tutor | Qwen3.5-4B Q4_K_M GGUF | GPU on demand |
| router | Qwen3.5-0.8B Q4_K_M GGUF | post-turn classifier |

Runtimes (`APOS_BOOK_RUNTIME`): `llama-server` (default; managed
subprocess, sleep = kill child, dead-child auto-restart),
`mistralrs` (embedded, feature `book-tutor-mistralrs`, pinned git
master — crates.io 0.8.1 panics on the Qwen3.5 GGUF arch; calls
panic-wrapped, paged attention on, unload drops the model),
`extractive` (verbatim excerpts only, zero downloads).

## Daemon

tokio server on `$XDG_RUNTIME_DIR/apostrophe-tutor.sock` (0600)
plus legacy alias `apos-book.sock`. Blocking model work runs on
`spawn_blocking` (panics become error responses). A 10s watchdog
unloads the GPU tutor at the idle timeout even with no traffic.
GPU slot lock + Cold/Warming/Active/Ingesting state serialize
ask generation, warm, and concept extraction; `daemon.status`
reports state/VRAM/uptime, `daemon.warm` pre-loads on widget
focus. Long ops (`chat.ask`, `book.ingest`) accept `"stream": true`
and emit phase progress events before the single verified result.

RPC methods: `ping`, `books.list`, `book.info`, `book.ingest`,
`book.calibrate`, `cursor.set/get`, `chat.ask`, `search`,
`chats.search`, `messages.edit/pin/unpin/pins`, `sessions.list/
new/messages/branch`, `memory.inspect` (markdown + JSON snapshot),
`notes.export`, `pref.set/list`, `mastery.assess`,
`concepts.list/extract`, `models.status/download`,
`gpu.status`, `daemon.status/warm`.

## Commands

```
apos-book models [status|download <stage|all>]
apos-book ingest <path> [--title T] [--author A] [--force]
apos-book books [--json] | book <id>
apos-book calibrate <id> <printed> <ord>
apos-book cursor <id> <label|--ord N>
apos-book search <id> <query…> [--top N] [--json]
apos-book ask <id> [flags] <question…> [--session N] [--level 0-5]
              [--override] [--runtime R] [--json]
apos-book bench <id> [--samples N] [--json]
apos-book sessions <id> | memory <id> | export-notes <id> [--out F]
apos-book search-chats <query…> [--book N] [--json]
apos-book pin <session> <chunk> [--note T] | pins <session> | unpin <id>
apos-book edit-message <id> <body…> | branch <session> [--upto N]
apos-book pref list|set <k> <v>
apos-book assess <concept…> --correct|--wrong [--book N]
apos-book concepts <id> | extract-concepts <id>
apos-book gpu | serve | rpc <method> '<json>'
```

Env: `APOS_BOOK_HOME` (test root), `APOS_BOOK_EMBEDDER=hash`,
`APOS_BOOK_RERANKER=overlap`, `APOS_BOOK_GUARD=off`,
`APOS_BOOK_RUNTIME`, `APOS_BOOK_POST_TURN_LLM=1`,
`APOS_BOOK_IDLE_UNLOAD_SECS` (300), `APOS_BOOK_CPU_IDLE_SECS` (600),
`APOS_BOOK_GUARD_THRESHOLD` (0.55), `APOS_BOOK_CONFIG`,
`APOS_BOOK_LLAMA_SERVER`, `APOS_BOOK_PDFIUM_LIB`, `APOS_BOOK_ORT`,
`RUST_LOG` (tracing filter, default info). The
hash/overlap/extractive combination runs the whole pipeline with
zero downloads (used by the integration tests).

## Storage

SQLite (WAL, busy_timeout) at `$XDG_STATE_HOME/apos-book/library.db`:
books (domain, calibration offset), anchors, chunks (chapter_idx,
char offsets) + FTS5, concepts/prereqs, sessions/messages (+FTS,
summary), pins, append-only events, ingest_jobs, BKT (with
hints_needed/last_level/misconception), preferences (explicit beats
extracted), hint-ladder state, pending checkpoints.
`MASTER_MEMORY.md` regenerates on every turn.

## Testing

```
cargo test --features book-tutor                  # unit + integration, no downloads
APOS_BOOK_TEST_PDF=~/path/to/book.pdf cargo test --features book-tutor -- --ignored real_book
apos-book bench <id> --samples 64                # throughput + Recall@5/@10
```

Measured on K&R (289 pp, RTX 3060 Laptop, release): ingest with
real embeddings ~130s; embed 4.1 texts/s; rerank 22 pairs/s raw
ONNX (Ettin-68m quint8, ~3x BGE-v2-m3 at equal sequence length);
guard batched+windowed ~2 pairs/s; warm search ~1.1s; live ask
~10s total (retrieval ~2s, generation ~70 tok/s on GPU,
verification ~2s); Recall@10 1.00 on chunk-derived queries. Both LLM runtimes live-verified on CPU
(same code paths on GPU via the CUDA llama-server build).
Post-turn router live-verified (applied transitions on a real
transcript); checkpoint grading live-verified.

Known limits: scanned PDFs/DjVu without a text layer are reported,
not OCR'd; figure pages render as images with captions but are not
VLM-transcribed (Granite-Docling spike still pending — the
`extract` trait is the seam); TOC detection is heuristic;
mistral.rs GPU builds are not yet packaged (`llama-server` CUDA is).
