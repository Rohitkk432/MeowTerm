# Fix round K: PARITY-AUDIT-5 WP1 to WP8 (look polish)

2026-12-02. Code written first, then one `zig build` (clean) and one `zig build test`: **402 of 402 tests pass** (389 before; 13 new). MeowTerm and Kore were not launched, nothing was screenshotted, no input was sent, nothing was committed. No build logs were kept (output was filtered in the shell). Paths: MeowTerm under `<repo>/src`, Kore under `<kore>/Sources/KoreUI`.

## 1. Findings

| WP | ID | Before | After | Kore source |
| --- | --- | --- | --- | --- |
| 1 | L1 Welcome centring | mark, title, subtitle, button left aligned at x = 50 | all four centred on the 480 pt window (`recents.centredX`); recent list stays leading aligned | `Welcome/WelcomeView.swift:23-35` |
| 1 | L2 Welcome gaps and button | button 160 x 32, label pushed left; mark to title 28, title to subtitle 8 | button hugs symbol 13 + 6 + label + 12 each side, 28 high; mark to title 16 (padding 10 + stack 6), title to subtitle 6, subtitle to button 28 | `WelcomeView.swift:23-41`, `SubtleButtonStyle.swift:18-26`, `Metrics.swift:52-66` |
| 1 | L3 one primary button | dialog default: accent tint 14 percent + accent outline; Welcome and notice: own code | one `draw.button` (`ui/draw.zig`): default solid text colour with the background colour as label, others surface fill + hairline, danger = red words. Used by dialogs (`overlay.zig` `dialogDraw`), Welcome and the file notice and state buttons (`fileview.zig` `drawSubtle`). `look.dialog.tint_fill*` removed. Tint stays only for 20 pt row controls (none in this round). | `SubtleButtonStyle.swift:18-26` (full size), `:39-56` (small) |
| 2 | L4 (a) crumb file icon | none | file icon before the file name (`textfile.symbolFor`) | `FileEditorView.swift:~165` `FileIconView` |
| 2 | L4 (b) git colour | `textMid` for all | `explorer.tintOf` colour on each crumb; red for a deleted file | `FileEditorView.swift` `Crumb`, `Theme.Git.color` |
| 2 | L4 (c) hover fill | none | `surface` at row-hover alpha, chip radius, under the pointer or while the crumb's menu is open (`fv.crumb_hot`, `mouseMoved`) | `FileEditorView.swift` `Crumb` `.background(hovered \|\| open ...)` |
| 2 | L4 (d) crumb gap | 16 pt step, 8 pt chevron | box padding 4 + 4 + chevron 8 + 4 + 4 = 24 step (`look.editor.crumb_*`) | `FileEditorView.swift:113-190` |
| 2 | L4 (e) long path drops the file name | `if (x > limit) break` | `model/crumbs.zig` `place`: the file name keeps its width, folders give way from the left, a squeezed folder is cut at its head | same |
| 2 | L5 status digits | `.regular` | `.digits` in `statusPlace`, the draw, and the renderer facts | `FileEditorView.swift:359,371` `Chrome.captionDigits` |
| 2 | fold chevron | 8 | 9 (`look.editor.fold_chevron`) | `Files.swift:186` |
| 3 | L6 history filters | second row of pill chips, radius literal 6 | panel: no chip row. Search row holds icon buttons: harness filter (with name when set), important, archived (with count), this folder, expand. Fill only while on, as Kore `hoverFill(on)`. The scope toggle (not in Kore) is the `folder` icon. Modal keeps its chip row, radius `look.radius.chip`. | `History/HistoryPanel.swift:147-232` |
| 3 | L7 row title | 12 | 13 (`look.font.body`) | `HistoryPanel.swift:330-352` |
| 3 | L7 age | 11 tertiary | 12 secondary, measured width | same |
| 3 | L7 logo gap | 5 | 8 (`look.history.logo_gap`) | same |
| 3 | L7 row height | 28 panel, 32 modal | 32 both, from the body line + 2 x 8, follows zoom (`hl.rowH`) | same |
| 3 | L7 literal columns 44, 36, 104, 190, 60, 66 | fixed | `ageBoxW()` measured, `look.history.folder_col`, `rightCols` | n/a |
| 3 | L8 radii 6, 3, 3 and symbol 9 | literals | `look.radius.chip`, `look.radius.glyph` (new, 3), `look.history.check_glyph` | `Metrics.swift` |
| 4 | L9 control heights | bar 28, launch 24, chips 20 | 20 everywhere, both states (`look.agent_bar.control_h`, equal to Kore small button) | `Metrics.swift` `Size.smallButton` |
| 4 | L10 corner families | pill, 8, 7, 16 pill | chips and launch buttons `radius.control`; icon hover and the Queued tag `radius.chip` | `Metrics.swift:4-12` |
| 4 | L11 baselines | `cy = h / 2 + 0.5`; session text offset unscaled; context bar 4, 2, 0.12 unscaled; consts 8, 12, 10 | `cy = @floor(h / 2)`; session offset scaled; context bar through `look.agent_bar.ctx_*` and scaled; chip consts, launch extra, meters inset, queue sizes moved to `look.agent_bar` | n/a |
| 5 | L12 zoom, overlays | menu, tooltip, dialog, history, group popover fonts fixed | every `look.font.*` in `overlay.zig`, `grouppop.zig`, `historyui.zig` goes through `look.z`; menu row 28 and width 280 stay fixed; dialog title, body line, list line, check row scale; history row follows zoom | `Typography.swift:42-52`, `OptionsMenu.swift:428` |
| 5 | L13 menu glyph | text colour | `secondary` (danger, tinted and disabled rows keep their colour) | `OptionsMenu.swift:350` |
| 5 | L14 dialog tokens | 14, 18, 14, 3, 9, 220, 16 literals | `look.dialog.list_line, check_h, check_box, check_glyph, list_max_h, line_h`; radius `look.radius.glyph` | n/a |
| 5 | L23 tooltip tokens | 14, 8, 5, 320, +4 | `look.tooltip.*` | n/a (Kore uses the system tooltip) |
| 5 | L22 group popover chip widths, swatch pitch | 32, 64, 48, 56, `+ 8 + 2` | `look.group_popup.*_chip_w`, pitch from `look.space` | `TabGroupTheme.swift:25-37` |
| 6 | L15 settings notes | label width reserved for a 220 control in every row | `model.controlWidth(kind)`: toggle 38, action 110, folder 260, rest 220; Import row reserves 90, so its note gets about 130 pt more | `SettingsView.swift` (rows size to their text) |
| 6 | L16 shortcut rows | title box 18 at +6 and note box 16 at +22 overlapped by 2; key at +11 | `model.twoLine(40, 18, 16)` puts them at 3 and 21; key centred | `SettingsView.swift` |
| 6 | L17 Choose, Clear | 22 and 20 high | 24 and 24 (`L.button_h`); action button width from `L.action_w` | n/a |
| 7 | L19 group header literals | `z(14)`, `z(8)`, `z(6)`, unscaled `+ 2` | `look.space.xxl` (new, 14), `look.sidebar.group_dot`, `point` (new, 6), `tab_dirty` (new, 8), `z(space.xxs)` | `TabGroupTheme.swift:25-37`, `Files.swift:211` |
| 7 | L18 sidebar agent row offsets | `14`, `33.5`, `48.5` | `look.sidebar.agent_name_y 14`, `agent_line1_y 34`, `agent_line2_y 49` (whole points) | `WorkspaceView.swift:1158` |
| 7 | L20 bottom panel header | check against Kore | checked: Kore's header is 32 and the sash is an overlay (`TerminalPanel.swift:285`, `TerminalSash`), as in MeowTerm. No change. Literals 22, 80, 18 moved to `look.panel.rename_h, exited_w, rule_h`. | `TerminalPanel.swift:277-290` |
| 7 | L21 find bar | module consts 360, 12, 26, 20, 8, 6, 38 | `look.editor.find_*` | `Files.swift:200-204` |
| 7 | L24 bare 14 | `z(14)` in sidebar, tabstrip, picker, boardui, agentbar | `look.space.xxl` or `look.agent_bar.mark_x` | `Metrics.swift` `Space.xxl` |
| 7 | L27 Claude orange | second copy in `sidebar.zig:525` | `agentbar.claude_color` | `Palette.swift` |
| 8 | R1 `installed()` on every redraw | `cliExists` (about ten `access` calls and an nvm listing) on each call while the flag is false | a "no" stands for 5 s (`control.probeDue`, `probe_ttl_s`); `installedWorker` stamps the time | n/a |
| 8 | R2 login PATH buffer | second `readLoginPath` could overwrite the buffer a reader sees | `readLoginPath` returns if a PATH is stored; written once | n/a |
| 8 | Q3 `fv.doc` for a render-only big file | memory note: text held twice | **no change**: `editbuf.Doc.fromLoaded` stores a hash, length, mtime and flags, not the text (`model/editbuf.zig:471-483`). The note was wrong. | n/a |

## 2. Tests

402 of 402 pass (`zig build test`), 13 new:

| File | Test | Covers |
| --- | --- | --- |
| `model/recents.zig` | the Welcome header is centred and its gaps are Kore's | centring, 16 / 6 / 28 gaps, hugging button width |
| `model/crumbs.zig` | 4 tests: fits, long path keeps the file name, squeezed folder cut, file wider than the row | crumb truncation |
| `ui/history_layout.zig` | a row is 32 at 100 percent and follows the zoom; icon buttons end at the right edge | zoom scaling, column placement |
| `model/settings.zig` | a row's note stops at its own control; two stacked lines do not overlap | column widths, row lines |
| `agent/control.zig` | a missing CLI is probed once, then again after the ttl | cached `installed()` answer |
| `agent/bar_layout.zig` | one control height in both bar states | control height, whole-point centre |
| existing | `ui/history_layout.zig` panel height test updated for the removed filter row | |

## 3. What is left

| Item | State |
| --- | --- |
| Draw code is untested by design | Welcome, `draw.button`, crumb drawing, icon chips, overlay zoom were compiled only. No screenshot was taken, so every pixel result is unseen. |
| Overlay zoom | Menu row 28 and width 280, dialog width 380 and 520, popover width 250 stay fixed as in Kore. A dialog already open does not re-measure when the zoom changes. |
| History panel at 130 percent | The search row has 5 icon buttons (about 150 pt) beside the field in a 380 pt panel; the field narrows. The modal keeps its chip row (not in Kore, `HistoryModal.swift` was not compared). |
| WP7 | Not swept: about 140 of the 181 `z(<number>)` literals and the viewer-local module constants (`diff_*`, `cmp_*`, `peek_*`, `esearch`, `render/*`), as the audit says to keep these with a `shortcut:` comment. L26 (settings and themes y offsets) left, they scale as a whole window. |
| Settings note | A note longer than its reserved width is still tail-truncated. Only the reserve changed. |
| Crumb limits | More than 48 folders deep drops the head. The crumb menu highlight compares the menu's `current` path with the crumb's path. |
| Not done | L1 to L3 notice bar: notice buttons were already quiet (not solid); only `Done` is primary. |
| Not checked | Kore's `HistoryModal.swift`, `FileIconView` size, `Chrome.glyphCrumb` size (8 assumed from the audit). |

## 4. WP9: hand-check list for Rohit

Quit the running MeowTerm (Cmd+Q) and open `<repo>/zig-out/MeowTerm.app` after `zig build` there.

1. Welcome (File > New Window, Opt+Cmd+1): mark, "MeowTerm", subtitle and Open Folder button are centred; the button hugs its label; the recent list is still left aligned. Up, Down and Return still work.
2. Buttons: open any confirm dialog (close a dirty file). The default button is solid like Open Folder. Cancel is quiet with a hairline. A danger button has red words.
3. Path row, in a repo file with a modified name: the file name has an icon and the git colour; hover a crumb for the fill; click opens the menu and the crumb stays filled. Narrow the pane: the file name stays, folders shorten from the left.
4. Status row: move the caret; "Ln, Col" does not make the items to its left shift. Fold chevrons in the gutter.
5. History panel (clock button): one search row with five icons (filter, star, archive, folder, expand). Star and folder show a fill while on. Rows are 32 high, titles 13 pt, ages 12 pt. The expand icon opens the modal. Then Cmd+= twice and open it again: text and rows are larger.
6. History modal: chips row present, rows 32, age and folder columns do not cut text.
7. Agent bar: with no agent running, the Start buttons are 20 pt high and 4 pt from the bar edges; start an agent: chips are the same height and have the same corner as the launch buttons; the bar does not change height. Mouse over the bar with Kiro missing: no stutter.
8. Zoom 130 percent (Cmd+= three times): a context menu, a tooltip, a dialog and the group popover text grow with the sidebar. Menu rows stay 28.
9. Settings > Agents: the Import from Kore note shows more of its text. Settings > Shortcuts: two-line rows not cramped. Settings > Tabs or Terminal: Choose and Clear buttons are 24 high.
10. Open hand checks from before: N4 (notification banner), X1 (IME), and the checklists of fix G to fix J.

Leftovers for Rohit to delete: none created. `.zig-cache` is about 5.0 GB; the disk was low before this round.
