# Kore look, settings and parity status for MeowTerm

Read-only audit, written 2026-12-01 (about 18:30 IST). Nothing was run: Kore was not launched and no screenshots were taken (Rohit's instruction, because launching Kore takes focus and moves the cursor). Every value below comes from reading source. "Inferred" marks anything that was not read in full.

Paths: Kore paths are relative to `<kore>/Sources/KoreUI` unless they start with `/`. MeowTerm paths are relative to `<repo>/src`. Another chat is editing MeowTerm during this audit (`look.zig`, `ui/draw.zig` and `ui/sidebar.zig` changed while this was written), so MeowTerm line numbers are as of 18:15 and can drift by a few lines. Function names are stable.

Scope change received during the audit (Rohit, one-to-one): rows earlier "dropped by decision" are IN scope. Each now has a MeowTerm design and a phase in section 1.3.

Contents: 1 Parity status, 2 Settings window, 3 UI look tokens. Section 3.4 is the change list to apply to `look.zig` and `ui/sidebar.zig`.

---

## 1. Parity status

### 1.1 Status of every row in KORE-PARITY.md

Status words: **built** (works in the code today), **partial** (works with a stated gap), **planned N** (not in code, phase N), **was dropped, now in scope** (see 1.3), **out** (chat or agent only, stays out), **n/a** (a statement about Kore, not a feature).

Phase numbers follow DESIGN.md section 10 plus the moves in KORE-PARITY section 6. Phase 3 is being built by another chat right now, so "partial (Phase 3 running)" means the code exists but its own check in `docs/evidence/phase3-results.txt` still showed FAIL lines at the last read.

#### Theme and appearance

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| A1 | Appearance page with theme cards, search, Current card | partial (Phase 3 running) | Picker is its own window, not a settings page: `ui/themes.zig:221` `show`, sizes in `look.zig` `picker`. The settings window is Phase 5. |
| A2 | Theme list, user folder first, then Ghostty resources | built | `ui/themes.zig:57` `loadList`; evidence says the picker lists at least 800 themes. |
| A3 | Apply live without editing the user's Ghostty file | partial (Phase 3 running) | `ui/themes.zig:125` `preview` writes `theme-preview.conf`; `ghostty/runtime.zig:73` writes the override line. Check "preview Nord again" and "Save" FAILED at 18:05. |
| A4 | Preview, Save, Revert | partial (Phase 3 running) | `ui/themes.zig:307` `saveNow`. Save writing `theme = Nord` FAILED in `phase3-results.txt`. No `meow theme` CLI (Phase 4). |
| A5 | Sidebar colors derived from the theme | built | `ui/theme.zig:75-100` `Palette.derive`, unit tested at `theme.zig:104`; read back from the config at `ghostty/runtime.zig:163` `window.palette = themePalette()`. |
| A6 | Group colors from the theme | built | `ui/theme.zig:81` the `group` array; same table as Kore `Settings/Appearance.swift:64-82`. |
| A7 | Light and dark follow macOS (`theme = light:A,dark:B`) | built | `ghostty/runtime.zig:171` `ghostty_app_set_color_scheme`; window appearance in `ui/window.zig:279` `refreshTheme`. Picker pair UI is Phase 5. |
| A8 | No cursor or selection override | built | Nothing overrides them; Ghostty's theme values apply. |
| A9 | One theme-changed call on the main thread | built | `ui/window.zig:279` `refreshTheme`. |
| A10 | Restore Defaults | planned 5 | Not in code. |

#### Sidebar and tabs

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| T1 | Sidebar on and off, View menu | built | `ui/commands.zig:239` `toggleSidebar`; `app.zig:174` menu item; key in `ui/keys.zig` (`toggle_sidebar`). |
| T2 | Width 160 to 360, default 220, drag handle | built | `look.zig` `sidebar`; `ui/window.zig:383-392` constrain min and max. No slider (settings window, Phase 5). |
| T3 | Collapsed icon-only mode | built, width differs | `ui/commands.zig:245` `toggleCollapsed`; width is 44, Kore is 52 (3.4 row 2). |
| T4 | Rows, 30 pt, active fill, hover fill, close button | partial | `ui/sidebar.zig:153-215` `drawRect`. Fills, pitch, radius, fonts and close glyph differ (3.4). |
| T5 | Tab title modes | built | `model/workspace.zig:186` `displayTitle`; key `tab-title` at `config.zig:94`. |
| T6 | Rename, inline, focus returns | built | `ui/sidebar.zig:628` `beginRename`; focus via `ui/focus.zig`. |
| T7 | Tab context menu | partial | `ui/sidebar.zig:485` `buildMenu`: Rename, Tab Icon, Tab Colour, New Group, Add to Group, Remove from Group, Close Tab. Missing: Duplicate in same cwd. It is an NSMenu, Kore draws its own (3.3, item 9). |
| T8 | Go to tab, next and previous | built | `ui/commands.zig:219` `cycle`, `:223` `gotoNumber`; keys `ui/keys.zig`. |
| T9 | Move tab up and down | built | `ui/commands.zig:227` `moveBy`; `model/workspace.zig:597`. |
| T10 | Drag to reorder, 4 pt, drop line, haptic | built | `ui/sidebar.zig:293` `mouseDragged`, `:314` `updateDrag`, `:347` `tick`; arithmetic in `ui/geometry.zig:12` `targetAt`. |
| T11 | Hold 300 ms to group | built | `ui/sidebar.zig:336` `dwellFired`; `model/workspace.zig:436` `groupOnto`. |
| T12 | New tab, position and cwd keys | built | `ui/commands.zig:114` `newTab`; keys at `config.zig:98` and `:100`. |
| T13 | Close, close window, reopen (20 kept) | built | `ui/commands.zig:192` `closeTabUser`, `:214` `reopen`; `model/workspace.zig:328` `reopen`. |
| T14 | Close selects the right neighbour | built | `model/workspace.zig:290` `closeTab`; unit tested. |
| T15 | Quit and close confirmation | built | `ui/commands.zig:168-205`, `app.zig:93` `shouldTerminate`, `ghostty/surface_view.zig:40`. The real NSAlert was not shown in checks (phase-2 report). |

#### Groups

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| G1 | Group fields, 8 colours, new group takes first unused | built | `model/workspace.zig:659` `adoptGroup`, `:500` `setGroupColor`. `group-colors` key is parsed (`config.zig:118`); not confirmed to apply. |
| G2 | Group header, left line on members | partial | `ui/sidebar.zig:170-185` header, `:192` line. Look differs (3.4 rows 11-12). |
| G3 | Fold rules | built | `model/workspace.zig:488` `setFolded`; unit tested. |
| G4 | Group popup (name, colours, New tab, Ungroup, Close group) | partial | Menu plus inline editor, no popover: `ui/sidebar.zig:485` `buildMenu`, `:628` `beginRename`. Popover is planned 5. |
| G5 | Group icon: emoji, image from file, image from link | partial | Emoji only: `ui/sidebar.zig:41` presets, `:579` "Other…". File image planned 5; link image was dropped, now in scope (1.3 row R8). |
| G6 | Whole-group drag in the sidebar | built | `model/workspace.zig:408` `moveGroup`; header drag only unit tested, not run on screen (phase-2 report). |
| G7 | Group operations | built | `model/workspace.zig:436-511`. CLI part planned 4. |

#### Tab looks

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| L1 | Per-tab emoji, 12 presets | partial | `ui/sidebar.zig:41`. The 12 presets differ from Kore's (3.4 row 27). |
| L2 | Per-tab colour | built | `model/workspace.zig:236` `setColor`. |
| L3 | Default icon per foreground command | planned 5, optional | Not in code. |
| L4 | Looks stored with the tab | built | `model/persist.zig:82` `serialize`; `ui/session.zig:22`. |

#### Keyboard, menus, shortcuts

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| K1 | Menu bar | partial | `app.zig:136` `buildMenu`: MeowTerm, File, Edit, View, Window. Missing: Open Folder…, Zoom In, Zoom Out, Actual Size, the Terminal menu, Settings… (it has Themes… at Cmd+, instead). |
| K2 | Key resolution order | built | `ghostty/surface_view.zig:389` `ghostty_surface_key_is_binding`; table in `ui/keys.zig:173` `lookup`. |
| K3 | One key table | built | `ui/keys.zig:107-143`; `keybind` lines rebuild it (`config.zig:112`). |
| K4 | Shortcuts page | planned 5 | Not in code. |
| K5 | Settings opens from a shortcut and a cog | planned 5 | Cmd+, currently opens the theme picker (`app.zig:144`). |
| K6 | Open Folder…, New Window | partial | New Window built (`ui/commands.zig:127`). Open Folder… not built (1.3, R1). |

#### Notifications

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| N1 | Sound picker, 10 names | partial | Keys `notify-sound` at `config.zig:104`; play at `notify.zig:25`. Config only, no picker UI (Phase 5). Single sound, not per event. |
| N2 | Dock bounce | partial | `notify.zig:33`, key `notify-dock-bounce` `config.zig:106`. Single toggle, not per event. |
| N3 | Per-event cards | planned 5 | Not in code. |
| N4 | macOS banners | partial | `notify.zig:86` `setup`. Blocked by the macOS notification permission (phase-1 and phase-2 reports). |
| N5 | Badge for activity in a background tab | built | `ui/commands.zig:254` `activity`; dot drawn at `ui/sidebar.zig:210`. |

#### Terminal surface

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| X1 | Real libghostty surface | built | `ghostty/surface_view.zig`. |
| X2 | Shell exit closes the tab | built | `ui/commands.zig:210` `closeExited`; not run in a check. |
| X3 | Agent CLI inside a terminal | out | Chat or agent only. |
| X4 | Bottom terminal panel | was dropped, now in scope | 1.3, R3. |
| X5 | Read the user's Ghostty config | built | `ghostty/runtime.zig:126` and following; evidence `phase3-ghostty-config.txt`. |

#### Text, font, zoom

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| Z1 | Code font picker | planned 5 | Not in code. |
| Z2 | Whole-UI zoom, per display | was dropped, now in scope | 1.3, R4. Ghostty's own font-size keys still work through the Ghostty config. |
| Z3 | Relaunch button | n/a | Not needed (`ghostty_app_update_config` reaches every surface). |

#### Windows, app, session

| ID | Feature | Status | MeowTerm evidence |
| --- | --- | --- | --- |
| W1 | One window per folder | was dropped, now in scope | 1.3, R1. MeowTerm has plain windows (`ui/window.zig:490` `openFresh`, `:496` `open`). |
| W2 | `kore <folder>` and Dock drop | planned 4, in scope | 1.3, R1. |
| W3 | Welcome window, Dock menu | was dropped, now in scope | 1.3, R2. |
| W4 | Hidden title bar, 880 x 760, min 360 x 300 | partial | Standard title bar: `ui/window.zig:512` style mask 15. Min size matches (`look.zig` `window`). Default is 1100 x 700, Kore 880 x 760 (3.4 row 21). |
| W5 | Window frame autosave | partial | Frame saved in the session (`ui/window.zig:320` `save`); no `setFrameAutosaveName`. Fine for bug B10. |
| W6 | Reopen a closed window | planned 5 | Not in code. |
| W7 | Quit flushes persistence | built | `ui/session.zig:22` writes after every change. |
| W8 | Stay Awake | out | Exists for agent turns. |

#### IDE features (KORE-PARITY section 4)

| ID | Feature | Status |
| --- | --- | --- |
| I1 | Explorer sidebar | was dropped, now in scope: R5 |
| I2 | Project search, quick open, Go to Line | was dropped, now in scope: R5 |
| I3 | File tabs, code editor, save, 18 renderers | was dropped, now in scope: R5 |
| I4 | Reload Tab, Reload Window, Stop | out for chats. Cmd+R and Cmd+. stay with the shell unless a file tab has focus (R5) |

#### Out of scope (KORE-PARITY section 3), unchanged

| Area | Status |
| --- | --- |
| Chat view, composer, transcript, approvals | out, chat |
| Agent tabs and sub-agent map | out, agents |
| Providers, models, effort, modes, New Chats page, Agent Tabs page | out, providers |
| Accounts, logins, usage, plan limits | out |
| Chat History panel, import, fork, restore | out |
| Message buttons, chat style, full-width composer, copy on selection | out, chat |
| Auto-compact, vault checkpoint | out |
| Local link (companion control) | out; MeowTerm's socket (DESIGN section 7) replaces it |
| Stay Awake | out |
| Agent detection inside a terminal | out |
| Bottom terminal panel | now in scope (R3) |
| Board tabs | now in scope (R6) |

#### Kore bugs B1 to B14 (KORE-PARITY section 5)

| ID | MeowTerm status | Evidence |
| --- | --- | --- |
| B1 focus after click or rename | built | `ui/focus.zig` is the only caller of `makeFirstResponder:`; 30 of 30 focus checks (phase-2 report). |
| B2 flash on switch | built, not measured frame by frame | `ui/window.zig:146` `layoutTab`. |
| B3 drag selects the tab | built | `ui/sidebar.zig:293`, `:352`; unit test. |
| B4 drop spot after scroll | built | `ui/geometry.zig:12`; unit tests. |
| B5 group integrity | built | `model/workspace.zig:673` `check`. |
| B6 number keys with fold | built | `model/workspace.zig:579` `gotoNumber`. |
| B7 close picks neighbour | built | `model/workspace.zig:290`. |
| B8 quit keeps tabs | built | `ui/session.zig:22`. |
| B9 close asks for a running command | built | `ui/commands.zig:168-205`. |
| B10 frame autosave pile-up | built by design | One saved frame per window in `session.json`. |
| B11 Ctrl chords | built | `ui/keys.zig:173`. |
| B12 identical tabs, no rename | built | `model/workspace.zig:208` `setUserTitle`. |
| B13 theme switch flip | built | `ui/window.zig:279`. |
| B14 closing with an unsaved preview | partial (Phase 3 running) | Close without Save reverts (`phase3-results.txt`); no Save, Revert, Cancel prompt seen. |

### 1.2 Non-chat Kore features that KORE-PARITY.md missed

Found by reading `KoreApp.swift`, `FolderWindow.swift`, `WorkspaceView.swift`, `WelcomeView.swift`, `Settings/*`, `Shared/Kit/*` and `Shared/Theme/*`.

| # | Feature in Kore | Where | MeowTerm today | Proposed phase |
| --- | --- | --- | --- | --- |
| M1 | Title row, 40 pt, across the whole window with the traffic lights inset 82 pt (10 pt in full screen). It holds the tab strip (when vertical tabs are off), the New Tab button (`plus`) and the Settings cog (`gearshape`) at the trailing end. | `Shared/Theme/Metrics.swift:90-93`; `WorkspaceView.swift:414`, `:420`; `FolderWindow.swift:33-42` | Standard title bar; "+" lives in the sidebar strip. | 3 (look change, 3.4 row 22) |
| M2 | Hidden title bar window style, no title text. | `KoreApp.swift:38`, `:82` `.windowStyle(.hiddenTitleBar)` | Title shows the active tab title (`ui/window.zig:289` `updateTitle`). | 3 |
| M3 | Full screen: the title row moves down while the macOS title bar slides in, so it is never covered. | `WorkspaceView.swift:1995-2085` `TitleBar`; `FolderWindow.swift:194` | Not applicable until M1 is done. | with M1 |
| M4 | Double click on empty title-row space zooms the window; a double click on a tab is handled by the tab. | `WorkspaceView.swift:662-680` | Standard title bar does it. | with M1 |
| M5 | Horizontal tab strip (Kore's default): tabs 220 down to 90 wide, then first letters down to 72, then scroll with `»N` overflow list; groups as chips. | `Shared/Theme/Metrics.swift:101-122`; `WorkspaceView.swift:34-420`; DESIGN Q4 chose vertical only | Not built. | R7, optional |
| M6 | Group editing popover at 250 pt wide, anchored to the chip or header: name field (28 pt), 8 swatches (16 pt, ring 3), icon section, New tab in group, Ungroup, Close group (with confirm if work runs). | `TabGroupViews.swift:106-282`; `Shared/Theme/TabGroupTheme.swift:32-40` | Menu only. | 5 (already G4) |
| M7 | Kore draws its own context menu and picker menu in the window: 280 pt wide, 28 pt rows, 12 pt panel radius, hairline border, accent corner marks that draw in over 0.18 s, one selected row. | `Shared/Kit/OptionsMenu.swift:392` `koreContextMenu`, `:428`; `Shared/Kit/CornerMarks.swift` | NSMenu. | 5, optional (3.3 item 9) |
| M8 | Corner marks: four 1.5 pt arcs at a popup's corners, arms up to 20 pt, in the accent. A signature of Kore's look. | `Shared/Kit/CornerMarks.swift:10`; `Shared/Theme/Metrics.swift:164-168`, `Stroke.cornerMark` `:188` | Not built. | 5 with M7 |
| M9 | Tooltips on every control (full tab title, "Close tab", "Close group and its tabs", "Expand tabs", "Settings (⌥⌘,)"). | `WorkspaceView.swift:974`, `:1295`, `:1700`, `:1901`; `Settings/SettingsView.swift:613` | None (phase-2 report). | 3 |
| M10 | Haptics: three patterns. `.alignment` on each new drop spot, `.levelChange` when the group dwell fires, `.generic` on a group drop. | `WorkspaceView.swift:1332-1357`, `:1413-1416` | One tick for all (`ui/sidebar.zig:347`). | 3 |
| M11 | Reduce Motion respected for row animation. All Kore motion is a 0.15 s fade. | `Shared/Theme/Motion.swift:5-14`; `WorkspaceView.swift:1247` | No animation. | 5 |
| M12 | Minimum click target 24 pt on small controls (close button 18 pt drawn, 24 pt hit). | `Shared/Theme/Metrics.swift:118`, `:123`; `WorkspaceView.swift:1694` | Close hit area is 34 pt wide, row tall. | 3 |
| M13 | Dock right-click menu "New Window"; folders dropped on the Dock icon open or focus their window. | `KoreApp.swift:134-140`, `:129-131` | Not built. | 4 (with R1) |
| M14 | Quit confirmation counts working chats and terminals. | `KoreApp.swift:95-118` | Built via Ghostty (`app.zig:93`). | built |
| M15 | Settings "Restore Defaults" with its alert text, keeping per-tab looks. | `Settings/SettingsView.swift:621-639`, `Settings/KoreSettings.swift:72-83` | Not built. | 5 (A10) |
| M16 | Settings footer "Save" bar with unsaved indicator and Cmd+S. | `Settings/SettingsView.swift:128-150` | Picker window has its own bar (`look.zig` `picker.bar_h`). | 5 |
| M17 | Per-display remembered zoom with Cmd+= Cmd+- Cmd+0 menu items. | `Shared/Theme/Zoom.swift:5-50`; `KoreApp.swift:60-64` | Not built. | R4 |
| M18 | `.help` on theme cards (theme name) and role swatches (role names). | `Settings/SettingsView.swift:208`, `:262` | Not built. | 3 |
| M19 | Keyboard on the Welcome window: Up and Down light a recent folder, Return opens it. | `WelcomeView.swift:111-135` | Not built. | R2 |
| M20 | App icon and brand mark: `<kore>/Resources/AppIcon.svg`, `AppIcon-small.svg`, `kore-transition.svg`. | `BrandMark.swift` | MeowTerm has no icon. | 5 |
| M21 | New Tab "preview" tabs (italic title, Keep Open) for files. | `WorkspaceView.swift:1613` | File tabs do not exist. | R5 |
| M22 | `Edit` menu items from SwiftUI defaults (Undo, Cut, Copy, Paste, Select All). | SwiftUI default (inferred; not read) | `app.zig:169` Edit menu exists. | built |

### 1.3 Rows dropped by decision, restored (all now in scope)

Each row has: Kore behaviour with source, MeowTerm design, config keys and files, phase. Phase order proposed: 3 (now) is Phase 3 follow-up work, 4, 5, 6. Rohit decides the order; the recommendation column says what to do first.

| ID | Row | Was | Recommendation |
| --- | --- | --- | --- |
| R1 | Folder windows (W1, W2, W6, Q1) | Plain windows | Phase 4, with the CLI |
| R2 | Welcome window and Dock menu (W3) | Not needed | Phase 5 |
| R3 | Bottom terminal panel (X4, Q2) | Out | Phase 4 |
| R4 | Whole-UI zoom per display (Z2, Q3) | Terminal font only | Phase 3 follow-up for the accessor, Phase 4 for the UI |
| R5 | IDE features (I1 to I3, Q4) | Out | Phase 6, three steps |
| R6 | Board tabs (Q2) | Out | Phase 6 |
| R7 | Horizontal tab strip (D6, Q4) | Vertical only | Phase 6, optional switch |
| R8 | Group icon from an image link (G5, Q5) | Skipped | Phase 5 with image-from-file |

#### R1 Folder windows

Kore: one window per folder. Opening a folder that has a window focuses it (`KoreApp.swift:73-83`, `AppModel.swift:98-127`, `:149-160`). New tabs start in the folder (`Workspace.swift:216-234`). Tabs are saved per folder (`Workspace.swift:1281-1283`). `kore <folder>` and a folder dropped on the Dock open it (`KoreApp.swift:129-131`). Cmd+O is Open Folder…, Opt+Cmd+1 is New Window, which opens the Welcome window (`KoreApp.swift:250-259`). Recent folders are stored under `recentFolders` (`AppModel.swift`, inferred from the key list).

MeowTerm design:

1. Model: `Window` gets an optional `folder: ?[]const u8`. `session.json` already stores windows (`model/persist.zig:82`); add `folder` to each window entry. Several windows without a folder stay possible (Cmd+N today).
2. Config key `window-binding = folder | plain`, default `folder` (one-to-one). `plain` keeps today's behaviour.
3. Open Folder… (Cmd+O, `NSOpenPanel` directories only): if a window with that folder exists, order it front; else open a window with one tab whose cwd is the folder. New Tab in a folder window uses the folder as cwd unless `new-tab-cwd = inherit` finds a pane cwd inside it (Kore always uses the folder; use the folder, key stays for plain windows).
4. Window title is the folder name; the tab title mode is unchanged.
5. `meowterm <dir>` in the Phase 4 CLI does the same through the socket; a folder dropped on the Dock icon calls `application:openURLs:` and the same function.
6. Recents: a `recent-folders` list (20 entries, newest first) kept in `~/Library/Application Support/MeowTerm/state.json`, not in the config file.
7. Reopen Closed Window (W6): keep the last closed window's session entry; File menu item "Reopen Closed Tab" falls back to it when no tab can be reopened, as Kore does (`KoreApp.swift:222`).

Files: `model/workspace.zig`, `model/persist.zig`, `ui/window.zig:490-496`, `app.zig` (menu, `application:openURLs:`), `config.zig`. Phase 4. Needs a decision on one point: with `folder` as the default, a window with no folder (the first launch) shows the Welcome window (R2) instead of a shell. Recommendation: first launch opens a folder-less window with a shell, as today; the Welcome window opens only through File, New Window.

#### R2 Welcome window and Dock menu

Kore: a 480 pt wide window, content 380 pt, padding 48 vertical and 40 horizontal, section gap 28, minimum height 360 (`Shared/Theme/Metrics.swift:46-62`, the `Welcome` enum). Content in order: brand mark 56 pt high, the name at 30 pt semibold, "Open a folder to start" in body secondary, an "Open Folder…" button with the `folder` symbol (prominent style: text-colour fill, background-colour label), then a "Recent" caption (11 pt medium, tertiary) and up to 5 rows before it scrolls (row pitch 32). Each row: `folder` symbol 12 pt secondary, folder name 13 pt medium, parent path 11 pt tertiary truncated at the head. Row highlight on hover or keyboard (`Theme.Row.selected(.window)` = `surface`). Up and Down move, Return opens (`WelcomeView.swift:111-135`). It uses the hidden title bar and a content-sized window. The Dock menu has "New Window" (`KoreApp.swift:134-140`).

MeowTerm design: `ui/welcome.zig`, one NSWindow with a custom-drawn view in the same style as the sidebar (`ui/draw.zig` helpers), no new dependency. Size from `look.zig` (new `welcome` struct with the numbers above). Recents from R1. Dock menu via `applicationDockMenu:` with New Window, New Tab, then up to 5 recent folders (the extra items are an addition). Phase 5.

#### R3 Bottom terminal panel

Kore: toggled with Ctrl+` (Terminal menu "Show / Hide Terminal"); Ctrl+Shift+` is New Terminal; "Rename Terminal…" is enabled when a panel shell is active (`KoreApp.swift:327-342`). The panel sits under the content of the window. Default height 240 or 40 percent of the available height, whichever is larger; minimum 120; the content above keeps at least 120 (`Terminal/TerminalPanel.swift:277-290`, the `Layout.Terminal` enum). Header 32 pt; a shell list 150 pt wide; a sash to resize (`TerminalSash`); buttons for rename (`pencil`), new (`plus`), maximise (`chevron.down`), delete (`trash`), close (`xmark`) (`Terminal/TerminalPanelView.swift:101-161`). Each shell has a draft and history (`Terminal/TerminalDraft.swift`, `TerminalHistory.swift`, not read). Closing the app asks if panel commands run (`KoreApp.swift:95-98`). Kore's panel is SwiftTerm based; MeowTerm uses libghostty for it.

MeowTerm design: a window-level panel, not part of any tab. Model: `Window.panel = { visible, height, shells[], active }`; each shell is a pane with a surface (same `surface_view.zig`), so cwd, titles, bell and confirm-close all work. Layout: `ui/window.zig` `layout` gets a third region under `container`, a sash view reusing the divider code at `ui/window.zig:207-259`. Actions `toggle_panel`, `new_panel_shell`, `rename_panel_shell` in `ui/keys.zig`, default keys Ctrl+`, Ctrl+Shift+`. Config: `panel-height` (0 = automatic), `panel-visible`. Session: saved with the window (`persist.zig`). Panel shells are not saved as tabs; their cwd is. Phase 4, after the Phase 3 split work is stable.

#### R4 Whole-UI zoom

Kore: Cmd+= zooms in, Cmd+- out, Cmd+0 resets. Range 60 to 250 percent, step 10 (`Shared/Theme/Zoom.swift:35-37`). The level is remembered per display, and follows the display of the window in use (`Zoom.swift:5-8`, `:99-101`). Everything scales: fonts (`Font.kore`), row heights (`30 * Zoom.shared.scale`, `WorkspaceView.swift:1153`), title row (`Metrics.swift:90`), icon buttons (`:127-128`). The terminal font is `12 * scale` (`Terminal/GhosttyRuntime.swift:91`). Pinch gestures zoom pages in file viewers only (`Shared/Kit/PinchZoom.swift`).

MeowTerm design:

1. `look.zig` values that are sizes become a function of `look.scale()` (a global `f64`, default 1). Do this before more drawing code is written, because `sidebar.zig` and `themes.zig` use the constants directly. Cost grows with every new view.
2. State: `zoom-by-display` map in `state.json`, key = `NSScreen` `deviceDescription["NSScreenNumber"]`. The scale follows the key window's screen (`NSWindowDidChangeScreenNotification`).
3. Terminal font: write `font-size = <base * scale>` into the override file the theme picker already uses (`theme.conf`, KORE-PARITY Z1 suggests renaming it `overrides.conf`), then `ghostty_app_update_config`. `<base>` is the Ghostty config's own `font-size`.
4. Keys: `zoom_in`, `zoom_out`, `zoom_reset` actions, View menu items. Cmd+= and Cmd+- are Ghostty's own font-size keys today. With MeowTerm zoom they move to MeowTerm: the Ghostty font bindings change the terminal only, MeowTerm's change both. Decision needed: Rohit's statement "one-to-one" implies MeowTerm's.
5. Settings: "Text size" slider 60 to 250 percent (page Text, section 2).

Phase 3 follow-up for steps 1 and 2 (small), Phase 4 for 3 to 5.

#### R5 IDE features

Kore opens files in tabs. Size, from the file listing: `Files/CodeEditor.swift` 1589 lines, `Files/ExplorerView.swift` 824 lines, 18 renderers in `Files/Renderers/` (`DelimitedRenderer`, `HexRenderer`, `ImageRenderer`, `JSONRenderer`, `MarkdownRenderer`, `MediaRenderer`, `MermaidRenderer`, `NotebookRenderer`, `PDFRenderer`, `QuickLookRenderer`, `WebRenderer` and others). Explorer: 260 wide, 180 to 480, header 34, overlays the content under 700 wide (`Shared/Theme/Files.swift:144-156`). Editor: line height 18, gutter 16 + 3 digits + 12, change bar 3 (`Files.swift:174-186`). Menu: Show or Hide Explorer Shift+Cmd+E, Search Shift+Cmd+F, Go to File… Cmd+P, Go to Line… Ctrl+G, Save Cmd+S, Save All Opt+Cmd+S, Auto Save toggle, Reload Tab Cmd+R, Reload Window Shift+Cmd+R, Stop Cmd+. (`KoreApp.swift:277-322`). File tabs have preview mode (italic title, double click keeps), a dirty dot in place of the close mark, git status colours (`Theme.Git`, `Files.swift:30-45`), and an unsaved guard at quit (`Files/UnsavedGuard.swift`).

MeowTerm design, in three steps so each can ship alone:

| Step | Contents | Approach in Zig and AppKit |
| --- | --- | --- |
| 6a | Tab kind `file`. Explorer sidebar (tree, git status badges, new file and folder, rename, delete to Trash). File tab opens plain text in an `NSTextView`. Save, Save All, Auto Save. Quick open Cmd+P. Project search Shift+Cmd+F. Go to Line. Unsaved guard on close and quit. | Model: `Tab.kind = terminal | file`. The sidebar row for a file shows the file-type symbol. Search shells out to `rg` if present, else walks the tree. Git status from `git status --porcelain=v1 -z` run off the main thread. |
| 6b | Editor features: line numbers gutter, current-line fill, bracket match, find and replace bar, occurrence highlight, code folding, syntax colours from the terminal palette (`Theme.Editor` values: selection accent 0.30, find 0.22 and current 0.45). | Custom `NSTextView` layout fragments. Syntax colouring needs a grammar source; tree-sitter C library compiled into the build is the likely route (not evaluated). |
| 6c | Renderers: image, Markdown, JSON tree, CSV/TSV table, hex, PDF (PDFKit), media (AVKit), notebook, Mermaid, web, Quick Look fallback (QLPreviewView). | AppKit has PDFKit, AVKit and QLPreviewView; Markdown, JSON, notebook and Mermaid need their own code (Kore uses WebKit for Mermaid with `Resources/mermaid.min.js`). |

Keys that clash with the shell: Cmd+R and Cmd+. only act when a file tab has focus; in a terminal tab they go to the shell. Same rule as bug B11. Phase 6. This is the largest item by far (more than the rest of MeowTerm combined, per KORE-PARITY section 4); estimate not made.

#### R6 Board tabs

Kore: a board tab holds tiles (chats, files, terminals) in sections, with split menu items `rectangle.split.2x1` and `rectangle.split.1x2`; a tab can be attached to a board through "Attach to <board>" with a section list and "New Section" (`WorkspaceView.swift:1539`; `Board/`; `BoardMenus.swift:117-118`). New Board is Shift+Cmd+B (`KoreApp.swift:207`). A board mark is the `square.grid.2x2` symbol that takes the most urgent state of its tiles.

MeowTerm design: MeowTerm's tab already holds a split tree of panes (`model/panes.zig`). A board adds a level above it: sections side by side, each with its own pane tree. Smallest version: tab kind `board` = list of sections, each section a `panes` tree; "Attach to board" moves a tab's panes into a section. Phase 6, after R5 because tiles can hold files. Needs Rohit to say whether a board is wanted without chats; Kore's own tiles are mostly chats.

#### R7 Horizontal tab strip

Kore default layout (`kore.verticalTabs` false). Tabs 220 down to 48 wide; below 90 they show first letters and the active tab's name; at 72 the strip scrolls with `»N` (36 wide) and 20 pt fades (`Shared/Theme/Metrics.swift:101-122`). MeowTerm design: config `tab-bar = vertical | horizontal`, default `vertical` (Rohit's stated target). The strip is a second view sharing the model rows (the model already exposes `rows`, `model/workspace.zig:519`). Drag and drop arithmetic in `ui/geometry.zig` takes an axis parameter. Phase 6, optional. Recommendation: do not build unless Rohit asks, because the sidebar is the stated goal.

#### R8 Group icon from an image link

Kore: the group icon editor has a text field "Image link (https://…)" and a "Fetch" button. http or https only, the response must be status 200, at most 5 MiB (`5 << 20`), and must decode as an image. The bytes are copied to `~/Library/Application Support/Kore/GroupIcons/<uuid>`, so a dead link keeps its icon. Errors: "Couldn't fetch an image (http/https, under 5 MB)" (`TabGroupViews.swift:284-318`, `:349-400`).

MeowTerm design: same limits and the same store at `~/Library/Application Support/MeowTerm/GroupIcons/`. Fetch on a background `NSURLSession` data task with a 15 s timeout (Kore sets none), check scheme, status and size (`expectedContentLength` and the received bytes), decode with `NSImage initWithData:`, write the file, then post the result to the main queue. Group icon type becomes `emoji | image(path)` in `model/workspace.zig` and `model/persist.zig`. The "Image…" file route uses `NSOpenPanel` and the same store. Phase 5, together with the group popover (G4), because both need the popover's icon section.

---

## 2. Settings window

Source: `Settings/SettingsView.swift` (640 lines), `Settings/KoreSettings.swift`, `Settings/Appearance.swift`, `Shared/Theme/Settings.swift`. Kore stores everything in `UserDefaults` under `kore.*` keys. Nothing was run; values are read from code.

### 2.1 Layout

| Item | Value | Source |
| --- | --- | --- |
| Window | Separate `Window("Settings")`, id `settings`, content-sized (not resizable), centred | `KoreApp.swift:70-75` |
| Size | 900 x 620 | `Shared/Theme/Settings.swift:7-8`; `SettingsView.swift:69` |
| Open with | Opt+Cmd+, (menu "Settings…") and the cog in the title row (`gearshape`, tooltip "Settings (⌥⌘,)"); Cmd+, is Account | `SettingsView.swift:587-615` |
| Structure | `NavigationSplitView`: sidebar list on the left, detail on the right | `SettingsView.swift:44-66` |
| Sidebar | `.listStyle(.sidebar)`, width 200, one row per page with an SF Symbol and the page name | `SettingsView.swift:46-49`; `Settings.swift:9` |
| Sidebar footer | "Restore Defaults" button (`arrow.counterclockwise`, large control, full width, 10 pt padding) under the list | `SettingsView.swift:50`, `:621-639` |
| Detail | Scroll view; padding 16; vertical stack, spacing 12; header = page name (`title2`, semibold, text colour) over a one-line summary (13 pt, secondary) | `SettingsView.swift:55-65` |
| Detail background | `Theme.background` | `SettingsView.swift:66` |
| Save bar | Under the scroll view on every page: indicator (`circle.fill` accent when unsaved, `checkmark.circle` secondary when saved), text "Previewing NAME: not saved" or "All changes saved" (12 pt secondary), Revert, Save (Cmd+S, bordered prominent). Padding 16 horizontal, 10 vertical, `surface` fill, hairline on top | `SettingsView.swift:128-150` |
| Close | Closing without Save reverts the theme preview | `SettingsView.swift:72` |
| Card | Optional title (11 pt medium, uppercase, secondary), then a `surface` box, radius 12, hairline border; rows inside with no gap | `SettingsView.swift:90-102` |
| Row | Title (13 pt text) over optional note (11 pt secondary, wraps) at left; control at right, at most 220 wide, trailing; padding 12 horizontal, 10 vertical; gap 12; a hairline under every row but the last, inset 12 from the left | `SettingsView.swift:104-125`; `Settings.swift:11` |
| Switches | `Toggle` with `.switch` style, label hidden | throughout |
| Appearance colour scheme | `ThemeScheme` sets the window's colour scheme from the theme's light or dark | `Appearance.swift:237-239` |

### 2.2 Pages and every control

"Chat or agent only" pages are marked and stay out of MeowTerm. Defaults are what the code uses when the key is unset.

| Page (symbol) | Control | Type and range | Default | What it changes | Key | Source |
| --- | --- | --- | --- | --- | --- | --- |
| **Appearance** (`paintpalette`) | Current: theme name with 6 role swatches (Ground, Text, Secondary, Hint, Accent, Danger), tooltip per role | Read-only; 22 pt circles with hairline | n/a | Shows the roles Kore draws with | none | `SettingsView.swift:168-173`, `:195-211` |
| | Search | Text field, "Search N themes", 28 pt, radius 8, magnifier icon | empty | Filters the grid | none | `:174-180` |
| | Hint line | Text, shown when only the built-in theme exists | n/a | "No Ghostty themes found. Install Ghostty, or put theme files in ~/.config/ghostty/themes." | none | `:181-184` |
| | Theme grid | Adaptive grid, cards at least 176 wide, gap 10; click previews, nothing is saved yet | "Kore" built-in | Live preview of every colour and the terminals | `kore.theme` (saved by Save) | `:185-190`, `:214-264` |
| | Theme card | 64 pt preview in the theme's own colours: line "❯ kore --theme" (caption monospaced), 8 ANSI dots (8 pt, gap 2); footer with name (12 pt, middle truncation) and a `checkmark` (accent) when picked; border accent 1.5 pt when picked, else hairline; hover fill `surfaceHover`; radius 12; tooltip = theme name | n/a | n/a | n/a | `:214-264` |
| **Tabs** (`sidebar.left`) | Vertical tabs | Switch | off | Sidebar on the left instead of the top strip; same as View, Vertical Tabs | `kore.verticalTabs` | `:274-276` |
| | Sidebar width | Slider 160 to 360, step 10, note shows "N pt"; disabled when vertical is off | 220 | Sidebar width | `kore.verticalTabsWidth` | `:277-279` |
| | Groups (card, two text-only rows) | "Make a group": right-click a tab, Add Tab to Group, or hold a dragged tab on another's middle. "Edit a group": right-click its header or chip | n/a | Explains the gestures | none | `:281-285` |
| | (not on the page) Collapsed | Button `sidebar.left` at the sidebar's top | off | Icons-only sidebar | `kore.verticalTabsCollapsed` | `WorkspaceView.swift:1225` |
| **Agent Tabs** (`sparkles`) | Default icon per harness; "One tab" info row | Emoji field 60 wide per provider | none | Chat tab icons | `kore.providerIcons` | `:290-313` | chat or agent only |
| **New Chats** (`plus.bubble`) | Harness switches, auto-compact picker, per-provider model, effort, mode, Kiro vault checkpoint switch | switches and pickers | on, "Chat's own (Off)", "CLI default", "Last used", on | New chat defaults | `kore.harness.enabled.*`, `kore.defaultAutoCompact`, `kore.defaultModel.*`, `kore.defaultEffort.*`, `kore.defaultMode.*`, `kore.kiro.contextCheckpoint` | `:317-424` | chat or agent only |
| **Text** (`textformat.size`) | Full-width prompt box | Switch | off | Composer width | `kore.composer.fullWidth` | `:440-442` | chat only |
| | Chat style | Segmented picker (CLI, Document, Classic) | CLI | Chat look | `kore.chatStyle` | `:443-449` | chat only |
| | Message buttons: Copy, Fork, Restore, Copy on selection | 4 switches | on, on, on, off | Buttons under messages | `kore.actions.copy`, `.fork`, `.restore`, `kore.selection.copy` | `:452-465` | chat only |
| | **Text size** | Slider 60% to 250%, step 0.1, note "N%. Same as ⌘= and ⌘-." | 100% | Whole-UI zoom (R4) | `zoomByDisplay` (per display); legacy `zoom` | `:467-471` | in scope |
| | **Code font** | Popup of installed fixed-pitch families | Menlo | Code, editor and terminal font; terminal changes at once | `kore.codeFont` | `:472-478`; list at `KoreSettings.swift:121-123` | in scope |
| | Redraw everything | Button "Relaunch Kore" | n/a | Restarts the app | none | `:479-481`; `KoreSettings.swift:104-118` | not needed in MeowTerm (A3 applies live) |
| | Sample | Card with "let answer = 42  // 0O 1lI {}[]" in the picked font at system font size | n/a | Preview | none | `:483-489` | in scope |
| **Notifications** (`bell`) | Two cards: "A chat finishes" and "A chat needs approval" | | | | | `:496-500` | event names change for MeowTerm |
| | Sound | Popup: None, Glass, Ping, Pop, Purr, Hero, Submarine, Funk, Tink, Blow, Bottle; plays a preview on change; note "Only while Kore isn't the front app." | None | Sound when the event happens in the background | `kore.alert.finished.sound`, `kore.alert.approval.sound` | `:516-523`; list `KoreSettings.swift:133` | in scope |
| | Bounce the Dock icon | Switch | off | Dock bounce, informational for finished, critical for approval | `kore.alert.finished.bounce`, `kore.alert.approval.bounce` | `:524-526`; `KoreSettings.swift:151` | in scope |
| **Shortcuts** (`keyboard`) | List of every menu shortcut, read from the menu bar: row = menu item title, note = menu name, keys at right in 12 pt monospaced digits, secondary | Read-only; modifier order ⌃⌥⇧⌘ | n/a | none | none | `:535-581` | in scope |
| | App Shortcuts | Button "Open Keyboard Settings…" (opens System Settings Keyboard) | n/a | macOS rebinds menu items per app | none | `:554-559` | in scope |
| **Footer** | Restore Defaults | Button, alert "Restore all settings to their defaults?": "Theme, tabs, new-chat defaults, text, notifications and message buttons go back to Kore's own. This can't be undone. Tab icons and colours you set on tabs stay." Buttons Restore Defaults (destructive), Cancel | n/a | Removes every `kore.*` key except `kore.tabLooks` and `kore.knownModels.*`; zoom to 100%; theme to Kore | all | `:621-639`; `KoreSettings.swift:72-83` | in scope |

### 2.3 Proposed MeowTerm settings window

Same shell as Kore: one window, 900 x 620, not resizable, left list 200 wide with SF Symbols, right page with title, summary, cards, then the Save bar. Built with the helpers in `ui/draw.zig` (cards, rows, switches are `NSSwitch`, sliders `NSSlider`, popups `NSPopUpButton`). The theme picker window (`ui/themes.zig`) becomes the Appearance page. Config lives in the MeowTerm config file (`config.zig`); the window writes it through `config.setKey` (`config.zig:215`, which keeps comments). Phase 5, as in DESIGN.

| Page (symbol) | Controls | Config key | Default |
| --- | --- | --- | --- |
| Appearance (`paintpalette`) | Current card with 6 role swatches; search; theme grid; Save and Revert; "Use Ghostty's theme" button | `theme` (exists) | unset |
| | Sidebar colours: "From the terminal theme" or "System" | `sidebar-theme` (exists) | `terminal` |
| Tabs (`sidebar.left`) | Show sidebar switch | `sidebar-visible` (exists) | on |
| | Sidebar width slider 160 to 360, step 10 | `sidebar-width` (exists) | 220 |
| | Collapsed switch (Kore has only a button) | `sidebar-collapsed` (new) | off |
| | Tab title: Terminal, Folder, Command | `tab-title` (exists) | terminal |
| | New tab position: End, After current | `new-tab-position` (exists) | after-current |
| | New tab starts in: Same folder, Home | `new-tab-cwd` (exists) | inherit |
| | Number tabs 1 to 9 | `tab-numbering` (exists) | on |
| | Confirm before closing: Ghostty, Always, Never | `close-confirm` (exists) | ghostty |
| | Reopen tabs at launch | `restore-session` (exists) | on |
| | Groups card, two text rows as Kore | none | n/a |
| Windows (`macwindow`), if R1 and R2 are restored | Window per folder or plain | `window-binding` (new, R1) | `folder` |
| | Show Welcome window at launch | `welcome-at-launch` (new, R2) | off |
| Terminal panel (`rectangle.bottomthird.inset.filled`), if R3 | Default height (0 = automatic) | `panel-height` (new) | 0 |
| Text (`textformat.size`) | Text size slider 60% to 250% with "N%" note | `zoom` per display in `state.json` (R4) | 100% |
| | Code font popup, fixed-pitch families | `font-family` (Ghostty key, written to the override file) | Ghostty's own |
| | Sample card | none | n/a |
| Notifications (`bell`) | Card "A command finishes": Sound popup, Bounce switch | `notify-finished-sound`, `notify-finished-bounce` (new; today one shared `notify-sound`, `notify-dock-bounce`) | none, off |
| | Card "A terminal sends a notification": Sound popup, Bounce switch (bell included) | `notify-alert-sound`, `notify-alert-bounce` (new) | none, off |
| Shortcuts (`keyboard`) | List from `ui/keys.zig` with the source of each binding (MeowTerm default, MeowTerm config, Ghostty config); recorder control per row (beyond Kore) | `keybind` (exists) | table |
| | "Open Keyboard Settings…" button | none | n/a |
| Footer | Restore Defaults with an alert in Kore's wording (text adapted: "Theme, tabs, text and notifications go back to MeowTerm's own. Tab icons and colours stay.") | removes owned keys, keeps `session.json` | n/a |

Not carried over: Agent Tabs, New Chats, the Chat and Message buttons cards of Text, and "Relaunch".

---

## 3. UI look tokens

Kore's sizes pass through `Zoom.shared.scale` where marked (Z). Values are at 100 percent. MeowTerm's constants are in `look.zig`, `ui/geometry.zig` and the numbers still inline in `ui/sidebar.zig` and `ui/themes.zig`.

### 3.1 Fonts

Kore uses the system font (SF Pro). Menlo is only the default code font. No custom font is bundled.

| Role | Size and weight | Used for | Source |
| --- | --- | --- | --- |
| `Chrome.display` | 30 semibold | Welcome title | `Shared/Theme/Typography.swift:33` |
| `Chrome.body` | 13 regular (Z) | Tab titles, settings row titles, text fields | `:34` |
| `Chrome.bodyMedium` | 13 medium | Icon buttons (plus, gear), recent folder name | `:35` |
| `Chrome.label` | 12 regular | Group header name, count, chevron, notes, Save bar | `:36` |
| `Chrome.labelDigits` | 12, monospaced digits | Shortcut keys | `:37` |
| `Chrome.caption` | 11 regular | Row notes, card footer, theme card prompt | `:38` |
| `Chrome.captionMedium` | 11 medium | Card titles (uppercase), Recent caption | `:39` |
| `Chrome.glyphClose` | 9 bold | Close ×, drawn as the `xmark` symbol | `:40` |
| Settings page title | `title2` semibold | Page header | `SettingsView.swift:58` |
| Code font | 12 (Menlo default) | Terminal, code | `Typography.swift:20`, `KoreSettings.swift:87-95` |
| Emoji marks | tab 14 (frame 16), group `size - 2` = 12 in a 14 box | Tab and group icons | `Settings.swift:31`, `WorkspaceView.swift:1807` |

### 3.2 Metrics

| Token | Value | Source |
| --- | --- | --- |
| Radius chip, control, panel, card | 7, 8, 12, 14 | `Shared/Theme/Metrics.swift:4-13` |
| Space xxs..xxxl | 2, 4, 6, 8, 10, 12, 14, 16 | `:18-27` |
| Stroke hairline, emphasis, quote, corner mark | 1, 1.5, 2, 1.5 | `:178-188` |
| Shadow (the one) | black 35%, blur 18, offset y 8 | `:192-193` |
| Window default, minimum | 880 x 760, 360 x 300 | `:78-81` |
| Title row | 40 (Z), minimum 28; traffic lights inset 82 (10 in full screen) | `:90-93` |
| Sidebar width | default 220, slider 160 to 360 step 10, collapsed 52 (icon button 28 + 2 x 6 + 2 x 6) | `WorkspaceView.swift:1151-1166` |
| Sidebar row | 30 (Z); gap between rows 4; list padding 6; group header 24 (Z) | `WorkspaceView.swift:1153`, `:1166`; `Metrics.swift:114` |
| Sidebar top bar | 28 x 28 icon button (Z), padding 6 horizontal, 4 top | `WorkspaceView.swift:1223-1230`; `Metrics.swift:127` |
| Divider next to sidebar | 1 pt, `Theme.border` | `FolderWindow.swift` (the `Theme.border.frame(width: Stroke.hairline)` after `VerticalTabs`) |
| Tab drag start | 4 | `Metrics.swift:116` |
| Group dwell | 300 ms | `TabGroupTheme.swift:42` |
| Close glyph frame, hit minimum | 18, 24 | `Metrics.swift:118`, `:123` |
| Dot, spinner, tab logo | 6, 14, 14 | `Metrics.swift:142`, `:135`, `:132` |
| Group: chip 22, dot 8, point 6, line 2, swatch 16, ring 3, popup 250, field 28 | | `TabGroupTheme.swift:32-44` |
| Settings: card min 176, preview 64, dot 8, control 220, swatch 22, emoji field 60 | | `Shared/Theme/Settings.swift:6-18` |
| Menu rows 28, width 280, max height 260 | | `OptionsMenu.swift:428`; `Metrics.swift:151` |
| Corner marks: arm 20, 30% of the short side, 1.5 stroke, draws in 0.18 s | | `Metrics.swift:164-168`; `Motion.swift:11` |
| Zoom range, step | 0.6 to 2.5, 0.1 | `Zoom.swift:35-37` |
| Welcome: 480 wide, content 380, mark 56, recent pitch 32, 5 rows | | `Metrics.swift:46-62` |
| Explorer: 260, 180 to 480, header 34 | | `Shared/Theme/Files.swift:144-156` |
| Terminal panel: height 240 or 40%, minimum 120, header 32, list 150 | | `Terminal/TerminalPanel.swift:277-290` |
| Animation | every transition is a 0.15 s ease-out fade; others 0.18, 0.25, 0.3 | `Shared/Theme/Motion.swift` |
| Material, vibrancy | none: opaque `Theme.background` window; no `NSVisualEffectView` or material in `KoreUI` (grep found none outside a link panel) | `FolderWindow` `containerBackground`, `KoreApp.swift:50`, `:88` |
| Title bar | `.windowStyle(.hiddenTitleBar)`; a toolbar `unifiedCompact` is attached only while full screen reveals it (inferred) | `KoreApp.swift:38`, `:82`; `WorkspaceView.swift:2057` |

### 3.3 Colours and how they derive

Kore's own palette (dark), `Settings/Appearance.swift:66-70`: background `#111113`, surface `#171D21`, surfaceHover `#1D252A`, surfaceRaised `#263036`, line `#BED7EB`, text `#EDEDED`, secondary `#89959F`, tertiary `#77828B`, danger `#F0736B`, accent `#6AB1E7`. Group colours: grey `#9AA4AD`, blue `#6FA8DC`, teal `#5FB5AE`, green `#7DBE8B`, sand `#CDB173`, orange `#DE9467`, rose `#DC7F92`, violet `#A390D8` (`:36-40`).

From a Ghostty theme (`Appearance.swift:52-83`), already ported at `ui/theme.zig:75-100`:

| Role | Rule |
| --- | --- |
| background, text | theme background and foreground |
| surface, surfaceHover, surfaceRaised | background mixed 5%, 9%, 14% toward foreground |
| secondary | foreground mixed from 62% until contrast with the background is 4.5 |
| tertiary | same from 50% until 4.0 |
| danger | ANSI 1 |
| accent | ANSI 12, else ANSI 4 |
| light or dark | background luminance above 0.5 |
| groups | bright ANSI on dark, plain on light: blue 4, teal 6, green 2, sand 3, rose 1, violet 5, orange = mix of 1 and 3, grey = secondary |

Derived fills (`Shared/Theme/Palette.swift`, `TabGroupTheme.swift`, `Rows.swift`):

| Name | Value | Used for |
| --- | --- | --- |
| border | line (foreground) at 9% | every hairline and card border (`Palette.swift:17`) |
| borderFocused | text at 22% | focused outline, detail row border when active |
| tabHover | surface at 50% | inactive sidebar row under the pointer (`Palette.swift:33`) |
| toolHover | surfaceHover at 60% | icon button hover (`:35`) |
| Row hover, selected on the window | hover surface at 60%; selected `surface` | list rows (`Rows.swift:15-25`) |
| Row hover, selected on a panel | surfaceHover at 60%; selected `surfaceHover` | menus and popups |
| selectedFocused | accent at 16% | focused tree selection |
| active sidebar row | `surface` | `WorkspaceView.swift:1483` |
| accentLine, dangerLine | accent, danger at 60% | rename field outline, destructive outline |
| commandFill, accentFillHover | accent at 14%, 24% | small accent buttons |
| dangerFill, dangerFillHover | danger at 14%, 24% | small danger buttons |
| group wash | colour at 15%, 24% hover | group chip |
| group line | colour at 85% | line along a group's tabs |
| group count | colour at 75% | count on a folded chip |
| group target fill, outline | colour at 10%, solid colour with dash `[4, 3]` at 1.5 | tab a held tab would group with (`Shared/Theme/Board.swift:33` `slotDash`) |
| dimmed, off, unread | 0.7, 0.4, 0.5 opacity | secondary line, disabled control, unread |
| Dragged row | opacity 0.85, follows the pointer | `WorkspaceView.swift:1244-1246` |

Sidebar row look, as Kore draws it (`WorkspaceView.swift:1595-1700`):

| Part | Value |
| --- | --- |
| Row fill active | `surface`, radius 8 (control) |
| Row fill hover | `tabHover` |
| Mark | 14 pt frame at 12 pt from the row's left edge (the HStack's leading padding is `Space.xl`); emoji frame 16; default terminal mark is the `terminal` symbol, secondary, text when active |
| Gap mark to name | 8 (`Space.md`) |
| Name | 13 regular, text when active, secondary when not; a tab colour replaces both |
| Close | `xmark` 9 bold, secondary, in an 18 x 18 frame at the row's right edge, shown on hover and on the active row, hit area 24 tall; tooltip "Close tab" |
| Group member | row indented 10; a 2 pt line at the row's left edge in the group colour at 85%, 4 pt inset top and bottom, plain rectangle |
| Group header | height 24; padding 8 horizontal; gap 6; `chevron.right` or `chevron.down` 12 pt tertiary in a 10 wide box; group mark 14 (emoji or an 8 pt dot); name 12 regular in the group colour; count 12 tertiary; `xmark` 9 bold 18 x 18, always shown; tooltip "Close group and its tabs" |
| Drop line | accent, 1.5 pt, capsule, the width of the row, centred in the 4 pt gap |
| Group outline while dwelling | fill group colour at 10%, dashed outline 1.5 pt |
| Badge | accent dot 6 pt at top-right of the mark, offset (5, -5) |
| Collapsed | rows show the mark centred; headers show the mark; no close button |

### 3.4 Differences: Kore against MeowTerm today, and the change needed

MeowTerm values read from `look.zig` and `ui/sidebar.zig:153-262` at 18:15. "Change" names the edit to apply; "Decide" marks a choice that needs Rohit because MeowTerm departed on purpose.

| # | Item | Kore | MeowTerm | Change |
| --- | --- | --- | --- | --- |
| 1 | Sidebar width default, min, max | 220, 160, 360 | same | none |
| 2 | Collapsed width | 52 | 44 (`look.sidebar.collapsed_width`) | set to 52 |
| 3 | Row height | 30 | 30 | none |
| 3a | Row pitch (gap between rows) | 34 (30 + 4) | 30; row rect inset 1 on top and bottom (`sidebar.zig:171`) | `geometry.row_pitch = row_h + 4`; update `rowTop`, `rowAt`, `targetAt` and their tests; row rect height 30 |
| 3b | Row side inset | 6 | 6 | none |
| 4 | Group header height | 24 | 30 (same as rows) | add `look.sidebar.header_h = 24`; geometry needs per-row heights, so `rowTop` becomes a sum. Largest geometry change in this list |
| 5 | Top bar height | 4 + 28 = 32 | `strip_h` 34 | set 32 |
| 6 | Row radius | 8 | 6 | `radius.control` |
| 7 | Active fill | `surface` | `surface_raised` (phase-2 report: chosen for contrast) | Decide. Kore's is `surface`; set it and accept lower contrast, or keep |
| 8 | Hover fill | `surface` at 50% | `surface_hover` | change to `surface` at 0.5 (needs an alpha path in `draw.fillRound`, which already takes alpha) |
| 9 | Name weight | regular always; colour carries active | bold when active | regular |
| 10 | Name size | 13 | 13 | none |
| 11 | Name x | 36 (12 + 16 + 8) | 38 | 36; member indent 10, not 14 |
| 12 | Mark x and size | x 12, box 16 | x 16, box 20 | x 12, box 16 |
| 13 | Number (1 to 9) | none (Kore shows a glyph) | number in tertiary 11 | Decide. One-to-one means the `terminal` symbol as the default mark and `tab-numbering` default off |
| 14 | Close glyph | `xmark` symbol 9 bold, centre 15 from the row's right edge | text "×" 16 pt at x = w - 30 | draw the symbol (needs SF Symbol drawing, item 24); hit 24 tall |
| 15 | Close hit area | 24 tall, the glyph's 18 wide plus 6 | 34 wide (`sidebar.zig:279` `closeHit`) | 24 wide centred on the glyph |
| 16 | Group chevron | `chevron.right`/`chevron.down` 12 tertiary, 10 box | text "▸" "▾" 12 | symbol |
| 17 | Group name | 12 regular, group colour | 13 bold | 12 regular |
| 18 | Group mark | emoji or 8 dot in a 14 box | 9 dot at x 34, emoji 14 at x 28 | 8 dot, 14 box |
| 19 | Group count | 12 tertiary | 11 tertiary | 12 |
| 20 | Group close | always shown | on hover only | always |
| 21 | Window default size | 880 x 760 | 1100 x 700 (`look.window`) | 880 x 760 |
| 22 | Title bar | hidden; 40 pt title row with `plus` and `gearshape` at the trailing end; traffic lights over the row | standard title with the tab title; "+" inside the sidebar strip | Decide. One-to-one: `titlebarAppearsTransparent`, `titleVisibility = hidden`, full-size content view, 40 pt row. The sidebar then starts below the row. Moves "+" out of the sidebar strip |
| 23 | Group member line | 2 wide, x 6, inset 4 top and bottom, square, 85% | 3 wide, x 8, inset 5, radius 1.5, 100% (`sidebar.zig:192`) | 2, x 6, inset 4, square, alpha 0.85 |
| 24 | Icons | SF Symbols (`terminal`, `xmark`, `chevron.*`, `sidebar.left`, `plus`, `gearshape`, `folder`) | text glyphs ("«", "»", "+", "×", "▸", "▾") | Draw with `NSImage imageWithSystemSymbolName:` and `NSImageSymbolConfiguration` at the Kore point size and weight; tint with `NSColor` from the palette |
| 25 | Drop line | accent, 1.5, capsule, full row width, in the gap | accent, 2 pt rectangle, inset 8 (`sidebar.zig:262`) | `stroke.emphasis`, rounded, x 6 to w - 6, at the gap centre |
| 26 | Dwell outline | fill group colour at 10%, dash `[4, 3]`, 1.5 pt; ungrouped target uses the colour the new group would take | solid 2 pt outline, accent when ungrouped (`sidebar.zig:245`) | add fill and dash (`NSBezierPath setLineDash:count:phase:`); colour from `nextColor` |
| 27 | Tab emoji presets | 🤖 🧠 ⚡ 🔥 🐛 🧪 📦 🚀 🛠 📝 🔍 ⭐ (`Settings/TabLooks.swift:16`) | 🐱 🚀 🔧 📦 🧪 🌐 💻 📝 🔥 ⭐ 🐛 🎯 (`sidebar.zig:41`) | Decide. Kore's list has two chat-minded entries (🤖 🧠); copying it is one-to-one |
| 28 | Dragged row | the row itself moves at 85% | ghost at 85% plus source row dimmed to 40% (`look.alpha`) | drop the 40% dim |
| 29 | Haptics | alignment per new spot, level change on dwell, generic on group drop | one tick | three patterns (`NSHapticFeedbackManager`, `sidebar.zig:347`) |
| 30 | Divider | 1 pt line in `border` colour | `NSSplitView` thin divider (system colour) | draw the divider with foreground at 9% (`look.alpha.border`, defined but unused for this) |
| 31 | Tooltips | on rows, close, header close, plus, gear | none | `toolTip` on the sidebar view with `addToolTipRect` per row |
| 32 | Row animation | 0.15 s ease-out fade, off under Reduce Motion | none | optional; hand-drawn rows need their own animation (`NSAnimationContext` cannot animate `drawRect`) |
| 33 | Badge | 6 pt dot, top right of the mark | 8 pt dot at x = w - 40 | 6 pt, at the mark's top right, offset (5, -5) |
| 34 | Context menu | Kore's own in-window menu (280 wide, 28 rows, corner marks) | `NSMenu` | keep `NSMenu` unless Rohit wants the custom one (M7, M8) |
| 35 | Picker swatch | 22 pt circle | 12 (`look.picker.swatch`) | 22 |
| 36 | Picker dot | 8 | 6 | 8 |
| 37 | Picker window | 900 x 620 Settings window, content padding 16, section gap 12 | 640 x 700, pad 20, gap 20 | superseded when the Settings window is built; until then pad 16, gap 12 |
| 38 | Picker bottom bar | about 42 pt (10 + 10 padding around 22) | 52 (`look.picker.bar_h`) | 42 |
| 39 | Picker card footer | about 32 (10 + 12 pt text + 10 inset) | 30 | 32 |
| 40 | Picker button | system bordered, Save prominent | 96 x 28 custom | acceptable; system look |
| 41 | Picker "Current" row | card with title "Current", theme name and six swatches | `current_h` 56 | check the row layout matches `SettingsView.swift:168-173` |
| 42 | Settings and Save keys | Cmd+S saves, Opt+Cmd+, opens Settings | Cmd+, opens the picker | Opt+Cmd+, for Settings in Phase 5; keep Cmd+, as an alias |
| 43 | Vibrancy | none | none | none |
| 44 | Colours | derived as in 3.3 | `ui/theme.zig` matches the rules; no `border` use, no `toolHover`, no `accentLine` | add these as derived colours when the views that need them are written |
| 45 | Font | system, Chrome sizes 13 / 12 / 11 | `look.font` 13 / 12 / 11 (`draw.zig` uses `systemFontOfSize:`) | none |
| 46 | Zoom | every size scales | constants fixed | R4 step 1: `look.scale()` |

---

## 4. Icons Kore uses

Counted by searching `Sources` for `systemImage:`, `systemName:`, `symbol:`, `glyph:` and `systemSymbolName:` (143 uses, 62 distinct symbols, development galleries excluded). A symbol passed through a variable (for example a chevron chosen by a condition) is added by hand. Paths are relative to `<kore>/Sources`. No `.xcassets` catalogue exists; the only bundled artwork is `<kore>/Resources/AppIcon.svg`, `AppIcon-small.svg` and `kore-transition.svg`, plus `BrandMark.swift` and `Logos.swift` for the Kore mark and provider logos (chat). Emoji and characters count as icons where noted.

### 4.1 Icons in the non-chat UI (MeowTerm needs these)

| Symbol or glyph | Where shown | File:line |
| --- | --- | --- |
| `sidebar.left` | Sidebar top button (collapse or expand); Settings page "Tabs"; PDF viewer and path bar toggles | `KoreUI/WorkspaceView.swift:1225`; `KoreUI/Settings/SettingsView.swift:16`; `KoreUI/Files/Renderers/PDFRenderer.swift:426`; `KoreUI/Files/CrumbMenu.swift:70` |
| `xmark` | Tab close; group close; close in the terminal panel; many dialogs | `KoreUI/WorkspaceView.swift:1291`, `:1700`; `KoreUI/Terminal/TerminalPanelView.swift:161`; `KoreUI/Board/BoardTiles.swift:498` |
| `chevron.right`, `chevron.down` | Group header fold state (chosen by `group.folded`); icon section toggle in the group popup | `KoreUI/WorkspaceView.swift:1280`; `KoreUI/TabGroupViews.swift:299` |
| `terminal` | Default mark of a terminal tab | `KoreUI/WorkspaceView.swift:1824` |
| `plus` | New Tab button; New Group menu glyph | `KoreUI/WorkspaceView.swift:1892`, `:1546` |
| `gearshape` | Settings cog in the title row | `KoreUI/Settings/SettingsView.swift:606` |
| `square.grid.2x2` | Board tab mark | `KoreUI/WorkspaceView.swift:1859` |
| `exclamationmark.triangle.fill` | Tab warning (stopped, stuck) | `KoreUI/WorkspaceView.swift:1877` |
| `paintpalette`, `plus.bubble`, `sparkles`, `textformat.size`, `bell`, `keyboard` | Settings page icons (Appearance, New Chats, Agent Tabs, Text, Notifications, Shortcuts) | `KoreUI/Settings/SettingsView.swift:15-21` |
| `magnifyingglass` | Theme search field; Explorer, History and Import search | `KoreUI/Settings/SettingsView.swift:174`; `KoreUI/Files/ExplorerView.swift:106` |
| `checkmark` | Picked theme card; menu checked row | `KoreUI/Settings/SettingsView.swift:247` |
| `arrow.counterclockwise` | Restore Defaults | `KoreUI/Settings/SettingsView.swift:628` |
| `circle.fill`, `checkmark.circle` | Save bar indicator | `KoreUI/Settings/SettingsView.swift:132` |
| `folder` | Welcome "Open Folder…" and each recent row | `KoreUI/WelcomeView.swift:38`, `:141` |
| `pencil`, `plus`, `chevron.down`, `trash`, `xmark` | Terminal panel rename, new, maximise, delete, close | `KoreUI/Terminal/TerminalPanelView.swift:101`, `:118`, `:123`, `:128`, `:161` |
| `terminal`, `chevron.up` | Shell tab view | `KoreUI/Terminal/ShellTabView.swift:36-37` |
| `rectangle.split.2x1`, `rectangle.split.1x2` | Board split menu | `KoreUI/Board/BoardMenus.swift:117-118` |
| `plus`, `xmark`, `stop.fill` | Board tiles | `KoreUI/Board/BoardTiles.swift:489`, `:498`, `:603`, `:331` |
| `exclamationmark.circle.fill`, `exclamationmark.triangle.fill` | Board tile state | `KoreUI/Board/BoardTiles.swift:117`, `:122` |
| `chevron.left`, `chevron.right`, `chevron.down` | Options menu back, forward and picker arrows | `KoreUI/Shared/Kit/OptionsMenu.swift:313`, `:354`, `:414` |
| `arrow.clockwise`, `rectangle.compress.vertical`, `doc.badge.plus`, `folder.badge.plus`, `xmark.circle` | Explorer toolbar (refresh, collapse all, new file, new folder, clear) | `KoreUI/Files/ExplorerView.swift:83-100` |
| `doc`, `lock` | File editor empty and read-only states | `KoreUI/Files/FileEditorView.swift:88-98` |
| `arrow.up`, `arrow.down`, `xmark`, `arrow.turn.down.right`, `text.badge.checkmark` | Editor find bar | `KoreUI/Files/EditorFind.swift:239-264` |
| `ellipsis`, `chevron.right` | Search results | `KoreUI/Files/SearchView.swift:60`, `:214` |
| `chevron.left`, `chevron.right`, `sidebar.left` | Path bar | `KoreUI/Files/CrumbMenu.swift:49`, `:215`, `:70` |
| `minus.magnifyingglass`, `plus.magnifyingglass`, `arrow.left.and.right`, `arrow.up`, `arrow.down`, `xmark` | PDF viewer | `KoreUI/Files/Renderers/PDFRenderer.swift:413-500` |
| `waveform` | Media renderer | `KoreUI/Files/Renderers/MediaRenderer.swift:37` |
| `line.3.horizontal.decrease`, `xmark` | JSON renderer filter | `KoreUI/Files/Renderers/JSONRenderer.swift:83`, `:90` |
| `xmark` | Code editor tab close | `KoreUI/Files/CodeEditor.swift:459` |
| Emoji presets `🤖 🧠 ⚡ 🔥 🐛 🧪 📦 🚀 🛠 📝 🔍 ⭐` | Tab Icon menu | `KoreUI/Settings/TabLooks.swift:16` |
| Emoji `😀` | Group icon picker button (opens Emoji and Symbols) | `KoreUI/TabGroupViews.swift:` the `small("😀")` call |
| Characters `❯`, `✓` | Theme card prompt; install confirmation | `KoreUI/Settings/SettingsView.swift:223`; `KoreUI/NewTabInstall.swift:89` |
| Drawn marks: corner marks, dots, spinner (`ProgressView`) | Popups; badges and activity | `KoreUI/Shared/Kit/CornerMarks.swift`; `KoreUI/WorkspaceView.swift:1814-1816` |
| `AppIcon.svg`, `BrandMark` | App icon; Welcome mark (56 pt) | `<kore>/Resources/AppIcon.svg`; `KoreUI/BrandMark.swift` |

### 4.2 Icons used only by chat, agents, accounts, history and links (stay out)

| Symbol | Where | File:line |
| --- | --- | --- |
| `gauge.with.dots.needle.33percent`, `antenna.radiowaves.left.and.right`, `chart.bar.fill`, `person` | Status bar, usage, slash menu | `KoreUI/Chat/Composer/ChatStatusBar.swift:79`, `:240`; `KoreUI/Chat/Composer/SlashMenu.swift:87-100` |
| `arrow.down.right.and.arrow.up.left` | Context wheel | `KoreUI/Chat/Context/ContextWheel.swift:28`, `:309` |
| `arrow.clockwise`, `rectangle.expand.vertical`, `arrow.up.right`, `chevron.down`, `checkmark`, `xmark`, `ellipsis` | Usage and account popups | `KoreUI/Chat/Composer/UsagePopup.swift`, `UsageModal.swift`, `AccountPopup.swift`, `LoginMeters.swift` |
| `exclamationmark.triangle`, `plus`, `arrow.up`, `play.circle.fill`, `xmark.circle.fill` | Composer, chips, send-at-reset | `KoreUI/Chat/Composer/PlatformFormView.swift:249`; `ComposerBar.swift:20`; `ResetSendButton.swift:72`; `Chips.swift:13`, `:95`, `:129` |
| `arrow.down`, `bubble.left`, `arrow.triangle.branch`, `arrow.uturn.backward`, `plus.forwardslash.minus`, `arrow.up.forward`, `stop.fill`, `xmark` | Transcript rows, fork, restore, changes | `KoreUI/Chat/Transcript/TranscriptTimeline.swift:672`; `TimelineRows.swift:149`, `:581`, `:869`, `:874`, `:1195`, `:1299`, `:1321`; `ChangesView.swift:33`, `:127`, `:149`, `:151` |
| `terminal`, `chevron.right`, `stop.fill`, `xmark`, `arrow.up.forward` | Agents and commands panels | `KoreUI/Chat/Agents/CommandsSection.swift:160`, `:487`; `AgentTabView.swift:77`, `:117`; `AgentMapView.swift:62`, `:801`, `:811` |
| `chevron.left`, `chevron.right` | Question card | `KoreUI/Chat/Approvals/QuestionCard.swift:146-148` |
| `hand.raised`, `chevron.right` | Worked-for line | `KoreUI/Shared/Kit/WorkedFor.swift:56`, `:93` |
| `clock`, `magnifyingglass`, `archivebox`, `arrow.up.left.and.arrow.down.right`, `line.3.horizontal.decrease`, `tray.and.arrow.up`, `trash`, `star.fill`, `xmark` | History panel and modal | `KoreUI/History/HistoryPanel.swift:19-214`; `HistoryModal.swift:86-262` |
| `tray.and.arrow.down`, `magnifyingglass`, `doc` | Import | `KoreUI/Import/ImportLine.swift:19`; `ImportPopup.swift:45`, `:173` |
| `chevron.down`, `checkmark` | New-tab install | `KoreUI/NewTabInstall.swift:89`, `:164` |
| `link`, `arrow.up.forward.app` | Local link | `KoreUI/LinkViews.swift:19`; `KoreLink/Host/LinkRun.swift:125-135` |
| Provider logos, agent avatars, working spinner tints | Chat tabs | `KoreUI/Logos.swift`, `Provider.swift`, `Shared/Theme/Palette.swift:75-83` |

---

## 5. Not checked

- Kore was not run and no screenshots exist; all looks are from code. Where SwiftUI chooses a size itself (the system `Slider`, `Toggle`, `Picker` and `NavigationSplitView` sidebar rows) no pixel value exists in the code; the settings window will match Kore only to the extent AppKit's own controls match SwiftUI's.
- `Terminal/TerminalDraft.swift`, `TerminalHistory.swift`, `Board/*`, `Files/*` renderers and `Shared/Kit/PinchZoom.swift` were listed by file name and size, not read in full. R3 to R6 designs rest on those listings and on `KoreApp.swift`.
- The title-row details in M1 to M4 and the toolbar in 3.2 are inferred from `WorkspaceView.swift:33-60`, `:397-420` and `:1995-2085`, not fully read.
- Section 1.1 statuses for Phase 3 rows reflect `docs/evidence/phase3-results.txt` and the code at 18:15; the Phase 3 chat was still editing `ui/sidebar.zig`, `ui/themes.zig`, `look.zig` and `ui/draw.zig`.
- MeowTerm's behaviour was not run; "built" means present in code and, where cited, covered by the phase 1 and phase 2 reports.
- The line numbers marked as "the `small("😀")` call" and the Divider row in 3.2 are located by name; lines were not captured.
