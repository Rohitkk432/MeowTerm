# Fix round O: E2E failures and visible Kore differences

Date: 2026-12-02. Source: `docs/E2E-REPORT.md` sections 4, 5 and 7. Nothing is committed.

## Status

| Step | State |
| --- | --- |
| `zig build` (normal app, not `-Dtest-mode`) | Passes |
| `zig build test` (unit tests) | Not run yet, waiting on Rohit (changed by Rohit mid-round). New and changed tests are listed below and have not been compiled by the test step. |
| `scripts/e2e/run.sh` | Not run yet, waiting on Rohit |
| Quit of the running MeowTerm | Not needed: `application id "dev.rohit.meowterm" is running` answered `false` before the launch |
| Launch for Rohit | `zig-out/MeowTerm.app` opened once with `open`; no screenshots, no input, no test commands sent |

## Per item

| # | Item | Cause found | Change | Files |
| --- | --- | --- | --- | --- |
| 1 | History panel shows no rows | The view class `MTHistoryView` was defined without the `mt_ptr` instance variable. `setInstanceVariable("mt_ptr")` did nothing, so `uiOf` always returned null: `drawRect:` returned before drawing (only the search field subview showed) and `mouseDown:` ignored every click. The scan was fine: the panel was already sized for the five fixture rows. | Class now declares `mt_ptr`. | `src/ui/historyui.zig` |
| 2 | TIT-07 / HIS-01: clock click does not open the panel | Title-row arithmetic checked: `titleButtonX` / `titleButtonAt` / `sync` agree with the drawing in a folder window. The TIT-07 evidence points to item 3's cause: `Cmd+W` sent to Settings closed or asked to close a terminal pane, and the "Close this terminal?" dialog that followed swallows the next click (a dialog's scrim cancels it and does not pass it on). HIS-01 has no such step before it, so it is not proven. | Fixed the stray `Cmd+W` (item 3). Added evidence for the next run: `test.click` now replies with the class of the view it hit and the overlay open before it, and the suite writes every click reply to `docs/e2e/latest/clicks.log`. | `src/testexec.zig`, `scripts/e2e/lib.sh` |
| 3 | EXP-01: `Cmd+Shift+E` through the key path | The chord was fine. `SET-*` ended with `Cmd+W` aimed at Settings; Settings had no key handling, so the main menu's Close ran on `window.current()`, which skips windows MeowTerm does not own and picked a terminal window. A busy shell then showed "Close this terminal?" (visible in `EXP-01-explorer.png`), and the open dialog took the explorer chord. | `Cmd+W` in Settings and Welcome now closes that window: their root views answer `performKeyEquivalent:` (`u.closeOnCmdW`, key code 13, Command only). | `src/objc_util.zig`, `src/ui/settings.zig`, `src/ui/welcome.zig` |
| 4 | SID-10: hover close mark | The mark's hit rect is right: `closeHitX(220, 199)` is the mark centre (220 - 6 - 15), the drawing uses the same numbers. A shell counts as running in the test home ("an idle shell counts as running", `splits.sh`), so the close asks first, as Kore does; the suite never answered the dialog. | Suite: clicks the mark at `sidebar_w - 6 - 15` from state, answers a confirm dialog with Close when one shows, and names the overlay in its failure text. No app change. | `scripts/e2e/areas/sidebar.sh` |
| 5 | HIS-04: expand icon name | No accessibility children. | `MTHistoryView` is an AX group with children: the well's icon buttons, named with Kore's `.help` texts (HistoryPanel.swift 172-226; the folder scope is MeowTerm's own), Press runs the click action (`hist:<i>`); and the rows on screen as static text with their titles. Suite: new HIS-01b checks two fixture titles in the panel; HIS-04 opens the modal by clicking `^View details` and checks the modal width. | `src/ui/historyui.zig`, `scripts/e2e/areas/history.sh` |
| 6a | Welcome height | Kore keeps a 28 pt title bar above its content; MeowTerm draws under a transparent one. Body line is 16 pt (Chrome.body), "Recent" to the rows is `Space.xxs + Space.xs`. | `titlebar = 28` added to the top and the height; `line_h` 16; `recent_head_gap` 6. One row: 386 pt (Kore 388; the 2 pt left is in Kore's measured bottom margin, not in its code). | `src/look.zig`, `src/model/recents.zig` |
| 6b | Welcome background | Kore's WelcomeView sets no background. | Fills with `NSColor.windowBackgroundColor` and no longer sets the theme colour on the window. | `src/ui/welcome.zig` |
| 6c | Welcome recent row | Kore code: `hoverFill(lit, Theme.Row.selected(.window))`, name `Chrome.bodyMedium`, parent path `abbreviatedPath`. MeowTerm already matched all three. The Kore capture shows the row filled because it was lit; the full path in the MeowTerm capture is because the test home's `HOME` is not the folder's home. | No change. | |
| 6d | Welcome mark and title | Kore `BrandMark(height: 56)` is the glyph cropped to its bounds, no tile. Title: Kore `Chrome.display` is 30 semibold, the same as MeowTerm (measured cap heights 22 pt in both captures; the word is longer). | Draws `MeowTerm-logo.svg` scaled so the cat glyph (y 110 to 850 of 1024) spans 56 pt; the app icon is the fallback. Title unchanged. | `src/ui/welcome.zig`, `src/look.zig` |
| 6e | Welcome button | Kore's button is 136 pt: symbol advance 16 and `Label` gap 10. | `button_icon_box` 16, `button_icon_gap` `space.lg` (10). | `src/look.zig`, `src/model/recents.zig`, `src/ui/welcome.zig` |
| 6f | Settings selected page | Kore uses a sidebar `List`: system accent selection. | Selected row filled with `controlAccentColor`, white symbol and text. | `src/ui/settings.zig` |
| 6g | Settings title | Kore's title is centred in the title bar, small. | System title hidden; a label in `titleBarFontOfSize:` sits centred in the title bar at its own width (never over the traffic lights). | `src/ui/settings.zig` |
| 6h | Restore Defaults label | Kore: `Label` (symbol and text together), `Chrome.label` 12, full-width frame. | `NSImageLeft` (symbol and title centred as one), 12 pt font. | `src/ui/settings.zig` |
| 6i | Theme count 1,076 vs 819 | Kore lists Kore's own theme plus the union of `~/.config/ghostty/themes` (256 files) and Ghostty.app's themes (819): 1 + 256 + 819 = 1,076. MeowTerm reads the same two folders, but the E2E run points the user folder at the test directory (empty), so it showed 819. In the real app it lists 1,075; the one left is Kore's own built-in theme, which MeowTerm does not have. | Hidden files are skipped, as in Kore. No fake entry added. | `src/ui/themes.zig` |
| 6j | Settings page list | Kore's Agent Tabs maps to MeowTerm's Agents page; New Chats is chat. | No change. | |

## Tests

New or changed, not yet run (waiting on Rohit):

- `src/agent/listing.zig`: "E2E fixture chats list: compact claude lines with a string prompt, kiro times in milliseconds".
- `src/tests.zig`: "history view class declares the mt_ptr instance variable".
- `src/model/recents.zig`: Welcome layout test updated (mark at 76, one row 386, button 50 + label, 16 pt line).

Last known count before this round: see the previous report; no new count until `zig build test` runs.

## What is left

- HIS-01 cause is not proven. The next E2E run's `clicks.log` names the view the clock click hit and what was open over the window.
- Welcome is 2 pt shorter than Kore's capture with one row.
- Theme count is one under Kore's (Kore's own theme).
- Delete `zig-out-e2e` after the next E2E run, as before.

## Hand check

1. Open Settings (Opt+Cmd+,), press Cmd+W: Settings closes and no terminal asks to close.
2. In Settings: the selected page is the blue accent with white text; "Settings" is centred in the title bar; Restore Defaults shows the arrow and the label together in the middle.
3. Appearance page: the search reads "Search 1075 themes" with your `~/.config/ghostty/themes` in place.
4. Open the History panel with the clock in a folder window: rows show, hovering a row shows pencil, star and archive; the expand icon opens the larger window.
5. Opt+Cmd+1 (Welcome): near-black background, the cat without its tile, about 388 pt tall with one recent folder, the button a little wider; hover a recent row: it fills, the name is bold, the parent shows as `~` for a folder in your home.
6. Close a tab with the hover close mark: it closes, or asks first when a process runs.

Not checked: nothing was seen on screen; unit tests and the E2E suite have not run.
