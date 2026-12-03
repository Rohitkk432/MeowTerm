# MeowTerm vs Kore parity audit, round 7 (re-check after fix round L)

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Inputs: `docs/PARITY-AUDIT-6.md`, `docs/fix-l-report.md`. Chat view is out of scope.

## 0. Method and limits

| Step | What | Result in |
| --- | --- | --- |
| 1 | Re-read the code behind every audit 6 finding (N1 to N24, K1 to K4, L12, L15, L24 to L27) and the Kore source it cites. | section 2 |
| 2 | Read fix L's riskiest new code line by line: the code well (`ui/render/markdown.zig:161-228`, `model/codewell.zig`, `ui/render/notebook.zig:46-150`), the history modal (`ui/historyui.zig`, `ui/history_layout.zig`), the board headers (`ui/boardui.zig:316-398`). | section 3 |
| 3 | Read for the first time against Kore: `Shared/Kit/Panel.swift` (`.panel(.well)`, `.panel(.panel)`), the modal's outer frame, `Size.logoRow`, `ImageFileView` and `ImageToolbar`, `DelimitedRenderer`, `JSONRenderer`, `MermaidRenderer`, `WebRenderer`, `MarkdownView` and `MarkdownRenderer`, `TabItem`, `HistoryPanel` row container. | section 4 |
| 4 | Verdict and work packages, look first. | sections 5 and 6 |

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | A finding is a difference between what the code draws and what Kore's source draws. Nothing was seen. |
| No build, no test run | The fix L count (407 of 407) was not re-run. |
| TextKit behaviour | Whether `lineFragmentUsedRectForGlyphAtIndex:` includes `paragraphSpacingBefore` and `paragraphSpacing` decides the code well's height (N29). The code and the docs could not settle it without running. It is on the hand-check list. |
| Not read | `PDFRenderer` text layer, `QuickLookRenderer`, `SVGRenderer`, the Mermaid script body (the page CSS was compared, the library call was not), `WebRenderer` sandbox rules. |

## 1. Summary

| Source | Result |
| --- | --- |
| Audit 6 findings (N1 to N24, K1 to K4, L12 to L27) | **All closed or left by documented choice. 0 open.** Closed: N1 to N17, N19 to N21, N23, N24, K1 to K4, L12, L17, L27. Left by choice: N18 (tile header fill, same shortcut as N17), L26. Still partial, unchanged: L15, L24, L25 (token hygiene, not visible). |
| Regressions from fix L | **None that breaks a feature.** One unverified geometry risk in the code well (N29) and two small ones (section 3). |
| New findings on surfaces audit 6 did not compare | **9**: 0 High, 4 Medium, 5 Low (section 4). |

**Is there a gap Rohit would notice on screen?** Yes, four, all Medium. Two are on surfaces he opens first:

| # | What he sees | Where | Finding |
| --- | --- | --- | --- |
| 1 | History panel and modal: the hover and selection fill of a row runs 6 pt wider than the search well above it on both sides, and the logo, title and age sit 10 pt closer to the edges than in Kore. In Kore the list sits inside the panel's 10 pt padding and each row adds 10 pt of its own. | `ui/historyui.zig:503,505,520` | N25 |
| 2 | Image tab: the picture fits the whole pane edge to edge and the floating toolbar lies over its bottom. Kore keeps 24 pt at the sides and top and 68 pt at the bottom for the toolbar. | `ui/render/image.zig:105-118,436-443` | N26 |
| 3 | Markdown file: body text is 14 pt, headings 26 / 21 / 17 / 15 / 14 / 14, paragraph gap 10, page margin 28 on all sides. Kore at its default chat style (CLI, so Classic metrics) is 13 pt, headings 26 / 20 / 15 / 13 / 11 / 11, paragraph gap 2 plus 3 pt line spacing, margin growing from 36 pt with the window and 16 pt at the top. | `ui/render/markdown.zig:25,90-110,600` | N27 |
| 4 | Markdown code block: lines wrap inside the well. Kore scrolls it sideways, and shows a Copy button below it on hover. | `ui/render/markdown.zig:161-228` | N28 |

Everything else found is Low. The first-launch surfaces (Welcome, tabs, agent bar, explorer, search, board, history icons) match Kore's values in code.

## 2. Re-check of audit 6 findings

Verdict key: **closed** = the code draws Kore's value; **partial** = changed, something the finding named remains; **left** = fix L chose not to change it.

### 2.1 N findings (explorer, search, history modal, board, strip, viewers)

| ID | Audit 6 | Verdict | MeowTerm now | Kore | Left |
| --- | --- | --- | --- | --- | --- |
| N1 explorer name colour | names dim | **closed** | `ui/explorer.zig:640` `name_color = tint orelse p.text`, used at `:662,664,667`; icon stays `selected ? text : secondary` (`:622`) | `Files/ExplorerView.swift:431` `tint ?? Theme.text`; icon `:366` | none |
| N2 chevron colour | tertiary | **closed** | `ui/explorer.zig:619` `p.secondary`, 9 semibold | `ExplorerView.swift:400` `glyphTreeChevron` secondary | none |
| N3 active guide | one alpha | **closed** | `ui/explorer.zig:598,614-617` `filetree.activeGuide`, `inGuide`, `look.alpha.timeline_line` for the lit one | `ExplorerView.swift:515-520` `guideActive` | none |
| N4 git letter | medium, 10, 18 | **closed** | `ui/explorer.zig:636-642` caption `.semibold` in a `letter_box` box, step box + `space.md` | `ExplorerView.swift:481-485` `captionStrong`, `letterBox` | none |
| N5 match count | regular | **closed** | `ui/esearch.zig:823-825` `.digits` | `Files/SearchView.swift:238` `captionDigits` | none |
| N5a toggle weight | bold, 3 | **closed** | `ui/esearch.zig:710-716` `drawToggle` `.semibold`, `radius.glyph` | `SearchView.swift:376` | none |
| N6 modal search and filters | pills | **closed** | `ui/historyui.zig:328-361` well icon buttons (agent, star, Archived labelled), `:368-399` second row of quiet 12 pt text chips, `:292-296` well the width of the list | `HistoryModal.swift:111-147` | the field starts 26 pt into the well (`:305`), Kore's magnifier box ends near 29. Low, not listed. |
| N7 select bar | bordered pills | **closed** | `ui/historyui.zig:429-440` `drawTextChip` borderless 12 pt with symbol, fill only while on; `:551-606` Select all left, count, actions right, Delete red | `HistoryModal.swift:148-176,285-299` | none |
| N8 checkbox | drawn box | **closed** | `ui/historyui.zig:508-509` `checkmark.square.fill` or `square`, body size, text or tertiary | `HistoryModal.swift:185-188` | none |
| N9 row pitch, star, gap | rows touch | **closed** | `ui/history_layout.zig:58-68` fill 32, pitch fill + `xxs`; `ui/historyui.zig:503` fill height `rh`; star `p.secondary` at label size (`:532`); gap `space.md` (`:510`) | `HistoryModal.swift:158,181,200` | the fill and content x inset is wrong in both panel and modal: N25 |
| N10 close mark | 10 bold | **closed** | `ui/historyui.zig:468` `xmark` label size regular, centred in `closeBox` 26 | `HistoryModal.swift:90-96`; `Metrics.swift:120` `iconButtonSmall` 26 | none |
| N11 placeholder | fixed | **closed** | `ui/historyui.zig:744-745` | `HistoryModal.swift:102` | none |
| N12 panel well height | 28 | **closed** | `ui/history_layout.zig:26` `searchH` = `iconBtnH` 23 + 2 x `search_v` 8 = 39 | `HistoryPanel.swift:147-201`; `Panel.swift:25-32` (`.well` adds no padding, no stroke) | none |
| N14 section header | medium secondary | **closed** | `ui/boardui.zig:337-359` name `.semibold` text colour, count `.digits` secondary, buttons while `hover_sec` | `Board/BoardTiles.swift:566-616` | the count has no "N waiting" or "N failed" words: MeowTerm tiles have no chat state (by design) |
| N15 tile header | 12 regular | **closed** | `ui/boardui.zig:376-394` title body `.medium` text, mark box 14 at `space.lg`, menu on hover or focus | `BoardTiles.swift:147-165,190-206` | none |
| N16 swatch | circle | **closed** | `ui/boardui.zig:342` `fillRound` with `radius.glyph` | `BoardTiles.swift:567-570` | none |
| N17 tile ring | radius 7 | **closed** | `ui/boardui.zig:398` radius 0 over square tiles | `BoardTiles.swift:69-73` (rounded tiles) | tiles stay square by design |
| N18 tile header fill | header only | **left** | `ui/boardui.zig:380` | `Theme/Board.swift` | same shortcut as N17 |
| N19 code blocks | text-run fill | **closed in code, geometry unverified** | `ui/render/markdown.zig:161-228`, `model/codewell.zig:10-17` | `NotebookRenderer.swift:204-217`; `Shared/Kit/MarkdownView.swift:138-182` | scroll and Copy: N28; geometry: N29 |
| N20 strip radius | 7 | **closed** | `ui/tabstrip.zig:353` `radius.control` | `WorkspaceView.swift:1480-1500` | none |
| N21 strip literals | `z(...)` | **closed** | `ui/tabstrip.zig:377-378,393` use `look.sidebar.*` | sidebar tokens | `z(4)`, `z(7)` remain at `:200,223,390`, no Kore twin |
| N23 hex leading | `z(16)` | **closed** | `ui/render/hex.zig:72,233,376` `look.hex.leading` (`look.zig:148-150`) | `Size.Hex.leading` | none |
| N24 media | literals | **closed** | `ui/render/media.zig:56-68` `look.media.*` | `Theme/Media.swift:41-46` | none |

### 2.2 K and L findings

| ID | Audit 6 | Verdict | Evidence | Left |
| --- | --- | --- | --- | --- |
| K1 scope icon on at rest | filled | **closed** | `ui/historyui.zig:349,363-365` `scope_all != scopeDefaultAll` | none |
| K2 Welcome button | own copy | **closed** | `ui/welcome.zig:89-91` `draw.button(.primary)` | none |
| K3 unscaled history metrics | constants | **closed** | `ui/history_layout.zig:13-49` functions of `look.z`; tests at 130 percent (`:202-222`) | `wide_w`, `detail_w` (`:52-53`) are MeowTerm's detail strip, unscaled, not Kore |
| K4 spinner white | white | **closed** | `ui/sidebar.zig:359` `pal.text` for non-Claude | none |
| L12 zoom, overlays | partial | **closed** | same as K3 | none |
| L15 settings notes | partial | **partial, unchanged** | `ui/settings.zig:165` still ends in an ellipsis when the note exceeds its room | unseen |
| L17 Choose width | literal | **closed** | `look.zig:295` `settings.choose_w`; `ui/settings.zig:288,294` | none |
| L24 `z(<number>)` | partial | **partial, not swept** | 140 matches in `ui/` and `ui/render/` (`fileview.zig` 47, `markdown.zig` 14, `tabstrip.zig` 10, `explorer.zig` 9, `agentbar.zig` 9) | fix L says no Kore twin |
| L25 module consts | partial | **partial, not swept** | `fileview`, `overlay_layout`, `esearch` heights | none seen on screen |
| L26 settings y offsets | left | **left** | untouched | harmless at any zoom |
| L27 colour literals | partial | **closed** | `ui/sidebar.zig:359` | none |

Count: of 34 rows, 29 closed (N19 closed in code, with N28 and N29 attached), 2 left by choice (N18, L26), 3 partial (L15, L24, L25). No row is open.

## 3. Fix L regression review

| # | file:line | What was checked | Result | Sev |
| --- | --- | --- | --- | --- |
| R1 | `ui/render/markdown.zig:161-188` `appendWell`, `wellStyle` | Every line of a block gets the same `well_id`, so `longestEffectiveRange` returns one run per block. First line `before` = 8, last line `after` = 8 + `code_block.gap` 8 + `gap`. Source text carries no trailing newline (`model/mdrender.zig:271-276` joins lines with `\n`), so no blank line ends a well. | holds | none |
| R2 | `ui/render/markdown.zig:191-221` `drawWells` | Right edge = container width less the line fragment padding, left = block indent. `tail = -inset` keeps text 8 pt inside the right edge. Wells straddling the dirty rect are drawn whole (the run is read over the full storage). Two blocks in a row have different ids, so two runs. A quote's indent reaches the well through `first_indent` (`:178-179`). | holds | none |
| R3 | `ui/render/markdown.zig:213-218` | Top and bottom come from `lineFragmentUsedRectForGlyphAtIndex:` minus or plus 8. The first line carries `paragraphSpacingBefore` 8 and the last `paragraphSpacing` 16 or more. If the used rect includes the spacing before, the well starts 8 pt above where the author expects and the top gap is 16 against 8 at the bottom. If it excludes both, the well is as designed. The code, `model/codewell.zig:10-17` and its test assume "excludes"; the test only checks the arithmetic. | **unverified**, N29 | Medium if wrong |
| R4 | `ui/render/markdown.zig:223-228` | The override calls `NSTextView`'s own `drawViewBackgroundInRect:` first, then the wells. Wells are under the glyphs and under the selection highlight. | holds | none |
| R5 | `ui/render/notebook.zig:46-80,142-147` | The `[n]` label shares the first paragraph with `well = null`, `first_indent = 0`, a tab at gutter + inset. The code after the tab carries the well attribute, so the well starts at the code's glyph and the label stays outside it, as in Kore (`NotebookRenderer.swift:183-190`). Raw cells use `appendWell` with `trimEnd`. | holds | none |
| R6 | `ui/historyui.zig:457-610` | Drawing order is header, well, chips, select bar, rows (clipped), detail strip. Chips and rows use the same `hl.*` functions as the hit tests (`:650-653`), so a click lands where it draws. `rowAtPoint` uses the pitch (fill + 2), the fill uses `rh`, so a click in the 2 pt line between two rows selects the row above. Kore's gap is not a hit area. | holds, trivial | Low |
| R7 | `ui/historyui.zig:551-606` | Select all is never disabled: `c.on` (the disabled flag) is `i != 0 and count == 0`. Kore disables Select all when the list is empty (`HistoryModal.swift:148-151`). | trivial | Low |
| R8 | `ui/history_layout.zig:94` | `panelHeight` adds `rowH` per row, so the panel is 2 pt taller than Kore's list (`n x 32 + (n-1) x 2`). | trivial | Low |
| R9 | `ui/boardui.zig:357-361,394` | The section buttons draw while `hover_sec == s.id`; the tile menu while the header or the focus holds the pointer. When the menu is open the pointer leaves the header and the button hides (fix L lists this). Kore keeps it. | known, Low | Low |

Verdict: fix L did not break a feature. The history modal, the board headers and the code well compile into the same draw paths as before and use shared layout functions.

## 4. Look review of surfaces audit 6 did not check

Severity: **High** = seen on first use of the surface and differs from Kore or from the next surface. **Medium** = seen in normal use. **Low** = small, or on a surface that is off by default.

### 4.1 History panel and modal row container (new, Medium)

| # | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| N25 | `ui/historyui.zig:503` row fill from `x = look.space.xs` (4) to `listW - 4`; `:505` logo at `x = hl.pad()` (10); `:520` age ends at `listW - look.history.trailing` (10); `:535` hover icons end `trailing_actions` (4) from the edge. The search well above starts at x 10 (`:292-296`). | `History/HistoryPanel.swift:70-90` `LazyVStack` inside a `VStack` with `.padding(Space.lg)` (`:113`), so the fill starts at x 10; each row adds `.padding(.leading, Space.lg)` (`:349`) and `.padding(.trailing, showsActions ? 4 : 10)` (`:350`). Modal: `HistoryModal.swift:50` `.padding(Space.lg)`, row `:200-203`. | The hover and selection fill is 6 pt wider than the well on each side. The logo, checkbox and title start at the well's own left edge, where Kore indents them 10 pt inside it. The age and the three hover icons sit 10 pt nearer the edge. A row looks as wide as the panel; Kore's looks inset. | Fill rect `x = pad`, `w = listW - 2 x pad`; content origin `pad + pad`; right edge `listW - pad - trailing`; update `titleX` and `checkboxHit` (`ui/history_layout.zig:150,169`) and their tests. | Medium |
| N32 | `ui/history_layout.zig:36` `modalHeaderH` 40, so the title and close box are centred at y 20 and the well starts at y 48 (`ui/historyui.zig:292-296`). | `HistoryModal.swift:50,85-98`: padding 10, header as tall as its 26 pt close button, `Space.md` spacing: title centre y 23, well top y 44. | Title 3 pt too high, everything under it 4 pt too low. The extras row adds 31 pt more that Kore does not have. | `modalHeaderH` = `closeBox` and the list math from it. | Low |

The modal's outer frame is equal: `ov.modalRect` (`ui/overlay_layout.zig:33,248-252`) is the window less `Space.xl` 12 on each side (Kore `frame(width - 2 x Space.xl)`, `HistoryModal.swift:51`), the scrim is black at 0.35 (`ui/overlay.zig:1128`, Kore `HistoryModal.swift:43`), the panel fill and hairline are `panelBackground` (`:255-259`) as `PanelStyle.panel` (`Panel.swift:14`), and the shadow is 0.35 black, radius 9, 8 down (`:245-253`) against Kore's `Elevation.floating` radius 18 (a SwiftUI blur radius is twice a Core Animation one), y 8. `Size.logoRow` 13 equals `look.history.logo` (`look.zig:379`).

### 4.2 `.panel(.well)` and `.panel(.panel)`

| Modifier | Kore | MeowTerm | Verdict |
| --- | --- | --- | --- |
| `.panel(.panel)` | `Panel.swift:14` surface fill, `Radius.panel` 12, border hairline | `ui/overlay.zig:255-259` `panelBackground` at `look.radius.panel`: surface fill, text at `alpha.border` hairline; used by popovers, menus, modal, floating bars (`ui/render/bar.zig:105-106`) | equal |
| `.panel(.well)` | `Panel.swift:20` background fill, `Radius.control` 8, no line, no padding | `ui/historyui.zig:462-463` `p.background` at `radius.control`; settings search the same | equal |
| `.panel(.card)`, `.outline`, `.bubble`, `.plan` | approval cards, messages, plan | chat only, out of scope | not compared |

### 4.3 Image viewer (new)

| # | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| N26 | `ui/render/image.zig:105-118` the scroll view takes the whole pane; `:435-443` `fit` fits to its bounds; the toolbar (`ui/render/bar.zig:117-123`) is a subview 16 pt above the pane's bottom, so it lies over the picture. | `ImageRenderer.swift:21-25` canvas `.padding(.horizontal, Layout.Viewer.canvasSide)` 24, `.padding(.top, canvasSide)`, `.padding(.bottom, Layout.Viewer.canvasBottom)` 68 (`Metrics.swift:71-73`); toolbar `.padding(.bottom, Layout.Media.toolbarBottom)` 16 (`Media.swift:52`). | A tall or wide picture opened at "fit" touches the pane's edges and the toolbar covers its last 56 pt. Kore leaves a margin and keeps the picture clear of the toolbar. | Frame the scroll view at `x 24, y 24, w - 48, h - 92` inside the host. | Medium |
| N31 | `ui/render/bar.zig:80-84` a label item is text width + 12; the percentage label changes width with its text ("5%", "100%"). | `ImageViewer.swift:319-324` `zoomLabel` 44 x 28 fixed (`Metrics.swift:147`). | The toolbar's width jumps by a few points as the zoom changes. | Give the label item a fixed width of `z(44)`. | Low |

Equal on the toolbar: bar padding 6 by 8 (`bar.zig:70-72`, `Metrics.swift:39`), icon button 28, `Space.xxs` between items, swatch 12 with a 3 pt ring in a 24 wide button (`bar.zig:181-185`, `Metrics.swift:143-146`), three densities (`ui/render/image.zig:201-213`), divider with `Space.sm` each side. There is no "Add to chat" button: the shortcut is documented (`image.zig:6`), the toolbar's right end differs from Kore's by design.

### 4.4 JSON and CSV viewers

| Item | MeowTerm | Kore | Verdict |
| --- | --- | --- | --- |
| Grid row, cell padding, min and max column, edge hit, sort glyph and gap, font | `look.zig:119-131`, `ui/render/delimited.zig:64-76,131,295-296,387` | `Renderers.swift:14-26`, `DelimitedRenderer.swift:223-257,313,428-433` | equal |
| Header weight, sort arrow colour | `.semibold`, `p.accent` (`delimited.zig:291-296`) | `gridHeaderFont` semibold (`Renderers.swift:90`), `Theme.Grid.sort` accent | equal |
| JSON row, open depth, gutter, indent guides, chevron | `ui/render/jsontree.zig:79,125-129,209-230`, `look.zig:129-130` | `Renderers.swift:28-33`, `JSONRenderer.swift:228-246,326-349,375` | equal, including the brighter guide at the selected node's parent |
| Row fill, hover, selected | `jsontree.zig:209` `rowFill` as the explorer | `JSONRenderer.swift:332-338` `Theme.Row.*(.window)` | equal |

### 4.5 Mermaid and web renderers

| Item | MeowTerm | Kore | Verdict |
| --- | --- | --- | --- |
| Page CSS: transparent ground, body padding 24 (file) or 8 and none at the sides (block), error text 12, source 12 Menlo with line numbers, error dot and washed line | `ui/render/web.zig:154-180` | `MermaidRenderer.swift:322-345`, `Renderers.swift:113-126` | equal, copied value for value |
| Theme variables (node, line, cluster, edge, note) | `web.zig:137` | `MermaidRenderer.swift:295-312` | same keys |
| Web renderer ground | `ui/render/web.zig:259` transparent over `p.background` | `WebRenderer.swift:397` `Theme.background` | equal |

### 4.6 Markdown file view (new)

| # | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| N27 | `ui/render/markdown.zig:25` body 14; `:90-98` headings 26, 21, 17, 15, 14, 14; `:105,118,120` paragraph, list and heading `after` 10, bullets 4; code lines at 13 (`:100`, size - 1); `:600` and `notebook.zig:153` a fixed 28 pt margin on all four sides. | `Theme/Markdown.swift:32-36` headings 26, 20, 15, 13, 11, 11 at `ChatStyle.textScale`; `Typography.swift:10` body 13; `Theme/Markdown.swift:54-57` heading gap 16, paragraph gap 2, list gap 12; `Typography.swift:22` code 12; line spacing 3 (`Markdown.swift:104`); `Metrics.swift:210-216` side padding `clamp(24 + (W - 800) x 0.04, 24, 48) + 12`, so 36 to 60; `Renderers.swift:42-43` top 16, bottom 40. `ChatStyle.current` defaults to `.cli` (`Markdown.swift:99`), which has `textScale` 1, so Classic metrics. Document style reads 14 / 20.8 / 16.2 / 14 / 11.8. | In a Markdown tab the body text is a point larger, the heading ladder is different at every level, code is a point larger, paragraphs sit 10 pt apart where Kore has 2 plus line spacing, and the page margin is a fixed 28 where Kore's grows with the window. If Rohit runs Kore with Document chat style the body matches but nothing else does. | Take the sizes and gaps from `ChatStyle.classic` as above; margin from the window width as `ChatColumn.fitting`; top 16, bottom 40. Ask Rohit which chat style he uses in Kore before choosing Classic or Document. | Medium |
| N28 | `ui/render/markdown.zig:161-188` code lines are paragraphs in the text column and wrap; no Copy control. | `Shared/Kit/MarkdownView.swift:138-165` `SidewaysWhenWide`, no wrap, fade at the edge; Copy icon (`doc.on.doc`, mini) below the well at the right on hover, in a 22 pt row kept for it (`Work.swift:289`). | A long line wraps where Kore scrolls it. No Copy button. The gap under a block is 8 in MeowTerm, 8 plus 22 in Kore. | A horizontal scroll needs a per-well scroll view, which `NSTextView` cannot hold: draw the well as an attachment cell, or keep wrapping and say so (`shortcut:`). Add the hover Copy as a small icon drawn in `drawWells`. | Medium |
| N29 | `ui/render/markdown.zig:213-218` | see R3 | The well's top and bottom edges depend on `lineFragmentUsedRect` semantics. | Check by hand (list item 5 of fix L); if the top gap is 16, use `lineFragmentRect` and subtract the spacing instead. | Medium if wrong, else none |

### 4.7 Horizontal tab strip label font and close mark (new)

| # | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| N30 | Label: `ui/tabstrip.zig:377,386-391` body 13, italic for a preview tab, strike and danger when the file is gone, active text and others secondary. Close: `:393` `xmark` at `look.font.glyph_close` 9, `look.weight.bold`, secondary. | Label: `WorkspaceView.swift:1621-1626` `Chrome.body`, `bodyItalic` for a preview. Close: `Chrome.glyphClose` = 9 bold (`Typography.swift:47`), secondary (`:1696`). | Label font and close mark match. Three positions differ: (a) the close centre is `close_from_right` 15 from the tab's right edge (`:378`), a sidebar value; in the strip the tab is the whole `TabItem`, whose close box (18) ends at the edge, so the centre is 9 (`WorkspaceView.swift:1677-1701`); (b) text starts at 34 in letters mode, Kore 28 (`:1615,1637`: `Space.md` + mark + `Space.sm`); (c) in `.mark` mode the mark stays at x 12 where Kore centres it in the tab; (d) a dirty tab turns its dot into the × when the tab is hovered (`:393` tests `hovered`), Kore only when the pointer is on the × (`:1677-1701`). | The close mark is 6 pt too far left in every strip tab; narrow tabs (letters, mark) have shifted marks. The strip is off by default (`config.zig:59`). | `close_cx = r.x + r.w - z(close_box / 2)` in `drawTab` and `hitAt` (`:409`); mark x by label mode; track `hover_close` for the dot. | Low |

## 5. Verdict

| Question | Answer |
| --- | --- |
| Is any audit 6 finding still open? | No. 29 of 34 rows are closed, N18 and L26 are left by choice, L15, L24 and L25 are partial and not visible. |
| Did fix L regress anything? | No feature is broken by code reading. One geometry assumption in the code well is unverified (N29). Four trivial differences (R6 to R9). |
| Is there a gap Rohit would notice on screen at default zoom? | **Yes: four, all Medium, none High.** (1) History rows are inset wrongly in the panel and the modal (N25). (2) An image fits edge to edge under its toolbar (N26). (3) A Markdown file reads at 14 pt with a different heading ladder, paragraph gap and margin (N27). (4) Markdown code wraps and has no Copy (N28). N29 adds a possible fifth if the well's top gap is 16. |
| Is the horizontal tab strip a source of "broken-ish"? | Only in its close mark (6 pt left) and in narrow tabs (N30). The strip is off by default. |
| Are CSV, JSON, Mermaid, web and the panel and well modifiers fine? | Yes. Values match Kore's source (sections 4.2, 4.4, 4.5). |
| Does anything block use? | No. |

What the first minute shows after fix L: Welcome, tabs, agent bar, explorer, search, board and the history icons match Kore's values. The first thing that still reads as different is the History list (N25), because its rows are wider than the well above them and their content sits at the well's edge. The second is an image or a Markdown file.

## 6. Remaining work, look first

S is under about 150 lines of Zig, M is 150 to 600. `zig build` and `zig build test` stay with the owner.

| WP | Title | Size | Files | Findings |
| --- | --- | --- | --- | --- |
| 1 | History rows inset. Fill from the well's edge, content 10 pt inside it, age and hover icons 10 pt from the fill's right edge; update `titleX`, `checkboxHit`, `actionAt` and their tests. Modal header height from the close box. | S | `ui/historyui.zig:503-535`, `ui/history_layout.zig:36,138,150,169` | N25, N32 |
| 2 | Image canvas margins. Scroll view frame 24 / 24 / 24 / 68; fixed 44 pt zoom label. | S | `ui/render/image.zig:105-118`, `ui/render/bar.zig:78-85` | N26, N31 |
| 3 | Markdown typography and page margin. Classic sizes (13, 26 / 20 / 15 / 13 / 11 / 11, code 12), gaps (heading 16, paragraph 2, list 12, block 8), line spacing 3, margin from the window width, top 16, bottom 40. Ask Rohit first which chat style Kore runs. | M | `ui/render/markdown.zig:25,86-125,600`, `ui/render/notebook.zig:153`, `ui/render/common.zig:142-160` | N27 |
| 4 | Code block behaviour. Hover Copy under the well; either a sideways scroll (attachment cell) or a `shortcut:` note for wrapping. Check the well's top gap (N29). | M | `ui/render/markdown.zig:161-228` | N28, N29 |
| 5 | Strip details. Close centre 9 from the tab edge, mark x by label mode, dot to × only on the × hover. | S | `ui/tabstrip.zig:377-393,409` | N30 |
| 6 | Hand-check list for Rohit (below). | none | none | all |

### Hand-check list for Rohit (no launch by the auditor)

1. History panel: put a pointer on a row. The fill should start at the same x as the search well. The logo should sit 10 pt inside the fill. (N25)
2. Open an image taller than the pane. At "fit" there should be 24 pt of ground at the sides and top, and the toolbar should not cover the picture. (N26)
3. Open a Markdown file with headings, a paragraph and a list, then the same file in Kore. Compare body size and heading sizes, then the left margin at a 1400 pt wide window. (N27)
4. In that file open a code block with a long line. Hover under the block. (N28)
5. In the same file look at the gap above and below a code block: 8 pt of ground outside the well and 8 pt of padding inside, above and below. If the top gap looks twice the bottom one, N29 is real.
6. Only with the Settings switch on: the strip's close mark on a hovered tab, 9 pt from the edge. (N30)

## 7. Not checked

| Item | Why |
| --- | --- |
| Whether `lineFragmentUsedRectForGlyphAtIndex:` includes paragraph spacing | Needs a run (N29). |
| fix L's 407 test count | No builds or test runs by rule. |
| PDF text layer, QuickLook, SVG renderer, Mermaid library call, the Web renderer's sandbox | Not in this round's brief. |
| The Document chat style | Kore's default is CLI (Classic metrics). If Rohit uses Document, N27's target values change (`Markdown.swift:104-115`). |
| Whether the sidebar's `close_from_right` 15 is right for its rows | Audit 6 and earlier rounds compared the sidebar. N30 assumes it is, and that the strip's tab rect is the whole `TabItem`. |
