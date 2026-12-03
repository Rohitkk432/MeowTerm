# MeowTerm Phase 2 report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: DESIGN section 10 Phase 2 plus the KORE-PARITY rows recommended for Phase 2. Theme picker and config keys are not built (Phase 3); defaults are used.

All input in the checks is synthetic: `NSEvent` key and mouse events sent through `NSApp sendEvent:` or `NSWindow sendEvent:`, so `performKeyEquivalent:`, the key table, `keyDown:` and the sidebar's mouse handlers run as for a user. Real hardware input needs an Accessibility grant that this host does not have. Screenshots come from `screencapture -l`. The app was not always the active app during the last runs (log lines say "app inactive"); the selftest then calls `performKeyEquivalent:` on the window directly, as in Phase 1.

## Summary

| Check | Result | Evidence |
| --- | --- | --- |
| DESIGN P2.1 model unit tests (move, group, ungroup, close active, close last, reopen, rename vs OSC title) | Pass, 27 of 27 tests in `zig test src/tests.zig`; 19 of them in the model (`zig test src/model/workspace.zig`), no leaks | command output below |
| DESIGN P2.2 30 steps, typing focus never lost | Pass, 30 of 30 | `docs/evidence/phase2-results.txt`, `phase2-app-a.log` |
| DESIGN P2.3 badge in a background tab appears and clears | Pass | `p2-badge.png`, `p2-badge-cleared.png`, log lines `badge: tab 18 has activity`, `badge=true`, then `badge=false` |
| DESIGN P2.4 quit and relaunch restores tabs, groups, cwd | Pass | `phase2-session.json`, `phase2-app-b.log`, `p2-restored.png`, `restore: pwd ... = /tmp` |
| Kore bugs B1 to B9, B12 | See table below | |

Run everything with `sh scripts/phase2-check.sh` (about 4 minutes; builds, runs A, quits through Cmd+Q, relaunches for B, writes `docs/evidence/phase2-*`). It moves an existing `session.json` aside and puts it back. Unit tests: `zig build test`.

## Check 2: how the 30 steps prove focus

After each step the selftest does two things. It logs the model's active pane next to the pane that is first responder (`focus-check N expect pane X first responder pane Y match=true`). It then types `echo ok-N-$MEOWTERM_PANE >> file` into the window. Each shell knows its pane id through the `MEOWTERM_PANE` variable. The driver compares each line in the file with the pane the model expected. Result: 30 of 30 lines arrived, in the right pane, and all 29 logged focus lines in run A read `match=true`.

Steps covered, in order: 4 new tabs (Cmd+T), click select, drag onto a tab with the 300 ms dwell (new group, inline name `work`), a second group (`play`), drag into a group between two members, drag out to the end, rename while a loop prints 1200 lines (double click, type `build`, Enter), close the active tab with its row button, close a group from its header, reopen (Shift+Cmd+T), fold and unfold, Cmd+2, Ctrl+Tab, Ctrl+Shift+PageDown, hide and show the sidebar (Cmd+backslash), collapse and expand (Shift+Cmd+backslash), colour and icon for a tab and a group, three splits (Cmd+D, Shift+Cmd+D, both arriving as `NEW_SPLIT`), goto split, Cmd+W on a pane, a second window (Cmd+N) and its close (Shift+Cmd+W), `cd /tmp`.
Screenshots: `p2-initial`, `p2-dwell` (outline on the target row while dragging), `p2-group-rename` (inline editor), `p2-groups`, `p2-rename-while-output`, `p2-folded`, `p2-sidebar-hidden`, `p2-sidebar-collapsed`, `p2-looks`, `p2-splits`, `p2-badge`, `p2-badge-cleared`, `p2-two-windows`, `p2-restored`.

## Check 4: restore

Run A ends with 5 tabs in one window: group `work` (orange, cat icon) with two tabs, the first with colour green and a box icon, then three top-level tabs, one named `build` with 2 panes, and the active tab at `/tmp`. Run B logs the same structure after relaunch: group name, colour, icon, rename, 2 panes, cwd `/tmp`, active tab. Typing `pwd` in the restored active tab wrote `/tmp`. The file written after every change is `~/Library/Application Support/MeowTerm/session.json` (copy in `docs/evidence/phase2-session.json`). It holds windows with frame and sidebar state, items, groups, titles, icons, colours, split layout and each pane's cwd. Writes go to a temporary file and are renamed. The model, the JSON round trip, and a bad file are unit tested.

## Kore bugs

| Bug | How MeowTerm avoids it | Shown by |
| --- | --- | --- |
| B1 focus lost after click or rename | `focus.zig` is the only caller of `makeFirstResponder:` (`grep -rn makeFirstResponder src` finds only that file). `window.changed` ends with `focusActive` after every model change. The sidebar view does not accept first responder. The rename editor gets focus through `focus.editor`; when it ends, `afterEdit` runs `changed`, which refocuses the pane. | 30 of 30 focus checks, including click, drag drop, rename while output prints, close, fold, sidebar toggle, splits, new window |
| B2 flash or jump on tab switch | Every surface stays a subview of one container for its life. Switching sets hidden and `ghostty_surface_set_occlusion`, guarded so it only runs on change. A surface is removed only when its pane no longer exists. | `window.zig` `layoutTab`, `surface_view.zig` `setVisible`. No flicker measurement was made; not checked on screen frame by frame |
| B3 drag switches the tab, click or drag misfires | One `mouseDown:` and one `mouseUp:` handler. Drag starts at 4 pt; selection happens on mouse-up without a drag only. | Unit test `drag starts at 4 points`. In the 30 steps the active tab stayed the same through four drags (log shows `active tab` unchanged) |
| B4 wrong drop spot after scroll | `geometry.targetAt` computes row and zone from the pointer, the scroll offset and one row height. `Window.dropPlace` turns a row and side into a move target. No stored frames. | Unit tests `row and zone come from arithmetic, with a scrolled list` and `drop places come from row arithmetic`. Scrolling with the wheel is built but was not exercised by a check |
| B5 tab leaves a group, group splits | One structure: items are a tab or a group that owns its tabs. `extract` deletes a group that loses its last tab. No repair pass. | Tests `a group can never be empty or split`, `group two tabs...`, `ungroup keeps the tabs in place`; `Window.check()` runs after most tests |
| B6 number keys and fold | Number keys address visible rows top to bottom. Fold changes only on explicit fold or when a hidden tab is selected. | Test `fold: header plus the active tab stay, selecting a hidden tab unfolds`, test `cycle wraps and skips hidden tabs`; Cmd+2 and Ctrl+Tab in the 30 steps |
| B7 close selects a poor neighbour | One function: the tab now at the same index, else the last. | Test `close the active tab selects the right neighbor, then the last`; step "close the active tab" |
| B8 quit loses tabs | The session is written after every change; cwd comes from the `PWD` action. | Check 4 |
| B9 close kills `vim` silently | Close tab, close group, close window and quit ask through `ghostty_surface_needs_confirm_quit` and `ghostty_app_needs_confirm_quit`. Log: `needs_confirm_quit ... = false` at a prompt, `= true` with `sleep 40` running; closing answered no left the tab, answered yes closed it. The dialog itself (NSAlert, Cancel default) was not shown: the selftest answers without a dialog. | `phase2-app-a.log` lines `confirm: "Close this tab?" answered no/yes` |
| B12 identical tabs, no rename | Tab title is `user_title`, else the shell title, else the cwd folder. A rename wins over later shell titles. Rename, icon (12 presets or typed emoji) and colour (8) for terminal tabs through the row menu and inline editor. | Test `rename beats the shell title...`; steps for rename (`build`), colour and icon; `p2-looks.png` |

## Parity rows built

| Rows | State |
| --- | --- |
| T1 toggle, T2 width, T3 collapsed | Built. Cmd+backslash hides, Shift+Cmd+backslash collapses to 44 pt (icon or number only), drag the divider between 160 and 360 pt. Width, visibility and collapsed state are saved. No width slider (settings window is Phase 5). |
| T4 rows, T5 title, T6 rename, T7 menu | Built. 30 pt rows, number 1 to 9 or icon, close button on hover and on the active row, badge dot. Context menu: Rename, Tab Icon, Tab Colour, New Group, Add to Group, Remove from Group, Close Tab. `tab-title` modes are Phase 3: the default (shell title, then cwd folder) is the only mode. |
| T8, T9 keys | Cmd+1 to 8 and Cmd+9 (last), Ctrl+Tab, Ctrl+Shift+Tab, Cmd+Shift+brackets, Ctrl+Shift+PageUp and PageDown. Fixed table, rebinding is Phase 3. |
| T10, T11 drag and dwell | Built. 4 pt threshold, accent drop line, outline in the group colour after 300 ms over a tab, haptic tick. The dragged row follows the pointer. Dragging is within one window. No auto-scroll while dragging near an edge. |
| T12 to T15 | New tab at the end with the active tab's cwd (the `new-tab-position` default in DESIGN is `after-current`; the model supports both, the key is Phase 3). Close, reopen (20 closed tabs kept; cwd, title, icon, colour and old place restored, not the process), quit and close confirmations. |
| G1 to G4, G7 | Groups with name, 8 colours, emoji icon, fold, count, close button. Group header menu: Rename, Colour, Icon, New Tab in Group, Fold, Ungroup, Close Group. **Difference:** this is a context menu and an inline editor, not the popover Kore has. A newly made group opens its name editor. |
| G6 whole-group drag | Built (`Window.moveGroup`, unit tested). A drag of a header was not run in the 30 steps; only the model test covers it. |
| L1, L2, L4 | Built; stored in the session with the tab. The "Other…" emoji prompt exists but was not run. |
| N5 badge | Built for bell, desktop notification and command finished in a non-active tab. Sound and Dock bounce are Phase 3. |
| X2 | Built (`closeExited`: a shell that exits closes its tab, not remembered). **Not run in a check.** The model path has a unit test (`reopen ... an exited shell is not remembered`). |
| Windows rows marked 2 (W1, W7) | Several plain windows (Cmd+N, Shift+Cmd+W), each with its own model and sidebar; all saved in the session. |
| Splits | `NEW_SPLIT` creates a pane (right or below), `GOTO_SPLIT` moves the active pane, Cmd+W closes the pane and the tab with its last pane. Layout comes from `model/panes.zig` with a 1 pt gap. |

## What is not done or differs

- Split dividers cannot be dragged (ratio fixed at 0.5). `NEW_SPLIT` left and up place the new pane right and below. `GOTO_SPLIT` up, down, left and right behave as previous and next.
- No popover for group editing (menu instead). No image icons (emoji only, as decided).
- No VoiceOver labels (Phase 5). No tooltips.
- The sidebar is hand drawn, not the `NSOutlineView` DESIGN recommends: drop positions by arithmetic and a single mouse handler were easier to do exactly that way. DESIGN section 4 allowed this if the outline view's drop feedback was too limited.
- Active row colour is `surface_raised` (as in Phase 1), not `surface` as KORE-PARITY T4 says, for contrast.
- Not exercised: wheel scrolling of a long list, the "Other…" emoji prompt, a header drag, the real NSAlert, shell exit, a second display, Cmd+Q with a running process through the real dialog, the notification banner (still blocked by the macOS permission from Phase 1).
- Selftest only: `confirm.auto_answer`, `MEOWTERM_SELFTEST`. `scripts/phase1-check.sh` no longer works: `src/selftest.zig` was replaced by the Phase 2 driver (the Phase 1 evidence files in `docs/evidence/p1-*` stand). A copy of the Phase 1 selftest is at `<scratch>/selftest_p1.zig`.
- Session rule: closing the last window by hand leaves its tabs in the session (like quit); a window closed because its last shell exited, or one of several windows, is removed from it.

## Code added

`src/model/{panes,workspace,persist}.zig` (pure, tested), `src/ui/{geometry,commands,confirm,session}.zig`, rewritten `src/ui/{window,sidebar,keys,focus}.zig` and `src/selftest.zig`, changes in `surface_view.zig`, `actions.zig`, `runtime.zig`, `app.zig` (menu, quit confirm, restore), `theme.zig` (group colours from the palette, A6, tested), `build.zig` (test root is now `src/tests.zig`). Each shell gets `MEOWTERM_TAB` and `MEOWTERM_PANE`.

## Leftovers for Rohit (rm -r is blocked)

- Everything listed in `docs/phase-1-report.md` still applies, plus `<scratch>/meowterm-selftest` (grown with logs), `<scratch>/p2run*.log`, `selftest_p1.zig`, `phase1-check_p1.sh`.
- I deleted `~/Library/Application Support/MeowTerm/session.json` (a file, left by the last test run) so your first launch starts clean. The app creates the folder.
- `rmdir ~/Developer/meowterm` from Phase 1 if it is still there.
