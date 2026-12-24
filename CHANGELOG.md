# Changelog

All notable changes to MeowTerm are recorded here. The version is set in `build.zig.zon`.

## 0.9.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates (from 0.9.0 on: Settings > About).

### Added

- Settings > Customizability: five looks you can switch, each with a preview. Sidebar rows (two lines, one line, icons), the state on the tile (shape, dot, at the end), a tab that needs you (tint, edge, mark only), the open top tab (pill, underline, joined) and the agent bar (slim, text only, roomy).
- Four built-in themes, each with a dark and a light half: Midnight Ink (the default), Tuxedo, Apricot and Merle. The new `theme-mode` setting follows macOS or keeps one half.
- A five-step first run. The first step is a small demo you can play: Claude asks, you open its tab and answer.
- Settings > Plugins shows every claude-multi login with its state and usage, and walks through installing it, adding a login, signing in, moving a chat and removing it. Removing a login asks you to type its name; its chats stay.
- Settings > Shortcuts finds a shortcut by its name or by pressing its keys.
- ⌘B switches the sidebar between icons and rows.
- Phone page: a waiting session shows its question with Allow, Deny and Open on the Sessions list, and the numbered answers above the keyboard. The page uses the colours of the Mac's theme.
- Sounds and one Dock bounce when an agent asks for approval. Settings > Notifications turns them off.
- Keyboard focus, VoiceOver names and the Increase Contrast setting work in the sidebar, menus, dialogs, Settings, the first run and the phone card.

### Changed

- Settings has eleven pages, a search over all of them, an Advanced part per page and Reset on every row you changed. It can be used with the keyboard alone.
- The title row has usage, History, notifications, Keep Mac awake and Settings as icons at its right end. More holds the tab layout, the phone remote and the shortcuts, and takes the icons a narrow window has no room for.
- CPU and memory stay at the bottom left of the sidebar. In the icon sidebar they are one icon; hovering either opens the System usage card.
- History is one panel with the chats by project and the chosen chat beside them.
- The command palette lists the agents that need you first.
- Usage is a popover under its pill with the limits of each login, in place of a window with a breakdown by project.
- Sidebar tabs and top tabs are two separate layouts. With top tabs there is no sidebar.
- Renaming a tab makes it wider, so the whole name can be read while you type.
- Agent state is written in words and drawn as a shape, so it does not depend on colour alone.
- Menus, dialogs and popovers share one shape, one set of widths and shorter wording.
- Phone remote setup is one list of five steps with one step open at a time. It says "2 of 5 done" until a phone is paired; before, it could say "ready" with no phone.
- Older keys still choose the matching look until you pick one: `sidebar-collapsed`, `calm-rows`, `calm-agent-bar` and `theme-follow-system`.
- Project headings belong to the one-line sidebar look. `sidebar-projects`, `popup-style` and the other switches of the old looks are accepted and change nothing.

### Fixed

- An agent that stops for a question in a hidden tab is marked within two seconds.
- History no longer waits for one slow agent. Each agent's list has a time limit and its own retry.
- Turning vertical tabs off removes the sidebar, and renaming works with top tabs.
- A tab keeps its Claude login when another login is added or removed, and shows the new login at once when a chat moves.
- MeowTerm follows macOS between light and dark, and Increase Contrast, while it runs.
- An answer from the phone goes only to the question the phone showed.
- With a theme that follows macOS, the sidebar, menus and bars use the same half as the terminal.
- `meow send --enter` runs the line. Before, the shell showed it and waited for Return.
- An answer from the phone is typed as a key, not pasted, so a menu that ignores pasted text takes it.
- A Tailscale command that hangs is stopped together with the processes it started.

## 0.8.1

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates.

### Added

- Phone page: scroll up to read the output above the Mac's screen. The page stands still while you read, and a button takes you back to the newest output.
- Phone page: in a program that scrolls itself (it takes the mouse), a swipe scrolls it. This moves the view on the Mac too, and needs Input on for the phone.
- Phone page: web links can be tapped, also links behind a text and addresses cut over two rows. A `localhost` link opens through the Ports page's proxy.

### Fixed

- Phone page: a busy tab no longer loses taps and text selections.

## 0.8.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates.

### Added

- Remote Phone: a phone button in the title row and one setup card that checks Tailscale, signs in, links MeowTerm with Serve and pairs a phone by QR. A paired phone has full control.
- Phone page: bottom tabs (Sessions, Terminal, Devices), grouped sessions, New session, the terminal theme colours, provider logos, Fit and Wrap, and Add to Home Screen.
- claude-multi tabs remember their account and resume with `claude-multi <name> --resume <id>` after a restart.

### Fixed

- Text typed on the phone is sent exactly as typed, with no `!` prefix.

## 0.7.1

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates.

### Added

- Settings > Plugins tab: a list with a detail pane, a settings sheet per plugin, and Hide, with a Show hidden plugins link to bring them back.
- `claude-multi` is a built-in plugin. Its install card shows the exact path it will copy to before you confirm.
- "Continue this chat with another account" and "Open this chat with another account" entries in the sidebar row menu, tab strip menu, agent bar chip menu, and in History (row hover action and detail pane). On by default, each with its own setting.
- A flat popup family with less rounded corners for menus, cards and popovers. The Popup style setting (`popup-style`) switches back to the classic look.

### Notes

- This DMG includes the `claude-multi` binary (universal, arm64 and x86_64). It is copied to `~/.local/bin` only after you confirm in Settings > Plugins.

## 0.7.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates.

### Added

- Redesign: calm two-line sidebar rows, a terminal card inset from the window edge with a tone shift behind it, a one-line title row (name on the left, folder in grey on the right), and a merged agent bar with three facts.
- Midnight Ink is the default colour scheme. Themes you chose yourself are not changed.
- In-app rename, confirmation cards with a danger button, context menus with icons and shortcuts, themed pill buttons, switches and fields, and overlay scrollers.
- Brand tile icons for agents, smaller usage cards, and a System usage badge (CPU and memory) with its hover card in the sidebar footer.
- Claude accounts are visible everywhere: agent bar, usage, sidebar rows, History, palette and inbox. Move Session to Account continues an existing Claude session under another login, and Switch Account changes the account of a tab. Each is a separate setting.
- History popover, 680 points wide, with a detail pane, created and updated times, grouping by folder, agent and login chips, hover actions, and an empty state for each agent.

### Changed

- The bottom status bar is removed and no longer reserves space.

### Notes

- `claude-multi` is not included in the 0.7.0 DMG. Redistribution of that binary is not yet cleared with its owner. Without it the Settings card offers no Install button, and accounts are found when `claude-multi` is already installed.

## 0.6.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install this update from Settings > Updates.

### Added

- Compact sidebar rows grouped by project and host, a fixed status order, a stronger status dot with a left bar, and a single selection pill.
- Bottom status bar with built-in segments that can be switched on individually, a status dot in the pane header, a merged agent bar with inline usage, and state shown on command palette rows.
- Usage window and per-account usage, with a health table per agent.
- Multiple Claude logins through `claude-multi`: an accounts manager in Settings > Agents > Claude (masked email, sign-in state, last use), a name chip on the sidebar, agent bar and History, a "New Claude tab as..." submenu, tabs that run `claude-multi <name>`, and a "borrowed" badge with a tooltip that states the rules. The notch stays compact and shows your own Claude; other accounts show on hover.
- Listening ports in the status bar and in a tooltip, and sub-agent dots after the tab name.
- Dim unfocused panes, a fading focus outline, and a resize mode with a status bar hint.
- Drop-down terminal with a global hotkey (off by default).
- Checklist card in the Welcome window, scoped palette with chips and prefixes, a toast stack with Jump, and muting a single tab.
- Settings search field, one theme for light and one for dark, and tabs that follow the agent task title unless renamed.
- Jump to previous and next prompt (off by default), one button that installs the skill and the start hook (off by default), and a webhook on needs-you and done events (off by default; you enter an https URL; the payload holds the state and the tab title only).
- Exit chip on a row and a banner for long runs.
- Welcome rework: one card, a permissions checklist with Grant all, a side panel beside the Welcome window, the Midnight ink palette, a staggered card entrance, an agent list with toggles, a Permissions health row in Settings, and a finish card with three things to try.

### Changed

- The notification permission is no longer requested at launch. It is requested once from the Welcome permissions step.
- Each new surface has its own setting.

### Notes

- `claude-multi` integration: the app can bundle a `claude-multi` binary and offer to copy it to `~/.local/bin` after confirmation. Redistribution of that binary is not yet cleared with its owner, so the 0.6.0 DMG does not include it. Without it the Settings card offers no Install button, and accounts are found when `claude-multi` is already installed.

## 0.5.2

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Added

- Agents Inbox (Opt+Cmd+U): a view of the agents that need you.
- Title-row count of agents that are working and agents that need you.
- Socket commands `meow status` and `meow resume`. `meow resume` asks for confirmation the first time it runs a given command.
- Sidebar rows show the program icon. Optional project headings group rows by git project.
- Split pane header.
- Plan names in the usage cards, shown only when a real source reports them.
- Notification click jumps to the agent's pane. Agents post a banner when you are not looking at them.
- First-run welcome card for detected agents.

### Changed

- Light sidebar uses a single selection pill.
- Row glide between groups and a pulse on the title-row count. Both are off under Reduce Motion.

### Fixed

- Crash in History for Codex sessions.
- History empty-state and loader display.

## 0.5.1

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Changed

- Configuration keys for quit confirmation, memory guard, update mode, update interval, update prereleases and verbose logging are now read from the config file (they were reported as unknown keys). A value already present in an existing file takes effect at the next launch.

### Fixed

- Check for updates reads the release list and picks the highest version instead of relying on GitHub's "Latest" flag. It prefers the highest release that has the disk image, checksum and signature. Drafts are skipped, and pre-releases unless the setting allows them. Signature and checksum checks are unchanged.
- Opening Settings > Permissions no longer rebuilds the page in a loop that grew memory.
- Memory no longer grows each time a popover, menu, tooltip or dialog is opened and closed.
- Closing the Settings window while the theme builder is open restores the previous theme and removes the temporary preview file.
- Lower CPU while an agent works or sits idle: transcript and session files of Claude, Kiro and Codex are read off the main thread.

## 0.5.0

Apple silicon, macOS 15 or later. The app is ad-hoc signed and not notarised. Version 0.3.0 and later install updates from Settings > Updates.

### Added

- Usage notch and cards: a dark pill at the right end of the agent bar with one ring per agent that is switched on. Hovering a ring opens a card with each limit window, its reset time and the share used. A click on a ring asks for a fresh reading.
- Kiro usage ring (off by default, because the reading runs a headless `kiro-cli chat /usage`, which can spend credits).
- Sidebar system box: CPU, memory, disk and network rates, with a gauge icon and popover when the sidebar is collapsed.
- Codex support as an agent kind (off by default), with its own usage ring and sign-in chip.
- Account chips beside the title-row buttons that show each agent's sign-in state. Each chip opens a compact account window, with Sign in shown only when the agent is signed out. The sign-in runs the agent's own login command in a terminal tab.
- Settings > Agents: one collapsible section per agent, with its logo, status line and on/off switch. The fold state is saved.
- Settings > Permissions: the macOS permissions MeowTerm uses and their current state.
- Trusted folders: a Settings card with per-agent trust status, Add and Remove, and a Trust this folder offer when an agent is launched or resumed.
- Theme builder (Settings > Appearance > Custom): create, edit, duplicate and delete custom colour themes. Themes are saved in `~/.config/meowterm/themes`.
- Custom app icons: add your own PNG, JPEG or ICNS picture as the Dock icon.
- Persistent logs in `~/Library/Logs/MeowTerm` (rotated at 2 MB, three files kept; no secrets, tokens, message text or full URLs). Settings > General > Advanced has Open log folder and Verbose logging.
- Developer build: `zig build -Ddev=true --prefix zig-out-dev` makes MeowTerm Dev, a separate app with its own bundle id, data folders, log and control socket, so it runs beside the installed MeowTerm.

### Changed

- Agents, tabs and chips are no longer limited in number. Starting an agent under memory pressure adds a note to the notifications centre instead of blocking.

### Fixed

- Claude Code's `<synthetic>` placeholder no longer appears as the model in the agent bar.
- Dialogs drew behind Settings pages that were opened after the dialog host was created.

### Removed

- The Artifacts tab introduced in 0.4.0 (top-bar button, Cmd+Shift+A, View menu entry, palette entries and its Settings rows) is not part of this release. Old config keys for it are accepted and ignored. Nothing under `~/Library/Application Support/MeowTerm` or `~/.kiro` is deleted.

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
