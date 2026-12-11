<div align="center">
  <a href="../../../.github/README.md">
    <img src="../../../.github/assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="book-tutor"></a>

[![Book Tutor](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=BOOK%20TUTOR)](#book-tutor)

**apos-book** is a local, page-aware Socratic tutor for indexed books. Ingest a PDF, EPUB, DjVu or Markdown book once, set the page you are on, and ask questions: answers are scaffolded hints grounded in only the pages you have already read, every claim cited to a verbatim quote, and nothing past your cursor ever reaches the model. Everything runs on-device — extraction, embeddings, reranking, groundedness checks, generation, memory — with the GPU tutor loaded on demand and returned to 0 MB VRAM when idle. The Quickshell frontend talks to the daemon over a Unix socket; the CLI below drives the same library directly.

1. **Ingest** hashes the file with BLAKE3 (duplicates short-circuit; `--force` reindexes), extracts anchored blocks with printed-folio labels, chapter index and byte offsets, and chunks them into section parents plus children of at most 380 words. EPUB spine items are not pages, so they are assembled into ~850-word synthetic pages split at part/chapter markers (labels like `PART I · III · 2`) with parents and children flushed at page boundaries, and the EPUB `dc:creator` becomes the book author when ingest supplies none. TOC and index pages become tables, never fake headings. Figure pages are detected from the PDF object census, rendered to JPEGs under `state/apos-book/pages/`, and enter the stream as figure captions; `apos-book transcribe-figure` later transcribes a rendered diagram with the vision model and folds the text back into its chunk. A concept graph is built from the heading tree (reading order plus structure prerequisites), the printed→PDF page offset auto-calibrates by folio vote, and the book's domain (engineering or literature) is detected for tutor policy. [Extraction](extract) · [Chunking](store/chunks.rs) · [Ingest pipeline](service/ingest.rs)
2. **Retrieve** fuses BM25 (SQLite FTS5) with an int8 vector scan via reciprocal rank fusion, reranks 16 candidates on heading+snippet pairs windowed around the query terms, and diversifies to at most two chunks per section. The **spoiler partition** then splits hits at your cursor deterministically in Rust: readable chunks enter the prompt in full, later material crosses only as chapter/section signposts. Retrieved children expand to their section parents inside the readable window. [Retrieval](retrieve/mod.rs)
3. **Teach** runs a deterministic hint ladder — signpost, recall question, concept pointer, partial step, worked sub-step, full answer — owned by code, never by the model. Level 5 exists only behind an explicit `--override`. Prompts are assembled under a hard 6,144-token allocator (passages 4,000, rolling session 700, memory slice 250), and generation is grammar-constrained JSON on either the managed `llama-server` subprocess or the embedded mistral.rs runtime, with thinking mode disabled so the answer lands in content. Streaming asks emit phase and token events; tokens are marked unverified until checks pass. [Tutor](tutor) · [Prompt ladder](tutor/prompt.rs)
4. **Verify** before anything reaches you: every citation must exist in the readable window, quote verbatim, and match its stored page label; each step must then pass the CPU groundedness guard against a quote-windowed source, batched into one ONNX run. Unverified steps are dropped and logged, low-confidence retrieval abstains to verbatim excerpts, and low free VRAM routes to the extractive fallback that quotes the book itself. [Verification](tutor/verify.rs)
5. **Remember** in an event-sourced SQLite ledger: per-concept Bayesian Knowledge Tracing (init/learn/guess/slip) updated by guard-graded checkpoint answers and, opt-in by default, by the 0.8B post-turn classifier whose proposals are scoped, validated against the concept registry, and capped per turn. Hints-needed counts, last levels, and misconception notes accumulate per concept; reading pace and cross-book mastery render into `MASTER_MEMORY.md` on every turn, with a JSON snapshot over RPC. [Memory](memory.rs) · [Service](service)

```mermaid
flowchart LR
    B["Book file (PDF, EPUB, DjVu, Markdown)"] --> X["Extraction and<br/>structure-aware chunking"]
    X --> I["Hybrid index<br/>FTS5 + int8 vectors + concepts"]
    Q["Question +<br/>reading cursor"] --> R["Hybrid retrieval<br/>RRF + Ettin rerank"]
    I --> R
    R --> S["Spoiler partition<br/>readable vs signposts"]
    S --> L["Hint ladder and<br/>6,144-token prompt"]
    L --> G["Grammar-constrained<br/>generation"]
    G --> V["Citation + guard<br/>verification"]
    V -->|Verified steps| A["Answer with cited labels ([p. X] on PDFs)"]
    V -->|Unverified| E["Extractive fallback<br/>(the book's own words)"]
    A --> M["Event ledger, BKT mastery,<br/>MASTER_MEMORY.md"]
    E --> M
    M --> L
```

<br />

<a id="models"></a>

[![Models](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=MODELS)](#models)

Every weight lives in one unified store (`~/.local/share/apos/book-tutor/models`), downloaded on first use with the Wallpaper Stash verified-download contract: flocked install lock, size + SHA-256 manifest, resumable HTTPS-only `curl`, atomic rename. Nothing downloads at build time.

| Stage | Model | Runs | Role |
| --- | --- | --- | --- |
| embed | [EmbeddingGemma-300M](https://huggingface.co/onnx-community/embeddinggemma-300m-ONNX) ONNX int8, 512-dim Matryoshka | CPU | chunk and query embeddings |
| rerank | [Ettin-reranker-68m](https://huggingface.co/cross-encoder/ettin-reranker-68m-v1) ONNX quint8-AVX2 + in-Rust classification head | CPU | top-16 → top-5 rescoring, ~17 pairs/s |
| guard | [hallucination-guard-base](https://huggingface.co/Horizon-Labs/hallucination-guard-base) ONNX quantized | CPU | per-step entailment against the cited chunk |
| tutor | [Qwen3.5-4B](https://huggingface.co/unsloth/Qwen3.5-4B-GGUF) Q4_K_M GGUF (+ mmproj for figures) | GPU on demand | grammar-constrained hints, ~70 tok/s on an RTX 3060 |
| router | [Qwen3.5-0.8B](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF) Q4_K_M GGUF | CPU | post-turn mastery proposals |

Runtimes select with `APOS_BOOK_RUNTIME` (or `apos.bookTutor.runtime` in Nix): `llama-server` (default; managed subprocess, sleep = kill the child, dead children restart), `mistralrs` (embedded in-process, unload drops the model; the Nix CUDA package builds it pinned to git master because crates.io releases panic on the Qwen3.5 GGUF architecture), or `extractive` (verbatim excerpts only, zero downloads). All three share one trait, so generation backends swap without touching the pipeline.

Measured on the development machine (RTX 3060 Laptop, i7-12700H, release build): ingest of a 289-page technical book with real embeddings in ~130s; warm search ~1.2s; streaming ask ~9–15s total dominated by generation length; Recall@10 1.00 on chunk-derived queries via `apos-book bench`. CPU sessions and the GPU tutor unload after idle timeouts (300s default) from a background watchdog, returning VRAM to the OS.

<br />

<a id="chats-and-memory"></a>

[![Chats and memory](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=CHATS%20AND%20MEMORY)](#chats-and-memory)

Chats are per-book sessions with independent hint ladders, pending checkpoints, and rolling summaries. The ledger supports full-text search across all chats, message edits, pinned citations, and session branching (branches carry summary, ladder state, and the pending checkpoint). BKT mastery and preferences are the shared global profile: BKT is deterministic (no LLM judgment in the learner model itself), explicit preferences always outrank extracted ones, and `MASTER_MEMORY.md` is a generated, inspectable view of the event log — never the source of truth, the SQLite database is.

```sh
apos-book models download all            # optional pre-download (~4.6 GB)
apos-book ingest ~/Documents/Library/book.pdf
apos-book cursor 1 102                   # printed page you are on
apos-book ask 1 "what is a pointer?"     # scaffolded, cited, spoiler-safe
apos-book ask 1 "show me the code" --override
apos-book bench 1 --samples 64           # throughput + Recall@k
apos-book search-chats pointer           # across all sessions
apos-book export-notes 1 --out notes.md
apos-book rpc daemon.status '{}'         # or talk to the daemon directly
```

The daemon (`apos-book serve`, a systemd user service) listens on `$XDG_RUNTIME_DIR/apostrophe-tutor.sock` (0600) with the legacy `apos-book.sock` alias, speaks newline-delimited JSON-RPC (`chat.ask` with `"stream": true` emits progress and token events first), and loads models lazily. The CLI reloads CPU sessions per invocation, so interactive use belongs on the daemon.

Open Library with **Super+L**, select a book, and choose **Converse** to open it in the Tutor drawer (**Super+N**). The daemon watches `~/Documents/Library` recursively and indexes supported books on the CPU in the background. Preloaded books enter the Tutor’s tab bar when opened for conversation. The saved embeddings are reused, and moving a book with the same contents preserves its chats. Set `APOS_BOOK_LIBRARY_DIR` to watch a different directory.

```sh
cargo test --features book-tutor
APOS_BOOK_TEST_PDF=~/book.pdf cargo test --features book-tutor -- --ignored real_book
```

State lives in `~/.local/state/apos-book/` (`library.db` in WAL mode, `MASTER_MEMORY.md`, rendered figure pages). Nix wiring is in the [book-tutor module](../../../modules/features/applications/book-tutor/default.nix): `apos.bookTutor.enable`, `runtime`, `llamaCuda`, `postTurnLlm`, and `idleUnloadSecs` generate `/etc/apostrophe-tutor.json` plus the user service. Environment overrides include `APOS_BOOK_RUNTIME`, `APOS_BOOK_EMBEDDER=hash`, `APOS_BOOK_RERANKER=overlap`, `APOS_BOOK_GUARD=off` (the no-download test configuration), `APOS_BOOK_IDLE_UNLOAD_SECS`, and `RUST_LOG` for tracing. Known limits: scanned pages without a text layer are reported rather than OCR'd in bulk (single pages can be transcribed with `transcribe-figure`), the mistral.rs CUDA build is parked because its quantizer git-clones CUTLASS at build time (impossible in the offline Nix sandbox — llama-server CUDA is the packaged GPU path), and token counting in the allocator is a deterministic chars/4 estimate.
