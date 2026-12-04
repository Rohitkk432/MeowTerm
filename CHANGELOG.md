# Changelog

All notable changes to MeowTerm are recorded here. The version is set in `build.zig.zon`.

## 0.2.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised: on first launch, right click the app and choose Open, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`.

### Added

- Tuxedo skin and a built-in MeowTerm theme (teal) as the default look. Other themes change colours only.
- Agent signals: a needs-you cue on tabs and a command to jump to the next waiting agent.
- Command palette.
- Pinned tabs and keyboard control of the sidebar.
- History: search, two-line rows and filter chips, with search inside chats.
- Agent launch strip with chevron menus and a Continue action.
- Git branch, change state and pull request on terminal rows.
- Captions on split panes.
- Settings: search, markers for changed values, and reset.
- Workspace presets: save and restore a layout from the File menu or the palette.
- Per-agent launch defaults in Settings.
- App icon picker.

### Changed

- Kiro sub-agent sessions are filtered out of History.

### Removed

- The file explorer.

## 0.1.0

First tagged release. Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised: on first launch, right click the app and choose Open, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`.

### Added

- Terminal workspace embedding Ghostty (libghostty) with a native AppKit interface.
- Vertical tab sidebar with reorder, in-place rename, activity badges, and per-tab icon and colour.
- Tab groups that can be named, coloured, folded and unfolded.
- Horizontal and vertical splits with draggable dividers and pane zoom.
- Agent tabs for Claude and Kiro, with an agent bar showing state and usage, and per-agent launch defaults in Settings.
- Session history for Claude and Kiro with search and resume. Sub-agent sessions are hidden.
- Boards: tiled layouts of tabs and files with sections, undo and redo.
- File viewers: syntax-coloured code, Markdown, CSV and TSV, JSON tree, notebooks, Mermaid diagrams, HTML, images, PDF, media and a hex view.
- Ghostty themes with a theme picker and sidebar colours derived from the terminal theme.
- Notifications for finished or waiting agents, with optional sound and Dock bounce.
- The `meow` command-line client, which controls a running MeowTerm over a local socket.
- Four selectable app icons; the default is the tuxedo cat in teal.
- Session restore, live configuration reload and key rebinding.
