# Changelog

All notable changes to MeowTerm are recorded here. The version is set in `build.zig.zon`.

## 0.4.2

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Added

- Terminal drops: dropping a file onto a terminal types its path at the prompt. Dropped links and text are typed in as well. Contributed by Keshav Malik (pull request #2).

### Fixed

- Claude usage meters did not show a number when the app was started from the Finder and `claude` was on the PATH only through `.zshrc`. The usage probe now uses the interactive login shell's PATH, followed by the usual install folders. Contributed by Keshav Malik (pull request #2).

## 0.4.1

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Added

- Awake button: a Lid Closed option keeps the Mac awake with the lid closed. Contributed by aviralsharmaa (pull request #1).

## 0.4.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Added

- Artifacts organizer (Cmd+Shift+A, or the grid button beside Settings): indexes Claude and Kiro artifacts, including web artifacts, with search, one sort and filter control, thumbnail previews, folders (move, copy, paste), and an in-app viewer. A setting chooses whether an artifact opens in a new tab, a new window or the current tab.
- Memory guard: reads the Mac's memory pressure and holds back new background work (such as artifact scanning) while memory is low. It never stops or limits a running process.
- History: chats are grouped.

### Fixed

- Artifacts failed to open because the viewer's network-block rule used a pattern WebKit does not support. The rule is now split per scheme and the viewer still blocks all network access.
- The Artifacts tab title was struck through.

## 0.3.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised: On macOS 15, open System Settings > Privacy & Security and choose Open Anyway for MeowTerm, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`. Version 0.2.0 has no updater, so install this version by hand once; later versions can be installed by the app.

### Added

- Roadmap phases P0 to P4: the remaining interface, launch and context, and polish work.
- Downloads indicator: a pill at the bottom left of each window with a list of active downloads (size, progress, speed, remaining time, cancel and retry).
- Signed auto-updater: checks GitHub releases, verifies the SHA-256 checksum and an Ed25519 signature, and installs on restart. Settings has a new Updates page (mode, interval, pre-releases, Check Now) and the MeowTerm menu has Check for Updates.
- Quit confirmation on Cmd+Q, with a Don't ask again option (Settings > General > Closing).

### Changed

- Fetching a group icon from a link now goes through the download manager.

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
