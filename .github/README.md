<div align="center">
  <a href="https://github.com/parazeeknova/apostrophe">
    <img src="assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="what"></a>

**Apostrophe** is a custom nix flake built from the ground up with NixOS, hyprland, quickshell and Rust. NixOS and Home Manager wire the system together declaratively, qml powers the live desktop shell and overlays, and the `apos` rust suite runs everything underneath from system rebuilds and launchers to local AI and hardware telemetry & more.

[![Features](https://img.shields.io/badge/Features-D9C76F?style=flat-square)](#features)
[![Installation](https://img.shields.io/badge/Installation-D9C76F?style=flat-square)](#installation)
[![Updates](https://img.shields.io/badge/Updates-D9C76F?style=flat-square)](#updates)
[![Secrets](https://img.shields.io/badge/Secrets-D9C76F?style=flat-square)](#secrets)
[![Previews](https://img.shields.io/badge/Previews-D9C76F?style=flat-square)](#preview)
[![Themes](https://img.shields.io/badge/Themes-D9C76F?style=flat-square)](#themes)
[![Wallpaper outline](https://img.shields.io/badge/Wallpaper%20outline-D9C76F?style=flat-square)](#wallpaper-outline-transition)
[![Typing suggestions](https://img.shields.io/badge/Typing%20suggestions-D9C76F?style=flat-square)](#typing-suggestions)
[![Book tutor](https://img.shields.io/badge/Book%20tutor-D9C76F?style=flat-square)](#book-tutor)
[![How it works](https://img.shields.io/badge/How%20it%20works-D9C76F?style=flat-square)](#architecture)
[![Audio](https://img.shields.io/badge/Audio-D9C76F?style=flat-square)](#audio)
[![Web apps](https://img.shields.io/badge/Web%20apps-D9C76F?style=flat-square)](#web-apps)
[![Hyprland plugins](https://img.shields.io/badge/Hyprland%20plugins-D9C76F?style=flat-square)](#plugins)
[![Credits](https://img.shields.io/badge/Credits-D9C76F?style=flat-square)](#credits)

<div align="center">
  <img src="assets/previews/preview.png" alt="Apostrophe desktop preview" width="90%">
</div>

<br />

<a id="features"></a>

[![FEATURES](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=FEATURES)](#features)

- `[Layout]` **Hyprland workspaces and Stage Manager.** Scroll through your tiling layout or pick a live window preview. The bar expands on hover and collapses on empty workspaces.
- `[Theme]` **Dynamic desktop colors.** Matugen applies wallpaper palettes to the bar, widgets, Starship, and configured apps. The wallpaper switcher supports live previews and subject-outline transitions.
- `[Theme]` **Custom wallpaper color schemes.** Grade wallpapers with Lutgen color-scheme families, variants, and blend strength in the cascading wallpaper switcher (**Tab** to reveal variants and strength) or the Color Scheme popup with live graded previews; styles are saved per wallpaper and stay synced between both.
- `[Theme]` **Glass mode.** Press **Super+Shift+O** to toggle translucent Quickshell panels and Hyprland blur and glass effects. The setting is restored on login.
- `[Browser]` **Custom Zen Browser.** Custom CSS styles the browser chrome and selected sites, while wallpaper-derived Zen Boosts tint other pages. Right-click a web image and choose **Add to Stash** to queue it for local sorting. [Zen customization](../modules/features/applications/zen/README.md) · [Wallpaper Stash](../modules/features/wm/wallpaper-stash/README.md)
- `[Apps]` **Custom web apps.** Launch ChatGPT, Gemini, WhatsApp, X, and YouTube Music as desktop windows with app icons and readable notification names. Install your own sites with `apos webapp install`. [Web apps](#web-apps)
- `[Local AI]` **Caret suggestions and image sorting.** Get completions and spelling suggestions while typing, and organize your wallpaper library with local models.
- `[Local AI]` **Local book tutor.** Ingest a book once and ask questions as you read: answers are scaffolded hints within pages you have already read, every claim cited to a verbatim quote and guard-verified, with BKT mastery memory across chats and books. [Book tutor](../apos/src/book_tutor/README.md)
- `[Audio]` **PipeWire controls.** Per-app volume, input effects, output profiles, loudness, crossfeed, surround, and AutoEQ, backed by a custom C-Media and Dolby Atmos port for the ASUS FX707ZM. [Audio](#audio)
- `[Tools]` **Capture and media.** Screenshots, OCR, screen recording, media controls, and a color picker.
- `[Virtualization]` **Containers and VMs.** Desktop panels for Podman, VMware, and KVM/QEMU, plus Windows VM.
- `[Boot]` **Plymouth.** The README banner uses the boot theme’s ttfx Beams animation.

<br />

<a id="installation"></a>

[![INSTALLATION](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=INSTALLATION)](#installation)

This flake targets my x86-64 NixOS and its `parazeeknova` user. Before building it on another machine, review the [host modules](../modules/hosts/apostrophe) for disks and mounts, boot, GPU, audio, networking, user paths, and secrets. The optional [Arch Linux configuration](https://github.com/parazeeknova/apostrophe/tree/arch-dots) is maintained as a historical branch.

```sh
git clone https://github.com/parazeeknova/apostrophe.git "$HOME/apostrophe"
cd "$HOME/apostrophe"
export NIX_CONFIG='extra-experimental-features = nix-command flakes'
nixos-rebuild build --flake .#apostrophe
```

Once the build succeeds and you have reviewed the host configuration, stage it for the next boot with `apos switch`. Use `make hooks-install` to install the repository hooks and `nix develop` for the pinned development tools.

<br />

<a id="updates"></a>

[![UPDATES](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=UPDATES)](#updates)

[Tack](https://docs.manic.systems/tack/) pins inputs in [`.tack/pins.toml`](../.tack/pins.toml) and [`.tack/pins.lock.json`](../.tack/pins.lock.json). Run `apos` for the routine update and maintenance flow. The CLI finds the enclosing checkout or `~/apostrophe`. Set `APOS_ROOT` to select a different checkout.

| Command                                       | What it does                                                     |
| --------------------------------------------- | ---------------------------------------------------------------- |
| `apos check [PIN ...]`                        | Preview upstream changes.                                        |
| `apos update [PIN ...]`                       | Refresh the selected pins, validate the build, and activate it.  |
| `apos update --build-only --no-commit`        | Verify an update and leave its pin changes for review.           |
| `apos build` / `apos boot` / `apos switch`    | Build the current checkout, stage it for reboot, or activate it. |
| `apos doctor` / `apos status`                 | Check services and desktop readiness, or follow update progress. |
| `apos capture` / `apos record` / `apos view`  | Work with screenshots, recordings, OCR, and local media.         |
| `apos launcher` / `apos menu` / `apos webapp` | Use the desktop action catalog and manage web apps.              |

<br />

<a id="secrets"></a>

[![SECRETS & SOPS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=SECRETS%20%26%20SOPS)](#secrets)

SOPS and age keep encrypted configuration in [`secrets/secrets.yaml`](../secrets/secrets.yaml). For your own deployment, generate an age key at `~/.config/sops/age/keys.txt`, set its public recipient in [`.sops.yaml`](../.sops.yaml), and encrypt your own YAML for the `secrets/secrets.yaml` path. Keep the private key and plaintext outside the checkout.

The full Apostrophe configuration declares these ten keys. Home Manager declares the OpenCode, Pi, and Hermes MCP credentials independently of the `apostrophe.secrets.enable` flag.

| YAML key                    | Used by                                                      | Declared when                                          |
| --------------------------- | ------------------------------------------------------------ | ------------------------------------------------------ |
| `github-token`              | GitHub integrations in Claude and Codex                      | `apostrophe.secrets.enable`                            |
| `context7-api-key`          | Context7 documentation lookups in Claude and Codex           | `apostrophe.secrets.enable`                            |
| `openrouter-api-key`        | OpenRouter access for OpenCode and Codex                     | OpenCode, also declared by `apostrophe.secrets.enable` |
| `anthropic-api-key`         | Claude access to the Anthropic API                           | `apostrophe.secrets.enable`                            |
| `tinyfish-api-key`          | TinyFish integration for OpenCode, Claude, Codex, and Hermes | OpenCode, also declared by `apostrophe.secrets.enable` |
| `wallhaven-api-key`         | Wallpaper Stash requests for restricted Wallhaven images     | `apos.wallpaperStash.enable`                           |
| `hive-api-key`              | Hive requests from OpenCode                                  | OpenCode                                               |
| `meta-api-key`              | Meta API access from OpenCode                                | OpenCode                                               |
| `openobserve-authorization` | Authorization header for the OpenObserve MCP server          | Pi and Hermes MCP configuration                        |
| `dokploy-api-key`           | API key for the Dokploy MCP server                           | Pi and Hermes MCP configuration                        |

Public Wallhaven downloads work without a usable API key. The NixOS Stash module still declares the SOPS entry when enabled. [System secrets module](../modules/hosts/apostrophe/system/secrets.nix) · [OpenCode module](../modules/features/shell/opencode/default.nix) · [Pi and Hermes module](../modules/features/llms/default.nix) · [Wallpaper Stash setup](../modules/features/wm/wallpaper-stash/README.md)

<br />

<a id="preview"></a>

[![PREVIEW](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=PREVIEW)](#preview)

### Lock screen

<div align="center">
  <img src="assets/previews/lock-screen.gif" alt="The lock screen blurs the desktop, shows masked password input, and animates back to the desktop" width="90%">
</div>

### Landscape previews

|                                                                                                                 |                                                                                                                                |                                                                                                                                                                            |
| :-------------------------------------------------------------------------------------------------------------: | :----------------------------------------------------------------------------------------------------------------------------: | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
| **Notifications**<br><img src="assets/previews/notifications.gif" alt="Notifications" width="250" height="175"> | **Workspace Overview**<br><img src="assets/previews/workspace-overview.gif" alt="Workspace Overview" width="250" height="175"> | **Tiled and Floating Bar**<br><img src="assets/previews/terminal-bar.gif" alt="The bar expands with a tiled terminal and shrinks when it floats" width="250" height="175"> |
|     **Volume OSD**<br><img src="assets/previews/volume-osd.gif" alt="Volume OSD" width="250" height="175">      |             **Brightness**<br><img src="assets/previews/brightness.gif" alt="Brightness" width="250" height="175">             |                                           **Wi-Fi**<br><img src="assets/previews/wifi.gif" alt="Wi-Fi" width="250" height="175">                                           |
|       **Bluetooth**<br><img src="assets/previews/bluetooth.gif" alt="Bluetooth" width="250" height="175">       |              **Tailscale**<br><img src="assets/previews/tailscale.gif" alt="Tailscale" width="250" height="175">               |                              **Virtual Machines**<br><img src="assets/previews/virtual.gif" alt="Virtual Machines" width="250" height="175">                               |
|  **GitHub Activity**<br><img src="assets/previews/github.gif" alt="GitHub Activity" width="250" height="175">   |           **System Monitor**<br><img src="assets/previews/system.gif" alt="System Monitor" width="250" height="175">           |                                 **System Tray**<br><img src="assets/previews/system-tray.gif" alt="System Tray" width="250" height="175">                                  |

### Portrait previews

|                                                                                                      |                                                                                                       |                                                                                                        |
| :--------------------------------------------------------------------------------------------------: | :---------------------------------------------------------------------------------------------------: | :----------------------------------------------------------------------------------------------------: |
|   **App Launcher**<br><img src="assets/previews/app-launcher.gif" alt="App Launcher" width="250">    |  **Stage Manager**<br><img src="assets/previews/stage-manager.gif" alt="Stage Manager" width="250">   | **Control Center**<br><img src="assets/previews/control-center.gif" alt="Control Center" width="250">  |
|        **Clipboard**<br><img src="assets/previews/clipboard.gif" alt="Clipboard" width="250">        | **Workspace Picker**<br><img src="assets/previews/workspaces.gif" alt="Workspace Picker" width="250"> | **Wallpaper Stash**<br><img src="assets/previews/stash-gallery.gif" alt="Wallpaper Stash" width="250"> |
| **Volume & Audio FX**<br><img src="assets/previews/volume.gif" alt="Volume & Audio FX" width="250">  |     **Media Controls**<br><img src="assets/previews/media.gif" alt="Media Controls" width="250">      |            **Battery**<br><img src="assets/previews/battery.gif" alt="Battery" width="250">            |
| **Power Profiles**<br><img src="assets/previews/power-profile.gif" alt="Power Profiles" width="250"> |             **Podman**<br><img src="assets/previews/podman.gif" alt="Podman" width="250">             |               **Ports**<br><img src="assets/previews/ports.gif" alt="Ports" width="250">               |
|       **Emoji Picker**<br><img src="assets/previews/emoji.gif" alt="Emoji Picker" width="250">       |        **Shortcuts**<br><img src="assets/previews/shortcuts.gif" alt="Shortcuts" width="250">         |      **World Clock**<br><img src="assets/previews/world-clock.gif" alt="World Clock" width="250">      |
|         **Power Menu**<br><img src="assets/previews/power.gif" alt="Power Menu" width="250">         |     **Night Light**<br><img src="assets/previews/night-light.gif" alt="Night Light" width="250">      |   **Color Schemes**<br><img src="assets/previews/color-scheme.gif" alt="Color Schemes" width="250">    |

<br />

<a id="themes"></a>

[![THEMES](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=THEMES)](#themes)

The wallpaper picker previews backgrounds and custom Lutgen color-scheme grades immediately—sliding out theme families on open and revealing variant and strength controls on **Tab**. Committing a selection saves the per-wallpaper style and applies the matching palette across the desktop, including prompts such as Starship. Use **Super+Shift+W** for wallpapers, **Super+Alt+C** for color schemes (with live graded previews, presets, bar, and cursor controls), and **Super+L** for the Stash gallery.

<br />

## Wallpaper outline transition

|                                                                           Wallpaper Switcher                                                                           |                                                                                             Subject Outline                                                                                              |
| :--------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
| <a href="assets/wallpaper-switcher.gif"><img src="assets/wallpaper-switcher.gif" alt="The wallpaper picker cascades open, previews wallpapers and theme families, reveals variant and strength controls on Tab, and applies the graded wallpaper" width="380"></a> | <a href="assets/wallpaper-transition.gif"><img src="assets/wallpaper-transition.gif" alt="A cat’s outline traces across the old wallpaper, then fills in before the background appears" width="380"></a> |

1. The wallpaper watcher prepares a thumbnail and runs BiRefNet General Lite locally through rembg to get a foreground mask. It keeps the model under `~/.local/share/apos/wallpaper-outline`. [BiRefNet Lite model card](https://huggingface.co/ZhengPeng7/BiRefNet_lite) · [rembg model list](https://github.com/danielgatis/rembg#models)
2. Rust validates the mask, traces the larger contours, and builds a map that tells the renderer when to reveal each pixel. The watcher caches the map next to the wallpaper thumbnails and rebuilds it when the source changes. [Outline generation](../apos/src/wallpaper/outline.rs)
3. When the wallpaper changes, the Quickshell shader traces the contour, fills the subject inward, then reveals the surrounding scene outward. If the mask has no clear subject, or the wallpaper is on the outline exclusion list, a committed switch uses the pixel-colony reveal and the picker preview uses a short fade. [Quickshell transition](../modules/features/wm/quickshell/wallpaper_transition)

## Typing suggestions

<img src="assets/caret-suggestions.gif" alt="Typing a word prefix brings up three suggestions, and Tab inserts the center choice" width="610">

1. The Wayland input method receives the text and caret position from a supported field. The Rust predictor uses bundled word frequencies, word pairs, and spelling data to propose completions, corrections, and next words. The optional local dictionary learns from use. [Caret source](../modules/features/wm/caret-suggestions) · [Language data sources](../modules/features/wm/caret-suggestions/data/SOURCES)
2. When neural reranking is enabled, SmolLM2-135M scores candidates using the typing context. Nix pins the 4-bit ONNX graph, its weights, and the tokenizer. [SmolLM2-135M model card](https://huggingface.co/HuggingFaceTB/SmolLM2-135M) · [Pinned ONNX export](https://huggingface.co/onnx-community/SmolLM2-135M-ONNX/tree/d0ae6834f1df45e0e95b5fdae95e536f9ca7cd3f)
3. Quickshell draws the strip at the caret. With `apos.caretSuggestions.tabCenter` enabled, **Tab** accepts the center candidate in a supported text field. The input method checks that the suggestion still matches the current text before committing it. Inference runs locally, and fields marked as sensitive or hidden bypass suggestions. [Input handling](../modules/features/wm/caret-suggestions/src/wayland.rs) · [Quickshell popup](../modules/features/wm/quickshell/caret_suggestions/shell.qml)

```mermaid
flowchart LR
    T["Wayland text input"] --> P["Local completion and spelling predictor"]
    L["Optional neural reranking and learned words"] --> P
    P --> Q["Quickshell caret popup"]
    Q --> S["Selected suggestion"]
    S -->|Commit to the focused field| T
```

<br />

<a id="architecture"></a>

[![HOW IT WORKS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=HOW%20IT%20WORKS)](#architecture)

### Quickshell architecture

Quickshell combines compositor, desktop-service, and local state to keep its panels in sync. Hyprland supplies the focused output, workspace, window list, and live previews. The bar uses those signals to pick its layout and decide when to collapse. The launcher can focus an existing window, run a command, or open a popup. Long-lived panels such as the launcher and Control Center expose IPC methods so a keybind can reopen them quickly. Rust helpers provide structured status for panels that query local tools or indexes.

```mermaid
flowchart LR
    H["Hyprland events and live previews"] --> Q["Quickshell bar, launcher, and panels"]
    I["Keybinds and bar actions"] --> P["Quickshell IPC"]
    P --> Q
    D["PipeWire, NetworkManager, Podman, and local indexes"] --> R["Rust status helpers"]
    R -->|JSON| Q
    Q -->|Focus a window or run an action| H
    Q -->|Commit wallpaper| A["apos wallpaper and theme helpers"]
    A --> M["Matugen palette and desktop theme"]
    M --> Q
```

The [Quickshell source](../modules/features/wm/quickshell) contains the QML panels and their IPC entry points. The [Rust workspace](../apos) contains the CLI and status helpers.

### Wallpaper Stash

[Wallpaper Stash](../modules/features/wm/wallpaper-stash/README.md) sorts images locally. Drop files into `~/Downloads/Input` or use **Add to Stash** in Zen. The watcher waits for downloads to settle and processes them on AC power. An import classifies a preview and preserves the original file bytes. The SQLite index tracks paths, tags, ratings, embeddings, and file operations.

SigLIP scores general categories, scene details, and composition. PixAI supplies anime tags and ratings, with an optional Camie fallback for unresolved identities. Marqo adds a content-rating check. SHA-256 and perceptual fingerprints detect duplicates. Routing combines model scores and metadata to choose a readable filename and a destination under `~/Pictures/Stash`. Uncertain results and duplicate candidates go to Review. Safe, eligible images can be copied into the wallpaper library from the gallery.

```mermaid
flowchart LR
    A["Inbox or Zen<br/>Add to Stash"] --> B["Download settles<br/>on AC power"]
    B --> C["Check image<br/>fingerprints"]
    C -->|Duplicate| D["Review duplicates"]
    C -->|New image| E["Classify locally<br/>and apply routing rules"]
    E -->|Confident| F["Named Stash folder"]
    E -->|Uncertain| G["Review"]
    D --> H["SQLite gallery index"]
    F --> H
    G --> H
    H --> I["Browse, search,<br/>bookmark, or copy"]
```

The gallery supports typo-tolerant metadata search and semantic search through local SigLIP embeddings. Models download on first use. Network access is also needed to fetch source images, while the classification and index run locally.

<br />

<a id="audio"></a>

[![AUDIO](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=AUDIO)](#audio)

Apostrophe includes a custom Linux audio port for the **ASUS FX707ZM**, replacing Windows-only Realtek/C-Media routing and Dolby DAX3 processing with an in-tree kernel, PipeWire, and WirePlumber stack.

- **C-Media USB (`0b05:6205`) jack detection and mixer fix.** On the FX707ZM, the onboard speakers and 3.5mm jack share a single C-Media USB codec that reports plug state over vendor HID report `0xf0`. An out-of-tree HID driver (`apos-cmedia-jack`) and udev rule (`/dev/cmedia-jack-hidraw`) decode plug insertion and impedance-sense transitions, while `apos-cmedia-jack-route` publishes `jack-route` (`speaker` or `aux`) into `apos-audio` PipeWire metadata. A custom ALSA Card Profile (`apos-fx707zm-acp`) pins the USB PCM control to unity gain and delegates volume and mute to software so DSP stages behave predictably. [Audio configuration](../modules/hosts/apostrophe/audio/audio.nix) · [C-Media HID driver](../modules/hosts/apostrophe/audio/cmedia/cmedia_jack.c) · [Jack route bridge](../modules/hosts/apostrophe/audio/cmedia/cmedia_jack_route.rs)
- **Dolby DAX3 tuning in PipeWire.** A Rust build tool compiles the laptop's speaker and headphone Dolby XML profiles into PipeWire `filter-chain` DSP graphs across five modes (**Dynamic**, **Movies**, **Music**, **Gaming**, and **Voice**), adding virtual bass, dialog boost, autogain, 7-band limiting, and optional AutoEQ. [Dolby graph builder](../modules/hosts/apostrophe/audio/atmos/tuning/dolby_graphs.rs) · [Speaker XML](../modules/hosts/apostrophe/audio/atmos/tuning/USB_VID_0B05_PID_6205.xml) · [Headphone XML](../modules/hosts/apostrophe/audio/atmos/tuning/Headphone_Default_Generic_Default_Atmos3.5.xml)
- **Dynamic WirePlumber routing and 7.1.4 surround.** Custom WirePlumber hooks listen to `apos-audio` metadata to switch speaker vs. headphone DSP graphs automatically on jack changes, manage loudness and microphone AEC/studio chains, and expose a 12-channel (`7.1.4` bed + height) surround sink that spatializes audio over headphones using MIT KEMAR SOFA HRTF measurements. [WirePlumber profile manager](../modules/hosts/apostrophe/audio/wireplumber/fx707zm_profiles.lua)
- **7.1.4 Atmos and TrueHD playback.** Bundled spatial players (`apos-atmos-play` via `gst-plugin-openjoc`, `mpv` patched with `libopenjoc`, and `apos-truehd-play` built on SpatialAudioBridge) preserve the full `7.1.4` channel map directly into PipeWire's per-output renderer. [OpenJOC integration](../modules/hosts/apostrophe/audio/atmos/playback/_openjoc.nix) · [mpv Atmos build](../modules/hosts/apostrophe/audio/atmos/playback/_mpv_atmos.nix) · [TrueHD Atmos renderer](../modules/hosts/apostrophe/audio/atmos/playback/_truehd_atmos.nix)

```mermaid
flowchart LR
    H["C-Media HID 0xf0<br/>(apos-cmedia-jack)"] --> B["apos-cmedia-jack-route"]
    B -->|jack-route| M["apos-audio metadata"]
    X["Dolby DAX3 XML + SOFA HRTF"] --> G["dolby_graphs.rs<br/>PipeWire filter-chains"]
    M --> W["WirePlumber<br/>(fx707zm_profiles.lua)"]
    G --> W
    P["7.1.4 Atmos / TrueHD<br/>or desktop audio"] --> W
    W --> O["Speaker or Headphone<br/>DSP + Hardware PCM"]
```

<br />

<a id="web-apps"></a>

[![WEB APPS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=WEB%20APPS)](#web-apps)

Apostrophe ships desktop entries for **ChatGPT**, **Gemini**, **WhatsApp**, **X**, and **YouTube Music**. They open in Helium app windows and appear by name in the **Super+Q** launcher. The presets use bundled icons, and Quickshell maps browser notification identifiers to the app’s display name. WhatsApp and YouTube Music can also be opened and hidden from the system tray. [Helium](https://github.com/imputnet/helium) · [Web app presets and installer](../apos/src/bin/desktop/webapp.rs)

Run `apos webapp install` for the interactive installer, or provide a name and URL directly.

```sh
apos webapp install "Docs" https://example.org
apos webapp preset youtube-music
apos webapp autostart
```

<br />

<a id="plugins"></a>

[![HYPRLAND PLUGINS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=HYPRLAND%20PLUGINS)](#plugins)

Apostrophe builds its Hyprland plugins from pinned sources and applies local patches for the desktop layout, theme, and capture workflows. [Plugin configuration](../modules/features/wm/hyprland/plugins.nix) · [Pinned upstream revisions](../.tack/pins.toml)

| Plugin                                                                    | What it does in Apostrophe                                                                                                      |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| [Layout Mode](../modules/features/wm/hyprland/layoutmode)                 | Apostrophe’s in-tree plugin switches between the tiling and floating desktop layouts and keeps the bar and overviews in sync.   |
| [Scroll Overview](https://github.com/yayuuu/hyprland-scroll-overview)     | Shows the scrolling workspace layout for **Alt+Tab**.                                                                           |
| [hymission](https://github.com/gfhdhytghd/hymission)                      | Provides a Mission Control-style overview of workspaces and windows.                                                            |
| [Hyprglass](https://github.com/hyprnux/hyprglass)                         | Adds the compositor’s glass effects for windows and layers.                                                                     |
| [Dynamic Cursors](https://github.com/VirtCode/hypr-dynamic-cursors)       | Animates the cursor and makes it easier to find by shaking it.                                                                  |
| [hypr-edgehover](https://github.com/gfhdhytghd/hypr-edgehover)            | Forwards pointer movement across gaps at window edges.                                                                          |
| [Hyprbars](https://github.com/hyprwm/hyprland-plugins/tree/main/hyprbars) | Adds title bars to floating windows in this setup.                                                                              |
| [HyprCapture](https://github.com/gfhdhytghd/HyprCapture)                  | Provides the capture overlay. Local patches integrate Matugen colors, screenshot history, notifications, and thumbnail viewing. |

<br />

<a id="credits"></a>

[![CREDITS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=CREDITS)](#credits)

- **NixOS and Home Manager** provide the declarative system and user configuration. [NixOS](https://nixos.org/) · [Home Manager](https://github.com/nix-community/home-manager)
- **Hyprland and Quickshell** provide the Wayland compositor and the QML framework for the bar, widgets, and overlays. [Hyprland](https://hypr.land/) · [Quickshell](https://quickshell.org/)
- **Matugen and Helium** provide wallpaper-derived color palettes and the browser behind the web apps. [Matugen](https://github.com/InioX/matugen) · [Helium](https://github.com/imputnet/helium)
- **Omarchy and Omacom** provide inspiration for the desktop and several packaged apps. The boot wordmark adapts letters from Omarchy, and Omacom’s ttfx renders the Beams animation. [Omarchy](https://github.com/omacom/omarchy) · [Omacom](https://github.com/omacom) · [ttfx](https://github.com/omacom/ttfx) · [Boot artwork attribution](../modules/features/wm/theming/plymouth/apostrophe.LICENSE)
- **ChrisBuilds** created TerminalTextEffects, the original project that ttfx ports to Rust. [TerminalTextEffects](https://github.com/ChrisBuilds/terminaltexteffects)
- **Hyprland plugin authors** maintain the upstream projects listed in the [plugins section](#plugins).

<br />

<a id="book-tutor"></a>

[![BOOK TUTOR](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=BOOK%20TUTOR)](#book-tutor)

**apos-book** is a local, page-aware Socratic tutor for indexed books. Set the page you are on, then ask: the daemon retrieves only from pages you have already read, teaches in scaffolded hint levels owned by code (never by the model), and verifies every citation — verbatim quote, correct page, guard-model entailment — before an answer reaches you. Full solutions exist only behind an explicit override, and material past your cursor crosses only as chapter signposts, so there are no spoilers and no uncited claims.

1. Books ingest from PDF, EPUB, DjVu, or Markdown into anchored blocks with printed-folio labels, chapter index, and byte offsets. Figure pages render to images and can be transcribed on demand with the vision model; TOC pages become tables instead of polluting the concept graph built from headings, prerequisites, and the book's own reading order.
2. Retrieval fuses BM25 with int8 vectors, reranks with Ettin-68m, then hard-partitions at your cursor. Generation runs grammar-constrained on the GPU tutor (or embedded mistral.rs) with thinking disabled, inside a deterministic 6,144-token prompt allocator with rolling session summaries. Unverified steps are dropped and logged; weak retrieval abstains to verbatim excerpts.
3. Memory is event-sourced in SQLite: per-concept Bayesian Knowledge Tracing updated by guard-graded checkpoint answers and a validated 0.8B post-turn classifier, misconception notes, reading pace, cross-book mastery, and a human-readable `MASTER_MEMORY.md` regenerated every turn. Chats support full-text search, edits, pinned citations, and branching. The daemon unloads the GPU tutor back to 0 MB VRAM after idle timeouts and streams progress plus tokens over its Unix socket.

```mermaid
flowchart LR
    B["Book (PDF, EPUB, DjVu, Markdown)"] --> X["Extraction and<br/>structure-aware chunking"]
    X --> I["FTS5 + vector index<br/>+ concept graph"]
    Q["Question +<br/>reading cursor"] --> R["Hybrid retrieval<br/>+ spoiler partition"]
    I --> R
    R --> T["Hint ladder<br/>code-owned depth"]
    T --> G["Grammar-constrained<br/>generation"]
    G --> V["Citation + guard<br/>verification"]
    V -->|Verified steps| A["Cited answer"]
    V -->|Unverified| E["Book excerpts<br/>(extractive fallback)"]
    A --> M["BKT mastery, chat ledger,<br/>MASTER_MEMORY.md"]
    E --> M
    M --> T
```

Measured on the development machine: warm search ~1.2s, streaming asks ~9–15s at ~70 tok/s generation, Recall@10 1.00 on chunk-derived queries. Models download on first use into one verified store; everything after that runs locally. [Book tutor backend](../apos/src/book_tutor/README.md) · [Nix module](../modules/features/applications/book-tutor/default.nix)

<br />

Apostrophe is released under the [MIT License](../LICENSE).
