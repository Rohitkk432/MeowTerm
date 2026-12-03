# Fix round D: PARITY-AUDIT-2 WP1, WP2, WP3, WP10, WP11

2026-12-02. Code only, then `zig build` and `zig build test`. Nothing was launched, screenshotted, committed or sent input. No sub-agents. Paths are relative to `<repo>/src`; line numbers are as of this round.

## 1. Result

| Check | Result |
| --- | --- |
| `zig build` | passes |
| `zig build test` | **336 of 336 passed** (330 before; 6 new tests) |
| Seen on screen | nothing; every row below is a code match |

New tests: `ui/theme.zig` (syntax roles from ANSI), `model/statusrow.zig` (2: layout and hit, encoding names), `model/editbuf.zig` (`reindent`), `ui/geometry.zig` (panel header and list; replaces the old panel test, net +1), `model/panes.zig` (`mergeSection`).

## 2. Rows closed

### WP1 File view look

| ID | What | Where |
| --- | --- | --- |
| N3 | Status row right aligned in an HStack of spacing `xl`; items secondary, hover chip (`surface` at 60 %) and text steps to `text`; "(n selected)"; Go to Line, Indentation (2, 4, 8 spaces, tabs, Convert Indentation to Spaces or Tabs), Line endings (LF, CRLF), Language menus in the custom overlay menu; "Read-only" mark; "Modified" text removed (Kore has none) | `ui/fileview.zig:1361` (draw), `:2730-2850` (`statusText`, `statusPlace`, `statusMenu`, `statusPicked`, `convertIndent`), `model/statusrow.zig` (layout, hit, tests) |
| N3 | Convert Indentation is one edit through the text view (one undo), width kept, 4 for tabs | `ui/fileview.zig:2827`, `model/editbuf.zig` `reindent` |
| N4 | Real encoding name (`UTF-8`, `UTF-8 with BOM`, `UTF-16`, `Western (ISO 8859-1)`) | `model/statusrow.zig` `encodingName` |
| N5 | Code font follows the `font-family` setting in the editor and the renderers (Menlo when unset, system mono when gone); Settings note reads as Kore's | `ui/render/common.zig:34` `monoFont`, `ui/fileview.zig:214`, `ui/settings.zig` (Code font row) |
| N6 | Crumb tooltips "Files beside X" and "Files in X" (also the status items' tooltips: Go to Line (⌃G), Indentation, Line endings, Language). `crumbClick` now shares `crumbAt` | `ui/fileview.zig:2862` `crumbAt`, `:2884` `viewTip` |
| N7 | Syntax colours from the theme's roles: keyword ANSI 5, type 6, string 2, number 3, comment readable at 0.42 / 3.0 | `ui/theme.zig` (`Palette` fields, `derive`), `ui/fileview.zig:219` `kindColor` |
| N10 | Unsaved dot on the Explorer button: 6 pt secondary on a 9 pt ground cut-out, 1.5 in from the corner | `ui/titlerow.zig:141`, `model/workspace.zig:507` `hasUnsaved` |
| N31 | Warning colour is the theme's ANSI 3 (the notice point and the paused cup) | `ui/theme.zig` `warning`, `ui/fileview.zig` notice, `ui/titlerow.zig` |

### WP2 Terminal panel look (N14, X4, R3)

| What | Where |
| --- | --- |
| Header after Kore: "Terminal" label, title (middle cut) with pencil, "Exited", then plus, maximise (`arrow.up.left.and.arrow.down.right` / `arrow.down.right.and.arrow.up.left`), hide (`chevron.down`), a 1 x 18 rule, trash in danger on hover; 28 pt icon buttons with `toolHover` fill; the old terminal glyph and header rule are gone | `ui/geometry.zig:337` `panelHeader`, `ui/panel.zig:357` `drawRect`, `look.zig` (`panel.button` 28) |
| List only from two shells on; terminal inset 16 at the sides, 6 under the header, 4 at the bottom; list rows 28 tall, 2 apart, selected row `surface` | `ui/geometry.zig:384` `panelTerm`, `:394` `panelRowRect`, `ui/panel.zig` `layoutColumn`, `look.zig` (`panel.row_h` 30) |
| Tooltips: "New terminal (⌃⇧`)", "Maximize terminal" / "Restore terminal size", "Hide terminal (⌃`)", "Close terminal", "Rename terminal", title, row title | `ui/panel.zig:470` `tooltipFor` |
| Inline rename in the header where the title is (name field up to 300 wide, no pencil while open); dialog only when the header has no room | `ui/panel.zig` `renameActive` |
| Right-click menu on the title and on rows: Rename…, Use Default Name (only with a custom name) | `ui/panel.zig:292` `showShellMenu`, `:456` `rightMouseDown` |
| Per-row close mark on the hovered and the selected row, hover fill on the mark | `ui/panel.zig` `drawRect`, `hitAt` |
| "Exited" tertiary beside the pencil while the shell's process has ended and the entry is still there | `ui/panel.zig` `hasExited` |
| Sash: 6 pt strip, hairline in the middle, accent line (60 %) under the pointer, double click gives back the automatic height | `ui/panel.zig` `mouseMoved`, `mouseDown`, `look.zig` (`panel.sash_grab` 6) |

### WP3 Menus and keys

| ID | What | Where |
| --- | --- | --- |
| N1, T1 | View > Vertical Tabs toggle, checked while on, first item of View | `app.zig:383`, `:234-260` (`toggleVerticalTabs`, `validateItem`) |
| N2, K1 | App menu: Stay Awake (⌥⌘A, checked while on) and a Stay Awake Mode submenu (While Agents Work, Always, For 1 Hour, For 4 Hours, current one checked); the old Agent menu item moved here | `app.zig:320-323`, `:234-260` |
| N18 | Board section menu: Merge Into (other sections by name; the tiles go under the target's in a column weighted by tile count, a lone empty slot is dropped, undo through the board history) | `ui/boardui.zig:592-609`, `model/panes.zig:470` `mergeSection`, `model/workspace.zig:604` |
| N19, N20 | Board tile menu: Split Right and Split Down with `rectangle.split.2x1` / `rectangle.split.1x2` and MeowTerm's keys (⌥⌘\ and ⇧⌥⌘\), Chip, Card, Full with the current one checked, "Remove from <board name>" | `ui/boardui.zig:639-660` |
| N23 | Trash dialog: "Are you sure you want to delete “name”?" / "You can restore it from the Trash."; Open and Open with Default App are hidden on folders | `ui/explorer.zig:1051` and `:1255` |
| N24 | Tab menu by kind: Icon, Colour and Attach only on terminal and agent tabs; Rename disabled on a file tab | `ui/sidebar.zig:861-888` |

### WP10 Welcome and window details

| ID | What | Where |
| --- | --- | --- |
| N17 | Title semibold (new `Face.semibold`, weight 0.3) | `ui/welcome.zig:80`, `ui/draw.zig:82` |
| N17 | Recent row tooltip is the full path | `ui/welcome.zig:218` `tooltipFor` |
| N17 (extra) | Recent rows after Kore's `RecentRow`: 380 wide, the parent folder right aligned with `~` for home and cut at the head, "Recent" label inset 10 | `ui/welcome.zig` (`rowRect`, `drawRect`, `abbreviated`) |
| N32, N33 | Checked, no change needed: Welcome (`ui/welcome.zig` style mask 1, 2, 4, 1<<15, fitted to its content) and Settings (`ui/settings.zig:790` mask 1, 2, 4, title "Settings") are not resizable and content sized, as Kore's `.windowResizability(.contentSize)` | read only |

### WP11 Small look leftovers

| ID | What | Where |
| --- | --- | --- |
| N16 | A file deleted on disk: struck through and in the danger colour (`Theme.Git.deleted`), in the sidebar and in the strip | `ui/sidebar.zig:499`, `ui/tabstrip.zig` |
| A17 | Provider emoji and tab icon show only while the agent is idle; while it works the provider logo stands in for Kore's spinner | `ui/sidebar.zig:351-355` (`drawTabMark`), `ui/tabstrip.zig` |
| A10 | Activity underline is a real linear gradient (clear, tint, clear) in a capsule band inside a capsule | `ui/draw.zig:112` |
| tokens | Removed from `look.zig`: `xxl`, `group_count`, `search_radius`, `emoji_field`, `pad_h` (no Kore consumer found, no MeowTerm reader) | `look.zig` |

## 3. Rows left, and why

| Row | Why |
| --- | --- |
| Working spinner (A17, second half) | No rotating arc is drawn; the provider logo stands in while an agent works. Kore draws a system spinner tinted by the provider. `shortcut:` comment in `ui/sidebar.zig` |
| Rename on a board tab | Kept enabled. Kore disables Rename for non-chat tabs, but MeowTerm's tab menu is the only way to rename a board |
| Tile menu keys | Shows ⌥⌘\ and ⇧⌥⌘\ (MeowTerm's keys, audit section 7), not Kore's ⌘\ and ⌘⇧\ |
| "Exited" in the panel | MeowTerm removes a shell whose process ended by itself (X2), so the label shows only for the moment before the removal |
| Panel read-only output entries | N15, by design |
| Selected-focused 16 percent in the sidebar, dimmed alphas | In the audit's WP11 title but not in the task list; not done |
| Status row for rendered files | Unchanged (size line); only text files get the new row |
| Go to Line… in the status menu | Opens the existing prompt; Quick Open `:` mode is WP6 |
| Panel list scrolling | Rows past the panel's height are clipped as before; Kore scrolls |

## 4. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshots (rule) |
| Menu checkmarks | `validateMenuItem:` on the app delegate sets them; unseen |
| Terminal inset | the surface frame arithmetic is tested; the resize of a live Ghostty surface is not |
| Code font on open files | applies to files opened after a change, as Kore's "Redraw everything" note says |
| Status row under zoom | `statusPlace` uses `look.z`; unseen |
| Merge Into on a live board | the model is tested; the layout after the merge is unseen |

## 5. Manual test checklist

1. Open a Swift or Zig file. The status row sits at the right edge in secondary grey. Select text: "(n selected)" appears.
2. Click "Ln, Col": a menu with Go to Line…. Click the indentation item: pick Spaces: 2, then Convert Indentation to Tabs; Cmd+Z undoes it in one step.
3. Click the line ending item: LF, CRLF. The tab shows a dirty dot after a change. Click the language item and pick another language: colours change.
4. Hover the path row: "Files beside <file>" on the last part, "Files in <folder>" on the others. Hover the status items for their tooltips.
5. Compare keyword, type, string, number and comment colours with the terminal's ANSI magenta, cyan, green, yellow in the same theme.
6. Edit a file without saving: the Explorer button in the title row shows a dot at its top right corner. Save: it goes.
7. Settings > Fonts > Code font: pick a family, open a file: the editor uses it.
8. Terminal panel (Ctrl+`): the header reads "Terminal", title, pencil; plus, maximise, hide, rule, trash at the right. Hover each: tooltip and fill; the trash turns red. With one shell there is no list; add a second: the list appears at the right.
9. Click the pencil: the name field replaces the title; Return commits, Esc cancels. Right-click the title or a row: Rename…, and Use Default Name after a rename. Hover a row: the x mark shows.
10. Move the pointer to the panel's top edge: the line turns accent and the cursor is the up-down arrow. Double click it: the panel returns to its default height.
11. View menu: Vertical Tabs is first and checked; toggle it. MeowTerm menu: Stay Awake with a check while on, Stay Awake Mode with the current mode checked.
12. Board: open a section's menu: Merge Into lists the other sections; merge two sections that hold terminals and check Cmd+Z. Tile menu: split glyphs and keys, Chip, Card, Full (current checked), "Remove from <board name>".
13. Explorer: right-click a folder: no Open items. Move to Trash on a file: "Are you sure you want to delete “name”?".
14. Right-click a terminal tab: Rename, Icon, Colour, Attach. On a file tab: Rename greyed, no Icon, Colour, Attach.
15. Welcome (Opt+Cmd+1): the title is semibold; recent rows show the parent folder at the right with `~`; hover a row for the full path.
16. Delete an open file in Finder: its tab title is struck through and red in the sidebar and in the strip.
17. While an agent works, its tab shows the provider logo, not the emoji; when it idles the emoji returns. The row's underline is a soft gradient.

## 6. Leftovers for Rohit

The scratch files of this round (`docs/_fixd_helpers.txt`, `docs/_panel_*.txt`, the test log) were removed with single-file `rm`. Older logs from earlier rounds remain in `.zig-cache/`: `build1.log buildB1.log buildB2.log buildB3.log buildB4.log buildC1.log test1.log test2.log testB1.log testB2.log testB3.log testC1.log`. Delete them with `rm <repo>/.zig-cache/*.log`.

Skipped or not checked: everything rendered (no launch allowed); the working spinner stays a logo stand-in. Risk: `validateMenuItem:` is new on the app delegate, so every item that targets the delegate is now validated; it returns true for all.
