# E2E report

Run of 2026-12-02 (about 5.5 minutes for the whole suite). Spec: `docs/E2E-SPEC.md`. Raw results and screenshots: `docs/e2e/latest/` (ignored by git; only the latest run is kept).

## 1. How to run it

```
scripts/e2e/run.sh              # everything
scripts/e2e/run.sh sidebar fileview   # named areas only
```

It builds once with `zig build -Dtest-mode --prefix zig-out-e2e`, wipes and refills `<scratch>/meowterm-e2e`, starts the test app with `open -g -n`, runs the areas, quits the app by its pid, captures Kore, writes `docs/e2e/latest/summary.md`, then deletes `zig-out-e2e`. Exit codes: 0 all pass, 1 a check failed, 2 setup failed, 3 focus was taken, 4 less than 8 GB free. Needs `python3`, `jq`, `swiftc` (once, for the window list helper) and Screen Recording permission for `screencapture -l`.

## 2. Totals

| Result | Count |
| --- | --- |
| PASS | 69 |
| FAIL | 4 |
| SKIP | 1 |

Unit tests: `zig build test` passes. The last count I read was 429; two tests were added after it (menu commands, recents). The test-mode parser has seven tests in `src/testcmd.zig`. The server test "refused a connection" printed a failure on two first runs after a source change and passed on the rerun; it is older than this work and I did not chase it.

## 3. Result per check

| ID | Area | Result | Check | Screenshots | Detail |
| --- | --- | --- | --- | --- | --- |
| WEL-01 | welcome | PASS | Welcome window opens with Opt+Cmd+1 and lists recent folders | shots/WEL-01-welcome.png |  |
| WEL-02 | welcome | PASS | Welcome: the mark, title, subtitle and button are present | shots/WEL-02-welcome-again.png |  |
| WEL-03 | welcome | PASS | Welcome: Down then Return opens the first recent folder | shots/WEL-03-welcome-selected.png |  |
| SID-01 | sidebar | PASS | Sidebar: one tab row, selected, 220 wide | shots/SID-01-initial.png |  |
| SID-02 | sidebar | PASS | Cmd+T adds a tab and selects it | shots/SID-02-two-tabs.png |  |
| SID-03 | sidebar | PASS | Click the first tab row selects it |  |  |
| SID-04 | sidebar | PASS | Right-click a tab opens the drawn menu inside the window | shots/SID-04-tab-menu.png |  |
| SID-05 | sidebar | PASS | Escape closes the menu |  |  |
| SID-06 | sidebar | PASS | Double-click a row edits its name in the row, Return commits | shots/SID-06-rename-field.png, shots/SID-06b-renamed.png |  |
| SID-07 | sidebar | PASS | Tab menu: Add Tab to Group, New Group makes a group header | shots/SID-07a-menu-items.png, shots/SID-07b-group-submenu.png, shots/SID-07c-group.png |  |
| SID-09 | sidebar | PASS | Sidebar toggle (Cmd+backslash) hides and shows it | shots/SID-09-hidden.png |  |
| SID-10 | sidebar | FAIL | Close mark on a hovered tab closes it | shots/SID-10-hover.png | expected 1 tab after the close mark;  |
| TIT-01 | titlerow | PASS | Title row: five buttons with 30 pt frames, 40 pt row | shots/TIT-01-row.png |  |
| TIT-02 | titlerow | PASS | Hover on the cog shows a tooltip drawn in the window | shots/TIT-02-tooltip.png |  |
| TIT-03 | titlerow | PASS | Plus button adds a tab |  |  |
| TIT-04 | titlerow | PASS | Right-click on plus opens its menu | shots/TIT-04-plus-menu.png |  |
| TIT-05 | titlerow | PASS | Explorer button opens and closes the explorer | shots/TIT-05-explorer.png |  |
| TIT-06 | titlerow | PASS | Stay Awake button: right-click menu with modes | shots/TIT-06-awake-menu.png |  |
| TIT-07 | titlerow | FAIL | Cog opens Settings, History button opens the panel | shots/TIT-07-settings.png, shots/TIT-07b-history.png | expected history popover;  |
| SPL-01 | splits | PASS | Cmd+D splits the pane to the right | shots/SPL-01-split-right.png |  |
| SPL-02 | splits | PASS | Cmd+Shift+D splits the focused pane downward | shots/SPL-02-split-down.png |  |
| SPL-03 | splits | PASS | Divider drag moves the split | shots/SPL-03-divider-dragged.png |  |
| SPL-04 | splits | PASS | Typing reaches the focused pane (ghostty_surface_key) | shots/SPL-04-typed.png |  |
| AGB-01 | agentbar | PASS | Agent bar shows the Claude and Kiro launch buttons (no agent started) | shots/AGB-01-launch-strip.png |  |
| AGB-02 | agentbar | PASS | Hover a launch button shows its tooltip | shots/AGB-02-hover.png |  |
| AGB-03 | agentbar | PASS | Cup button click toggles Stay Awake, click again turns it off | shots/AGB-03-awake-on.png |  |
| HIS-01 | history | FAIL | History panel opens from the clock and lists the fixture chats | shots/HIS-01-panel.png | expected popover open;  |
| HIS-02 | history | PASS | Typing in the search well narrows the list | shots/HIS-02-search.png |  |
| HIS-03 | history | PASS | Escape closes the panel; Cmd+Shift+H opens it again | shots/HIS-03-reopened.png |  |
| HIS-04 | history | SKIP | History modal |  | the expand icon has no accessible name; opening the modal needs a coordinate click, not yet fixed in the suite |
| SET-01 | settings | PASS | Cmd+Opt+, opens Settings (900 x 620 content, not resizable) | shots/SET-01-settings.png |  |
| SET-02 | settings | PASS | Settings page 1 of the list | shots/SET-02-page1.png |  |
| SET-03 | settings | PASS | Settings page 2 of the list | shots/SET-03-page2.png |  |
| SET-04 | settings | PASS | Settings page 3 of the list | shots/SET-04-page3.png |  |
| SET-05 | settings | PASS | Settings page 4 of the list | shots/SET-05-page4.png |  |
| SET-06 | settings | PASS | Settings page 5 of the list | shots/SET-06-page5.png |  |
| SET-07 | settings | PASS | Settings page 6 of the list | shots/SET-07-page6.png |  |
| SET-08 | settings | PASS | Settings page 7 of the list | shots/SET-08-page7.png |  |
| SET-09 | settings | PASS | Settings page 8 of the list | shots/SET-09-page8.png |  |
| SET-10 | settings | PASS | Settings page 9 of the list | shots/SET-10-page9.png |  |
| SET-11 | settings | PASS | Settings page 10 of the list | shots/SET-11-page10.png |  |
| EXP-01 | explorer | FAIL | Cmd+Shift+E opens the explorer for the folder | shots/EXP-01-explorer.png | the chord Cmd+Shift+E did not open it (the menu item was used instead);  |
| EXP-02 | explorer | PASS | Click the first folder row opens it (coordinate click in the explorer) | shots/EXP-02-folder-open.png |  |
| EXP-03 | explorer | PASS | Right-click a row opens the explorer menu | shots/EXP-03-menu.png |  |
| EXP-04 | explorer | PASS | Git state: a modified and an untracked file show their colours | shots/EXP-04-git.png |  |
| SRC-01 | search | PASS | Cmd+Shift+F opens project search and finds 'needle' in notes.txt | shots/SRC-01-results.png |  |
| SRC-02 | search | PASS | Search toggles Alt+Cmd+C (case) and Alt+Cmd+R (regex) flip | shots/SRC-02-toggles.png |  |
| SRC-03 | search | PASS | Escape leaves search | shots/SRC-03-closed.png |  |
| FIL-01 | fileview | PASS | Code file (zig) with line numbers and colours | shots/FIL-01-code.png |  |
| FIL-02 | fileview | PASS | Cmd+F opens the find bar, typing counts matches | shots/FIL-02-find.png |  |
| FIL-03 | fileview | PASS | Cmd+P quick open lists files | shots/FIL-03-quickopen.png |  |
| FIL-04 | fileview | PASS | Go to line (Ctrl+G, 40) | shots/FIL-04-line40.png |  |
| FIL-05 | fileview | PASS | Markdown preview: table, quotes, code blocks, list, picture | shots/FIL-05-markdown.png |  |
| FIL-06 | fileview | PASS | Markdown source view (Shift+Cmd+V) | shots/FIL-06-markdown-source.png |  |
| FIL-07 | fileview | PASS | JSON tree | shots/FIL-07-json.png |  |
| FIL-08 | fileview | PASS | JSON Lines | shots/FIL-08-jsonl.png |  |
| FIL-09 | fileview | PASS | CSV grid | shots/FIL-09-csv.png |  |
| FIL-10 | fileview | PASS | Tall image fits with margins | shots/FIL-10-image-tall.png |  |
| FIL-11 | fileview | PASS | Wide image | shots/FIL-11-image-wide.png |  |
| FIL-12 | fileview | PASS | Plain text | shots/FIL-12-text.png |  |
| FIL-13 | fileview | PASS | Same file name in two folders shows the folder hint | shots/FIL-13-dup-a.png |  |
| DLG-01 | dialogs | PASS | Closing a tab with a running command asks inside the window | shots/DLG-01-confirm.png |  |
| DLG-02 | dialogs | PASS | Escape cancels the dialog; the tab stays |  |  |
| DLG-03 | dialogs | PASS | Rename Tab (Cmd+Shift+R) edits the name in the sidebar row, no dialog | shots/DLG-03-inline-rename.png |  |
| DLG-04 | dialogs | PASS | New Board (Cmd+Shift+B) | shots/DLG-04-board.png |  |
| MNU-01 | menus | PASS | Main menu has File, Edit, View, Agent, Board, Terminal, Window |  |  |
| MNU-02 | menus | PASS | File > New Tab adds a tab through the menu |  |  |
| MNU-03 | menus | PASS | View > Toggle Sidebar through the menu |  |  |
| MNU-04 | menus | PASS | Context menu of a tab (kit menu, 280 wide) | shots/MNU-04-tab-menu.png |  |
| ZOM-01 | zoom | PASS | Cmd+= three times zooms the whole UI to 130 percent | shots/ZOM-01-main-130.png |  |
| ZOM-02 | zoom | PASS | Settings and Welcome follow the zoom | shots/ZOM-02-settings-130.png, shots/ZOM-02b-welcome-130.png |  |
| ZOM-03 | zoom | PASS | Overlays at 130: a context menu and a tooltip grow | shots/ZOM-03-menu-130.png, shots/ZOM-03b-tooltip-130.png |  |
| ZOM-04 | zoom | PASS | Cmd+0 returns to 100 percent | shots/ZOM-04-main-100.png |  |
| SUITE-01 | suite | PASS | Integrity: both windows still open and the app never active |  |  |

## 4. Failures and what they mean

| Check | Evidence | Reading |
| --- | --- | --- |
| TIT-07 / HIS-01 | A click on the History button in the folder window `proj` does not open the panel (overlay stays `none`; the cup button shows its hover fill). The same click opened the panel in the default window in an earlier run. `Cmd+Shift+H` opens it (HIS-03 passes). | Open. Not settled: either the hit area of the clock moves when the folder name is in the row, or the suite's click lands on the cup. The suite computes the button frames from the same `titlerow.sync` the row draws with, and `test.elements` reports the clock at x=842, so I suspect the app. A hand check of the clock click in a folder window decides it. |
| EXP-01 | `Cmd+Shift+E` did not open the explorer; the View menu item did. | Open. The chord goes through the window's `performKeyEquivalent:` and the main menu. Other shift chords (`Cmd+Shift+D`, `+H`, `+B`, `+R`) work. Either the key table treats `E` differently or the suite's chord lacks something. Worth one hand check. |
| SID-10 | The close mark of a hovered tab at x=198 did not close it. | Open. The mark is at the right edge of the row (about x=198 in the 220 wide sidebar); the click may land beside it. Needs the element frame of the mark. |
| HIS-04 | Skipped: the expand icon of the history well has no accessible name. | Suite gap. |

## 5. Bugs the suite found

| Finding | State |
| --- | --- |
| Welcome: Return or a click on a recent folder could open garbage and crash with `NSInternalInconsistencyException ... aString != nil` in `updateTitle`. `recents.list` parsed the strings straight out of `state.json`'s buffer, which `welcome.load` frees; the list then pointed at freed memory, and the garbage was also written back to `state.json`. | Fixed: `src/model/recents.zig` uses `.alloc_always`; a unit test overwrites the source text after parsing. Not committed. |
| History panel: with three fake Claude chats and two fake Kiro sessions in the test home, the panel shows the search placeholder only; no rows, none of the five icons (`HIS-03-reopened.png`). | Open, not diagnosed. Could be the scan not finishing in the test home (no `claude` or `kiro-cli` on its PATH) or a drawing gap. |
| Settings page list: Kore has seven pages, MeowTerm nine (see 7). | By design per earlier audits; listed for completeness. |

## 6. Resources and focus

| Item | Value |
| --- | --- |
| Peak resident memory of the test app (libproc sample after each check) | 198 MB |
| Build output `zig-out-e2e` | 65 MB, deleted after the run |
| `docs/e2e/latest` | 27 MB (PNG at 2x) |
| Test data folder | 0.6 MB |
| Free disk change across the run, after the build output was deleted | 99 MB. The shared `.zig-cache` grew by an amount I did not measure; free space stayed 46 to 47 GB. |
| Free disk at the start of each run | 45 to 47 GB (the steer's floor of 8 GB was never near) |
| Focus guard checks in the last run | 189, all against the front app `ASN:0x0-0x12012` (another app, the one in use). |
| Test app ever the front app | No. `active` was false in every state read and at the end (`SUITE-01`). |
| Pointer | Never moved by the suite: no CGEventPost, no warp, no System Events. |
| Test app windows | Not checked for being behind other apps. `makeKeyAndOrderFront:` is still used when a window opens; the app stayed inactive, which is what the guard measures. |
| Kore | Already running (pid 39098, `<kore>/build/Kore.app`): nothing was launched, quit or sent to it. Only windows titled "New Window" and "Settings" are captured. |

## 7. MeowTerm and Kore side by side

| Screen | MeowTerm | Kore |
| --- | --- | --- |
| Welcome | `docs/e2e/latest/shots/WEL-01-welcome.png` | `docs/e2e/latest/kore/kore-27728-480x388.png` |
| Settings, Appearance | `docs/e2e/latest/shots/SET-01-settings.png` | capture of an earlier run (900 x 648, same window title "Settings"); the last run could not capture it, so only the Welcome pair is on disk now |
| Terminal window | `docs/e2e/latest/shots/SID-01-initial.png` | not captured: Kore's open window is a folder window with the user's own sessions, so the suite skips it on purpose |

Differences I can see in the images:

| Screen | MeowTerm | Kore |
| --- | --- | --- |
| Welcome, height | 364 pt with one recent row | 388 pt with one recent row (24 pt more below the list) |
| Welcome, background | theme colour (blue-grey) | near black |
| Welcome, recent row | folder name and the full path in grey at the right, no row fill | the whole 380 pt row is a filled rounded bar, the folder name is bold, `~` at the right |
| Welcome, mark and title | cat icon in a rounded square, "MeowTerm" about 10 percent larger | the K mark without a square, "Kore" smaller |
| Welcome, button | 258 px wide, label centred | 272 px wide, folder icon and label |
| Settings, selected page | light grey fill, white text | blue accent fill, white text |
| Settings, title | left-aligned bold "Settings" beside the traffic lights, larger | centred small title in the title bar |
| Settings, pages | nine: Appearance, Tabs, Windows, Terminal panel, Text, Notifications, Shortcuts, About, Agents | seven: Appearance, Tabs, Agent Tabs, New Chats, Text, Notifications, Shortcuts |
| Settings, Appearance | "Use as light / dark / Ghostty's theme" buttons, 819 themes, a grid of theme cards | no such buttons, 1,076 themes, grid empty in the capture |
| Settings, footer | Restore Defaults is a full-width bar at the bottom of the list, label centred | same position, label left of centre |

Not compared: terminal window chrome next to Kore (see above), because Kore's visible window is a private session.

## 8. Not checked or limited

| Item | Reason |
| --- | --- |
| Scroll position under the pointer | A scroll event built from a CGEvent has no window location, so views get the delta only. |
| Several shots carry no assertion beyond "the step worked" | Look, spacing and colour are judged on the PNG; several checks have only the step and the screenshot as their result. |
| Screens that need real input timing | Drag between sidebar and board, pinch, full screen, IME, notification banners, a real agent start. |
| The kit tooltips | The hover check saves a PNG after 0.9 s; I did not read each one. |
| State left behind | `<scratch>/meowterm-e2e.winlist` (the compiled window-list helper) stays; the next run wipes the data folder itself. |
| Commits | None. Files changed or new: `build.zig`, `scripts/bundle.sh`, `.gitignore`, `src/objc_util.zig`, `src/main.zig`, `src/notify.zig`, `src/testcmd.zig`, `src/testexec.zig`, `src/tests.zig`, `src/ipc/app_host.zig`, `src/ui/overlay.zig`, `src/ui/titlerow.zig`, `src/ui/{settings,welcome,window}.zig` (activation call), `src/model/recents.zig`, `scripts/e2e/*`, `docs/E2E-SPEC.md`, this file. |
