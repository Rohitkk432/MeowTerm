# Fix round F: PARITY-AUDIT-2 WP5 and WP8, and the leftovers of rounds D and E

Nothing was launched, rendered, screenshotted or typed into; no commit; no sub-agents. Paths are relative to `<repo>/src`. Kore sources were read only (`<kore>/Sources/KoreUI`).

## 1. Result

| Check | Result |
| --- | --- |
| `zig build` | passes |
| `zig build test` | 369 of 369 tests pass |
| New unit tests | boardlayout 3, panes 2, boardhist 1 (rewritten), csv 1, jsonindex 3, hexview 4, renderkind 2, rowanim 2, session_files 1 |
| Seen on screen | nothing (rule) |

## 2. Rows closed

### WP8 board leftovers (F17, N30)

| ID | What | Where |
| --- | --- | --- |
| F17 drop ghost | The drop shows Kore's ghost: the moved tile's place filled (accent 14 %, line accent 60 %, 1.5 wide) with its mark and name, the tile it lands on outlined (dashed) where it will be, that tile dimmed (35 %), the dragged tile at 40 %. The board is solved once per zone on a copy of the tree. | `model/boardlayout.zig:387` `preview`; `ui/boardui.zig:377` `drawGhost`, `:361` `drawLabel`; `mouseDragged` computes it on a zone change |
| F17 chip pinned at 30 pt | A split can pin a flat side at a chip's height (`Split.pin`); the side keeps 30 pt at any window size. A snap to a chip, or a density step to Chip, pins; any other ratio change unpins. Saved in the session (`pin`). | `model/panes.zig:363` `verticalCut`, `:780` `setPin`; `model/boardlayout.zig:263` `apply`; `model/persist.zig` (`pin`); `model/boardhist.zig` (shape keeps `pin`) |
| F17 snap ticks | While a divider drags, a small accent label by it: on a tile divider the side that shrinks as Full, Card or Chip with the share (`Card · ½`), between sections the snap alone. | `model/boardlayout.zig:301` `snapTick`; `ui/window.zig` `divDragTo`; `ui/boardui.zig:361` |
| F17 undo across a closed terminal | The history keeps each tile's kind, folder and file. Undo of a close makes a fresh terminal (shell starts again) or file view in its place; redo takes it out again. The history no longer clears. | `model/boardhist.zig:244` `needsRevive`, `:251` `revive`, `Hist.revived` |
| F17 Room pull | The grip at a tile divider's middle (6 by 28, secondary on the line, accent under the pointer) opens room when pulled: dashed outline (accent once it will open) and the label "Room"; letting go opens a slot after the gutter's child, one undo step. | `ui/window.zig:431` `onGrip`, `divMouseDown`, `divMouseUp:500`, `divDraw:532`; `model/boardlayout.zig:350` `roomPull`; `model/panes.zig:566` `openSlot`; `model/workspace.zig:684` `openRoom`; `ui/boardui.zig:369` `drawRoom` |
| F17 drop a strip tab on a board | With a board shown, a strip tab is not selected on press; dragged down over the board it shows the same ghost, and let go it joins the board where the drop says (into a section, beside a tile, a swap, a new section). One undo step. | `ui/tabstrip.zig` (`Down.held`, `dragged`, `up`); `ui/boardui.zig:616` `incomingHover`, `:641` `incomingDrop`; `model/workspace.zig:699` `attachTabAt`; `model/panes.zig:550` `sectionForDrop` |
| N30 Compare as the changes modal | The list of changed files on the left (240 wide, one row: pencil, name, folder cut at the head, counts) and a rule; narrow (under 560) the name and counts stand in the top row; the close button; a sticky file header (path in the modified colour, counts, "Open in editor"); the rows in a panel (surface, rounded, border) with sideways scroll; the floating bar `1 file · +n −m`, up and down chevrons (off for one file), Done. | `ui/fileview.zig:2645` `drawCompare`, `:2580` `cmpBar`, `compareScroll`, `compareHit` |

### Leftovers of rounds D and E

| Row | What | Where |
| --- | --- | --- |
| Status row for rendered files | Right aligned items, secondary, `xl` apart, the renderer's facts then the size (Kore `RendererFacts`). A file with no renderer and no text (an unreadable one) has no row. | `ui/fileview.zig:1653` |
| Quick Open detail cut from the head | A detail too wide for its room shows `…` and the end of the folder, with the matched characters kept in the accent. | `ui/picker.zig:375` `drawMarkedHead` |
| Tab dwell groups the two | A tab let rest on another's middle third for 300 ms shows its outline and wash (the colour of its group, or of the group to be made); letting go groups the two and starts the group's rename. | `ui/tabstrip.zig:486` `restingOn`, `:496` `dwellFired`, `drawTab`, `up` |
| Dragged tab glides into its slot | On drop the tab glides from where it was let go to its slot over 150 ms. | `ui/tabstrip.zig:581`; `ui/rowanim.zig` `Tracker.seed` |
| Pulsing point on turn marks | The writing point fades between full and 35 % (0.5 s each way, linear); still under Reduce Motion; the explorer and the path rows redraw at 20 frames a second while one shows. | `ui/explorer.zig:379` `drawTouch`; `ui/rowanim.zig:18` `pulseAlpha`; `ui/files.zig` `pulseLater` |
| Kiro turn marks | Learned by READING existing Kiro session files under `~/.kiro/sessions` (no write, no session started): a `tool_call` payload with `toolName` `fs_write` (`args.path`, `args.text`), `fs_append` (same) or `str_replace` (`args.path`, `oldStr`, `newStr`); `tool_result` has the same `toolCallId`; a `user` payload starts a turn. Kiro agents now fill the explorer marks, the path row and the notice bar. | `agent/session_files.zig:643` `kiroTurnTouches`; `agent/manager.zig` `refreshTouches(e, tail, true)` |

### WP5 renderer leftovers (N12, N13, N26, N27, N28, N29, F12, F13, I3)

| ID | What | Where |
| --- | --- | --- |
| N12 / F12 Hex | Every file that does not decode as text (and no renderer claims) opens as hex: offset, 16 bytes with a wider gap after 8, ASCII, a sticky header with a rule, selection by click, drag and shift, arrows, ⌘ arrows, page, home and end keys, ⌘A, ⌘C (hex, or ASCII after a click in that column), the byte under the pointer lit in both columns, the status row `Offset 0x… (n bytes selected)`. Pages of 64 KB, 16 kept; past 4 million points the scroll maps onto the rows by proportion. A text file too large to edit stays the "too large" state unless its head is binary. | `ui/render/hex.zig:355` `load`; `model/hexview.zig` (arithmetic, tested); `ui/fileview.zig:436` `headIsBinary`; `agent/fsutil.zig` `readAt` |
| N13 / F13 SVG | `svg` is a renderer (source toggle on the path row): the picture in a WebKit page of its own, fitted up or down inside a 24 pt margin, vectors at every zoom (pinch), animation plays, no script, no network (a CSP of `img-src data:`). Facts: `width × height` from the file. | `ui/render/web.zig:149` `buildSvg`; `model/renderkind.zig` (`.svg`, `:42` `svgSize`); `ui/render/render.zig` |
| N27 PDF toolbar, thumbnails, find | Floating bar: zoom out, the zoom label (click: actual size), zoom in, fit width, thumbnails, page field with `/ n`; the strip (120 wide, 84 by 108 thumbnails, the page in view outlined in the accent, click goes to it); ⌘F find with Match Case, the count (`3 of 12`, `No results`), previous and next, close, every match highlighted, ⌘G and ⇧⌘G; ⌘= ⌘- ⌘0. | `ui/render/pdf.zig:482` `load`, `:444` `drawThumbs`, `:284` `openFind`; `ui/render/bar.zig` (the shared bar); `ui/fileview.zig` (`findOpen`, `findStep`, `imageKey` reach the PDF) |
| N27 media controls | AVKit's inline controls, video fitted and never scaled past its size; audio is the `waveform` glyph over its name and length with the controls (420 by 40) under them; pauses when the tab goes; facts `1920 × 1080 · 3:07`. | `ui/render/media.zig:97` `load`; `model/renderkind.zig` `clock` |
| N26 image markup | Pen toggle, five colours, undo (⌘Z), clear, Copy (⌘C: the picture with its markup); stroke width 3.5 screen points at any zoom, smoothed through midpoints; the zoom label and buttons; markup lives with the tab, never written to the file. | `ui/render/image.zig:167` `updateBar`, `:258` `drawStroke`, canvas mouse and `undo:` and `copy:` |
| N28 JSON search and path copy | ⌘F opens the filter field (top right: filter glyph, "Filter keys and values", close); only matches and the containers above them show, all open; right click gives Copy Value and Copy Path in MeowTerm's menu; ⌘C copies the value; the status row reads `$.users[0].name · 2 matches · {5 keys}`. | `ui/render/jsontree.zig:250` `openFilter`, `:191` `rightDown`; `model/jsonindex.zig:122` `path`, `:163` `filter` |
| N28 CSV sort | A header click sorts: ascending, descending, then the file's order; a column that is nine in ten numbers sorts as numbers, text in natural order, empty cells last. Kore's grid has no filter (checked in `DelimitedRenderer.swift`), so none was built. | `ui/render/delimited.zig:52` `sortChanged`; `model/csv.zig:213` `order` |
| N29 renderer failure notice | When a renderer cannot show the file the source shows with the notice bar "This JSON couldn't be parsed: line 214, unexpected end of input. Showing the source." (a warning point, "Show Preview" tries again); other kinds say "This file couldn't be shown as a table. Showing the source." | `ui/fileview.zig:414` (load), `:1748`; `model/jsonindex.zig:183` `failureText` |

## 3. Rows left, and why

| Row | Why |
| --- | --- |
| Room pull: the giving tile is not pressed live | Kore squeezes the tile while the grip moves; here the room is drawn over it as an outline and the layout changes on release (tiles are live terminals placed by `window.layout`). |
| Grip cursor | The grip uses the system resize cursor, not Kore's arrows-apart cursor (it is drawn from an SF Symbol with a dark edge, which needs a drawing block). |
| Strip tab onto a board from the vertical sidebar | Only the horizontal strip drags onto a board (Kore's `reorder` gesture is in the strip). A tile dropped on another tile's middle swaps inside the board; Kore sends the displaced chat to the strip. |
| Compare: one file | As Kore (`changes = [change]`). "Open in editor" closes the modal, since the file is the one under it. |
| Rendered-file facts that change with the pointer | JSON path and matches are live; the CSV `Row n, Col m` fact needs a cell selection, which MeowTerm's table does not have (existing shortcut). |
| PDF place and strip state | The page, zoom and the strip are not kept while the tab hides; thumbnails are drawn on the main thread and kept; PDFKit's text analysis is not switched off. |
| Hex font | The system monospaced font, not the Code font setting; pages are read on the main thread. |
| Image toolbar density | Kore's full density only (no compact or minimal rows); no "Add to chat" (there is no chat); a copy is at the picture's point size, not its pixel size. |
| Media | The play position is not kept while the tab hides; a video's rotation is not applied to its size. |
| JSON | No JSON Lines line numbers; values do not wrap; Kore draws the tree by hand. |
| Failure notice caret | Kore puts the caret on the bad line; here the editor opens at its top. |
| Pulsing mark: the sub-agent avatar | Needs the avatar set (`shortcut:` in `ui/explorer.zig` `drawTouch`). |
| Section 7 of the audit | By design, skipped as told. |

## 4. Manual test checklist

1. New board with two terminals. Drag a tile by its header over another tile's right edge: a filled ghost shows where it lands and the target is outlined and dimmed. Let go; ⌘Z undoes.
2. Drag a divider between two tiles: a label (`Card · ½`, `Full`, `Chip`) follows it. Drag the top tile's divider up to under 64 points: it snaps to a 30 point chip. Resize the window: the chip stays 30 high. Quit and reopen: the chip is still pinned.
3. Hover a tile divider: the line turns accent and a grip shows at its middle. Pull the grip 200 points: a dashed accent outline and "Room"; let go: a slot opens. Pull 40 points: grey outline, nothing opens. ⌘Z removes the slot.
4. Close a terminal in a board (× in its menu), then ⌘Z: a new shell starts in the same folder in its place; ⇧⌘Z closes it again.
5. With a board shown, press a tab in the strip and drag it down onto the board: the board stays shown and a ghost shows where the tab would land; let go: it joins. Let go in the strip instead: it reorders and is selected.
6. Drag a tab over another's middle and wait a moment: the other tab gets an outline; let go: they form a group and its name is editable. Drag a tab one place along and let go: it glides into its slot.
7. Edit a file on disk while it is open with unsaved edits, press Compare: the list of one file on the left, the sticky header, the panel of rows, the bar with Done. Narrow the window under 560: the list becomes the name in the top row.
8. Open a `.zip` or any other binary: hex with the header row; click a byte, shift-click another, ⌘C. Status row `Offset 0x… (n bytes selected)`.
9. Open a `.svg`: the picture fits with a margin; the path row toggle shows the source. Open an animated one: it plays.
10. Open a PDF: the bar at the bottom. Toggle thumbnails; click one. ⌘F, type a word: highlights, `1 of n`, ⌘G steps. Type a page number in the field and press Return.
11. Open an audio file and a video: controls from AVKit; the status row names the length (and size of the picture).
12. Open a `.png`, click the pencil, pick a colour, draw, ⌘Z, then Copy and paste in another app.
13. Open a `.json`: ⌘F, type a key; only matches and their parents show. Right click a row: Copy Value, Copy Path. Open a broken `.json`: the source with the notice bar and Show Preview.
14. Open a `.csv`: click a header three times: ascending, descending, file order.
15. Ask Kiro to write a file in a tab: the explorer row shows `+n −m` and a pulsing point while it writes; Kiro marks need a live Kiro session to check.

## 5. Leftovers for Rohit

My logs in `<repo>/.zig-cache/`: none kept (deleted with single-file `rm`). Older logs of earlier rounds remain: `rm <repo>/.zig-cache/*.log`.

Skipped or not checked: everything rendered (no launch allowed). Risk: the hex, PDF, media, image toolbar, JSON filter, Compare and board overlays are AppKit code that compiled and has unit-tested arithmetic but was never run; the first manual pass above is what will find layout slips.
