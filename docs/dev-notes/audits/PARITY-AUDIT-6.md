# MeowTerm vs Kore parity audit, round 6 (look re-check after fix round K)

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Inputs: `docs/PARITY-AUDIT-5.md`, `docs/fix-k-report.md`. Chat view is out of scope.

## 0. Method and limits

| Step | What | Result in |
| --- | --- | --- |
| 1 | Re-read the code behind every L1 to L27 and R1 to R2 claim of fix K, against the audit 5 finding and the Kore source. | section 2 |
| 2 | Read for the first time, line by line against Kore: `History/HistoryModal.swift` and the row and search code of `History/HistoryPanel.swift`; `Files/ExplorerView.swift` (`TreeRow`); `Files/SearchView.swift` (`SearchFileRow`, `SearchHitRow`); `Board/BoardTiles.swift` and `Shared/Theme/Board.swift`; `WorkspaceView.swift` (`TabBar`, `TabItem`); `Renderers/HexRenderer.swift`, `PDFRenderer.swift`, `NotebookRenderer.swift`, `Shared/Theme/Media.swift`. | section 3 |
| 3 | Verdict and work packages, look first. | sections 4 and 5 |

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | A look finding is a code finding: the code draws something other than Kore's source or other than the surface next to it. Nothing was seen. |
| No build, no test run | The fix K count (402 of 402) was not re-run. |
| Read in part | `MediaRenderer.swift` and `media.zig` (numbers only), `Chrome`-level SwiftUI spacing inside `.panel(.well)` (not read: `panel` modifier source), the modal's outer frame (`HistoryModal` scrim, window inset) against `historyui.zig`'s popover frame. |

## 1. Summary

| Source | Audit 5 | Round 6 |
| --- | --- | --- |
| L1 to L27 and R1 to R2 | 27 look findings and 2 defects | **23 closed, 5 partial, 1 left by choice, 0 open; 4 small weak points from fix K, none breaks a feature** (section 2) |
| New look findings on surfaces audit 5 did not compare | not audited | **23** (section 3): 1 High, 5 Medium, 17 Low |
| Parity rows (spec) | 231 of 234 | unchanged by this round, not re-audited |

**Is there a gap Rohit would notice on screen?** Yes, a smaller one than after audit 5. The first-launch items (Welcome, buttons, path row, history rows, agent bar, zoom) are closed in code. What remains is on surfaces he opens after that:

| # | What he sees | Where | Finding |
| --- | --- | --- | --- |
| 1 | Explorer: every file and folder name that is not selected or git-tinted is drawn in the secondary (dim) colour. Kore draws names in the text colour; only the icon is dim. Project search, one tab over, draws the name in the text colour, so the two lists disagree. | `ui/explorer.zig:637` | N1 |
| 2 | History modal still has the audit 5 layout the panel lost: a 340 pt search box with no icons, then a row of bordered pills in 11 pt. Kore's modal is a full-width search well with the harness, star and Archived controls inside it, in 12 pt, no borders. The select bar buttons are bordered 11 pt pills; Kore's are borderless 12 pt chips. | `ui/historyui.zig:359-419,556-571` | N6, N7 |
| 3 | Board: section name is medium secondary 12; Kore is semibold text colour with a task count. Section and tile buttons are always visible; Kore shows them on hover. Tile title is 12 regular; Kore is 13 medium. | `ui/boardui.zig:300-345` | N14, N15 |
| 4 | Markdown and notebook code blocks are a square colour run behind the text with no padding; Kore draws a rounded well with 8 pt inset. | `ui/render/markdown.zig:104-112`, `ui/render/notebook.zig:49-55` | N19 |

The work packages in section 5 start with these.

## 2. Re-check of L1 to L27 and R1 to R2

Verdict key: **closed** = the code now draws Kore's value or the audit's fix; **partial** = changed, something the finding named remains; **left** = fix K chose not to change it.

| ID | Audit 5 | Verdict | Evidence now | Left |
| --- | --- | --- | --- | --- |
| L1 Welcome centring | left aligned | **closed** | `ui/welcome.zig:76-80,86-88` `drawCentred` and `appIcon` at `recents.centredX(W.w, ...)`; `model/recents.zig:136` | none |
| L2 Welcome gaps, button | 160 x 32, gaps 28 / 8 | **closed** | `model/recents.zig:113-123` `welcomeLayout` (mark 48, title +56+16, subtitle +36+6, button +20+28); `welcomeButtonW` `:140`; `look.zig:391-399`; Kore `WelcomeView.swift:23-41` | none |
| L3 one primary button | tint and solid | **closed** | `ui/draw.zig:231-245` `button` (solid text colour for primary, surface and hairline for normal, red words for danger), used at `ui/overlay.zig:1019-1024` and `ui/fileview.zig:1623`; `look.dialog.tint_fill` is gone (grep finds no match) | Welcome draws its own copy of the primary look (`ui/welcome.zig:91-98`), same values (radius control, text fill, 0.85 on hover). One more place to change if the look moves. Low. |
| L4 path row | no icon, colour, hover; file name dropped | **closed** | `ui/fileview.zig:1751-1773` (icon `:1764`, git tint `:1761`, hover and open fill `:1758`), `model/crumbs.zig:11-34` keeps the file name and cuts folders from the left; tokens `look.zig:518-523` | the last crumb is measured in `.medium` (`:3989`) and drawn through `textCut` with no face argument (`:1770`), so the drawn width can differ from the box by a point or two. Low. |
| L5 status digits | regular | **closed** | `.digits` at `ui/fileview.zig:1840,1862,3833` | none |
| L6 history filters | second chip row (panel) | **closed for the panel** | `ui/historyui.zig:317-355` icon buttons in the search row, fill only while on (`:428`) | the modal still has the chip row, and it is not Kore's: N6 |
| L7 history rows | 12, 11 tertiary, 28 | **closed** | `ui/historyui.zig:502` body 13; `:507,:523` age label 12 secondary; `history_layout.zig:26-29` row = 13 x 1.25 rounded + 16 = 32; logo gap `look.history.logo_gap` 8 (`look.zig:361`) | Kore's row has 2 pt between rows (`LazyVStack(spacing: Space.xxs)`, `HistoryModal.swift:158`); MeowTerm rows touch. N9 |
| L8 modal radii and literals | 6, 3, 3, 9 | **closed** | `look.radius.chip`, `look.radius.glyph`, `look.history.check_glyph` (`ui/historyui.zig:421,487-490`) | none |
| L9 agent bar heights | 24 and 20 | **closed** | `look.zig:298` `control_h` 20 in both states; `agent/bar_layout.zig:8` | none |
| L10 agent bar corners | pill, 8, 7, 16 | **closed** | `ui/agentbar.zig:206,309,322` radius control; `:216,261` chip | none |
| L11 agent bar baselines | half point | **closed** | `ui/agentbar.zig:225` `@floor(b.h / 2)`; ctx numbers in `look.agent_bar` (`look.zig:313-318`) | none |
| L12 zoom, overlays | fonts fixed | **partial** | no `look.font.*` is left unscaled in `ui/overlay.zig`, `overlay_layout.zig`, `grouppop.zig` or `historyui.zig` (grep) | `ui/history_layout.zig:9-19` `pad`, `search_h` 28, `filter_h` 24, `modal_header_h` 40, `select_bar_h` 32, `icon_w` 22, `checkbox` 14 and `icon_btn_h` 22 are not scaled, while the row (`rowH`, `:26`) and the text are. At 130 percent a 15.6 pt search line sits in a 28 pt well beside 22 pt icon buttons, and the panel's height grows by the rows only. Low. |
| L13 menu glyph colour | text colour | **closed** | `ui/overlay.zig:642` | none |
| L14 dialog tokens | literals | **closed** | `look.zig:329-345` `look.dialog` | none |
| L15 settings notes | 220 reserved | **partial** | `model/settings.zig:97-105` `controlWidth`, used at `ui/settings.zig:203`; Import reserves 110 | a note longer than its room still ends in an ellipsis (`ui/settings.zig:165`); fix K says so. Unseen. |
| L16 settings two lines | overlap by 2 | **closed** | `model/settings.zig:107`, `ui/settings.zig:466` | none |
| L17 Choose, Clear | 22 and 20 | **closed** | `ui/settings.zig:271,288,294` all `L.button_h` | Choose width 68 and `- 68` are literals (`:288,:294`). Low. |
| L18 agent row offsets | `.5` | **closed** | `ui/sidebar.zig:519-521` `S.agent_name_y 14`, `agent_line1_y 34`, `agent_line2_y 49` | none |
| L19 group header literals | bare numbers | **closed** | `look.sidebar.point`, `tab_dirty`, `look.space.xxl` (`look.zig:174-176,41`) | none |
| L20 panel header | unchecked | **closed** | fix K compared `TerminalPanel.swift:285` (sash is an overlay); tokens `look.panel.rename_h`, `exited_w`, `rule_h` (`look.zig:426-428`) | none |
| L21 find bar | module consts | **closed** | `look.editor.find_*` (`look.zig:542-545`), aliases at `ui/fileview.zig:2014-2015` | none |
| L22 group popover tokens | literals | **closed** | `look.group_popup.*` | none |
| L23 tooltip tokens | literals | **closed** | `look.tooltip` (`look.zig:371-379`), read at `ui/overlay.zig:422`, `overlay_layout.zig:25-27` | none |
| L24 `z(<number>)` literals | 181 | **partial** | fix K moved the repeated `14`, `6`, `8` | A grep for `z(<number>)` finds 201 matches, but it also matches `look.z(<number>)`, so it is not the same count as audit 5. Not re-counted like for like. Fix K says about 140 stay by choice. |
| L25 module `const x: f64 = <number>` | 65 | **partial** | now 50 under `ui/` and `agent/` (grep): `ui/fileview.zig` 14, `history_layout.zig` 11, `overlay_layout.zig` 8, `render/pdf.zig` 4, `esearch.zig` 4 | the rest have no Kore twin or are viewer-local, as audit 5 allowed |
| L26 unscaled y offsets in settings and themes | about 60 | **left** | not touched | harmless at any zoom (the window scales as a whole) |
| L27 colour literals | Claude orange twice | **partial** | `ui/sidebar.zig:359` uses `agentbar.claude_color` | the white spinner colour for a non-Claude agent is still `Color.rgb(255, 255, 255)` (`ui/sidebar.zig:359`), not a palette colour. On a light theme a white spinner on a light row is invisible. Low. |
| R1 `installed()` re-probe | each redraw | **closed** | `agent/control.zig` `probeDue`, `probe_ttl_s` 5; test in `control.zig` (fix K report) | none |
| R2 login PATH buffer | second writer | **closed** | `readLoginPath` returns when a PATH is stored (fix K report) | none |

Count: 23 closed (L1 to L11, L13, L14, L16 to L23, R1, R2), 5 partial (L12, L15, L24, L25, L27), 1 left (L26). No finding is open.

### 2.1 Regressions and weak points from fix K

| # | file:line | Problem | Failure scenario | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| K1 | `ui/historyui.zig:317-355` (`panelChips`) | The `scope` button ("This folder") is on whenever the scope is not "All folders" (`:340`), and the scope starts as this folder. The panel therefore opens with one icon already filled, a state Kore's search row never has at rest (Kore's row has no scope control). | Open the history panel at launch: the folder icon has the hover fill with text colour, the others are dim. It reads as a stuck button. | Draw the scope icon dim and fill it only when the scope is "All folders" (the non-default), or move it out of the icon row. | Low |
| K2 | `ui/welcome.zig:91-98` vs `ui/draw.zig:231-245` | Welcome keeps its own copy of the primary button (fix K said all three use `draw.button`). Same values today. | Change `draw.button` and Welcome does not follow. | Call `draw.button` with a `.primary` kind and the symbol drawn over it. | Low |
| K3 | `ui/history_layout.zig:9-19` | Unscaled fixed metrics beside a scaled row (L12 above). | At 130 percent the modal's header, search, chips and select bar stay at 100 percent geometry with 130 percent text. | Wrap in `look.z` in `history_layout.zig` and `historyui.zig`. | Low |
| K4 | `ui/sidebar.zig:359` | White spinner (L27). | Light theme, non-Claude agent working: spinner not visible. | `p.text`. | Low |

No fix K change breaks a feature by code reading. The new `model/crumbs.zig` loop writes `out[i]` for every `i` before reading it and handles an empty `box`; the tests cover the long path, squeezed folder and wide file cases.

## 3. Look review of surfaces audit 5 did not compare

Severity: **High** = seen on first use of the surface, differs from Kore or from the next surface. **Medium** = seen in normal use. **Low** = small or internal. No finding was seen on screen.

### 3.1 Explorer tree rows and project search rows

Compared: `ui/explorer.zig:596-700` and `ui/esearch.zig:770-860` against `Files/ExplorerView.swift:321-520` (`TreeRow`) and `Files/SearchView.swift:187-300` (`SearchFileRow`, `SearchHitRow`). Equal: row 22, indent 12, leading 8, chevron box 16, icon 14, icon gap 6, trailing 10, row inset 4 (`look.zig:482-499`), row fill (drop 10 percent accent, selected focused accent 16 percent, selected `surface` or `surface_hover` on a floating panel, hover 60 percent: `ui/explorer.zig:569-575`, `Rows.swift:15-22`), git tint on icon and name, the touch counts and the dot, the folder chain with " / " and the underline, the type-to-find head in accent, search hit lead-in, match fill and the "…" lead.

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| N1 | Explorer name colour | `ui/explorer.zig:637` `name_color = tint orelse if (selected) p.text else p.secondary`; used for the name (`:664`) and every chain segment (`:659`) | `ExplorerView.swift:431` `text.foregroundColor = tint ?? Theme.text` (`segment`, for every row, selected or not); only the icon is `secondary` when not selected (`:366`) | Every file and folder name that is not selected or git-tinted is dim. In a clean repo that is every row. Project search draws the same file name in the text colour (`ui/esearch.zig:858`, Kore `SearchView.swift:230`), so the same file looks different in the two tabs of one panel. | `name_color = tint orelse p.text`. Keep the icon as is. Check the underline at `:661`, which uses `name_color`. | High |
| N2 | Explorer chevron colour | `ui/explorer.zig:617` `p.tertiary`, size `z(9)` | `ExplorerView.swift:400` and `SearchView.swift:208` `Chrome.glyphTreeChevron` (9 semibold) in `Theme.secondary`; MeowTerm's search uses secondary (`ui/esearch.zig:815`) | Explorer and search disagree on the chevron colour; Kore has secondary in both. | `p.secondary` in `explorer.zig:617`. | Low |
| N3 | Indent guides | `ui/explorer.zig:610-615`: one alpha (`look.alpha.border`) for every guide | `ExplorerView.swift:515-520`: `Theme.Tree.guide` (border) for each ancestor, `guideActive` (text at 16 percent, `Work.swift:19`) for the selected row's parent folder | The brighter guide that shows which folder the selection is in is missing. | Pass the active depth (`row.depth` of the selected row's parent) and draw that depth at `p.text` 0.16. | Low |
| N4 | Git letter | `ui/explorer.zig:633-635` caption 11, `.medium`, box width 10, step 18 | `ExplorerView.swift:481-485` `Chrome.captionStrong` (11 semibold), `Size.Tree.letterBox` 14 | One weight lighter and a 4 pt wider step. | `.semibold`; step `z(14)` plus the gap that the 18 includes. | Low |
| N5 | Search match count | `ui/esearch.zig:841-843` caption 11, `.regular` | `SearchView.swift:238` `Chrome.captionDigits` | The count's width changes as results stream in, and the name before it shifts. | `.digits`. | Low |
| N5a | Search toggle weight | `ui/esearch.zig:716-718` `.bold` caption | `SearchView.swift:376` `captionStrong` (semibold) | One step too heavy for "Aa", "ab", ".*". Radius `z(3)` is a bare number for `look.radius.glyph`. | `.semibold`, `look.radius.glyph`. | Low |

### 3.2 History modal (`HistoryModal.swift`, first read in full)

Compared: `ui/historyui.zig:359-419,445-610` and `ui/history_layout.zig` against `History/HistoryModal.swift:57-203`. Equal: title "History" 13 medium (`:451`, Kore `:88`), row title 13 and age 12 secondary (`:502,:507`, Kore `:196-203`), archived title secondary (`:497` `title_color`), hover and selected fills (`:482`, Kore `:208`), counts text "N of M selected", ", K running (skipped by Archive and Delete)" (`:568`, Kore `:149-152`).

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| N6 | Modal search and filters | search box `@min(340, w - 2 x pad - 34)` filled `p.background`, 28 high, magnifier only (`ui/historyui.zig:456-459`); under it a row of seven bordered pills (agent, Starred, Archived n, Deleted, scope, date, sort) at 24 high, 11 pt, `surface_hover` fill and hairline (`:364-419,419-425`) | `HistoryModal.swift:111-147`: one well the full width of the modal holding the magnifier, the field (13), the harness menu icon (`line.3.horizontal.decrease`, name when set), a star toggle and an "Archived" chip with the box symbol, all 12 pt, fill only while on; `Inset.search` | The panel was changed in fix K to Kore's icon-in-the-well layout. The modal beside it still has audit 5's pill row. Two different controls for the same filters, in the same feature. The pills are 11 pt on a modal whose rows are 13 and 12. Date, sort, scope and Deleted are not Kore (extensions). | Draw the modal's search as the same well and icon buttons as the panel (`drawIconChip`), with "Archived" as a labelled chip. Put date, sort and scope in a second small row or behind the harness menu so the Kore part is visible. | Medium |
| N7 | Modal select bar | `selectButtons` (`ui/historyui.zig:535-557`): "Select all", "Star", "Unstar", "Rename…", "Archive" or "Restore", "Delete"; each a bordered pill with `surface_hover` at 60 percent, caption 11, 24 high (`:561-564`) | `HistoryModal.swift:148-176,285-299` `chip`: icon and title, 12 (`Chrome.label`), padding 6 by 4, **no fill and no border** until hovered or on, `Theme.danger` text for Delete, a symbol on each (`checkmark.square` or `square`, `archivebox`, `tray.and.arrow.up`, `trash`) | Heavier than Kore, smaller text, no symbols. Disabled chips are drawn in `tertiary` inside a filled pill, so a disabled pill still looks like a button. | Borderless 12 pt chips with the Kore symbols; fill on hover only. Keep Star, Unstar and Rename as extra chips. | Medium |
| N8 | Modal checkbox | `ui/historyui.zig:485-492`: a drawn 14 box, hairline outline at 0.4, accent fill and a 9 pt checkmark when selected | `HistoryModal.swift:185-188` an SF Symbol `checkmark.square.fill` or `square`, `Chrome.body` (13), `Theme.text` when on, `Theme.tertiary` when off | The selected box is accent blue in MeowTerm and text-coloured in Kore; Kore's palette has no accent fill on selection rows. | `draw.symbolAt("checkmark.square.fill" / "square", ... )` at 13 in text or tertiary. Then `look.history.check_glyph`, `look.radius.glyph` and `hl.checkbox` can go. | Low |
| N9 | Modal rows | contiguous rows of 32 (`history_layout.zig:26-29`); star after the folder column in accent caption (`:512`); checkbox to logo gap `look.space.lg` 10 (`:493`) | `LazyVStack(spacing: Space.xxs)` (`:158`): 2 pt between rows; star `label` secondary (`:200`); checkbox, logo and title `Space.md` 8 apart (`:181`) | The hover fills of two rows touch; Kore leaves a 2 pt line of ground. The accent star is the only accent in a row that is otherwise grey. The logo and title sit 2 pt further from the box. | Row pitch `rowH + z(xxs)`, fill height `rowH`; star `p.secondary` at `look.font.label`; gap `look.space.md`. | Low |
| N10 | Modal close | `ui/historyui.zig:452` `xmark` at `glyph_close + 1` = 10, bold | `HistoryModal.swift:90-96` `Chrome.label` (12), regular, in a `Size.iconButtonSmall` box | Heavier and smaller than Kore's. `look.font.glyph_close` is Kore's value for tab close marks, not this one. | 12 regular, centred in a 24 box. | Low |
| N11 | Modal search placeholder | `ui/historyui.zig:176` always "Search chats…" | `HistoryModal.swift:102` and `HistoryPanel.swift:152` "Search archived…" while Archived is on | A string that differs. | Set the field's placeholder when the view changes. | Low |
| N12 | Panel search well height | `hl.search_h` 28 (`history_layout.zig:12`) holding 22 pt icon buttons | `HistoryPanel.swift:147-201`: `Inset.search` 8 above and below around an HStack at least as tall as the 12 pt icon button (12 line about 15 plus 4 + 4 = 23), so about 39 | The well is 11 pt shorter than Kore's and the icon buttons have 3 pt of air above and below instead of 8. Not seen; the `.panel(.well)` modifier's own padding was not read. | Compute the well from `Inset.search` and the button height. | Low |

### 3.3 Board tiles and section headers

Compared: `ui/boardui.zig:290-440` against `Board/BoardTiles.swift` (`TileChip`, `TileCard`, `SectionView.header`) and `Shared/Theme/Board.swift`. Kore's tile shows a chat; MeowTerm's tile is a terminal or a file, so the content differs by design. Equal: `Size.Board` header 28, tile header 30, gap 8, chip 30, chip below 64, card 96, full 420 by 300, tile min 140, slot button 22, slot dash 4 and 3, snap pull 8, key step 32, drop edge 0.25, drop band 12, tab edge 12, grip 6 by 28 (`look.zig:442-479`); slot outline alpha 0.22 and 0.38 (`ui/boardui.zig:321`, `Board.swift:79-80`); focus ring alpha 0.45; drop ghost 0.14 fill and 0.6 line. `ui/boardui.zig:8-10` documents the one deliberate difference: cards with 1 pt dividers instead of 8 pt gaps.

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| N14 | Section header | name `.medium` 12, `p.secondary` (text on hover); no count; menu and + always drawn (`ui/boardui.zig:300-312`) | `BoardTiles.swift:566-616`: name `Chrome.label.weight(.semibold)` in `Theme.text`; after it the count line (`captionMedium` secondary, digits); + and ⋯ at opacity 0 until the section is hovered; leading `Space.xl`, trailing `Space.lg` | The header reads dim and has two buttons on it at all times; Kore's reads strong and quiet. | Name `.semibold` text. Draw the two buttons only while the pointer is in the section header or the menu is open. A count ("3" or "3 · 1 waiting") from the section's panes. | Medium |
| N15 | Tile header | title `look.font.label` 12 `.regular`, text when active, secondary otherwise; mark symbol 12 (`ui/boardui.zig:331-340`) | `BoardTiles.swift:147-165,190-200` `TextStyle.bodyMedium` (13 medium) in `Theme.text`, always; mark `ProviderLogo` at `Size.logoTab` 14; ⋯ shown only while hovered or focused (`:204-206`); leading `Space.lg` | Title is a size and a weight smaller and dimmer in inactive tiles; Kore keeps all titles at full strength and uses the ring for focus. Mark starts 2 pt later than Kore (`space.xl` 12 against `lg` 10). | `look.font.body`, `.medium`, `p.text`; symbol 14; leading `look.space.lg`; menu button on hover or focus. | Medium |
| N16 | Section swatch | `fillDot` (circle) 8 (`ui/boardui.zig:304`) | `BoardTiles.swift:567-570` `RoundedRectangle(cornerRadius: Radius.glyph)` 8 by 8 | Circle against a 3 pt rounded square. | `fillRound` with `look.radius.glyph`. | Low |
| N17 | Active tile ring | `strokeRound(..., radius.chip)` over a square tile (`ui/boardui.zig:347`) | `BoardTiles.swift:69-73` ring radius `Radius.control` for chips and `Radius.panel` otherwise, on a rounded tile (`:171,270`) | The documented shortcut (square tiles) is fine, but the ring has rounded corners over square terminal content, so the terminal's corners poke past the ring. | Draw the ring with radius 0, or round the tile (clip the terminal view layer). | Low |
| N18 | Tile header fill | `fillRect(head, p.surface)` for the header only (`ui/boardui.zig:326-329`) | `Theme.Board.tile = surface` behind the whole tile, rounded | The tile body is the terminal's own ground, so a header in `surface` over a body in the terminal background is a different look from Kore's single rounded card. Same shortcut as N17. | Part of the same shortcut. Leave unless N17 is taken. | Low |

### 3.4 Horizontal tab strip (`Kore TabBar` and `TabItem`)

Compared: `ui/tabstrip.zig`, `ui/strip_layout.zig`, `look.strip` (`look.zig:552-569`) against `WorkspaceView.swift:34-110,1419-1600` and `Metrics.swift:96-113`. Tab min 48, max 220, named 90, letters 72, name max 160, overflow 36, fade 20 equal. Hover fill `surface` at 0.5 equals `Theme.tabHover` (`Palette.swift:33`). The strip is off by default (`vertical_tabs = true`, `config.zig:59`), so it is seen only after the Settings switch.

| # | file:line | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| N20 | `ui/tabstrip.zig:206` (`drawTab`, `radius = z(look.radius.chip)`) | chip radius 7 for the active, hover and drop-target fills | `WorkspaceView.swift:1480-1500` `Radius.control` 8 for all three | 1 pt different corner on the one control that is the tab. The group chip (`:301-315`) is chip in both. | `look.radius.control`. | Low |
| N21 | `ui/tabstrip.zig:95-102,207,313-324` | `z(9)`, `z(22)`, `z(18)`, `z(8)`, `z(7)` literals, the tab mark at `z(12) + z(7)` | `Size.logoTab` and the sidebar row's own tokens | The strip repeats the sidebar's arithmetic as numbers. | `look.sidebar.mark_x`, `mark_box`, `look.strip.dot_chip`. | Low |

### 3.5 PDF, hex, notebook and media viewers

Compared: `ui/render/pdf.zig`, `hex.zig`, `notebook.zig`, `media.zig`, `bar.zig`, `markdown.zig` against `Renderers/PDFRenderer.swift`, `HexRenderer.swift`, `NotebookRenderer.swift`, `MediaRenderer.swift` and `Shared/Theme/Media.swift`. Equal: PDF thumbnail 84 by 108, strip 120, thumbnail gap 12, page gap 12 (`pdf.zig:24-27,533`, `Media.swift:33-38`); hex: bytes per row 16, group 8, offset digits 8, leading 16 (`hex.zig:72`), header row sticky with a rule, offset, header and zero bytes in tertiary, bytes text, ASCII secondary, hover 10 percent, selection fill, join widths 4 and 3 (`hex.zig:154-213`, `HexRenderer.swift:355-432`); media: audio glyph 28, controls 420 by 40, gap 12, toolbar 16 above the bottom (`media.zig:56-68`, `bar.zig:147`); notebook gutter and cell gap come from `Size.notebookGutter`.

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| N19 | Code blocks in Markdown and notebook cells | a text-run background `p.surface` with no padding and no corner (`ui/render/markdown.zig:104-112`; `notebook.zig:49-55,133`) | `NotebookRenderer.swift:204-217` `CodeWell`: `Theme.codeBlock` (= surface) in `RoundedRectangle(Radius.chip)` with `Inset.codeBlock` 8 on each side, horizontal scroll; `Markdown.swift:69` the same inset for Markdown code blocks | The code's fill is a ragged rectangle that starts at the first glyph and ends at the last, with the text touching its edge. It does not match any other surface in the app. | Draw each code block as one rounded rect (`look.radius.chip`) with 8 pt inset; `NSTextView` paragraph background cannot do this, so draw it in the view's `drawBackground` from the block's glyph range. | Medium |
| - | Notebook output and error (compared, equal) | error name `p.danger`, message and traceback secondary (`notebook.zig:81-90`) | `NotebookRenderer.swift:265-269` the same colours (`notebookError = danger`) | equal | none | - |
| N23 | Hex | literal `c.z(16)` for the leading (`hex.zig:72,233,376`) | `Size.Hex.leading` | value equal, no token | `look.hex.leading`. | Low |
| N24 | PDF, media | `pdf.zig:227-228` page field box `z(8)` / `z(2)` inset, `z(16)` height; `media.zig:56-82` `z(420)`, `z(40)`, `z(12)`, `z(28)` | `Size.PDF.pageField` 36, `Size.Media.*` | values equal; kept local with no `shortcut:` comment | name them or comment them. | Low |

Not checked inside these viewers: the image viewer toolbar (`ImageViewer.swift`, `ui/render/image.zig`) and the JSON and CSV viewers, which the brief did not list; Mermaid and Web renderers.

## 4. Verdict

| Question | Answer |
| --- | --- |
| Is any L or R finding still open? | No. 23 are closed, 5 partial (L12, L15, L24, L25, L27: all Low, none seen), 1 left by choice (L26). |
| Did fix K regress anything? | No feature is broken by code reading. Four small weak points (K1 to K4, section 2.1), all Low. |
| Is there a gap Rohit would notice on screen? | **Yes, but narrower than after audit 5.** The list in section 1 has four items. Item 1 (N1, explorer names dim) shows in every project the moment the explorer opens. Items 2 to 4 show when he opens History in the modal, a board tab, or a Markdown or notebook file. The first-launch surfaces (Welcome, dialogs, path row, history panel rows, agent bar) are closed in code. |
| Is the horizontal tab strip, hex, PDF, media a source of "broken-ish"? | No. Their numbers equal Kore's; the strip differs by one point of corner radius (N20). The strip is off by default. |
| Does anything block use? | No. |

## 5. Remaining work, look first

S is under about 150 lines of Zig, M is 150 to 600. No package is L. `zig build` and `zig build test` stay with the owner.

| WP | Title | Size | Files | Findings |
| --- | --- | --- | --- | --- |
| 1 | Explorer and search rows. Name in the text colour; chevron secondary; active indent guide; git letter semibold; match count and toggles in Kore's faces. | S | `ui/explorer.zig` (`:610-637,664`), `ui/esearch.zig` (`:716,841`) | N1 to N5a |
| 2 | History modal as the panel. One search well with icon buttons and an Archived chip; extras (date, sort, scope, Deleted) as a second row; borderless 12 pt select-bar chips with Kore's symbols; checkbox as a symbol; 2 pt row pitch; close mark; archived placeholder; panel well height from `Inset.search`; panel scope icon off by default; scale `history_layout` metrics. | M | `ui/historyui.zig`, `ui/history_layout.zig`, `look.zig` | N6 to N12, K1, K3, L12 |
| 3 | Board headers. Section name semibold text with a count; header buttons on hover; tile title 13 medium text; swatch rounded square; ring radius or rounded tiles. | S | `ui/boardui.zig`, `look.zig` | N14 to N18 |
| 4 | Code blocks as wells. One rounded rect with 8 pt inset behind each code block in Markdown and notebook cells. | M | `ui/render/markdown.zig`, `ui/render/notebook.zig`, `ui/render/common.zig` | N19 |
| 5 | Token sweep. Welcome button through `draw.button`; white spinner to a palette colour; tab strip radius 8 and its literals; hex and viewer constants named or commented; settings Choose width; the L24 and L25 leftovers that have a Kore twin. | S | `ui/welcome.zig`, `ui/sidebar.zig`, `ui/tabstrip.zig`, `ui/render/hex.zig`, `ui/render/pdf.zig`, `ui/render/media.zig`, `ui/settings.zig`, `look.zig` | K2, K4, N20, N21, N23, N24, L17, L24, L25, L27 |
| 6 | Hand-check list for Rohit: explorer names against a search result for the same file; History modal beside the panel at 100 and 130 percent; a board with two sections, hover a section header; a Markdown file with a code block; a long Import note in Settings; the open hand checks N4 and X1 and the checklists of fix K. | - | none | all |

Order: 1 first (smallest, seen first), then 2, 3, 4 in parallel (different files), then 5 after 1 to 4 so the same lines are not edited twice.

## 6. By design (unchanged)

L3 of AUDIT-4 (default icon per command), N15, N25, N34, P16, P17 of the spec audit, the "View changes" turn mark, read-only command entries in the terminal panel, Account, Stop turn, harness filter wording, the Kore Link, Handoff and Usage features. Board tiles as cards with 1 pt dividers (`ui/boardui.zig:8-10`). The date, sort, scope and Deleted filters and the Star, Unstar and Rename actions of the history modal are MeowTerm extensions beyond Kore; WP 2 keeps them.

## 7. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshot. Every look finding is a code read; AppKit may add its own insets or baselines. |
| `zig build`, `zig build test` | not run (instruction). The 402 of 402 in the fix K report was not re-run. |
| Kore `.panel(.well)` and `.panel(.panel)` modifier source | not read, so N6 and N12 rest on Kore's padding values only (`Inset.search`, `Space.lg`) |
| The history modal's outer frame (scrim, window inset 12, shadow) against `historyui.zig`'s popover frame | read Kore's `HistoryModal.body` (`:57-76`), not the MeowTerm host in `overlay.zig` |
| Logo size in history rows (`Size.logoRow` against `look.history.logo` 13) | `Size.logoRow` not read |
| `ImageViewer.swift` and `ui/render/image.zig` toolbar, JSON and CSV viewers, Mermaid and Web renderers | not in this round's brief, and audit 5 swept them by literal only |
| Tab strip tab label font and the close mark against `TabItem`'s `item` body | only fills, radius and token values compared |
| Sidebar, title row, settings pages | closed in audit 5 and fix K; only the fix K claims were re-read |
