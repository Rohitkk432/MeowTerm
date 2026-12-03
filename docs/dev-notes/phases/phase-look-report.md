# MeowTerm look phase report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: KORE-LOOK 3.4 (look diff), 4.1 (icons), 2 (settings window), R4 (whole-UI zoom), 1.2 (missed features M1 to M22), plus Rohit's three additions: exact Kore tab rows, 1 px separators, every non-agent settings page with a default folder.

## How the work was done

- MeowTerm was not launched, quit or opened. No screenshot, no synthetic input, no `scripts/phase*-check.sh`. Only `zig build` and `zig build test` ran.
- `zig build test`: 108 of 108 pass. `zig build`: compiles, signs `zig-out/MeowTerm.app` (`codesign -v` passes).
- Your running MeowTerm: `scripts/bundle.sh` now builds and signs the bundle in `/tmp`, then moves each file into `zig-out/MeowTerm.app` (a move gives the executable a new file). The old `cp` rewrote the running executable in place, which can kill a signed process. I did not check that your running copy survived; it was not touched on purpose.
- The AppKit code (every view, the settings window, the popover, the Welcome window) is compiled only. Nothing was seen on screen.

## Rohit's additions

| Addition | What I did | Source |
| --- | --- | --- |
| 1. Tab rows exactly like Kore | Re-read `WorkspaceView.swift` (TabItem, TabMark, VerticalTabs) and `Metrics.swift`. The numbers I had matched, with these corrections: the `terminal` mark is `Chrome.body` (13, was 12) in a 14 box (`Size.logoTab`); an emoji mark is 16 wide (`logoTab + 2`) and shifts the name by 2; name x = 12 + mark + 8. Row 30, gap 4, list padding 6, radius 8, name 13 regular, close `xmark` 9 bold in an 18 box, group header 24 (padding 8, spacing 6, chevron 12 in 10). All in `look.zig` `sidebar`. | `look.zig`, `ui/sidebar.zig` |
| 1 (finding) | Kore's sizes at 100% are the ones used. Your Kore preferences show `zoomByDisplay` 1.2 and 1.3 on two displays (dev.kore.Kore has `zoom` 1.0), so if Kore looks larger it runs at 120 to 130% there. MeowTerm starts at 100%: press Cmd+= twice (120%) to compare. Your Kore sidebar width is 250; MeowTerm's default stays 220 (Kore's default). Set it in Settings, Tabs. | Preferences read with plistlib |
| 2. 1 px separators | One constant `stroke.hairline = 1` point (the same as Kore's `Stroke.hairline`). Sidebar edge: `NSSplitView` subclass returns divider thickness 1 and the foreground colour at 9%. Pane splits: `look.split.gap` is 1, the divider overlay is now drawn with a 1 point line (22% foreground) in the middle of a 7 point wide invisible grab area. Settings: card border and row separators are 1. No separators exist between sidebar rows (Kore has none). "1 px" is read as 1 point (2 device pixels on Retina). To get 0.5 point lines, change `stroke.hairline`. | `ui/window.zig`, `look.zig` |
| 3. Every non-agent settings page | Pages: Appearance, Tabs, Windows, Terminal panel, Text, Notifications, Shortcuts, About, and an Agents page that only says "Not built yet" (the place is kept). Default folder: key `default-folder`, `~` allowed, Choose… folder picker and a clear button, on the Windows page. New windows and new tabs start there, and it wins over "New tab starts in: same folder". A folder window (R1) keeps its own folder. A path that no longer exists is ignored. Set it to `~/Developer` yourself (I did not write your config). | `model/settings.zig`, `ui/settings.zig`, `ghostty/runtime.zig` `defaultFolder` |

## Built

| Scope | Where |
| --- | --- |
| 3.4 rows 1 to 46 through `look.zig`: collapsed width 52, row pitch 34, header 24, top bar 32, radius 8, active fill `surface`, hover `surface` at 50%, regular names, mark x 12, symbol close mark with 24 hit, symbol chevrons, group name 12 regular in the group colour, count 12, group close always shown, window 880 x 760, hidden title bar and 40 pt title row, group line 2 wide, Kore's 12 emoji presets, 85% drag row with no dim, drop line a 1.5 capsule in the gap, dashed 10% wash on the group target, three haptic patterns, 1 pt divider, tooltips, 6 pt badge, `tab-numbering` default off (the `terminal` symbol is the mark). Decisions taken as "one-to-one": rows 7, 13, 22, 27, 28. Row 34 (NSMenu kept for tabs), 40 (system buttons). | `look.zig`, `ui/geometry.zig`, `ui/sidebar.zig`, `ui/window.zig`, `ui/draw.zig` |
| Geometry for rows of two heights (header 24, tab 30), hit testing, close hit, collapse button hit | `ui/geometry.zig` |
| Icons (4.1) for the non-chat UI: `terminal`, `xmark`, `chevron.right/down`, `sidebar.left`, `plus`, `gearshape`, `checkmark`, `circle.fill`, `checkmark.circle`, `arrow.counterclockwise`, `folder`, settings page symbols, `xmark.circle.fill` | `ui/draw.zig` `symbolAt` and callers |
| Settings window 900 x 620, not resizable, 200 wide page list, Save bar (dot, status, Revert, Save with Cmd+S), Restore Defaults with Kore's alert wording, cards (radius 12, hairline), rows with switches, sliders, popups, folder picker, font popup of installed fixed-pitch families, sample card, Groups card, Shortcuts list with source of each binding and "Open Keyboard Settings…", About with the logo | `ui/settings.zig`, `model/settings.zig` |
| Theme picker is now the Appearance page (title, Current card with six role swatches, search, grid, tooltips with theme and role names, "Use Ghostty's theme") | `ui/themes.zig` |
| Cmd+, and Opt+Cmd+, open Settings (menu: MeowTerm, Settings…). The old Themes… window is gone. | `ui/keys.zig`, `app.zig` |
| R4 zoom per display: 60 to 250% in steps of 10, saved per display in `zoom.json`, follows the key window's display, Cmd+=, Cmd++, Cmd+-, Cmd+0 (these replace Ghostty's own font keys), View menu items, Text size slider. The terminal font is your `font-size` times the zoom (written to `overrides.conf`). Scaled by the zoom: sidebar rows, headers, fonts, symbols, title row, collapsed width, hit areas. | `model/zoom.zig`, `ui/zoom.zig`, `ghostty/runtime.zig` |
| Config keys added: `sidebar-collapsed`, `notify-finished-sound`, `notify-finished-bounce`, `notify-alert-sound`, `notify-alert-bounce` (the old `notify-sound` and `notify-dock-bounce` set both), `welcome-at-launch`, `font-family`, `default-folder`. Defaults: sounds none, bounces off (Kore's), `tab-numbering` false. | `config.zig`, `notify.zig` |
| M1, M2, M4 title row and hidden title bar, plus and cog at the right, drag and double-click zoom on empty space | `ui/titlerow.zig` |
| M6 group popover (name, 8 swatches with ring, emoji icon, New tab, Ungroup, Close group) on right-click of a header | `ui/grouppop.zig` |
| M9 tooltips (rows, close, collapse, title row buttons, theme cards, role swatches) | sidebar, titlerow, themes |
| M10 three haptic patterns | `ui/sidebar.zig` |
| M12 24 point close hit | `ui/geometry.zig` |
| M13 Dock menu: New Window, Welcome Window | `app.zig` |
| M15, M16 Restore Defaults and Save bar | `ui/settings.zig` |
| M17 zoom (see R4) | above |
| M18 tooltips on theme cards and swatches | `ui/themes.zig` |
| M19, R2 Welcome window (mark, name, Open Folder…, 5 recents, Up, Down, Return), File menu item, `welcome-at-launch` | `ui/welcome.zig` |
| M20 logo in About (SVG from the bundle, app icon as fallback) | `ui/settings.zig`, `scripts/bundle.sh` |
| M14, M22 were already built | |

## Unit tests (`zig build test`, 108 pass)

| Logic | Tests |
| --- | --- |
| Look token values against KORE-LOOK (3.4 rows, settings and Welcome sizes, 1 pt lines, `z()` scaling) | `look.zig` |
| Row pitch 34 and 28, hit testing with mixed heights, gap belongs to no row, close hit 24 wide, collapse button, scroll limit, title row buttons, scaling | `ui/geometry.zig` |
| Zoom: steps on the 0.1 grid, clamp 0.6 to 2.5, percent, terminal font size, per-display store, damaged file | `model/zoom.zig` |
| Settings model: every control default equals the config default, every value a control can write parses with no diagnostic and reads back, slider snapping and the panel height rule, popup index, Restore Defaults keeps theme, bindings and comments, page list, rows per page | `model/settings.zig` |
| Config: new keys, `default-folder` validation and `~` expansion, defaults | `config.zig` |
| Keys: new actions and default keys, Cmd++, shortcut text order ⌃⌥⇧⌘ | `ui/keys.zig` |
| Welcome: arrow keys stop at the ends, window height grows to five rows | `model/recents.zig` |

Not covered by a unit test (AppKit only): every drawing routine, the settings window controls, the popover, the Welcome window, tooltips, haptics, the title row, the Dock menu.

## Manual test checklist

First quit MeowTerm and relaunch it (`open zig-out/MeowTerm.app`) to see the new build.

1. Sidebar rows: tab row 30 high, 4 apart, `terminal` symbol, 13 pt regular name, active row filled with the `surface` colour, hover lighter. Press Cmd+= twice and compare with Kore at the same zoom.
2. Close mark: an `xmark` symbol on the active row and on hover; click it closes the tab; the hit area is wider than the glyph.
3. Groups: header 24 high with `chevron`, dot or emoji, name in the group colour, count, always-visible `xmark`. Members indented 10 with a 2 pt line.
4. Right-click a group header: the popover opens (name, swatches, icon, New tab, Ungroup, Close group). Each works. Right-click a tab: the menu is unchanged.
5. Drag a tab: the dragged row follows at 85% and the place is not dimmed; a capsule line shows in the gap; hold 300 ms on a tab's middle: a dashed outline with a light wash and a second haptic.
6. Collapse button (`sidebar.left`) at the top left of the sidebar: width becomes 52, marks only, no close marks. Tooltips show on rows, close, collapse.
7. Window: opens 880 x 760, no title text, title row 40 high with `plus` and the cog at the right. Drag by the empty row; double-click zooms. The cog opens Settings; `plus` makes a tab.
8. Lines: sidebar edge 1 pt; split a pane (Cmd+D in Ghostty or your key): a 1 pt line, and dragging still grabs from a few points each side.
9. Settings: Cmd+, and Opt+Cmd+, open it, 900 x 620, cannot be resized. Click each of the nine pages in the list.
10. Appearance: pick a theme, it previews, the bar says "Previewing X: not saved" with the dot; Revert and Save work; hover a card shows its name and a swatch shows its role; "Use Ghostty's theme" removes your saved theme; closing without Save reverts.
11. Tabs: switches and sliders write the config at once (check `~/.config/meowterm/config`): Show sidebar, Sidebar width (writes on release), Icons only, Sidebar colours, Tab title, New tab position, New tab starts in, Number tabs, Confirm before closing, Reopen tabs. Width and Icons only are greyed with the sidebar off. The Groups card shows two text rows.
12. Windows: Window per folder, Welcome window at launch, Default folder. Choose… `~/Developer`; then Cmd+T and Cmd+N start in `~/Developer` (not in a folder window, which keeps its own folder). The x button clears it.
13. Terminal panel: Show in new windows, Default height (0 or 120 and up).
14. Text: Text size slider (60 to 250%) changes the sidebar and the terminal font; Cmd+0 resets; move a window to another display and the level follows. Code font popup changes the terminal font at once; the sample follows.
15. Notifications: two cards; picking a sound plays it; the bounce switches. Test with a background tab `printf '\a'` and a finished command.
16. Shortcuts: every binding with ⌃⌥⇧⌘ order and "MeowTerm default" or "MeowTerm config"; Open Keyboard Settings… opens System Settings.
17. About shows the logo (or the app icon) and the version. Agents shows "Not built yet".
18. Restore Defaults (bottom of the list): the alert text appears; confirming resets the keys above, zoom to 100%, keeps theme and keybinds.
19. File, Welcome Window (and the Dock icon menu): Up, Down, Return open a recent folder. With `welcome-at-launch = true` it shows at launch.

## Not built

| Item | Why |
| --- | --- |
| M3 full-screen title row shift | The row stays at the top; the macOS bar overlays it in full screen. |
| M5, R7 horizontal tab strip | Optional in KORE-LOOK; the vertical sidebar is the stated goal. |
| M7, M8 Kore's own context menu and corner marks | Tabs keep `NSMenu` (3.4 row 34). |
| M11 Reduce Motion and row fade | Rows do not animate. |
| M21, R5 file tabs, explorer, editor; R6 boards; R8 group image from file or link | Later phases. |
| Zoom for the bottom panel, the Welcome window and the Settings window | They keep 100% sizes; the sidebar, title row and terminal zoom. |
| Settings: "Vertical tabs" switch, "Relaunch" button | Only the vertical sidebar exists; changes apply live. |
| Agent pages (Agent Tabs, New Chats, chat Text controls, launch buttons, history, agent bar) | Separate task; the Agents page is a placeholder. |
| `meow tab new` does not use the default folder | Only windows and tabs made by the app do. |
| Theme-pair (light and dark) picker | Config line only. |

## Not checked

- Everything on screen: sizes against Kore, symbol weights, the 1 pt lines, popover placement, settings layout and scrolling, tooltips, the title row inside the traffic lights, the Welcome window, whether SVG logo loads.
- Whether `ghostty_config_get` returns `font-size` as read here (the zoomed font uses it), and whether Cmd+= reaches MeowTerm before Ghostty's own binding.
- `NSImage` SVG loading on your macOS version.
- That your running MeowTerm survived the build.

## Leftovers for Rohit

- `rm -r` is blocked. Still present: `<scratch>/meowterm-selftest`, `<scratch>/p3run1.log` to `p3run4.log`, `<scratch>/p3_selftest_tail.zig`, the stale `docs/evidence/phase3-*` and `p3-*.png`, and `~/Desktop/rig`.
- `scripts/phase1-check.sh`, `phase2-check.sh`, `phase3-check.sh` and `src/selftest.zig` still exist and move the cursor. They were not run (selftest only got its call signatures updated to compile).
- New files this phase: `src/ui/settings.zig`, `titlerow.zig`, `welcome.zig`, `grouppop.zig`, `zoom.zig`, `src/model/settings.zig`, `zoom.zig`. A new state file appears at run time: `~/Library/Application Support/MeowTerm/zoom.json` and `overrides.conf`.
