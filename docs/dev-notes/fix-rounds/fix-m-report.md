# Fix round M: PARITY-AUDIT-7 WP1 to WP5

2026-12-02. Code written, then `zig build` and `zig build test` only. Nothing launched, no screenshot, no input, no commit. No build logs were kept.

MeowTerm paths are relative to `<repo>/src`. Kore paths are relative to `<kore>/Sources/KoreUI`.

## 1. Result

| Check | Result |
| --- | --- |
| `zig build` | passes |
| `zig build test` | 418 of 418 pass (fix L was 407; 11 new: history layout 3, Markdown metrics 5, image canvas 2, strip 1) |

## 2. Findings

| ID | WP | Before | After | Kore |
| --- | --- | --- | --- | --- |
| N25 | 1 | Row fill from x 4 to `listW - 4`; logo, checkbox at x 10; age ends 10 from the edge; hover icons end 4 from the edge. | Fill is `rowFillRect`: x 10, width `listW - 20`, level with the well. Content starts `rowContentX` 20. Age ends at `listW - 10 - 10`. Hover icons end `listW - 10 - 4`. `titleX`, `checkboxHit`, `actionAt` and the right-column reserve (`rightCols`) follow. `actionAt` used `w - pad` while drawing used 4; both now use one value. | `History/HistoryPanel.swift:113,349,350`; `HistoryModal.swift:50,200-203` |
| N32 | 1 | `modalHeaderH` 40: title centre y 20, well top y 48. | `modalHeaderH` = `pad + closeBox` (36 at 100 percent); `modalHeaderCy` = 23; well top 44. The close mark and title use `modalHeaderCy`. | `HistoryModal.swift:50,85-98` |
| N26 | 2 | Scroll view filled the pane; toolbar lay over the picture. | Scroll view frame is `viewerframe.canvas`: 24 left, top and right, 68 bottom. The width and height flex keeps those margins on resize. `fit` reads the scroll view's bounds, so "fit" leaves the margins. | `ImageRenderer.swift:21-25`; `Theme/Metrics.swift:71-74` (the top uses `canvasSide` 24, as `ImageRenderer` does; `canvasTop` 44 is not used there) |
| N31 | 2 | Zoom label as wide as its text + 12. | Fixed `look.viewer.zoom_label_w` 44 (`Item.w` on a label item). | `ImageViewer.swift:319-324`; `Metrics.swift:147` |
| N27 | 3 | Body 14; headings 26/21/17/15/14/14; code 13; paragraph, heading, list `after` 10, bullets 4; no line spacing; margin 28 on all sides. | Body 13; headings 26/20/15/13/11/11; code 12 (inline code 12 in 13 text); line spacing 3 on paragraphs and list items. Gap between blocks is the larger of the two margins (heading 16, paragraph 2, top-level list 12, code, table and picture 8, rule 6; none between list items; a quote edge adds 8; table rows stay 1 apart). Page margin: side 39, top 16, bottom 40 (see 3.1). Same margins for notebooks. | `Theme/Markdown.swift:32-57,99-104`; `Typography.swift:10,22`; `MarkdownView.swift:42-70`; `Metrics.swift:210-216`; `Renderers.swift:42-43`; `MarkdownRenderer.swift:112-118` |
| N28 | 4 | Code wrapped in the well; no Copy; 8 pt under the well. | Wrap kept (`shortcut:` comment on `appendWell`: one NSTextView cannot hold a scroll view per block; upgrade by drawing each well as an attachment cell). Hover Copy added: `doc.on.doc` in a 22 pt button at the well's right edge, in a 22 pt row kept under every Markdown code block, then the block gap. Hover covers the well and the row. A click copies the block's text without its last line break. Notebook cells have no Copy row (Kore's notebook code cell has none). | `Shared/Kit/MarkdownView.swift:138-165`; `Theme/Work.swift:289` |
| N29 | 4 | Top and bottom edges taken from `lineFragmentUsedRect`, semantics unverified. | Read in code, not run. TextKit 1 reports a line's used rect without paragraph spacing: the fragment rect holds the spacing before and after, so selection highlights hug the line and leave the spacing as gaps. The code already assumes that. Result: well top = first line top - 8, outside gap above = previous block's `after` (the larger margin), bottom likewise. The reasoning is in the doc comment on `wellOf`. A run is still needed to be certain (hand-check 5). | n/a |
| N30 | 5 | Close centre 15 from the tab edge; text at 34 in letters mode; mark at x 12 in every mode; the dot became the x when the tab was hovered. | `strip_layout.closeFromRight` = 9 (the 18 pt box ends at the edge); `textX` 34 (name) and 28 (letters); `markCx`: name 19, letters 15, mark mode centred in the tab after 6 pt. The dot turns into the x only while the pointer is on the x (`hover_close`). Hit test uses the same centre. | `WorkspaceView.swift:1615,1637,1677-1701` |

## 3. Notes

### 3.1 N27 style and margin

| Point | Result |
| --- | --- |
| Which style | Kore's default. `ChatStyle.current` falls back to `.cli` (`Markdown.swift:99`), which takes the Classic metrics (`textScale` 1, `leading` 3). No question was asked. Document style (14 pt, leading 5, other gaps) was not built. |
| Margin | The audit said the margin grows with the window. The code says otherwise: `MarkdownRenderer.swift:115` and `NotebookRenderer.swift:135` read `ChatColumn.window`, which is `fitting(Layout.Window.defaultWidth)` (`Metrics.swift:78`, 880), a constant: 24 + 80 x 0.04 = 27, +12 = 39. MeowTerm now does the same: `mdmetrics.sidePad(look.markdown.window_w)` = 39. `sidePad(width)` implements `fitting` for any width and is tested at 500, 800, 880, 1400 and 3000; it is not called with the live width because Kore does not. |
| Text container | 39 less the 5 pt line fragment padding is the container inset; the bottom 40 is a content inset on the scroll view (24 beyond the 16 inset), so it only lengthens the scroll range. |
| Zoom | Font sizes follow the whole-UI zoom. Gaps, margins and the Copy row do not (Kore's are constants). |

### 3.2 What is left

| Item | State |
| --- | --- |
| Sideways scroll of Markdown code (N28) | Not done by choice: the text view cannot hold a scroll view per block. Long lines wrap. `shortcut:` comment in `ui/render/markdown.zig` `appendWell`. |
| Copy confirmation | The check mark shows until the pointer leaves the block; Kore resets it after 1.2 s. No timer was added. |
| Markdown pictures and diagrams | Their own spacing in `appendPicture` and `appendDiagram` was not changed to the collapsed gaps. |
| Tab strip, name mode | The mark x in name mode is 12 + 7 = 19, as before (equal to Kore). The strip is off by default. |
| Quote block | Text is still only coloured secondary; Kore's quote has a fill and 4/8 padding. Not in this audit. |
| L15, L24, L25, N18, L26 | Unchanged (audit 7 marks them partial or left by choice). |

## 4. Files

| File | Change |
| --- | --- |
| `look.zig` | `viewer`, `markdown`, `strip.lead_*`, `strip.gap_*` |
| `model/mdmetrics.zig` (new, tested) | heading sizes, collapsed gap, `gapAfter`, `sidePad` |
| `model/viewerframe.zig` (new, tested) | image canvas frame |
| `ui/history_layout.zig`, `ui/historyui.zig` | N25, N32 and tests |
| `ui/render/image.zig`, `ui/render/bar.zig` | N26, N31 |
| `ui/render/markdown.zig`, `ui/render/common.zig`, `ui/render/notebook.zig` | N27, N28, N29 |
| `ui/strip_layout.zig`, `ui/tabstrip.zig` | N30 and test |
| `tests.zig` | registers the two new modules |

## 5. Hand-check list for Rohit

| # | Check | Finding |
| --- | --- | --- |
| 1 | History panel: put the pointer on a row. The fill starts at the search well's left edge; the logo sits 10 pt inside it; the age is 10 pt inside the fill's right edge. Same in the modal; the modal's title is level with the close mark and the well starts 44 pt down. | N25, N32 |
| 2 | Open an image taller than the pane. At fit, 24 pt of ground at the sides and top; the toolbar clear of the picture. Change the zoom: the toolbar keeps its width. | N26, N31 |
| 3 | Open a Markdown file with headings, a paragraph and a list, then the same file in Kore. Compare body, heading sizes, gaps, left margin (39) and the end margin (40). | N27 |
| 4 | In a code block, hover the block and the strip under it: the Copy icon shows at the right; a click puts the code on the pasteboard without a final empty line. A long line wraps. | N28 |
| 5 | Look at the gap above and below a code block: 8 pt of ground outside the well and 8 pt inside. If the top gap looks twice the bottom one, the used rect includes the spacing and `wellOf` needs the fragment rect instead. | N29 |
| 6 | Only with the strip on: the x on a hovered tab 9 pt from the edge; a dirty tab keeps its dot until the pointer is on the x. | N30 |

Not checked: nothing was seen on screen; the TextKit behaviour in N29, the Copy hover tracking (a tracking area owned by the text view, with `mouseMoved:`, `mouseExited:` and `mouseDown:` overrides that call the NSTextView implementation) and the scroll view content inset are verified by compiling only.
