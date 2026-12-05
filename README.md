<p align="center"><img src="assets/readme/icon.png" width="128" alt="MeowTerm icon"></p>

<p align="center">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License: MIT"></a>
<img src="https://img.shields.io/badge/platform-macOS%2015%2B-lightgrey" alt="Platform: macOS 15 or later">
<img src="https://img.shields.io/badge/architecture-Apple%20silicon-lightgrey" alt="Architecture: Apple silicon">
<img src="https://img.shields.io/badge/Zig-0.17.0%2B-orange" alt="Zig 0.17.0 or later">
<a href="CHANGELOG.md"><img src="https://img.shields.io/badge/version-0.4.1-green" alt="Version 0.4.1"></a>
</p>

# MeowTerm

MeowTerm is a terminal workspace for macOS, written by hand in Zig. It embeds [Ghostty](https://github.com/ghostty-org/ghostty) (libghostty) as the terminal engine and adds a vertical tab sidebar, tab groups, split panes, first-class tabs for AI coding agents, a session history, file viewers and a command-line client. It uses native AppKit and has no Electron or web view in its interface.

## Screenshots

Screenshots will be added here.

## Features

| Area | Description |
|---|---|
| Vertical tabs | Sidebar with reorder, rename in place, close, activity badges, per-tab icon and colour. |
| Groups | Tabs can be grouped, named, coloured, folded and unfolded. |
| Splits | Horizontal and vertical splits with draggable dividers and pane zoom. |
| Agent tabs | Start and resume Claude and Kiro sessions in a tab. An agent bar shows state and usage. |
| History | Lists past Claude and Kiro sessions, with search and resume. Sub-agent sessions are hidden. |
| Boards | Tiled layouts of tabs and files, with sections, undo and redo. |
| File viewers | Code with syntax colours, Markdown, CSV and TSV, JSON tree, notebooks, Mermaid diagrams, HTML, images, PDF, media and a hex view. |
| Themes | Uses Ghostty themes, with a theme picker and sidebar colours derived from the terminal theme. |
| Notifications | Alerts for finished or waiting agents, with optional sound and Dock bounce. |
| `meow` CLI | Controls a running MeowTerm over a local socket (see below). |

## Requirements

- macOS 15 or later, Apple silicon.
- [Zig](https://ziglang.org/download/) 0.17.0 or later (`minimum_zig_version` in `build.zig.zon`; developed with 0.17.1).
- Xcode command line tools.
- Git and an internet connection for the first Ghostty build.

## Build

MeowTerm links a static library built from a pinned Ghostty commit. The embedding API of Ghostty is internal and unversioned, so the commit is fixed in `scripts/build-ghostty.sh` (`7c727a2563c0f343ba6fc9a026b9cd73ba69d9f3`).

```sh
# 1. Build and vendor libghostty (once; clones Ghostty into .ghostty-src, about 150 MB output)
scripts/build-ghostty.sh

# 2. Build the app
zig build

# 3. Open it
open zig-out/MeowTerm.app
```

`GHOSTTY_SRC=/path/to/clone` makes the script use an existing Ghostty clone. `zig build` produces an ad-hoc signed `zig-out/MeowTerm.app` and a `zig-out/bin/meow` symlink. `scripts/release.sh` builds the release disk image `dist/MeowTerm-<version>.dmg`; it is ad-hoc signed, not notarised. The version is set once, in `build.zig.zon`.

## Install

Download `MeowTerm-<version>.dmg` from the releases page and drag the app to Applications. The app is ad-hoc signed and not notarised. On macOS 15, open System Settings > Privacy & Security and choose Open Anyway for MeowTerm, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`.

## Configuration

The config file is `~/.config/meowterm/config`, or `$XDG_CONFIG_HOME/meowterm/config`. It uses `key = value` lines. Terminal settings are read from the normal Ghostty config. Edits are reloaded while the app runs (`meow reload` forces it).

Keys: `theme`, `sidebar-visible`, `sidebar-width`, `sidebar-position`, `sidebar-theme`, `tab-title`, `tab-numbering`, `new-tab-position`, `new-tab-cwd`, `close-confirm`, `welcome-at-launch`, `default-folder`, `font-family`, `restore-session`, `window-binding`, `panel-height`, `panel-visible`, `vertical-tabs`, `auto-save`, `keybind`, `group-colors`, the `notify-*` keys for sound and Dock bounce, the `agent-*` keys for launch modes, paths, restore behaviour and the agent bar, and the `history-*` keys. Most are also available in Settings.

## The meow CLI

`meow` is the same binary as `meowterm` under another name. Inside a MeowTerm tab it acts on that tab through `$MEOWTERM_TAB`.

```
meow ls [--json]
meow tab new|focus|close|rename|move|badge|icon|color
meow group new|add|remove|rename|color|icon|fold|unfold|ungroup
meow board new|ls|attach|detach|undo|redo|section
meow file PATH
meow agent claude|kiro [--resume ID] [--cwd D]
meow history [--json]
meow send [ID] TEXT [--enter]
meow theme ls|current|set NAME
meow notify TITLE [BODY]
meow events [--type T]
meow reload | open DIR | ping
```

Run `meow` without arguments for the full usage text.

## Project layout

| Path | Content |
|---|---|
| `src/app/` | Entry support: configuration, paths, notifications, crash log, logos |
| `src/ui/` | AppKit views, overlays, settings, `look.zig` (all UI constants), `render/` (file renderers) |
| `src/model/` | Pure data models and algorithms (workspace, panes, history, text, diff, Markdown) |
| `src/agent/` | Claude and Kiro session handling |
| `src/ghostty/` | Bridge to libghostty |
| `src/ipc/` | Socket server, client and protocol behind `meow` |
| `src/testing/` | Self-test driver and the E2E test mode |
| `scripts/` | Ghostty build, app bundle, disk image, E2E harness |
| `docs/` | Design document, reference notes, development notes |
| `assets/` | App icons, provider logos, bundled Mermaid |
| `vendor/ghostty/` | Pinned header and the built static library (library not committed) |

## Status

Early development (version 0.4.1; see [CHANGELOG.md](CHANGELOG.md)). The application works day to day on the author's machine; expect rough edges. Apple silicon and macOS 15 are the only tested targets.

## Documentation

- [Design document](docs/DESIGN.md)
- [Contributing](CONTRIBUTING.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## License

MIT. See [LICENSE](LICENSE). Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Acknowledgements

MeowTerm is built with [Ghostty](https://github.com/ghostty-org/ghostty) (libghostty), [Zig](https://ziglang.org) and [Mermaid](https://github.com/mermaid-js/mermaid). Licences are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
