# Roadmap P4: polish

Status: code written, plain `zig build` passes (normal app, not test-mode). Unit tests were written but `zig build test` has NOT run (this phase's test blocks, and those of P0 to P3, were never compiled: `zig build` skips them, so the first run may show typos). E2E has NOT run. No screenshots, no fake input, nothing committed. The app was built, a normal quit was sent, and `zig-out/MeowTerm.app` was opened once with `open` (see "Final step").

## Per improvement

| # | Improvement | Built | Files |
|---|---|---|---|
| 12 | Empty states that offer the next action | History's empty list now tells the cause and offers what fits. Causes: loading, archived (empty), deleted (empty), filtered (a search or filter hides everything), no agent ready (Claude and Kiro each not installed or switched off), nothing yet. A paw mark (new `draw.pawMark`, tertiary) sits over a 13 pt title and a two-line cause text. Buttons use the draw.button look: nothing yet gives "Start Claude" (or "Start Kiro" when only Kiro is ready; types the start command in the active tab and closes the panel) and "Agents settings" (opens Settings on Agents); no agent ready gives "Agents settings"; filtered gives "Clear search and filters". The panel's empty list is 148 pt tall (was 56) so the text and buttons fit. | `model/history.zig` (`EmptyCause`, `emptyCause`, `emptyTitle`, `emptyBody`, test), `ui/historyui.zig` (`emptyCause`, `emptyChips`, `drawEmpty`, click), `ui/history_layout.zig` (`empty_list_h`), `ui/draw.zig` (`pawMark`) |
| 18 | Label split panes | An 18 pt caption strip above each pane when the tab has two or more panes and is at least 320 pt tall (not on boards). Text: folder name, then the agent ("Claude", "Kiro") with its logo, else the running command (the terminal's title; a title that only repeats the folder or a path is left out). A file pane shows its file name. Tertiary 11 pt on the surface fill with a hairline under it; the active pane's caption has a 1.5 pt teal underline. A click on a caption focuses its pane. Captions follow title, folder and active-pane changes. New setting Settings > Tabs & Sidebar > Split panes > Pane captions: Off, Splits only (default), Always; changing it lays the windows out again. | `model/panecap.zig` (new, rules and tests), `ui/window.zig` (`CapState`, `placeCaption`, `fillCaption`, `refreshCaptions`, `capDraw`), `agent/manager.zig` (`providerOfPane`), `app/config.zig` (`PaneCaptions`, `pane-captions`), `model/settings.zig`, `ui/look.zig` (`split.caption_*`), `ui/settings.zig` |
| 11 | Settings: search, quiet selection, apply at once | Selected page was already the teal 16 percent pill (P0). Added: a "Search settings" field above the page list. From the first character the right side shows "Search results": every row of every page (Advanced included) whose title, note, card or key contains the query, grouped under its page name, with live controls. Clearing the field, or picking a page, returns. Controls already applied at once; the bottom bar now shrinks to a status line ("Saved · <row>" after a change, "N changed on this page", else "All changes saved") with an Undo button that restores the row's previous value. Revert and Save show only while a theme preview waits (theme and shortcut capture keep Save, as specified). | `ui/settings.zig` (search field, `buildSearch`, `searchCb`, `barStatus`, `updateBar`, `rememberOld`, `cbUndo`), `model/settings.zig` (`matches`, test) |
| 22 | Settings: changed marker, reset one row | A 6 pt teal dot before the title of a row whose value differs from its default (the table's `default`), and a "Reset" button left of the control that removes the key (back to the default). The bar shows "N changed on this page" with a "Reset page" button (asks first). Action rows and the three approval-sound keys (they read as the alert keys when unset) have no marker. | `model/settings.zig` (`hasDefault`, `isChanged`, tests), `ui/settings.zig` (`changedMark`, `cbReset`, `cbResetPage`) |
| 10 | Workspace presets | "Save Workspace as Preset…" (File menu, command palette, rebindable action `save_preset`) asks for a name and stores the window: folder, groups, tab titles, icons, colours, pins, splits, each pane's folder, and which tabs run Claude or Kiro. Stored as plain JSON in `~/.config/meowterm/presets.json` (`$XDG_CONFIG_HOME/meowterm/presets.json` when set): same name replaces. A preset opens in a new window: from a "Presets" block on the Welcome window (up to four rows: name, "3 tabs · Claude") and from the command palette ("Open Preset: <name>", with the tab count as detail). Agent tabs start their agent when the shell shows a prompt (the restore rule of round S: type only once the screen shows text), with the Settings defaults. | `model/persist.zig` (`savePreset`, `removePreset`, `listPresets`, `openPreset`, window snapshot and restore split out of `serialize` and `parse`, test), `ui/presets.zig` (new), `ui/welcome.zig`, `ui/palette.zig`, `ui/keys.zig`, `ui/commands.zig`, `app/app.zig`, `app/paths.zig` (`presetsFile`), `agent/manager.zig` (`startInTab`) |

## New settings and keys

| Key | Default | Where |
|---|---|---|
| `pane-captions` | `splits` (off, splits, always) | Settings > Tabs & Sidebar > Split panes |
| `save_preset` | no shortcut | rebindable `keybind` action; File > Save Workspace as Preset…; palette |
| `presets.json` | file, none yet | `~/.config/meowterm/presets.json`; plain text, editable and shareable |

## P0 to P3 leftovers handled here

| Item | State |
|---|---|
| Paw mark in empty states (P1) | Done in the History empty list. |
| SF Rounded on Settings page titles and the Welcome title (P0, P1) | Done (`draw.roundedFont` is now public; the Welcome title uses `rounded_semibold`). |

## Leftovers across all phases

| Phase | Item | Why not done |
|---|---|---|
| P0 | Row hover 120 ms fade, panel appear animation | Motion work across every list; no roadmap item owns it. |
| P0 | Dark-only built-in theme, existing Ghostty-only users get MeowTerm | A decision for Rohit, unchanged. |
| P0 | `docs/design-system/option-b.html` not edited | Code matches its token table. |
| P1 | Cost pill (#4) | Neither CLI writes a cost into the session files MeowTerm reads. |
| P1 | Needs-you cue with "Detail in the sidebar" off; jump across windows | Kept as P1 left them. |
| P2 | Palette History list refreshes only at the next keystroke; titles only | As P2. |
| P2 | Pinned tab still closes with Cmd+W; no pin mark on the rail; no letter highlight in sidebar typing | As P2. |
| P3 | Continue last chat in a subfolder | Not done on purpose: Claude resumes a chat only from the folder it was started in, so offering a parent or child folder's chat would type a command that fails. |
| P3 | Persistent history index | 300 chats searched per query. |
| P3 | E2E driver indices for History rows and the launch strip | E2E untouched per the rules. |
| P4 | Settings: Reset shows always on a changed row | The spec says on hover and keyboard focus; a `shortcut:` comment in `changedMark` marks the limit. |
| P4 | Settings: "default is X" hint text under a changed row | Not added. |
| P4 | Empty sidebar of a new window (SID-01) | The spec's proposal covers History; the sidebar has no empty state. |
| P4 | Presets: open in the current window; delete or rename a preset in the UI | A preset opens in a new window (tab ids of a restored model would clash with the live window's). Edit or delete the entry in `presets.json`. |
| P4 | Panes: captions on board tabs | Boards keep their own tile headers. |

## Risks

| Item | Note |
|---|---|
| Pane captions | A split tab loses 18 pt of height per pane. If the terminal text of a pane looks cut at the top, check `layoutTab` in `ui/window.zig` (`cap_h`). Hidden under 320 pt tab height. |
| Settings search | Results are built from the table each keystroke (about 70 rows at most), after the keystroke returns. Controls in the results page write like those on a page. |
| Settings bar | Revert and Save are hidden unless a theme preview waits. The Appearance page's own status text still shows there. |
| Presets | A preset with an agent tab types the CLI start command (a billed CLI) in that tab once its shell shows a prompt. `persist.zig` was refactored (`snapWindow`, `buildWindow`): the session round-trip tests cover it, but they have not run. |
| Empty state | The panel's empty list is taller; the panel's maximum height still caps it. |
| Tests | New test blocks: `model/settings.zig` (2), `model/history.zig` (1), `model/panecap.zig` (2), `model/persist.zig` (1), `app/config.zig` (pane-captions line), `ui/history_layout.zig` (panel height with the empty list). None compiled or run. |

## Final step

| Step | Result |
|---|---|
| Normal build | `zig build` (no `-Dtest-mode`) passed; `zig-out/MeowTerm.app` rebuilt. |
| Quit | `osascript -e 'tell application "MeowTerm" to quit'` returned exit 0 with no error and no Save prompt. `pgrep` shows no MeowTerm process afterwards. A System Events query was refused (-10004), so a running copy could not be listed beforehand. |
| Open | `open /Users/rohit/Desktop/MeowTerm/zig-out/MeowTerm.app` once, rc 0. No input, no screenshots. |

## Hand-check list, P0 to P4, by screen

Not run: unit tests (some never compiled) and E2E. Every item below is a look at the screen.

**Whole app (P0, theme)**
1. Default theme is MeowTerm (teal Tuxedo). Switch to a light theme and Nord: only colours change.
2. Two floating cards (sidebar, content) have a soft shadow and a hairline edge.

**Sidebar and tabs (P1, P2, P3)**
3. An agent row is 54 pt: line 2 "Working · Nm · <tool> <file>"; three paw dots pulse while it works; a waiting agent shows an amber ring and "needs you".
4. Terminal rows end in the branch (grey) and a teal dot when tracked files changed; narrow sidebar hides the suffix.
5. Collapsed rail: agent state shows on the icon.
6. Sidebar focus (`Cmd+Opt+E`) then typing filters tabs; Escape clears.
7. Pin a tab: pinned marks, Cmd+W still closes it.

**Title row (P1, P2)**
8. Wide window: labels "Awake" and "History"; the bell lists recent events; `Cmd+Shift+U` jumps to a waiting agent.
9. Close a working agent tab: the question names the tab, the agent and how long it works; Keep is the default.

**Command palette (P2, P4)**
10. `Cmd+K`: Tabs, Actions, History sections; type `rel`. "Save Workspace as Preset" is in Actions; after saving one, "Open Preset: <name>" appears.

**Agent bar and launch strip (P1, P3)**
11. Meters turn amber at 70 percent and red at 90; the Snippets chip pastes a snippet without sending.
12. Shell tab with no agent: Claude and Kiro chips with chevrons, folder pill, teal "Continue: <title>".

**History (P3, P4)**
13. `Shift+Cmd+H`: two-line rows, chips (This folder, All, Claude, Kiro); search inside chats shows snippets in teal.
14. Empty list in a folder with no chats: paw, "No chats yet", cause line, "Start Claude" and "Agents settings". Type a word that matches nothing: "No chats match" with "Clear search and filters". With the agent chips set to a missing agent: same filtered text.
15. Archived and deleted views when empty: titles "No archived chats", "No deleted chats".

**Split panes (P4)**
16. Split a tab: each pane shows a caption (folder, command or agent logo and name); the active pane's caption has a teal underline; click a caption to focus its pane. Close the split: captions go. Settings > Tabs & Sidebar > Split panes: Off hides them, Always shows one on a single pane. Make the window under 320 pt tall: captions go.

**Right-click in a terminal (P3)**
17. Copy, Paste, Select All, Send selection to… with agent tabs and their state; `less` or `vim` still get the click.

**Settings (P0, P3, P4)**
18. Left list: a "Search settings" field above the pages. Type `sound`: results from Notifications and Agents under their page names. Clear: the page you were on returns.
19. Change a toggle: bottom line reads "Saved · <row title>" with Undo; Undo puts it back. A row off its default has a teal dot and a Reset button; Reset restores it. The bar reads "N changed on this page" with Reset page (asks first).
20. Appearance page: pick a theme, Revert and Save appear; after Save they go.
21. Page titles are SF Rounded.

**Welcome (P4)**
22. With a saved preset: a "Presets" block under Recent with name and "N tabs · Claude". Click: a new window with the saved tabs, groups and splits; agent tabs start their agent after the prompt shows. With none saved: no block.
23. File > Save Workspace as Preset…: name prompt; save twice with one name: one entry in `~/.config/meowterm/presets.json`.

Skipped or unchecked: nothing launched or seen on screen, no unit tests or E2E run. Risks: the bottom-bar and pane-caption layouts, the Welcome height with presets and the preset window restore are unverified visually.
