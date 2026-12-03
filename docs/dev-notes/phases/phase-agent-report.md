# MeowTerm agent phase report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: step 0 (overlay kit, no system popups), then KORE-AGENT 5.1 steps 1 to 10 and the Agents settings page.

## How the work was done

- MeowTerm and Kore were not launched, quit or opened. No screenshot, no synthetic input, no `scripts/phase*-check.sh`.
- No `claude` or `kiro-cli` session was started. No Claude or Kiro file was written. Only fixture strings were used in tests.
- Only `zig build` and `zig build test` ran. `zig build` compiles and signs `zig-out/MeowTerm.app`. `zig build test`: 171 of 171 pass.
- Every AppKit part (the kit, the bar, the history panel and modal, the settings page, the title row buttons) is compiled only. Nothing was seen on screen. The decisions in those parts sit in pure modules that the tests cover; the drawing and event code does not have a test.
- No sub-agents, no forks, no commits.

## Step 0: the overlay kit

`src/ui/overlay.zig` (drawing and events) and `src/ui/overlay_layout.zig` (pure layout and hit testing). One transparent host view sits over the content of each window (main windows and the settings window). It takes no clicks while only a tooltip shows.

| Piece | Kore source of the look | What MeowTerm does |
| --- | --- | --- |
| Panel chrome | `Panel.swift` `.panel`: `Theme.surface` fill, hairline `Theme.border`, `Radius.panel` 12 | `panelBackground` with `look.zig` tokens and the palette. |
| Shadow | `Elevation.floating`: black 35 percent, blur 18, 8 down | Layer shadow on every menu, dialog, popover and modal. |
| Fade | `Motion.fade` 0.15 s | 0.15 s fade in. There is no fade out. |
| Tooltip | Kore uses the system `.help` | `registerTooltip(view, provider)`. 600 ms delay, `Radius.chip` 7, caption font, flips above near the bottom edge. Replaces every `addToolTipRect`. |
| Context menu | `OptionsMenu.swift`: 280 wide, 28 rows, 4 padding, max 260, rules, check gutter, key hint, submenu with a Back row, type to select, arrows, Return, Esc | `showMenu`. Same numbers, in `overlay_layout.zig`. Scrolls past 260. |
| Confirm, alert, prompt | `HistoryModal.swift` delete card: 520 wide, padding 10, title medium, body secondary, chips | `dialog`, `confirm`, `alert`, `prompt`. 400 wide, 520 with a file list. A text field for prompts. Default button on Return, Esc cancels. |
| Popover | `TabGroupViews.swift` group popover, `HistoryPanel` | `showPopover`. Panel chrome around a view the caller draws. A click outside closes it. |
| Modal | `HistoryModal.swift`: window less 12 each side, dim black 35 percent | `showPopover(..., modal = true)`. `modalRect`: window less 24, minimum 560 x 400. |
| Popup button | Kore uses SwiftUI pickers | `makePopupButton`. Replaces `NSPopUpButton` in Settings. Opens the kit menu. |

What I found in `src/` and what replaced it:

| Found | Where | Now |
| --- | --- | --- |
| `NSAlert` + `runModal` (confirm, prompt) | `ui/confirm.zig` | File reduced to the `auto_answer` flag the self test still sets. Every caller uses the kit. |
| Close pane, tab, group, window, quit questions | `commands.zig`, `window.zig`, `app.zig` | Async kit confirm. `windowShouldClose` and `applicationShouldTerminate` answer "cancel" and finish after the answer. A working agent now counts as busy. |
| Delete or rename a panel shell | `panel.zig` | Kit confirm and kit prompt. |
| Tab icon "Other…" | `sidebar.zig` | Kit prompt. |
| Tab and group context menu (`NSMenu`, `popUpContextMenu`) | `sidebar.zig` | `showMenu`. Same tags, with Tab Icon, Tab Colour and Add to Group as submenus. |
| `NSPopover` (group editing) | `grouppop.zig` | `showPopover`. |
| `NSPopUpButton` (Settings pages, code font) | `settings.zig` | `makePopupButton`. |
| Restore Defaults alert | `settings.zig` | Kit confirm. |
| `addToolTipRect` | `sidebar.zig`, `titlerow.zig`, `themes.zig` | `registerTooltip`. |
| Tab rename | `sidebar.zig` | Already inline in the row (NSTextField over the name), as in Kore. Unchanged. |

Kept on purpose:

| Item | Reason |
| --- | --- |
| `NSOpenPanel` (Open Folder, Default folder) | Kore uses the native panel for folders (`AppModel.swift:90`). |
| The menu bar and the Dock icon menu (`NSMenu` in `app.zig`) | They belong to macOS, not to the window. |
| `NSTextField`, `NSSlider`, `NSSwitch`, `NSSearchField`, `NSButton` | Controls, not popups. |

## Steps 1 to 10

| Step | Built | Files |
| --- | --- | --- |
| 1 Surface wrappers | `readScreen`, `foregroundPid`, `pressKey`, `processExited` | `ghostty/surface_view.zig` |
| 2 Parsers and control | Ports of `claudeScreenMode`, `claudeDraft`, `kiroFooter`, Claude live file, `kiroSession`, `claudeContext`, `kiroContext`, `claudeSettings`; `command`, `modeAction`, `Pending` queue, `typePlan`, `quote`, `copyResume`, Kiro model list | `agent/session_files.zig`, `agent/control.zig` |
| 3 History store | `history.json` in the app support folder. Keys `claude:<id>` and `kiro:<id>`. Title, star, archive, delete flags with timestamps. Atomic write, `flock` on a lock file, merge on save (newest stamp wins), a bad file is moved to `history.json.bad-<ts>`. Import of Kore's four sources. Kore's files are only read. | `model/history.zig`, `agent/manager.zig` |
| 4 Detection, badges, alerts | 1 s poll of every terminal tab: foreground process (`proc_pidpath`, `KERN_PROCARGS2` for node shims), attach and detach, working state, model, mode, effort, context, remote, sub-agents, "needs you". Sidebar row: second line "Claude · model · Working · 2 agents" and a line along the row foot in the provider colour. Finish alert on the working to idle edge (sound and Dock bounce from the existing keys), approval alert once per wait. Close tab, close window and quit count working agents. | `agent/state.zig`, `agent/manager.zig`, `agent/procinfo.zig`, `ui/sidebar.zig` |
| 5 Launch | Two buttons (Claude, Kiro) in the 28 pt strip under the terminal, or one menu with `agent-launch = menu`. The command takes mode, model and effort from the config. Missing CLI: dimmed, tooltip "Not installed", alert on click. Codex does not exist. Tabs with an agent are saved and offered again after a restart (`agent-restore`). | `ui/agentbar.zig`, `agent/manager.zig` |
| 6 History panel | Under the clock button in the title row. Search, agent, starred, archived (with count), folder scope, rename in place, star, archive and unarchive, open (focuses a tab already running it, else a new tab in the session folder that types the resume command), keys Up, Down, Return, Esc, type to search, right-click menu. | `ui/historyui.zig`, `ui/history_layout.zig` |
| 7 Agent bar | Mode, model, effort chips, session id with Copy, context meter, Remote Control (Claude), Stop, Reload, Stay Awake, usage gauge, usage meters, queue marker. Parts leave in Kore's order as the window narrows. Typing is safe: the screen is read first, a menu on screen refuses, a one line draft is cut with Ctrl+E and Ctrl+U, a multi-line draft refuses, text goes in and Return follows as a key 80 ms later. Picks made while the agent works are queued, the newest replaces an older one, they apply when the turn ends. | `ui/agentbar.zig`, `agent/bar_layout.zig`, `agent/control.zig` |
| 8 History modal | Opens from the expand button. Checkboxes, click toggles, shift-click range, Space, Cmd+A, Select all (filtered rows only), selection pruned on every filter change. Bulk star, unstar, rename (`{title}`, `{n}` or a prefix), archive or restore, delete. Filters: agent, starred, archived, deleted, folder, date, sort. Delete asks twice (entries; then the file list), files go to the Trash. A deleted chat can be restored from the Deleted filter. Running sessions are skipped by archive and delete and the counter says so. Detail strip when the modal is 760 wide or more. | `ui/historyui.zig` |
| 9 Stay Awake, Remote Control, Stop, Reload | Stay Awake: cup in the title row and in the bar, Cmd+Opt+A cycles off, while agents work, always, 1 hour, 4 hours. `NSProcessInfo` activity, 120 s grace, pauses under 20 percent on battery (IOKit). Stop (Cmd+.): Escape for Claude, Ctrl+C for Kiro. Reload (Cmd+R). Kiro mode change restarts the CLI on the same session. | `agent/manager.zig`, `agent/state.zig` |
| 10 Usage, checkpoint, detail | Usage meters from a short `claude -p` run that is sent two control requests and no message (every 3 minutes at most, only while an agent tab exists). Kiro shows a dash. Kiro 85 percent checkpoint (off by default, prompt read from a file). Detail strip in the modal. | `agent/usage.zig`, `agent/manager.zig` |
| Settings | The Agents page is filled from the table: launch, new Claude and Kiro chats (mode, model, effort), agent bar, Stay Awake, restore, Kiro checkpoint, history. "Import from Kore" button. Model fields are text fields; a word with a space or quote is refused by the config parser. | `model/settings.zig`, `ui/settings.zig`, `config.zig` |

New keybind actions (rebindable): `history_toggle` Cmd+Shift+H, `stop_agent` Cmd+., `reload_agent` Cmd+R, `stay_awake` Cmd+Opt+A. New menu: Agent. View: History. Title row: Stay Awake cup and History clock left of the plus.

State files written at run time in `~/Library/Application Support/MeowTerm/`: `history.json`, `history.json.lock`, `agent-tabs.json`, `agent-last-mode`, `usage.sh`, `usage-request.txt`.

## Unit tests (`zig build test`, 171 of 171 pass)

| Module | Tests | Covers |
| --- | --- | --- |
| `ui/overlay_layout.zig` | 9 | Menu height, cap 260, hit testing (rules, disabled rows, Back), keyboard next and wrap, type select, `fit` inside the window, tooltip placement and flip, popover placement, history panel width, modal rectangle, button row and hit, confirm height. |
| `agent/session_files.zig` | 9 | Claude footer modes, Kiro footer, draft (empty, one line, many, no box), Claude live file, settings, Kiro session by folder and time, ISO time, context readers, project key, process names. |
| `agent/control.zig` | 9 | Launch commands and quoting, resume copy, UUID, Shift+Tab counts, Kiro relaunch, pending queue, safe typing, slash command with newline, Kiro model list. |
| `agent/state.zig` | 7 | Attach rules, finished alert once and blips ignored, approval once, failed read keeps values, approval text, working count and Stay Awake rules, sidebar lines. |
| `agent/listing.zig` | 3 | Claude title order and time, caveats and sidechains skipped, Kiro list and session JSON. |
| `agent/bar_layout.zig` | 4 | Shedding order, session id hides, hit testing, absent parts. |
| `agent/usage.zig` | 2 | Usage answer among other lines, error, unavailable. |
| `agent/procinfo.zig` | 1 | `KERN_PROCARGS2` parse. |
| `model/history.zig` | 13 | Round trip, corrupt data, title rules, merge, save and load with two writers and a bad file, filter views, search, agent, star, scope, date, own title in search and sort, sort modes, age text, selection (all, prune, range, running), bulk ops, bulk rename, Kore import. |
| `ui/history_layout.zig` | 5 | Panel height, row hit and scroll, row icons and checkbox, wide rule, date text. |
| `config.zig`, `model/settings.zig`, `ui/geometry.zig` | +1, +0, +0 | Agent and history keys, and the table tests that already walk every control (defaults, round trip) now cover the Agents page. Title row buttons for history and awake. |

Not covered by a unit test: all drawing, the kit's views and events, the bar's and panel's mouse and key handling, the poll loop and file reading against real CLIs, the worker threads, the pasteboard, Trash, IOKit.

## Manual test checklist

First quit MeowTerm and relaunch it (`open zig-out/MeowTerm.app`) to see the new build. Use a scratch folder. A step marked (starts CLI) starts a real agent.

Overlay kit:
1. Hover a sidebar row, the close mark, the collapse button, a title row button, a theme card: a small tip appears after about half a second, inside the window. No system tooltip.
2. Right-click a tab: the menu is drawn in the window, 280 wide. Arrows, Return, Esc, Left, type a letter. Tab Icon opens a list with Back. Close Tab works.
3. Right-click a group header: the panel opens under it with name, swatches, icon, New tab, Ungroup, Close group. Click outside closes it.
4. Tab "Other…" icon: a small dialog with a text field. Return saves, Esc cancels.
5. Double-click a tab name: it edits in the row, no dialog.
6. Run `sleep 100` and press Cmd+W: a confirm card appears inside the window. Return does nothing, Cancel keeps the tab, Close closes it. Same with a tab, a group, the window, Cmd+Q.
7. Settings: every popup (Tab title, sounds, Code font, Agents) opens the kit menu and writes the config. Restore Defaults asks in the window.
8. Bottom panel shell: Rename Terminal opens the kit prompt.

Launch and detection:
9. A new tab shows "Claude" and "Kiro" buttons in a 28 pt strip under the terminal. With `agent-launch = menu` one "Start agent" button opens a menu.
10. (starts CLI) Click Claude: the line `claude --session-id '<uuid>' --permission-mode '...'` is typed and runs. Same for Kiro: `kiro-cli chat`.
11. Within 2 seconds the strip becomes the agent bar and the sidebar row gets a second line and shows "Working" while a turn runs, a line along the foot of the row.
12. Start `claude` by hand in another tab: it is detected the same way. Quit it: the tab returns to the buttons.
13. Finish alert: switch to another tab while a turn runs; when it ends the sound and Dock bounce from Settings, Notifications fire. A very short turn (under 3 s) does not alert.
14. Close a tab whose agent works, close its window, quit: each asks and names the agent.

Agent bar:
15. Mode chip: pick each mode; Claude changes by Shift+Tab until the footer matches.
16. Mode while Kiro idle: Kiro exits and restarts with `--mode spec` on the same session.
17. Model chip: Claude lists Default, Opus, Sonnet, Haiku, More models…; Kiro lists models with rates.
18. Effort chip appears once an effort is known; picking types `/effort <level>`.
19. Session id with the copy icon: the pasteboard holds `cd '<folder>' && claude --resume <id>`.
20. Context meter shows a percent; it turns red over 85.
21. Remote Control (Claude): types `/remote-control <tab name>`; the icon lights when connected.
22. Stop (while working) and Cmd+.: interrupts. Check both CLIs (unverified keys).
23. Reload (Cmd+R, idle): the CLI exits and the resume command is typed.
24. A pick made while the agent works shows "· pending" and a "Queued" tag and runs when the turn ends.
25. Type half a line in Claude, pick a model: the draft is cut and the notice says so. Open a Claude picker, pick a mode: nothing is typed and the notice says to close the menu.
26. Narrow the window: effort leaves first, then chip labels, then the meters, then the gauge; the session id hides last.
27. Usage gauge opens a list with the 5-hour and week percent; meters show Claude and Kiro.
28. Stay Awake: cup in the title row cycles the mode; the cup fills while holding. `pmset -g assertions` shows MeowTerm while an agent works and for two minutes after.

History panel:
29. Click the clock (or Cmd+Shift+H): the panel opens under it, search focused, Claude and Kiro sessions listed, newest first.
30. Type to search; Down and Up move; Return opens; Esc closes. Opening a session reuses its tab if open, else a new tab in its folder types the resume command.
31. Hover a row: pencil, star, archive box. Rename in place (Return saves, Esc cancels, clicking away saves). Star. Archive; the Archived chip shows the count; Unarchive.
32. Agent chip filters; Starred chip; folder scope chip.
33. Right-click a row: Open, Rename…, Mark important, Archive.

History modal:
34. The expand button opens the modal, window less 12 points, dimmed.
35. Click rows to select, shift-click a range, Space, Cmd+A, Select all, Deselect all; changing a filter drops hidden rows from the selection.
36. Star, Unstar, Rename… (`Sprint {n}: {title}`), Archive, Restore.
37. Delete (or the Delete key): first card, then "Also delete agent files…" lists the files; "Move files to Trash and delete" moves them to the Trash. Check `~/.claude/projects` and `~/.kiro/sessions` only change at that step.
38. Deleted chip lists deleted chats; Restore brings them back.
39. Date and Sort chips change the list. At 760 wide or more a detail strip shows with Copy resume command and Open.
40. A running session is skipped by Archive and Delete and the counter says so.

Settings and persistence:
41. Settings, Agents: change each control; `~/.config/meowterm/config` follows. Model text fields refuse a word with a space.
42. Agents, Import from Kore: the message gives counts; History then shows your stars and names. Kore's files are unchanged.
43. Quit with an agent running, relaunch: the resume command is typed in the tab (not run) with `agent-restore = ask`; with `resume` it runs.

## Not built, and what differs from KORE-AGENT

| Item | Why or how it differs |
| --- | --- |
| Provider logos | The SVGs were not copied. A colour dot (Claude orange, Kiro violet) stands in. |
| Sidebar row of two heights | Rows stay 30 points. An agent tab shows its name and one small line under it. |
| Sidebar dot on a folded group for working agents | Not drawn. |
| `meow agent` and `meow history` (M11) | Not built. |
| Opening a sub-agent transcript in a tab | Not built. |
| `agent-path` | The key is accepted and ignored: helper commands run through `$SHELL -lc`. |
| Approval keys for agents | A finished turn uses the "A command finishes" sound and bounce; "needs you" uses the "A terminal sends a notification" pair. No separate approval keys. |
| Tooltips and fade out | A tooltip stays until the pointer moves after a click. Menus, dialogs and panels fade in but do not fade out. A click outside a popover or menu only closes it; it is not passed on. |
| Restore after restart | The tab is found by its window number and place in the tab order. If the layout changed, the command can land in another tab, so the default only types it. |
| Selftest | `src/selftest.zig` still compiles. Its checks that answered a modal with `confirm.auto_answer` would now wait for a click. It was not run. |

Unverified against the live CLIs (marked where they are in the code):

| Item | Risk |
| --- | --- |
| Stop keys (Escape for Claude, Ctrl+C for Kiro) | May not interrupt in every state. |
| `/exit` (Claude) and `/quit` (Kiro) to leave the CLI for Reload and Kiro mode change | May ask a question instead. The job gives up after 10 seconds with a notice. |
| `--permission-mode` value for Manual | The bar and launch use `default`, as Kore does. KORE-AGENT asked to test `manual`. |
| "Needs you" detection | Matches "Do you want to" with "1. Yes" for Claude and "allow this" with "y/n" for Kiro. Inferred text. |
| The `get_usage` request | Experimental in the CLI. If the answer does not parse the meters show a dash. It starts a short `claude -p` about every 3 minutes while an agent tab exists. |
| `kiro-cli chat --list-sessions --format json` | Run from the home folder; the flag for all workspaces is not used. Kiro's own session files are scanned too. |
| The `cwd` of Claude transcripts | The folder of a Claude session comes from the first `cwd` field of its file. A file without one lists with no folder, so the folder filter hides it. |
| Everything drawn | Sizes, symbol names (`cup.and.saucer`, `dial.medium`, `cpu`, `checklist`), shadow direction, popup placement above the bar. |

## Leftovers for Rohit

- `rm -r` is blocked. Still present from earlier phases: `<scratch>/meowterm-selftest`, `<scratch>/p3run1.log` to `p3run4.log`, `<scratch>/p3_selftest_tail.zig`, the stale `docs/evidence/phase3-*` and `p3-*.png`, `~/Desktop/rig`, and the empty `~/Developer/meowterm` (`rmdir`).
- `scripts/phase1-check.sh`, `phase2-check.sh`, `phase3-check.sh` and `src/selftest.zig` still move the cursor. Not run.
- New source files: `src/ui/overlay.zig`, `overlay_layout.zig`, `agentbar.zig`, `historyui.zig`, `history_layout.zig`, `src/agent/` (`manager.zig`, `session_files.zig`, `control.zig`, `state.zig`, `listing.zig`, `bar_layout.zig`, `usage.zig`, `procinfo.zig`, `fsutil.zig`), `src/model/history.zig`. `src/ui/confirm.zig` shrank to one flag. `build.zig` links IOKit.
- Decisions that are yours: whether `agent-restore` should default to `ask` (it does), whether the usage meters should poll without a click (they do, every 3 minutes), and whether Kiro's 85 percent checkpoint stays off (it does).
