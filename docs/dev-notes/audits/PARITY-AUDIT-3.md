# MeowTerm vs Kore parity audit, round 3

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. No sub-agents, no temp files. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Round 2 is `docs/PARITY-AUDIT-2.md`; fix reports are `docs/fix-d-report.md`, `fix-e-report.md`, `fix-f-report.md`.

## 0. Method and limits

| Term | Meaning |
| --- | --- |
| match | The code exists and does what the Kore row does. I found the function or call site and read it or grepped for it. |
| partial | The code exists, a named part is absent. |
| differs | The code exists and gives a different result from Kore. |
| missing | grep and reading found no code. |
| by design | A decision on record (phase reports, DESIGN.md, fix reports, AUDIT-2 section 7). Not counted as a gap. |
| new | Not in AUDIT-2 or any fix report. Ids `P1` to `P17` below. |

| Step | What | Where |
| --- | --- | --- |
| 1 | Re-checked the 16 open spec rows and the 29 gap rows (N1 to N34) of AUDIT-2 against the code now. I did not use the fix reports as proof; each claim was located in the code (function exists at the file:line named, and the behaviour read where it matters). | section 2 |
| 2 | Regression sample in the files rounds D to F edited: `app.zig` menus, `ui/keys.zig` defaults, `ui/fileview.zig` (status row, fold, peek, editor), `ui/panel.zig`, `ui/sidebar.zig`, `ui/tabstrip.zig`, `ui/boardui.zig`, `ui/explorer.zig`, `ui/esearch.zig`, `ui/render/*`, `model/editbuf.zig`, `look.zig` | section 3 |
| 3 | Classified every "rows left" item of the three fix reports | section 4 |
| 4 | Fresh sweep of Kore: `KoreApp.swift` (all commands, Dock menu, quit alert), `WorkspaceCommands.swift`, `Files/CodeEditor.swift` (decorations, keys), `Files/ExplorerView.swift`, `Files/SearchView.swift`, `Files/FileEditorView.swift`, `Files/Renderers/{Markdown,Delimited,JSON,Notebook,Web}Renderer.swift`, `Board/BoardMenus.swift`, `Terminal/ShellTabView.swift`, `Settings/SettingsView.swift`, `Shared/Theme/{Metrics,Files}.swift`, `WorkspaceView.swift` tooltips, `WelcomeView.swift` | sections 5 and 6 |

Limits:

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | Every verdict is a code read. A match is a code match; nothing was seen on screen. |
| No `zig build`, no `zig build test` | The pass counts (336, 351, 369) in the fix reports are not confirmed here. |
| Kore side for system menus | Kore's SwiftUI app gets default menu items (About, Hide Others, Enter Full Screen, Window items) from SwiftUI. I inferred those from SwiftUI's defaults, not from Kore source. Marked "inferred". |
| Files not re-read | Agent manager, history panel, themes, IPC, config parsing, Settings page internals other than Text and Tabs. They stay as AUDIT-1 and AUDIT-2 scored them. |

## 1. Summary

| Source | In scope | match | partial | differs | missing | by design |
| --- | --- | --- | --- | --- | --- | --- |
| Spec rows (234), AUDIT-2 said 217 match | 234 | **226** | 7 | 0 | 0 | 1 (L3) |
| Sweep rows N1 to N34 of AUDIT-2 | 31 | **30** | 1 (N9) | 0 | 0 | 3 (N15, N25, N34) |
| New rows found in round 3 (P1 to P17) | 17 | 0 | 8 | 5 | 4 | 0 |

**226 of 234 spec rows match (96.6 percent)**, up from 217 (92.7 percent). **30 of 31** sweep rows match. The 17 new rows are what a fresh read of Kore found that no document listed.

| Count | AUDIT-2 | Round 3 |
| --- | --- | --- |
| Gap rows (partial, differs, missing) | 45 | 7 spec + 1 sweep + 17 new = **25** |
| Size of the biggest gap | M (three) | M (editor look, CSV and JSON grids, Markdown) |
| L packages | 1 (WP5 renderers) | none |

**Is there a gap a user would notice?** Yes, six, none of them blocking:

| # | What a user sees | Row |
| --- | --- | --- |
| 1 | Folded code unfolds on every edit, and a fold shows no ` ⋯ ` chip. | P3 |
| 2 | The editor has no indent guide lines. | P2 |
| 3 | The change peek (click on a gutter bar) is a small menu with the old text; Kore shows a bordered box with old and new lines. | P4 |
| 4 | CSV opens in the system table (system header, no row numbers, no cell selection or copy, no column drag); JSON opens in the system outline view. Kore draws both by hand. | P8, P9 |
| 5 | A Markdown file shows no pictures and no Mermaid diagram inline; links to other files do not open them. | P6 |
| 6 | ⇧⌘G makes a new tab group everywhere, so Find Previous cannot use its Kore key. | P1 |

Smaller ones: no tooltips in the Search view, no About or Enter Full Screen item in the menus, a Markdown link is not drawn in the accent colour. Nothing found is a missing Kore feature of size (no L block is left).

## 2. AUDIT-2 open rows, re-checked in code

### 2.1 The 16 open spec rows

| ID | AUDIT-2 | Now | Evidence now | Left |
| --- | --- | --- | --- | --- |
| K1 Menu keys, Vertical Tabs, Stay Awake submenu | partial | match | `app.zig:326-331` Stay Awake and submenu "Stay Awake Mode" (four modes, `:232`); `app.zig:383-385` View ▸ Vertical Tabs; `ui/keys.zig:144` Opt+Cmd+1 | none |
| T1 View ▸ Vertical Tabs | partial | match | `app.zig:383`, handler `toggleVerticalTabs` `:237` | none |
| F17 Board layout | partial | match | `model/boardlayout.zig:301` `snapTick`, `:350` `roomPull`, `:387` `preview`; `ui/boardui.zig:353` `drawGhost`, `:641` `incomingDrop`; `ui/window.zig:431` `onGrip`; `model/boardhist.zig:200` `needsRevive`; `model/panes.zig:563` `openSlot` | rows left in 4.3 |
| F12 Hex, PDF, media, image | partial | match | `ui/render/hex.zig` (406 lines), `model/hexview.zig`; `ui/render/pdf.zig` (607), `ui/render/bar.zig`; `ui/render/media.zig` (160); `ui/render/image.zig` (417); `ui/fileview.zig:428` `headIsBinary` | rows left in 4.3 |
| F5 Editor commands | partial | match | `model/editbuf.zig:253` `typeChar`, `:276` `backspace`, `:304` `selectLine`, `:311` `deleteLines`, `:321` `moveLines`; keys `ui/keys.zig:189-198`; menu `app.zig:416-424`; `isEditorAction` `ui/keys.zig:309` | none |
| F8 Status row, Quick Open | partial | match | `model/statusrow.zig`, `ui/fileview.zig:1738` `statusMenu`, `:3277` `convertIndent`; `ui/files.zig:201` `qoQuery`, `ui/picker.zig:365` `drawMarkedHead` | none |
| X4, R3 Terminal panel | partial, differs | match | `ui/geometry.zig:346` `panelHeader`; `ui/panel.zig:51` `tooltipFor`, `:200` `hasExited`, `:214` `renameActive`, `:293` `showShellMenu` | none |
| Selected-focused 16 % | partial | match | `look.zig:98`, used `ui/sidebar.zig:469` (fill only when `st.kbd`, ring kept) | none |
| F10 Fold, occurrence, bars, peek, crumbs | partial | **partial** | crumb tooltips done (`ui/fileview.zig` `viewTip`); fold, peek, git still open | P3, P4, P5 |
| F11 Syntax | partial | **partial** | theme roles done (`ui/fileview.zig:247-258` `kindColor`); Markdown link colour and multi-line tag open | P11 |
| F13 Renderers | partial | **partial** | SVG, Mermaid file, PDF, media, JSON filter, CSV sort, failure notice done; Markdown, notebook, CSV grid, JSON tree open | P6 to P9 |
| R5, R6 Aggregates | partial | **partial** | follow F10, F13 | - |
| N4 Notification banner | partial | **partial** | `notify.zig:134` exists; delivery unseen | hand check |
| X1 IME | partial | **partial** | `ghostty/surface_view.zig`; unseen (English-only decision) | hand check |
| L3 Default icon per command | by design | by design | not a Kore feature | - |

Counts: 9 moved to match (K1, T1, F17, F12, F5, F8, X4/R3 counted once each as in AUDIT-2's 16, selected-focused), 7 stay partial. The 16 rows are the 10 open rows of round 1 plus the 6 downgraded in AUDIT-2 section 3; L3 sits outside them.

### 2.2 Sweep rows N1 to N34

| ID | Kore item | Now | Evidence now |
| --- | --- | --- | --- |
| N1 | View ▸ Vertical Tabs | match | `app.zig:383` |
| N2 | Stay Awake Mode submenu | match | `app.zig:326-331`, checked state `:234-260` |
| N3 | Status row, interactive | match | `ui/fileview.zig:1361` draw, `:1738` menu, `model/statusrow.zig` |
| N4 | Real encoding name | match | `model/statusrow.zig:43` `encodingName` |
| N5 | Code font in editor and renderers | match | `ui/render/common.zig:34` `monoFont`, `ui/fileview.zig:214` |
| N6 | Crumb tooltips | match | `ui/fileview.zig` `crumbAt`, `viewTip` (tooltip registered `:303`) |
| N7 | Syntax colours from theme roles | match | `ui/theme.zig:72,101` roles from ANSI; `ui/fileview.zig:247` |
| N8 | Editor commands | match | see F5 |
| N9 | Agent turn marks | partial | `agent/session_files.zig:580` Claude, `:643` Kiro; `ui/explorer.zig:379` `drawTouch`; path row and notice bar in `ui/fileview.zig`. Left: the hover text "Changed by <agent>" in the explorer is not drawn (`grep "Changed by"` finds nothing); "View changes" has no list to open (no chat, by design) |
| N10 | Unsaved dot on the Explorer button | match | `ui/titlerow.zig:143`, `model/workspace.zig:507` |
| N11 | Quick Open recents, `:` mode, accent, empty states | match | `model/recents.zig`, `ui/files.zig:201,169,248`, `model/fileindex.zig:150` |
| N12 | Hex renderer | match | `ui/render/hex.zig:355` `load` |
| N13 | SVG renderer | match | `ui/render/web.zig:149` `buildSvg`, `model/renderkind.zig:42` |
| N14 | Terminal panel | match | see X4 |
| N16 | Deleted-file tint | match | `ui/sidebar.zig:499`, `ui/tabstrip.zig` |
| N17 | Welcome title, row tooltip | match | `ui/welcome.zig:80,218`, `ui/draw.zig:82` `Face.semibold` |
| N18 | Board section Merge Into | match | `ui/boardui.zig` section menu (`Merge Into` item), `model/panes.zig:481` `mergeSection` |
| N19 | Board tile menu densities, glyphs, "Remove from" | match | `ui/boardui.zig:786-787` glyphs and keys, density items, remove title built from `displayTitle` |
| N20 | `rectangle.split.2x1`, `.1x2` | match | `ui/boardui.zig:786-787` |
| N21 | Tabs start past a docked explorer | match | `ui/geometry.zig:161` `setDock`, `stripX0` |
| N22 | Strip slide while dragging, chip working point | match | `ui/strip_layout.zig:195` `dragTarget`; `agent/manager.zig:228` `groupState` |
| N23 | Trash dialog wording, folder items hidden | match | `ui/explorer.zig:1051,1255` |
| N24 | Tab menu items by tab kind | match | `ui/sidebar.zig:861-888` |
| N26 | Image markup | match | `ui/render/image.zig:167` `updateBar`, `:258` `drawStroke` |
| N27 | PDF toolbar, thumbnails, find; media controls | match | `ui/render/pdf.zig:199-200` toolbar items, `:284` `openFind`, `:444` `drawThumbs`; `ui/render/media.zig:97` |
| N28 | JSON search and path copy; CSV sort | match | `ui/render/jsontree.zig:250` `openFilter`, `model/jsonindex.zig:122` `path`; `ui/render/delimited.zig:52` `sortChanged`. Kore's CSV grid has no filter (fix F read it) |
| N29 | Renderer failure notice | match | `ui/fileview.zig:414,1748`, `model/jsonindex.zig:183` |
| N30 | Compare as the changes modal | match | `ui/fileview.zig:2467` `drawCompare` |
| N31 | Theme warning role | match | `ui/theme.zig:72,101`, `ui/titlerow.zig:148` |
| N32, N33 | Welcome and Settings windows content-sized | match | style masks `ui/welcome.zig:208` (1,2,4, full-size content), `ui/settings.zig:790` (1,2,4); no resize bit (8) |
| N15, N25, N34 | | by design | AUDIT-2 section 7 |

### 2.3 AUDIT-2 table 1.5 leftovers

| Row | Now | Evidence |
| --- | --- | --- |
| Icons `rectangle.split.2x1`, `.1x2` | match | `ui/boardui.zig:786-787` |
| Icons `plus.magnifyingglass`, `minus.magnifyingglass`, `arrow.left.and.right`, `waveform`, `line.3.horizontal.decrease` | match | `ui/render/image.zig:181-183`, `ui/render/pdf.zig:197-200`, `ui/render/media.zig:80`, `ui/render/jsontree.zig:222` |
| `group_count` token | match | removed from `look.zig` (no Kore consumer found) |
| Unread tokens `xxl`, `group_count`, `search_radius`, `emoji_field`, `pad_h` | match | removed |
| `look.alpha.dimmed` (0.7), `look.alpha.unread` (0.5) | partial | defined `look.zig:100-101`, read by no code. Kore reads `Theme.dimmed` only on the empty-tab brand mark (`WorkspaceView.swift:1833`); MeowTerm has no empty tab. Harmless |

## 3. Regression sample

| Area | File | Checked | Finding |
| --- | --- | --- | --- |
| App menus | `app.zig:316-446` | every item against `KoreApp.swift:204-340` (New Tab, New Board, Close, Reopen, Close Window, next and previous, Go to Tab 1-9, Move Tab, Open Folder, New Window ⌥⌘1, Save, Save All, Auto Save, Go to File, Go to Line, Show/Hide Explorer, Search, Reload, Stop, Terminal items, zoom) | all present. Labels differ in three places: "Close" for Kore's "Close Tab", "Reload Agent" for "Reload Tab" (⌘R also reloads the file in front), "Move Tab Up/Down" for "Move Tab Right/Left" (same keys ⌃⇧PgDn/PgUp, `ui/keys.zig:161-162`). Dock menu: `applicationDockMenu:` registered `app.zig:456` |
| Key table | `ui/keys.zig:131-232` | duplicates against the menu's hard-coded keys | **one collision**: ⇧⌘G is `new_group` (`ui/keys.zig:166`, menu `app.zig:359` key `G`) and also Find Previous (`app.zig:379`). Menu order puts File before Edit, so New Group wins. Kore: ⇧⌘G is Find Previous (`Files/CodeEditor.swift:1561`) and has no group key. New row P1 |
| Quit and unsaved guard | `app.zig:152-173`, `ui/files.zig:431` | against `KoreApp.swift:100-127`, `UnsavedGuard.swift` | match (Save, Don't Save, Cancel; quit confirm) |
| Auto save | `ui/fileview.zig:824,1205,1215` | against `FileAutoSave.swift` | match: 750 ms delay, default on (`config.zig:61`) |
| Status row, find bar, notice bar | `ui/fileview.zig:1361-1362,1495-1760,1215` | strings against `FileEditorView.swift:88-98,243-272` | "This file is missing", "can't read this file", "was deleted on disk", "Auto Save couldn't", "Try Again" all present |
| Explorer | `ui/explorer.zig:512-522,1026-1075` | header tooltips, menu, keys | match. "Changed by" hover missing (N9) |
| Search view | `ui/esearch.zig` | against `SearchView.swift` | "Searching… N results" (`:742`), "10,000+ results", "No results found", "Clear filters" present. **No tooltips at all**: grep for `tip`, `Match Case`, `Include and exclude` in `ui/esearch.zig` finds nothing; `ui/explorer.zig:512` `buttonTip` covers the header buttons only. New row P10 |
| Terminal panel | `ui/panel.zig`, `ui/geometry.zig` | claimed functions exist | match |
| Sidebar, strip tooltips | `ui/sidebar.zig:623-640`, `ui/tabstrip.zig:637-646` | against `WorkspaceView.swift:974,1002,1295,1700,1901` | match (strip close tip reads "Close Tab", Kore "Close tab": trivial) |
| Board | `ui/boardui.zig:735-830` | against `Board/BoardMenus.swift:57-131` | section and tile menus match item for item. Keys differ by design (⌥⌘\) |
| Welcome | `ui/welcome.zig`, `look.zig:253-260` | against `WelcomeView.swift`, `Metrics.swift:53-58` | width 480, content 380, 5 recents, pitch 32 match |
| Look tokens | `look.zig:385-392` | strip `tab_min` 48, `tab_max` 220, `tab_named` 90, `tab_letters` 72, `overflow` 36 | match `Metrics.swift:96-109` |
| Settings Text and Tabs pages | `ui/settings.zig:340-415` | Text size, Code font, Sample, "Make a group", "Edit a group" | match in content. Wording differs slightly: "Right-click a tab, Add to Group…" against Kore "Right-click a tab ▸ Add Tab to Group…" (`SettingsView.swift:282`). Kore's "Redraw everything" row has no MeowTerm counterpart (a restart card stands in) |
| Syntax | `model/syntax.zig:352-427` | Markdown scanner tokens against `Syntax.swift:247-291` | fenced code and code spans map to string, as Kore. A Markdown link text maps to `function` (plain) and its URL to `constant` (keyword colour); Kore draws the whole link in the accent (`Files.swift:73-100`). Row P11 |
| Editor decorations | `ui/fileview.zig:710-760` | against `CodeEditor.swift:1032-1124` | current line, bracket pair, occurrences present. **Indent guides absent** (`grep -i guide` finds only an explorer comment). Row P2 |
| Folding | `ui/fileview.zig:830-831,1116,1126,2913-2962` | against `Folding.swift`, `CodeEditor.swift:1012-1015` | fold, unfold, ⌥⌘[ ⌥⌘] work. `textDidChange` calls `unfoldAll` on every edit (shortcut comment at `:830`). No ` ⋯ ` chip. Row P3 |
| Change peek | `ui/fileview.zig:3036-3075` | against `CodeEditor.swift:420-466` | a menu: header line, up to 12 old lines, "Copy Previous Text". Kore: bordered box with old and new lines (`DiffView`) and a close ×. Row P4 |
| Git | `ui/fileview.zig:2896` | `linechanges.read` called inline | main thread. Row P5 |
| CSV renderer | `ui/render/delimited.zig:105-135` | against `DelimitedRenderer.swift` (776 lines) | `NSTableView` with system header cells and grid. No row-number gutter, no cell selection, no TSV copy, no column drag or fit (its own header says "shortcut: no cell selection or column drag"). Row P8 |
| JSON renderer | `ui/render/jsontree.zig:321` | against `JSONRenderer.swift` | `NSOutlineView` subclass (system look). Row P9 |
| Markdown renderer | `ui/render/markdown.zig:1-81`, `model/mdrender.zig:2-8` | against `MarkdownRenderer.swift:35-72,196-300` | images show alt text only; a Mermaid fence shows as code; no HTML blocks; no nested quotes; no link-to-file open (grep for `clickedOnLink`, `followLink` finds nothing). Row P6 |
| Notebook | `model/notebook.zig:3` | | image and HTML outputs are a one-line note. Row P7 |
| Stale comment | `model/fileops.zig:8` | | says chained folders are not built; `ui/explorer.zig:645-657` builds them. Comment only |

## 4. Rows left in the fix reports

### 4.1 Fix D section 3

| Row | Status | Evidence |
| --- | --- | --- |
| Working spinner (A17 second half) | match | `ui/draw.zig:129` `spinner` (round E closed it) |
| Rename on a board tab stays enabled | by design | needed to rename a board; fix D note |
| Tile menu keys ⌥⌘\ | by design | AUDIT-2 section 7 |
| "Exited" label shows briefly | by design | MeowTerm removes a finished shell (X2) |
| Panel read-only entries | by design | N15 |
| Selected-focused, dimmed alphas | match (fill), partial (alphas unread) | 2.1, 2.3 |
| Status row for rendered files | match | `ui/fileview.zig:1653` (fix F) |
| Go to Line in the status menu opens the prompt | match | `ui/files.zig:169` `goToLine` now uses `:` mode |
| Panel list scrolling | match | `ui/geometry.zig:415` `panelListMax` (fix E) |

### 4.2 Fix E section 3

| Row | Status | Evidence |
| --- | --- | --- |
| Kiro turn marks | match | `agent/session_files.zig:643` `kiroTurnTouches` (fix F). Format read from existing session files; correctness against a live Kiro session unchecked |
| Counts from transcript, not git | partial | `agent/session_files.zig:580`: a shell-written file is not marked, `Write` counts every line, 128 KB tail only |
| "View changes" on the turn mark | by design | no chat, no changes list |
| Pulsing point | match | `ui/rowanim.zig:18` `pulseAlpha`, `ui/explorer.zig:379` |
| Sub-agent avatar on a turn mark | missing | `shortcut:` in `ui/explorer.zig` `drawTouch`; needs the avatar set. Minor |
| Board tab spinner | partial | accent point stays |
| Quick Open detail cut at head | match | `ui/picker.zig:365` `drawMarkedHead` |
| Tab dwell groups two tabs | match | `ui/tabstrip.zig:486` `restingOn`, `:496` `dwellFired` |
| Dragged tab glides into its slot | match | `ui/tabstrip.zig:581` |
| Dimmed and unread alphas | partial | tokens only |

### 4.3 Fix F section 3

| Row | Status | Note |
| --- | --- | --- |
| Room pull: giving tile not pressed live | partial | outline drawn, layout changes on release |
| Grip cursor is the system resize cursor | partial | Kore draws its own |
| Strip tab onto a board from the vertical sidebar | partial | only the horizontal strip drags onto a board |
| Compare: one file | match | as Kore (`changes = [change]`) |
| CSV `Row n, Col m` fact | missing | needs a cell selection (P8) |
| PDF place and strip state not kept while the tab hides | partial | |
| Hex font is the system monospaced one, not the Code font | partial | `ui/render/hex.zig:6` shortcut |
| Image toolbar: Kore's full density only; no compact rows; copy at point size | partial | |
| Media: play position not kept; rotation not applied | partial | |
| JSON Lines line numbers; values do not wrap; Kore draws the tree by hand | partial | the by-hand part is P9 |
| Failure notice caret not placed on the bad line | partial | |
| Pulsing mark sub-agent avatar | missing | as 4.2 |

## 5. Fresh sweep: new rows

| # | Kore item | Where in Kore | MeowTerm | Status | Size | WP |
| --- | --- | --- | --- | --- | --- | --- |
| P1 | ⇧⌘G is Find Previous; no key for New Group | `Files/CodeEditor.swift:1561` | `ui/keys.zig:166` and `app.zig:359` bind ⇧⌘G to New Group, ahead of Find Previous (`app.zig:379`) | differs | S | 1 |
| P2 | Indent guides: 1 pt lines at each indent stop, a blank line keeps the line above's | `Files/CodeEditor.swift:1124-1198` | not drawn | missing | S | 2 |
| P3 | ` ⋯ ` chip after a folded line, a click opens it; folds survive edits (`foldsEdited`); a search hit or go-to-line opens only the fold it lands in | `Files/CodeEditor.swift:34-36,254,1012-1015`, `Folding.swift:104` | no chip; `unfoldAll` on every edit (`ui/fileview.zig:831`), on go to line (`:1116`) and on reveal (`:1126`) | partial | M | 2 |
| P4 | Change peek: bordered box under the line with old and new lines and a close × | `Files/CodeEditor.swift:420-466` | menu of the old lines (`ui/fileview.zig:3036`) | differs | M | 2 |
| P5 | Git changes off the main thread | `Files/CodeEditor.swift:378` | `linechanges.read` inline (`ui/fileview.zig:2896`) | partial | S | 2 |
| P6 | Markdown: pictures from the folder, Mermaid blocks drawn, HTML blocks, nested quotes, links to files open in a preview tab | `Files/Renderers/MarkdownRenderer.swift:35-72,168-300,314-360` | text only; `shortcut:` comments `ui/render/markdown.zig:4`, `model/mdrender.zig:4` | partial | M | 4 |
| P7 | Notebook: image and HTML outputs | `Files/Renderers/NotebookRenderer.swift` | one-line note (`model/notebook.zig:3`) | partial | S | 4 |
| P8 | CSV grid: own drawing, sticky header, row-number gutter, column drag and double-click fit, cell selection, TSV copy, "cut short" note row | `Files/Renderers/DelimitedRenderer.swift:4-6,91-760` | system `NSTableView`; sort only (`ui/render/delimited.zig`) | differs | M | 3 |
| P9 | JSON tree drawn by hand; JSON Lines line numbers | `Files/Renderers/JSONRenderer.swift` | system `NSOutlineView` (`ui/render/jsontree.zig:321`) | differs | M | 3 |
| P10 | Search view tooltips: "Match Case (⌥⌘C)", "Match Whole Word (⌥⌘W)", "Use Regular Expression (⌥⌘R)", "Include and exclude", file path, "Line n" | `Files/SearchView.swift:55-60,251,293` | none | missing | S | 5 |
| P11 | Markdown link drawn whole in the accent; markup tag over several lines | `Shared/Theme/Files.swift:73-100`, `KoreCore/Syntax.swift:286,319` | link text plain, URL in keyword colour (`model/syntax.zig:352-427`); multi-line tag is a `shortcut:` | partial | S | 2 |
| P12 | System menu items SwiftUI adds: About, Hide Others, Show All, Enter Full Screen, Window ▸ Zoom, Bring All to Front, window list; Edit ▸ Delete, Emoji & Symbols | inferred from SwiftUI defaults; not in Kore source | none of these in `app.zig:316-446` (grep for `toggleFullScreen`, `About`, `arrangeInFront`, `hideOtherApplications` finds nothing outside Settings About page) | missing | S | 1 |
| P13 | Menu labels: "Close Tab", "Reload Tab", "Move Tab Right/Left" | `KoreApp.swift:213,314,243-246` | "Close", "Reload Agent", "Move Tab Up/Down" | differs | S | 1 |
| P14 | Explorer hover on a turn mark: "Changed by <agent>" | `Files/ExplorerView.swift:495` | none | missing | S | 5 |
| P15 | Settings wording: "Right-click a tab ▸ Add Tab to Group…"; "Redraw everything" row | `Settings/SettingsView.swift:282,479` | shorter text; no row | partial | S | 5 |
| P16 | Dimmed and unread alpha tokens read by no code | `Shared/Theme/Palette.swift:69` | `look.zig:100-101` | partial | S | 6 |
| P17 | Sub-agent avatar on explorer turn marks | `Shared/Kit/AgentAvatar.swift` | `shortcut:` in `ui/explorer.zig` | partial | S | 6 |

Counts: partial 8 (P3, P5, P6, P7, P11, P15, P16, P17), differs 5 (P1, P4, P8, P9, P13), missing 4 (P2, P10, P12, P14).

## 6. Gap list as work packages

Order: look first, then keys and menus, then features. S under about 150 lines of Zig, M 150 to 600, L over 600.

| WP | Title | Size | Files | Rows |
| --- | --- | --- | --- | --- |
| 1 | Keys and menus: move New Group off ⇧⌘G (Kore has no key for it; `ui/keys.zig:166` and `app.zig:359`); add About, Hide Others, Show All, Enter Full Screen, Window ▸ Zoom, Bring All to Front, Edit ▸ Emoji & Symbols; label the three menu items as Kore does | S | `app.zig` (316-446), `ui/keys.zig` (166, 372) | P1, P12, P13 |
| 2 | Editor look: indent guides, ` ⋯ ` fold chip, folds kept across edits and opened one at a time by search or go to line, change peek as a bordered old and new diff box with close ×, git read off the main thread, Markdown link colour | M | `ui/fileview.zig` (710-760, 830, 1116, 1126, 2896, 2913-2962, 3036), `model/fold.zig`, `model/linechanges.zig`, `model/syntax.zig` (352-427) | P2, P3, P4, P5, P11 |
| 3 | Own CSV grid and JSON tree: sticky header, row numbers, column drag and fit, cell selection with TSV copy, "cut short" note, hand-drawn tree, JSON Lines numbers | M | `ui/render/delimited.zig`, `ui/render/jsontree.zig`, `model/csv.zig` | P8, P9, fix F CSV fact |
| 4 | Markdown and notebook: inline pictures, Mermaid blocks, HTML blocks, nested quotes, links open files, notebook image outputs | M | `ui/render/markdown.zig`, `model/mdrender.zig`, `ui/render/notebook.zig`, `model/notebook.zig`, `ui/render/web.zig` (`buildMermaid`) | P6, P7 |
| 5 | Search tooltips, "Changed by" hover, Settings wording | S | `ui/esearch.zig`, `ui/explorer.zig` (`tooltipFor`, `drawTouch`), `ui/settings.zig` (365-366) | P10, P14, P15 |
| 6 | Renderer and board polish from the fix F list: grip cursor, hex in the Code font, PDF and media place kept, image toolbar densities, failure caret on the bad line, avatar on turn marks, drag onto a board from the vertical sidebar | M | `ui/window.zig`, `ui/render/{hex,pdf,media,image}.zig`, `ui/fileview.zig`, `ui/explorer.zig`, `ui/sidebar.zig` | 4.3, P16, P17 |
| 7 | Hand-check list for Rohit | - | none | every row whose look is unseen: all of D, E and F's checklists, plus notification banner (N4), IME (X1), `bundle.sh` exit 127 on first build after a compile (fix C section 0, unexplained) |

No package is L. WP1 is first because the key collision changes what a key does today. WP2 is next because the fold, guide and peek gaps sit in the file view every user opens.

## 7. By design (not gaps)

AUDIT-2 section 7 stands unchanged. Items added by rounds D to F:

| Item | Where recorded |
| --- | --- |
| Rename stays enabled on a board tab | fix D section 3 |
| "Exited" shows only briefly; a finished shell is removed | fix D section 3, X2 |
| "View changes" on a turn mark (no changes list, no chat) | fix E section 3 |
| A tile dropped on another tile's middle swaps inside the board | fix F section 3 |
| Compare shows one file, as Kore | fix F section 3 |
| Kore Link, Handoff, Account, Usage, import writers, `kore-cli` (N34) | KORE-PARITY.md:153 |

## 8. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshots |
| `zig build`, `zig build test` | not run (instruction) |
| Kore's SwiftUI default menu items | not in Kore source; row P12 is inferred |
| Behaviour of the typing hook, find bar, strip slide, spinner, pinch, drag and snap, Room pull, PDF, hex | code exists; effect unseen |
| Whether a real Kiro session file has the keys `kiroTurnTouches` reads | no Kiro session started |
| Agent manager, history, themes, IPC, config parsing | outside this round's file list; carried from AUDIT-1 and 2 |
| Kore `Mermaid`, `Web`, `Media`, `QuickLook` renderer internals | located by file and by MeowTerm feature name, not compared line by line |
