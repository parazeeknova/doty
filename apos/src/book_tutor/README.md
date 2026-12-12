<div align="center">
  <a href="../../../.github/README.md">
    <img src="../../../.github/assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="book-tutor"></a>

[![Book Tutor](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=BOOK%20TUTOR)](#book-tutor)

**apos-book** is a local, page-aware tutor for PDF, EPUB, DjVu and Markdown. Quickshell connects over a Unix socket. SQLite stores the library, FTS indexes, quantized vectors, chats and learning events.

1. **Ingest** preserves page or EPUB anchors. Native PDF text takes priority. Low-text pages with visible content get local CPU OCR, and their citations carry an OCR label. The ingest report flags missing text and figures requiring review. Figure interpretations are stored separately from source passages.
2. **Retrieve** combines FTS5, EmbeddingGemma and Ettin. It ranks readable passages separately from future ones. Future passages contribute only location metadata, and the literature policy suppresses future headings.
3. **Teach** starts with a guided question and a page reference. Higher levels use book evidence for longer hints. Use `apos-book ask <id> --override <question>` to request a full worked answer.
4. **Verify** checks citations against readable passages and scores generated claims against their quotes. The daemon sends progress events and returns the reviewed answer once it is ready. If retrieval or verification fails, the tutor can say it found insufficient evidence. Explicit extractive mode returns book excerpts.
5. **Remember** uses local chats, relevant earlier explanations, preferences and concept mastery to assemble context. SQLite remains authoritative and generates `MASTER_MEMORY.md`. Use `apos-book review <id>` to see concepts due for review from the pages you have read. Use `apos-book assess` to record a correction and `apos-book forget-mastery <id> <concept>` to clear that concept’s mastery across books. The book ID selects the book used to regenerate the memory file.

Reindex an older book with `apos-book ingest <path> --force` to enable the new embedding prefixes, token-aware chunking, and figure cache paths. The indexer preserves the reading cursor when its anchor still exists. A scan can contain OCR errors. Check the source image for exact wording.

<br />

<a id="models"></a>

[![Models](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=MODELS)](#models)

Every weight lives in one unified store (`~/.local/share/apos/book-tutor/models`), downloaded on first use with the Wallpaper Stash verified-download contract: flocked install lock, size + SHA-256 manifest, resumable HTTPS-only `curl`, atomic rename. Set `apos.bookTutor.provisionModels = true` to provision the same pinned files through Nix. Set `apos.bookTutor.offline = true` to operate with verified local weights and refuse downloads.

| Stage | Model | Runs | Role |
| --- | --- | --- | --- |
| embed | [EmbeddingGemma-300M](https://huggingface.co/onnx-community/embeddinggemma-300m-ONNX) ONNX int8, 512-dim Matryoshka | CPU | chunk and query embeddings |
| rerank | [Ettin-reranker-68m](https://huggingface.co/cross-encoder/ettin-reranker-68m-v1) ONNX quint8-AVX2 + in-Rust classification head | CPU | top-16 → top-5 rescoring, ~17 pairs/s |
| guard | [hallucination-guard-base](https://huggingface.co/Horizon-Labs/hallucination-guard-base) ONNX quantized | CPU | per-step entailment against the cited chunk |
| tutor | [Qwen3.5-4B](https://huggingface.co/unsloth/Qwen3.5-4B-GGUF) Q4_K_M GGUF (+ mmproj for figures) | GPU on demand | grammar-constrained hints, ~70 tok/s on an RTX 3060 |
| router | [Qwen3.5-0.8B](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF) Q4_K_M GGUF | CPU | post-turn memory suggestions for inspection |

Runtimes select with `APOS_BOOK_RUNTIME` (or `apos.bookTutor.runtime` in Nix): `llama-server` (default; managed subprocess, sleep = kill the child, dead children restart), `mistralrs` (embedded in-process, unload drops the model; the Nix CUDA package builds it pinned to git master because crates.io releases panic on the Qwen3.5 GGUF architecture), or `extractive` (verbatim excerpts only, zero downloads). All three share one trait, so generation backends swap without touching the pipeline.

The NixOS daemon has a 120-second tutor idle timeout. CPU sessions default to 240 seconds. The llama-server path checks the formatted prompt with the model tokenizer and reserves space in an 8,192-token context.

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

The daemon (`apos-book serve`, a systemd user service) listens on `$XDG_RUNTIME_DIR/apostrophe-tutor.sock` (0600) with the legacy `apos-book.sock` alias. It uses newline-delimited JSON-RPC and loads models lazily. The CLI reloads CPU sessions per invocation, so interactive use belongs on the daemon.

Open Library with **Super+L**, select a book, and choose **Converse** to open it in the Tutor drawer (**Super+N**). The daemon watches `~/Documents/Library` recursively and indexes supported books on the CPU in the background. Preloaded books enter the Tutor’s tab bar when opened for conversation. The saved embeddings are reused, and moving a book with the same contents preserves its chats. Set `APOS_BOOK_LIBRARY_DIR` to watch a different directory.

```sh
cargo test --features book-tutor
APOS_BOOK_TEST_PDF=~/book.pdf cargo test --features book-tutor -- --ignored real_book
```

The library watcher keeps one indexed copy of a byte-identical book on the shelf. It keeps the existing indexed source when possible and moves extra files into the library's hidden `.apos-duplicates` recovery folder. Editions with different bytes are kept separately. If the last shelf copy disappears for at least 60 seconds, the watcher removes its tutor index, embeddings, chats, and book-specific memory. A rename within the library preserves them. Files imported from outside the watched library are excluded from this cleanup.

Shelf categories follow top-level folders. Loose books use local metadata and a sample of indexed passages. Books with ambiguous topics stay under **Unsorted**. Changing a category in the shelf moves the file into the selected folder.

State lives in `~/.local/state/apos-book/` (`library.db` in WAL mode, `MASTER_MEMORY.md`, rendered figure pages). Nix wiring is in the [book-tutor module](../../../modules/features/applications/book-tutor/default.nix): `apos.bookTutor.enable`, `runtime`, `llamaCuda`, `postTurnLlm`, and `idleUnloadSecs` generate `/etc/apostrophe-tutor.json` plus the user service. Set `apos.bookTutor.tutorGguf` to select a compatible local GGUF with llama-server. The packaged GPU path uses llama.cpp. Use `apos-book pref set teaching_style examples` or `apos-book pref set teaching_style "failure scenarios"` to steer recall prompts across sessions. Checkpoint assessments and explicit feedback update mastery. The CPU model records suggestions separately. PDF OCR uses Tesseract and defaults to English. Set `APOS_BOOK_OCR_LANG` to choose another installed language. Complex table layouts and diagram interpretations may still require review.
