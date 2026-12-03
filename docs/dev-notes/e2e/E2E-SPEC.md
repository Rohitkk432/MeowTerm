# MeowTerm E2E spec

A fixed list of checks, run by `scripts/e2e/run.sh`. Written once, re-run; no agent decides what to test.
The check list below is generated from `scripts/e2e/areas/*.sh` by `scripts/e2e/spec.py`, so the document and the code are the same.

Sources: `docs/PARITY-AUDIT.md` to `PARITY-AUDIT-8.md`, the manual checklists in `docs/phase-*-report.md` and `docs/fix-*-report.md`. Section 6 maps every checklist item to a check or says why it is not automated.

## 1. Rules the suite keeps

| Rule | How it is kept |
| --- | --- |
| The Mac's pointer and keyboard focus are never used | Events are NSEvents built inside the test app (mouse to the view under the point, keys to `performKeyEquivalent:` / the main menu / `keyDown:`, text to the surface view, which calls `ghostty_surface_key`). No `CGEventPost`, `CGWarpMouseCursorPosition`, AppleScript or System Events. A scroll uses a `CGEvent` that is created and handed to the view, never posted. |
| The app never activates | `open -g -n` launches it; `-Dtest-mode` turns `activateIgnoringOtherApps:` into a no-op (`objc_util.activate`). Notifications are off. |
| Focus guard | `lsappinfo front` is read before every step (`guard` in `lib.sh`). If the front app is the test app the run aborts with exit 3 and a `BLOCKED` file. The state query also reports `active`; `SUITE-01` asserts it is false at the end. |
| Isolation | The test app has its own bundle id (`dev.rohit.meowterm.e2e`), data folder (`MEOWTERM_HOME`, default `<scratch>/meowterm-e2e`), socket and config. `HOME` is moved to `<dir>/home`, so shells, `~/.claude`, `~/.kiro` and Ghostty's lookups stay inside. Without `MEOWTERM_HOME` (or the `MeowTermE2EHome` default of the test bundle id) the test build exits. Nothing under `~/Library/Application Support/MeowTerm` or `~/.config/meowterm` is read or written, and the running MeowTerm is never touched. |
| History uses fakes | `fixture.py` writes three fake Claude chats and two fake Kiro sessions into the test HOME. |
| One instance at a time | MeowTerm runs, quits by its own pid, then Kore is captured. |
| Disk | The run stops (exit 4) under 8 GB free. `zig-out-e2e` is deleted after the run; only `docs/e2e/latest` is kept. |

## 2. Test mode

Built with `zig build -Dtest-mode --prefix zig-out-e2e` (off by default; the normal build has none of this code). Commands are JSON lines on the existing meow socket, in `<MEOWTERM_HOME>/support/meowterm.sock`. Parser and key table: `src/testcmd.zig` (unit tested). AppKit side: `src/testexec.zig`.

| Command | Fields | Effect |
| --- | --- | --- |
| `test.click` | `x`,`y` (window points, top-left origin) or `name` (+`role`,`index`); `clicks`,`right`,`mods`,`win` | Moves the hover state, then mouse down and up on the view under the point. |
| `test.move` | as click | Hover only (`mouseMoved:` on the view and its superviews). |
| `test.drag` | `x`,`y`,`x2`,`y2` | Down, eight drags, up on the view the press landed on. |
| `test.type` | `text` | Key events through the first responder. |
| `test.key` | `chord` (`cmd+shift+p`, `ctrl+tab`, `escape`, `alt+up`) | Window key equivalents, then the main menu, then `keyDown:`. |
| `test.scroll` | `x`,`y`,`dx`,`dy` | Pixel scroll to the view under the point (deltas only). |
| `test.menu` / `test.menus` | `path` (`File/New Tab`) | Press a main-menu item / list the menu tree. |
| `test.state` | | pid, `active`, zoom, windows (number, title, frame, first responder class, open overlay: `menu`, `dialog`, `popover` or `none`), current tab, tab count, sidebar, explorer, panel. |
| `test.elements` | `win` | Every visible view with class and frame, the accessibility elements of the drawn views (sidebar rows, menu and dialog items, with their labels), and the five title-row buttons as `title:<name>`. |
| `test.shot` | `path` | A render of the window's own views (no Metal layer). The runner uses `screencapture -l <window id> -o -x` for the real image. |

A window click goes to the view directly, because the first click on a window of an inactive app is swallowed and a stock text field would wait for events that never come: MeowTerm's own views get `mouseDown:`/`mouseUp:`, stock buttons `performClick:`, other views the first responder.

## 3. Fixture

`scripts/e2e/fixture.py` builds `work/proj` (a git repo with one modified and one new file): `src/main.zig`, `src/util.zig`, `README.md` (table, quotes, nested quote, lists, code blocks, picture), `docs/other.md`, `data.json`, `lines.jsonl`, `table.csv` (300 rows), `pic.png` (300 x 700), `wide.png`, `notes.txt`, `a/index.txt`, `b/index.txt`, an ignored file. Same bytes every run.

## 4. Checks

Result is PASS when every step returned ok and every expectation held. Look, spacing and colour are judged on the screenshot, so each check names it. `SKIP` rows say why.

| ID | Area | Check | Steps | Expected state | Screenshots |
| --- | --- | --- | --- | --- | --- |
| WEL-01 | welcome | Welcome window opens with Opt+Cmd+1 and lists recent folders | `key "cmd+alt+1"` | a Welcome window titled MeowTerm | WEL-01-welcome.png |
| WEL-02 | welcome | Welcome: the mark, title, subtitle and button are present | `` | the Welcome view | WEL-02-welcome-again.png |
| WEL-03 | welcome | Welcome: Down then Return opens the first recent folder | `key down MeowTerm; key down MeowTerm ; key return MeowTerm` | a terminal window after Return | WEL-03-welcome-selected.png |
| SID-01 | sidebar | Sidebar: one tab row, selected, 220 wide | `` | 1 tab, sidebar 220; a selected tab row | SID-01-initial.png |
| SID-02 | sidebar | Cmd+T adds a tab and selects it | `key "cmd+t"` | 2 tabs; tab 2 selected | SID-02-two-tabs.png |
| SID-03 | sidebar | Click the first tab row selects it | `click_re "tab 1 of 2"` | tab 1 selected |  |
| SID-04 | sidebar | Right-click a tab opens the drawn menu inside the window | `rclick_re "tab 1 of 2"` | overlay menu | SID-04-tab-menu.png |
| SID-05 | sidebar | Escape closes the menu | `key escape` | no overlay |  |
| SID-06 | sidebar | Double-click a row edits its name in the row, Return commits | `click_re "tab 1 of 2" "" 2 ; key "cmd+a"; typ "build"; key return` | a row titled build | SID-06-rename-field.png, SID-06b-renamed.png |
| SID-07 | sidebar | Tab menu: Add Tab to Group, New Group makes a group header | `rclick_re "tab 1 of 2" ; click_re "Add Tab to Group" ; click_re "New Group"` | a group row | SID-07a-menu-items.png, SID-07b-group-submenu.png, SID-07c-group.png |
| SID-09 | sidebar | Sidebar toggle (Cmd+backslash) hides and shows it | `key 'cmd+\' ; key 'cmd+\'` | sidebar hidden; sidebar back | SID-09-hidden.png |
| SID-10 | sidebar | Close mark on a hovered tab closes it | `hover_re "tab 2 of 2" ; p=$(xy_of_re "tab 2 of 2"); read -r hx hy <<<"$p" ; click_xy 198 "$hy"` | 1 tab after the close mark | SID-10-hover.png |
| TIT-01 | titlerow | Title row: five buttons with 30 pt frames, 40 pt row | `` | five 30 pt buttons; row 40 high | TIT-01-row.png |
| TIT-02 | titlerow | Hover on the cog shows a tooltip drawn in the window | `hover_name title:settings` | step completes, screenshot taken | TIT-02-tooltip.png |
| TIT-03 | titlerow | Plus button adds a tab | `click_name title:new_tab` | 2 tabs |  |
| TIT-04 | titlerow | Right-click on plus opens its menu | `rclick_name title:new_tab` | menu open | TIT-04-plus-menu.png |
| TIT-05 | titlerow | Explorer button opens and closes the explorer | `click_name title:explorer ; click_name title:explorer` | explorer open; explorer closed | TIT-05-explorer.png |
| TIT-06 | titlerow | Stay Awake button: right-click menu with modes | `rclick_name title:awake` | menu open | TIT-06-awake-menu.png |
| TIT-07 | titlerow | Cog opens Settings, History button opens the panel | `click_name title:settings ; key "cmd+w" Settings ; click_name title:history` | Settings window; history popover | TIT-07-settings.png, TIT-07b-history.png |
| SPL-01 | splits | Cmd+D splits the pane to the right | `key "cmd+d"` | two terminal views | SPL-01-split-right.png |
| SPL-02 | splits | Cmd+Shift+D splits the focused pane downward | `key "cmd+shift+d"` | three terminal views | SPL-02-split-down.png |
| SPL-03 | splits | Divider drag moves the split | `read -r sx sy sw sh <<<"$(class_frame MTSurfaceView)" ; drag_xy "$(python3 -c "print($sx+$sw)")" 300 "$(python3 -c "print($sx+$sw-120)")" 300` | step completes, screenshot taken | SPL-03-divider-dragged.png |
| SPL-04 | splits | Typing reaches the focused pane (ghostty_surface_key) | `typ "echo e2e-marker"; key return ; local k=0 n ; n=$(elements / jq '[.elements[]/select(.class=="MTSurfaceView" and .role=="view")]/length') ; while ` | terminal focused | SPL-04-typed.png |
| PAN-01 | panel | Ctrl+` shows the bottom terminal panel | `key 'ctrl+`'` | panel visible | PAN-01-panel.png |
| PAN-02 | panel | Ctrl+Shift+~ adds a second panel shell (list appears) | `key 'ctrl+shift+~'` | step completes, screenshot taken | PAN-02-two-shells.png |
| PAN-03 | panel | Hover the panel header shows button tooltips | `read -r px py pw ph <<<"$(class_frame MTPanelView)" ; [ -n "${px:-}" ] && [ "$px" != "null" ] && hover_xy "$(python3 -c "print($px+$pw-40)")" "$(pytho` | step completes, screenshot taken | PAN-03-panel-hover.png |
| PAN-04 | panel | Ctrl+` hides the panel | `key 'ctrl+`'` | panel hidden |  |
| AGB-01 | agentbar | Agent bar shows the Claude and Kiro launch buttons (no agent started) | `read -r ax ay aw ah <<<"$(class_frame MTAgentBar)"` | 28 pt strip | AGB-01-launch-strip.png |
| AGB-02 | agentbar | Hover a launch button shows its tooltip | `hover_xy "$(python3 -c "print($ax+60)")" "$(python3 -c "print($ay+14)")"` | step completes, screenshot taken | AGB-02-hover.png |
| AGB-03 | agentbar | Cup button click toggles Stay Awake, click again turns it off | `click_name title:awake ; click_name title:awake` | step completes, screenshot taken | AGB-03-awake-on.png |
| HIS-01 | history | History panel opens from the clock and lists the fixture chats | `click_name title:history` | popover open | HIS-01-panel.png |
| HIS-02 | history | Typing in the search well narrows the list | `typ "parser"` | step completes, screenshot taken | HIS-02-search.png |
| HIS-03 | history | Escape closes the panel; Cmd+Shift+H opens it again | `key escape ; key "cmd+shift+h"` | closed; reopened | HIS-03-reopened.png |
| HIS-04 | history | History modal | `` | step completes, screenshot taken |  |
| SET-01 | settings | Cmd+Opt+, opens Settings (900 x 620 content, not resizable) | `key "cmd+alt+," ; elements Settings > "$OUT/elements-settings.json" ; for n in 0 1 2 3 4 5 6 7 8 9; do` | Settings window | SET-01-settings.png |
| SET-02..SET-11 | settings | Each of the ten pages of the settings list, one click each | `click (100, 28+32n) in the Settings window, n=0..9` | page shown; screenshot only | SET-NN-pageK.png |
| EXP-01 | explorer | Cmd+Shift+E opens the explorer for the folder | `key "cmd+shift+e" ; if [ "$(state / jq -r .explorer)" != true ]; then CHECK_ERR="${CHECK_ERR}the chord Cmd+Shift+E did not open it (the menu item was ` | explorer open | EXP-01-explorer.png |
| EXP-02 | explorer | Click the first folder row opens it (coordinate click in the explorer) | `read -r ex ey ew eh <<<"$(class_frame MTExplorer)" ; click_xy "$(python3 -c "print($ex+60)")" "$(python3 -c "print($ey+70)")"` | step completes, screenshot taken | EXP-02-folder-open.png |
| EXP-03 | explorer | Right-click a row opens the explorer menu | `rclick_xy "$(python3 -c "print($ex+60)")" "$(python3 -c "print($ey+100)")"` | menu open | EXP-03-menu.png |
| EXP-04 | explorer | Git state: a modified and an untracked file show their colours | `key "cmd+shift+e"` | step completes, screenshot taken | EXP-04-git.png |
| SRC-01 | search | Cmd+Shift+F opens project search and finds 'needle' in notes.txt | `key "cmd+shift+f" ; typ "needle"` | step completes, screenshot taken | SRC-01-results.png |
| SRC-02 | search | Search toggles Alt+Cmd+C (case) and Alt+Cmd+R (regex) flip | `key "cmd+alt+c"; key "cmd+alt+r" ; key "cmd+alt+c"; key "cmd+alt+r"` | step completes, screenshot taken | SRC-02-toggles.png |
| SRC-03 | search | Escape leaves search | `key escape; key escape ; state / jq -e '.explorer==true' >/dev/null && key "cmd+shift+e"` | step completes, screenshot taken | SRC-03-closed.png |
| $1 | fileview | $2 | `dismiss_dialog Cancel; key escape ; open_file "$PROJ/$3"` | no overlay over the file |  |
| FIL-01 | fileview | Code file (zig) with line numbers and colours | `file.open(focus) src/main.zig` | active tab is the file; no overlay | FIL-01-code.png |
| FIL-02 | fileview | Cmd+F opens the find bar, typing counts matches | `key "cmd+f"; typ "filler"` | step completes, screenshot taken | FIL-02-find.png |
| FIL-03 | fileview | Cmd+P quick open lists files | `key "cmd+p";  typ "main"` | step completes, screenshot taken | FIL-03-quickopen.png |
| FIL-04 | fileview | Go to line (Ctrl+G, 40) | `key "ctrl+g";  typ "40"; key return` | step completes, screenshot taken | FIL-04-line40.png |
| FIL-05 | fileview | Markdown preview: table, quotes, code blocks, list, picture | `file.open(focus) README.md` | active tab is the file; no overlay | FIL-05-markdown.png |
| FIL-06 | fileview | Markdown source view (Shift+Cmd+V) | `key "cmd+shift+v" ; open_file "$PROJ/b/index.txt"` | step completes, screenshot taken | FIL-06-markdown-source.png, FIL-13b-dup-b.png |
| FIL-07 | fileview | JSON tree | `file.open(focus) data.json` | active tab is the file; no overlay | FIL-07-json.png |
| FIL-08 | fileview | JSON Lines | `file.open(focus) lines.jsonl` | active tab is the file; no overlay | FIL-08-jsonl.png |
| FIL-09 | fileview | CSV grid | `file.open(focus) table.csv` | active tab is the file; no overlay | FIL-09-csv.png |
| FIL-10 | fileview | Tall image fits with margins | `file.open(focus) pic.png` | active tab is the file; no overlay | FIL-10-image-tall.png |
| FIL-11 | fileview | Wide image | `file.open(focus) wide.png` | active tab is the file; no overlay | FIL-11-image-wide.png |
| FIL-12 | fileview | Plain text | `file.open(focus) notes.txt` | active tab is the file; no overlay | FIL-12-text.png |
| FIL-13 | fileview | Same file name in two folders shows the folder hint | `file.open(focus) a/index.txt` | active tab is the file; no overlay | FIL-13-dup-a.png |
| DLG-01 | dialogs | Closing a tab with a running command asks inside the window | `typ "sleep 100"; key return ; key "cmd+w"` | confirm dialog | DLG-01-confirm.png |
| DLG-02 | dialogs | Escape cancels the dialog; the tab stays | `key escape ; dismiss_dialog Cancel ; key "ctrl+c"` | no overlay |  |
| DLG-03 | dialogs | Rename Tab (Cmd+Shift+R) edits the name in the sidebar row, no dialog | `key "cmd+shift+r"` | no dialog, the field is in the row | DLG-03-inline-rename.png |
| DLG-04 | dialogs | New Board (Cmd+Shift+B) | `key "cmd+shift+b"` | step completes, screenshot taken | DLG-04-board.png |
| MNU-01 | menus | Main menu has File, Edit, View, Agent, Board, Terminal, Window | `menus > "$OUT/menus.json" ; jq -e '[.menus[].title]/index("File") and index("Edit") and index("View") and index("Agent") and index("Board") and index(` | step completes, screenshot taken |  |
| MNU-02 | menus | File > New Tab adds a tab through the menu | `n0=$(state / jq '.tabs'); menu "File/New Tab"` | step completes, screenshot taken |  |
| MNU-03 | menus | View > Toggle Sidebar through the menu | `menu "View/Toggle Sidebar"; expect '.sidebar_visible==false' "hidden" ; menu "View/Toggle Sidebar"; expect '.sidebar_visible==true' "shown"` | hidden; shown |  |
| MNU-04 | menus | Context menu of a tab (kit menu, 280 wide) | `rclick_re "tab 1 of"` | menu items listed | MNU-04-tab-menu.png |
| ZOM-01 | zoom | Cmd+= three times zooms the whole UI to 130 percent | `key "cmd+="; key "cmd+="; key "cmd+="` | zoom 1.3 | ZOM-01-main-130.png |
| ZOM-02 | zoom | Settings and Welcome follow the zoom | `key "cmd+alt+,";  key "cmd+w" Settings ; key "cmd+alt+1";  key "cmd+w" MeowTerm` | step completes, screenshot taken | ZOM-02-settings-130.png, ZOM-02b-welcome-130.png |
| ZOM-03 | zoom | Overlays at 130: a context menu and a tooltip grow | `rclick_re "tab 1 of";  key escape ; hover_name title:settings` | step completes, screenshot taken | ZOM-03-menu-130.png, ZOM-03b-tooltip-130.png |
| ZOM-04 | zoom | Cmd+0 returns to 100 percent | `key "cmd+0"` | zoom 1 | ZOM-04-main-100.png |

## 5. Run order and state

Areas run in the order above, in one app instance with two terminal windows (the default one and the fixture folder window `proj`, which every check targets). After each area `reset_ui` presses Escape, answers a confirm card, closes the extra windows and tabs and keeps one tab. The last window is never closed (that quits the app); `SUITE-01` checks the window count at the end.

## 6. Manual checklists and what covers them

| Checklist item (source) | Covered by |
| --- | --- |
| Welcome: centred mark, list, Up/Down/Return (fix K 1, fix D 15, phase look 19) | WEL-01 to WEL-03 |
| Tab rows, close mark, collapse, rename in row, tab menu, groups (phase look 1-6, fix A 1, 4, 9, 10) | SID-01 to SID-10, MNU-04 |
| Title row buttons, tooltips, plus / cup menus, settings, history (phase look 7, fix A 5, 6) | TIT-01 to TIT-07 |
| Splits, divider drag, typing reaches the pane (phase 3 10, 11) | SPL-01 to SPL-04 |
| Bottom panel (fix D 8-10) | PAN-01 to PAN-04 |
| Agent bar without starting an agent (phase agent 9, fix K 7) | AGB-01 to AGB-03 |
| History panel and search (fix K 5, fix L 2, fix M 1, fix N 9) | HIS-01 to HIS-03; the modal is HIS-04 (SKIP) |
| Settings pages (phase look 9-18) | SET-01 to SET-11 (page order of `ui/settings.zig`) |
| Explorer, git colours, context menu (phase 6 7-12, fix L 1) | EXP-01 to EXP-04 |
| Project search (fix B 4, 5) | SRC-01 to SRC-03 |
| Code, Markdown (table, quote, code, picture), JSON, JSONL, CSV, images, find, quick open, go to line (fix C 10, fix D, fix E, fix H, fix M, fix N, audit 8) | FIL-01 to FIL-13 |
| Dialogs: confirm, inline rename (phase agent 6, fix K 2) | DLG-01 to DLG-03; DLG-04 board |
| Menu bar structure and actions (fix G 1-4) | MNU-01 to MNU-03 |
| Zoom 100 and 130 (fix K 8, phase 5 9) | ZOM-01 to ZOM-04 |
| Not automated | Sounds, Dock bounce, notification banners, full screen, IME, starting a real agent, Mermaid and PDF/media playback, drag of a tab between sidebar and board, pinch zoom, battery pause, anything that needs the system pointer or a second display. Hand checks stay with Rohit. |
