# Fix round H: PARITY-AUDIT-3 WP3, WP4, WP6 and the fix-g leftovers

Nothing was launched, no screenshot, no fake input, no commit. Checks run: `zig build` (clean) and `zig build test`.

| Check | Result |
| --- | --- |
| `zig build` | success, no output |
| `zig build test` | 386 of 386 tests pass (round G: 373) |
| New unit tests | csv 5 (selection, tsv, column hit and rule drag, one-line cell, thousands), jsonindex 4 (JSON Lines, bad line, rows and filter, default opening), mdrender 2 (nested quotes, pictures and mermaid), notebook 1 changed (four output kinds), renderkind 1 changed, syntax 1 (tag over lines), linechanges 1 (bars shift), kept 1 |

## Rows closed

| Row | What changed | Where |
| --- | --- | --- |
| WP3 P8 CSV grid | Drawn by hand: header always in view, row-number gutter, columns fitted to the header and first 200 rows (60 to 280 pt), drag a column's rule, double click fits it, three-way sort with the chevron, hover row, cell selection by mouse, shift and keys, ⌘C as TSV, ⌘A, Esc, tooltip with a cut-off cell's text, "Showing the first 100,000 rows" note row. First row is always the header (Kore), limit 100,000 rows (was 200,000) | `ui/render/delimited.zig:211` `drawGrid`, `:442` `headerDown`, `:538` `copyAction`, `:269` `drawNote`; `model/csv.zig` `Selection`, `tsv`, `colAt`, `edgeAt`, `oneLine`, `max_rows` |
| WP3 fix F "Row n, Col m" | The status row starts with the selected cell, then rows, columns, separator | `ui/render/delimited.zig:336` `factsWith` |
| WP3 P9 JSON tree | Drawn by hand: explorer geometry, editor colours in the Code font, root row and the level under it open, chevrons, indent guides (the selected row's parent's brighter), selected row fill (accent when focused), hover, lit filter matches, ⌥ open all, Copy Value and Copy Path menu, keys (arrows, page, home, end, Return, Space), tooltip for values over 60 characters | `ui/render/jsontree.zig:187` `drawTree`, `:273` `factsFor`; `model/jsonindex.zig` `buildRows`, `defaultExpanded` |
| WP3 JSON Lines | `.jsonl` and `.ndjson` (also `.webmanifest`, `.babelrc`) open as a root a line, with the line number in a gutter and `Line n` and `JSON Lines` in the status row | `model/jsonindex.zig:61` `parseLines`; `model/renderkind.zig` `jsonLines`; `ui/render/jsontree.zig` `measureGutter` |
| WP6 failure caret | A JSON that does not parse opens its source with the caret on the bad line (JSON Lines: the bad line of the file) | `ui/fileview.zig:1223` `caretOnLine`, `:477`; `model/jsonindex.zig:313` `failureText` |
| WP4 P6 inline pictures | A picture alone on a line (`![alt](src)` or `<img src alt>`) is drawn from the file's folder, fitted to the column, never scaled up; remote or unreadable ones show the alt text | `model/mdrender.zig:62` `standaloneImage`; `ui/render/markdown.zig:219` `appendPicture`, `imageFrame` |
| WP4 P6 Mermaid blocks | A mermaid fence is drawn by mermaid.js in a web view laid over its place in the text, as tall as the page says (WKWebView, as Kore) | `ui/render/markdown.zig:244` `appendDiagram`, `reposition`; `ui/render/web.zig:96` `buildMermaidBlock` |
| WP4 P6 HTML blocks | The one HTML block Kore handles, `<img>` alone on a line, is read (Kore has no other) | `model/mdrender.zig` `attribute` |
| WP4 P6 nested quotes | Quotes nest to any depth and hold lists, code and pictures; each depth indents 16 pt and is dim | `model/mdrender.zig:295`, `Run.quote`; `ui/render/markdown.zig` `runStyle` |
| WP4 P6 file links | A relative link opens the file in a preview tab when it is inside the folder and exists; web and mail links go to the system; `#anchor` does nothing | `ui/render/markdown.zig:311` `linkClicked`; `ui/render/common.zig` `append` |
| WP4 P7 notebook image outputs | Outputs are text, image (png, jpeg, gif, fitted, never scaled up) and error (name in the danger colour, message, traceback without terminal colours); code cells show `[n]` in a 36 pt gutter and the editor's colours | `model/notebook.zig:54` `output`; `ui/render/notebook.zig:68` `appendOutput` |
| WP6 diagram error source | Mermaid's failure shows the reason and the source with numbered lines and the bad one lit (Kore `koreDraw`), in file and block mode | `ui/render/web.zig` `draw_js` |
| WP6 grip cursor | Arrows apart from a line, white with a one point dark edge, drawn from the SF Symbol; the system cursor stays as fallback | `ui/window.zig:479` `gripCursor`, `divMoved` |
| WP6 hex font | The hex view uses the Code font (new `draw.Face.code`, shared with the JSON tree); the font is cached so rows do not look it up per run | `ui/render/hex.zig`, `ui/draw.zig`, `ui/render/common.zig` `monoFont` |
| WP6 PDF and media place | The page, zoom, fit state and thumbnails strip of a PDF and the play position of media are kept when the view is made again (file changed on disk). A hidden tab already keeps its view | `ui/render/kept.zig:22`, `pdf.zig` `load` and `free`, `media.zig` `load` and `free` |
| WP6 image toolbar | Three densities: full; compact (no percentage, one pen swatch, no Clear when narrow); minimal (fit, pen, undo, Copy). The first that fits the pane is used. Copy writes the picture at its pixel size | `ui/render/image.zig:192` `barItems`, `updateBar`, `copyImage` |
| WP6 drag onto a board from the sidebar | A chat tab dragged in the vertical sidebar over a shown board shows the drop ghost and lands on release, as from the strip | `ui/sidebar.zig:47`, `mouseDragged`, `mouseUp`; `ui/boardui.zig` `incomingHover`, `incomingDrop` (now take the view they are dragged in) |
| G leftover multi-line markup tags | A tag that runs over lines keeps its attribute colours on every line (`tag` state) | `model/syntax.zig:20`, `scanMarkup` |
| G leftover "Redraw everything" | It is the last row of the Code font card | `ui/settings.zig` `buildText` |
| G leftover fold regions at idle | Regions are worked out 300 ms after the last edit | `ui/fileview.zig:3005` `scheduleRegions` |
| G leftover change bars while typing | Bars below an edit move with the lines, the hunk being typed in grows; the next git read replaces them | `model/linechanges.zig:45` `shift`, `ui/fileview.zig:909` |
| G leftover Edit > Delete | Added before Select All, no key | `app.zig:382` |

## Rows left, and why

| Row | Why |
| --- | --- |
| WP6 P17 avatar on turn marks | Needs which sub-agent wrote each file. MeowTerm reads only the chat's own transcript; sub-agent writes are in separate `agent-*.jsonl` files and there is no spawn order or shape set. A real data change, not a drawing change |
| WP6 P16 dimmed and unread alphas | Kore reads them only in chat, usage and agent-map views (and the empty-tab brand mark). MeowTerm has none of those views, so there is no consumer to wire the tokens to |
| Markdown: one selection across a picture or diagram | Selection runs over the text only; a picture or diagram is not copied (Kore selects across rows) |
| Markdown: picture alt tooltip | Kore uses a system help tag; MeowTerm allows custom tooltips only and the picture is part of the text, with no hit area of its own |
| Compact image toolbar swatch | One swatch that takes the next colour on a click; Kore opens a menu of the five |
| Diagram web views | Made when a diagram's place first comes within a screen of the view and kept until the tab closes; Kore keeps the last few |
| JSON strings | Shown as the parser decoded them; Kore shows the escapes as written |
| Sub-pixel items not read | Kore `Theme.Grid` sort chevron weight and the digits font weight are copied from the symbol and the system digit font, not measured |

## Notes for review

| Item | Detail |
| --- | --- |
| Markdown view now TextKit 1 | `common.textView` asks for the layout manager first, which keeps the view on TextKit 1. The picture and diagram cells need it |
| Diagram overlay | The web view is a subview of the text view, positioned from the cell's glyph rect when the text view's frame or the clip view's bounds change |
| First row of a CSV | Always the header, as in Kore. A numbers-only first row was a data row before |
| Row limit | 100,000 rows (Kore `Limit.csvRows`), was 200,000 |
| Untested by running | Everything drawn or laid out: the grid, the tree, pictures, diagrams, the notebook, the cursor, the toolbar rows, the board drop from the sidebar. Only models have unit tests. One `zig build test` run printed `ipc: refused a connection from uid 501` and exited non-zero; the next run and a direct run of the test binary passed 386 of 386 |

## Manual test checklist

1. Open a `.csv` of a few hundred rows: header stays at the top and row numbers at the left while scrolling both ways.
2. Click a header: ascending chevron, again descending, again the file's order. Row numbers follow the sorted rows.
3. Drag a column's right edge: it widens; the cursor is left-right. Double click the edge: it fits its content.
4. Click a cell, shift-click another, drag across cells: a tinted block with an accent outline. ⌘C, paste elsewhere: tab-separated text. Status row reads `Row n, Col m · ...`.
5. Arrow keys, Page Up and Down, Home, End move the cell; Esc clears it. Hover a cut-off cell: its full text in MeowTerm's tooltip.
6. A CSV over 100,000 rows ends with "Showing the first 100,000 rows".
7. Open a `.json`: the root row and the level under it are open. Click a chevron or double click a row; ⌥ click opens everything under it. Select a node: status shows `$.path`. Right click: Copy Value, Copy Path. ⌘F filters; matches are lit.
8. Open a `.jsonl`: each line is a root with its number at the left; status shows `Line n`, and `N lines · JSON Lines`.
9. Break a `.json` (remove a brace): source opens with a notice and the caret on the bad line. Same for a `.jsonl` line.
10. A Markdown file with `![x](pic.png)` beside it: the picture shows, fitted, not enlarged. A missing file or `https://` picture shows its alt text.
11. A fenced `mermaid` block: a diagram appears in place and the text below moves to fit. Break its syntax: reason and numbered source with the bad line lit. Resize the window: the diagram follows.
12. `> a` then `> > b`: the inner quote is indented further. A list inside a quote keeps its marks.
13. Click `[other](docs/other.md)` in a Markdown file: it opens in a preview tab. A web link opens the browser. `[x](#top)` does nothing.
14. A notebook with an image output: the image shows under its cell, fitted. An error output shows the name in red, the message, the traceback.
15. Hover a tile divider on a board: the arrows-apart cursor over the grip, the resize cursor over the line.
16. Open a binary file: the hex view uses the Code font (change it in Settings > Text to see it follow).
17. Open a PDF, go to page 5, zoom in, open thumbnails, change the file on disk (touch it): the page, zoom and strip stay. Same for a media file's play position.
18. Narrow an image pane: the toolbar drops the percentage, then the extra swatches and Clear, then zoom. ⌘C copies at pixel size.
19. On a board tab, drag a chat tab from the vertical sidebar onto the board: the ghost shows, release places it.
20. An HTML file with a tag spread over lines: the attributes keep their colour on each line.
21. Settings > Text: "Redraw everything" is the last row of the Code font card. Edit menu has Delete.
22. Type a new line above a changed line in a tracked file: its bar moves down with it. Fold a region, type: chevrons update about 300 ms after you stop.

## Leftovers for Rohit

Old logs from earlier rounds remain in `<repo>/.zig-cache/`: `build1.log`, `buildB1.log` to `buildB4.log`, `buildC1.log`, `test1.log`, `test2.log`, `testB1.log` to `testB3.log`, `testC1.log`. This round's logs and scratch files were removed.

Not checked: any rendered result (no launch, by rule), WKWebView message delivery for a diagram's height, `NSTextAttachmentCell` sizing on the target macOS.
