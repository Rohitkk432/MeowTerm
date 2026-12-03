# Fix round S: Settings crash, agent tabs resume, Kiro History shows only your sessions

Nothing is committed. `zig build` passes. `zig build test` was not run: the new tests were checked only with `zig ast-check`,
because `zig build` does not compile the test files. MeowTerm and Kore were not launched for testing. No screenshots
were taken and no input was sent. At the end, MeowTerm quit normally on the first request (no -10004 error this time),
and `zig-out/MeowTerm.app` was opened once.

## 1. Clicking General in Settings closed MeowTerm

| | |
|---|---|
| Evidence | No `MeowTerm*.ips` for today in `~/Library/Logs/DiagnosticReports`. The only report there is the E2E app's, from 2 Dec 16:24. `~/Library/Logs/MeowTerm/crash.log` does not exist. The unified log cannot be read from this sandbox. The cause was found by reading the code and then confirmed with a 6-line Zig program (below) |
| Root cause | `src/ui/settings.zig` `header()` stored the page in the header tile's `@` ivar as `@ptrFromInt(index + 1)`, cast to `u.Id`. `u.Id` is `[*c]struct_objc_object`, which must be 8-aligned. In a Debug build, Zig checks that alignment at run time, so `2` (General) panics with "incorrect alignment". Every page that has a header (all of them except Appearance) took this path. General is just the first row under Appearance |
| Proof | The same cast in `~/Developer/tmp/meowterm-fix-s/align.zig` gives `panic: incorrect alignment` at the `@ptrFromInt` line (Zig 0.17.1) |
| Fix | `model/settings.zig` has new `pageTag(p)` = (index + 1) * 8 and `pageOfTag(raw)` (null for 0, for unaligned values and for values out of range). `header()` stores `pageTag`, and `tileDraw` reads it back with `pageOfTag` |
| Test | `model/settings.zig`: "page tags are 8-aligned and come back as the same page" (compiles under `zig ast-check`, not run) |

Sweep of the rest of Settings and the app:

| Check | Result |
|---|---|
| Other run-time int-to-`id` casts (`@ptrFromInt` into `u.Id`) | None. Every other `@ptrFromInt` targets `?*anyopaque` (alignment 1, for dispatch contexts and control contexts). Every other `mt_ptr` ivar holds a real struct pointer through `@ptrCast`, and the compiler checks its alignment |
| Item indices (`ctl`, `ctxOf`, `onText` tag, `itemsOf` buffers of 40) | In range. The largest page (Agents) has 26 items |
| Null controls (`ctl[i] orelse continue`, `stOf` returning null) | Guarded |
| Settings left over from the removed explorer | None in the table, `valueOf` or `ownedKeys` |

Not explained: why no `crash.log` and no `.ips` were written for this panic. The crash handler in `src/crashlog.zig` has never produced a file on this Mac. That is a separate issue and is left as it was.

## 2. Restored agent tabs only typed the resume command

| | |
|---|---|
| Root cause | `agent-restore` defaulted to `ask`. In `ask` mode `restoreCb` (`src/agent/manager.zig`) sends the text without Return, as designed in Phase 5, where the default was left as Rohit's decision. Your config has no `agent-restore` line, so you got `ask` |
| Second risk | `resume` mode typed the command 300 ms after the 2.5 s restore, whatever state the shell was in. All the tabs' shells start at launch, so slow shells (nvm) could still be loading |
| Fix | The default is now `resume` (`config.zig`, and the Settings table in `model/settings.zig`, where "Resume at once" is listed first and the note is reworded). In `resume` mode, the new `typeWhenReady` checks the pane every 250 ms (`control.ready_poll_ms`). Once the screen shows text (`control.shellReady`, meaning the prompt is drawn), it types the command and then Return. After 15 s (`control.ready_wait_ms`) it types anyway, because the terminal keeps the input until the shell reads it. A pane that is gone or whose process exited gets nothing |
| Kore | Kore starts the CLI as the surface's own command (`GhosttyChat.swift`, `GhosttyLaunch(command:)`). MeowTerm keeps the shell and types into it, so the tab is still a shell after the agent exits. The command line is the same: `claude --resume <id>` and `kiro-cli chat --resume-id <id>` |
| Shell tabs | Not affected. Only tabs recorded in `agent-tabs.json` (a provider plus a session id) get a command, and only when their folder matches (`restore_match`) |
| Runs once | `restoreCb` is scheduled once (`start()` is guarded by `started`). Each pane is claimed once per pass, and each wait job types once and is then freed |
| Test | `control.zig`: "a pane is ready for the resume command once its screen shows text" (not run) |

`ask` and `off` still work and can be picked under Settings > Agents > After a restart.

## 3. Kiro History: only sessions you started

The marker was found by reading all 3,649 `~/.kiro/sessions/*/sess_*/session.json` files. Nothing was written. Every file has `_meta.kiro`. Only interactive `kiro-cli chat` sessions write `_meta.kiro.executionTarget` (`{"kind":"local"}`), or `policyPreset` in the older September format. Sessions made by programs never have it.

| Group | Marker | Count | Example first prompt |
|---|---|---|---|
| Shown: started in kiro-cli | `executionTarget` (30) or `policyPreset` (2), no `customAgents` | 32 | "i want to cleanup my system storage…", "can you do some changes in kore…" |
| Hidden: Kiro Crew and other ACP clients | `_meta.kiro.customAgents` (agent modes `kirocrew-*`, workspaces `~/.kiro/crew/...`) | 1,237 | "[AGENT SYSTEM PROMPT] You are Kiro…", "[SESSION CONTEXT…" |
| Hidden: `/usage` probes | `_meta.kiro` holds only `settings`, workspace in `/private/var/folders/.../T` | 2,151 | "/usage" |
| Hidden: scripted prompts | `_meta.kiro` is empty | 9 | "say hi", "What colour is this image? One word." |
| Hidden: sub-agents (round Q) | `rootConversationId`, or `wf-*` mode | 220 | workflow prompts |
| **Total** | | **3,649: 32 shown, 3,617 hidden** | |

No session with `customAgents` carries `executionTarget`. The code also hides a session that has both.

Code (`src/agent/listing.zig`): the new `kiroUserStarted` keeps a session only when it has `executionTarget` or `policyPreset` and no `customAgents`. `kiroClassify` hides a session that fails it, and records the hidden id so the `kiro-cli --list-sessions` merge in `manager.zig` cannot add it back. Unchanged: the History panel, the large History window, search, counts and `meow history` all read this scan.
Shortcut, noted in the code: a file with no `_meta` at all counts as yours. No such file exists in the real store, and the unit tests and E2E fixtures (`scripts/e2e/fixture.py`) have none.
Test: "kiro history keeps only sessions the user started in kiro-cli" (not run).

Hidden by this rule, possibly yours: the 9 scripted sessions include "a task from Claude do this and raise a PR…" (6 Nov). It was sent without the interactive chat, so it has no marker.

## Files changed

| File | Change |
|---|---|
| `src/model/settings.zig` | `pageTag`, `pageOfTag` and a test. `agent-restore` default `resume`, options reordered, note reworded |
| `src/ui/settings.zig` | `header()` and `tileDraw` use the tag helpers |
| `src/agent/control.zig` | `ready_poll_ms`, `ready_wait_ms`, `shellReady` and a test |
| `src/agent/manager.zig` | `typeWhenReady` and `readyCb` for `resume`. Comment for agent restore updated |
| `src/config.zig` | `agent_restore` default `.resume_` |
| `src/agent/listing.zig` | `kiroUserStarted`, `kiroClassify` hides non-user sessions, and a test |

## Hand check

1. Settings: click each page in turn (General, Tabs & Sidebar, Text, Agents, Notifications, Shortcuts, About). None closes the app, and each header shows its coloured tile.
2. Open a Claude tab and a Kiro tab, send one message in each, then quit with Cmd+Q and reopen. Both tabs should run `claude --resume …` and `kiro-cli chat --resume-id …` on their own, without you pressing Return. A plain shell tab should show only its prompt.
3. Quit and reopen once more. Each agent command should run once per tab, not twice.
4. History, All folders: the Kiro rows should be your own kiro-cli chats (about 32). No "[AGENT SYSTEM PROMPT]", "/usage" or worker sessions should appear.
5. Settings > Agents > After a restart shows "Resume at once".

## Not done, and risks

- Unit tests were not run (your rule). The new tests were checked by `zig ast-check` only.
- During the first few seconds after a restart, before a Kiro agent is detected in its tab, `agent-tabs.json` can be saved without it. If the app quits in that window, the tab is not offered again next time. This was already true before this round.
- Leftovers for you to delete (`rm -r` is blocked): `~/Developer/tmp/meowterm-fix-s/` (survey scripts, `align.zig` and its `zc` cache).
