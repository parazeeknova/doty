<div align="center">
  <a href="https://github.com/parazeeknova/apostrophe">
    <img src="assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

# Apostrophe

Apostrophe is my NixOS desktop, built around Hyprland, Quickshell, and the `apos` CLI. The flake describes the machine and user environment, while Rust helpers handle desktop actions, maintenance, and local indexing. The banner uses the same [ttfx Beams](https://github.com/omacom/ttfx) frames and palette as the Plymouth boot animation.

[Desktop](#desktop) · [Quickshell architecture](#quickshell-architecture) · [Caret suggestions](#caret-suggestions) · [Wallpaper Stash](#wallpaper-stash) · [Setup](#setup) · [CLI](#cli) · [Demo index](#demo-index)

## Desktop

| Launcher | Control Center |
| :---: | :---: |
| <img src="assets/app-launcher.gif" alt="Apostrophe launcher" width="440"> | <img src="assets/control-center.gif" alt="Control Center with screen time, calendar and quick controls" width="230"> |
| Search apps, windows, files, GitHub repositories, and desktop commands. | Check screen time, notifications, calendar, Pomodoro, and system controls from one panel. |
| **Stage Manager** | **Wallpaper Switcher** |
| <img src="assets/stage-manager.gif" alt="Stage Manager switches between live window previews" width="440"> | <img src="assets/wallpaper-switcher.gif" alt="The wallpaper switcher previews three backgrounds in sequence" width="440"> |
| Open live window previews on the edge of the screen and select one to focus it. | Preview multiple backgrounds on the desktop before committing a selection. |

The bar follows the Hyprland layout and workspace. It shrinks to a clock pill on an empty workspace and expands on hover. The wallpaper picker previews images immediately, and Matugen applies the chosen wallpaper palette to the bar, widgets, terminal, and configured apps when you commit. Prepared subject outlines animate into the new background. A separate reveal handles images without a usable subject outline.

Apostrophe also includes a notification center with history, a route-aware PipeWire audio panel, clipboard and emoji pickers, screenshot and recording tools, and status panels for Podman, VMs, networking, and system resources. Helium web apps use desktop names and icons in the launcher and notifications.

| Action | Default shortcut |
| --- | --- |
| Open the launcher | <kbd>Super</kbd> + <kbd>Q</kbd> |
| Open the workspace picker | <kbd>Super</kbd> + <kbd>Space</kbd> |
| Toggle Stage Manager | <kbd>Super</kbd> + <kbd>Tab</kbd> |
| Open the wallpaper switcher | <kbd>Super</kbd> + <kbd>Shift</kbd> + <kbd>W</kbd> |
| Open Wallpaper Stash | <kbd>Super</kbd> + <kbd>L</kbd> |
| Show shortcuts | <kbd>Super</kbd> + <kbd>K</kbd> |

## Quickshell architecture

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

## Caret suggestions

The [Apostrophe caret input method](../modules/features/wm/caret-suggestions) offers word completions, spelling corrections, and next-word suggestions near the cursor in supported Wayland text fields. A Rust predictor ranks candidates from local language data. Optional SmolLM2 reranking and a local user dictionary adapt the ranking to context and usage. Quickshell renders the suggestions, and the input method inserts a candidate when you select it. This host enables Tab acceptance for the center suggestion. Fields that Wayland marks as hidden or sensitive bypass suggestions.

```mermaid
flowchart LR
    T["Wayland text input"] --> P["Local completion and spelling predictor"]
    L["Optional neural reranking and learned words"] --> P
    P --> Q["Quickshell caret popup"]
    Q --> S["Selected suggestion"]
    S -->|Commit to the focused field| T
```

## Wallpaper Stash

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

<img src="assets/stash-gallery.gif" alt="Wallpaper Stash gallery browsing and search" width="760">

## Setup

This flake targets my x86-64 NixOS laptop and its `parazeeknova` user. Before building it on another machine, review the [host modules](../modules/hosts/apostrophe) for disks and mounts, boot, GPU, audio, networking, user paths, and secrets. The optional [Arch Linux configuration](https://github.com/parazeeknova/apostrophe/tree/arch-dots) is maintained as a historical branch.

```sh
git clone https://github.com/parazeeknova/apostrophe.git "$HOME/apostrophe"
cd "$HOME/apostrophe"
export NIX_CONFIG='extra-experimental-features = nix-command flakes'
nixos-rebuild build --flake .#apostrophe
```

Once the build succeeds and you have reviewed the host configuration, stage it for the next boot with `sudo nixos-rebuild boot --flake .#apostrophe`. Use `make hooks-install` to install the repository hooks and `nix develop` for the pinned development tools.

### Secrets

SOPS and age keep encrypted configuration in [`secrets/secrets.yaml`](../secrets/secrets.yaml). For your own deployment, generate an age key at `~/.config/sops/age/keys.txt`, set its public recipient in [`.sops.yaml`](../.sops.yaml), and encrypt your own YAML for the `secrets/secrets.yaml` path. Keep the private key and plaintext outside the checkout. The [secrets module](../modules/hosts/apostrophe/system/secrets.nix) lists the keys and enables integrations with `apostrophe.secrets.enable`. See the [Wallpaper Stash guide](../modules/features/wm/wallpaper-stash/README.md) for its optional Wallhaven key.

## CLI

[Tack](https://docs.manic.systems/tack/) pins inputs in [`.tack/pins.toml`](../.tack/pins.toml) and [`.tack/pins.lock.json`](../.tack/pins.lock.json). Run `apos` for the routine update and maintenance flow. The CLI finds the enclosing checkout or `~/apostrophe`. Set `APOS_ROOT` to select a different checkout.

| Command | What it does |
| --- | --- |
| `apos check [PIN ...]` | Preview upstream changes. |
| `apos update [PIN ...]` | Refresh the selected pins, validate the build, and activate it. |
| `apos update --build-only --no-commit` | Verify an update and leave its pin changes for review. |
| `apos build` / `apos boot` / `apos switch` | Build the current checkout, stage it for reboot, or activate it. |
| `apos doctor` / `apos status` | Check services and desktop readiness, or follow update progress. |
| `apos capture` / `apos record` / `apos view` | Work with screenshots, recordings, OCR, and local media. |
| `apos launcher` / `apos menu` / `apos webapp` | Use the desktop action catalog and manage web apps. |

## Demo index

| Area | Recordings |
| --- | --- |
| Boot and appearance | [Boot banner](assets/banner.gif) · [Color schemes](assets/color-scheme.gif) · [Wallpaper switcher](assets/wallpaper-switcher.gif) · [Subject outline reveal](assets/wallpaper-transition.gif) · [Night Light](assets/night-light.gif) |
| Windows and navigation | [Launcher](assets/app-launcher.gif) · [Stage Manager](assets/stage-manager.gif) · [Workspace picker](assets/workspaces.gif) · [Workspace overview](assets/workspace-overview.gif) · [Bar expansion](assets/bar-collapse.gif) · [Shortcuts](assets/shortcuts.gif) |
| Daily tools | [Control Center](assets/control-center.gif) · [Notifications](assets/notifications.gif) · [Clipboard](assets/clipboard.gif) · [Emoji](assets/emoji.gif) · [Media controls](assets/media.gif) · [Wallpaper Stash](assets/stash-gallery.gif) · [World clock](assets/world-clock.gif) |
| Audio and power | [Volume and Audio FX](assets/volume.gif) · [Volume OSD](assets/volume-osd.gif) · [Brightness](assets/brightness.gif) · [Battery](assets/battery.gif) · [Power profiles](assets/power-profile.gif) · [Power menu](assets/power.gif) |
| System and connectivity | [System monitor](assets/system.gif) · [System tray](assets/system-tray.gif) · [Wi-Fi](assets/wifi.gif) · [Bluetooth](assets/bluetooth.gif) · [Tailscale](assets/tailscale.gif) · [Ports](assets/ports.gif) · [Podman](assets/podman.gif) · [Virtual machines](assets/virtual.gif) · [GitHub activity](assets/github.gif) |

## Credits

Built with [NixOS](https://nixos.org/), [Home Manager](https://github.com/nix-community/home-manager), [Hyprland](https://hypr.land/), [Quickshell](https://quickshell.org/), [Matugen](https://github.com/InioX/matugen), and [ttfx](https://github.com/omacom/ttfx). The boot artwork attribution is in [`apostrophe.LICENSE`](../modules/features/wm/theming/plymouth/apostrophe.LICENSE). The repository is licensed under the [MIT License](../LICENSE).
