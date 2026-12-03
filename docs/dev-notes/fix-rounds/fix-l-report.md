# Fix round L: PARITY-AUDIT-6 WP1 to WP5 (look polish)

2026-12-02. Code written first, then `zig build` (clean) and `zig build test` (**407 of 407**, fix K had 402; +5 new tests). MeowTerm and Kore were not launched, no screenshot, no input, no commit. Build log deleted.

MeowTerm paths are relative to `<repo>/src`; Kore paths relative to `<kore>/Sources/KoreUI`.

## Findings

| ID | Before | After | Kore source |
| --- | --- | --- | --- |
| N1 explorer name colour | `ui/explorer.zig` name and chain segments `secondary` unless selected or tinted | `tint orelse p.text`; icon stays dim | `Files/ExplorerView.swift:431` |
| N2 chevron colour | `tertiary` | `secondary` (as project search) | `ExplorerView.swift:400`, `Chrome.glyphTreeChevron` |
| N3 active indent guide | one alpha for all guides | the selected row's parent folder's guide at `look.alpha.timeline_line` (0.16); `filetree.activeGuide` and `inGuide` (test added) | `ExplorerView.swift:188-193,515-520`, `Files.swift:11` |
| N4 git letter | 11 medium, box 10, step 18 | 11 semibold, box `look.explorer.letter_box` 14, step 14 + `Space.md` = 22, centred in the box | `ExplorerView.swift:481-485`, `Files.swift:171` |
| N5 match count | caption regular | `.digits` | `Files/SearchView.swift:238` |
| N5a toggle weight, radius | `.bold`, `z(3)` | `.semibold`, `look.radius.glyph` | `SearchView.swift:376` |
| N6 modal search and filters | 340 pt box, magnifier only, seven bordered 11 pt pills | one well the width of the list (`hl.modalWellW`) holding magnifier, field (13), harness, star and a labelled "Archived" chip as the panel's `drawIconChip`; Deleted, folder, date and sort as a second row of quiet 12 pt text chips | `History/HistoryModal.swift:111-147` |
| N7 select bar | bordered 11 pt pills, no symbols | `drawTextChip`: borderless 12 pt, symbols (`checkmark.square` / `square`, `star`, `star.slash`, `pencil`, `archivebox` / `tray.and.arrow.up`, `trash`), fill only while on, danger words red, disabled tertiary; Select all at the left, count after it, actions at the right edge | `HistoryModal.swift:148-176,285-299` |
| N8 checkbox | drawn 14 box, accent fill, checkmark | `checkmark.square.fill` or `square` symbol, body 13, text colour on, tertiary off; `look.history.check_glyph` and the box drawing are unused | `HistoryModal.swift:185-188` |
| N9 row pitch, star, gap | rows touch; accent star caption; box to logo 10 | pitch = fill 32 + `Space.xxs` 2 (`hl.rowFillH`, `hl.rowH`); star `secondary`, label size; gap `Space.md` | `HistoryModal.swift:158,181,200` |
| N10 close mark | `xmark` 10 bold | `xmark` 12 regular centred in `look.history.close_box` 26 | `HistoryModal.swift:90-96`, `Metrics.swift:120` |
| N11 placeholder | always "Search chats…" | "Search archived…" while Archived is shown (set in `refresh`) | `HistoryModal.swift:102` |
| N12 panel well height | 28 | `hl.searchH()` = `Inset.search` 8 + icon button 23 + 8 = 39; field centred in it; test added | `HistoryPanel.swift:147-201`, `Metrics.swift:40`, `Kit/Panel.swift` (`.well` adds no padding) |
| K1 scope icon on at rest | filled whenever scope is "this folder" | filled only when away from its start value (the setting, or no folder) | `HistoryPanel.swift` search row (no scope control) |
| K3, L12 unscaled history metrics | `pad`, `search_h`, `filter_h`, `modal_header_h`, `select_bar_h`, `icon_w`, `checkbox`, `icon_btn_h` plain constants | functions in `ui/history_layout.zig`; sizes and line heights scale with `look.z`, `Space` and `Inset` values do not (Kore's are constants); test at 130 percent | `Metrics.swift` (`Space`, `Inset` are static) |
| N14 section header | name medium 12 secondary, no count, buttons always drawn | name semibold 12 text colour; count (tiles in the section, slots not counted) in caption digits secondary; + and ⋯ only while the pointer is in the header; leading 12, trailing `Space.lg`; name x only after a swatch when there is one (`Space.sm`) | `Board/BoardTiles.swift:566-616` |
| N15 tile header | title 12 regular, dim when inactive; mark 12 at +12; menu always | title 13 medium text colour; mark box 14 (symbol 13) at `Space.lg`; menu while the header is hovered or the tile is active; trailing `Space.sm` | `BoardTiles.swift:147-165,190-206` |
| N16 section swatch | circle 8 | rounded square 8, `look.radius.glyph` | `BoardTiles.swift:567-570` |
| N17 active tile ring | radius 7 over square tiles | radius 0 (the tiles stay square by design) | `BoardTiles.swift:69-73` |
| N18 tile header fill | header only | left as is (same shortcut as N17) | `Theme/Board.swift` |
| N19 code blocks | text-run fill, no padding, no corner | one rounded rect (`look.radius.chip`, `p.surface`), 8 pt inset on all sides, 8 gap above and below; `MTMdTextView.drawViewBackgroundInRect:` draws it from the first and last line's used rect (`model/codewell.zig`, test added); Markdown code blocks and notebook code and raw cells; code lines are paragraphs without the 12 pt gap each had | `Renderers/NotebookRenderer.swift:204-217`, `Theme/Markdown.swift:62-70` |
| K2 Welcome button | own copy of the primary look | `draw.button(.primary)` with the symbol and label drawn over it | `Theme` button style |
| K4, L27 spinner colour | white | `pal.text` | `Palette.swift:90-94` (white on dark; text colour keeps it visible on light) |
| N20 strip radius | `radius.chip` 7 | `radius.control` 8 | `WorkspaceView.swift:1480-1500` |
| N21 strip literals | `z(12) + z(7)`, `z(7)`, `z(15)`, `z(8)`, `z(6)`, `z(22)` | `look.sidebar.mark_x`, `mark_box`, `close_from_right`, `tab_dirty`, `point`, `look.strip.dot_chip` | sidebar row tokens |
| N23 hex leading | `c.z(16)` ×3 | `look.hex.leading` | `Size.Hex.leading` |
| N24 media | `z(420)`, `z(40)`, `z(12)`, `z(28)` | `look.media.*`; the PDF page field's insets carry a `shortcut:` comment | `Theme/Media.swift:41-46` |
| L17 Choose width | `68` ×2 | `look.settings.choose_w` | `Settings` |
| Section 7 items checked | `Size.logoRow`; `.panel(.well)` | `Size.logoRow` = 13 equals `look.history.logo`. `.panel(.well)` = fill + radius `Radius.control`, no padding and no stroke (`Kit/Panel.swift:18-32`), which is why N12 is `Inset.search` plus the button height | `Metrics.swift:133`, `Kit/Panel.swift` |

## Tests

| Run | Result |
| --- | --- |
| `zig build` | clean |
| `zig build test` | 407 of 407 (fix K: 402) |
| New or rewritten | `filetree` active guide; `codewell` box; `boardlayout` centre-in; `history_layout` search well (100 and 130 percent), row pitch (32 + 2), `titleX`, well width, icon strip; panel height rewritten for the new well |

## What is left

| Item | Why |
| --- | --- |
| N18 tile header fill, tile corners | needs rounded tiles; documented shortcut |
| Section and tile ⋯ stay visible while their menu is open | the menu takes the pointer; the buttons hide when it leaves the header (Kore keeps them while open) |
| Section count has no "N waiting", "N failed" words | MeowTerm tiles have no chat state |
| L24 and L25 remaining `z(<number>)` and module `const x: f64` | no Kore twin (`esearch` heights, `fileview` consts); not swept |
| History: detail strip buttons and widths (`detail_w`, `wide_w`) | MeowTerm extensions, unscaled |
| Markdown inline code and tables keep the text-run fill | Kore's inline code is a text run too; not in N19 |
| Code well does not scroll horizontally | lines wrap in the column; Kore scrolls |
| Panel `Archived` icon label is the count, modal label is "Archived" without count | Kore modal shows no count |

## WP6: hand-check list for Rohit

1. Explorer in a clean repo: file and folder names are text colour, icons dim; open the same file in project search: same colour. Select a file in a nested folder: that folder's guide is brighter. Change a file: the git letter is semibold and sits further from the edge.
2. History panel at 100 percent: nothing is filled when it opens; the well is taller (about 39); toggle Archived: placeholder reads "Search archived…".
3. History modal beside the panel: one well with the same icons plus an "Archived" chip; a quiet second row (Deleted, folder, date, sort); select bar with symbols, Delete in red, Archive and Delete at the right; rows have a 2 pt line between them; checkbox is a square symbol. Repeat at 130 percent: the well, header and rows grow with the text.
4. Board with two sections: hover a section header, + and ⋯ appear; the name is bold white with its tile count. Hover a tile header: ⋯ appears; the focused tile always shows it. Tile ring has square corners.
5. Markdown file with a code block, then two code blocks in a row, then one inside a quote: each is a rounded well with 8 pt inside and a gap outside, the text does not touch the edge, selection and copy still work.
6. Notebook with a code cell, an error output and a raw cell: well starts right of the `[n]` label, label aligns with the first code line.
7. Welcome: the button looks the same as before. Light theme, non-Claude agent working: spinner is visible.
8. Horizontal tab strip (Settings switch): tab corners 8, group chip height unchanged.
9. Settings with a long Import note and a folder row: Choose is 68 wide.
10. Open checks carried from fix K: N4 (git letter) and X1.

Skipped or not checked: nothing was seen on screen; the code well geometry (`lineFragmentUsedRectForGlyphAtIndex`, the `drawViewBackgroundInRect:` override) is the riskiest piece, check list item 5 first.
