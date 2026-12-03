# Fix round N: PARITY-AUDIT-8 WP1 to WP3

Scope: WP1 (Markdown table grid), WP2 (quote box, nested), WP3 (M4, M5, R6 to R9). WP4 (terminal font and padding) skipped by decision. Nothing was launched, no screenshots, no input. Only `zig build` and `zig build test` ran. Nothing is committed.

## Findings

| ID | Before | After | Kore source |
| --- | --- | --- | --- |
| M1 table | One monospace text row per table row, cells padded and joined by `  │  `, no rules, header left aligned (`mdrender.zig`, `block_mono`). | Row run = cells joined by `\t`, body font (bold header). Tab stops per column from measured widths (`model/mdlayout.zig` `columnWidth`, `columnX`, `tabStop`). The view draws a rule-coloured ground (text at `look.alpha.timeline_line`, 16 percent) and a background rectangle per cell (`markdown.zig` `drawTables`). Header text is centred on its column with centre tab stops, body text starts 2 into the cell. Cell padding 2, rule 1, from `look.markdown.table_cell_pad` and `table_rule`. A row's pitch is line + 4 + 1 (`rowBefore`, `rowAfter` as paragraph spacing). | `MarkdownView.swift:262-303` (`Grid` spacing `Stroke.hairline`, `.padding(Stroke.hairline)`, `.background(Theme.tableRule)`, header `.bold` and `.center`, cell `.background(Theme.background)`), `Markdown.swift:25,70` (`tableRule = timelineLine`, `tableCell` 2) |
| M2 quote | Text indented 16 per level and drawn in the secondary colour. | Text in the text colour. Box per level from the first to the last line, fill `surface`, radius `look.radius.chip` (7). Content indent 24 per level (16 + 8), right padding 8 per level, 4 above and below per box (`mdlayout.quoteContentLeft`, `quoteContentRight`, `quoteBoxLeft`, `quoteBoxRight`, `quoteEdge`). A nested box sits inside the outer one (left 16 then 40, right 0 then 8). Box edges are paragraph spacing before the first and after the last block (`quoteBefore`, `quoteAfter`) plus the existing 8 gap. Code wells keep their tail inside the quote's right padding. | `MarkdownView.swift:117-120`, `Markdown.swift:26,64,71` (`quoteFill = surface`, `quoteIndent` 16, `Inset.quote` 4/8/4/8) |
| M4 Copy check | The check mark stayed until the pointer left the block. | Reset after `look.markdown.copied_ms` (1200) by a one-shot `onMainAfter`; a later Copy restarts the time (`copied_gen`). | `MarkdownView.swift:176-179`, `Work.swift:299` (`Motion.copied` 1.2) |
| M5 picture and diagram gap | Fixed `c.z(10)` under each. | `mdmetrics.gapAfter` (8 against another block, more against a heading or list). `appendPicture`, `appendDiagram` and `appendImage` take `after`; the notebook passes 10 as before. | `MarkdownRenderer.swift:102` (`blockGap` 8) |
| R6 hit between rows | Pitch (fill + 2) selected the row, so the 2 pt line under a row hit it. | `history_layout.rowAt` takes the line height and returns null in it; the caller passes `look.space.xxs`. | `HistoryModal.swift:158` (`LazyVStack(spacing: Space.xxs)`) |
| R7 Select all | Chip never disabled. | Disabled when the list of matches is empty (`.on = s.visible.len == 0` for chip 0). | `HistoryModal.swift:140` |
| R8 panel height | rows x 34. | rows x 34 - 2. | `HistoryPanel.swift:70-90` (n x 32 + (n - 1) x 2) |
| R9 board buttons | Section + and ... showed only while the pointer was in the header. | Also while the menu opened from that section is open (`Ui.menu_sec`, `overlay.menuOpen`). | Fix L note in audit 8 |

## Files

New: `src/model/mdlayout.zig`. Edited: `src/look.zig`, `src/tests.zig`, `src/model/mdrender.zig`, `src/model/mdmetrics.zig`, `src/ui/render/markdown.zig`, `src/ui/render/common.zig`, `src/ui/render/notebook.zig`, `src/ui/history_layout.zig`, `src/ui/historyui.zig`, `src/ui/boardui.zig`, `src/ui/overlay.zig`.

## Tests

`zig build` passes. `zig build test`: 423 of 423 pass (418 before).
New or changed: `mdlayout.zig` (column widths and positions, header centring and body text start, row bands and pitch at zoom 1 and 2, quote nesting insets, box reach), `mdrender.zig` (table rows are tab joined, header bold), `mdmetrics.zig` (table rows touch), `history_layout.zig` (R6 hit, R8 height).

## What is left

| Item | Note |
| --- | --- |
| Table wider than the column | Rows wrap, which breaks the tab alignment. Kore scrolls sideways. `shortcut:` limit, one text view cannot hold a scroll view per table. |
| Cell inline marks | `code` and `**bold**` inside a cell still show their marks (the parser keeps the cell as raw text). Kore formats them. |
| Table wraps inside a cell | Long cell text does not wrap within its column (Kore cells can). |
| Table registry | `tables` in `markdown.zig` grows by one entry per table per render and is never freed (`shortcut:` comment). |
| Two quotes with no block between | `> a`, blank line, `> b` merge into one box; Kore draws two. |
| Picture, diagram inside a quote | They carry no quote mark, so a box is split around them. |
| Code well inside a quote | Its well still spans to the column's right edge, past the quote's 8 pt padding. |
| WP4 | Skipped by decision. |

## Hand-check list (Rohit)

| # | Check |
| --- | --- |
| 1 | Open a Markdown file with a table next to Kore: rules around every cell, header bold and centred, body text 2 pt inside the cell, rows level with each other. |
| 2 | Table with an empty cell and a ragged row: columns stay aligned. |
| 3 | A table right after a paragraph and before a heading: 8 pt above the top rule, 8 pt below the bottom rule. |
| 4 | A `>` quote: filled rounded box 16 pt in from the left, text 8 pt inside, 4 pt above and below. |
| 5 | A nested `> >` quote: inner box inside the outer one, text 24 pt further in per level. |
| 6 | A table or quote at zoom 130 percent: grid and box edges still hug the text. |
| 7 | Click Copy on a code block: the check mark goes back to the copy icon after about 1.2 s. |
| 8 | A picture and a Mermaid diagram between paragraphs: 8 pt gaps. |
| 9 | History panel with 3 rows: no extra 2 pt under the last; click on the 2 pt line between rows does nothing. History modal with no matches: Select all is dimmed. |
| 10 | Board: open a section's + menu with the pointer away from the header; its buttons stay until the menu closes (they may need one mouse move to redraw after it closes). |
