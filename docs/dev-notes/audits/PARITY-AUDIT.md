# MeowTerm vs Kore parity audit, round 1

Independent, read-only audit. 2026-12-01 (night IST). Nothing was built, run, launched, screenshotted or committed. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src` and line numbers are as read now (they differ from the spec docs, which drifted). Kore paths are relative to `<kore>/Sources/KoreUI`. `-` in a column means no line applies.

## 0. Method, evidence, and what "match" means

| Term | Meaning |
| --- | --- |
| match | The code exists in `src/` and does what the Kore row does. Found by reading the function or by a grep that located the call site. |
| partial | The code exists, a named part is absent. |
| differs | The code exists and produces a different result from Kore (value, layout, behaviour). |
| missing | No code found by reading or by grep. |
| out | Chat renderer or provider-only row. Not counted. |

What this audit could not do: see anything on screen. Every verdict compares code to code. A row that matches in code can still render differently (SwiftUI layout, AppKit metrics). The phase reports list the same limit under "Not checked". Rows whose verdict rests on a phase report and not on code I read are marked `R` in the Ev column. `C` = I read the code, `G` = a grep located it.

Stale spec or report statements found while checking (the code is ahead of the docs in these places):

| Doc statement | Code today |
| --- | --- |
| phase-agent-report: "`meow agent` and `meow history` not built" | `ipc/client.zig` and `ipc/ops.zig` carry both commands. |
| phase-agent-report: "Provider logos not copied" | `assets/logos/claude.svg` and `kiro.svg` exist; `ui/draw.zig:270` loads them. |
| phase-agent-report: "no separate approval keys" | `model/settings.zig:127-128` has `notify-approval-sound` and `notify-approval-bounce`. |
| phase-look-report: "Theme-pair picker: config line only" | `ui/themes.zig` and `ui/theme.zig` carry pair handling (phase-5 lists the pair buttons under "Not checked"). |
| phase-4-report: "Open Recent, Welcome, Dock menu not built" | `ui/welcome.zig`, `model/recents.zig`, `app.zig` carry them. |
| KORE-LOOK 3.4 row 7 "Decide: active fill" | `ui/sidebar.zig:417` fills the active row with `pal.surface` as Kore does. |

## 1. Every spec row

### 1.1 KORE-PARITY.md, section 2 (in-scope features)

| ID | Verdict | Ev | MeowTerm | Kore | Gap |
| --- | --- | --- | --- | --- | --- |
| A1 | match | C | `ui/themes.zig` grid, search, Current card; sizes `look.picker` | `Settings/SettingsView.swift:157-264` | none found in code |
| A2 | match | C | `ui/themes.zig:63` `loadList` | `Settings/Appearance.swift:157-166` | none |
| A3 | match | C | `ghostty/runtime.zig:92` config build, `model/themelist.zig:170` preview | `Terminal/GhosttyRuntime.swift:114-120` | none |
| A4 | match | G | `ui/themes.zig` Save, Revert, close reverts | `SettingsView.swift:72,128-151` | Cmd+S in the Save bar not confirmed in code |
| A5 | match | C | `ui/theme.zig:74` `derive`, `ui/window.zig:106` | `Appearance.swift:52-98` | none |
| A6 | match | C | `ui/theme.zig` group table | `Appearance.swift:64-82` | none |
| A7 | match | C | `ghostty/runtime.zig:298` | none in Kore | addition |
| A8 | match | C | no override | `GhosttyRuntime.swift:84-94` | deliberate difference, no gap |
| A9 | match | C | `ui/window.zig:431` `refreshTheme` | `Appearance.swift:148-181` | none |
| A10 | match | C | `model/settings.zig:247`, `ui/settings.zig` footer | `SettingsView.swift:621-639` | none |
| T1 | match | C | `ui/commands.zig:392` | `KoreApp.swift:298-301` | none |
| T2 | match | C | `look.sidebar` 220/160/360, `ui/window.zig` constrain | `SettingsView.swift:277-279` | none |
| T3 | match | C | `ui/commands.zig:400`, `look.sidebar.collapsed_width` 52 | `WorkspaceView.swift:1162-1166,1224-1226` | none |
| T4 | differs | C | `ui/sidebar.zig:415-450` | `WorkspaceView.swift:1247-1262` | Member rows: Kore insets the whole row 10 pt on the left (`.padding(.leading, Space.lg)` before the fill and line), so fill, hover and line start at x=16. MeowTerm fills the full row width and only indents the mark. See 2.2 L1. |
| T5 | match | C | `model/workspace.zig:293` `displayTitle` | `Terminal/ShellTab.swift:38-39` | none |
| T6 | match | G | `ui/sidebar.zig:773`, focus via `ui/focus.zig` | `WorkspaceView.swift:1517` | none |
| T7 | partial | C | `ui/sidebar.zig:773-803` | `WorkspaceView.swift:1514-1560` | Missing "Keep Open", "Attach to <board>" and "New Section". "Agent Logo" absent (chat). |
| T8 | match | C | `ui/commands.zig:372,376` | `Workspace.swift:535-548` | none |
| T9 | match | C | `ui/commands.zig:380` | `KoreApp.swift:243-249` | none |
| T10 | match | C | `ui/geometry.zig:60`, `ui/sidebar.zig:602` | `WorkspaceView.swift:1324-1357` | none |
| T11 | match | C | `ui/sidebar.zig:624`, `model/workspace.zig:817` | `WorkspaceView.swift:1340-1374` | none |
| T12 | match | G | `ui/commands.zig:156` | `Workspace.swift:216-234` | none |
| T13 | match | C | `ui/commands.zig:293,351` | `Workspace.swift:1205-1262` | none |
| T14 | match | R | `model/workspace.zig` `closeTab`, unit tested | `Workspace.swift:425-438` | none |
| T15 | match | C | `app.zig:150`, `ui/commands.zig` | `KoreApp.swift:95-118` | real NSAlert not seen; MeowTerm uses its own overlay confirm |
| G1 | match | C | `model/workspace.zig:1051` | `TabGroups.swift:6-54` | `group-colors` parse not confirmed to apply |
| G2 | partial | C | `ui/sidebar.zig:385-413` | `WorkspaceView.swift:1275-1322` | Header menu differs (see 1.2 row M6). Line position differs (T4). |
| G3 | match | R | `model/workspace.zig:869`, tested | `TabGroups.swift:109-112` | none |
| G4 | match | C | `ui/grouppop.zig:143` | `TabGroupViews.swift:103-282` | none found |
| G5 | partial | C | `ui/groupimage.zig:127`, `ui/sidebar.zig:785-822` | `TabGroupViews.swift:284-400` | Kore's 😀 button opens the system Emoji & Symbols palette (`:394`). MeowTerm "Other…" is a prompt. No `orderFrontCharacterPalette` in `src/`. |
| G6 | match | R | `model/workspace.zig:789` | none | addition; header drag unit tested only |
| G7 | match | C | `model/workspace.zig:754-1051` | `TabGroups.swift:157-266` | none |
| L1 | match | C | `ui/sidebar.zig:105` presets identical to Kore | `Settings/TabLooks.swift:16` | none |
| L2 | match | C | `model/workspace.zig:347` | `TabLooks.swift:8-11` | none |
| L3 | missing | G | - | none | optional, not in Kore terminal tabs |
| L4 | match | C | `model/persist.zig:121` | `TabLooks.swift:28-30` | none |
| K1 | partial | C | `app.zig:277-371` | `KoreApp.swift:197-342` | Kore "New Window" is Opt+Cmd+1 and opens the Welcome window. MeowTerm New Window is Cmd+N (a Kore-less key) and "Welcome Window" has no key. "Reload Tab/Window" absent as Kore items (keys reused). |
| K2 | match | C | `ghostty/surface_view.zig` `key_is_binding`, `ui/keys.zig:243` | `GhosttySurfaceView.swift:281-298` | none |
| K3 | match | C | `ui/keys.zig:107-170` | `TabKeys.swift:30-64` | none |
| K4 | match | G | `ui/settings.zig` Shortcuts page, "Keyboard Settings" button | `SettingsView.swift:535-581` | none |
| K5 | match | C | `ui/keys.zig` Opt+Cmd+, and Cmd+, | `KoreApp.swift:42-47` | none |
| K6 | match | C | `app.zig:289-291` | `KoreApp.swift:250-259` | see K1 for New Window key |
| N1 | match | C | `notify.zig:17`, `model/settings.zig:123-128` | `KoreSettings.swift:133-153` | none |
| N2 | match | C | `notify.zig`, `alert_policy.zig:9` | `KoreSettings.swift:151` | none |
| N3 | match | C | `model/settings.zig:123-128` | `SettingsView.swift:496-500` | none |
| N4 | partial | R | `notify.zig:134` | `KoreSettings.swift:138` (Kore has none) | Banner needs the macOS permission; never seen delivered (phase-1, phase-2 reports). |
| N5 | match | C | `ui/commands.zig:410`, `ui/sidebar.zig:429` | `TabGroupViews.swift:59-75` | none |
| X1 | partial | C | `ghostty/surface_view.zig` | `GhosttySurfaceView.swift:19-445` | Marked-text IME untested (English-only decision). |
| X2 | match | G | `ui/commands.zig` `closeExited` | `ShellTab.swift:23` | not run in a check |
| X3 | match | C | `agent/manager.zig` detection | `ShellTab.swift:75-150` | in scope per KORE-AGENT F2 |
| X4 | match | C | `ui/panel.zig`, `ui/geometry.zig:254` | `Terminal/TerminalPanel.swift` | see 1.2 R3 |
| X5 | match | C | `ghostty/runtime.zig:92` | none | deliberate difference |
| Z1 | match | C | `ui/settings.zig:392,681-685` | `KoreSettings.swift:121-123` | none |
| Z2 | match | C | `ui/zoom.zig`, `model/zoom.zig`, `look.z` | `Shared/Theme/Zoom.swift:25-100` | none; panel, Welcome and Settings windows not zoomed (phase-look) |
| Z3 | match | G | "Relaunch MeowTerm" item `model/settings.zig:121` | `KoreSettings.swift:104-118` | none |
| W1 | match | C | `ui/window.zig:875`, `model/workspace.zig:527` | `KoreApp.swift:73-83` | none |
| W2 | match | G | `app.zig` `openURLs`, `ipc/client.zig` | `KoreApp.swift:129-131` | Dock registration of folders not seen working |
| W3 | match | C | `ui/welcome.zig`, `app.zig` dock menu | `WelcomeView.swift`, `KoreApp.swift:134-140` | none |
| W4 | partial | C | `ui/window.zig` transparent title bar, `look.window` 880x760 | `KoreApp.swift:82`, `FolderWindow.swift:30-40,191-194` | Full-screen shift of the title row not built (phase-look M3). No `NSToolbar` in `src/`. |
| W5 | match | C | frame in session, no autosave name (B10 by design) | `KoreApp.swift:161-182` | none |
| W6 | missing | G | - | `Workspace.swift:102-109`, `KoreApp.swift:222` | Reopen Closed Window. No `reopen_window` action. |
| W7 | match | C | `ui/session.zig` writes per change | `KoreApp.swift:95-104` | none |
| W8 | match | C | `agent/manager.zig:1309`, `ui/agentbar.zig:458` | `StayAwake.swift` | in scope per F3. Right-click mode menu on the title-row cup not found in `ui/titlerow.zig` (the modes list is in `agentbar.zig`). |
| I1 | match | C | `ui/explorer.zig` | `Files/ExplorerView.swift` | see 1.4 |
| I2 | partial | C | `ui/files.zig`, `model/fileindex.zig:127` | `Files/SearchView.swift`, `QuickOpen.swift` | Search is plain text with case and whole-word. No regex toggle (Opt+Cmd+R). "files to include/exclude" fields not found. |
| I3 | partial | C | `ui/fileview.zig`, `model/syntax.zig` | `Files/` | Renderers missing, see 1.4. |
| I4 | match | G | `ui/keys.zig` Cmd+R, Cmd+. | `KoreApp.swift:314-321` | rebound to agent actions |

### 1.2 KORE-PARITY.md section 5 (bug rules B1 to B14)

| ID | Verdict | Ev | MeowTerm | Gap |
| --- | --- | --- | --- | --- |
| B1 | match | R | `ui/focus.zig` is the only `makeFirstResponder:` caller | 30 of 30 focus checks (phase-2) |
| B2 | match | R | `ui/window.zig` `layoutTab` | not measured frame by frame |
| B3 | match | R | `ui/sidebar.zig` mouse handlers | none |
| B4 | match | C | `ui/geometry.zig:60` | none |
| B5 | match | R | `model/workspace.zig` `check` | none |
| B6 | match | C | `ui/commands.zig:376` | none |
| B7 | match | R | tested | none |
| B8 | match | C | `ui/session.zig` | none |
| B9 | match | C | `ui/commands.zig:293` | none |
| B10 | match | C | no autosave key by design | none |
| B11 | match | C | `ui/keys.zig:243` | none |
| B12 | match | C | `model/workspace.zig:319` | none |
| B13 | match | C | `ui/window.zig:431` | none |
| B14 | match | G | `ui/themes.zig:6` close reverts, as Kore does | Kore reverts silently too; no prompt |

### 1.3 KORE-LOOK.md section 1.2 (missed features M1 to M22) and 1.3 (R1 to R8)

| ID | Verdict | Ev | MeowTerm | Kore | Gap |
| --- | --- | --- | --- | --- | --- |
| M1 | partial | C | `ui/titlerow.zig:78-101` plus, gear, clock, cup, explorer | `WorkspaceView.swift:414-440` | **Folder name label missing** (Kore draws `folder.lastPathComponent`, 12 pt secondary, middle truncation, tooltip = full path, `:421-427`). **Right-click on `+` menu "New Tab / New Board" missing** (`:415-417`; `titlerow.zig:148-153` handles only the tab strip). |
| M2 | match | G | `ui/window.zig` hidden title | `KoreApp.swift:38,82` | none |
| M3 | missing | R | - | `WorkspaceView.swift:1995-2085`, `FolderWindow.swift:194` | Full-screen title-row shift. phase-look "Not built". |
| M4 | match | C | `ui/titlerow.zig:128` `performZoom:` | `WorkspaceView.swift:662-680` | none |
| M5 | match | C | `ui/tabstrip.zig`, `ui/strip_layout.zig` | `WorkspaceView.swift:34-420` | strip details in phase-6 "Not built" (slide of other tabs, folded chip working point) |
| M6 | partial | C | `ui/grouppop.zig`, `ui/sidebar.zig:806-822` | `TabGroupViews.swift:106-282` | Kore header context menu is Edit Group…, New Tab in Group, Ungroup (`WorkspaceView.swift:1301-1309`). MeowTerm menu has other items and no "Edit Group…". |
| M7 | match | C | `ui/overlay.zig` own menu, 28 rows | `Shared/Kit/OptionsMenu.swift:392-428` | none found |
| M8 | match | G | `ui/overlay.zig`, `ui/draw.zig` corner marks, `ui/overlay_layout.zig:45` 0.18 s | `Shared/Kit/CornerMarks.swift` | none |
| M9 | match | C | `ui/sidebar.zig:535-560`, titlerow, explorer | `WorkspaceView.swift:974,1295,1700,1901` | none |
| M10 | match | C | `ui/sidebar.zig:611,630,651` three haptics | `WorkspaceView.swift:1332-1357` | none |
| M11 | match | G | `ui/rowanim.zig`, `ui/overlay.zig` | `Shared/Theme/Motion.swift` | Fade out of a removed row not built (phase-5) |
| M12 | match | C | `look.sidebar.close_hit` 24 | `Metrics.swift:118,123` | none |
| M13 | match | G | `app.zig` dock menu, `openURLs` | `KoreApp.swift:129-140` | none |
| M14 | match | C | `app.zig:150` | `KoreApp.swift:95-118` | none |
| M15 | match | C | see A10 | `SettingsView.swift:621-639` | none |
| M16 | match | G | `ui/settings.zig` Save bar | `SettingsView.swift:128-150` | none |
| M17 | match | C | `ui/zoom.zig` | `Zoom.swift:5-50` | none |
| M18 | match | C | `ui/themes.zig:192` | `SettingsView.swift:208,262` | none |
| M19 | match | G | `ui/welcome.zig:141` | `WelcomeView.swift:111-135` | none |
| M20 | match | G | `assets/icon/MeowTerm.icns`, `scripts/bundle.sh:16` | `BrandMark.swift` | in-app brand mark on Welcome: `look.welcome.mark` present |
| M21 | partial | C | `model/workspace.zig` `isPreview`, `ui/sidebar.zig:448` italic | `WorkspaceView.swift:1613` | No "Keep Open" menu item (a double click keeps). |
| M22 | match | C | `app.zig:335` | SwiftUI default | none |
| R1 | match | C | `ui/window.zig:875`, `ipc` | KORE-LOOK 1.3 | none |
| R2 | match | C | `ui/welcome.zig` | `WelcomeView.swift` | none |
| R3 | match | C | `ui/panel.zig` | `Terminal/TerminalPanelView.swift` | per-shell draft and history: not needed (separate surfaces) |
| R4 | match | C | `ui/zoom.zig`, `look.zig:11` | `Zoom.swift` | none |
| R5 | partial | C | `ui/explorer.zig`, `ui/fileview.zig`, `ui/files.zig` | `Files/` | see 1.4 |
| R6 | partial | C | `ui/boardui.zig` | `Board/` | see 1.4 |
| R7 | match | C | `ui/tabstrip.zig` | `WorkspaceView.swift:34-420` | see M5 |
| R8 | match | C | `ui/groupimage.zig:127` | `TabGroupViews.swift:284-400` | none |

### 1.4 IDE, board and renderer rows (KORE-LOOK R5, R6, phase-6 "Not built")

Each row was checked against `Files/` and `Board/` in Kore and `ui/fileview.zig`, `ui/files.zig`, `ui/explorer.zig`, `ui/boardui.zig`, `model/*` in MeowTerm.

| ID | Feature | Verdict | MeowTerm | Kore | Gap |
| --- | --- | --- | --- | --- | --- |
| F1 | Explorer tree, git status, new file or folder, rename, trash | match | `ui/explorer.zig:703`, `model/filetree.zig`, `model/gitstatus.zig` | `Files/ExplorerView.swift:83-100,664-677` | none found |
| F2 | Explorer context menu: Compress | missing | - | `ExplorerView.swift:673` | no "Compress" in `src/` |
| F3 | Explorer drag and drop between folders and from Finder, Copy or Move confirm, undo | missing | - | `ExplorerView.swift:700-758` | no `NSDraggingDestination` in `src/`; phase-6 confirms |
| F4 | Explorer type-to-find, chained single-child folders, Search tab inside explorer, file watcher | missing | - | `ExplorerView.swift` | phase-6 "Not built" |
| F5 | File tab, text editor, save, save all, auto save, unsaved guard | match | `ui/fileview.zig`, `ui/files.zig`, `model/editbuf.zig` | `Files/CodeEditor.swift`, `UnsavedGuard.swift`, `FileAutoSave.swift` | none found |
| F6 | Find bar (Kore's own, with replace, Opt+Cmd+Return replace all) | differs | `ui/fileview.zig` uses `NSTextFinder` | `Files/EditorFind.swift:212-268` | System find bar, not Kore's look. Replace all key not bound. |
| F7 | Project search: include, exclude, case, word, regex toggles | partial | `model/fileindex.zig:127` case and whole word | `Files/SearchView.swift:52-68` | no regex, no include or exclude fields |
| F8 | Go to File, Go to Line, status "Ln, Col (n selected)" | match | `ui/commands.zig`, `ui/fileview.zig` | `FileEditorView.swift:318-320` | none |
| F9 | Binary and large file states ("This file is binary", "Open Anyway") | missing | opens as hex | `FileEditorView.swift:88-98` | no "Open Anyway", no "Try Again" state in `src/` |
| F10 | Code folding, occurrence highlight, change bars, change peek, breadcrumb menus | missing | - | `Files/Folding.swift`, `FoldRegions.swift`, `CrumbMenu.swift` | phase-6 "Not built" |
| F11 | Syntax: Markdown and markup scanners, Kore's theme roles | partial | `model/syntax.zig` | `CodeEditor.swift` | phase-6 |
| F12 | Renderers image, PDF, media, hex | match | `ui/fileview.zig` | `Files/Renderers/` | none found |
| F13 | Renderers Markdown, JSON tree, CSV and TSV table, notebook, Mermaid, web, Quick Look | missing | - | `MarkdownRenderer`, `JSONRenderer`, `DelimitedRenderer`, `NotebookRenderer`, `MermaidRenderer`, `WebRenderer`, `QuickLookRenderer` | 7 renderers; no `WKWebView` or `QLPreview` in `src/` |
| F14 | Preview tab and Keep Open | partial | see M21 | `WorkspaceView.swift:1613` | menu item missing |
| F15 | Reload Tab drops edits without asking | differs | `ui/fileview.zig` | `Files/FileDocument.swift` | phase-6 notes MeowTerm drops edits; Kore shows Keep Mine, Compare, Reload buttons |
| F16 | Board: sections, tiles, split, attach, move to tab | match | `ui/boardui.zig`, `model/panes.zig` | `Board/` | none found |
| F17 | Board: tile drag by header, density steps, snapping gutters, layout undo, Ctrl+Cmd arrows | missing | - | `Board/BoardLayout.swift`, `BoardTiles.swift` | phase-6 |
| F18 | Board: attach and new section from the tab context menu | missing | - | `WorkspaceView.swift:1539` | menu lacks them (T7) |
| F19 | Board: sidebar urgent state, `meow` board and file commands, reopen a closed board | missing | `ipc/client.zig` has no board verb | `Board/` | phase-6 |

### 1.5 KORE-LOOK.md section 3.4 (46 difference rows) and section 2 (settings)

3.4 rows verified against `look.zig` and the call sites in `ui/sidebar.zig`. Rows not listed here are `match` with the same evidence.

| Row | Verdict | Ev | MeowTerm | Kore | Gap |
| --- | --- | --- | --- | --- | --- |
| 1 | match | C | `look.zig:92-94` | `WorkspaceView.swift:1151-1154` | none |
| 2 | match | C | `look.zig:97` 52 | `:1162-1166` | none |
| 3, 3a, 3b | match | C | `look.zig:98,102,104`, `ui/geometry.zig` | `:1153,1166` | none |
| 4 | match | C | `look.zig:106` 24, `ui/geometry.zig:38` | `:1170` | none |
| 5 | match | C | `look.zig:109` 32 | `:1223-1230` | none |
| 6 | match | C | `ui/sidebar.zig:364` radius 8 | `Metrics.swift:4-13` | none |
| 7 | match | C | `ui/sidebar.zig:417` | `:1483` | none |
| 8 | match | C | `ui/sidebar.zig:417` `tab_hover` 0.5 | `Palette.swift:33` | none |
| 9, 10 | match | C | `ui/sidebar.zig:445-448` regular 13 | `:1625` | none |
| 11, 12 | match | C | `sidebar.mark_x` 12, name x = mark + box + 8 | `:1595-1650` | none |
| 13 | match | C | `config.zig:30` numbering off, terminal symbol | `:1824` | none |
| 14, 15 | match | C | `ui/sidebar.zig:450` `xmark` 9 bold, hit 24 | `:1685-1700` | none |
| 16-20 | match | C | `ui/sidebar.zig:395-411` | `:1275-1322` | none |
| 21 | match | C | `look.zig:211-212` | `Metrics.swift:78-81` | none |
| 22 | partial | C | `ui/titlerow.zig`, `ui/window.zig` | `WorkspaceView.swift:405-440` | see M1, M3 |
| 23 | differs | C | `ui/sidebar.zig:423` draws the line at `rect.x` of a full-width row; `look.sidebar.group_line_x` is never read | `WorkspaceView.swift:1258-1263` | Kore's line sits at the left edge of the already-inset row, so its absolute x is 6+10. MeowTerm x is 6. |
| 24 | match | C | `draw.symbolAt` throughout | `:1280,1700` | none |
| 25 | match | C | `ui/sidebar.zig:524` | `:1263-1270` | none |
| 26 | match | C | `ui/sidebar.zig:529-532` | `Shared/Theme/Board.swift:33` | none |
| 27 | match | C | `ui/sidebar.zig:105` | `TabLooks.swift:16` | none |
| 28 | match | C | `look.alpha.drag_ghost` 0.85 | `:1244-1246` | none |
| 29 | match | C | `ui/sidebar.zig:611,630,651` | `:1332-1357` | none |
| 30 | match | G | `look.alpha.border` used | `FolderWindow.swift` | divider draw not read line by line |
| 31 | match | C | `ui/sidebar.zig:554` | `:974,1295,1700` | none |
| 32 | match | G | `ui/rowanim.zig` | `Motion.swift` | none |
| 33 | match | C | `ui/sidebar.zig:429` | `:1814-1816` | none |
| 34 | match | C | `ui/overlay.zig` | `OptionsMenu.swift` | none |
| 35-40 | match | C | `look.picker`, `look.settings` | `Settings.swift:6-18` | none |
| 41 | match | G | `look.picker.current_h` | `SettingsView.swift:168-173` | row layout not read |
| 42 | match | C | `ui/keys.zig` | `KoreApp.swift:42-47` | none |
| 43 | match | C | no vibrancy | - | none |
| 44 | match | G | `alpha.border`, `tool_hover`, `line` in use | `Palette.swift` | `group_count` token (0.75) never read; count draws `pal.tertiary` as Kore does for non-folded headers |
| 45 | match | C | `look.font` | `Typography.swift` | none |
| 46 | match | C | `look.z` everywhere | `Zoom.swift` | none |

Settings window (KORE-LOOK section 2): size 900x620, list 200, cards, Save bar, Restore Defaults, pages Appearance, Tabs, Windows, Terminal, Text, Notifications, Shortcuts, About, Agents are in `ui/settings.zig` and `model/settings.zig:9-149`. Verdict match for layout rows. The Groups card is at `ui/settings.zig:325-365`. Gap: Kore's page "Agent Tabs" (default emoji per provider, `kore.providerIcons`, `SettingsView.swift:290-313`) has no MeowTerm control; Rohit's own prefs have it empty, so low priority. Kore's collapse tooltip reads "Collapse tabs to icons"; MeowTerm reads "Collapse tabs" (`ui/sidebar.zig:542`).

### 1.6 KORE-AGENT.md rows

| ID | Verdict | Ev | MeowTerm | Kore | Gap |
| --- | --- | --- | --- | --- | --- |
| F1 | match | C | no chat renderer; CLI in a surface | `ChatView.swift:58-59` | none |
| F2 | match | C | `agent/manager.zig:247` detection by foreground pid | `ShellTab.swift:5-9,75-150` | none |
| F3 | match | C | `agent/manager.zig:1309` | `StayAwake.swift` | none |
| F4 | match | C | finish alert from the working edge, `agent/manager.zig`, `alert_policy.zig` | `Chat.swift:291` | none |
| F5, F6 | match | G | `agent/manager.zig`, checkpoint keys `model/settings.zig:144-145` | `Chat.swift:1313-1340` | checkpoint default false by design |
| F7 | match | G | `config.zig:76` `agent-restore`, `agent/restore_match.zig` | `Workspace.swift:1105-1109` | restore may land in another tab if layout changed (phase-agent) |
| F8 | match | G | `default-folder` key `model/settings.zig:115` | none | none |
| F9 | match | G | `agent/listing.zig` | `Core/KiroACP.swift` | none |
| F10 | match | R | `model/history.zig` store and Kore import | `Core/ImportantSessions.swift` | none |
| A1 | match | G | `ui/commands.zig:156` | `Workspace.swift:216-233` | none |
| A2, A3 | match | C | `ui/agentbar.zig:47,382,563`, `agent/control.zig:17` | `ShellTabView.swift:29-57`, `ShellTab.swift:55-65` | two buttons by design (`agent-launch`) |
| A4, A5 | match | G | `agent/control.zig` resume command | `GhosttyChat.swift:104-123` | none |
| A6, A7 | match | G | `agent-path`, `agent-enabled-*` | `CLILocator.swift` | `agent-path` accepted and ignored (phase-agent) |
| A8 | match | C | `agent/manager.zig:247`, `agent/procinfo.zig` | `ShellTab.swift:111-148` | none |
| A9 | match | C | `agent/session_files.zig:23` | `CLISessionReader.swift` | none |
| A10 | differs | C | `ui/sidebar.zig:439-447`, `look.sidebar.agent_row_h` 44 | `WorkspaceView.swift:1158-1161,1736-1766` | Kore detail row has two 12 pt tertiary lines (provider and model; folder, state, agents) and a height of about 66 at 100 percent. MeowTerm shows one 10 pt line in a 44 pt row. Kore's underline is a 2 pt capsule with an animated gradient band, 10 pt inset, 6 pt up (`Shared/Kit/ActivityUnderline.swift:5-23`, `TabActivity`); MeowTerm draws a static 2 pt rectangle 8 pt inset, 3 up. |
| A11 | match | C | "N agents" in detail line; `agent/subagents.zig` | `CLISessionReader.swift:61-75` | opening a sub-agent transcript not built |
| A12 | match | C | `model/settings.zig:123-128` | `KoreSettings.swift:125-153` | none |
| A13, A14 | match | G | `ui/commands.zig` counts agent tabs | `Workspace.swift:483-531` | none |
| A15 | partial | C | `agent/manager.zig:1309`, `ui/agentbar.zig:458`, `ui/titlerow.zig:95` | `StayAwake.swift:345-360`, `StayAwakeButton.swift:1-76` | No "paused" warning dot, no steam animation, no right-click mode menu on the title-row cup (Kore: right-click for modes). |
| A16 | out | - | - | `AccountPopup.swift` | account |
| A17 | partial | C | `model/settings.zig:130-138` | `SettingsView.swift:290-430` | Per-provider default emoji (`kore.providerIcons`) absent. Mode, model, effort present. |
| B1 | match | C | `ui/agentbar.zig:134`, `agent/control.zig` | `ChatStatusBar.swift:64-75`, `GhosttyChat.swift:138-186` | Kiro mode switch restarts the CLI (design) |
| B2, B3 | match | G | `agent/usage.zig`, `ui/agentbar.zig` | `ChatStatusBar.swift:77-213` | `get_usage` unverified against the live CLI |
| B4 | match | G | `ui/agentbar.zig` | `ChatStatusBar.swift:135-163` | none |
| B5 | match | G | `agent/session_files.zig` | `CLISessionReader.swift:264-300` | none |
| B6 | match | G | `ui/agentbar.zig` | `ChatStatusBar.swift:231-253` | none |
| B7, B8 | match | G | `ui/agentbar.zig`, `agent/control.zig` | `ChatStatusBar.swift:93-121` | none |
| B9 | match | C | `agent/control.zig:297` PendingChange | `CLIControl.swift:141-181` | none |
| B10 | match | G | `agent/control.zig`, `ghostty/surface_view.zig` `pressKey` | `GhosttyChat.swift:312-346` | none |
| B11, B12 | match | G | `agent/manager.zig` | `GhosttyChat.swift:219-246` | `history-rename-in-cli` default off by design |
| B13 | match | G | `ui/keys.zig` stop_agent | `ChatView.swift:162-175` | Escape and Ctrl+C keys unverified against live CLIs |
| H1 | match | C | `ui/historyui.zig:77` panel, `ui/history_layout.zig` | `History/HistoryPanel.swift` | none found |
| H2 | match | G | `ui/historyui.zig` open, rename, star, archive | `HistoryPanel.swift:229-322` | none |
| H3 | match | G | `ui/historyui.zig` search, agent, starred, archived | `HistoryPanel.swift:146-227` | none |
| H4 | match | G | `ui/historyui.zig` modal, bulk, two-step delete, Trash | `HistoryModal.swift` | none found |
| H5 | match | G | `ui/historyui.zig:831` | `HistoryPanel.swift:255-280` | none |
| H6, H7 | match | G | `agent/listing.zig`, `model/history.zig`, Kore import | `Core/SessionHistory.swift`, `SessionBulk.swift` | none |
| H8 | partial | G | `ui/historyui.zig` | KORE-AGENT 3.8 | Bulk rename not found (grep "Bulk rename" empty); shift-click range select not confirmed. |
| M1-M4 | match | G | `default-folder`, `agent-*` | `AppModel.swift`, `StayAwake.swift` | none |
| M5 | match | G | `ui/keys.zig` `reload_agent` | `Workspace.swift:442-481` | none |
| M6, M7 | match | G | `stop_agent`, quit counts | `KoreApp.swift` | none |
| M8, M9 | match | G | see I2, X4 | - | none |
| M10 | match | C | Cmd+, Settings | `KoreApp.swift` | none |
| M11 | match | C | `ipc/client.zig` `agent`, `history` | `kore-cli/main.swift` | none |
| M12-M18 | out | - | - | - | note-only rows |


## 2. Look tokens and icons, Kore value beside MeowTerm value

Kore values were re-read from `Shared/Theme/Metrics.swift` and `WorkspaceView.swift`, not copied from KORE-LOOK. MeowTerm values are from `look.zig` and its call sites. A token counts as match when the value is equal and a call site reads it (a script listed which `look.zig` fields no file reads: `space.xxl`, `space.xxxl`, `alpha.group_count`, `sidebar.default_width`, `sidebar.group_line_x`, `title_row.lights_inset_full`, `picker.search_radius`, `settings.emoji_field`, `welcome.pad_h`, `editor.change_bar`, `editor.find_match`).

### 2.1 Fonts (section 3.1)

| Role | Kore | MeowTerm | Verdict |
| --- | --- | --- | --- |
| display | 30 semibold | `font.display` 30 | match (Welcome) |
| body | 13 regular | `font.body` 13 | match |
| bodyMedium | 13 medium, title-row `plus` and `gearshape` (`WorkspaceView.swift:1892`, `SettingsView.swift:606`) | `title_row.symbol` 14, `weight.medium` (`ui/titlerow.zig:99`) | differs: 14 against 13 |
| label | 12 | `font.label` 12 | match |
| labelDigits | 12 monospaced digits (shortcut keys) | `ui/settings.zig:469` `monospacedDigitSystemFontOfSize` at `font.label` | match |
| caption, captionMedium | 11 / 11 medium | `font.caption` 11 | match (medium weight use not checked) |
| glyphClose | 9 bold | `font.glyph_close` 9, `weight.bold` | match |
| page title | title2 semibold | `font.title2` 17 | match |
| code font | Menlo 12 default | Ghostty's own default; `config.zig:344` shows Menlo only in a test | differs by design (KORE-LOOK 2.3 proposes "Ghostty's own") |
| emoji mark | tab 14 in 16, group `size-2` 12 in 14 | `font.tab_emoji` 14, `group_emoji` 12 | match |

### 2.2 Metrics (section 3.2)

| Token | Kore | MeowTerm | Verdict |
| --- | --- | --- | --- |
| Radius chip, control, panel, card | 7, 8, 12, 14 | same (`look.zig:21-26`) | match |
| Space xxs to xxxl | 2, 4, 6, 8, 10, 12, 14, 16 | same | match |
| Stroke hairline, emphasis, quote, cornerMark | 1, 1.5, 2, 1.5 | same | match |
| Shadow | black 35 %, blur 18, y 8 | `ui/overlay.zig:245-249` (value in code, not a `look.zig` token) | match |
| Window default, minimum | 880x760, 360x300 | same | match |
| Title row | 40, min 28, lights 82 (10 in full screen) | `title_row` same; `lights_inset_full` unread | partial: no full-screen shift |
| Sidebar width, collapsed | 220, 160-360, 52 | same | match |
| Row, gap, list pad, header | 30, 4, 6, 24 | same | match |
| Detail row | about 66 (3 lines at 13/12/12 + paddings, `WorkspaceView.swift:1158-1161`) | `agent_row_h` 44 | differs |
| Top bar | 4 + 28 | `strip_h` 32 | match |
| Divider | 1 pt `Theme.border` | `sidebar.divider` 1 | match |
| Drag start, dwell | 4, 300 ms | same | match |
| Close frame, hit | 18, 24 | same | match |
| Dot, spinner, logo tab | 6, 14, 14 | `badge` 6, `mark_box` 14 | match |
| Group chip 22, dot 8, point 6, line 2, swatch 16, ring 3, popup 250, field 28 | | `strip.dot_chip` 22, `group_dot` 8, `group_line_w` 2, `group_popup` 16/3/250/28 | match |
| Group line position | at the left edge of the row after a 10 pt inset (`WorkspaceView.swift:1252-1255`) | `rect.x` of a full-width row (`ui/sidebar.zig:423`), `group_line_x` 6 unread | differs |
| Settings: card 176, preview 64, dot 8, control 220, swatch 22, emoji 60 | | `picker`, `settings` same; `emoji_field` unread | match |
| Menu rows 28, width 280, max 260 | | `overlay.zig` | match (G) |
| Corner marks: arm 20, 30 %, 1.5, 0.18 s | | `stroke.corner_mark` 1.5; draw-in 0.18 s at `ui/overlay_layout.zig:45`; arm 20 and 30 % not confirmed | match (G) |
| Zoom 0.6-2.5 step 0.1 | | `look.zoom` | match |
| Welcome 480, 380, 56, 32, 5 | | `look.welcome` | match |
| Explorer 260, 180-480, header 34 | | `look.explorer` | match |
| Terminal panel 240 or 40 %, min 120, header 32, list 150 | | `look.panel` | match |
| Animation 0.15 s ease-out fade | | `ui/overlay.zig:4,214,219` 0.15 s; `ui/rowanim.zig` | match (G) |
| Vibrancy | none | none | match |
| Title bar | hidden, toolbar only in full screen | transparent bar, no toolbar | partial |

### 2.3 Colours and derived fills (section 3.3)

| Item | Kore | MeowTerm | Verdict |
| --- | --- | --- | --- |
| Built-in Kore palette (background `#111113` ... accent `#6AB1E7`, group colours) | `Appearance.swift:66-70,36-40` | no built-in palette (theme only, KORE-PARITY A2) | differs by design |
| Role derivation (5, 9, 14 % mixes, contrast 4.5 and 4.0, danger, accent, light) | `Appearance.swift:52-98` | `ui/theme.zig:74` | match (unit tested) |
| border 9 %, borderFocused 22 % | `Palette.swift:17` | `alpha.border`, `border_focused` | match |
| tabHover surface 50 % | `Palette.swift:33` | `alpha.tab_hover`, `ui/sidebar.zig:417` | match |
| toolHover surfaceHover 60 % | `Palette.swift:35` | `alpha.tool_hover`; title-row buttons use it, Kore's `NewTabButton` and `SettingsButton` fill `Theme.surface` instead (`WorkspaceView.swift:1894-1896`) | differs for plus and gear only |
| selected row `surface`, hover 60 % | `Rows.swift:15-25` | `ui/sidebar.zig:417` | match |
| selectedFocused accent 16 %, accentLine 60 % | | `alpha.line` 0.6 used; 16 % not found | partial |
| commandFill, dangerFill 14 % / 24 % | | not found as tokens | missing (used only by chat buttons) |
| group wash 15 %, line 85 %, count 75 %, target fill 10 %, dash [4,3] | `TabGroupTheme.swift` | `alpha.group_wash/line/target`; `group_count` unread | partial: count colour unused |
| dimmed 0.7, off 0.4, unread 0.5 | | `alpha.disabled` 0.4 | partial |
| Dragged row 0.85 | `WorkspaceView.swift:1244-1246` | `alpha.drag_ghost` | match |

Sidebar row look (end of 3.3), side by side:

| Part | Kore | MeowTerm | Verdict |
| --- | --- | --- | --- |
| Active fill, radius | `surface`, 8 | `ui/sidebar.zig:417` `surface`, 8 | match |
| Mark | box 14 at x 12 (+10 member inset), emoji 16 | `ui/sidebar.zig:431-436` same | match |
| Gap, name | 8, 13 regular, text when active else secondary, tab colour overrides | `:437-448` | match |
| Close | `xmark` 9 bold, 18 box at row right, shown on hover or active, 24 hit | `:450` | match |
| Member row | inset 10 from the row's left, fill and line inside the inset | full-width fill, mark indented | differs |
| Group header | 24, padding 8, gap 6, chevron 12 tertiary in 10, mark 14, name 12 group colour, count 12 tertiary, close always | `:385-413` | match |
| Drop line, dwell outline, badge | accent 1.5 capsule; fill 10 % + dash; 6 pt dot at (5,-5) | `:524-532`, `:429` | match |
| Collapsed | mark centred, no close | `:424-427,437` | match |
| Duplicate-title parent label | tertiary 12, head truncation (`WorkspaceView.swift:1463,1631`) | not found | missing |
| Deleted file title | strikethrough (`:1623`) | not found | missing |
| Preview tab | italic title | `:448` | match |

### 2.4 Icons (section 4.1)

Checked by grepping each symbol name as a string in `src/`.

| Symbol group | Verdict | Note |
| --- | --- | --- |
| `sidebar.left`, `xmark`, `chevron.right/down/left/up`, `terminal`, `plus`, `gearshape`, `square.grid.2x2`, `paintpalette`, `textformat.size`, `bell`, `keyboard`, `magnifyingglass`, `checkmark`, `arrow.counterclockwise`, `circle.fill`, `checkmark.circle`, `folder`, `pencil`, `trash`, `arrow.clockwise`, `rectangle.compress.vertical`, `doc.badge.plus`, `folder.badge.plus`, `doc`, `lock`, `ellipsis`, `clock` | match | each string found in `src/` |
| `exclamationmark.triangle.fill` (tab warning), `exclamationmark.circle.fill`, `stop.fill` (board tile state and stop) | missing | not found. Tab warning serves chat states; board tile state symbols are board only. |
| `rectangle.split.2x1`, `rectangle.split.1x2` (board split menu) | missing | MeowTerm board menu has split items without these glyphs |
| `xmark.circle` (explorer clear) | missing | |
| `arrow.up`, `arrow.down`, `arrow.turn.down.right`, `text.badge.checkmark` (editor find bar) | missing | system find bar used |
| `minus.magnifyingglass`, `plus.magnifyingglass`, `arrow.left.and.right` (PDF toolbar), `waveform` (media), `line.3.horizontal.decrease` (JSON filter) | missing | system `PDFView` and `AVPlayerView` controls; JSON renderer absent |
| Emoji presets | match | identical list, `ui/sidebar.zig:105` |
| `😀` group icon button opening the system palette | missing | no `orderFrontCharacterPalette` |
| `❯` theme card prompt, `✓` | match (G) | `ui/themes.zig` |
| Corner marks, dots, spinner | match (G) | `ui/draw.zig`, `ui/overlay.zig` |
| `AppIcon.svg` and BrandMark | match | `assets/icon/`, `assets/logos/` |
| Provider logos | match | `assets/logos/claude.svg`, `kiro.svg` |
| `cup.and.saucer`, `sidebar.squares.left` (MeowTerm additions) | n/a | not in Kore; `cup.and.saucer` stands in for Kore's custom cup |

## 3. Fresh sweep of Kore for anything the three spec docs do not list

Method: grepped `Sources/KoreUI` for `keyboardShortcut`, `AppStorage`, `"kore.`, `.help(`, `.contextMenu`, `onDrop`, `onKeyPress`, `NSHapticFeedback`, `.animation`, `Button("`, then read the hit sites for the sidebar, title row, tab row, Welcome, Terminal panel, Files and Settings. Chat, account, link, usage, import and Dev* gallery files were ignored.

| # | Kore item | Where | MeowTerm | Verdict |
| --- | --- | --- | --- | --- |
| S1 | Title-row folder name, 12 pt secondary, middle truncation, tooltip full path | `WorkspaceView.swift:421-427` | none (`ui/titlerow.zig:78-101`) | missing |
| S2 | Right-click on the title-row `+`: New Tab, New Board | `:415-417` | none | missing |
| S3 | Title-row `plus` and `gearshape`: 13 medium, hover fill `surface` | `:1892-1896`, `SettingsView.swift:606` | 14 medium, hover `surface_hover` at 60 % | differs |
| S4 | Tab title of a duplicate gets a tertiary parent-folder label | `:1463,1631` | none | missing |
| S5 | Deleted file shows a struck-through title | `:1623` | none | missing |
| S6 | Member rows inset 10 pt, line at the inset edge | `:1252-1255` | full-width fill | differs |
| S7 | Detail row: two 12 pt lines, about 66 pt, animated underline | `:1158-1161,1736-1766`, `ActivityUnderline.swift` | one 10 pt line, 44 pt, static bar | differs |
| S8 | Collapse tooltip "Collapse tabs to icons" | `:1225` | "Collapse tabs" | differs (text) |
| S9 | Emoji & Symbols palette from the group icon editor | `TabGroupViews.swift:394` | prompt only | missing |
| S10 | Tab menu "Keep Open", "Attach to <board>", "New Section" | `:1514-1560` | absent | missing |
| S11 | Group header menu: Edit Group…, New Tab in Group, Ungroup | `:1301-1309` | different set, no "Edit Group…" | partial |
| S12 | `New Window` is Opt+Cmd+1 and opens Welcome | `KoreApp.swift:258-259` | Cmd+N plain window; Welcome has no key | differs |
| S13 | Full-screen: title row moves down with the sliding title bar (`NSToolbar "kore.titlebar"`) | `:1995-2085` | none | missing |
| S14 | Pinch zoom in file viewers | `Shared/Kit/PinchZoom.swift` | no `magnify` or pinch handler in `src/` | missing |
| S15 | Stay Awake cup: steam while holding, cold cup waiting, warning dot paused; right-click modes | `StayAwakeButton.swift:1-76` | two cup states only | partial |
| S16 | `Reopen Closed Window` | `KoreApp.swift:222`, `Workspace.swift:102-109` | none | missing |
| S17 | Project search include and exclude fields, regex toggle (Opt+Cmd+C, W, R) | `Files/SearchView.swift:52-68` | case and whole word only | partial |
| S18 | Find bar replace and replace all (Opt+Cmd+Return) | `Files/EditorFind.swift:212-268` | system find bar | differs |
| S19 | Explorer: Compress, drag and drop, type to find, collapse or expand all toggle | `ExplorerView.swift:87,673,700-758` | absent (Collapse via button only) | missing |
| S20 | Binary and large file states with Open Anyway | `FileEditorView.swift:88-98` | hex dump | missing |
| S21 | Renderers: Markdown, JSON, CSV or TSV, notebook, Mermaid, web, Quick Look | `Files/Renderers/` | absent | missing |
| S22 | Code folding, occurrence highlight, change bars and peek, breadcrumb menu | `Folding.swift`, `FoldRegions.swift`, `CrumbMenu.swift` | absent | missing |
| S23 | Board layout: header drag, density steps, snapping, undo, Ctrl+Cmd arrows | `Board/BoardLayout.swift` | absent | missing |
| S24 | Settings page "Agent Tabs": default emoji per provider | `SettingsView.swift:290-313` | absent | missing |
| S25 | Shortcut keys in monospaced digits | `Typography.swift:37` | `ui/settings.zig:469` | match |
| S26 | Terminal font default Menlo 12 | `KoreSettings.swift:87-95` | Ghostty default | differs by design |
| S27 | Dirty-file dot instead of close mark | `WorkspaceView.swift:1685` | `ui/sidebar.zig:450` | match |
| S28 | Kore's `help` on Welcome recent rows (full path) | `WelcomeView.swift:159` | not checked | unknown |
| S29 | Kore chat features inside shells: ignore | - | - | out |

Settings keys: Kore's `UserDefaults` keys that are not chat (`kore.theme`, `kore.codeFont`, `kore.verticalTabs`, `kore.verticalTabsWidth`, `kore.verticalTabsCollapsed`, `kore.tabLooks`, `kore.alert.*`, `kore.providerIcons`, `zoomByDisplay`, `stayAwake.*`, `recentFolders`, `openTabs.*`, `explorer.*`) all map to a MeowTerm key except `kore.providerIcons` (S24).

Shortcuts: all Kore menu shortcuts have a MeowTerm default (`ui/keys.zig:107-170`) except these differences: Opt+Cmd+1 (S12), Cmd+, Account (replaced by Settings), Shift+Cmd+R (Reload Window, used for Rename Tab), Cmd+\ (Kore: split tile; MeowTerm: toggle sidebar), Opt+Cmd+C, W, R (project search toggles, S17), Opt+Cmd+Return (replace all, S18), Shift+Cmd+A (Agents button, chat only).

## 4. Gap list as work packages

Order: what Rohit sees first (look), then menus and keys, then feature gaps, then the large missing blocks. Sizes: S = under about 150 lines of Zig, M = 150 to 600, L = over 600. "Rows closed" uses the IDs above (spec rows) and S-numbers (sweep).

| WP | Title | Size | Files touched | Rows closed |
| --- | --- | --- | --- | --- |
| WP1 | Sidebar row look: member inset, agent detail row, tooltip text | M | `ui/sidebar.zig` (draw at 415-450, tooltip 542), `ui/geometry.zig` (`rowHeight`, `rowTop`, `isTall`), `look.zig` (`agent_row_h`, `group_line_x`), `agent/manager.zig` (`sidebarInfo`: split the line in two), `ui/rowanim.zig` (underline animation), `model/workspace.zig` (duplicate-title parent), tests in `ui/geometry.zig` | T4, row 23, A10, S4, S5, S6, S7, S8 |
| WP2 | Title row: folder name, `+` menu, button style, full screen | M | `ui/titlerow.zig` (draw 78-101, right click 148), `ui/geometry.zig` (`TitleButton`), `ui/window.zig` (full-screen notifications, `NSToolbar` or title-bar observer), `look.zig` (`lights_inset_full`), `ui/overlay.zig` (menu) | M1, M3, W4, row 22, S1, S2, S3, S13 |
| WP3 | Context menus and group editor entry | S | `ui/sidebar.zig` (`buildMenu` 773-822), `ui/grouppop.zig`, `model/workspace.zig` (`keep`) | T7, G2, M6, M21, F14, S10 (Keep Open only), S11 |
| WP4 | Menu keys and windows: New Window key, Reopen Closed Window, Emoji palette | S | `app.zig` (menu 277-371), `ui/keys.zig`, `ui/window.zig`, `model/workspace.zig`, `ui/sidebar.zig` ("Other…" path), `ui/grouppop.zig` | K1, W6, G5, S9, S12, S16 |
| WP5 | Stay Awake button states and right-click menu | S | `ui/titlerow.zig`, `agent/manager.zig:1309`, `ui/agentbar.zig:458` | A15, W8 (note), S15 |
| WP6 | Agent leftovers | S | `model/settings.zig` (provider emoji key), `ui/settings.zig`, `ui/historyui.zig` (bulk rename, range select), `agent/subagents.zig` (open transcript) | A17, H8, A11 (sub-agent tab), S24 |
| WP7 | Find and search like Kore | M | `ui/fileview.zig` (own find bar with replace), `ui/files.zig` and `model/fileindex.zig` (regex, include, exclude), `ui/keys.zig` (Opt+Cmd+C, W, R, Return) | F6, F7, I2, S17, S18 |
| WP8 | File states: binary, large, reload with prompt | S | `ui/fileview.zig`, `model/textfile.zig` | F9, F15, S20 |
| WP9 | Explorer operations | M | `ui/explorer.zig`, `model/filetree.zig` (Compress via `ditto` or `zip`, drag and drop with confirm and undo, type to find, watcher) | F2, F3, F4, S19 |
| WP10 | Pinch zoom and shortcut-key polish in viewers | S | `ui/fileview.zig` (`magnifyWithEvent:`) | S14 |
| WP11 | Renderers: Markdown, JSON tree, CSV and TSV, notebook, Mermaid, web, Quick Look | L | `ui/fileview.zig` (split into one file per renderer), `model/` parsers, `scripts/bundle.sh` (mermaid.min.js resource) | F13, S21, I3 |
| WP12 | Editor depth: folding, occurrence highlight, change bars and peek, breadcrumb menus, Markdown and markup syntax | L | `ui/fileview.zig`, `model/editbuf.zig`, `model/syntax.zig`, `model/gitstatus.zig` | F10, F11, S22 |
| WP13 | Board layout: header drag, density steps, snapping, undo, Ctrl+Cmd arrows, sidebar urgent state, `meow board` and `meow file` verbs | L | `ui/boardui.zig`, `model/panes.zig`, `ui/keys.zig`, `ipc/ops.zig`, `ipc/client.zig`, `ui/sidebar.zig` | F17, F19, S23 |
| WP14 | Hand check list for Rohit (no code) | - | none | every `match` row marked `C` or `G` whose look has not been seen on screen: sidebar rows and group lines, title row, Settings window, Welcome, panel, overlay menus and corner marks, tooltips, notification banner, Dock folder drop, IME, `get_usage`, Escape and Ctrl+C stop keys |

WP1 and WP2 first because every window shows them. WP3 to WP6 are each under a day and touch files WP1 and WP2 already open. WP7 to WP10 only matter when a file tab is open. WP11 to WP13 are the three blocks that Kore has and MeowTerm lacks outright; each is larger than any WP above it.

Unclosed by any package, by decision or design: tab warning and board tile state symbols (chat or board-only states), per-provider emoji (WP6 closes it if wanted), `L3` default icon per foreground command (Kore has no such feature), the code-font default (Menlo in Kore, Ghostty's own in MeowTerm), Kore's built-in "Kore" palette.

## 5. Counts

Rows matched out of rows in scope. Grouped table lines such as "3, 3a, 3b" or "A2, A3" are expanded to their IDs.

| Source | In scope | match | partial | differs | missing | out (not counted) |
| --- | --- | --- | --- | --- | --- | --- |
| KORE-PARITY section 2 rows (A, T, G, L, K, N, X, Z, W, I) | 67 | 55 | 9 | 1 | 2 | 0 |
| KORE-PARITY section 5 rows (B1 to B14) | 14 | 14 | 0 | 0 | 0 | 0 |
| KORE-LOOK section 1.2 and 1.3 (M1 to M22, R1 to R8) | 30 | 24 | 5 | 0 | 1 | 0 |
| IDE, board and renderer rows (F1 to F19, added by this audit) | 19 | 5 | 3 | 2 | 9 | 0 |
| KORE-LOOK section 3.4 (rows 1 to 46) | 46 | 44 | 1 | 1 | 0 | 0 |
| KORE-AGENT (F, A, B, H, M rows) | 58 | 54 | 3 | 1 | 0 | 8 |
| **Spec rows total** | **234** | **196** | **21** | **5** | **12** | 8 |

**196 of 234 spec rows match (84 percent).** 38 do not: 21 partial, 5 differs, 12 missing.

| Other tables | Rows | match | partial | differs | missing | other |
| --- | --- | --- | --- | --- | --- | --- |
| Fonts (2.1) | 10 | 8 | 0 | 2 | 0 | 0 |
| Metrics (2.2) | 26 | 22 | 2 | 2 | 0 | 0 |
| Colours and derived fills (2.3) | 11 | 5 | 3 | 2 | 1 | 0 |
| Sidebar row look (2.3) | 11 | 8 | 0 | 1 | 2 | 0 |
| Icons (2.4, by symbol group row) | 12 | 6 | 0 | 0 | 6 | 0 |
| Fresh sweep (section 3, S1 to S29) | 29 | 2 | 3 | 7 | 15 | 1 unknown, 1 out |

The sweep rows overlap the spec rows (S6 and T4 are the same gap, S10 and T7 too), so they are not added to the 234. Sweep rows with no spec row: S1, S2, S3, S4, S5, S8, S14, S24 and the two search and find rows S17 and S18 (the spec only names I2). Together with the 38 non-matching spec rows these form the work packages in section 4.

## 6. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | No screenshots, no launch (instruction). A `match` is a code match only. |
| Whether the code builds and the 253 unit tests pass | No `zig build` (instruction). The reports say they passed at their time; later edits are not covered. |
| Rows verified from a phase report only (`Ev` = R: T14, G3, G6, B1, B2, B3, B5, B7, agent F10) | The report names the check, the code was not re-read. |
| Per-line equality of every `ui/sidebar.zig` hit and every Kore view | Sidebar rows, group header, title row and `look.zig` were read in full; Settings, History, Welcome, panel and Files were located by grep and read in part. |
| Kore `Board/*`, `Files/Renderers/*`, `Files/CodeEditor.swift` internals | Listed by file and by menu strings only. WP11 to WP13 sizes are estimates from file sizes. |
| Kore `ActivityUnderline` timing, `Motion` curves, `StayAwakeButton` art | Read the head of the file only. |
| Kore Welcome row tooltip (S28) | Not compared. |
| Live CLIs (Claude, Kiro) for the agent bar, stop keys, `get_usage`, approval detection | No agent was started (instruction). |
