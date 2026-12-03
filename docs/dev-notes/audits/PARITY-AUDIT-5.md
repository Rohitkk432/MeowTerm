# MeowTerm vs Kore parity audit, round 5 (with look-consistency pass)

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Inputs: `docs/PARITY-AUDIT-4.md`, `docs/fix-i-report.md`, `docs/fix-j-report.md`. Chat view is out of scope.

## 0. Method and limits

| Step | What | Result in |
| --- | --- | --- |
| 1 | Re-read the code behind every AUDIT-4 row that was not match (Q1 to Q4, F13, R5, R6, N4, X1, L1 to L4) and behind every change in fix I and fix J. | section 2 |
| 2 | Look pass. Read the draw code of sidebar rows, title row, dialogs, menus, tooltips, settings pages, history panel and modal, Welcome, find bar, agent bar, bottom panel header, path row, notice row, status row and group popover. Compared each with the Kore SwiftUI source for the same surface (`WelcomeView.swift`, `SubtleButtonStyle.swift`, `OptionsMenu.swift`, `HistoryPanel.swift`, `FileEditorView.swift`, `RendererKit.swift`, `Metrics.swift`, `Typography.swift`, `Files.swift`, `Rows.swift`, `Zoom.swift`). Grepped every `z(<number>)` literal and every `const x: f64 = <number>` outside `look.zig`. | sections 3 and 4 |
| 3 | Grouped what is left into work packages, look first. | sections 5 and 6 |

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | A look finding is a code finding. "Looks wrong" means the code draws something other than Kore's source or other than the surface next to it. Nothing was seen. |
| No build, no test run | The pass counts in the fix reports (389, 391) were not re-run. |
| Surfaces read in part | Explorer tree rows, project search rows, board tiles, the horizontal tab strip (off by default, `vertical_tabs = true` in `config.zig:59`), PDF, hex, notebook and media viewers were checked by literal sweep only (section 4), not line by line. |

## 1. Summary

| Source | AUDIT-4 | Round 5 |
| --- | --- | --- |
| Spec rows (234) that match | 228 | **231** (F13, R5, R6 close with Q1 to Q4; Q1 to Q4 now match by code) |
| Hand-check only (no code gap) | N4, X1 | N4, X1 |
| By design | L3, N15, N25, N34, P16, P17 | unchanged |
| Fix I and fix J changes with a defect | not applicable | **2 small** (section 2.3), no data loss, no crash path found |
| Look findings (code differs from Kore or from the next surface) | not audited | **27** (section 3): 4 High, 7 Medium, 16 Low |

**Is there a gap Rohit would notice on screen?** Yes. The parity rows are closed, but the look is not. The "broken-ish" impression has code causes, in order of how obvious they are:

| # | What he sees | Where | Finding |
| --- | --- | --- | --- |
| 1 | Welcome window: brand mark, title, subtitle and button hug the left edge of the 380 column. Kore centres all four. The button is 160 by 32 with a left-aligned label; Kore's hugs its text at about 28. | `ui/welcome.zig:78-87` | L1, L2 |
| 2 | Two different "main button" looks. Welcome and the file notice buttons are a solid text-colour fill. Dialog default buttons are an accent tint with an accent outline. Kore uses the solid fill for the full-size style and the tint only for the 20 pt small style. | `ui/overlay.zig:1008-1024`, `ui/fileview.zig:1616-1626` | L3 |
| 3 | Path row crumbs have no file icon, no git colour and no hover fill, and sit closer together than Kore's. A long path drops the file name. | `ui/fileview.zig:1750-1766` | L4 |
| 4 | History panel: a second row of pill chips ("All agents", "Starred", "Archived n", "This folder") that Kore does not have. Row title is 12 pt where Kore is 13, age is 11 tertiary where Kore is 12 secondary. | `ui/historyui.zig:373-445` | L6, L7 |
| 5 | Agent bar: 28 pt tall. Launch buttons are 24 tall (2 pt of air each side), running-state chips are 20 tall, and the three shapes (pill, rounded rectangle, bare icon) share one row. | `agent/bar_layout.zig:7-8`, `ui/agentbar.zig:196-216,271-322` | L9, L10 |
| 6 | Zoom (⌘= and ⌘-): sidebar, title row, file view and agent bar scale. Menus, tooltips, dialogs, the history panel and the group popover do not. | `ui/overlay.zig`, `ui/overlay_layout.zig`, `ui/historyui.zig`, `ui/grouppop.zig` | L12 |

The work packages in section 6 start with these.

## 2. Re-check of AUDIT-4 gaps and of fix I and fix J

### 2.1 AUDIT-4 rows that were not match

| ID | AUDIT-4 | Now | Evidence in code | Left |
| --- | --- | --- | --- | --- |
| Q1 Preview / Source switch | differs | **match** | Two words in one box: `ui/fileview.zig:1766-1793` draws both segments, hairline between, border round, caption 11 as `RendererKit.swift:118`; geometry `:542-575`; tooltips "Show Preview (⇧⌘V)" and "Show Source (⇧⌘V)" through `switchTip`; key `ui/keys.zig:200` (`⇧⌘V`, action `toggle_source`) wired at `ui/commands.zig:142` to `ui/files.zig:124`. Segment height 22 and padding 8 are `look.segment` (`look.zig:25-28`), equal to `Size.Segment`. | no menu item for it (Kore has none either) |
| Q2 Group popover | partial | **match** | `ui/grouppop.zig`: placeholder "Name this group" (`:384`), colour dots with the colour name as tooltip (`color_names`, `:35`), "Emoji", 😀, "Image…" and "None" chips (`:72-80`, `:157`), "Close group" with `N tab(s)` as detail (`:166-173`), link well with Fetch. No `NSButton` is created (grep finds none); the three text fields are bezel-less `NSTextField`s inside drawn wells (`:339`). | Kore's collapsible "Icon" section and the inline fetch-failure note stay out (fix I "Left"). Look findings L22 and L12 below. |
| Q3 Renderer size limits | partial | **match** | `model/renderkind.zig:30` `byteLimit` (CSV 50 MB, JSON and notebook 20 MB, rest 5 MB, test `:153-156`); `ui/fileview.zig:465-466` reads up to the kind's limit when the renderer takes the file; `:538` keeps the toggle on the too-large state; `common.fits` is gone (grep finds no `fits` or `render_limit`). | memory: `fv.doc = editbuf.Doc.fromLoaded(l)` (`:471`) is built for a 50 MB CSV too, so the text is held twice while the file is open. Not seen, not measured. |
| Q4 JSON values as written | differs | **match** | `model/jsonindex.zig:236` `parse` is a byte tokenizer (nodes carry start and length, `source` at `:48`, `copyText` at `:55` decodes only strings); tests for `1.0`, `1e3`, `"\u00e9"`, a repeated key and 20,000-deep nesting are in the file. | none |
| F13, R5, R6 | partial | **match** | follow Q3 and Q4 | none |
| L1 selection across a picture | partial | **match** | `ui/render/markdown.zig:252-300` `mark`, `copyAction` (a class method override, `:205`) | notebook pictures carry no mark (fix I "Left") |
| L2 picture alt tooltip | partial | **match** | `ui/render/markdown.zig:303` `pictureTip`, registered `:470` | none |
| L3 pen colour menu | partial | **match** | `ui/render/image.zig:172` `penColorMenu`, `:185` `penPicked`, bar item `:234` | none |
| L4 keep the last few diagram views | partial | **match** | `ui/render/markdown.zig:26` `keep_views = 4`, `:397` `dropOldViews` | none |
| N4 notification banner, X1 IME | partial | partial | `notify.zig:134`, `ghostty/surface_view.zig`; unseen | hand check only |

### 2.2 Fix J claims against the code

| Claim | Code | Verdict |
| --- | --- | --- |
| `installedWorker` reads the login PATH with `-ilc`, 10 s alarm, `</dev/null`, markers | `agent/manager.zig:1629-1642` (`perl -e 'alarm 10; exec @ARGV' <shell> -ilc 'printf "__MT_PATH__%s__MT_PATH__" "$PATH"' </dev/null`); `agent/control.zig:50` `markedPath`, `:60` `pathHas`, tests `:562-573` | match. The shell path is single-quote escaped by `control.quote` (`:17`). |
| A shell that never answers counts both CLIs as installed | `manager.zig:1667-1672` | match |
| `cliExists` falls through shell PATH, app PATH, installer folders, each `~/.nvm/versions/node/*/bin` | `manager.zig:1645-1665` | match |
| `installed()` re-probes while the flag says no | `manager.zig:1008-1014` | **defect R1**, below |
| First scan at launch, after the PATH is known | `manager.zig:1673-1677` (`installedDone` calls `refreshListing`) | match |
| Kiro model and session lists get the resolved PATH | `manager.zig:1240-1262` (`export PATH='<quoted>'; ` before the inner command) | match |
| Kore import runs once, marker file | `manager.zig:1401-1411`, called `:1304` | match. It reads up to 8 MB per Kore file (`readKore`, `:1413`) on the main thread inside `listingDone`; a short stall on first launch only. |
| `widenIfEmpty` switches "This folder" to "All folders" once | `ui/historyui.zig:221-228`, called `:179` and `:232` | match. Not applied while searching or in Archived or Deleted. |
| Dialog tokens `look.dialog` | `look.zig:287-310`, read in `ui/overlay_layout.zig:30-32,279-298` and `ui/overlay.zig:809-860,1008-1024` | match for the values. The look is a finding (L3). |
| Agent bar literals moved into `look.agent_bar` | `ui/agentbar.zig:155,300-322` read `look.agent_bar.*` | match for those five. Twenty more literals stay in the same file (L11, L24). |

### 2.3 Defects in fix I and fix J

| # | file:line | Problem | Failure scenario | Fix |
| --- | --- | --- | --- | --- |
| R1 | `agent/manager.zig:1008-1014`, called from `ui/agentbar.zig:317,586` | `installed(p)` calls `cliExists` on every call while the flag is false. `cliExists` does about ten `access` calls and `listDir` of `~/.nvm/versions/node` with an allocation. `agentbar.zig:317` is in `drawLaunch`, which runs on every redraw of the bar, and `:586` in its tooltip. | Kiro is not installed. The bar shows "Start agent" buttons; moving the pointer over the bar redraws it, and each redraw lists the nvm folder on the main thread. Not slow on one call, but it is the main thread on every mouse move. | Remember a negative answer for a few seconds (store `probed_at` next to `installed_flags`), or probe only on a click and in the tooltip. |
| R2 | `agent/manager.zig:1618-1642` | `login_path_buf` is a 8192-byte static that `readLoginPath` overwrites with `@memcpy` before it stores the new length. `checkInstalled` is called once (`app.zig:493`), so today there is no second writer. | None today. A second call to `checkInstalled` would let a reader on the main thread see a half-written PATH. | Leave, or write into a local buffer and copy under the length store. Low priority. |

No regression was found in the fix I changes (renderers, JSON index, group popover, switch, markdown copy) beyond the memory note under Q3.

## 3. Look-consistency findings

Severity: **High** = seen at first launch or on every use, differs from Kore or from the next surface. **Medium** = seen in normal use. **Low** = small, internal, or visible only at another zoom or width.

No finding below was seen on screen. Each is a difference in what the code draws.

### 3.1 Welcome, buttons, path row

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| L1 | Welcome | `ui/welcome.zig:78-82`: `appIcon(mark)` at `content_x`, `textFace("MeowTerm", content_x, ...)`, `textFace("Open a folder to start", content_x, ...)`. `draw.textFace` (`ui/draw.zig:153`) is left aligned. | `WelcomeView.swift:23-35`: a centred `VStack`: mark, title, subtitle. | The header block and the button sit on the left edge of the 380 pt column (x = 50 of 480). Kore centres them. The recent list is leading aligned in Kore too, so only the header block and button move. | Centre the mark, title and subtitle on `W.w / 2` (`x = (W.w - textWidth) / 2` for the two texts) and the button the same way. | High |
| L2 | Welcome | `ui/welcome.zig:62-64` `buttonRect`: 160 by 32 (`look.zig:318-319` `button_w`, `button_h`) at `content_x`. Label at `br.x + 36`, symbol at `br.x + 20` (`:86-87`). Gaps: mark to title `W.gap` 28, title to subtitle `look.space.md` 8 (`:63,81`). | `WelcomeView.swift:23-41`, `SubtleButtonStyle.swift:18-26`: the label hugs its text with `Inset.control` (6 and 12), 13 medium, so the button is about 28 tall. Mark, then `Space.lg` (10) padding, title, `Space.sm` (6), subtitle. Only the gap after the subtitle is 28. | The button is a fixed block with its label pushed left. The header block is 12 pt looser than Kore's (28 against 10 + 6). | Width = symbol + 8 + text + 24, height 28, label centred, button centred. Mark to title 10, title to subtitle 6, subtitle to button 28. Move `button_w` and `button_h` out of `look.welcome`. | High |
| L3 | Buttons | Dialog buttons: accent tint at 14 percent, accent outline, accent text (`ui/overlay.zig:1008-1024`, `look.dialog.tint_fill`). Welcome and the file notice: text-colour fill, background-colour label (`ui/welcome.zig:85-87`, `ui/fileview.zig:1616-1626` `drawSubtle`). | `SubtleButtonStyle.swift:18-26`: the full-size style (13 medium, 28 tall) has a **solid text-colour fill** as its prominent look. `:39-56`: the accent tint at 14 percent belongs to the **small** style (11 pt, 20 tall, chip radius). | Fix J took the small style's tint and put it on 13 pt, 28 pt buttons. Result: two primary-button looks in one app, and neither dialog nor Welcome is the other. Fix J's report says "small and prominent" and then applies it to the full-size button. | One rule. Kore's alerts are macOS alerts, so there is no Kore dialog button to copy. Pick the full-size look for dialogs (solid fill for the default button, surface fill with border for the others, red text for a danger one) so Welcome, notice bar and dialogs match. Keep the tint for any 20 pt control inside a row. | High |
| L4 | File path row | `ui/fileview.zig:1750-1766`: each part is `textMid` at 12 pt; the step is `w + 16` with a chevron at `x + 8` (8 pt, semibold). No icon, no git colour, no hover fill. `if (x > limit) break` (`:1766`). | `FileEditorView.swift:113-190`: `HStack(spacing: Space.xs)`; each `Crumb` has 4 pt horizontal and 2 pt vertical padding, a `FileIconView` before the file name, git state colour on the text (`Theme.Git.color`, deleted red for a deleted file), `Theme.Row.hover(.window)` fill with chip radius on hover or while its menu is open. `Chrome.glyphCrumb` 8 semibold chevron. | (a) The file name has no icon. (b) A modified file's name is not accent, a new file's is not green. (c) No hover state: a click opens a menu with no hint that the crumb is a button. (d) Gap between crumbs is 8 each side in Kore (4 padding + 4 spacing), 4 in MeowTerm. (e) A path longer than the row stops drawing at the first part past `limit`, so the file name is the part that goes. | Draw the file icon with `draw.symbolAt(textfile.symbolFor(name, false), ...)` as `ui/explorer.zig:620` does, take the colour from `gitColor` (`ui/explorer.zig:362`, make it `pub`), draw the hover fill from `crumbAt`'s rectangle, use step `w + 24`, and start the file name at its own x with the head parts clipped (`textCut .head`) so the name always shows. | High |
| L5 | Status row | `ui/fileview.zig:3822` and `:1832`: `.regular` face, chip height `status_chip_h = 15` (`:3796`). | `FileEditorView.swift:359,371`: `Chrome.captionDigits` (monospaced digits) for every status item and the renderer facts. | "Ln 9, Col 10" changes width as the caret moves, so every item to its left shifts. Kore's digits are fixed width. `draw.Face.digits` already exists (`ui/draw.zig:86`). | Use `.digits` in `statusPlace` (`:3822`) and in the draw (`:1832`), and for the renderer facts. | Medium |

### 3.2 History panel and modal

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| L6 | History panel, filters | `ui/historyui.zig:373-390`: search box 28 high, then a **second row** of pill chips ("All agents", "Starred", "Archived n", "This folder"), radius literal 6, text 11 (`:381-383`), 10 left padding, `c.r.w - 12` text width. Chips: `chips()` at `:303-345`. | `HistoryPanel.swift:147-201`: one search bar with the icons inside it (`magnifyingglass`, a harness menu icon, `star`, `archivebox`, `arrow.up.left.and.arrow.down.right`), `Chrome.label` 12, `Space.sm` by `Space.xs` hover fill, no chips. | A second control row Kore does not have, in a 7 pt radius family (`look.radius.chip`) but drawn with a literal 6 and 11 pt text. Rows beneath use 12 pt, so the chips are smaller than the content they filter. | Move agent filter, starred and archived into the search row as icon buttons as Kore does. Keep the scope chip (MeowTerm has "This folder", Kore has none) as a caption-size word in the same row, or in the modal only. Use `look.radius.chip` and `look.font.label`. | Medium |
| L7 | History rows | `ui/historyui.zig:404-442`: row 28 (`history_layout.zig:10`), title `look.font.label` 12 (`:424`), age and folder caption 11 tertiary (`:428-442`), provider mark 13 then `x += 18` (`:416-417`), age box fixed 44 or 36 wide, hover fill at `x = 4`, `w = listW - 8` (`:404`). | `HistoryPanel.swift:330-352`: title `Chrome.body` 13, age `Chrome.label` 12 **secondary**, `Space.md` (8) after the logo, `Space.md` vertical padding (row about 32), 10 leading, 4 or 10 trailing, `LazyVStack(spacing: Space.xxs)`. | Title 12 against 13, age 11 tertiary against 12 secondary, logo to title 5 against 8, row 28 against about 32. The history list is the densest text in the app and reads smaller than the sidebar rows (13). | `look.font.body` for the title, `look.font.label` and `p.secondary` for the age, logo gap `look.space.md`, row 32 for panel and modal. Replace the literals `44`, `36`, `104`, `190`, `60`, `66` (`:420-442`) with widths measured by `draw.textWidth`. | Medium |
| L8 | History modal | `ui/historyui.zig:368,373,382,479-482`: header "History" 13 medium at `y = 20`, search width `@min(340, ...)` (`:373`), chips and select bar buttons with radius literal 6 and 10 pt padding, checkbox radius literal 3 and symbol size literal 9 (`:409-414`). | `HistoryModal.swift` (not read line by line). | Three more literal radii (6, 3, 3) beside `look.radius.chip` (7). Two chip families (history chips, dialog buttons) at different radii and heights. | Radius from `look.radius.chip`; chip height and padding into `look.zig`. | Low |

### 3.3 Agent bar

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| L9 | Agent bar heights | Bar is 28 (`agent/bar_layout.zig:7`). Launch buttons are `look.agent_bar.control_h` 24 (`ui/agentbar.zig:271,278`, `look.zig:277-283`). Running-state chips and icon buttons are `bl.chip_h` 20 (`agent/bar_layout.zig:8`, `ui/agentbar.zig:203-216`). A 1 pt rule is drawn at the top (`:196`). | Kore has no bar like this (CLI mode has no composer status bar). The reference is Kore's own button sizes: small button 20, icon button 28 (`Metrics.swift`, `Size.smallButton`, `Size.iconButton`). | A 24 pt button in a 28 pt bar leaves 2 pt above and below, and the rule is 1 pt from its top edge. The same bar then shows 20 pt chips when an agent runs: the row's height changes by 4 pt of control when you start an agent. `look.zig:276` says "one height for every control in the row", which the code does not do. | Pick 20 (Kore's `smallButton`) for both states, or raise the bar to 32 and use 24 in both. | Medium |
| L10 | Agent bar shapes | Mode, model, effort chips are pills (`radius = chip_h / 2`, `ui/agentbar.zig:203-206`). Launch buttons are rounded rectangles with `radius.control` 8 (`:300-322`). Icon buttons hover with `radius.chip` 7 (`:213-217`). The "Queued" tag is a 16 pt pill (`:256-258`). | `Radius` family: chip 7, control 8 (`Metrics.swift:4-12`); capsules only for the "capsule button". | Four corner treatments on one bar: pill, 8, 7, 8 (16 pt pill). | Use `look.radius.control` for chips and launch buttons, `look.radius.chip` for icon buttons and the queue tag. | Medium |
| L11 | Agent bar baselines and literals | `ui/agentbar.zig:224` `cy = b.h / 2 + 0.5`; `:235` session text y uses unscaled `look.font.caption + 5` beside a scaled font; `:242-244` context bar `4`, `2`, `0.12` unscaled; module consts `chip_pad 8`, `icon 12`, `chev 10` (`:121-123`). | not applicable | A half-point `cy` blurs one-pixel strokes on a 1x display. At zoom other than 100 percent the session text and context bar do not move with the rest. | `cy = @floor(b.h / 2)`; wrap `look.font.caption + 5` in `z`; move the three constants and the bar numbers into `look.agent_bar`. | Low |

### 3.4 Menus, tooltips, dialogs, popover, settings

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| L12 | Zoom | `ui/overlay.zig` (menus `:600-660`, tooltip `:447`, dialog `:978-1024`) and `ui/overlay_layout.zig:17-34` read `look.font.*` and fixed sizes with no `look.z`. `ui/historyui.zig` and `ui/grouppop.zig` do the same. Sidebar, title row, file view, agent bar and panel use `z()`. (The Welcome and Settings windows scale as a whole window, `ui/zoom.zig:54-64`, and are fine.) | `Typography.swift:42-52`: `Chrome.*` fonts are `.kore(size)`, which multiplies by `Zoom.shared.scale`. Menu rows are fixed 28 (`OptionsMenu.swift:428`) but their text scales. | At 130 percent the sidebar row is 39 high with 17 pt text while the context menu, tooltip, dialog and history panel stay at 12 and 13 pt. Two text sizes on one screen. At 100 percent there is no difference. | Pass `look.font.*` through `look.z` in the overlay and history draw code. Keep menu row 28 and menu width 280 fixed as Kore does. | Medium |
| L13 | Menu rows | `ui/overlay.zig:637-641`: the leading glyph is drawn in the row's text colour (`color`). | `OptionsMenu.swift:350`: the glyph is `Chrome.caption` in `Theme.secondary`; the checkmark uses `Chrome.glyphCrumb`. | A menu with glyphs shows them as bright as the labels. Kore dims them. | Draw `it.glyph` in `p.secondary` (keep `color` for danger). | Low |
| L14 | Dialog internals | `ui/overlay.zig:811-813` `list_line 14`, `check_h 18`, `check_box 14`; `:995` radius literal 3; `:996` symbol size literal 9; list cap `220` (`:845`); `overlay_layout.zig:295` line height literal 16. | not applicable | Not in `look.dialog`, so the dialog block of tokens is incomplete. Body text is 12 with a 16 pt line, list lines 14. | Move to `look.dialog`. | Low |
| L15 | Settings notes | `ui/settings.zig:211`: the note label is `cw - 2 * row_pad_x - control_w - row_gap` wide (about 412 pt for a 700 pt page), 11 pt, tail truncated (`:165`). The Import row note is 82 characters (`:507`). | `SettingsView.swift` rows size to their text. | The note "Reads Kore's stars, names, archive and delete lists. Kore's files are not changed." is about 440 pt at 11 pt, so it very likely ends in an ellipsis, and the button at the right is only 90 wide, not 220. | Reserve the real control width per row (`it.kind` knows it), or wrap notes to two lines and grow the row. | Medium |
| L16 | Settings rows | `ui/settings.zig:469-471`: shortcut rows are 40 high with a 13 pt title at `ry + 6` (box 18) and an 11 pt note at `ry + 22` (box 16): the boxes overlap by 2 pt. Row y offsets `+18`, `+11`, `+26`, `+24`, `-70`, `+40`, `+20` are literals (`:114,143,211,344`). | `SettingsView.swift` | The two-line shortcut rows are tight. Page list text and icon positions are literals relative to `look.space.lg`. | Compute the two lines from `look.font.body` and `look.font.caption` heights; token for the list's icon column. | Low |
| L17 | Settings controls | System `NSSwitch`, `NSPopUpButton`, `NSSlider`, `NSTextField`, `NSButton` (`ui/settings.zig:224-289,377,409,482,510`) beside drawn cards. Control heights are 24, 22, 20, 18 by kind. | `SettingsView.swift:275,328,388`: SwiftUI `Toggle(.switch)`, `Picker`, which also render as system controls, 220 wide. | Same family as Kore. The mixed heights (24 popup, 22 switch, 20 slider, 24 button, 22 choose) come out of the same card; rows centre them, so it reads even. No finding beyond: the Choose and Clear buttons (`:283-289`) are 22 and 20, the popup 24. | Make the two buttons 24 as the popup. | Low |

### 3.5 Sidebar, title row, bottom panel, find bar

| # | Surface | MeowTerm | Kore | Problem | Fix | Sev |
| --- | --- | --- | --- | --- | --- | --- |
| L18 | Sidebar agent row | `ui/sidebar.zig:519-521`: name at `ytop + z(14)`, detail lines at `ytop + z(33.5)` and `z(48.5)`; busy dot `+ 2` unscaled at `:441`; dirty dot `z(8)`, busy dot `z(6)`, `z(14)` (`:456-458,529`). | `WorkspaceView.swift:1158` row 66 from 4 + 16 + 4 + 15 + 15 + 8 (lines of 16, 15 and 15). | The offsets are the row's own arithmetic written as numbers, and two end in `.5`. On a 1x display a half-point text origin draws soft. | Derive from `look.sidebar.agent_row_h` pieces (`pad_top 4`, `line 16`, `gap 4`, `detail 15`), round to whole points. | Low |
| L19 | Group header | `ui/sidebar.zig:441,456-458`: busy dot, count and name widths use literals `z(14)`, `z(8)`, `z(6)`. | `TabGroupTheme.swift:25-37` `point 6`, `dot 8`. | Values equal Kore's; only the names are missing. | Add `look.sidebar.point`. | Low |
| L20 | Bottom panel header | `ui/panel.zig:221,378,384`: `z(22)` rename field, `z(80)` "Exited" box, `z(18)` rule; `look.panel.header_h` 32 with a 6 pt sash strip drawn inside it (`:367`). | `TerminalPanel.swift:277-290` | Header content is centred on `hdr / 2` of the 32 pt header while the sash hairline is drawn at y 3 inside the same 32 pt, so the content is centred on the header, not on the space under the hairline. Whether Kore's header does the same was not checked (`TerminalPanel.swift` was not read past the layout numbers). | Check against `TerminalPanel.swift`; if Kore's header sits below its sash, centre on `(hdr + sash) / 2`. | Low |
| L21 | Find bar | `ui/fileview.zig:2003-2006,2033-2034` `bar_w 360`, `bar_margin 12`, `btn 26`, `toggle 20`; `padx 8`, `pady 6`; `z(38)` initial frame (`:2097`). | `Files.swift:200-204` `find 360`, `findToggle 20`, `findMargin 12`; `Inset.floatingBar` 6 and 8. | Values equal Kore's, held as module constants. | Move to `look.editor`. | Low |
| L22 | Group popover | `ui/grouppop.zig:63-92`: all sizes are `look.group_popup` plus `look.space`, no `z`. | `TabGroupTheme.swift:25-37` `popupWidth 250`, `field 28`, `swatch 16`, `swatchRing 3` | Equal to Kore at 100 percent. Not zoomed (L12). Swatch pitch `+ 8 + 2` (`:95`) and the chip widths `32, 64, 48, 56` (`:26-29`) are literals. | Tokens. | Low |
| L23 | Tooltip | `ui/overlay.zig:422,447`: text box `look.font.caption + 4`, padding `tip_pad_x 8`, `tip_pad_y 5` (`overlay_layout.zig:26-27`); fill `surface_raised`, chip radius, hairline (`:443-445`). | Kore uses system `.help` tooltips. | Not a Kore value. It is the one surface that is neither a Kore number nor a `look.zig` token; the 5 and 14 gaps (`tip_gap 14`) are literals. | Tokens. | Low |

### 3.6 Literals that bypass `look.zig`

| # | Measure | Count | Where | Fix | Sev |
| --- | --- | --- | --- | --- | --- |
| L24 | `z(<number>)` literals | 181 | `ui/fileview.zig` 55, `agentbar.zig` 20, `tabstrip.zig` 19, `render/markdown.zig` 12, `sidebar.zig` 11, `explorer.zig` 11, `render/bar.zig` 10, `render/jsontree.zig` 7, `render/media.zig` 6, `titlerow.zig` 5, `boardui.zig` 5, `picker.zig` 4, `panel.zig` 4, `esearch.zig` 4, others 8 | A value that repeats (14 icon box, 6 dot, 8 dirty dot, 12 xl, 10 inset, 28 button, 32 notice) gets a name in `look.zig`; the rest stay. Add `look.space.xxl = 14` (Kore `Space.xxl`) because 14 is written bare in sidebar, tabstrip, boardui and agentbar. | Low |
| L25 | Module-level `const x: f64 = <number>` outside `look.zig` | 65 | `ui/fileview.zig` 18, `history_layout.zig` 11, `overlay_layout.zig` 10, `esearch.zig` 4, `grouppop.zig` 4, `render/pdf.zig` 4, `agentbar.zig` 3, `overlay.zig` 3, `render/bar.zig` 3, `render/notebook.zig` 3, `render/jsontree.zig` 2, `agent/bar_layout.zig` 5 | Move the ones with a Kore twin (find, peek, notice, history rows) into `look.zig`; keep the viewer-local ones, each with a `shortcut:` comment. | Low |
| L26 | Unscaled `look.*` or bare numbers in draw code | about 150 | `ui/historyui.zig` (about 40), `ui/settings.zig` (about 60 y offsets), `ui/overlay.zig` (about 20), `ui/themes.zig` (about 20) | History and overlay: see L12. Settings and Themes: fine at any zoom because the window scales as a whole; the numbers are only hard to change. | Low |
| L27 | Colour literals | `agentbar.zig:30-31` `claude_color`, `kiro_color`; `sidebar.zig:359,525` a second copy of the Claude orange (`rgb(0xF5, 0x9A, 0x55)`) and a white `rgb(255, 255, 255)` spinner; `render/image.zig:22-28` pen colours | `Palette.swift` | Colours are meant to come from the theme (`look.zig:4`). The Claude orange is defined twice and so can drift. The pen palette is Kore's own list. | Use `agentbar.claude_color` at `sidebar.zig:525`; keep the others. | Low |

Severity count: High 4 (L1 to L4), Medium 7 (L5, L6, L7, L9, L10, L12, L15), Low 16 (the rest). Total 27.

## 4. What was compared and held up

These tokens were read on both sides and are equal. They are not where the broken-ish impression comes from.

| Surface | MeowTerm | Kore | Result |
| --- | --- | --- | --- |
| Radius, space, stroke scales | `look.zig:17-56` | `Metrics.swift:4-30,145-155` | equal. `Space.xxl` (14) and `Radius.glyph` (3) have no token (L24) |
| Sidebar row, mark box, close, badge, group dot and line | `look.zig:129-180`, drawn `ui/sidebar.zig:397-535` | `WorkspaceView.swift:1593-1700`, `Files.swift:211` (`tabDirty 8`), `TabGroupTheme.swift:25-37` | equal. Close shown on hover, active or dirty (`WorkspaceView.swift:1593`) is what `sidebar.zig:497` does |
| Title row, buttons 30, symbols 13, hover fill `surface` | `look.zig:182-195`, `ui/titlerow.zig:104-150` | `Metrics.swift:90-93`, `HistoryPanel.swift:18-24` | equal |
| Context menu: width 280, row 28, pad 4, radius 12, hover `surface_hover`, rule 1 + 4 + 4, gutter 20 | `ui/overlay_layout.zig:17-24`, `ui/overlay.zig:596-654` | `OptionsMenu.swift:311-358,428`, `Rows.swift:17-24` | equal except L13 |
| Explorer tree tokens (row 22, indent 12, leading 8, chevron box 16, icon 14, gap 6, trailing 10, inset 4, header 34 and 10) | `look.zig:392-411` | `Files.swift:144-171` | equal |
| Editor tokens (line 18, gutter 16 and 12, change bar 3, fold chip 22 by 14, text inset 6 and 4, path row 26 and 12, status row 22 and 10, notice 32, find 360, toggle 20, margin 12) | `look.zig:413-443`, `ui/fileview.zig:2003-2006` | `Files.swift:174-211` | equal. Find constants live in `fileview.zig` (L21) |
| Preview / Source box | `look.zig:25-28`, `ui/fileview.zig:1766-1793` | `RendererKit.swift:94-137`, `Metrics.swift` `Size.Segment` | equal |
| Settings window and rows | `look.zig:250-275` | `Settings.swift:7-18` | equal sizes (900 by 620, list 200, control 220, card 176, preview 64, dot 8, swatch 22) |
| Welcome window size, content, padding, gap, recent pitch | `look.zig:309-321` | `Metrics.swift:46-62` | equal. The layout inside it is not (L1, L2) |
| Group popover size, field, swatch, ring | `look.zig:323-330` | `TabGroupTheme.swift:25-37` | equal |
| History row hover and selected fills | `ui/historyui.zig:404` (`surface_hover` at 60 percent, 100 percent when selected) | `Rows.swift:17-24` on a panel ground | equal |
| Status item hover (surface at 60 percent, chip radius, 4 pt padding) | `ui/fileview.zig:1828-1832` | `FileEditorView.swift:376-378` | equal. Face differs (L5) |

One more small difference found while comparing, not listed above: the fold chevron is `z(8)` (`ui/fileview.zig:3250`), Kore's `foldChevron` is 9 (`Files.swift:186`). Low. Fold it into WP2.

## 5. Verdict

| Question | Answer |
| --- | --- |
| Does any spec row remain open? | No row is open by code. N4 (notification banner) and X1 (IME) are hand checks. |
| Is there a gap Rohit would notice on screen? | **Yes.** Four High and seven Medium look findings (section 3). The first screen he sees, the Welcome window, is left aligned where Kore centres it (L1, L2). The same app has two primary-button looks (L3). The file path row has no icon, colour or hover state (L4). The history panel has a row of chips Kore does not have and smaller text than Kore (L6, L7). The agent bar has four corner styles and two control heights (L9, L10). Anything but 100 percent zoom leaves menus, tooltips, dialogs and the history panel at the old size (L12). |
| Cause of the earlier misses | The spec rows (AUDIT-1 to 4) test that a feature exists and what it says. None of them test alignment, control height, corner radius, text size inside a drawn row, or what happens at another zoom. Fix I and fix J added tokens and read Kore's numbers, but fix J merged Kore's small-button tint into the full-size button (L3). |
| Does anything block use? | No. No data-loss or crash path was found in fix I or fix J. R1 is the one change worth making before the next hand test (a main-thread probe on each bar redraw while a CLI is missing). |

## 6. Remaining work, look first

S is under about 150 lines of Zig, M is 150 to 600. No package is L. Each package leaves `zig build` and `zig build test` to the owner.

| WP | Title | Size | Files | Findings |
| --- | --- | --- | --- | --- |
| 1 | One primary button and a centred Welcome. (a) Welcome: centre mark, title, subtitle and button; button hugs its label at 28 high; mark to title 10, title to subtitle 6, subtitle to button 28. (b) Choose one default-button look for dialogs, Welcome and the notice bar (Kore's solid text-colour fill for the default, surface fill and hairline for the rest, red text for danger) and use the tint only for 20 pt row controls. | S | `ui/welcome.zig`, `ui/overlay.zig` (`dialogDraw`), `ui/fileview.zig` (`drawSubtle`), `look.zig` (`welcome`, `dialog`) | L1, L2, L3 |
| 2 | Path row and status row. File icon, git colour and hover fill on crumbs; crumb step 24; keep the file name when the path is long; status items and renderer facts in the digit face; fold chevron 9. | M | `ui/fileview.zig` (1741-1766, 1828-1840, 3250, 3822), `ui/explorer.zig` (`gitColor`), `model/textfile.zig` (`symbolFor`) | L4, L5 |
| 3 | History panel and modal look. Filters into the search row as icon buttons; title 13, age 12 secondary, logo gap 8, row 32; chip, checkbox and select bar radii from `look.radius`; measured column widths. | M | `ui/historyui.zig`, `ui/history_layout.zig`, `look.zig` | L6, L7, L8 |
| 4 | Agent bar. One control height in both states, one corner family, whole-point `cy`, bar numbers into `look.agent_bar`. | S | `ui/agentbar.zig`, `agent/bar_layout.zig`, `look.zig` | L9, L10, L11 |
| 5 | Zoom for overlays. Pass menu, tooltip, dialog and history text and spacing through `look.z`; keep menu row 28 and width 280 fixed. Menu glyph colour secondary. Dialog list, check box and radius tokens. Tooltip tokens. | M | `ui/overlay.zig`, `ui/overlay_layout.zig`, `ui/historyui.zig`, `ui/grouppop.zig`, `look.zig` | L12, L13, L14, L23 |
| 6 | Settings notes and rows. Reserve the real control width per row so the Import note is not cut; two-line shortcut rows computed from font heights; Choose and Clear buttons 24 high. | S | `ui/settings.zig`, `model/settings.zig` | L15, L16, L17 |
| 7 | Token sweep. Name the repeated literals (14, 6, 8, 12, 10, 28, 32), move the 65 module constants that have a Kore twin into `look.zig`, derive the sidebar agent row offsets, one Claude orange. Mechanical; run after WP1 to WP6 so the same lines are not edited twice. | M | `look.zig`, `ui/fileview.zig`, `ui/sidebar.zig`, `ui/tabstrip.zig`, `ui/agentbar.zig`, `ui/panel.zig`, `ui/grouppop.zig` | L18 to L22, L24 to L27 |
| 8 | Fix I and fix J leftovers. Cache a negative `installed()` answer (R1); write the login PATH through a local buffer (R2); decide whether `fv.doc` should be built for a render-only big file (Q3 memory note). | S | `agent/manager.zig`, `ui/fileview.zig` | R1, R2 |
| 9 | Hand-check list for Rohit: Welcome centred, one default-button look in a dialog and in Welcome, a path row in a repo file with a modified name, History at 100 and 130 percent, the agent bar before and after an agent starts, a context menu at 130 percent, the Import note in Settings, plus the open hand checks (N4, X1) and the checklists of fix G to fix J. | - | none | all |

Order: 1, 2, 3, 4 (what he sees first), then 5 and 6, then 7 and 8. WP1 to WP4 touch different files and can run in parallel; WP5 shares `historyui.zig` with WP3, so run it after WP3.

## 7. By design (unchanged)

L3 (default icon per command), N15, N25, N34, P16, P17, the "View changes" turn mark, read-only command entries in the terminal panel, Account, Stop turn, harness filter wording and the Kore Link, Handoff and Usage features (AUDIT-4 section 7).

## 8. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshots. Every look finding is a code read and may be wrong where AppKit adds its own spacing (text field insets, symbol image padding, `NSTextField` baseline). |
| `zig build`, `zig build test` | not run (instruction) |
| `HistoryModal.swift`, `TerminalPanel.swift` header, `SettingsView.swift` row internals | read for numbers only, not line by line (L8, L20, L16) |
| Explorer tree rows, project search rows, board tiles, horizontal tab strip, PDF, hex, notebook, media viewers | literal sweep only (L24, L25) |
| Whether the Import note really truncates | computed from an average 5.6 pt per character at 11 pt over a 412 pt label (L15); text width was not measured |
| Fix J's login PATH on Rohit's machine | the command was not run (no shell) |
| Kore's macOS alert look | Kore uses `NSAlert`, which MeowTerm does not call. L3 is judged against Kore's own button styles, not against an alert. |
