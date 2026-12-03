# Wallpaper Stash

Save images from any site directly into `~/Downloads/Input`. On Apostrophe, the NixOS service starts at boot and creates `~/Pictures/Stash` with Anime, Paintings, Nature, Photography, Abstract, Other, and Review. It creates franchise, character, style, and suitability folders as needed.

At boot the service starts the lightweight watcher. Downloads stay in the inbox until external power is connected. Linux power-supply events pause and resume the watcher’s processing. Unplugging stops active model workers and downloads. In-progress file moves can finish safely. Model prefetch, text search, and wallpaper rotation also require external power. Local index commands such as `find` and `similar` work on battery.

The service waits for the download to settle, reads its display dimensions, and computes a SHA-256 digest. It classifies a temporary preview and moves the original file out of the inbox. It recreates the inbox and resumes watching if the directory is removed. On a name collision it adds a six-character hash suffix and, if necessary, a counter. The SQLite move journal can recover imports interrupted between publication and indexing.

During a desktop session, Doty shows the new filename, thumbnail, and saved folder. **Open folder** opens the stash location. **Copy to Doty** is available for safe desktop wallpapers and copies the original bytes into `modules/backgrounds`, where the wallpaper picker looks for repository backgrounds. A copy keeps the original in the stash and preserves any existing files with the same name. Import, copy, and folder-opening failures offer **Retry**.

## Models and routing

- **SigLIP 2 Base 224** supplies zero-shot category, scene, lighting, mood, and composition scores. The INT8 vision and text exports share a 768-dimensional embedding space. The service caches prompt embeddings so ordinary imports only need the vision encoder. [Google model card](https://huggingface.co/google/siglip2-base-patch16-224), [ONNX exports](https://huggingface.co/onnx-community/siglip2-base-patch16-224-ONNX)
- **PixAI Tagger v1.0** supplies anime characters, franchises, scene tags, and content ratings. It runs on CUDA on AC power with a CPU fallback. [PixAI model card](https://huggingface.co/pixai-labs/pixai-tagger-v1.0), [ONNX conversion](https://huggingface.co/nocturna/pixai-tagger-v1.0-onnx)
- **Marqo NSFW 384** supplies non-anime content ratings on the CPU. It is enabled by default and can be disabled in Nix. [Marqo model card](https://huggingface.co/Marqo/nsfw-image-detection-384), [INT8 ONNX conversion](https://huggingface.co/kasimtmc/nsfw-image-detection-384-onnx)

Rust builds names from the strongest scene signals and uses the download name when scene evidence is weak. For example, PixAI character and moon tags can produce `miku_moonlight.png`. A separate captioner would add open-ended descriptions. Florence-2 Base is the smallest caption-specific candidate considered here. [Florence-2 Base model card](https://huggingface.co/microsoft/Florence-2-base)

A desktop candidate needs at least 1280 × 720. Ratios at or above 1.5 qualify by geometry, and ratios from 1.25 to 1.5 also need evidence of a wide composition. A prominent subject can qualify a square or portrait image for Avatars. Sensitive images go under NSFW, with avatars under NSFW/Avatars. Uncertain images and formats whose frames cannot all be assessed go to Review. Stash rotation uses eligible JPEG, PNG, and WebP records from the index. The Quickshell switcher lists files in `modules/backgrounds`, including images published there through **Copy to Doty**.

Model assets download on first use and resume after an interruption. The pinned assets total about 1.4 GB. Each stage runs in a short-lived subprocess, so inference memory is released after each batch. The Nix package provides native ONNX Runtime and a pinned, patched CUDA provider. [ONNX Runtime CUDA requirements](https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html)

## Commands

```sh
wallpaper-stash models                     # Pre-download weights, optional
wallpaper-stash list
wallpaper-stash show 42
wallpaper-stash find "hatsune miku" moonlit
wallpaper-stash search "a foggy forest at dawn"
wallpaper-stash similar 42
wallpaper-stash undo 42
wallpaper-stash reclassify 42
wallpaper-stash pick Nature
wallpaper-stash rotate Nature
wallpaper-stash copy 42
wallpaper-stash retry
journalctl -u wallpaper-stash -f
```

Undo restores the original path and exempts that unchanged file from ingestion. Reclassify queues either an indexed image or an undone image again. Both preserve conflicting files at the original path.

The SQLite index is under `~/.local/state/doty/wallpaper-stash/index.sqlite3` by default. It stores scores, tags, display dimensions, original and destination paths, and binary float32 embeddings. Model data lives under `~/.local/share/doty/wallpaper-stash/models`.

Automatic rotation is opt-in. Set `doty.wallpaperStash.rotationInterval = "30min";` and optionally `doty.wallpaperStash.rotationCategory = "Nature";` to enable it during a graphical session.
