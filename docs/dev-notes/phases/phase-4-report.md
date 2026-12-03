# MeowTerm Phase 4 report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: DESIGN section 7 and section 10 Phase 4 (socket, protocol, `meow`, events), `meow theme` and `meow reload`, the Phase 3 leftovers `focus_sidebar` and `focus_pane`, and the added scope from KORE-LOOK section 1.3: R1 folder windows (W1, W2, W6) and R3 the bottom terminal panel.

## How the work was done

- The app was not launched, no screenshot was taken and no synthetic input was sent while building. No selftest driver or `scripts/phase*-check.sh` was used or written.
- All code was written first. Then `zig build test` and `zig build` ran, one at a time. `zig ast-check` (syntax only, no build) was used on files while writing.
- Result: `zig build test` passes, 84 of 84 tests. `zig build` compiles and signs `zig-out/MeowTerm.app`. The test run prints one line `[meowterm] ipc: refused a connection from uid 501` and Zig then prints `failed command: ...`. That is the expected log line of the uid test; the summary says `84/84 tests passed`.
- The `meow` binary was run twice against no server (`meow help`, `meow ping`): it prints the usage and "MeowTerm is not running" with exit 1. Nothing else was run.

## What was built

| Area | Where | Notes |
| --- | --- | --- |
| Protocol | `src/ipc/protocol.zig` | One JSON object per line with `id`. Replies `{"id":1,"ok":true,...}` or `{"id":1,"ok":false,"error":"..."}`. Unknown request fields are ignored. A line that does not parse gets an error reply that keeps the request id when it can be read. Strings are escaped. `shellJoin` quotes a command for the shell. Max line 1 MiB. |
| Dispatcher | `src/ipc/ops.zig` | One generic `handle(Host, ...)` used by the app and by the tests. Commands: `ping`, `ls`, `tab.new`, `tab.focus`, `tab.close`, `tab.rename`, `send`, `theme.ls`, `theme.set`, `theme.current`, `reload`, `folder.open`, `events`. A command without a tab acts on the caller's own tab (`from`, sent by the client from `MEOWTERM_TAB`). `tab.new` picks the window: named, else the caller's, else the key window. |
| Socket server | `src/ipc/server.zig` | Unix socket `~/Library/Application Support/MeowTerm/meowterm.sock`, mode 0600 in a folder of mode 0700. `getpeereid` check: another uid is closed before any read. A live socket at the path means a second MeowTerm and is refused; a stale file is replaced. One accept thread, one thread per connection, at most 64, idle 30 s, line cap 1 MiB. No thread touches the model: the app's handler posts to the main queue and waits on a pipe. |
| App host | `src/ipc/app_host.zig` | The real host: tab new/focus/close/rename, send (`ghostty_surface_text`), theme list from the same list the picker uses, `theme set` (same effect as Save in the picker: `theme = NAME` in the MeowTerm config, then reload), reload, folder open. Event bus and tab tracker live here. |
| Event stream | `src/ipc/events.zig` | `tab_created`, `tab_closed`, `tab_focused`, `tab_title` (from comparing the model after every change), `bell`, `notification`, `command_finished` (with `exit_code` and `duration_ns`). A subscriber is touched only on the main thread, written without blocking, and dropped when gone or too slow. At most 32. |
| Client | `src/ipc/client.zig`, `src/main.zig` | Same binary. `meow` (argv0), or `meowterm --meow ...`. `meow ls [--json]`, `tab new [--cwd] [--title] [--window] [--focus] [-- cmd args]`, `tab focus/close [ID]`, `tab rename [ID] TITLE`, `send [ID] TEXT [--enter] [--pane P]`, `theme ls/current/set NAME`, `reload`, `open DIR`, `events [--type T]`, `ping`, `--json` anywhere. `tab new` prints the new tab id. `tab new` defaults `--cwd` to where `meow` runs and does not change the focus unless `--focus` is given; new tabs go to the end of the list. Exit 0, 1 for a server error or no server, 2 for bad usage. |
| Environment | `surface_view.zig` | Each shell gets `MEOWTERM_TAB`, `MEOWTERM_PANE`, `MEOWTERM_SOCKET` (panel shells get no tab). |
| `meow` on disk | `scripts/bundle.sh` | `zig-out/bin/meow` is a symlink to `meowterm`. The app bundle is unchanged apart from the icon and folder document type below. |
| Ids | `model/workspace.zig` | Tab, pane and group ids are now unique in the whole process (one counter), so an id names a tab without naming its window. |
| `meow reload`, `meow theme` | `ops.zig`, `app_host.zig` | See above. `theme set` rejects names not in the list and names with a line break. |
| `focus_sidebar`, `focus_pane` | `keys.zig`, `sidebar.zig`, `focus.zig`, `commands.zig` | Default key for `focus_sidebar`: Cmd+Shift+E; `focus_pane` has no default key. In the sidebar Up and Down change tab, Return, Enter or Escape go back to the terminal, a click in a terminal also ends it. A hidden sidebar is shown first. Menu: View, "Focus Sidebar" and "Focus Terminal". The sidebar still refuses first responder for the mouse. |
| W2 | `main.zig`, `app.zig`, `bundle.sh` | `meowterm DIR`: if a MeowTerm answers on the socket it opens the folder and the new process exits; else the app starts and opens the folder. A folder dropped on the Dock icon or `open -a MeowTerm DIR` goes through `application:openFile:` (Info.plist declares `public.folder`). |
| R1 folder windows | `window.zig`, `workspace.zig`, `persist.zig`, `commands.zig`, `recents.zig` | Config `window-binding = folder` (default) or `plain`. A window may have a `folder`; its title is the folder name; new tabs always start in the folder. Opening a folder that has a window brings it to the front; else a window opens with the tabs the folder had when it was closed (`folders.json`, up to 50 folders), else with one tab in the folder. Cmd+O (File, "Open Folder…") uses an open panel. `plain` opens the folder as a tab of the current window. Recent folders (20, newest first) are kept in `state.json`. Tabs, groups and folder are saved with the window in `session.json`. |
| W6 reopen closed window | `window.zig`, `commands.zig` | The last closed window is kept in memory. Reopen Closed Tab (Cmd+Shift+T) with no closed tab left reopens that window. |
| R3 bottom panel | `ui/panel.zig`, `window.zig`, `workspace.zig`, `persist.zig`, `geometry.zig`, `look.zig` | A strip under the tab content, outside every tab. Model: `Window.panel` (visible, height, maximised, shells, active). Each shell is a pane with a Ghostty surface, so title, cwd, bell and close-confirm work. Header 32 pt with the `terminal` mark, the shell title and the buttons `pencil` (rename), `plus` (new), `chevron.down` or `chevron.up` (maximise), `trash` (delete), `xmark` (hide); shell list 150 pt at the right; a sash on the top edge resizes. Height: 240 pt or 40 percent, whichever is larger, minimum 120, tab content keeps 120. Keys: Ctrl+` show or hide (the first time it makes a shell), Ctrl+Shift+` new shell; menu Terminal has both and "Rename Terminal…". Shells start when the panel is first shown. Saved per window: visible, height, shell cwd and name (processes are not restored). Config: `panel-height` (0 = automatic), `panel-visible`. A shell that exits is removed; the last one hides the panel. |
| Config keys | `config.zig` | `window-binding`, `panel-height`, `panel-visible`. |
| App icon | `scripts/bundle.sh` | When `assets/icon/MeowTerm.icns` exists it is copied to `Contents/Resources/MeowTerm.icns` and `CFBundleIconFile = MeowTerm` is set; without the file the build still succeeds and the key is left out. Nothing under `assets/icon/` was touched. The bundle step runs `codesign` after this, and `codesign -v` passes. |

Parity rows named in the task:

| Row | State |
| --- | --- |
| D2 session restore of terminal tabs | Done in Phase 2 (`session.json`); Phase 4 adds folder, panel and per-folder storage to the same file. |
| D6 vertical sidebar and collapsed mode | Done in Phase 2 (`collapse_sidebar`); Phase 4 adds keyboard focus for it (`focus_sidebar`). |
| A1, A3 theme cards, apply live | Done in Phase 3; Phase 4 adds `meow theme ls/set/current` (A4). |
| W2 `kore <folder>` | Built (above). |
| I1 explorer sidebar | Not built. KORE-LOOK R5 puts the IDE features in Phase 6. |
| B3 drag does not change selection | Done in Phase 2 by design (selection happens on mouse up, 4 pt drag threshold); read in code again, not seen on screen. |

## Unit tests (`zig build test`, no window)

| Logic | Tests |
| --- | --- |
| Protocol encode and decode, error replies | `protocol.zig`: request parse, unknown fields ignored, bad JSON, not an object, no cmd, id salvage, string escaping, ok and error replies, shell quoting |
| Dispatch against an in-memory workspace | `ops.zig` with a fake host on the real model: ping and bad lines, `tab.rename` from the caller's tab and by id, `tab.new` ten times keeps focus and order and uses the caller's window, `tab.focus`, `tab.close`, `send` to a tab, a pane and a panel shell, `ls` (parsed back as JSON: windows, tabs, groups, folder, panel), theme commands (including a name with a line break), `reload`, `folder.open`, `events` |
| Client command parsing | `client.zig`: commands without an ID use `$MEOWTERM_TAB`, `tab new` defaults and `--`, `send` forms, `ls`, `theme`, `reload`, `events`, `open`, bad input messages |
| Peer uid rejection | `server.zig`: `peerAllowed` rule, and a real connection refused when the allowed uid differs (closed without a reply) |
| Real socket, headless | `server.zig` and `client.zig`: socket mode 0600 and folder mode 0700, request lines split and joined across writes, second server refused, stale file replaced, over-long line; end to end: client against the server against the fake host (rename from a tab then `ls --json`, ten background tabs with the focus unchanged, theme set and current, reload, error exit code), and no server gives exit 1 with a clear message |
| Event fan-out | `events.zig`: tracker raises created, title, focused and closed once each, event lines are valid JSON, the bus sends one line to every subscriber, drops a closed one, and drops one that never reads |
| Model | `workspace.zig`: ids unique across windows, a tab made without focus, panel shells (add, rename, title, close, hide when empty), folder; `persist.zig`: folder and panel round trip, closed folder windows stored and taken back once; `recents.zig`: newest first, once each, capped at 20, damaged file |
| Keys, config, geometry | `keys.zig`: new actions parse, default keys, shifted backtick, rebind; `config.zig`: new keys; `geometry.zig`: panel height (automatic, configured, maximised, short window), panel buttons and list rows |

Not covered by a unit test because they need AppKit: the panel drawing, the sidebar keyboard focus, folder window open and focus, Dock drop, the main-thread hop, surface creation with a command.

## Manual test checklist (Rohit, by hand)

Set up: run `zig-out/MeowTerm.app` (Terminal or `open`). To use `meow` on your PATH: `ln -s <repo>/zig-out/bin/meow ~/.local/bin/meow` (or any folder on PATH). Inside a MeowTerm tab, `echo $MEOWTERM_TAB $MEOWTERM_PANE $MEOWTERM_SOCKET` shows three values. Log: start the app from a terminal with `zig-out/MeowTerm.app/Contents/MacOS/meowterm` to see `ipc: listening on ...`.

DESIGN Phase 4 checks

1. Check 1: in a tab run `meow tab rename "build"`. That tab's row shows "build". `meow ls --json` lists it with `"title":"build"` and `"renamed":true`.
2. Check 2: run `for i in 1 2 3 4 5 6 7 8 9 10; do meow tab new -- sleep 5; done`. Ten tabs appear at the end of the list, the tab you were in stays selected, and each tab closes by itself when `sleep` ends after 5 seconds.
3. Check 3: in tab A run `meow events --type command_finished`. In another tab run `sleep 2`. A line with `"event":"command_finished"`, the tab id and `exit_code` 0 appears in tab A after 2 seconds. This needs Ghostty's shell integration in that shell; if nothing prints, run `meow events` without `--type` to see whether `bell` and tab events arrive.
4. Check 4: from another user, `sudo -u nobody <repo>/zig-out/bin/meow ls` does not list tabs (it cannot reach the socket). The folder is 0700 and the socket 0600: `ls -ld "$HOME/Library/Application Support/MeowTerm"` and `ls -l "$HOME/Library/Application Support/MeowTerm/meowterm.sock"`.

New commands

5. `meow ls` prints windows and tabs (`*` marks the active tab); `meow ls --json` prints one JSON line.
6. `meow tab new --cwd /tmp --title scratch`: a tab named "scratch" in `/tmp` opens in the background; `meow tab new --focus` selects it and brings the window front. The command prints the new tab id.
7. `meow tab focus ID` selects that tab; `meow tab focus` with no ID selects the tab it runs in. `meow tab close ID` closes it without a question.
8. `meow tab rename ID "x y"` and `meow tab rename ""` (an empty title brings the shell title back).
9. `meow send --enter "echo hi"` types the text and Return into the tab it runs in; `meow send ID "echo hi" --enter` into another tab; `meow send --pane PANE_ID "ls"` into a pane or a panel shell. Without `--enter` the text is typed but not run.
10. `meow theme ls` lists names; `meow theme current` prints the saved theme or `(from the Ghostty config)`; `meow theme set Nord` changes terminal and sidebar at once and writes `theme = Nord` to the MeowTerm config; `meow theme set Nope` fails with "no such theme".
11. `meow reload` does what Cmd+Shift+, does (change the theme in Ghostty's file first to see it).
12. `meow events` shows `tab_created`, `tab_focused`, `tab_title` and `tab_closed` while you open, select, rename and close tabs, and `bell` after `printf '\a'` in a tab.
13. With MeowTerm closed, `meow ls` prints "MeowTerm is not running" and exits 1. Start a second copy of the app while the first runs: its log says the socket is not started.

W2, R1 folder windows

14. `meowterm ~/Developer` with the app closed: the app starts and a window named "Developer" opens with a tab in that folder. Without a saved session no extra plain window opens.
15. With the app running, `meowterm ~/Developer` from a terminal: the existing "Developer" window comes to the front and the command returns. `meowterm /tmp` opens a second window named "tmp".
16. Drop a folder on the Dock icon (or `open -a MeowTerm ~/Developer`): same behaviour as 15.
17. In a folder window press Cmd+T: the new tab starts in the folder. Press Cmd+O, pick a folder: its window opens or comes front.
18. Open two tabs in the "tmp" window, close the window, then `meowterm /tmp`: the window returns with those two tabs. Quit and relaunch: folder windows come back with their tabs.
19. Close a window, press Cmd+Shift+T in another window with no closed tab to reopen: the closed window returns.
20. Set `window-binding = plain` in the MeowTerm config and reload: `meowterm /tmp` opens a tab in the current window instead.

R3 bottom panel

21. Ctrl+` shows the panel with one shell and gives it the keyboard; Ctrl+` again hides it and the tab terminal takes the keyboard back. The shell keeps running while hidden.
22. Header: `plus` or Ctrl+Shift+` adds a shell (it appears in the list at the right); click a list row to switch; `pencil` or Terminal, "Rename Terminal…" renames it; `trash` ends the shell (asks first if something runs); `xmark` hides the panel; the maximise button toggles between full height and the normal height.
23. Drag the line at the top of the panel: the height follows, stops at 120 pt and keeps 120 pt for the tabs. Quit and relaunch: height, shell count, names and folders return (new shells, not the old processes).
24. `exit` in a panel shell removes it; with the last one gone the panel hides.
25. `echo $MEOWTERM_TAB` in a panel shell prints nothing; `meow ls` shows the shells under the window's `panel`.

Sidebar keyboard

26. Cmd+Shift+E: Up and Down move between tabs, Return or Escape return to the terminal and typing works at once. A click in a terminal also ends it. If the sidebar was hidden it appears.

App icon

27. The Dock and Finder show the cat icon from `assets/icon/MeowTerm.icns`. If the icon cache is stale, `touch zig-out/MeowTerm.app` then relaunch.

## Not checked

- Nothing was seen on screen. The socket server, protocol, dispatcher, client, event bus, model, persistence and geometry are compiled and unit tested; the AppKit parts (panel, folder windows, sidebar keyboard focus, Dock drop, open panel, the main-thread hop, surface creation from `meow tab new -- cmd`) are compiled only.
- Whether Ghostty runs `command` through the shell as assumed for `meow tab new -- cmd args` (the words are quoted for a shell), and whether `ghostty_surface_text` with a trailing `\r` runs a command like Return (`meow send --enter`).
- Whether `command_finished` arrives in the user's shell setup (needs shell integration, as DESIGN says).
- Panel: surfaces are positioned in the column above the panel view; the z-order, the focus handoff between panel and tabs, and the resize of Ghostty surfaces inside the panel were not observed.
- `application:openFile:` for a Dock drop and the `CFBundleDocumentTypes` entry; macOS may need a re-registration (`touch` the app) before the Dock accepts folders.
- Behaviour with `theme set` while the theme picker has an unsaved preview: the preview ends and the picker's state is not updated until it is reopened.
- No test of the tab-move, window-close or quit paths with an event subscriber attached.

## Not built

- From DESIGN section 7: `meow tab move`, `tab badge`, `tab icon`, `tab color`, `meow group ...`, `meow notify`. They were not in this phase's list.
- KORE-LOOK section 3.4 look diff (not applied, as instructed). The new panel uses the existing `look.zig` values plus a new `panel` block with Kore's numbers; the sidebar's own strip still draws text glyphs instead of the section 4.1 symbols.
- Open Recent menu, Welcome window and Dock menu (R2): the recents list is stored but nothing reads it yet.
- Panel: per-shell draft and history, an inline rename (a dialog is used), a keyboard focus ring in the sidebar, a panel per tab.
- Removing the socket file on quit (a leftover file is replaced at the next start), a server-side event filter (the client filters with `--type`), `meow` tab targeting by title.
- Whole-UI zoom (R4), IDE features (R5), board tabs (R6), horizontal tab strip (R7), group icon images (R8).
- I1 explorer sidebar.

## Leftovers for Rohit

- `rm -r` is blocked. Still present from earlier phases: `<scratch>/meowterm-selftest`, `<scratch>/p3run1.log` to `p3run4.log`, `<scratch>/p3_selftest_tail.zig`, and the stale `docs/evidence/phase3-*` and `p3-*.png`.
- `scripts/phase1-check.sh`, `phase2-check.sh` and `phase3-check.sh` still exist and still move the cursor. They were not run.
- No temporary files from this phase remain: the socket tests create and remove their own folders under `/tmp` (`/tmp/mt-ipc-<pid>-<name>`).
- `zig-out/bin/meow` is a symlink created by `scripts/bundle.sh`; put your own link on PATH if you want `meow` everywhere.
