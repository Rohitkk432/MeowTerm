# MeowTerm vs Kore parity audit, round 2

Read-only. 2026-12-02 (morning IST). Nothing was built, run, launched, screenshotted, committed or sent input. No sub-agents. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Round 1 is `docs/PARITY-AUDIT.md`; fix reports are `docs/fix-a-report.md`, `fix-b-report.md`, `fix-c-report.md`.

## 0. Method and limits

| Term | Meaning |
| --- | --- |
| match | The code exists and does what the Kore row does. I read the function or the call site named. |
| partial | The code exists, a named part is absent. |
| differs | The code exists and gives a different result from Kore. |
| missing | No code found by reading or grep. |
| by design | A decision on record (phase reports, DESIGN.md, a fix report). Not counted as a gap. |
| new | Not in round 1 or in any fix report. |

What I did:

| Step | What | Evidence |
| --- | --- | --- |
| 1 | Re-read the code for all 38 non-match rows of round 1 | section 2 |
| 2 | Re-read edited files for regressions: `ui/sidebar.zig` (rows 440-530, menus 830-975), `ui/titlerow.zig` (60-283), `ui/geometry.zig` (120-230), `ui/explorer.zig` (menu, keys, trash), `ui/esearch.zig` keys, `ui/fileview.zig` (status row, editor commands, codeFont), `ui/boardui.zig` menus, `ui/panel.zig`, `app.zig` menus, `ui/keys.zig` defaults, `ui/render/*`, `model/renderkind.zig` | section 3 |
| 3 | Classified every "rows left" item of the three fix reports | section 4 |
| 4 | Fresh sweep of Kore: `KoreApp.swift`, `WorkspaceView.swift` (TabBar, VerticalTabs, TabItem menus), `FolderWindow.swift`, `Files/*` (editor, explorer, QuickOpen, status row, notice, renderers), `Board/BoardMenus.swift`, `Terminal/TerminalPanelView.swift`, `WelcomeView.swift`, `Settings/*`, `StayAwakeButton.swift`, `Shared/Theme/Files.swift`, `Appearance.swift` | section 5 |

Not re-read: the 158 round-1 match rows outside the files above (agent manager, history panel, themes, settings page internals, IPC). They stay as round 1 scored them. I did not confirm any fix report claim by running code; every verdict below is a code read. Line numbers in the fix reports have drifted by a few lines in places; the code is where they say.

## 1. Summary

| Source | In scope | match | partial | differs | missing | by design |
| --- | --- | --- | --- | --- | --- | --- |
| Round 1 spec rows (234) | 234 | **217** | 15 | 1 | 0 | 1 |
| Round 1 non-match rows (38) after the fix rounds | 38 | 27 | 10 | 0 | 0 | 1 |
| Round 1 match rows downgraded by this audit | 196 | 190 | 5 | 1 | 0 | 0 |
| New rows found in the sweep (section 5, N1 to N34; 3 by design and 2 unchecked left out) | 29 | 0 | 4 | 9 | 16 | 3 |

**217 of 234 spec rows match (93 percent)**, up from 196 (84 percent). 27 of the 38 open rows closed, 6 rows that round 1 scored as match do not hold, 1 is by design (L3). The sweep found 34 more rows round 1 never listed: 29 are gaps (16 missing, 9 differs, 4 partial), 3 are by design, 2 were not checked.

| Count | Round 1 | Round 2 |
| --- | --- | --- |
| Rows that are a gap (partial, differs, missing) | 38 | 16 spec rows + 29 new rows = 45 |
| Size of the biggest gaps | three L blocks (renderers, editor depth, board) | none left at L; largest is M (Terminal panel look, renderer leftovers, editor commands) |

Still true: nothing was seen on screen. A match is a code match.

## 2. Round 1 non-match rows, re-checked in code

### 2.1 KORE-PARITY, KORE-LOOK 1.2 and 1.3, 3.4, KORE-AGENT

| ID | Round 1 | Now | MeowTerm evidence | Kore | What is left |
| --- | --- | --- | --- | --- | --- |
| T4 | differs | match | `ui/sidebar.zig:461` `tab_rect` inset by `member_indent` 10 (`look.zig:128`); fill, hover, border, ring, underline use it (`:464-468`, `:514`) | `WorkspaceView.swift:1247-1262` | none |
| row 23 | differs | match | line drawn at `rect.x` (`ui/sidebar.zig:461-463`), outside the inset. Kore pads, then overlays the line on the padded view: x is the row's outer edge. Fix A note 1 is right | `:1252-1255` | none |
| T7, M21, F14 | partial | match | `ui/sidebar.zig:847-925`: Keep Open (preview only), Rename…, Open Sub-agent Transcript, Tab Icon, Tab Colour, Attach to <board> (+ New Section), rule, Add or Move Tab to Group, Remove from Group, rule, Close Tab | `:1514-1560` | Kore shows Rename, Icon, Colour, Attach for non-agent tabs only; MeowTerm shows them on every tab. "None" stands in for "Agent Logo" and "Other…" is extra. Minor |
| G2, M6 | partial | match | `ui/sidebar.zig:933-938` Edit Group…, New Tab in Group, Ungroup | `:1301-1309` | none |
| G5 | partial | match | `ui/grouppop.zig:90` `orderFrontCharacterPalette:` | `TabGroupViews.swift:394` | landing in the field is unseen |
| K1 | partial | partial | `app.zig:289-291`, `ui/keys.zig:144` Opt+Cmd+1 = New Window (Welcome); Cmd+N = New Terminal Window | `KoreApp.swift:258-259` | View ▸ Vertical Tabs menu item missing (N1). Stay Awake Mode submenu missing (N2). Reload Window and Stop for files are by design |
| W4, M3, row 22, M1 | partial or missing | match | `ui/geometry.zig:127-157` (`titleReach`, `setFullScreen`, `explorerButtonX` 10 vs 82), `ui/window.zig:755-795` `measureReach` and title-bar observer; folder name `ui/titlerow.zig:112-121`, tooltip `:259-262`; `+` menu `:262-270` | `WorkspaceView.swift:395-440` | Kore has no NSToolbar here either. Position of the folder name with the strip on is a length estimate (`ui/titlerow.zig:78-90`): check by eye |
| W6 | missing | match | `ui/commands.zig:375-378` falls to `window.reopenWindow()` (`ui/window.zig:1128`) | `Workspace.swift:102-109` | none |
| A10 | differs | match | 66 pt row (`look.zig:108`), name + two 12 pt tertiary lines (`ui/sidebar.zig:495-503`), hairline border (`:466`), band underline `ui/draw.zig` `activityBand`, `ui/rowanim.zig` | `:1158-1161,1736-1766` | underline is 2 pt slices, not a gradient (comment `shortcut:` in `ui/draw.zig`) |
| A15 | partial | match | cup symbols, warning dot, tooltip, right-click modes: `ui/titlerow.zig:129-141,188-225`, `agent/manager.zig:1523-1530` | `StayAwakeButton.swift:1-76` | none (Kore has no steam animation either, only the symbol) |
| A17 | partial | match | `config.zig:243-246` `agent-icon-claude`, `agent-icon-kiro`; `model/settings.zig:139-140` | `SettingsView.swift:290-313` | MeowTerm shows the emoji on a working tab too (Kore: idle only) |
| H8 | partial | match | `ui/historyui.zig:922` `manager.bulkRename`, `:892-900` bulk star, archive | KORE-AGENT 3.8 | none |
| A11 | partial | match | `ui/sidebar.zig:856-864` Open Sub-agent Transcript | `CLISessionReader.swift:61-75` | opens in `less`, not a tab view (by design) |
| L3 | missing | by design | - | none in Kore | not a Kore feature |
| N4 | partial | partial | `notify.zig:134` | - | banner delivery unseen |
| X1 | partial | partial | `ghostty/surface_view.zig` | `GhosttySurfaceView.swift` | marked-text IME untested (English-only decision) |

### 2.2 IDE, board and renderer rows (F1 to F19)

| ID | Round 1 | Now | MeowTerm evidence | What is left |
| --- | --- | --- | --- | --- |
| F2 Compress | missing | match | `ui/explorer.zig:1032` item, `:1300` `compressPath`, `model/fileops.zig` `compress` | none |
| F3 Drag and drop | missing | match | `ui/explorer.zig:690` `beginDrag`, `dragPerform`, undo stack `:75-76`, `model/fileops.zig` `transfer`, `undo` | drop on an upper name of a chain; move across volumes (EXDEV) |
| F4 Type to find, chain, search tab, watcher | missing | match | `ui/explorer.zig:905` `typeFind`, `:1268` `watched`; `model/filetree.zig:24-29` chain; `ui/esearch.zig` | agent touch marks (N9) |
| F6 Find bar | differs | match | `ui/fileview.zig:1495-1760` own bar, toggles, replace, Replace All Opt+Cmd+Return; menu `app.zig:355-361` | none |
| F7, I2 Project search | partial | match | `ui/esearch.zig` header (include, exclude, case, word, regex), `:491-511` Opt+Cmd+C, W, R; `model/regex.zig` (864 lines), `model/search.zig`, `model/gitignore.zig` | no lookbehind, named groups, `\p{}`; ASCII case folding |
| F9 Binary and large | missing | match | `ui/fileview.zig:1258-1272` states and buttons, `:527` Open Anyway | binary files no longer get a view at all: see F12 |
| F10 Fold, occurrence, bars, peek, crumbs | missing | partial | `model/fold.zig`, `model/occurrence.zig`, `model/linechanges.zig`, `ui/fileview.zig:2359-2605` | fold chip ` ⋯ `; folds reset on edit; peek is a menu, not Kore's diff under the line; git on the main thread; crumb tooltips "Files beside X" absent (N6) |
| F11 Syntax | partial | partial | `model/syntax.zig` `scanMarkdown`, `scanMarkup` | colours differ: Kore maps keyword to ANSI 5, type to 6, string to 2, number to 3 of the theme (`Settings/Appearance.swift:69-71`, `Shared/Theme/Files.swift:73-100`); MeowTerm uses accent and `group[3]` (`ui/fileview.zig:216-226`) (N7) |
| F13 Renderers | missing | partial | `ui/render/{markdown,delimited,jsontree,notebook,web}.zig`, `model/renderkind.zig:35-46` | SVG renderer missing (Kore `WebRenderer.swift:24-27`); see section 3 for the rest |
| F15 Reload | differs | match | `ui/fileview.zig` `reload`, `reloadInPlace`, notice bar `:1215` Compare, Reload, Keep Mine | notice naming the agent (N9) |
| F17 Board layout | missing | partial | `model/boardlayout.zig:64,115,216,229`, `model/boardhist.zig`, `ui/boardui.zig:389-481` | ghost of the drop, chip pinned at 30 pt, snap ticks, undo across a closed terminal, Room pull, drag a strip tab onto a board (fix-c section 2) |
| F18 Attach | missing | match | `ui/sidebar.zig:884-925` `T_ATTACH` | none |
| F19 Board CLI, urgent mark, reopen | missing | match | `ipc/client.zig:415,511` `planBoard`, `planFile`; `agent/manager.zig:127` `boardState`; `model/workspace.zig:744` `pushClosed` | none |
| R5, R6 | partial | partial | aggregates of F-rows | close with the rows above |

Round 1 table 1.5 and section 2 rows with non-match verdicts:

| Row | Round 1 | Now | Note |
| --- | --- | --- | --- |
| Settings page "Agent Tabs" | missing | match | `model/settings.zig:139-140`, `ui/settings.zig` Agents page, card "Default icon" |
| Collapse tooltip | differs | match | `ui/sidebar.zig:622` "Collapse tabs to icons" |
| Fonts `bodyMedium` | differs | match | `look.title_row.symbol` 13, medium |
| toolHover plus and gear | differs | match | `ui/titlerow.zig:127` solid `surface` fill |
| Detail row 66 | differs | match | `look.zig:108` |
| Title row full-screen shift | partial | match | `ui/geometry.zig:144-157` |
| Duplicate-title parent, deleted file title | missing | match (strike) | `ui/sidebar.zig:484-492`; Kore also tints deleted titles with `Theme.Git.deleted`, MeowTerm has no token (N16) |
| selectedFocused accent 16 % | partial | partial | explorer rows use it (`ui/explorer.zig:519`); sidebar keyboard ring uses `alpha.line` 0.6 stroke only |
| `group_count` 0.75 | partial | partial | `look.zig:93` still read by nothing; count draws tertiary |
| Icons `rectangle.split.2x1`, `.1x2` | missing | missing | not in `src/` (N20) |
| Icons `plus.magnifyingglass`, `minus.magnifyingglass`, `arrow.left.and.right`, `waveform`, `line.3.horizontal.decrease` | missing | missing | PDF, media, JSON toolbars (N27) |
| Icons `arrow.up`, `arrow.down`, `arrow.turn.down.right`, `text.badge.checkmark`, `xmark.circle`, `rectangle.expand.vertical` | missing | match | `ui/fileview.zig:1739-1745`, `ui/settings.zig:287`, `ui/explorer.zig:463` |
| Icons `exclamationmark.triangle.fill`, `exclamationmark.circle.fill`, `stop.fill` | missing | by design | chat and board-tile states |
| Unread `look.zig` tokens | 11 names | 5 names | still unread: `emoji_field`, `group_count`, `pad_h`, `search_radius`, `xxl` |

## 3. Regression sample of round 1 match rows

| Row | Round 1 | Now | Finding |
| --- | --- | --- | --- |
| T1 Vertical tabs toggle | match | partial | Kore has View ▸ Vertical Tabs (`KoreApp.swift:62,298-301`). MeowTerm has only the Settings switch (`model/settings.zig:103`); no item in `app.zig:344-355` |
| F12 Renderers image, PDF, media, hex | match | partial | Hex is gone. Kore's `HexRenderer` takes every non-text file (`Files/Renderers/HexRenderer.swift:548`, offset, 16 bytes, ASCII, "Offset 0x… (n bytes selected)", size). Fix B put Kore's "This file is binary" state in its place (`ui/fileview.zig:1258`), which Kore shows only when no renderer takes the file. No `hex` in `ui/fileview.zig` or `ui/render/` |
| F12 PDF, media | match | partial | `ui/render/pdf.zig` (22 lines) is a bare `PDFView`; Kore's `PDFRenderer.swift` (522 lines) has zoom out, actual size, zoom in, fit width, thumbnails, go to page, find with Match Case, previous, next. `ui/render/media.zig` (17 lines) is a bare `AVPlayerView` |
| F12 Image | match | partial | zoom, fit, pan, pinch done (`ui/render/image.zig`). Kore's `ImageRenderer.swift:121-125` also has markup strokes, undo (⌘Z) and copy (⌘C) |
| F5 Editor, save, auto save | match | partial | Editor commands of `Files/CodeEditor.swift:1296-1580` absent: auto-closing brackets and quotes, step over a closer, wrap selection, delete a pair with Backspace, Backspace to the tab stop, ⌘] and ⌘[ shift lines, ⌘L select line, ⇧⌘K delete lines, ⌥↑ and ⌥↓ move lines, ⇧⌥↑ and ⇧⌥↓ copy lines, ⌥Z word wrap, trimmed editor context menu (`CodeEditor.swift:977-990`), Esc closes the peek. `editbuf.zig` has newline, indent, outdent, toggle comment only |
| F8 Go to File, Go to Line, status row | match | partial | Status row (`ui/fileview.zig:1350-1362`) is static text, left "Ln, Col  Modified", right "indent  UTF-8  LF  language", tertiary. Kore (`FileEditorView.swift:306-352`): right-aligned secondary items, "(n selected)", clickable Go to Line, indentation menu with Convert Indentation, line ending menu, language menu, real encoding name. MeowTerm prints "UTF-8" even for a Latin-1 or UTF-16 file. Quick Open (`ui/files.zig:136-165`, `ui/picker.zig`): no recently-opened list on empty input, no `:` line mode (Go to Line is a separate prompt `:120`), no empty-state text (Kore `QuickOpen.swift:100-116`) |
| X4, R3 Terminal panel | match | partial | `ui/panel.zig:262-300`: header is the terminal glyph and the shell title, buttons pencil, plus, chevron up or down for maximize, trash, xmark (hide). Kore: "Terminal" label, title with context menu, pencil, "Read only · running", Stop, "Exited", spacer, plus, `arrow.up.left.and.arrow.down.right` maximize, `chevron.down` hide, rule, trash in danger on hover (`TerminalPanelView.swift:89-132`). MeowTerm shows the shell list always; Kore only with more than one entry (`:70`). No tooltips (Kore: "New terminal (⌃⇧`)", "Maximize terminal", "Hide terminal (⌃`)", "Close terminal"). Rename is a prompt, not an inline field (`ui/panel.zig:245`). No right-click menu (Rename…, Use Default Name). No per-row close on hover. No sash hover colour |
| M1 / W8 Title row | match | match | verified. One new gap: Kore's Explorer button carries a status dot when any file has unsaved edits (`ExplorerView.swift:23-32`); `ui/titlerow.zig:123-139` draws none (N10) |
| T7 menu, sidebar rows, group header | match | match | no regression found in `ui/sidebar.zig` |
| Explorer rows, menu, keys | match | match | menu items identical (`ui/explorer.zig:1026-1038`); trash dialog says "Move to Trash?" (Kore: "Are you sure you want to delete “name”?" / "You can restore it from the Trash."); Open and Open with Default App are disabled on folders (Kore hides them) |
| Board menus | match | partial | `ui/boardui.zig:585-632`: section menu lacks Merge Into; tile menu lacks the three density items (Chip, Card, Full, current checked), the split glyphs and keys, and the item reads "Remove from Board" not "Remove from <name>" (`Board/BoardMenus.swift:64-131`) |
| Welcome | match | partial | title drawn `.bold` (`ui/welcome.zig:78`), Kore `Chrome.display` is 30 semibold; recent rows have no tooltip with the full path (`WelcomeView.swift:159`) |

## 4. Fix report "rows left"

### 4.1 Fix A (section 2)

| Item | Status | Evidence |
| --- | --- | --- |
| Explorer button glyph | match | `ui/draw.zig:337` `explorerGlyph`, used `ui/titlerow.zig:139` |
| Order of the title-row buttons | match | `ui/geometry.zig:175-188` |
| Folder name position with strip on | partial | estimate `ui/titlerow.zig:78-92`; unseen |
| S10 Attach, New Section; Agent Logo | match (Attach, New Section); by design (Agent Logo) | `ui/sidebar.zig:884-925` |
| Underline gradient | partial | slices, `ui/draw.zig` comment |
| Deleted file tint | missing | `ui/sidebar.zig:493` strikes only |
| selectedFocused 16 %, group count colour, dimmed alphas | partial | section 2.2 |
| Provider emoji on a working tab | partial | `ui/sidebar.zig:354` comment `shortcut:` |
| Warning colour | partial | `ui/titlerow.zig:84` fixed `#E1C08D`; Kore `Theme.warning` = theme ANSI 3 (`Appearance.swift:70`) |

### 4.2 Fix B (section 2)

| Item | Status | Evidence |
| --- | --- | --- |
| Chained folders | match (closed by fix C) | `model/filetree.zig:24-29` |
| Search skips `.gitignore` | match (closed by fix C) | `model/fileindex.zig:8,37` |
| Regex features | partial | no lookbehind, named groups, possessive, `\p{}`; ASCII folding |
| Latin-1, UTF-16 | match (closed by fix C) | `model/textfile.zig:144,261`; status row still prints "UTF-8" (N4) |
| Compare panel look | partial | one file, no file list or sticky header |
| Notice bar naming an agent | missing | needs turn data (N9) |
| Move across volumes by drop | partial | EXDEV |
| Drag auto scroll, several rows | by design | Kore has neither |
| "Searching… N results" while walking | partial | count starts at first hit |
| Pinch with the gutter | partial | ruler numbers do not grow |
| Page zoom restored per tab | partial | kept while the tab lives |
| Image toolbar (pen, colours, undo) | missing | N26 |

### 4.3 Fix C (section 2)

| Item | Status |
| --- | --- |
| Board: ghost preview of a drop | missing |
| Board: card is a live terminal | by design (a terminal has no summary) |
| Board: chip keeps 30 pt at any window size | partial (ratio) |
| Board: snap ticks and labels | missing (divider turns accent) |
| Board: undo across a closed terminal | missing (history clears) |
| Board: Room pull | missing |
| Board: drag a tile onto the tab strip | partial (menu and ⌥⌘T do it) |
| Board: drag a strip tab onto a board | missing |
| Chained folders: drop on upper name, ← →, tooltip, Return renames chosen name | partial |
| Folding: ` ⋯ ` chip, folds kept across edits | missing |
| Change peek: Kore's diff panel; bars on every edit; git off the main thread | partial |
| Occurrence highlight under find fills | partial |
| Renderer failure notice | missing |
| Markdown: Mermaid fences, HTML blocks, nested quotes, images | partial |
| JSON: search, path copy; CSV: sort, filter | missing |
| Notebook: image and HTML outputs | partial (one-line note) |
| Web page: network block by policy tag, not content rules | partial |
| Mermaid: diagram size follows zoom; status says only "Mermaid diagram" | partial |
| Search honouring a global ignore file | partial |

## 5. Fresh sweep of Kore

New rows. None of these appears in round 1 or a fix report as a row. "WP" is the work package in section 6.

| # | Kore item | Where | MeowTerm | Status | WP |
| --- | --- | --- | --- | --- | --- |
| N1 | View ▸ Vertical Tabs menu toggle | `KoreApp.swift:62,298` | none; Settings switch only | missing | 3 |
| N2 | Stay Awake ▸ Toggle and "Stay Awake Mode" submenu in the app menu | `StayAwakeButton.swift:63-76` | one item "Stay Awake" (`app.zig:337`) cycles | partial | 3 |
| N3 | Status row: right aligned, secondary, clickable (Go to Line, Indentation with Convert Indentation to Spaces or Tabs, Line endings, Language), "(n selected)" | `FileEditorView.swift:306-352` | static, tertiary, left "Ln, Col  Modified" | differs | 1 |
| N4 | Encoding name in the status row | `FileDocument` `encodingName` | prints "UTF-8" always (`ui/fileview.zig:1358`) | differs | 1 |
| N5 | Code font setting applies to the editor and renderers | `SettingsView.swift:472` "Code, the editor and the terminal" | `codeFont` is Menlo only (`ui/fileview.zig:208-214`); `font-family` reaches the terminal only | differs | 1 |
| N6 | Path row crumb tooltips "Files beside X", "Files in X" | `FileEditorView.swift:188` | none | missing | 1 |
| N7 | Syntax colours from the theme's ANSI roles (keyword 5, type 6, string 2, number 3, comment readable 0.42 at 3.0) | `Appearance.swift:62-71`, `Files.swift:73-100` | accent, mix, `group[3]`, tertiary (`ui/fileview.zig:216-226`) | differs | 1 |
| N8 | Editor commands (auto-pair, shift lines, select line, delete lines, move and copy lines, word wrap, backspace to tab stop, trimmed context menu) | `CodeEditor.swift:1296-1580` | absent (section 3, F5) | missing | 4 |
| N9 | Agent turn marks: explorer row "Changed by", path row "+n −m this turn" button, notice bar naming the agent | `ExplorerView.swift:495`, `FileEditorView.swift:136-150,226-278` | none (phase-6 "Not built") | missing | 9 |
| N10 | Explorer button status dot when a file is unsaved | `ExplorerView.swift:23-32` | none | missing | 1 |
| N11 | Quick Open: recents on empty input, `:` line mode, matched characters in accent, empty states | `QuickOpen.swift:36-116` | none of the four seen | partial | 6 |
| N12 | Hex renderer for non-text files | `HexRenderer.swift` | none | missing | 5 |
| N13 | SVG renderer with raw toggle | `WebRenderer.swift:24-27` | none (opens as text) | missing | 5 |
| N14 | Terminal panel: header, list only when 2 or more, tooltips, inline rename, context menu, per-row close, Exited, sash hover | `TerminalPanelView.swift:18-215` | section 3 | differs | 2 |
| N15 | Terminal panel read-only output entries ("Read only · running", Stop) | `TerminalPanelView.swift:104-113` | chat-only entries; none in MeowTerm | by design | - |
| N16 | Deleted file title tinted with `Theme.Git.deleted` | `WorkspaceView.swift:1623` | strike only | partial | 11 |
| N17 | Welcome: title semibold, recent rows tooltip with full path | `WelcomeView.swift:27,159` | bold, none | differs | 10 |
| N18 | Board section menu "Merge Into" | `BoardMenus.swift:69` | absent (`ui/boardui.zig:592-600`) | missing | 3 |
| N19 | Board tile menu: Chip, Card, Full (current checked), split glyphs and keys, "Remove from <board>" | `BoardMenus.swift:115-131` | absent | missing | 3 |
| N20 | `rectangle.split.2x1`, `rectangle.split.1x2` | `BoardMenus.swift:117-118` | not in `src/` | missing | 3 |
| N21 | Tabs start past a docked explorer in the top strip | `WorkspaceView.swift:387-390` | strip starts at `stripX0` always (`ui/geometry.zig:157`) | missing | 7 |
| N22 | Strip: other tabs slide while one drags; working point on a folded chip | `WorkspaceView.swift` TabStrip | `ui/tabstrip.zig:7-8` says not built | missing | 7 |
| N23 | Explorer trash dialog wording; Open and Open with Default App hidden for folders | `ExplorerView.swift:655-676` | different wording; disabled | differs | 3 |
| N24 | Tab menu: Rename, Icon, Colour only on non-agent tabs | `WorkspaceView.swift:1515-1534` | all tabs | differs | 3 |
| N25 | Kore `Reload Window` ⇧⌘R, `Stop` ⌘. for files | `KoreApp.swift:288-300` | keys taken (rename tab, stop agent) | by design | - |
| N26 | Image markup: pen, colours, undo, copy | `ImageRenderer.swift:121-125` | zoom and pan only | missing | 5 |
| N27 | PDF toolbar, thumbnails, go to page, find; media controls | `PDFRenderer.swift:331-500` | bare `PDFView`, `AVPlayerView` | missing | 5 |
| N28 | JSON search and path copy; CSV sort and filter | `JSONRenderer.swift`, `DelimitedRenderer.swift` | none | missing | 5 |
| N29 | Renderer failure notice over the source | `FileRenderer.swift` | opens editor silently | missing | 5 |
| N30 | Compare is the whole changes modal (file list, sticky header, floating bar) | `Shared/Kit/DiffView.swift`, `FloatingBar.swift` | one-file panel | partial | 8 |
| N31 | Theme `warning` and `success` roles from the theme | `Appearance.swift:70` | fixed `#E1C08D` | differs | 11 |
| N32 | Welcome window: `Window("New Window")` is content-sized, not resizable | `KoreApp.swift:41` | not checked | unknown | 10 |
| N33 | Settings window title and non-resizable content-size window | `KoreApp.swift:68` | not checked | unknown | 10 |
| N34 | Kore Link (companion control), Handoff, Account, Usage, Import writers, `kore-cli` | `LinkViews.swift`, `Sources/KoreLink`, `KoreCore/Handoff` | chat or provider only; `meow` replaces the link | by design | - |

Counts for the 34 rows: missing 16 (N1, N6, N8, N9, N10, N12, N13, N18, N19, N20, N21, N22, N26, N27, N28, N29), differs 9 (N3, N4, N5, N7, N14, N17, N23, N24, N31), partial 4 (N2, N11, N16, N30), by design 3 (N15, N25, N34), unchecked 2 (N32, N33).

## 6. Gap list as work packages

Order: look first, then menus and keys, then features, then large blocks. S = under about 150 lines of Zig, M = 150 to 600, L = over 600.

| WP | Title | Size | Files | Rows |
| --- | --- | --- | --- | --- |
| 1 | File view look: status row (interactive menus, right aligned, secondary, "(n selected)", real encoding), code font from `font-family`, syntax colours from theme ANSI roles and `warning`, crumb tooltips, unsaved dot on the Explorer button | M | `ui/fileview.zig` (1350-1362, 208-226), `ui/titlerow.zig` (123-139), `ui/theme.zig` (add `keyword`, `type`, `string`, `number`, `comment`, `warning` roles), `model/textfile.zig` (encoding name), `ui/render/common.zig:35` (font) | N3, N4, N5, N6, N7, N10, N31 |
| 2 | Terminal panel look: header, list only with 2 or more shells, tooltips, inline rename in the header, right-click menu, per-row close on hover, "Exited", sash hover, maximize and hide glyphs | M | `ui/panel.zig`, `ui/geometry.zig` (`panel_buttons`, `panelButtonAt`), `look.zig` (`panel`) | N14, X4, R3 |
| 3 | Menus and keys: View ▸ Vertical Tabs, Stay Awake Mode submenu, board section Merge Into, tile menu densities, glyphs and keys, "Remove from <board>", trash dialog wording, folders hide Open items, tab menu items by tab kind | S | `app.zig` (344-355, 337), `ui/boardui.zig` (585-632), `ui/explorer.zig` (1026-1038, 1236), `ui/sidebar.zig` (847-925), `ui/commands.zig` | N1, N2, N18, N19, N20, N23, N24, K1, T1 |
| 4 | Editor commands: auto-pair, step over closer, wrap selection, pair delete, tab-stop Backspace, ⌘] ⌘[ shift, ⌘L, ⇧⌘K, ⌥↑ ⌥↓ move, ⇧⌥↑ ⇧⌥↓ copy, ⌥Z wrap, trimmed context menu, Esc closes peek | M | `model/editbuf.zig` (new pure functions with tests), `ui/fileview.zig` (`doCommand` 820-850, keys), `ui/keys.zig` | N8, F5 |
| 5 | Renderer leftovers: Hex (all non-text files), SVG, PDF toolbar with thumbnails and find, media controls, image markup, JSON search and path copy, CSV sort and filter, renderer failure notice | L | `ui/render/` (new `hex.zig`, `svg` in `web.zig`, `pdf.zig`, `jsontree.zig`, `delimited.zig`, `image.zig`), `model/renderkind.zig`, `ui/fileview.zig` (1258 binary state only when no renderer) | N12, N13, N26, N27, N28, N29, F12, F13, I3 |
| 6 | Quick Open: recents, `:` line mode instead of the Go to Line prompt, accent on matched characters, empty states | S | `ui/files.zig` (136-165, 120), `ui/picker.zig`, `model/fileindex.zig` (`rank` positions) | N11, F8 |
| 7 | Strip leftovers: tabs start past a docked explorer, slide while dragging, working point on a folded chip | M | `ui/tabstrip.zig`, `ui/strip_layout.zig`, `ui/geometry.zig:157` | N21, N22 |
| 8 | Board leftovers: drop ghost, chip pinned at 30 pt, snap ticks, undo across a closed terminal, Room pull, drop a strip tab on a board, Compare as the changes modal | M | `ui/boardui.zig`, `model/boardlayout.zig`, `model/boardhist.zig`, `ui/fileview.zig` (Compare) | F17, N30 |
| 9 | Agent turn marks in explorer, path row and notice bar. Needs a decision: turn data would come from `agent/session_files.zig` | M | `agent/session_files.zig`, `ui/explorer.zig`, `ui/fileview.zig` | N9, F4 (last part) |
| 10 | Welcome and window details: title semibold, recent row tooltip, check that Welcome and Settings windows are content-sized | S | `ui/welcome.zig`, `ui/settings.zig`, `ui/draw.zig` (semibold face) | N17, N32, N33 |
| 11 | Small look leftovers: deleted-file tint, provider emoji only while idle, underline gradient, `group_count` token, selected-focused 16 percent in the sidebar, dimmed alphas | S | `ui/sidebar.zig`, `ui/draw.zig`, `look.zig`, `ui/theme.zig` | N16, fix A section 2, section 2.2 tokens |
| 12 | Hand-check list for Rohit | - | none | every `C` or `G` row whose look is unseen: sidebar rows and group lines, title row (folder name position with the strip on), full-screen title row, Settings, Welcome, panel, menus, find bar, notice bar, renderers, board drag and snap, emoji palette landing, notification banner, Dock drop, IME, `get_usage`, Esc and Ctrl+C stop keys, the first-build bundle exit 127 (fix C section 0, unexplained) |

WP1 to WP3 and WP10, WP11 are small and touch files every window uses. WP4 and WP6 matter when a file is open. WP5 is the only L left.

## 7. By design (not gaps)

| Item | Where recorded |
| --- | --- |
| `vertical-tabs` defaults to true; Kore starts with the top strip | `phase-6-report.md` decision 1 |
| ⌘N New Terminal Window; ⌥⌘1 is New Window | fix A section 1 (K1) |
| ⌘\ hides the sidebar; split tile is ⌥⌘\ | `ui/keys.zig:229` comment |
| ⇧⌘R renames a tab (Kore: Reload Window); ⌘. stops an agent (Kore: Stop for files); ⌘R reloads an agent, and the file in front | `phase-6-report.md` Not built, N25 |
| ⌥⌘, and ⌘, both open Settings (Kore: ⌘, is Account) | `ui/keys.zig:129` comment |
| Code font default is Ghostty's (Kore: Menlo 12) in the terminal | KORE-LOOK 2.3 |
| No built-in Kore palette | PARITY-AUDIT round 1 |
| L3 default icon per foreground command | not a Kore feature |
| Tab warning, board tile state symbols | chat and board-tile states |
| Brace globs `*.{png,jpg}` are one glob | fix B note 4 |
| Kiro mode switch restarts the CLI; `agent-path` accepted and ignored; checkpoint default false; `history-rename-in-cli` default off | round 1 KORE-AGENT |
| Sub-agent transcript opens in `less` | fix A |
| Drag auto scroll, several-row drag | Kore has neither |
| Kore Link, Handoff, Account, Usage, import writers | `KORE-PARITY.md:153`, N34 |
| A card on a board is a live terminal, so it looks like a full tile | fix C |

## 8. Counts and corrections

| Table | In scope | match | partial | differs | missing | other |
| --- | --- | --- | --- | --- | --- | --- |
| Spec rows (234) | 234 | 217 | 15 | 1 | 0 | 1 by design (L3) |
| Round 1 non-match rows (38) | 38 | 27 | 10 | 0 | 0 | 1 by design |
| Round 1 match rows downgraded | 6 | - | 5 (T1, F12, X4, F5, F8) | 1 (R3) | 0 | - |
| Sweep rows N1 to N34 | 34 | 0 | 4 | 9 | 16 | 3 by design, 2 unknown |
| `look.zig` tokens read by no code | 5 names | - | - | - | - | `emoji_field`, `group_count`, `pad_h`, `search_radius`, `xxl` |

Note on the 217: round 1's 196 matches, minus the 6 downgraded above, plus the 27 closed rows. The 190 untouched matches were not re-read outside the files listed in section 0.

Corrections to round 1: F12 "hex match" was a mis-score (the hex view came from the F9 row's "opens as hex" note, and fix B then replaced it). The M1 row "right-click on `+`" and the T1 row were scored from the sidebar and Settings, not from the menu bar. R3 was scored from the file list, not from the header code.

## 9. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshots (instruction). Every verdict is a code read |
| `zig build` and `zig build test` | not run (instruction). Fix C says 330 of 330; `grep "^test "` counts 330 blocks in `src/`, which agrees |
| Round 1 match rows outside section 0's file list | carried over, not re-read |
| Kore `History/`, `Import/`, `Account/`, `KoreLink`, `Storylines`, `Shared/Kit` internals, `Providers/*` | chat, provider or test code, or read by name only |
| Kore Mermaid, Notebook, Web renderers' menu and key details | located by file, not compared line by line |
| Whether the pinch, drag, snap and find-bar code behaves | unit tests cover the models only (fix B and C section 4) |
| `scripts/bundle.sh` exit 127 on the first build after a compile | reported by fix C, not reproduced (no build) |
