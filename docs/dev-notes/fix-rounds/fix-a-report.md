# Fix round A: PARITY-AUDIT work packages WP1 to WP6

2026-12-01, night IST. Source: `docs/PARITY-AUDIT.md` section 4. Kore read-only at `<kore>/Sources/KoreUI`. Paths below are relative to `<repo>/src`. Line numbers are as of this report.

Nothing was launched, screenshotted, committed or sent input. Only `zig build` and `zig build test` ran, one at a time. One Swift snippet (`NSLayoutManager.defaultLineHeight`, 13 pt = 16, 12 pt = 15) was compiled and run in `.zig-cache/fm` to get Kore's detail-row height; it opens no window.

## Result

| Check | Result |
| --- | --- |
| `zig build` | exit 0 (first full build after all edits) |
| `zig build test` | **269 of 269 pass** (one geometry test needed its numbers updated for the 66 pt row, then passed) |
| New or changed tests | 4 new blocks, 3 edited, listed in section 4 |

## 1. Rows closed

| Audit ID | WP | What changed | Where |
| --- | --- | --- | --- |
| T4, S6 | 1 | Member rows: fill, hover, keyboard ring, border, dwell outline and underline start 10 pt in (`tab_rect`). Group line stays on the full row's left edge. Collapsed mark centred after Kore's 6 pt leading pad. | `ui/sidebar.zig:451`, `:469`, `:587` (`dwellOutline`) |
| 23 | 1 | Checked against Kore, no code change. See note 1 below. | `WorkspaceView.swift:1247-1262` |
| A10, S7 | 1 | Detail row is 66 pt (16 + 4 + 15 + 15 + 4 + 4 + 8 + 4, measured). Name, then "Claude · model" and "folder · state · N agents" as two 12 pt tertiary lines. Hairline border (`border`, `border_focused` when active). Mark centred in the padded area. Underline: 2 pt capsule, 10 pt in, 6 pt up, band half its width sliding every 1.6 s, 30 frames a second, still under Reduce Motion. | `look.zig:108`, `agent/manager.zig:165-183` (`SidebarInfo.a`, `.b`), `ui/sidebar.zig:447-507`, `ui/draw.zig:97-125` (`textCut`, `activityBand`), `ui/rowanim.zig:9-19` |
| S4 | 1 | Duplicate file names: tertiary 12 pt parent folder after the title, head-truncated, Kore's "name" or ".../name" rule. | `model/workspace.zig:292-316`, `:1118-1146`, `ui/sidebar.zig:489` |
| S5 | 1 | Deleted file: struck-through title, tooltip "Deleted on disk". | `ui/sidebar.zig:484-485`, `ui/draw.zig:68-89` (`Face.strike`) |
| S8 | 1 | Collapse tooltip "Collapse tabs to icons". File tabs also get "title, newline, path" as Kore's `help`. | `ui/sidebar.zig:612-625` |
| M1, 22, S1 | 2 | Folder name: 12 pt secondary, middle truncation, tooltip full path, left of the cup. | `ui/titlerow.zig:88-105`, `:108-110`, `:259-262`, `ui/draw.zig:97` |
| S2 | 2 | Right-click on `+`: New Tab, New Board. | `ui/titlerow.zig:186-224` |
| S3 | 2 | Button style: glyph 13 medium (was 14), hover or open fill is `surface` whole (was `surface_hover` at 60 percent), text colour on hover or open, explorer and clock keep that look while open. Buttons are 30 square (Kore `tabHeight`, was 28) and the row pads 8 at the end (Kore `Space.md`, was 10). Tooltips use Kore's words: "New tab (⌘T)", "Settings (⌥⌘,)", "History", "Explorer (⇧⌘E)". | `look.zig:157-163`, `ui/titlerow.zig:107-140`, `:253-268`, `ui/historyui.zig:70` (`isOpen`), `ui/geometry.zig` tests |
| M3, W4, S13 | 2 | Full screen: the title-row shift by the sliding title bar already existed (`ui/window.zig:762-790`, `measureReach`). The missing part was the 10 pt leading inset instead of 82: now applied to the explorer button and the strip, and the row redraws on enter and exit. | `ui/geometry.zig:144-156`, `ui/window.zig:762-772`, `ui/tabstrip.zig:99` |
| T7, M21, F14, S10 (Keep Open) | 3 | Tab menu in Kore's order: Keep Open (preview tabs), Rename…, Tab Icon (current emoji checked), Tab Colour (names, group colour as title tint, rule, Default), rule, "Add Tab to Group" or "Move Tab to Group" with New Group (plus glyph) and the other groups in their colour, Remove from Group, rule, Close Tab. | `ui/sidebar.zig:838-885`, `:956`, `ui/overlay.zig` (`Item.tint`, `Item.glyph`, drawn in `menuBody`) |
| G2, M6, S11 | 3 | Group header menu is Kore's three: Edit Group…, New Tab in Group, Ungroup. Edit Group… opens the editing popover under the header. The right-click on a header no longer skips the menu. | `ui/sidebar.zig:886-892`, `:940-950` |
| K1, S12 | 4 | New Window is Opt+Cmd+1 and opens Welcome (File menu, Dock menu, key table). The plain window stays as "New Terminal Window" on Cmd+N. "Welcome Window" item removed (it is New Window now). | `app.zig:84-88`, `:290-291`, `ui/keys.zig:119`, `:315` |
| W6, S16 | 4 | Reopen Closed Window: already built as Kore does it, as the fallback of Reopen Closed Tab when no tab is left to bring back. The audit grepped for an action name. No code change except a comment on the menu item. | `ui/commands.zig:351-355`, `ui/window.zig:1085`, `app.zig:297` |
| G5, S9 | 4 | 😀 button beside the group icon field opens the system Emoji & Symbols palette with the field focused. | `ui/grouppop.zig:86-91`, `:162`, `:181-182` |
| A15, W8, S15 | 5 | Cup states: `cup.and.heat.waves` while holding, `cup.and.saucer` otherwise; tertiary when off or waiting, secondary when holding, text on hover; warning dot (6 pt, 3 in) when paused for the battery. Tooltip is Kore's `line` ("Stay awake", "Paused · battery N%", "Awake while agents work", "Keeping awake · N agents", "Awake · 2h 14m left"…). Click turns it on in the last mode or off (was a cycle). Right-click: While Agents Work, Always, For 1 Hour, For 4 Hours (current checked, timer shows time left), rule, Turn Off. The agent bar's cup uses the same icon, tooltip and menu. | `ui/titlerow.zig:107-140`, `:188-225`, `agent/state.zig:258-300`, `agent/manager.zig:1498-1530`, `ui/agentbar.zig:251`, `:477-495`, `:577` |
| A17, S24 | 6 | Per-provider default emoji: keys `agent-icon-claude` and `agent-icon-kiro`, two rows on the Agents page ("Default icon"), drawn in place of the logo on that provider's agent tabs (sidebar and strip). | `config.zig:72-74`, `:243-246`, `model/settings.zig:139-140`, `:207-208`, `ui/sidebar.zig:354-361` |
| H8 | 6 | Already built; the audit's grep missed it. Bulk Rename… (pattern `{title} {n}` or prefix), shift-click range select, Cmd+A, bulk Star and Unstar. Tests exist. | `ui/historyui.zig:440` (buttons), `:582` (shift range), `:918` (`renameDone`), `model/history.zig:529` (`range`), `:602` (`bulkRename`), tests `:883`, `:936` |
| A11 | 6 | Already built; the audit row says "not built" in its own note. "Open Sub-agent Transcript" in the tab menu opens a tab with the transcript in `less`. Kept in the rebuilt menu. | `ui/sidebar.zig:846-856`, `agent/manager.zig:434-455`, `agent/subagents.zig` (tests at end of file) |

Section 2 rows of the audit that these edits also close: fonts `bodyMedium` (14 to 13), toolHover for plus and gear, Title row full-screen shift (partial to match), Sidebar row look rows "Member row", "Duplicate-title parent label", "Deleted file title", Detail row about 66, icons `cup.and.heat.waves`.

## 2. Rows left, and why

| Item | Why |
| --- | --- |
| Explorer button glyph | Kore draws `ExplorerGlyph`, a custom path (stroked rounded rectangles, one subtracted). MeowTerm keeps the SF Symbol `sidebar.squares.left`. The subtraction needs path boolean operations that AppKit does not have; it would be a hand-drawn clip. |
| Order of the title-row buttons | Kore: Explorer, strip, `+`, space, Settings, folder name, Agents, Stay Awake, History. MeowTerm keeps its own trailing group (`+`, Settings, History, cup) and puts the folder name left of the cup. Moving `+` next to the strip changes the strip's width rule in `ui/tabstrip.zig:100`; not in these packages. |
| Folder name position with the top strip on | The left limit is estimated from the strip's visible width plus the overflow button; Kore lets the label yield by layout priority. Check by eye. |
| S10 "Attach to <board>", "New Section", "Agent Logo" | Attach needs a board model entry for moving a tab into a section (`model/workspace.zig:589 attachTab` exists, no menu route). The audit scoped S10 to Keep Open. "Agent Logo" is the chat-only reset; MeowTerm has "None". |
| Underline gradient | Drawn as 2 pt slices clipped to the capsule (comment `shortcut:` in `ui/draw.zig`). A real gradient fill would remove slice edges if any show. |
| Deleted file tint | Kore also colours the title with `Theme.Git.deleted`; MeowTerm has no such token. Strike only. |
| `selectedFocused` accent 16 percent, group count colour, `dimmed` alphas | In `ui/sidebar.zig`, but not in WP1 to WP6 rows. Untouched. |
| Provider emoji on a working tab | Kore shows the emoji only while idle (a spinner when working). MeowTerm has no spinner mark, so the emoji shows always (`shortcut:` comment at `ui/sidebar.zig:354`). |
| Warning colour | `#E1C08D` is Kore's built-in value. Not theme-derived (MeowTerm has no warning role). |

## 3. Notes where this report differs from the audit

1. **Group line (row 23).** The audit says Kore's line is at x = 6 + 10. In `WorkspaceView.swift:1247-1262` the `.padding(.leading, Space.lg)` comes before `.overlay(alignment: .leading)`. An overlay covers the padded view, so the line sits on the row's outer left edge (x = 6), as MeowTerm already drew it. Only the fill moved in. If it looks wrong on screen, the line is one `rect.x` at `ui/sidebar.zig:461`.
2. **Detail line colour.** MeowTerm drew "Needs you" in the accent colour. Kore's two lines are always tertiary, so they are now.
3. **Collapsed mark x.** Kore centres it after a 6 pt leading pad, which puts it 3 pt right of the old centre. Changed for all tabs in the collapsed bar (`ui/sidebar.zig:469`).
4. **Button size.** Kore's title-row buttons are `min(Size.tab, max(height, 30))` = 30; MeowTerm had 28. All title-row x positions moved by 2 to 6 pt (tests updated).

## 4. Tests

| Test | File | Covers |
| --- | --- | --- |
| duplicate file names show the folder that tells them apart | `model/workspace.zig:1144` | parent label rule |
| the Stay Awake tooltip reads like Kore's | `agent/state.zig:287` | every tooltip state, time-left format |
| the underline band repeats every 1.6 seconds | `ui/rowanim.zig:17` | band phase |
| provider tab icons: empty by default, an emoji is kept, a long value is refused | `config.zig:464` | new keys |
| look phase actions (edited) | `ui/keys.zig:554` | Opt+Cmd+1 is New Window, Cmd+1 unchanged |
| an agent row is taller… (edited) | `ui/geometry.zig:187` | 66 pt row |
| title row buttons… (edited) | `ui/geometry.zig:341` | 30 pt buttons, 8 pt pad, full-screen inset 10 |
| settings round trip (existing, now covers 2 more keys) | `model/settings.zig:284` | `agent-icon-*` |

Not covered by a unit test (needs AppKit): the draw code, menus, the emoji palette and the cup menu.

## 5. Leftovers for Rohit

| Item | Action |
| --- | --- |
| `<repo>/.zig-cache/fm` (Swift line-height probe, a few MB) | `rm -rf <repo>/.zig-cache/fm` (`rm -r` is blocked for the agent) |
| `<repo>/.zig-cache/build1.log`, `test1.log`, `test2.log` | optional delete |
| Running MeowTerm | not quit; it still runs the old binary. Quit and reopen to see these changes (`zig-out/MeowTerm.app` is the new one). |

## Manual test checklist for Rohit

1. Group two tabs. Check the member rows: fill and hover start 10 pt in, the coloured line stays on the far left edge.
2. Start an agent (Claude or Kiro) in a tab. Row is taller with three lines: name, "Claude · model", "folder · Working". A thin border shows; it is brighter on the active tab. While it works, a band slides along the foot every 1.6 s. Turn on Reduce Motion: the band is still, mid-way.
3. Open two files of the same name in different folders: each shows its folder in grey after the name. Delete one on disk: its title is struck through; hover shows "Deleted on disk".
4. Hover the collapse button: "Collapse tabs to icons". Collapse the sidebar: marks sit slightly right of where they were; check they look centred.
5. Title row: folder name shows left of the cup; hover it for the full path. Buttons are 30 pt; hover fill is the solid surface colour; open Explorer and History: each keeps its hover look while open.
6. Right-click `+`: New Tab, New Board. Right-click the cup: four modes, current one checked, Turn Off. Click the cup: on in the last mode, click again: off. Hover it for the tooltip. With a timer mode: tooltip and menu item show "Xh Ym left".
7. Put the Mac under 20 percent on battery (or ask for a test build) to see the paused dot; not checked here.
8. Full screen: title row starts 10 pt from the left (no gap for the traffic lights) and slides down with the title bar.
9. Right-click a tab: Keep Open appears only on an italic preview tab; "Add Tab to Group" has New Group first (plus icon), then groups in their colours; the current Tab Icon is checked.
10. Right-click a group header: three items. Edit Group… opens the editor; click 😀: the system palette opens, pick an emoji, press Return in the field.
11. File menu: New Window (⌥⌘1) opens Welcome; New Terminal Window (⌘N) opens a plain window. Close a window, close all tabs of another, press ⇧⌘T: tabs come back first, then the closed window.
12. Settings, Agents page, "Default icon": type an emoji for Claude; its agent tabs show it instead of the logo (strip and sidebar). Clear it: the logo returns.

Not checked: any rendering, the paused dot, the strip-mode label position, the 😀 palette landing in the field, the Dock menu text.
