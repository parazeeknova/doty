<div align="center">
  <a href="https://github.com/parazeeknova/apostrophe">
    <img src="assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="what"></a>

**Apostrophe** is my opinionated nix flake, built with Hyprland, Quickshell, and the `apos` CLI. NixOS and Home Manager describe the system and user environment. QML drives the desktop, and Rust handles the launcher, status helpers, maintenance, and local indexing.

[![Features](https://img.shields.io/badge/Features-D9C76F?style=flat-square)](#features)
[![Installation](https://img.shields.io/badge/Installation-D9C76F?style=flat-square)](#installation)
[![Updates](https://img.shields.io/badge/Updates-D9C76F?style=flat-square)](#updates)
[![Secrets](https://img.shields.io/badge/Secrets-D9C76F?style=flat-square)](#secrets)
[![Previews](https://img.shields.io/badge/Previews-D9C76F?style=flat-square)](#preview)
[![Themes](https://img.shields.io/badge/Themes-D9C76F?style=flat-square)](#themes)
[![Wallpaper outline](https://img.shields.io/badge/Wallpaper%20outline-D9C76F?style=flat-square)](#wallpaper-outline-transition)
[![Typing suggestions](https://img.shields.io/badge/Typing%20suggestions-D9C76F?style=flat-square)](#typing-suggestions)
[![How it works](https://img.shields.io/badge/How%20it%20works-D9C76F?style=flat-square)](#architecture)

<br />

<a id="features"></a>

[![FEATURES](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=FEATURES)](#features)

- `[Layout]` **Hyprland workspaces and Stage Manager.** Scroll through your tiling layout or pick a live window preview. The bar expands on hover and collapses on empty workspaces.
- `[Theme]` **Dynamic desktop colors.** Matugen applies wallpaper palettes to the bar, widgets, Starship, and configured apps. The wallpaper switcher supports live previews and subject-outline transitions.
- `[Local AI]` **Caret suggestions and image sorting.** Get completions and spelling suggestions while typing, and organize your wallpaper library with local models.
- `[Audio]` **PipeWire controls.** Per-app volume, input effects, output profiles, loudness, crossfeed, surround, and AutoEQ.
- `[Tools]` **Capture and media.** Screenshots, OCR, screen recording, media controls, and a color picker.
- `[Virtualization]` **Containers and VMs.** Desktop panels for Podman, VMware, and KVM/QEMU, plus Windows VM.
- `[Boot]` **Plymouth.** The animated wordmark in the banner uses the boot theme’s.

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

SOPS and age keep encrypted configuration in [`secrets/secrets.yaml`](../secrets/secrets.yaml). For your own deployment, generate an age key at `~/.config/sops/age/keys.txt`, set its public recipient in [`.sops.yaml`](../.sops.yaml), and encrypt your own YAML for the `secrets/secrets.yaml` path. Keep the private key and plaintext outside the checkout. The [secrets module](../modules/hosts/apostrophe/system/secrets.nix) lists the keys and enables integrations with `apostrophe.secrets.enable`. See the [Wallpaper Stash guide](../modules/features/wm/wallpaper-stash/README.md) for its optional Wallhaven key.

<br />

<a id="preview"></a>

[![PREVIEW](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=PREVIEW)](#preview)

Click any tile for its full-size GIF.

### Landscape previews

|                                                                                                                                                                            |                                                                                                                                                                            |                                                                                                                                                                                                                  |
| :------------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
|           **Notifications**<br><a href="assets/notifications.gif"><img src="assets/previews/notifications.gif" alt="Notifications" width="250" height="175"></a>           | **Workspace Overview**<br><a href="assets/workspace-overview.gif"><img src="assets/previews/workspace-overview.gif" alt="Workspace Overview" width="250" height="175"></a> | **Tiled and Floating Bar**<br><a href="assets/terminal-bar.gif"><img src="assets/previews/terminal-bar.gif" alt="The bar expands with a tiled terminal and shrinks when it floats" width="250" height="175"></a> |
| **Wallpaper Switcher**<br><a href="assets/wallpaper-switcher.gif"><img src="assets/previews/wallpaper-switcher.gif" alt="Wallpaper Switcher" width="250" height="175"></a> |                 **Volume OSD**<br><a href="assets/volume-osd.gif"><img src="assets/previews/volume-osd.gif" alt="Volume OSD" width="250" height="175"></a>                 |                                    **Brightness**<br><a href="assets/brightness.gif"><img src="assets/previews/brightness.gif" alt="Brightness" width="250" height="175"></a>                                    |
|                            **Wi-Fi**<br><a href="assets/wifi.gif"><img src="assets/previews/wifi.gif" alt="Wi-Fi" width="250" height="175"></a>                            |                   **Bluetooth**<br><a href="assets/bluetooth.gif"><img src="assets/previews/bluetooth.gif" alt="Bluetooth" width="250" height="175"></a>                   |                                      **Tailscale**<br><a href="assets/tailscale.gif"><img src="assets/previews/tailscale.gif" alt="Tailscale" width="250" height="175"></a>                                      |
|              **Virtual Machines**<br><a href="assets/virtual.gif"><img src="assets/previews/virtual.gif" alt="Virtual Machines" width="250" height="175"></a>              |                **GitHub Activity**<br><a href="assets/github.gif"><img src="assets/previews/github.gif" alt="GitHub Activity" width="250" height="175"></a>                |                                    **System Monitor**<br><a href="assets/system.gif"><img src="assets/previews/system.gif" alt="System Monitor" width="250" height="175"></a>                                    |
|               **System Tray**<br><a href="assets/system-tray.gif"><img src="assets/previews/system-tray.gif" alt="System Tray" width="250" height="175"></a>               |                                                                                                                                                                            |                                                                                                                                                                                                                  |

### Portrait previews

|                                                                                                                                                          |                                                                                                                                                        |                                                                                                                                                            |
| :------------------------------------------------------------------------------------------------------------------------------------------------------: | :----------------------------------------------------------------------------------------------------------------------------------------------------: | :--------------------------------------------------------------------------------------------------------------------------------------------------------: |
|    **App Launcher**<br><a href="assets/app-launcher.gif"><img src="assets/previews/app-launcher.gif" alt="App Launcher" width="180" height="240"></a>    | **Stage Manager**<br><a href="assets/stage-manager.gif"><img src="assets/previews/stage-manager.gif" alt="Stage Manager" width="180" height="240"></a> | **Control Center**<br><a href="assets/control-center.gif"><img src="assets/previews/control-center.gif" alt="Control Center" width="180" height="240"></a> |
|          **Clipboard**<br><a href="assets/clipboard.gif"><img src="assets/previews/clipboard.gif" alt="Clipboard" width="180" height="240"></a>          | **Workspace Picker**<br><a href="assets/workspaces.gif"><img src="assets/previews/workspaces.gif" alt="Workspace Picker" width="180" height="240"></a> | **Wallpaper Stash**<br><a href="assets/stash-gallery.gif"><img src="assets/previews/stash-gallery.gif" alt="Wallpaper Stash" width="180" height="240"></a> |
|     **Volume & Audio FX**<br><a href="assets/volume.gif"><img src="assets/previews/volume.gif" alt="Volume & Audio FX" width="180" height="240"></a>     |        **Media Controls**<br><a href="assets/media.gif"><img src="assets/previews/media.gif" alt="Media Controls" width="180" height="240"></a>        |               **Battery**<br><a href="assets/battery.gif"><img src="assets/previews/battery.gif" alt="Battery" width="180" height="240"></a>               |
| **Power Profiles**<br><a href="assets/power-profile.gif"><img src="assets/previews/power-profile.gif" alt="Power Profiles" width="180" height="240"></a> |               **Podman**<br><a href="assets/podman.gif"><img src="assets/previews/podman.gif" alt="Podman" width="180" height="240"></a>               |                   **Ports**<br><a href="assets/ports.gif"><img src="assets/previews/ports.gif" alt="Ports" width="180" height="240"></a>                   |
|           **Emoji Picker**<br><a href="assets/emoji.gif"><img src="assets/previews/emoji.gif" alt="Emoji Picker" width="180" height="240"></a>           |         **Shortcuts**<br><a href="assets/shortcuts.gif"><img src="assets/previews/shortcuts.gif" alt="Shortcuts" width="180" height="240"></a>         |       **World Clock**<br><a href="assets/world-clock.gif"><img src="assets/previews/world-clock.gif" alt="World Clock" width="180" height="240"></a>       |
|             **Power Menu**<br><a href="assets/power.gif"><img src="assets/previews/power.gif" alt="Power Menu" width="180" height="240"></a>             |     **Night Light**<br><a href="assets/night-light.gif"><img src="assets/previews/night-light.gif" alt="Night Light" width="180" height="240"></a>     |    **Color Schemes**<br><a href="assets/color-scheme.gif"><img src="assets/previews/color-scheme.gif" alt="Color Schemes" width="180" height="240"></a>    |

<br />

<a id="themes"></a>

[![THEMES](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=THEMES)](#themes)

The wallpaper picker previews backgrounds immediately. Committing a selection applies the matching palette across the desktop, including prompts such as Starship. Use **Super+Shift+W** for wallpapers, **Super+Alt+C** for color schemes, and **Super+L** for the Stash gallery.

<br />

## Wallpaper outline transition

<img src="assets/wallpaper-transition.gif" alt="A cat’s outline traces across the old wallpaper, then fills in before the background appears" width="760">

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
flowchart TD
    A["Local inbox or Zen Add to Stash"] --> B["Wait for a complete download and AC power"]
    B --> C["Inspect image and compare fingerprints"]
    C -->|Duplicate candidate| D["Review / Duplicates"]
    C -->|New image| E["Run local models on a preview"]
    E --> F["Combine scores, source metadata, and routing rules"]
    F -->|Uncertain| G["Review"]
    F -->|Classified| H["Named folder in Pictures / Stash"]
    D --> I["SQLite gallery index"]
    G --> I
    H --> I
    I --> J["Browse, search, bookmark, or copy eligible wallpapers"]
```

The gallery supports typo-tolerant metadata search and semantic search through local SigLIP embeddings. Models download on first use. Network access is also needed to fetch source images, while the classification and index run locally.

<br />

<a id="credits"></a>

[![CREDITS](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=CREDITS)](#credits)

Built with [NixOS](https://nixos.org/), [Home Manager](https://github.com/nix-community/home-manager), [Hyprland](https://hypr.land/), [Quickshell](https://quickshell.org/), [Matugen](https://github.com/InioX/matugen), and [ttfx](https://github.com/omacom/ttfx). The boot artwork attribution is in [`apostrophe.LICENSE`](../modules/features/wm/theming/plymouth/apostrophe.LICENSE). The repository is licensed under the [MIT License](../LICENSE).
