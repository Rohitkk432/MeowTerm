# E2E report 2

Run of 2026-12-02 after fix round P (full suite, `scripts/e2e/run.sh`, about 6 minutes). Layout as `docs/E2E-REPORT.md`. Raw results and screenshots: `docs/e2e/latest/` (only the latest run is kept). How to run it: see section 1 of `docs/E2E-REPORT.md`.

## 1. Totals

| Result | Count |
| --- | --- |
| PASS | 79 |
| FAIL | 0 |
| SKIP | 1 (AGT-05) |

Unit tests: `zig build test` passes, 436 of 436. Run before: 4 failing checks (TIT-07, HIS-01, EXP-01, SID-10) and 1 skip (HIS-04); the first run of this round had 79 pass and 1 fail (AGT-04, a suite problem, rewritten).

## 2. Result per check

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
| SID-10 | sidebar | PASS | Close mark on a hovered tab closes it | shots/SID-10-hover.png |  |
| TIT-01 | titlerow | PASS | Title row: five buttons with 30 pt frames, 40 pt row | shots/TIT-01-row.png |  |
| TIT-02 | titlerow | PASS | Hover on the cog shows a tooltip drawn in the window | shots/TIT-02-tooltip.png |  |
| TIT-03 | titlerow | PASS | Plus button adds a tab |  |  |
| TIT-04 | titlerow | PASS | Right-click on plus opens its menu | shots/TIT-04-plus-menu.png |  |
| TIT-05 | titlerow | PASS | Explorer button opens and closes the explorer | shots/TIT-05-explorer.png |  |
| TIT-06 | titlerow | PASS | Stay Awake button: right-click menu with modes | shots/TIT-06-awake-menu.png |  |
| TIT-07 | titlerow | PASS | Cog opens Settings, History button opens the panel | shots/TIT-07-settings.png, shots/TIT-07b-history.png |  |
| SPL-01 | splits | PASS | Cmd+D splits the pane to the right | shots/SPL-01-split-right.png |  |
| SPL-02 | splits | PASS | Cmd+Shift+D splits the focused pane downward | shots/SPL-02-split-down.png |  |
| SPL-03 | splits | PASS | Divider drag moves the split | shots/SPL-03-divider-dragged.png |  |
| SPL-04 | splits | PASS | Typing reaches the focused pane (ghostty_surface_key) | shots/SPL-04-typed.png |  |
| AGB-01 | agentbar | PASS | Agent bar shows the Claude and Kiro launch buttons (no agent started) | shots/AGB-01-launch-strip.png |  |
| AGB-02 | agentbar | PASS | Hover a launch button shows its tooltip | shots/AGB-02-hover.png |  |
| AGB-03 | agentbar | PASS | Cup button click toggles Stay Awake, click again turns it off | shots/AGB-03-awake-on.png |  |
| HIS-01 | history | PASS | History panel opens from the clock and lists the fixture chats | shots/HIS-01-panel.png |  |
| HIS-02 | history | PASS | Typing in the search well narrows the list | shots/HIS-02-search.png |  |
| HIS-03 | history | PASS | Escape closes the panel; Cmd+Shift+H opens it again | shots/HIS-03-reopened.png |  |
| HIS-01b | history | PASS | The panel lists the five fixture chats | shots/HIS-01b-rows.png |  |
| HIS-04 | history | PASS | History modal opens from the well's expand button, found by its name | shots/HIS-04-modal.png |  |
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
| AGT-01 | settings | PASS | Settings > Agents: a popup and a text field per launch option, for Claude and Kiro | shots/AGT-01-agents.png |  |
| AGT-02 | settings | PASS | Launch command: Claude defaults to auto mode, opus, high effort; Kiro adds nothing |  |  |
| AGT-03 | settings | PASS | Typing a Claude model in Settings changes the launch command; clearing it drops the flag | shots/AGT-03-model-typed.png |  |
| AGT-04 | settings | PASS | Choosing Claude effort Max in Settings puts --effort 'max' in the launch command | shots/AGT-04-effort-menu.png |  |
| AGT-05 | settings | SKIP | Kiro trust switches: not driven (a synthetic click does not flip an NSSwitch) |  | NSSwitch runs its own tracking loop; the injected mouse-up does not reach it. The flag path is covered by unit tests and AGT-02/03/04. |
| EXP-01 | explorer | PASS | Cmd+Shift+E opens the explorer for the folder | shots/EXP-01-explorer.png |  |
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

## 3. What changed since report 1

| Check | Before | Now | Reading |
| --- | --- | --- | --- |
| TIT-07 | FAIL | PASS | Stray Cmd+W (fixed in round O) no longer leaves a close dialog over the window. |
| HIS-01 | FAIL | PASS | `clicks.log`: the clock click hits `MTTitleRow` with overlay `none` and the panel opens. The cause was the dialog from the stray Cmd+W (and the history view class missing its `mt_ptr`), not the clock's hit area. Settled. |
| HIS-01b, HIS-04 | new / SKIP | PASS | Rows are readable as accessibility text; the expand button is found by name. |
| EXP-01 | FAIL | PASS | Same cause as TIT-07. |
| SID-10 | FAIL | PASS | Suite now clicks the mark where it is drawn and answers the confirm dialog. |
| AGT-01 to AGT-04 | new | PASS | Settings > Agents controls and the launch command (section 4). |
| AGT-05 | new | SKIP | Kiro trust switches cannot be flipped by an injected click: an NSSwitch tracks the mouse in its own loop and the injected mouse-up does not reach it. Covered by unit tests. |

## 4. New checks for the per-agent defaults

| ID | What it does |
| --- | --- |
| AGT-01 | Opens Settings > Agents; 8 or more popups and 5 or more text fields exist. |
| AGT-02 | `test.launch claude` returns `claude --permission-mode 'auto' --model 'opus' --effort 'high'`; `test.launch kiro` returns `kiro-cli chat --mode 'default'` (saved in `docs/e2e/latest/launch-commands.txt`). |
| AGT-03 | Types `sonnet` into the Claude model field: the command gets `--model 'sonnet'`. Clears it: the flag goes. |
| AGT-04 | Picks Effort Max from the popup: `--effort 'max'`. Picks CLI default: the flag goes (key saved empty). |

`test.launch` only builds the line from the settings. Nothing is typed and no CLI starts.

## 5. Resources and focus

| Item | Value |
| --- | --- |
| Focus guard checks | 192, test app never the front app, `active` false at the end |
| Pointer, System Events | not used |
| Kore | not launched, quit or sent anything; one window capture only |
| `zig-out-e2e` | deleted after the run |
| Free disk | 45 GB |

## 6. Not checked or limited

| Item | Reason |
| --- | --- |
| Kiro trust-all and trust-workspace switches in the UI | AGT-05 skipped, see above. |
| Whether `opus` resolves to Opus 5.5 in Claude | Needs a real session; not started. |
| Real launch from the buttons, `meow agent`, history resume | The line is built by the same `defaultLaunch`; typing it needs an agent CLI. Not started. |
| Look and spacing | Judged on PNGs only. |
