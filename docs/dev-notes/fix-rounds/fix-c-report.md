# Fix round C: PARITY-AUDIT WP11 to WP13, and the round A and B leftovers

2026-12-02. Source: `docs/PARITY-AUDIT.md` section 4, `docs/fix-a-report.md` section 2, `docs/fix-b-report.md` section 2. Kore read only at `<kore>/Sources/KoreUI`. Paths below are relative to `<repo>/src`. Line numbers are as of this report.

## 0. Result

| Check | Result |
| --- | --- |
| `zig build` | passes (the bundle step exits 127 on the first run after a compile and passes on the second; unexplained, `scripts/bundle.sh` is unchanged apart from one copy loop) |
| `zig build test` | **330 of 330 pass** (253 at the audit, 313 after WP13, 320 after WP12) |
| MeowTerm, Kore | not launched, no screenshots, no synthetic input, no `scripts/phase*-check.sh` |
| Commits | none |
| WebKit, Quick Look | used only where Kore uses them: HTML pages and Mermaid diagrams (`WKWebView`), Office and iWork files (`QLPreviewView`). Everything else is AppKit drawn by MeowTerm. |

## 1. Rows closed

### WP13 board layout (F17, F19, S23, F18)

| Row | What | Where |
| --- | --- | --- |
| F17 header drag | A tile's header drags it (4 pt to start). Drop on a tile's ring splits it on the nearest side, its middle swaps, a slot takes the tile, a section takes it, the tab's left, right or bottom edge makes a new section. The dragged tile dims and the drop zone lights in the accent. | `model/boardlayout.zig:64` (`dropAt`), `:44` (`sideOf`); `model/panes.zig:594` (`moveLeaf`), `:583` (`swapLeaves`); `ui/boardui.zig:389` (`mouseDragged`), `:405` (`mouseUp`); `model/workspace.zig` (`moveTile`) |
| F17 density steps | Chip under 64 pt tall (header only, terminal hidden, shows the folder), card, full at 420 by 300. ⌃⌘= and ⌃⌘− step it by resizing along the nearest split; a double click on a header swaps card and full. | `model/boardlayout.zig:229` (`densityChange`); `ui/boardui.zig:418` (`stepDensityOf`); `ui/window.zig:279` (chip hides the pane); keys `density_up`, `density_down` |
| F17 snapping | A board's divider pulls (8 pt) to a half, a third, two thirds, a card or full length of either side, or another divider's middle; a flat side under 64 pt snaps to a 30 pt chip; ⌘ held drags free; the divider turns accent while snapped; double click makes both sides equal. | `model/boardlayout.zig:115` (`snapRatio`); `ui/window.zig:375` (`divDragTo`), `divMouseDown` |
| F17 layout undo | ⌘Z and ⇧⌘Z undo the layout steps (header drags, divider drags, density, splits, section changes, menu edits, attach), up to 100. A step that changed nothing leaves no entry. | `model/boardhist.zig:102` (`push`), `:134` (`go`); `model/workspace.zig` (`stepBegin`, `stepEnd`, `boardUndo`); `ui/boardui.zig:481` (`undo`); menu Board > Undo Layout, Redo Layout |
| F17 Ctrl+Cmd arrows | ⌃⌘ arrows move the focused tile's boundary on that side by 32 pt or to the next snap point; ⇧ moves the section's. ⌥⇧⌘ arrows swap the tile with its neighbour. | `model/boardlayout.zig:216` (`keyBoundary`); `ui/boardui.zig:445` (`moveBoundary`), `:473` (`swapActive`); `ui/keys.zig` (16 actions, appended) |
| F19 sidebar urgent state | The board's grid mark takes its agents' state: accent while one waits for you, a dot while one works. | `agent/manager.zig:127` (`boardState`); `ui/sidebar.zig:351`, `ui/tabstrip.zig:267` |
| F19 `meow board`, `meow file` | `meow board new [NAME]`, `ls`, `attach [ID] --board B [--section S]`, `detach [--pane P]`, `undo`, `redo`, `section new [NAME] [--right\|--down] [--near S]`, `section rename S NAME`, `section remove S`; `meow file PATH [--board B [--section S]]`. `meow ls --json` lists each board's sections and panes. | `ipc/client.zig:415` (`planBoard`), `:511` (`planFile`); `ipc/ops.zig:309` (`boardCmd`), `:389` (`fileOpen`); `ipc/protocol.zig` (`board`, `section`) |
| F19 reopen a closed board | A closed board is remembered with its sections, ratios, folders and files and comes back with ⇧⌘T (its shells start again). | `model/panes.zig:122` (`clone`); `model/workspace.zig:744` (`pushClosed`), `reopen` |
| F18 / S10 Attach and New Section | Tab menu: "Attach to <board>" for each board, with its sections and New Section. | `ui/sidebar.zig:141` (`T_ATTACH`), `buildItems` |

### Leftovers of rounds A and B

| Row | What | Where |
| --- | --- | --- |
| F4 chained folders | An open folder whose only entry is a folder shares its row ("a / b / c"); opening a folder opens the single-folder chain below it; a click on an upper name selects and underlines it; closing the last folder keeps the chain on one row. | `model/filetree.zig:26` (`chain`, `chainPath`, `shows`), `:187` (`expand`); `ui/explorer.zig:588` (draw), `:649` (click) |
| F7 search honours `.gitignore` | Go to File and project search skip what `.gitignore` files (any depth) and `.git/info/exclude` ignore. | `model/gitignore.zig`; `model/fileindex.zig:82` |
| Latin-1 and UTF-16 | A UTF-16 file with a mark (LE or BE) and a file that is not UTF-8 (Latin-1) open as text and save back in their own encoding. A character beyond Latin-1 makes the save fail, as Kore's `data(using:)` does. | `model/textfile.zig:144` (`decodeAny`), `:261` (`encodeAs`); `ui/fileview.zig` (`writeAs`) |

### WP12 editor depth (F10, F11, S22)

| Row | What | Where |
| --- | --- | --- |
| F10 folding | Regions by indentation; gutter chevrons fold and open; ⌥⌘[ and ⌥⌘] at the caret; a folded range's glyphs are null (layout manager delegate), as Kore. | `model/fold.zig:47`; `ui/fileview.zig:2359` (`genGlyphs`), `:2416` (`foldLine`), `:2503` (`drawLineMarks`), `:2519` (`gutterDown`); keys `fold_region`, `unfold_region` |
| F10 occurrence highlight | Other whole-word copies of the selected word on screen get an accent fill at 12 percent. | `model/occurrence.zig:23`; `ui/fileview.zig:2469` |
| F10 git change bars and peek | `git diff --unified=0 HEAD` gives bars (added in green, modified in accent) and a triangle for removed lines; a click on the bar opens the old text. | `model/linechanges.zig:61`; `ui/fileview.zig:2503`, `:2539` (`showPeek`) |
| F10 breadcrumb menus | A click on a path segment lists the folder it sits in (folders first, the open item checked, a row back up, a folder opens in place, a file opens in a preview tab, Reveal in Explorer). | `ui/fileview.zig:2605` (`showCrumb`), `crumbClick` |
| F11 Markdown and markup syntax | Markdown (headings, fences, spans, links, lists, quotes, rules) and HTML and XML (tags, attributes, values, entities, comments) have their own line scanners. | `model/syntax.zig:354` (`scanMarkdown`), `:429` (`scanMarkup`) |

### WP11 renderers (F13, S21, I3)

| Row | What | Where |
| --- | --- | --- |
| Markdown | Headings by size, bold, italic, strike, code spans on a fill, links, lists with task boxes, quotes, rules, fenced code, pipe tables in the code font. | `model/mdrender.zig:189`; `ui/render/markdown.zig` |
| JSON tree | Outline with Key and Value columns, first level open. | `model/jsonindex.zig:36`; `ui/render/jsontree.zig` (`NSOutlineView`) |
| CSV and TSV | Separator found from the first lines, RFC 4180 cells, header row when it has no numbers, "N rows · M columns · Comma" in the status row. | `model/csv.zig:101`; `ui/render/delimited.zig` (`NSTableView`) |
| Notebook | Markdown cells as Markdown, code cells under `In [n]`, output text, language in the status row. | `model/notebook.zig:42`; `ui/render/notebook.zig` |
| Mermaid | **WKWebView, as Kore.** mermaid.js (copied from Kore's resources to `assets/vendor/`, bundled by `scripts/bundle.sh`, licence beside it) draws in a page that loads nothing, in the window's colours; a diagram that fails shows the reason and its source. | `ui/render/web.zig` (`buildMermaid`) |
| Web page | **WKWebView, as Kore.** HTML files with read access to the window's folder; a Content-Security-Policy added at document start keeps remote content out. | `ui/render/web.zig` (`buildHtml`) |
| Quick Look | **QLPreviewView, as Kore.** xlsx, xls, docx, doc, pptx, ppt, numbers, pages, key, rtf. | `ui/render/web.zig` (`buildQuickLook`) |
| Raw and rendered | The path row's button toggles between the rendered view and the source. | `ui/fileview.zig:399` (`toggleSource`); `model/renderkind.zig:39` |
| Split of `ui/fileview.zig` | One file per renderer in `ui/render/`: `markdown`, `delimited`, `jsontree`, `notebook`, `web` (HTML, Mermaid, Quick Look), `image`, `pdf`, `media`, with `render.zig` as the entry and `common.zig` for the shared builders. The editor, find bar and Compare stay in `fileview.zig` (2,719 lines). | `ui/render/*.zig` |

## 2. Rows left, and why

| Item | Why |
| --- | --- |
| Board: ghost preview of a drop | The drop shows the zone, not Kore's ghost of the finished layout. |
| Board: a card is a live terminal | Kore draws a card as a summary of a chat. A terminal has no summary here, so a card and a full tile look the same; only a chip is header only. |
| Board: chip keeps 30 pt at any window size | A chip is a ratio here, so a window resize changes its height. Kore pins it. |
| Board: snap ticks and labels while a divider drags | The divider turns accent instead. |
| Board: undo across a closed terminal | The history clears (a closed terminal cannot come back). Kore gives the chat back to its strip. |
| Board: Room pull (grip that opens a slot) | Not in WP13's rows. |
| Board: dragging a tile onto the tab strip makes its own tab | The menu item and ⌥⌘T do it. |
| Chained folders: drop on an upper name, ← and → stepping, tooltip, Return renames the chosen name | Only the row's last folder takes drops, renames and key steps. |
| Folding: the " ⋯ " chip, folds kept across edits | An edit opens every fold; the gutter chevron shows the state. |
| Change peek | A menu of the old lines with Copy Previous Text, not Kore's diff panel under the line. Bars refresh on load, save and reload from disk, not on every edit or on an in-place reload. Git runs on the main thread. |
| Occurrence highlight | Does not draw while the find bar's fills overlap the same text. |
| Renderer failure notice | A file the renderer cannot read (broken JSON, a notebook that is not one) opens in the editor with no notice. Kore shows the reason over the source. |
| Markdown: Mermaid fences, HTML blocks, nested quotes, images | Show as text or their alt text. |
| JSON: search, path copy; CSV: sort, filter | Not built. |
| Notebook: image and HTML outputs | A one-line note. |
| Web page: network block | By a policy tag added at document start, not by a WebKit content rule list (needs a block callback); links navigate inside the view. |
| Mermaid: size of the diagram follows window zoom; status row says only "Mermaid diagram" | Kore reads the diagram type from the page. |
| Search honouring a global ignore file | Only `.gitignore` files and `.git/info/exclude`. |

## 3. Notes where this report differs from the audit

1. `meow board ls` is `meow ls --json`: the `ls` reply gained each board's sections and their panes. There is no separate text listing.
2. Board tab menu, "Attach to": every non-board tab can attach, not only chat tabs (MeowTerm has none).
3. The audit named `ui/keys.zig` for Ctrl+Cmd arrows. They are 8 actions (4 tile edges, 4 section edges) plus density and swap, all in the key table, bound only while a terminal pane has the keys; menu items exist for swap, density and undo.
4. `⌘Z` in a board with a terminal in front undoes the layout. With a file in front it is the editor's undo.

## 4. Tests

| Test | File | Covers |
| --- | --- | --- |
| density by size, drop zones, snapping, keyboard boundary, density change | `model/boardlayout.zig` | WP13 geometry |
| undo and redo, nothing-changed, a slot dropped by undo, a closed terminal clears | `model/boardhist.zig` | layout history |
| a tile moved beside, swapped, to a new section, undone; a closed board reopens | `model/workspace.zig` | model calls |
| board and file commands (new, section, undo, redo, attach, detach, file in a tile) | `ipc/ops.zig` | dispatcher |
| board and file plans | `ipc/client.zig` | CLI parsing |
| glob, rules (names, anchors, folders, negation, nested files), the walk skipping ignored files | `model/gitignore.zig`, `model/fileindex.zig` | search |
| chain of single-folder folders | `model/filetree.zig` | explorer |
| UTF-16 LE and BE, Latin-1, round trip, binary | `model/textfile.zig` | encodings |
| fold regions, nested, tabs | `model/fold.zig` | folding |
| occurrences, whole words | `model/occurrence.zig` | highlight |
| hunks, bars, deletions, old text | `model/linechanges.zig` | change bars |
| Markdown and markup scanners | `model/syntax.zig` | syntax |
| CSV (separator, quotes, ragged rows, BOM), JSON tree, notebook, Markdown blocks and inline, renderer by extension | `model/csv.zig`, `jsonindex.zig`, `notebook.zig`, `mdrender.zig`, `renderkind.zig` | WP11 parsers |

Not covered by a unit test (needs AppKit): every view, the header drag, the layout manager delegate, the gutter clicks, the menus, `WKWebView`, `QLPreviewView`, the outline and table data sources, the Dock and sidebar drawing.

## 5. Leftovers for Rohit

| Item | Action |
| --- | --- |
| `<repo>/.zig-cache/fm` (round A) | `rm -rf <repo>/.zig-cache/fm` (`rm -r` is blocked for the agent) |
| `<repo>/.zig-cache/buildC1.log`, `testC1.log` and the older `build*.log`, `test*.log` | optional delete |
| `assets/vendor/mermaid.min.js` (5.5 MB, copied from Kore) | keep; the bundle step copies it |
| Running MeowTerm | not quit; it still runs the old binary. Quit and reopen to see this round (`zig-out/MeowTerm.app` is new). |

## Manual test checklist for Rohit

1. New Board (⇧⌘B), fill two tiles with terminals. Drag a tile by its header onto another tile's right edge: it splits there. Drop on a tile's middle: they swap. Drop at the window's left edge: a new section. ⌘Z undoes each; ⇧⌘Z redoes.
2. Drag a divider between two tiles: it pulls to the middle, to a card height, to a 30 pt chip; the divider shows the accent while snapped. Hold ⌘: no pull. Double click it: equal.
3. Focus a tile. ⌃⌘→ moves its right edge; ⇧⌃⌘→ the section's. ⌃⌘= and ⌃⌘− step chip, card, full. Double click a header: card and full. ⌥⇧⌘← swaps with the left tile.
4. Start an agent in a tile: when it waits for you, the board's mark in the sidebar turns accent; while it works, a dot.
5. Right click a plain tab: "Attach to <board>" lists sections and New Section. From a shell: `meow board new ops`, `meow board section new Review --down`, `meow file ./README.md --board <id>`, `meow board undo`, `meow ls --json`.
6. Close a board and press ⇧⌘T: it returns with its sections and tiles; shells start again.
7. Explorer: a folder holding one folder shows "a / b / c"; click the middle name: it underlines. In a git repo, Go to File and Search leave out ignored files.
8. Open a UTF-16 file and a Latin-1 file: they read as text; edit and save; `file` still reports the same encoding.
9. Code file: gutter chevrons fold; ⌥⌘[ and ⌥⌘] work; select a word: other copies get a faint fill; edit a tracked file and save: bars appear, click one: old text. Click a path segment: the folder's menu.
10. Open `.md`, `.json`, `.csv`, `.tsv`, `.ipynb`, `.mmd`, `.html`, `.xlsx`: each renders. The icon at the right of the path row shows the source and back. Markdown and HTML files have colours in the source view.

Not checked: every drawing and key above, the layout manager's behaviour with a fold, the outline view's row identity, mermaid.js running in the bundle (the script is read from `Contents/Resources`), the first-run bundle step failure (exit 127).
