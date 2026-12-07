<div align="center">
  <a href="../.github/README.md">
    <img src="../.github/assets/banner.gif" alt="Apostrophe wordmark animated with the ttfx Beams boot effect" width="100%">
  </a>
</div>

<br />

<a id="apostrophe-pre-commit-checks"></a>

[![Apostrophe pre-commit checks](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=APOSTROPHE%20PRE-COMMIT%20CHECKS)](#apostrophe-pre-commit-checks)

Run `make hooks-install` once per clone. Git compiles and caches the Rust
runner on first use. The hook loads the pinned Nix development shell when it
needs additional tools. The first Apos check may fetch Cargo dependencies.

| Files | Checks |
| --- | --- |
| Rust | rustfmt, Apos Clippy, and standalone compilation for the Apos launcher |
| QML and Quickshell JavaScript | qmlformat and selected qmllint checks |
| Nix | nixfmt, Nix parsing, and Statix |
| Lua | StyLua and Luacheck syntax and global checks |
| Shell and Fish | shfmt and ShellCheck, fish_indent and Fish parsing |
| Python and C++ | Ruff lint and formatting, clang-format |
| JavaScript, TypeScript, JSON, and standard CSS | Biome |
| TOML, YAML, XML, SVG, and GitHub Actions | Taplo, syntax validation, or actionlint |
| Other text | LF line endings, final newline, and conflict marker checks |

The hook stages formatter changes and safe lint fixes once every selected check
passes. It preserves unstaged edits and stops if formatting overlaps them.
`make hooks-check` checks staged content without applying fixes. App-specific
theme formats, generated data, and encrypted YAML retain their structure.

Use snake_case for source filenames, Apos preset filenames, and Quickshell
directories, helpers, and QML files. Register reusable components under their
PascalCase type names in the local `qmldir`. The shared theme uses `Theme.qml`,
and Quickshell loads `shell.qml` as its entry point. Cargo manifests and upstream
loader files follow their external filename conventions. Existing Apos command
names and preset IDs keep their spellings.

<br />

<a id="notification-helpers"></a>

[![Notification helpers](https://readme-typing-svg.herokuapp.com?font=Lexend+Giga&size=20&pause=1000&color=d9c76f&width=435&height=30&lines=NOTIFICATION%20HELPERS)](#notification-helpers)

Apostrophe's Hyprland session adds the packaged `Apos.Notifications` module to Qt's
import path. To try a local build in the current session, run
`nix develop --command make -C apos notification-plugin` and point
`QML_IMPORT_PATH` at `apos/target/notification_plugin/lib/qt-6/qml`.
