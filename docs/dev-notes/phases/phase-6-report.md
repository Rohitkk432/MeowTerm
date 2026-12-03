# MeowTerm Phase 6 report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: R5 IDE features (explorer, file tabs, editor and viewers), R6 board tabs, R7 horizontal tab strip with the Settings "Vertical tabs" switch, and the Kore keys and menu items tied to them (KORE-LOOK section 1.3, KORE-PARITY I1 to I3, D6, Q4, Phase 5 "Not built").

## How the work was done

- MeowTerm and Kore were not launched, quit or opened. No screenshot, no synthetic input, no `scripts/phase*-check.sh`, no selftest run. No real `claude` or `kiro-cli` session was started. No subagents, no commits.
- Code first, then only `zig build` and `zig build test`, one at a time. Both pass. The test run has 265 test blocks (206 at the end of Phase 5). I added `model/panes.zig` and the new model files to `src/tests.zig`.
- All AppKit code is compiled only. Nothing below has been seen on screen, so the manual checklist is the only evidence for how it looks and feels.
- **Quit and relaunch MeowTerm to see this build.** `scripts/bundle.sh` puts the new build in `zig-out/MeowTerm.app` without rewriting the running executable.
- Kore was read, never run. Its values come from `Shared/Theme/Files.swift`, `Board.swift`, `Metrics.swift`, `WorkspaceView.swift` (`TabBar`, `TabStrip`), `Board/BoardMenus.swift`, `Files/*` and `KoreCore/{TextFile,GitStatus,Syntax}.swift`.

## Decisions I took (change any of them by one key or one line)

| # | Decision | Why |
| --- | --- | --- |
| 1 | `vertical-tabs` defaults to `true` (the sidebar). Kore starts with the top strip. | KORE-LOOK R7 and your stated target are the sidebar; flipping the default changes the app you use today. Set `vertical-tabs = false`, or the Settings switch, for Kore's start. |
| 2 | ⇧⌘E is Show or Hide Explorer, as in Kore. The old "Focus Sidebar" moved to ⌥⌘E. | Same key, two meanings was not possible. |
| 3 | Split Tile Right and Down are ⌥⌘\ and ⇧⌥⌘\, not Kore's ⌘\ and ⇧⌘\. | ⌘\ hides the sidebar in MeowTerm since Phase 2. |
| 4 | ⌘R reloads a file when a file tab is in front; with a terminal in front it still reloads the agent. | Kore binds ⌘R to Reload Tab. Same rule as bug B11 in KORE-LOOK. |
| 5 | The find bar of the editor is the system one (`NSTextFinder`: ⌘F, ⌘G, ⇧⌘G, ⌘E, replace). | Kore draws its own bar (`EditorFind.swift`, 354 lines). The system bar has find, replace, whole word and regex. |
| 6 | Project search is a popover list (like Go to File), not a tab inside the explorer. | One list view serves both. |
| 7 | The explorer is docked at the left of the content, under the title row; the title row has its button (`sidebar.squares.left`) after the traffic lights, as Kore's tab bar starts with the Explorer button. | Matches Kore's layout. Under 700 points of window width it floats over the content. |
| 8 | A board is a tree of named sections; each section holds tiles (terminals, files, empty slots). It reuses the pane tree, so dividers, directional focus, ratios and the session file work as for splits. | Smallest design that gives Kore's board without a second layout engine. |

## What was built

### R7: horizontal tab strip and the switch

| Item | What it does | Where |
| --- | --- | --- |
| Settings > Tabs > "Vertical tabs" | New toggle, key `vertical-tabs`, first row of the page. Off: the sidebar is hidden and the tabs sit in the title row. "Show sidebar" is disabled while it is off. ⌘\ and ⇧⌘\ (hide, collapse) do nothing in that mode. Takes effect at once in every window. | `model/settings.zig`, `config.zig`, `ui/window.zig` `applySidebar`, `commands.zig` |
| Strip arithmetic | Port of Kore's `TabStrip`: tabs 220 down to 90 wide with names, then first letters with the active tab's name before the strip (down to 72), then scrolling with `»N` (36 wide) and 20 point soft edges; marks alone under that. Group chips take their own width (name, or the dot alone while tabs show letters). | `ui/strip_layout.zig` |
| Strip in the title row | Draws tabs (mark, name or letters, close mark, dirty dot, badge dot, italic title for a preview, tab colour, group line under open groups), group chips with fold, the active tab scrolled into view after every change, scroll with the wheel or trackpad, `»N` list of hidden tabs, tooltips. Click selects on press, close mark closes (with the usual questions), right-click opens the same menu as the sidebar row, double-click keeps a preview, drag reorders with a line marking the gap, a chip click folds. | `ui/tabstrip.zig`, `ui/titlerow.zig` |
| Explorer button | New title-row button after the traffic lights (lit while the explorer is open). | `ui/geometry.zig` `TitleButton.explorer`, `titlerow.zig` |

### R5: IDE features

| Item | What it does | Where |
| --- | --- | --- |
| Explorer (step 1) | Tree of the window's folder (else the default folder, else the active tab's folder), 260 wide (180 to 480, drag the right edge; saved per window). Rows 22 high, chevrons, one monochrome icon per kind of file (Kore `FileIcon`), indent guides, `.git` and Finder litter hidden, folders first in natural order. Git colours and letters (M, A, U, D, R, !) from `git status --porcelain=v1 -z --ignored`, read off the main thread; a folder shows its strongest state. Header: folder name; new file, new folder, refresh, collapse all (shown while the pointer is over the explorer) and search. Click: folder opens or closes; file opens as a preview; double-click keeps it. Keys: up and down, left and right, Space, Return renames, ⌘Delete trashes, Escape back to the file. Right-click menu: New File…, New Folder…, Open, Open with Default App, Reveal in Finder, Copy Path, Copy Relative Path, Rename…, Move to Trash (asks first, uses the Trash). New and rename edit in place; a taken name never overwrites. A rename updates open tabs under that path. | `ui/explorer.zig`, `model/filetree.zig`, `model/gitstatus.zig`, `model/workspace.zig` `pathMoved` |
| File tabs (step 2) | A tab kind: its pane is a file pane. The sidebar and strip show the file's symbol and name; a single click in the explorer opens an italic preview that the next single click replaces in place (unless it has edits); a double click, an edit or Go to File keeps it. A file open already is selected, not opened twice. Unsaved edits show a dot where the close mark is. A closed file tab comes back with Reopen Closed Tab. New tabs from a file tab start in its folder. Files survive a restart (session file). | `model/panes.zig` (`Pane.kind`, `path`, `dirty`, `preview`), `model/workspace.zig` `openFile`, `keepOpen`, `setDirty`, `model/persist.zig`, `ui/sidebar.zig` |
| Editor (step 3) | `NSTextView` in a path row (26), the text, a status row (22). Line number gutter, current line fill, bracket match marks, Menlo 12 at line height 18, syntax colours for 18 languages (Kore's scanner for code files, plus Zig), no wrap. Return keeps the indent and adds a level after `{ ( [ :`; between `{}` it opens a line; Tab indents (a block when several lines are selected), ⇧Tab outdents, ⌘/ toggles line comments. Status row: line and column, "Modified", indent, UTF-8, line ending, language. Line endings (LF or CRLF), byte order mark and indent style are kept on save. The system find bar. Undo and redo through the Edit menu. | `ui/fileview.zig`, `model/editbuf.zig`, `model/syntax.zig`, `model/textfile.zig` |
| Viewers | Images (`NSImageView`), PDF (PDFKit), audio and video (AVKit), and a read-only hex dump (first megabyte) for bytes that are not text. Messages for a missing, unreadable or over 5 MB file. | `ui/fileview.zig`, `build.zig` (PDFKit, AVKit, AVFoundation) |
| Save | ⌘S, Save All (⌥⌘S), Auto Save (File menu, a check mark; key `auto-save`, default on, 750 ms after the last edit). Writes through a temporary file and a rename. | `ui/files.zig`, `ui/fileview.zig`, `model/textfile.zig` |
| Unsaved guard | Closing a pane, a tab, a group or a window, and quitting, ask "Save the changes you made?" with Cancel, Don't Save and Save or Save All, when a file has edits that are not saved. | `ui/files.zig` `guard`, `ui/commands.zig`, `ui/window.zig`, `app.zig` |
| Changed on disk | When the window comes to the front: a file without edits reloads; a file with edits shows a notice row "This file changed on disk" with Reload and Keep Mine. ⌘R reloads the file in front. | `ui/fileview.zig` `checkDisk` |
| Go to File (⌘P) | Popover with a field and 12 rows (560 wide, 36 field, 26 rows, as Kore). Fuzzy match on the path (letters in order; runs, name starts and file name matches rank higher). Up, down, Return, Escape, click. Skips hidden, `node_modules`, `.zig-cache` and similar folders; at most 50 000 files. | `ui/picker.zig`, `ui/files.zig`, `model/fileindex.zig` |
| Search in files (⇧⌘F) | Same popover, 640 wide. Plain text, case insensitive, 500 matches, text files up to 1 MB; runs on a worker thread 200 ms after the last key and a newer query stops the older one. A pick opens the file at the match. | `ui/files.zig`, `model/fileindex.zig` |
| Go to Line (⌃G) | Prompt for a line number. | `ui/files.zig`, `model/editbuf.zig` |
| Menus and keys | File: Save, Save All, Auto Save. Edit: Undo, Redo, Cut, Find (Find…, Find Next, Find Previous, Use Selection for Find), Toggle Comment, Go to File…, Go to Line…, Search in Files…. View: Show or Hide Explorer. All are `keybind` actions too (`toggle_explorer`, `show_search`, `quick_open`, `go_to_line`, `save`, `save_all`, `toggle_auto_save`, `toggle_comment`). | `ui/keys.zig`, `app.zig` |

### R6: boards

| Item | What it does | Where |
| --- | --- | --- |
| Board tab | ⇧⌘B (Board menu: New Board). A tab with one section ("Section 1", its name field open) holding one empty slot. The sidebar and strip show `square.grid.2x2`. | `model/workspace.zig` `newBoard`, `ui/boardui.zig` |
| Sections | Header (28): colour swatch, name (double-click renames in place), + and ⋯. ⋯: Rename…, Colour (none, four blues, neutral), Split Right, Split Down, Remove Section (not the last). Sections divide with the draggable divider. | `model/panes.zig` (`Section`, `splitSection`, `removeSection`), `ui/boardui.zig` |
| Tiles | A tile is a terminal, a file or an empty slot. Terminal and file tiles have a 30 point header (symbol, title, dirty dot, ⋯) and a ring on the active one. ⋯: Split Right, Split Down, Zoom (⇧⌘↩, the tile fills the tab), Move To (another section), Move to Its Own Tab (⌥⌘T), Remove from Board. A slot has a dashed outline with + and ×; + gives New Terminal, Open File…, and "attach" for every other tab of the window. | `ui/boardui.zig`, `model/workspace.zig` (`splitTile`, `fillSlot`, `attachTab`, `detachTile`) |
| Attach and detach keep shells running | A tab attached to a board, or a tile moved out, keeps its pane ids, so the Ghostty surface (and its process) is reused. | `ui/window.zig` `sync` |
| Closing | Closing the only tile of a section leaves a slot; closing that slot removes the section (unless it is the only one); closing the board's last slot closes the tab. | `model/panes.zig` `closeLeaf` |
| Files in boards | Opening a file with a slot active fills the slot. File tiles are full editors. | `ui/files.zig` `open` |
| Keys | ⇧⌘B, ⌥⌘\ and ⇧⌥⌘\ (split tile), ⇧⌘↩ (zoom), ⌥⌘T (own tab), ⌥⌘ arrows (focus the tile that way; they work on split panes too). | `ui/keys.zig`, `app.zig` (Board menu) |
| Session | Sections with names and swatches, tile kinds, file paths and each terminal's folder are in the session file. Old session files still load. | `model/persist.zig` |

## Unit tests added

| Area | Tests (file) |
| --- | --- |
| File tree model | natural order, valid names, rows (folders first, `.git` hidden, open set, depth, relative path, collapse), reveal, create and rename never overwriting (`model/filetree.zig`, 5) |
| Git status | modified, untracked, ignored and renamed entries; whole ignored folder; folder takes the strongest state; conflicts (`model/gitstatus.zig`, 4) |
| File tab model | open selects an open file and replaces a preview; a preview with edits is kept, dirty list; closed file tab comes back, cwd of a file tab; renamed folder moves file panes (`model/workspace.zig`, 4) |
| Editor buffer and edit ops | lines, columns, Go to Line; UTF-16 and byte offsets with accents and an emoji; toggle comment add and remove; indent and outdent ranges; Return indents and splits `{}`; bracket match; document dirty state and disk changes (`model/editbuf.zig`, 8) |
| Files on disk | decode, indent detection, read and write keep CRLF and BOM, missing, binary, viewer and symbol by name, hex line (`model/textfile.zig`, 6); syntax by name and extension, keywords, block comments and triple strings over lines, JSON keys, UTF-16 length (`model/syntax.zig`, 6); fuzzy rank, whole word, index skips, search results and stop (`model/fileindex.zig`, 4) |
| Board model | layout with header and inset, sections split and removed, closing tiles and sections, tiles split, convert and take, graft (`model/panes.zig`, 6); newBoard, sections, rename, swatch, slot fill, close rules, attach and detach keep ids, board on board refused (`model/workspace.zig`, 3) |
| Strip layout | full size, 90 and letters, scrolling with `»N`, marks alone, reveal and soft edges, chips, hit testing and the drag gap, letters (`ui/strip_layout.zig`, 8) |
| The switch | `vertical-tabs` and `auto-save` defaults, parse, bad value, round trip (`config.zig`, 1); the new row is first on the Tabs page (`model/settings.zig`, updated); the explorer button position (`ui/geometry.zig`, updated) |
| Keys and session | the new default keys and action names, Cmd+\ still hides the sidebar (`ui/keys.zig`, 1; the focus_sidebar test updated to ⌥⌘E); file tabs, boards and the explorer state round trip (`model/persist.zig`, 1) |

## Manual test checklist (Rohit, by hand, after quitting and relaunching)

Start

1. Quit MeowTerm and open it again. Your tabs come back as before (sidebar, terminals, splits). If anything looks different in the sidebar, stop here and tell me.

Horizontal strip (R7)

2. Settings (⌥⌘,) > Tabs > turn "Vertical tabs" off. The sidebar disappears and the tabs appear in the top row after the traffic lights and a new explorer button. Turn it on: the sidebar is back.
3. With the strip: open 3 tabs. Each is up to 220 wide with its name. Open 8 more: names shrink to 90, then show only the first letters while the active tab's name stands before the strip, then the strip scrolls and `»N` appears with soft edges. Click `»N`: a list of the hidden tabs; a pick brings that tab into view.
4. Close mark: shows on the active and hovered tab; click it. A tab running a command asks first. Press ⌘T: the new tab scrolls into view.
5. Drag a tab left and right: a line marks the gap; release moves it. Right-click a tab: the same menu as the sidebar (Rename…, Tab Icon, Add to Group…). Create a group: its chip shows before its tabs with a coloured line under them; click the chip to fold and unfold it.
6. With the strip on, ⌘\ does nothing. With it off, ⌘\ hides the sidebar as before.

Explorer (R5, step 1)

7. ⇧⌘E (or the new title-row button) opens the explorer at the left with the window's folder. Drag its right edge: width changes between 180 and 480. Make the window narrower than 700 points: it floats over the content.
8. Click a folder: it opens, a chevron turns. Hover the explorer: four header buttons appear (new file, new folder, refresh, collapse) next to the search button. Collapse all closes folders.
9. In a git folder: a modified file shows a blue name and "M", a new one a green name and "U", the folders above them take the strongest colour.
10. Click a file: a tab opens with an italic title. Click another file: the same tab shows the other file. Double-click a file: its tab keeps (not italic) and the next click opens a second tab. While you press arrow keys in the explorer, the keyboard stays in the explorer.
11. Right-click: New File… (type a name, Return: the file is made and opens), New Folder…, Reveal in Finder, Copy Path, Copy Relative Path (paste somewhere to check), Rename… (rename a file that is open in a tab: the tab follows), Move to Trash (asks, the file goes to the Trash). A name that exists shows "Couldn't create it".
12. Select a row and press Return: renames in place; Escape cancels. ⌘Delete asks to trash.

Editor (R5, step 3)

13. Open a `.zig`, `.json`, `.py` and `.sh` file: line numbers at the left, current line slightly lighter, colours for keywords, strings, numbers and comments (and for a file that is far longer than the screen: scroll, and the new part is coloured). Put the caret next to a bracket: it and its partner get a mark.
14. Type: the first edit keeps a preview tab; a dot replaces the close mark in the sidebar and in the strip. About 1 second later the dot goes (auto save). File > Auto Save off (the item loses its check mark): the dot stays until ⌘S. ⌥⌘S saves every open file.
15. Return after `{`: next line indented one level more; between `{}` the closing bracket drops to its own line. Tab on a selection of several lines indents all; ⇧Tab outdents; ⌘/ comments and uncomments.
16. ⌘F opens the find bar (system), ⌘G next, ⇧⌘G previous, ⌘Z and ⇧⌘Z undo and redo.
17. A file with CRLF line endings: status row shows "CRLF"; save and check with `file x`: still CRLF.
18. Auto Save off, edit a file, press ⌘W: "Save the changes you made?" with Cancel, Don't Save, Save. Try each. Also close the window and quit with an edited file: same question.
19. Change an open file from another editor: with no edits here, coming back to MeowTerm shows the new text. With edits here, a notice "This file changed on disk" with Reload and Keep Mine; ⌘R also reloads (and drops edits).
20. Open a PNG, a PDF, an MP4 or MP3, a binary file (the app executable) and a file over 5 MB: image, PDF, a player, a hex dump, and the "too large" message.

Go to File, search, Go to Line

21. ⌘P: type part of a file name: matches in order, best first, folder name at the right. Up and down, Return opens (kept tab). Escape closes.
22. ⇧⌘F: type a word: after a moment lines with `file:line` appear; Return opens the file with the match selected. Typing again replaces the results.
23. ⌃G in a file: type 100: the caret goes to line 100.

Boards (R6)

24. ⇧⌘B: a new tab with a grid mark; "Section 1" is ready to be named: type a name and press Return. The body is a dashed slot with +.
25. Click the slot's +: New Terminal (a shell starts in the folder), Open File… (file picker), and your other tabs. Pick another tab: its panes move in and keep running.
26. Section ⋯: Rename…, Colour (a swatch appears before the name), Split Right (a second section, its name field open), Split Down, Remove Section. Drag the divider between sections and between tiles.
27. Tile ⋯: Split Right (a slot), Zoom (the tile fills the tab; ⇧⌘↩ again returns), Move To another section, Move to Its Own Tab (⌥⌘T: the shell leaves the board and keeps its process), Remove from Board (the tile becomes a slot; a second remove drops an empty section).
28. ⌥⌘ arrow keys move focus between tiles (a ring shows the active one), with a terminal or a file in front.
29. Quit and relaunch: the board comes back with its sections, names, colours, files and terminals (fresh shells in the same folders).
30. In the explorer, click a file while a board's slot is the active tile: the file fills the slot.

Regression

31. Sidebar: drag a tab, rename a tab, fold a group, collapse the sidebar (⇧⌘\). Split panes (⌘D or your key) and drag a divider. Agent bar and history (⇧⌘H) still work. Settings > Shortcuts lists the new actions.
32. Edit the MeowTerm config: `keybind = cmd+shift+o=quick_open` rebinds Go to File; the menu follows.

## Not built

| Item | Reason |
| --- | --- |
| Renderers: Markdown, JSON tree, CSV and TSV table, notebook, Mermaid, web, Quick Look fallback | KORE-LOOK step 6c. Image, PDF, media and hex are built; these files open as text in the editor. |
| Code folding, occurrence highlight, git change bars and the change peek, breadcrumb menus, Kore's own find bar | Step 6b parts. The system find bar replaces Kore's. |
| Syntax for Markdown, HTML and XML | Kore has two extra scanners (markdown, markup); they open as plain text. Colours come from the palette (accent, a blend of accent and text, amber for literals, tertiary for comments), not from Kore's theme roles. |
| Explorer: drag and drop (between folders, from Finder), type to find, Compress, chained single-child folders, Kore's Search tab inside the explorer, agent touch marks, a file watcher | The tree and git state refresh when the window comes to the front, after your own saves, renames and trashes, and from the refresh button. |
| Preview tab details: the "Keep Open" menu item | A double click, an edit and Go to File keep it. |
| Reload Window (⇧⌘R) and Stop (⌘.) for files | ⇧⌘R renames a tab in MeowTerm; ⌘. stops an agent. |
| Board: moving a tile by dragging its header, density steps (chip, card, full) and snapping gutters, layout undo (⌘Z), ⌃⌘ arrows to move a boundary, dropping a strip tab on a board, an urgent-state mark for a board in the sidebar, `meow` commands for boards and files, Reopen Closed Tab for a board | Kore's tiles are chats; the density steps need chat summaries. Attach and Move To in the menus do the same moves. |
| Strip: the sliding of the other tabs while one drags, the working point on a folded chip, tabs starting past a docked explorer, the folder name and agent buttons in the title row, the + button next to the strip (it stays with the buttons at the right) | Look details; the strip itself is complete. |
| Files in `meow` (CLI), the selftest and `phase*-check.sh` | Not run, and none were extended. |

## Not checked

- Everything on screen: the gutter width and numbers, line height, current line and bracket marks, colours, how `NSRulerView` and the text view size together, the notice row, the explorer rows and header, floating mode, tab strip arithmetic against real text widths, fades, board headers and hit testing over the terminals (the overlay passes clicks through only where no control is drawn), slot outlines, menus and tooltips.
- The class names `PDFView`, `PDFDocument`, `AVPlayerView`, `AVPlayer` come from the linked frameworks at run time; if one is missing the file shows "MeowTerm can't read this file."
- Whether `NSTextFinder` takes the Find menu items (tags 1, 2, 3, 7) from the Edit menu with the text view in front. If the find bar does not open, ⌘F has no handler.
- `git status` on very large repositories (it runs on a worker thread, but with `--ignored`), the walk for Go to File on a folder with many files, and search over many files.
- Whether the top strip and the explorer button fit with the traffic lights in full screen (the strip starts at 114 points).
- Temporary colours (`addTemporaryAttribute`) on a very long file while scrolling fast.
- How a file with non-UTF-8 bytes is shown: it opens as a hex dump (Kore tries other encodings).
- Reload with ⌘R drops edits without asking.

## Leftovers

- `rm -r` is blocked and nothing needed it. The test run makes folders under `/tmp` and removes them itself; none are left. The three log files I wrote to `/tmp` were deleted.
- `.zig-cache` grew from about 1.7 GB to 1.9 GB with the builds of this phase. `zig-out` is 55 MB. Delete `.zig-cache` yourself if you need the room (the next build starts cold, about as long as the first Phase 0 build).
- No file was written outside `<repo>` except those `/tmp` logs.

## Files

New: `src/model/{syntax,textfile,gitstatus,filetree,fileindex,editbuf}.zig`, `src/ui/{strip_layout,tabstrip,fileview,explorer,files,picker,boardui}.zig`, this report.
Changed: `src/model/{panes,workspace,persist,settings}.zig` (file panes, sections, board and file operations, session, the Vertical tabs row), `src/config.zig` (`vertical-tabs`, `auto-save`), `src/look.zig` (board, explorer, editor and strip tokens), `src/ui/{window,commands,keys,geometry,titlerow,sidebar,panel,draw}.zig`, `src/app.zig` (menus, quit guard), `src/tests.zig`, `build.zig` (PDFKit, AVKit, AVFoundation).

Last line for you: quit MeowTerm, relaunch it, and follow steps 1 to 32 above.
