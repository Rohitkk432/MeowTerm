# MeowTerm Phase 5 report

Date: 2026-12-01. Project: `<repo>`. Nothing is committed.
Scope: the "Not built" and "Not checked" sections of the Phase 3, Phase 4, Look and Agent reports, except R5 (IDE), R6 (boards) and R7 (horizontal strip), which stay in Phase 6.

## How the work was done

- MeowTerm and Kore were not launched, quit or opened. No screenshot, no synthetic input, no `scripts/phase*-check.sh`, no selftest run. No real `claude` or `kiro-cli` session was started. No subagents, no commits.
- Only `zig build` and `zig build test` ran, one at a time. Both pass (206 test blocks in `src`, all earlier phases included).
- All AppKit code is compiled only. Nothing below has been seen on screen.
- **Quit and relaunch MeowTerm to see this build.** `scripts/bundle.sh` moves the new files into `zig-out/MeowTerm.app` without rewriting the running executable. Settings > Text > Restart has a new "Relaunch" button for the next time.

## What was built

### Agent leftovers

| Item | What it does | Where |
| --- | --- | --- |
| Provider logos | Kore's two SVGs (`Logos.swift`: Claude in its own colour, Kiro as a template) are in `assets/logos/`. `bundle.sh` copies them to `Resources/logo-claude.svg` and `logo-kiro.svg`. They replace the colour dots on the sidebar mark of an agent tab, the launch buttons of the agent bar and the history rows. A template logo is tinted by replacing `currentColor` before NSImage loads it. A coloured dot stays as fallback when the file is missing or does not load. | `src/logos.zig`, `ui/draw.zig` `providerLogo`, `sidebar.zig`, `agentbar.zig`, `historyui.zig`, `scripts/bundle.sh` |
| Two-height agent rows | A tab with an agent that has a detail line is 44 points high (`look.sidebar.agent_row_h`): name above, detail line below, a 14 point provider logo as the mark. Other rows stay 30. Geometry takes the tall tab ids of the window being drawn or hit-tested. | `ui/geometry.zig` `setTall`, `agent/manager.zig` `tallTabs`, `ui/sidebar.zig` |
| Working dot on a folded group | A folded group whose members include a working agent shows a 6 point accent dot left of its count (a corner dot when the sidebar is collapsed). | `sidebar.zig`, `manager.zig` `groupWorking` |
| `meow agent claude\|kiro [--resume ID] [--cwd D]` | Opens a new tab (window folder, else default folder, else the cwd of `meow`) and types the start command, or resumes a session through the same path as the history list. Session ids are limited to letters, digits, `-` and `_`. | `ipc/ops.zig`, `client.zig`, `manager.zig` `startInNewTab` |
| `meow history [--json]` | Lists sessions, newest first, at most 200: provider, id, title, folder. Uses the last scan, or scans the CLIs' own files at once (no helper process). | `manager.zig` `historyNow` |
| Sub-agent transcript in a tab | Right-click an agent tab: "Open Sub-agent Transcript" lists up to 20 `agent-*.jsonl` files (id and age). A pick opens a new tab that shows the transcript as `role: text` in `less`, rendered by a small perl script from the system perl (`~/Library/Application Support/MeowTerm/subagent-view.pl`). Claude only. | `agent/subagents.zig`, `manager.zig` `openSubAgent`, `sidebar.zig` |
| `agent-path` | Folders (separated by `:`) go in front of PATH inside the login shell of every helper command (list sessions, list models, command lookup, usage). | `agent/control.zig` `pathPrefix`, `manager.zig` `shellLine`, `usageWorker` |
| Approval sound and bounce keys | `notify-approval-sound` and `notify-approval-bounce`, with their own card "An agent needs you" in Settings > Notifications. Unset, they follow the notification pair, so nothing changes until you set them. A "needs you" state now raises the `approval` kind (critical bounce). | `alert_policy.zig` `pair`, `config.zig`, `model/settings.zig`, `notify.zig` |
| Tooltip and overlay fade out | Tooltip, context menu, dialog, popover and dim scrim fade out over 0.15 s (Kore `Motion.fade` is "overlays in and out"). Reduce Motion removes fade in and fade out. | `ui/overlay.zig` `fadeOutRemove`, `reduceMotion` |
| Click outside passes through | A click outside a menu, or outside a popover without dim, closes it and goes on to what is under it (Kore's `OptionsMenu.handle` returns the event). A right click opens the next menu at once. A dialog or a dimmed panel still swallows it. The history button is left out so one click closes the panel and does not reopen it (KORE-AGENT 3.5). | `overlay.zig` `scrimDown`, `historyui.zig` `keepClosed` |
| Safer restore after restart | `agent-tabs.json` now also keeps each pane's folder and the window's folder. A record types its command only into the tab that is at the saved place **and** has the saved folder, or else the one free tab with that folder. Two candidates, none, or a taken tab: nothing is typed and the log says so. Old records without a folder still work by place. | `agent/restore_match.zig`, `manager.zig` `restoreTab` |
| Selftest compiles against the new modals | `overlay.confirm` answers at once when `confirm.auto_answer` is set, so the selftest no longer waits for a click. It was not run. | `ui/confirm.zig`, `overlay.zig` |

### Look leftovers

| Item | What it does | Where |
| --- | --- | --- |
| Zoom for the panel, Welcome and Settings | The bottom panel's sizes go through `look.z`. Welcome and Settings are drawn at 100 percent and scaled as a whole: the window is `scale` times the base size and the content view's bounds stay at the base size. A zoom change refits both windows. | `ui/geometry.zig`, `panel.zig`, `zoom.zig` `fitWindow`, `welcome.zig`, `settings.zig` |
| `meow tab new` and the default folder | Run outside MeowTerm, `meow tab new` sends no cwd; the app uses the window folder, then the default folder. Run inside a MeowTerm tab it still starts where `meow` runs. Same for `meow agent`. | `client.zig`, `ipc/app_host.zig` |
| M3 full-screen title row | In full screen the title row and the content move down by the part of the macOS title bar that has slid in (measured from the title bar container as Kore does, `TitleBarReach`) and come back when it leaves. | `ui/window.zig`, `geometry.titleReach` |
| M7 and M8 | The sidebar context menu was already drawn by the overlay kit. Menus now have Kore's four accent corner marks (1.5 point arms, up to 20 points, growing from the middle of each arc over 0.18 s, at once under Reduce Motion). | `overlay_layout.zig` `cornerMark`, `draw.zig` `cornerMarks`, `overlay.zig` |
| M11 row motion | Rows glide to their new place and new rows fade in over 0.15 s ease-out; off under Reduce Motion and while dragging. | `ui/rowanim.zig`, `sidebar.zig` `trackRows` |
| Light and dark theme pair | On the Appearance page, "Use as light" and "Use as dark" make the previewed theme that half of `theme = light:A,dark:B`. The other half keeps what the file had (its half of a pair, the single theme, or the chosen one). | `model/themelist.zig` `withSlot`, `ui/themes.zig` `useAs` |
| Relaunch button | Settings > Text > Restart: quits (with the usual question when something runs) and opens the app again with `open -n` after the quit. Only inside an app bundle. | `model/settings.zig` `relaunchLine`, `commands.zig` `relaunch`, `app.zig` |

### Earlier phases

| Item | What it does | Where |
| --- | --- | --- |
| R8 group image icon | Group icon from a file (Open panel) or an http or https link. Limits as Kore: 5 MiB, status 200, must be a PNG, JPEG, GIF, WebP, BMP or TIFF by its first bytes and decode in NSImage. Stored under `~/Library/Application Support/MeowTerm/GroupIcons/<random>.<ext>`; the icon string is `img:<name>` and the name cannot leave that folder. The link is fetched by `curl` on a worker thread (15 s, 5 MiB, redirects limited to http and https). Entry points: group context menu "Icon > Image…", and the group popover (link field, "Image…", "Fetch"). Kore's message on failure. | `model/groupicon.zig`, `ui/groupimage.zig`, `grouppop.zig`, `sidebar.zig` |
| `meow tab move`, `badge`, `icon`, `color` | `move [ID] --to N \| --by N \| --group G \| --out`; `badge [ID] [on\|off]`; `icon [ID] TEXT\|none`; `color [ID] 0-7\|none`. | `ops.zig`, `client.zig`, `workspace.zig` `moveToFlat` |
| `meow group ...` | `new [ID] [NAME] [--color N]`, `add G [ID]`, `remove [ID]`, `rename G NAME`, `color G N`, `icon G TEXT\|none`, `fold G`, `unfold G`, `ungroup G`. | same |
| `meow notify TITLE [BODY] [--tab ID]` | Posts a desktop notification. | same, `notify.zig` |
| Tab by title | Anywhere a tab id is taken, `@TITLE` picks the tab with that title (case ignored). Two matches: an error, no guess. An id wins. | `ops.zig` `pickTab`, `client.zig` `tabArg` |
| Event filter on the server | `meow events --type a,b` sends only those events; the app filters, not the client. | `ipc/events.zig` `Sub`, `app_host.zig` |
| Socket file removed on quit | `applicationWillTerminate:` unlinks it. The crash handler unlinks it too. | `app_host.zig` `stop`, `crashlog.zig` |
| Config file watcher | The MeowTerm config and Ghostty's config files are checked once a second (modification time, size, existence). A change runs the same reload as Cmd+Shift+,. A reload the app started itself does not trigger a second one. | `confwatch.zig`, `runtime.zig` `startWatching` |
| Click on a notification | The notification identifier carries the window and tab (`mt.<win>.<tab>.<uuid>`); a click activates the app and selects that tab. Works for terminal notifications and `meow notify`. | `notify_id.zig`, `notify.zig`, `app_host.zig` `clickTab` |
| VoiceOver | Sidebar rows (tab: title, place, selected, group, activity, agent state; group: size, collapsed, working), menu items and dialog title, body and buttons are accessibility elements with labels and Press. | `ui/a11y.zig`, `a11y_text.zig`, `sidebar.zig`, `overlay.zig` |
| Crash-safe persist | `session.json` is written through a temporary file, flushed to disk (`fsync`), and the previous file is kept as `session.json.bak`. At launch a torn or unparsable file falls back to the backup. | `paths.zig` `writeAllKeep`, `readWithBackup`, `ui/session.zig` |
| Crash log | SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP and SIGABRT (a Zig panic ends in abort) write the signal, time and stack to `~/Library/Logs/MeowTerm/crash.log`, remove the socket file, then let the system finish the crash. | `src/crashlog.zig` |
| DMG script | `scripts/dmg.sh [version]` makes `zig-out/MeowTerm-<version>.dmg` (app and Applications link, compressed, verified). Run `zig build` first. Ad-hoc signed, not notarised. | `scripts/dmg.sh` |

### Other leftovers that were small

| Item | What changed |
| --- | --- |
| Open Recent | File > Open Recent lists up to 10 recent folders (rebuilt when the menu opens) and "Clear Menu". |
| Inline rename in the panel | Rename Terminal edits the name in the shell list. The dialog stays as the fallback when the list is not on screen. |
| Keyboard focus ring in the sidebar | While `focus_sidebar` has the keyboard, the active row gets an accent ring. |
| Theme card hover | A card under the pointer gets a raised footer and a stronger border. |
| X11 colour names in card previews | 22 common names (and hex) in theme files. All 819 bundled themes use hex, so this only matters for hand-written themes. |

## Unit tests (`zig build test`)

| Logic | Tests |
| --- | --- |
| New `meow` commands, `@TITLE`, `agent.start`, `history`, `notify`, group commands, move, badge, icon, colour | `ipc/ops.zig` (move by position, step, into a group and out; badge, icon, colour and their limits; every group verb; notify; agent start refusal; history reply; title picking and ambiguity), `ipc/client.zig` (every new command line, `@title`, `--type a,b`, no cwd outside MeowTerm) |
| Event filter | `ipc/events.zig` (a filtered subscriber gets only its events; too long a filter refused; event name read) |
| Tab move by position | `workspace.zig` through `ops.zig` |
| Notification identifier | `notify_id.zig` |
| Session write, backup and fallback | `paths.zig` (real files in `/tmp`) |
| Config watcher | `confwatch.zig` (create, change, remove, rebase) |
| Crash log text and path | `crashlog.zig` |
| Provider logo tint | `logos.zig` |
| Tall rows | `ui/geometry.zig` (pitch, tops, hit) |
| Title bar reach | `geometry.zig` |
| Row motion | `ui/rowanim.zig` (glide back, fade in, off, quiet when unchanged) |
| Corner marks | `overlay_layout.zig` (arm size, trimmed arm, progress) |
| Approval pair | `alert_policy.zig`, `config.zig` |
| `agent-path` | `agent/control.zig` |
| Restore targeting | `agent/restore_match.zig` (place and folder agree, folder finds a moved tab, ambiguity, taken, old records) |
| Sub-agent list and viewer command | `agent/subagents.zig` |
| Group image rules | `model/groupicon.zig` (type sniffing, 5 MiB, links, names that cannot escape the folder) |
| Theme pair, X11 names | `model/themelist.zig` |
| Relaunch command | `model/settings.zig` |
| VoiceOver wording | `ui/a11y_text.zig` |
| Recents clear | `model/recents.zig` |

Not unit tested (AppKit, compiled only): everything drawn or wired to a view, the notification click, the full-screen reach, the fade, the pass-through, zoom fitting, the file and link pickers, the accessibility elements, the Open Recent menu, the panel field, the title row move, the DMG script (not run), the crash handler.

## Manual test checklist (Rohit, by hand, after quitting and relaunching)

Agents (use real tabs; I started none)

1. Open a Claude tab and a Kiro tab with the agent bar. The mark in the sidebar row is the provider logo, the row is two lines high, the bar's launch buttons show logos. If you see dots instead, the SVG did not load (see "Not checked").
2. Put an agent tab in a group and fold the group while the agent works: a dot sits left of the count.
3. Right-click an agent tab that ran sub-agents: "Open Sub-agent Transcript" lists them; a pick opens a tab with the text in `less` (q leaves).
4. `meow agent claude` from another terminal: a new tab opens and the start command is typed. `meow agent claude --resume <id from meow history>` resumes it. `meow history --json` is valid JSON.
5. Set `agent-path = /opt/homebrew/bin` in the MeowTerm config: the history list and model list still load. Set a wrong value and a missing CLI is reported as before.
6. Set `notify-approval-sound = Glass` and `notify-approval-bounce = true`; with another app in front, an agent that needs you plays Glass and bounces until you come back. A finished turn still uses the "command finishes" pair.
7. Quit with two agent tabs, change the tab order or close one, relaunch with `agent-restore = ask`: the command is typed only into the tab with the same folder, never into another. With two tabs in the same folder and the order changed, nothing is typed.
8. Open a context menu, then hover a tab: the menu and the tooltip fade out. Click on another tab with the menu open: the menu closes and the tab is selected in the same click. With the history panel open (not the modal), click the history button: it closes and stays closed.

Look

9. Cmd+= twice: the bottom panel, the Welcome window (File > Welcome Window) and Settings (Cmd+Opt+,) all grow; Cmd+0 resets.
10. `meow tab new` from another terminal app, with `default-folder = ~/Developer` set: the new tab starts in `~/Developer` (or the window's folder).
11. Full screen (green button): move the pointer to the top; the title row and the content move down with the macOS bar and come back when it leaves.
12. Open a context menu: four accent corner marks grow in at the corners. System Settings > Accessibility > Display > Reduce motion on: they appear at once, and rows, fades and glides stop animating.
13. Add a tab, close one, drag one: rows glide to place; new rows fade in.
14. Appearance page: pick a light theme, "Use as light"; pick a dark one, "Use as dark". `~/.config/meowterm/config` has `theme = light:A,dark:B`. Switch the macOS appearance: the terminal follows.
15. Settings > Text > Restart > Relaunch: MeowTerm quits and opens again with its tabs.
16. Theme cards: hover one, the border and footer change. A theme file with `background = Dark Gray` previews dark grey.
17. File > Open Recent lists folders; a pick opens that folder's window; Clear Menu empties it.
18. Right-click the group header or use the group menu: Icon > Image… picks a PNG; the group shows it. In the popover, paste `https://…/x.png` and press Fetch. A non-image link, a link over 5 MiB, or an `ftp://` link shows "Couldn't fetch an image (http/https, under 5 MB)".
19. With the sidebar focused (Shift+Cmd+E) the active row has an accent ring; Escape or `focus_pane` removes it.
20. Rename Terminal in the bottom panel edits the name inline; Escape cancels.

Commands

21. `meow tab move --to 1`, `meow tab move --by 1`, `meow tab move 5 --group 2`, `meow tab move --out` (use ids from `meow ls`).
22. `meow tab badge`, `meow tab badge off`, `meow tab icon 🔥`, `meow tab icon none`, `meow tab color 3`, `meow tab color none`.
23. `meow group new 4 work --color 2`, `meow group add 7 5`, `meow group rename 7 play`, `meow group icon 7 🚀`, `meow group fold 7`, `meow group unfold 7`, `meow group remove 5`, `meow group ungroup 7`.
24. `meow tab focus @build` (a tab titled "build"); two tabs with that title give an error.
25. `meow notify "Build done" "all green"`: a banner appears. Switch to another app, click the banner: MeowTerm comes forward on the tab that ran the command.
26. `meow events --type bell,tab_closed` shows only those events.
27. Quit MeowTerm: `ls ~/Library/Application\ Support/MeowTerm/meowterm.sock` is gone.
28. Edit the MeowTerm config (a theme or a keybind) in an editor and save: MeowTerm reloads within about a second, no keypress.

Safety

29. Quit, then truncate `session.json` by hand (`: > session.json`), start: the tabs come back from `session.json.bak`.
30. Crash log: `kill -SEGV <pid of meowterm>` writes an entry to `~/Library/Logs/MeowTerm/crash.log` (last step; it ends the app).
31. `zig build && scripts/dmg.sh`: `zig-out/MeowTerm-0.1.dmg` opens with the app and an Applications link.

VoiceOver

32. VoiceOver on (Cmd+F5): in the sidebar each row reads like "build, tab 2 of 5, selected, in group work"; a menu reads its items; a dialog reads the title and body and offers its buttons. VO+Space on a tab row selects it.

## Not built

| Item | Reason |
| --- | --- |
| Settings "Vertical tabs" switch | Kore's switch picks between the top tab row and the sidebar. MeowTerm has only the sidebar (the top strip is R7, excluded), so the switch would have one position. It arrives with R7. |
| Panel per tab (Phase 4 list) | Kore's panel belongs to the window (KORE-LOOK section on the panel), as MeowTerm's does. No evidence for a panel per tab; not built. |
| Per-shell draft and history in the panel (Phase 4 list) | Each shell is its own live Ghostty surface, which keeps its line and history. Nothing to add. |
| Image icons from `meow group icon` | The command takes text only; images come from the menu and the popover. |
| Fade out of a removed row, and fade of the popover corner marks | Only glides and fade in for rows, and corner marks on menus only. |
| Notification banner for agent alerts | Agent "needs you" and "finished" use sound and bounce as before; only terminal notifications and `meow notify` post banners, so only they can be clicked. |
| Whole X11 colour list | 22 names (see above). |
| Developer ID signing and notarisation of the DMG | The script ad-hoc signs, as the build does. |
| A symbolised crash log | The log holds the raw stack from `backtrace_symbols_fd`. |
| IDE files, boards, horizontal strip (R5, R6, R7) | Phase 6, as asked. |

## Not checked

- Everything on screen: logo rendering (NSImage must load SVG on your macOS), row heights, ring, corner marks, fades, glides, menu and tooltip behaviour, zoomed Welcome and Settings (scaled by bounds: text fields and the popup button inside should scale, mouse points convert back), the full-screen shift, the theme pair buttons' placement, the group popover with its two new rows.
- Whether Ghostty installs its own signal handlers after `crashlog.install()` and replaces mine. If `crash.log` stays empty after step 30, that is why.
- Whether `-[NSWindow sendEvent:]` re-dispatch gives exactly one click to the control under a closed menu (step 8), and whether a double click or a drag started outside a menu behaves.
- `NSAccessibilityElement` subclass `MTAXElement` and Press on elements; frames are converted to screen coordinates.
- `accessibilityDisplayShouldReduceMotion`, `NSTitlebarContainerView` as `closeButton.superview.superview`, notification click via the response's request identifier.
- The `curl` call for links (flags, redirects), the `less` and perl viewer, the DMG script, `fsync` cost on every session write.
- `agent-restore` targeting was not run against live tabs.
- The Phase 3 to Phase 4 "Not checked" lists that need a running app (IME is dropped, Dock drop, panel focus handoff) stay as they were.

## Leftovers for Rohit

- `rm -r` is blocked. Still present from earlier phases: `<scratch>/meowterm-selftest`, `<scratch>/p3run1.log` to `p3run4.log`, `<scratch>/p3_selftest_tail.zig`, the stale `docs/evidence/phase3-*` and `p3-*.png`, `~/Desktop/rig`, and the empty `~/Developer/meowterm` (`rmdir`).
- `scripts/phase1-check.sh`, `phase2-check.sh` and `phase3-check.sh` and `src/selftest.zig` still move the cursor. Not run.
- New files this phase: `assets/logos/{claude,kiro}.svg`, `scripts/dmg.sh`, `src/{logos,notify_id,crashlog,confwatch}.zig`, `src/model/groupicon.zig`, `src/agent/{restore_match,subagents}.zig`, `src/ui/{a11y,a11y_text,groupimage,rowanim}.zig`.
- New files at run time: `~/Library/Application Support/MeowTerm/GroupIcons/`, `session.json.bak`, `subagent-view.pl`, `~/Library/Logs/MeowTerm/crash.log`, `zig-out/MeowTerm-<version>.dmg`.
- Build logs of this phase are in `/tmp/mt5/` (`rm -f /tmp/mt5/*.log; rmdir /tmp/mt5`).
- Decisions that are yours: whether `meow tab new` run inside a MeowTerm tab should also use the default folder (it uses where `meow` runs); whether `notify-approval-*` should have defaults of their own (they follow the notification pair); whether a click outside a non-dim popover should always pass through (it does); how often `fsync` on every session write is acceptable.
