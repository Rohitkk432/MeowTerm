# MeowTerm vs Kore parity audit, round 8 (re-check after fix round M, last first-ten-minutes sweep)

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`. Kore paths are relative to `<kore>/Sources/KoreUI`. Inputs: `docs/PARITY-AUDIT-7.md`, `docs/fix-m-report.md`. Chat view is out of scope.

## 0. Method and limits

| Step | What | Result in |
| --- | --- | --- |
| 1 | Re-read the code behind N25 to N32 and R6 to R9 and the Kore source each cites. | section 1 |
| 2 | Looked for regressions in the files fix M touched (`history_layout.zig`, `historyui.zig`, `image.zig`, `bar.zig`, `markdown.zig`, `mdmetrics.zig`, `viewerframe.zig`, `strip_layout.zig`, `look.zig`). | section 2 |
| 3 | Sweep of the first ten minutes against Kore's constants (`Metrics.swift`, `Settings.swift`, `WelcomeView.swift`, `GhosttyRuntime.swift`, `MarkdownView.swift`, `Theme/Markdown.swift`). Audits 5 to 7 had already read most surfaces line by line, so this round re-read the constants and went to the places no audit compared. | section 3 |
| 4 | Verdict and work packages. | sections 4 and 5 |

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | A finding is a difference between what the code draws and what Kore's source draws. Nothing was seen. |
| No build, no test run | The fix M count (418 of 418) was not re-run. |
| TextKit behaviour | N29 (code well top and bottom from `lineFragmentUsedRect`) cannot be settled by reading. It stays on the hand-check list. |
| Not read again | Surfaces audits 5 to 7 found equal (CSV, JSON, Mermaid, web, panel and well modifiers, modal outer frame, Size.logoRow) were not re-read. |

## 1. Re-check of N25 to N32 and R6 to R9

| ID | State | MeowTerm | Kore |
| --- | --- | --- | --- |
| N25 history row inset | **closed** | `ui/history_layout.zig:65-78` `rowInset` = `space.lg` (10), `rowContentX` = 20, `rowFillRect` x 10 and width `listW - 20`. `ui/historyui.zig:288` draws that rect, `:510` content from `rowContentX`, `:525` age ends at `listW - 10 - 10`, `:540` hover icons from `listW - 10 - 4 - 3 x iconW`, `:427-429` the title's right reserve uses the same numbers. | `History/HistoryPanel.swift:113` `.padding(Space.lg)`, `:349` leading `Space.lg`, `:350` trailing 10 or 4 with actions. Same x for fill, logo, age and icons. |
| N32 modal header | **closed** | `ui/history_layout.zig:37-45` `modalHeaderH` = 10 + 26 = 36, `modalHeaderCy` = 23. `ui/historyui.zig:471,473` title and close mark on that line, `:298,376` the well starts at 36 + 8 = 44. | `History/HistoryModal.swift:50,85-98` padding 10, header as tall as the 26 pt close button, `Space.md` spacing. Title centre 23, well top 44. |
| N26 image margins | **closed** | `model/viewerframe.zig:8-11` canvas x 24, y 24, width `pane - 48`, height `pane - 24 - 68`. `ui/render/image.zig:122-125` sets the scroll view's frame from it, with a width and height flex mask. The host view is flipped (`:83`), so y 24 is the top margin. `fit` reads the scroll view's bounds, so "fit" leaves the margins. `look.zig:141-146` holds 24, 24, 68. | `Files/Renderers/ImageRenderer.swift:21-25` padding 24 sides and top, 68 bottom. Note `Metrics.swift:70` also holds `canvasTop` 44; `ImageRenderer` does not use it, so 24 is right for this view. |
| N31 zoom label | **closed** | `ui/render/image.zig:228` label item `.w = look.viewer.zoom_label_w` (44). | `ImageViewer.swift:319-324`, `Metrics.swift:147` 44 x 28. |
| N27 Markdown typography | **closed** | `look.zig:150-170` body 13, code 12, headings 26/20/15/13/11/11, line spacing 3, gaps 16/2/12/8/6. `model/mdmetrics.zig:12-60` size and collapsed gap (larger of the two margins), tested. `ui/render/markdown.zig:130` uses `gapAfter`. `:675-679` side inset `sidePad(880)` = 39 less the 5 pt fragment padding, top 16, bottom 40 by content inset. | `Theme/Markdown.swift:32-57`, `Typography.swift:10,22`, `Metrics.swift:210-216` and `Files/Renderers/MarkdownRenderer.swift:115-118` (`ChatColumn.window` is `fitting(880)`, a constant 39; top and bottom `Layout.Renderer.column*`). Fix M's reading of the margin is right and audit 7's "grows with the window" was wrong. |
| N28 code block | **partial, by choice** | `ui/render/markdown.zig:139-142` keeps a 22 pt Copy row under every code block; `:258-270` Copy button at the well's right edge, drawn only while the pointer is on the block or its row (`:285-292`). Long lines wrap (`shortcut:` comment on `appendWell`). | `Shared/Kit/MarkdownView.swift:138-165` sideways scroll with edge fade, Copy in a 22 pt row on hover. Copy matches. Sideways scroll differs: a long line wraps here and scrolls there. Check mark: Kore resets after 1.2 s, MeowTerm keeps it until the pointer leaves the block (Low). |
| N29 code well edges | **unverified** | `ui/render/markdown.zig:202-218` takes top and bottom from `lineFragmentUsedRect`. | Kore well hugs the text with `Inset.codeBlock` 8 on every side. If the used rect includes paragraph spacing the top gap is 16, not 8. By Apple's TextKit 1 documentation the spacing sits in the fragment rect, so the code is probably right. Hand-check item 5 of fix M settles it. |
| N30 strip close mark | **closed** | `ui/strip_layout.zig:24-50,410-415` close 9 from the edge, text at 34 or 28, mark at 19, 15 or centred. Strip is off by default. | `WorkspaceView.swift:1621-1626,1696`. |
| R6 hit area between rows | **open, trivial** | `ui/history_layout.zig:129` hit pitch is fill + 2 (`rowH`), so the 2 pt line under a row selects that row. | Kore's gap is not a hit area. Not visible. |
| R7 Select all disabled when empty | **open, trivial** | `ui/historyui.zig:567` `.on = i != 0 and count == 0`; the Select all chip is never disabled. | `History/HistoryModal.swift:140` `.disabled(matches.isEmpty)` on Select all. Visible only with an empty list. |
| R8 panel height | **open, trivial** | `ui/history_layout.zig:113` `rows x rowH`: 2 pt taller than Kore's `n x 32 + (n - 1) x 2`. | `History/HistoryPanel.swift:70-90`. |
| R9 board section buttons while the menu is open | **open, trivial** | `ui/boardui.zig:357` buttons draw only while `hover_sec == s.id`. | Kore keeps them while its menu is open. Known from fix L. |

Count: of 12 rows, 6 closed (N25, N26, N27, N30, N31, N32), 1 partial by choice (N28), 1 unverified (N29), 4 open and trivial (R6 to R9).

## 2. Regressions from fix M

| # | Where | Finding | Severity |
| --- | --- | --- | --- |
| 1 | `ui/render/image.zig:122-125` | The scroll view frame is set for a 100 x 100 host, and the mask flexes width and height only. The scroll view reaches 24/24/24/68 on the host's first resize (normal AppKit autoresizing). `fit` (`:439-446`) is not called inside `create`; it runs from the toolbar, the key (`:157,387,474`) and the pane's layout while `img_fit` is set (`ui/fileview.zig:1559`), so the first fit reads the real bounds. Not seen on screen; hand-check item 2 of fix M covers it. | none |
| 2 | `ui/render/markdown.zig:675-679` | Content inset on the scroll view lengthens the scroll range by 24 at the bottom. The text container inset already holds the 16 at the top. Matches Kore's 16 and 40. No regression. | none |
| 3 | `model/mdmetrics.zig:12-60`, `ui/render/markdown.zig:130` | Table rows get gap 1 between them. Consistent with how a table is drawn today (text rows); the table itself is finding M1 below. | none |

No fix M change breaks a feature by code reading.

## 3. First-ten-minutes sweep: differences visible at default zoom

Constants re-read and equal to Kore: Welcome (`look.zig:443-464` against `WelcomeView.swift:23-105`, `Metrics.swift:46-62`: 480 wide, content 380, padding 48, gap 28, mark 56, recent pitch 32, five rows), Settings window (`look.zig` `settings` 900 x 620, list 200, control 220, swatch 22, against `Shared/Theme/Settings.swift:7-18`), title row (40, min 28, lights 82 and 10), tab row 30, tab strip numbers (`strip_layout.zig`), history panel and modal (section 1), image viewer (section 1), Markdown metrics (section 1), dialog, agent bar, sidebar tokens (audits 5 to 7 compared them line by line; no change since).

| ID | Surface | MeowTerm | Kore | What a person sees | Fix | Size |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | Markdown file, a table | `model/mdrender.zig:313-337` turns a pipe table into one monospace text row per table row: cells padded with spaces and joined by `  │  `, header bold, no rules, no row or column lines, header left aligned, cells in the code font and no inline formatting. Drawn by the normal text path (`ui/render/markdown.zig:97-98`, `block_mono`). | `Shared/Kit/MarkdownView.swift:262-303` `MarkdownTableView`: a `Grid` with 1 pt rules (`Theme.tableRule`) around every cell, body font, bold centred header, `Inset.tableCell` 2 padding, background on each cell, sideways scroll when wider than the column. | Any README or note with a table looks like aligned text with bars, not a bordered grid. Header is not centred. A cell with `code` or **bold** shows the marks. This is the most common Markdown block after lists and code, and the one place where the file view still looks different from Kore at a glance. | Draw the table as a grid: either an `NSTextTable` (AppKit's own, gives cell borders, padding and centred header) or a custom attachment cell. Rule colour `tableRule`, cell fill background, body font. Wrap stays (no sideways scroll, `shortcut:` comment). | M |
| M2 | Markdown file, a block quote | `ui/render/markdown.zig:96,101,120-121` indents 16 per level and colours the text secondary. | `Shared/Kit/MarkdownView.swift:117-120`, `Theme/Markdown.swift:26,64,71`: `Inset.quote` (4, 8, 4, 8), fill `Theme.quoteFill` (= `surface`) with `Radius.chip` 7, leading indent 16. | A quote shows as dim indented text. Kore shows a filled rounded box. Fix M's report already lists this ("Quote block ... not in this audit"). | Draw the fill with the same well mechanism as code (`appendWell`, `codewell.zig`) using inset 4/8, radius 7, `surface`. Nested quotes nest the box. | S to M |
| M3 | Terminal pane, default look | `ghostty/runtime.zig:93-165` reads the user's Ghostty config. With no `font-family` setting MeowTerm leaves Ghostty's default font and its size 13, and Ghostty's default padding (2 pt). No `window-padding-*`, `cursor-color` or `selection-background` is written (grep finds none in `src/`). | `Terminal/GhosttyRuntime.swift:85-94`: Menlo, `12 x zoom`, `window-padding-x = 8`, `window-padding-y = 6`, cursor colour = accent, selection = `surfaceRaised`, foreground and background from Kore's palette. | The terminal text sits 6 pt and 4 pt closer to the edges, uses a different font and a point larger, and has the theme's own cursor and selection colours. | **Decided difference, not a defect.** `docs/DESIGN.md:128` and `KORE-PARITY.md:19,117` (X5) say MeowTerm reads the user's Ghostty config on purpose. Only if Rohit wants Kore's look as the default: write `window-padding-x = 8`, `window-padding-y = 6` and `font-family = Menlo` into `overrides.conf` when the user's config has no value for them. | S, needs a ruling |
| M4 | Markdown file, code Copy confirmation | `ui/render/markdown.zig:265-268` the check mark stays until the pointer leaves the block. | `MarkdownView.swift:158-162` the check mark resets after `Motion.copied` (1.2 s). | The check mark stays longer. | A one-shot timer that clears `hover.copied`. | XS |
| M5 | Markdown file, picture and diagram spacing | `ui/render/markdown.zig:136-137` `appendPicture` and `appendDiagram` keep their own spacing. | `MarkdownRenderer.swift:102` `LazyVStack(spacing: Markdown.blockGap)`: 8 between every block. | A picture or diagram sits a few points off Kore's rhythm. | Use `mdmetrics.gapAfter` for both. | XS |
| M6 | Markdown file, code block sideways scroll | wraps (N28, by choice) | scrolls with an edge fade | A long code line wraps. | Needs an attachment cell per well; keep the `shortcut:` comment. | L, skip |

Not a difference, checked because audit 3 and 5 raised them: Markdown links draw in the accent colour (`ui/render/markdown.zig:122`); About, Enter Full Screen and Zoom menu items exist (`app.zig:328,414,458`); fold chips, indent guides and the change peek exist (`ui/fileview.zig:3291-3353`, peek class `:237`).

## 4. Verdict

| Question | Answer |
| --- | --- |
| Are N25 to N32 closed? | N25, N26, N27, N30, N31, N32 closed. N28 closed except the sideways scroll (by choice). N29 cannot be known without running. |
| Regressions from fix M | None found by reading. |
| Is a noticeable gap left? | **Yes, one: M1 (Markdown tables).** M2 (quote box) is next. Everything else a person sees in the first ten minutes (Welcome, sidebar and tabs, title row, splits, bottom panel, agent bar, History, Settings, explorer, code and image views, dialogs, menus) matches Kore's values in code. M3 is a decided difference. |

If Rohit does not open Markdown files with tables or quotes in the first ten minutes, the answer is "no noticeable gap left" for what he will see first.

## 5. Work packages

| WP | What | Findings | Size |
| --- | --- | --- | --- |
| 1 | Markdown table as a bordered grid with centred bold header, body font, rule colour, cell fill. | M1 | M |
| 2 | Markdown quote box (fill, radius 7, inset 4/8), nested. | M2 | S to M |
| 3 | Small items: Copy check reset after 1.2 s, picture and diagram gaps, Select all disabled when empty, panel height, row hit gap, board buttons while the menu is open. | M4, M5, R6 to R9 | S |
| 4 | Only on Rohit's ruling: terminal padding 8 / 6, Menlo 12 as defaults. | M3 | S |

## Hand-check list for Rohit (no launch by the auditor)

| # | Check | Finding |
| --- | --- | --- |
| 1 | Open a Markdown file with a table and a `>` quote, then the same file in Kore. | M1, M2 |
| 2 | Open an image taller than the pane: 24 pt of ground at the sides and top, toolbar clear of the picture, zoom label steady. | N26, N31 |
| 3 | Look at the gap above and below a Markdown code block: 8 pt outside and 8 pt inside. A top gap twice the bottom means `wellOf` needs the fragment rect. | N29 |
| 4 | History panel and modal: row fill starts level with the search well, logo 10 pt inside it. | N25, N32 |
| 5 | Open a terminal tab next to Kore: font, size and padding differ by design. Say whether to change the default. | M3 |

## 6. Not checked

| Item | Why |
| --- | --- |
| Anything seen on screen | Read-only, no launch. |
| The 418 test count | No test run. |
| `PDFRenderer`, `QuickLookRenderer`, `SVGRenderer`, Mermaid script body, `WebRenderer` sandbox | Not read in audits 7 or 8. |
| Surfaces compared in audits 5 to 7 | Re-read by constant only, not line by line. |
