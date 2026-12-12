<div align="center">
  <a href="../../../../.github/README.md">
    <img src="../../../../.github/assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="wallpaper-stash"></a>

[![Wallpaper Stash](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=WALLPAPER%20STASH)](#wallpaper-stash)

In Zen, right-click a web image and select **Add to Stash** to queue it in `~/Downloads/Input` without a save dialog. For Wallhaven wallpapers and thumbnails, Stash downloads the full-resolution original and uses the Wallhaven category, tags, and available page title alongside the local models. It keeps the source details in the index for search and reclassification.

For other sites, Zen tries the image's direct link when one is available, then saves the image loaded by the page. Stash preserves the downloaded bytes and classifies the image locally. Open the full-size image first if the page only shows a thumbnail and links to another page.

On Apostrophe, the NixOS service starts at boot and creates `~/Pictures/Stash` with Anime, Paintings, Nature, Photography, Abstract, Other, and Review. It creates franchise, character, style, and suitability folders as needed.

Public Wallhaven wallpapers work without an API key. For restricted wallpapers, Apostrophe reads the `wallhaven-api-key` SOPS secret. On systems without that secret configured, save the key in `~/.config/apos/wallpaper-stash/wallhaven-api-key` (or under `$XDG_CONFIG_HOME`) with mode `0600`. The command reads the key locally when fetching wallpaper details. [Wallhaven API documentation](https://www.whvn.cc/help/api)

At boot the service starts the lightweight watcher. Downloads stay in the inbox until external power is connected. Linux power-supply events pause and resume the watcher’s processing. Unplugging stops active model workers and downloads. In-progress file moves can finish safely. Model prefetch, text search, and wallpaper rotation also require external power. Local index commands such as `find` and `similar` work on battery.

The Stash icon appears on the bar while downloads or inbox images are active. Its badge counts both. Click it to see download progress, the processing queue, and available thumbnails. The queue shows when it is waiting for AC power. The icon and popup hide when the queue clears.

Book Tutor gets first access to the shared GPU. Stash holds new import batches while Tutor is busy. If Tutor requests the GPU during anime tagging, Stash finishes the current image, saves the completed work, and waits to resume. An idle Tutor releases its warm model when Stash needs the GPU. If CUDA itself fails, Stash imports up to four anime images per CPU pass so a large queue can still make progress.

The service waits for downloads to settle and processes up to 64 at a time, sharing model sessions across the batch. It classifies temporary previews and moves the original files out of the inbox. It recreates the inbox and resumes watching if the directory is removed. On a name collision it tries available details such as the setting or clothing, then adds a suffix such as `_version_2` if those names are taken. The SQLite move journal can recover imports interrupted between publication and indexing.

During a desktop session, Apostrophe shows the new filename, thumbnail, and saved folder for individual imports. Imports of four or more images show one summary with review and duplicate counts and an **Open Stash** action. **Open folder** opens the saved location. **Copy to Apostrophe** is available for safe desktop wallpapers and copies the original bytes into `modules/backgrounds`, where the wallpaper picker looks for repository backgrounds. A copy keeps the original in the stash and preserves any existing files with the same name. Import, copy, and folder-opening failures offer **Retry**.

<br />

<a id="models-and-routing"></a>

[![Models and routing](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=MODELS%20AND%20ROUTING)](#models-and-routing)

- **SigLIP 2 Base 224** supplies zero-shot category, scene, lighting, mood, and composition scores. The INT8 vision and text exports share a 768-dimensional embedding space. The service caches prompt embeddings so ordinary imports only need the vision encoder. [Google model card](https://huggingface.co/google/siglip2-base-patch16-224), [ONNX exports](https://huggingface.co/onnx-community/siglip2-base-patch16-224-ONNX)
- **PixAI Tagger v1.0** supplies anime characters, franchises, scene tags, and content ratings. It runs on CUDA on AC power with a CPU fallback. [PixAI model card](https://huggingface.co/pixai-labs/pixai-tagger-v1.0), [ONNX conversion](https://huggingface.co/nocturna/pixai-tagger-v1.0-onnx)
- **Marqo NSFW 384** supplies non-anime content ratings on the CPU. It is enabled by default and can be disabled in Nix. [Marqo model card](https://huggingface.co/Marqo/nsfw-image-detection-384), [INT8 ONNX conversion](https://huggingface.co/kasimtmc/nsfw-image-detection-384-onnx)

Rust builds readable names from character, subject, setting, lighting, and color evidence. Specific scene labels can require corroborating scores. PixAI character and moon tags can produce `miku_moonlight.png`. Weak scene evidence falls back to a short category and color description. The original file format is preserved.

For anime, a Wallhaven SFW label, a strong PixAI general rating, and a SigLIP preference for safe can resolve a borderline Marqo score automatically. A high Marqo score, a strong PixAI questionable or explicit rating, or a Wallhaven Sketchy or NSFW label still routes the image to NSFW.

Duplicate detection checks SHA-256 for byte-for-byte copies and uses a perceptual hash, brightness gradients, color layout, and aspect ratio together for likely resized or recompressed copies. Verified exact copies move to desktop Trash automatically on import and during a sweep when the watcher starts and every five minutes on AC power. If Trash is unavailable, imports stay in `Review/Duplicates` until the watcher can retry. Near matches stay in `Review/Duplicates` and out of wallpaper rotation. The index links a match to the existing image. For near matches within the same batch, the larger image is considered first. `duplicates` indexes older imports and reports matches without moving files. `cleanup-duplicates` previews exact matches eligible for cleanup. Run `cleanup-duplicates --apply` to move the extra copies to desktop Trash. The command verifies both files against their current SHA-256, keeps an active or preferred desktop copy, and leaves near matches for review. `similar` searches by semantic resemblance.

Deleting a wallpaper clears its generated thumbnails, palettes, outline and colony maps, and source-owned theme renders. The current display render is kept until a different wallpaper is applied. The switcher adopts old previews when their thumbnails are present. Unowned previews and flat theme renders from earlier versions expire after seven days, while the render currently on screen stays protected.

A desktop candidate needs at least 1280 × 720. Ratios at or above 1.5 qualify by geometry, and ratios from 1.25 to 1.5 also need evidence of a wide composition. A prominent subject can qualify a square or portrait image for Avatars. Sensitive images go under NSFW, with avatars under NSFW/Avatars. Anime with no recognized franchise goes under Original-Characters when the tagger identifies it as original, or Unknown otherwise. A confident category with an uncertain rating gets an Unrated subfolder, and those files stay out of wallpaper rotation. Ambiguous categories and formats whose frames cannot all be assessed go to Review. Stash rotation uses eligible JPEG, PNG, and WebP records from the index. The Quickshell switcher reads both `modules/backgrounds` and `~/Pictures/Wallpapers`. The watcher creates the personal folder when missing and prepares thumbnails, palettes, theme previews, and outlines for both folders.

Model assets download on first use and resume after an interruption. The pinned assets total about 1.4 GB. Each stage runs in a short-lived subprocess, so inference memory is released after each batch. The Nix package provides native ONNX Runtime and a pinned, patched CUDA provider. [ONNX Runtime CUDA requirements](https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html)

<br />

<a id="stash-gallery"></a>

[![Stash gallery](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=STASH%20GALLERY)](#stash-gallery)

Press **Super+L** to open the gallery. The gallery opens beside the left bar at 25% screen width in tiling mode and below the top bar in floating mode. Albums come from the Stash folders and Apostrophe’s wallpaper library. Byte-identical images shared by both libraries appear once, and the Apostrophe Wallpapers album still includes them. An Apostrophe badge marks images already in that library. The header menu controls bookmarks, square and portrait images, and content visibility. **Show unrated previews** displays unrated and unindexed images. **Show NSFW** displays sensitive images. The gallery remembers the last search, album, and filter settings.

Typing matches names, folders, and tags with typo tolerance. Press **Enter** to rank images by visual similarity to a natural-language query and add the query to recent searches. Visual queries use the local SigLIP text model and reuse saved query embeddings. On battery, uncached queries still have text matches. The gallery loads thumbnails near the viewport and stores them locally.

Click a card to open the original in imv, sized to the current monitor. Hover a card for on-image actions to bookmark it, copy an eligible wallpaper, set it as the wallpaper, or move it to the desktop Trash. **Copy to Wallpaper Folder** copies safe or sensitive desktop wallpapers to `~/Pictures/Wallpapers`. Use **Show NSFW** to see sensitive images in the gallery. **Set as wallpaper** applies a safe image, reusing a wallpaper copy if available, and refreshes the watcher in the background. Bookmarks and recent searches stay in the local Stash index.

**Mark NSFW** moves an imported image into its album's `NSFW` folder. **Mark Safe** moves it back into the normal album folder. Any avatar, portrait, or other suitability subfolder is preserved. **Move to Trash** acts on the file shown on the card.

<br />

<a id="commands"></a>

[![Commands](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=COMMANDS)](#commands)

```sh
wallpaper-stash models                     # Pre-download weights, optional
wallpaper-stash add-wallhaven abc123       # Queue a wallpaper by its Wallhaven ID
wallpaper-stash list
wallpaper-stash show 42
wallpaper-stash find "hatsune miku" moonlit
wallpaper-stash search "a foggy forest at dawn"
wallpaper-stash similar 42
wallpaper-stash duplicates
wallpaper-stash cleanup-duplicates
wallpaper-stash cleanup-duplicates --apply
wallpaper-stash undo 42
wallpaper-stash reclassify 42
wallpaper-stash pick Nature
wallpaper-stash rotate Nature
wallpaper-stash copy 42
wallpaper-stash retry
journalctl -u wallpaper-stash -f
```

Undo restores the original path and exempts that unchanged file from ingestion. Reclassify queues either an indexed image or an undone image again. Both preserve conflicting files at the original path.

The SQLite index is under `~/.local/state/apos/wallpaper-stash/index.sqlite3` by default. It stores scores, tags, display dimensions, original and destination paths, and binary float32 embeddings. Model data lives under `~/.local/share/apos/wallpaper-stash/models`.

Automatic rotation is opt-in. Set `apos.wallpaperStash.rotationInterval = "30min";` and optionally `apos.wallpaperStash.rotationCategory = "Nature";` to enable it during a graphical session.
