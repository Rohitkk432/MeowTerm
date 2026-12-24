<!-- Sample C: a middle ground, with badges and a feature table. Paths start with "/" so they resolve from the repository root. -->
<p align="center"><img src="docs/images/icon-512.png" width="96" alt="MeowTerm icon"></p>
<h1 align="center">MeowTerm</h1>
<p align="center">Run Claude, Kiro and Codex side by side in a native macOS terminal built on Ghostty.</p>

<p align="center"><a href="https://meowterm.vercel.app"><b>Website</b></a> &middot; <a href="https://github.com/Rohitkk432/MeowTerm/releases/latest"><b>Download</b></a></p>

<p align="center">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License: MIT"></a>
<img src="https://img.shields.io/badge/platform-macOS%2015%2B-lightgrey" alt="Platform: macOS 15 or later">
<img src="https://img.shields.io/badge/architecture-Apple%20silicon-lightgrey" alt="Architecture: Apple silicon">
<img src="https://img.shields.io/badge/language-Zig-orange" alt="Language: Zig">
<a href="CHANGELOG.md"><img src="https://img.shields.io/badge/version-0.9.0-green" alt="Version 0.9.0"></a>
<a href="https://meowterm.vercel.app"><img src="https://img.shields.io/badge/website-meowterm.vercel.app-6dbfb1" alt="MeowTerm website"></a>
<a href="https://github.com/Rohitkk432/MeowTerm/releases/latest"><img src="https://img.shields.io/badge/download-latest%20release-6dbfb1" alt="Download the latest release"></a>
</p>

<p align="center"><img src="docs/images/hero.png" width="820" alt="A MeowTerm window with Claude Code in the left pane and Kiro in the right pane, a sidebar of agent tabs marked Working or Idle, the History panel behind it and a usage notch with rings for Claude, Codex and Kiro."></p>

<table>
<tr>
<td><img src="docs/images/history-list.webp" alt="The History panel listing Claude and Kiro sessions grouped by folder."><br><sub>Every agent session in one History</sub></td>
<td><img src="docs/images/history-resume.webp" alt="Claude Code showing Resumed session in a new tab."><br><sub>Resume any session in one click</sub></td>
</tr>
<tr>
<td><img src="docs/images/agent-claude-working.webp" alt="Claude Code working, with model and context meter in the agent bar."><br><sub>Claude working</sub></td>
<td><img src="docs/images/agent-needs-you.webp" alt="A Claude approval request with the tab marked needs you."><br><sub>See which agent needs you</sub></td>
</tr>
</table>

<sub>Demo data. Agent output is a scripted replay; the MeowTerm interface is real.</sub>

MeowTerm is a terminal workspace for macOS, written in Zig on AppKit. It embeds Ghostty's libghostty as its engine, reads your Ghostty configuration, and adds the tools you need when several coding agents run at once.

## Why MeowTerm

| | |
|---|---|
| **Native and fast** | Zig and AppKit. No Electron. The terminal is drawn by libghostty. |
| **The real Ghostty engine** | Stock libghostty, pinned to one Ghostty commit. Rendering, speed and correctness are Ghostty's. |
| **Your Ghostty setup** | Loads `~/.config/ghostty/config` and its `config-file` includes through libghostty. Nothing to migrate. |
| **Customisable** | Four themes with a dark and a light half, a theme picker and builder, five switchable looks for tabs and the agent bar, four app icons plus your own, per-agent options, trusted folders. |
| **Built for agents** | Agent bar, usage rings, sign-in status, history, notifications, logs, permissions, signed updater. |

## Ghostty gives you / MeowTerm adds

| Ghostty gives you | MeowTerm adds |
|---|---|
| A complete terminal emulator | Vertical tabs, groups, splits and boards |
| GPU rendering and shell integration | An agent bar and usage notch for Claude, Codex and Kiro |
| Your config, keybinds and themes | Session history, notifications and sign-in chips |
| The theme library | Viewers, a theme builder, custom icons, logs and a `meow` CLI |

## Features

| Area | What you get |
|---|---|
| Usage | The plan usage of the open agent in the title row. Click it for each limit, its reset time and your other logins. |
| Agents | Start and resume Claude, Codex and Kiro. Codex is off until enabled. Kiro's usage ring is off by default. |
| History | Past Claude and Kiro sessions with search and resume. Sub-agent sessions are hidden. |
| Tabs | Sidebar with rename, icon, colour, badges, groups, pinned tabs and a command palette. |
| Splits and boards | Draggable splits, pane zoom, tiled boards with undo and redo, saved workspace presets. |
| Viewers | Code, Markdown, CSV and TSV, JSON tree, notebooks, Mermaid, HTML, images, PDF, media, hex. |
| System | Sidebar box with CPU, memory, disk and network. Keep Mac awake in the title row, with a lid-closed option. |
| Safety | Trusted folders per agent, a Permissions page, logs without secrets or message text. |
| Updates | Checks GitHub releases and verifies a SHA-256 checksum and an Ed25519 signature. |

## Screenshots

<table>
<tr>
<td><img src="docs/images/shot-splits.png" alt="Split panes with a git log and a test run, and a coloured tab group in the sidebar."></td>
<td><img src="docs/images/agent-split.webp" alt="Claude Code and Kiro side by side in split panes."></td>
</tr>
<tr>
<td><img src="docs/images/shot-markdown.png" alt="A Markdown guide rendered in a MeowTerm tab."></td>
<td><img src="docs/images/shot-diagram.png" alt="A Mermaid diagram in a MeowTerm tab."></td>
</tr>
<tr>
<td><img src="docs/images/shot-settings-appearance.png" alt="The Appearance settings page with themes and app icons."></td>
<td><img src="docs/images/shot-theme-latte.png" alt="MeowTerm in the Catppuccin Latte theme."></td>
</tr>
</table>

## Install

Visit the [MeowTerm website](https://meowterm.vercel.app) for screenshots. Download `MeowTerm-<version>.dmg` from the [latest release](https://github.com/Rohitkk432/MeowTerm/releases/latest) and drag the app to Applications. The app is ad-hoc signed and not notarised. Choose Open Anyway in System Settings, then Privacy & Security, or run:

```sh
xattr -dr com.apple.quarantine /Applications/MeowTerm.app
```

Requires macOS 15 or later on Apple silicon. Build steps are in the [build section](CONTRIBUTING.md) in the contributing guide.

## Configuration

MeowTerm reads your Ghostty config for terminal settings. Its own file is `~/.config/meowterm/config` (or `$XDG_CONFIG_HOME/meowterm/config`), with `key = value` lines. Most keys are also in Settings, and edits reload while the app runs.

## Status and licence

Early software, version 0.9.0. Apple silicon and macOS 15 are the only tested targets. See the [changelog](CHANGELOG.md).

Released under the [MIT licence](LICENSE). MeowTerm is built on [Ghostty](https://ghostty.org) (libghostty), [Zig](https://ziglang.org) and [Mermaid](https://github.com/mermaid-js/mermaid); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
