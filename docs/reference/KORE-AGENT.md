# Kore agent features, history view and missed features, for MeowTerm

Read-only audit written 2026-12-01 (evening IST). Nothing was run: Kore and MeowTerm were not launched, no screenshots, no builds, `src/` untouched. Only this file was written. Facts come from reading Kore source, Rohit's Kore preferences (`defaults`/`plutil -p` on `dev.kore.Kore`, read only), file names and sizes under `~/Library/Application Support/Kore`, `--help` output of `claude` 2.1.333 and `kiro-cli` 3.8.0, and directory listings of `~/.claude` and `~/.kiro`. "Inferred" marks anything not confirmed by reading the exact code path.

Paths: Kore files are relative to `<kore>/Sources/KoreUI` unless they start with `Core/` (= `<kore>/Sources/KoreCore`). MeowTerm files are relative to `<repo>/src`.

Contents: 0 Findings that change earlier audits, 1 Agent features in Kore, 2 MeowTerm designs for them, 3 History view (own section), 4 Missed non-agent features, 5 Build order and config keys, 6 Not checked.

---

## 0. Findings that change the earlier audits

| # | Finding | Evidence | Effect |
| --- | --- | --- | --- |
| F1 | Kore's default and Rohit's chosen chat style is **CLI**: the agent runs in an embedded libghostty surface. There is no chat renderer in use. | `Shared/Theme/Markdown.swift:87-105` (`ChatStyle`, default `.cli`); Rohit's prefs: `kore.chatStyle = cli`; `Chat/ChatView.swift:58-59`, `:88` (composer hidden in Ghostty mode). | The MeowTerm design needs no chat renderer. Kore already does what MeowTerm must do: spawn the CLI, poll its files, type into it. The "cannot work without a chat renderer" list in 2.5 is short. |
| F2 | KORE-PARITY X3 ("plain terminal can have an agent started in it, out of scope") is wrong for Rohit. That is the core flow: `+` opens a shell, a badge starts Claude or Kiro, and Kore follows the agent. | `Workspace.swift:216-233` (`newTerminalTab`), `Terminal/ShellTab.swift:5-9`, `Terminal/ShellTabView.swift:3-5`. | Move X3 to in scope, phase 4 or earlier. |
| F3 | KORE-PARITY W8 (Stay Awake, "out") is in use: Rohit's prefs have `stayAwake.on = true`, `stayAwake.mode = agents`. | `StayAwake.swift:1-60`; prefs. | In scope. See A15. |
| F4 | Kore's CLI mode has **no finish notification**. `ChatAlerts.note` has one call site, fed by backend events that CLI mode never produces. Settings ▸ Notifications therefore does nothing for CLI chats (inferred from grep). | `Chat/Chat.swift:291`; `Settings/KoreSettings.swift:136-153`; `Chat/GhosttyChat.swift` has no call. | MeowTerm must raise the alert itself from the working to idle edge. This is the "notifications on agent finish" row. |
| F5 | Kore's Stay Awake mode "While Agents Work" counts `Chat.awakeWork`, which reads backend `isBusy` and transcript agents. A CLI-mode chat has neither (inferred). | `Chat/Chat.swift:1014-1017`; `StayAwake.swift:287-301`. | Kore bug to avoid: drive Stay Awake from the polled working state. |
| F6 | Kiro's 85 % vault checkpoint (Rohit's own rule, `KoreSettings.swift:16-29`) fires only from backend `.contextUsage` events (`Chat.swift:1313-1340`), so it does not run in CLI mode (inferred). | as listed | MeowTerm can do it properly: context percent is polled from `messages.jsonl`. See A12. |
| F7 | Shell tabs, including the agent running in them, are **not saved** at quit, so after a relaunch they are gone. Only chat tabs opened from History persist. | `Workspace.swift:1105-1109` (`kept` drops `$0.shell == nil`). | MeowTerm saves each agent tab's provider and session id. |
| F8 | There is **no "default folder" setting in Kore** (grep of `Sources`, README, CHANGELOG, Resources: no match; the only `~/Developer` strings are the vault paths in the checkpoint prompt). Rohit's prefs show `recentFolders = [~/Developer]`, `openTabs.~/Developer`, `explorer.~/Developer`. So "default folder" in practice is the single recent folder that Welcome offers. | `AppModel.swift:12-13`, `:99-108`; `WelcomeView.swift:42-70`. | See section 4, row M1. MeowTerm gets an explicit `default-folder` key. |
| F9 | Kiro's session history needs no ACP server in MeowTerm. `kiro-cli chat --list-sessions --format json` prints it (checked: prints `[{"cwd":…,"sessions":[{"sessionId","source","title","updatedAt","executionTarget","status"}]}]`). The session directories also hold `session.json` with `title`, `lastModifiedAt`, `workspacePaths`, `status`. | Command output; `~/.kiro/sessions/<hash>/sess_<id>/session.json`. Kore instead starts `kiro-cli acp` and calls `session/list` (`Core/KiroACP.swift:229-238`). | Cheaper and no process protocol. |
| F10 | Rohit uses codex off (`kore.harness.enabled.codex = false`) and the fork button off (`kore.actions.fork = false`). He has 3 starred sessions, 3 renamed sessions, a hidden-id list of about 14 KB, 2 archived Claude ids. | prefs; `Application Support/Kore/usage/*.json` sizes (counts only, content not read). | Codex stays out. History metadata (star, rename, archive, delete) is actually used. |

---

## 1. What Kore does: every agent-related feature

### 1.1 Launch: how an agent starts

| ID | Feature | Where (file:line) | Exact behaviour |
| --- | --- | --- | --- |
| A1 | `+` and ⌘T open a **login shell** tab in the window's folder, at once. | `WorkspaceView.swift:414` (button), `Workspace.swift:216-233` (`newTerminalTab`), `KoreApp.swift:200-203` (menu ⌘T). | `ShellTab(folder:)` makes a libghostty surface with `command = nil` (login shell), `wait_after_command = false` (`Terminal/ShellTab.swift:22-27`, `Terminal/GhosttySurfaceView.swift:5-12`). A shell exit closes the tab (`Workspace.swift:227-231`). Right-click `+`: New Tab, New Board (`WorkspaceView.swift:415-417`). |
| A2 | **Launch badge**, bottom right of a shell tab with no agent: one capsule, `terminal` glyph plus `chevron.up`, 24 pt tall. Click opens a menu. Tooltip "Start an agent in this terminal". | `Terminal/ShellTabView.swift:29-57` (`AgentBadge`). | Menu lists `Registry.enabled()` = Claude then Kiro (Codex off). Entry text is the provider name; a missing CLI reads "Claude (not installed)" and is disabled (`:50-56`). Logos shown in the menu are not drawn by the badge; the menu has text only. |
| A3 | What the badge **types**. | `Terminal/ShellTab.swift:55-65` (`start`, `command`), `Chat/GhosttyChat.swift:104-123` (`arguments`). | It sends the command line to the shell with `ghostty_surface_text`, then presses Return as a key. Claude: `claude '--session-id' '<new lowercase uuid>' '--permission-mode' 'default'`. Kiro: `kiro-cli 'chat'`. Folder: the shell's cwd (the window folder). No model flag, no effort flag. It ignores the Settings defaults for model and mode (`start` uses `provider.modes[0]` and `model: nil`). The command name is bare, so the user's shell PATH finds it. |
| A4 | **Provider buttons on an empty tab** (Claude, Kiro, side by side, 16 pt logo plus name, hover fill; missing CLI shows the not-installed mark and opens an install card). Only reached when CLI mode is off or no surface could be made. | `WorkspaceView.swift:1913-1990` (`EmptyTab`, `ProviderButton`), `Workspace.swift:236-238` (`start`). | In CLI mode `+` goes to A1 instead, so Rohit sees A2, not A4. Install card: `NewTabInstall.swift`, `Core/CLIInstaller.swift`; text per provider at `Providers/Claude/ClaudeProvider.swift:42`, `Providers/Kiro/KiroProvider.swift:36`. |
| A5 | **History open** starts an agent tab in a chat object (not a shell). | `Workspace.swift:265-273` (`open`), `:1054-1065`, `Chat/GhosttyChat.swift:104-123`. | Spawns the CLI directly as the surface's command (`config.command`), `wait_after_command = true` so the last output stays readable after exit (`GhosttySurfaceView.swift:11`). Claude resume: `<claude> --resume <id> --permission-mode <mode> [--model <m>]`. New: `--session-id <uuid>`. Kiro: `<kiro-cli> chat [--resume-id <id>] [--model <m>]`. Folder: `chat.folder`. Environment: only what differs from Kore's (the CLI's PATH, `CLAUDE_CONFIG_DIR` for a profile), `TERM*` and `COLORTERM` removed (`GhosttyChat.swift:90-100`). |
| A6 | CLI lookup. | `Core/CLILocator.swift:1-60`, `Core/CLIExecutable.swift:43-68`; prefs `cliSearchPath`. | Fixed list of known places, accepted only if `--version` answers. Kore needs this because a GUI app has no shell PATH. |
| A7 | Provider facts. | `Providers/ProviderDescriptor.swift:5-38`, `:93-105`; logos `Logos.swift:5` (claude), `:24` (kiro); mode icons `ModeIcons.swift:6-14`. | Order Claude, Codex, Kiro; switch per provider `kore.harness.enabled.<id>` (`Settings/KoreSettings.swift:30-35`). With all off, the first stays. |

### 1.2 The agent tab's bottom bar ("fixed bottom buttons")

One bar under the terminal, in a chat tab (`Chat/ChatView.swift:105-110`) and in a shell tab once an agent is detected (`Terminal/ShellTabView.swift:17-21`). Source: `Chat/Composer/ChatStatusBar.swift`. It uses `ViewThatFits` over five layouts, dropping effort, then labels, then meters, then usage as the width shrinks (`:18-24`). Layout, left to right:

| ID | Control | Where | Shows | What a click does, and how it reaches the agent |
| --- | --- | --- | --- | --- |
| B1 | **Mode chip** (capsule menu) | `ChatStatusBar.swift:64-75`; choices `Chat/CLIControl.swift:34-40`; action `:42-71`; driver `Chat/GhosttyChat.swift:138-186` | Claude: Manual, Edit automatically, Plan, Auto (ids `default`, `acceptEdits`, `plan`, `auto`; `Providers/Claude/ClaudeProvider.swift:47-58`). Kiro: Default (`vibe`), Spec (Kiro "plan" is removed, no way to reach it). Current mode is read from the screen footer. Pending picks show "· pending". | Claude: **Shift+Tab pressed N times**, N computed from the cycle `default → acceptEdits → plan → auto → default` (`ClaudeProvider.swift:12-22`). It is a closed loop: after each press it waits 350 ms, reads the screen footer (`CLISessionReader.claudeScreenMode`, `:99-109`) and stops when the footer matches, with up to N+4 presses (`GhosttyChat.swift:145-155`). Kiro: **restart** the CLI on the same session with `--mode default` or `--mode spec` (`CLIControl.swift:65-68`, `GhosttyChat.swift:164-168`, `:262-264`). Refused with a notice when the agent was started by the user in a shell tab ("Restart Kiro in the terminal with the flag", `:165`). |
| B2 | **Usage gauge** chip (`gauge.with.dots.needle.33percent`) | `:77-91`; overlay `Chat/Composer/CLIUsageOverlay.swift:1-25` | icon only | Opens the usage popup above the bar, or the larger Usage modal (Kiro opens the popup, others the modal). Popup code `Chat/Composer/UsagePopup.swift` (1128 lines), modal `UsageModal.swift` (533 lines). |
| B3 | **Usage meters**, one per enabled provider | `:166-213`; data `Chat/Composer/HarnessUsage.swift` | provider logo, 5-hour bar, percent; tooltip with reset time and weekly limit. Kiro shows "—" (credits only). Refresh when older than 180 s, polled every 60 s while the bar is visible. | Read only. Source: a short-lived `claude -p --input-format stream-json` process that is sent a `get_usage` control request (`Core/ClaudeSession.swift:259-261`, `Core/PlanUsage.swift:425-455`). |
| B4 | **Session id** with copy button, centre | `:135-163` | the session id, monospaced 11 pt, middle truncation. In place of it, a one-line **notice** when a pick failed (`:41-43`). | Copy puts `cd '<folder>' && claude --resume <id>` (or `codex resume <id>`, or `kiro-cli chat --resume-id <id>`) on the pasteboard; icon turns to a check for 1.5 s (`Chat/CLIControl.swift:23-31`). |
| B5 | **Context meter** | `:215-229`; reader `Chat/CLISessionReader.swift:264-300` | "Context", a thin bar, percent. Tooltip "N of M tokens" where known. | Read only. Claude: last assistant `usage` in the transcript tail against 200 k (1 M when over 200 k or the model id says 1m; known-low, `:275-276`). Kiro: last `contextUsage.usagePercentage` line of `messages.jsonl`. |
| B6 | **Remote Control** button (`antenna.radiowaves.left.and.right`), Claude only | `:231-253` | lit (accent glow) while the session file has a non-empty `bridgeSessionId` (`CLISessionReader.swift:26-41`) | Types `/remote-control <tab name>` and Return (`GhosttyChat.swift:197-212`, `CLIControl.swift:83-86`). Disabled when on. |
| B7 | **Effort chip** (only in the widest layout) | `:113-121`; `GhosttyChat.swift:188-196`, `:288-296` | "Effort: high" etc. | Types `/effort <level>` (`CLIControl.swift:118-120`). Levels from the model's known list, else `low, medium, high, xhigh, max` (Claude), `low, medium, high` (Kiro) (`:123-129`). Kiro's footer reports effort only after a `/effort`. |
| B8 | **Model chip** | `:93-111`; `GhosttyChat.swift:179-186`, `:259-286`, `:361-372` | current model (read from transcript/footer), "· pending" while queued | Types `/model <id>`. Claude list: "Default (recommended)" plus the aliases the CLI gave at its last start, then "More models…" which types `/model` and leaves the CLI's own picker (`CLIControl.swift:100-103`, `ChatStatusBar.swift:105`). Kiro list: runs `kiro-cli chat --list-models --format json` once per session and shows each model with its rate ("2x") (`CLIControl.swift:106-116`). Unknown list: one item "Choose in the CLI" that types `/model`. |

Behaviour shared by the chips (all in `Chat/GhosttyChat.swift` and `Chat/CLIControl.swift`):

| ID | Rule | Where |
| --- | --- | --- |
| B9 | **Pending queue.** A pick that needs a typed command or a restart while the agent is working is queued and applied when the turn ends; the newest pick of a field replaces an older one. A Shift+Tab pick applies at once. Apply order: model, effort, remote control, mode (restart last). | `CLIControl.swift:141-181`; `GhosttyChat.swift:225-236`, `:253-257` |
| B10 | **Typing is safe.** Text is sent with `ghostty_surface_text`, then 80 ms later Return is sent as a **key event**, because a `\r` inside a bracketed paste does not submit. For Claude it first reads the screen: no input box on screen (a menu is open) means nothing is sent ("Close the CLI's open menu first"); a one-line draft is cut with Ctrl+E then Ctrl+U (the notice says Ctrl+Y brings it back); a multi-line draft stops the command. | `GhosttyChat.swift:312-346`; `CLISessionReader.swift:138-154` (`claudeDraft`: lines between the last two `──` rules) |
| B11 | After each drive the state is read back 600 ms later and the chip follows the CLI, not the click. | `GhosttyChat.swift:219-231` |
| B12 | Tab rename reaches Claude as `/rename <name>` (only into an empty input box and only while idle, else "Renamed in History only"). Codex and Kiro keep the name in Kore only. | `GhosttyChat.swift:232-246`; `Workspace.swift:965-979` |
| B13 | No Stop, Attach or Plan button exists in CLI mode. Attach and the composer are chat-only (`Chat/Composer/AttachPanel.swift`, `Attachments.swift`). Stop is the menu item ⌘. whose key monitor needs `chat.isBusy`, which is false in CLI mode (inferred) (`Chat/ChatView.swift:162-175`, `KoreApp.swift:` "Stop"). | listed |

### 1.3 Detection and status

| ID | Feature | Where | Exact behaviour |
| --- | --- | --- | --- |
| A8 | **Adopting an agent typed in a shell tab.** | `Terminal/ShellTab.swift:28-33`, `:75-109`, `:111-148` | Every 1 s: `ghostty_surface_foreground_pid`. If it is `claude`, `codex`, `kiro`, `kiro-cli` or `kiro-cli-chat` (also under `node`, `bun`, `deno`, `env` when the script path says so; an editor with an agent's name as a file does not count), the tab adopts it: a `Chat` object is created and `GhosttySession.adopt(view:pid:since: now-3 s)` starts polling. When that pid dies the tab reverts to a plain Terminal. While an agent is attached, its own pid decides, so a tool taking the foreground does not flip it. |
| A9 | **State polling**, 1 s, heavy read every second tick. | `Chat/GhosttyChat.swift:88-95`, `:394-460`; `Chat/CLISessionReader.swift` | Working, session id, model, mode, effort, context, remote control, sub-agent count. Sources per CLI in the table below. The screen footer beats files for mode (Claude) and for model, mode, effort (Kiro). |
| A10 | **Tab badges.** Working underline in the CLI's colour (Claude `#F59A55`, others white); two-line detail in the sidebar ("Claude · model" / "folder · Working or Idle · N agents"); spinner mark; a dot on a folded group chip (working, or "waiting" in sand, which never lights in CLI mode, inferred). | `WorkspaceView.swift:1510`, `:1629`, `:1736-1766`, `:1768-1860`; `Shared/Theme/Palette.swift:90-94`; `TabGroupViews.swift:59-75`. "Idle" is shown only after the first poll (`:1753`). |
| A11 | **Title row buttons** Agents (avatars and count of sub-agents, amber when one waits) and Commands (`>_ N` background commands). Both read the chat transcript, which CLI mode never fills, so they stay hidden (inferred). The CLI-mode substitute is the "N agents" text, counted from files modified in the last 15 s under `<claude>/projects/<key>/<session>/subagents/agent-*.jsonl`. | `WorkspaceView.swift:430-433`, `Chat/Agents/AgentsButton.swift:1-30`, `CommandsButton.swift`, `CLISessionReader.swift:61-75` |

Where the polled data comes from:

| Datum | Claude | Kiro |
| --- | --- | --- |
| Session id | Chosen by Kore at launch (`--session-id`), or for an adopted agent the live file `<configDir>/sessions/<pid>.json` (`sessionId`, `pid`, `cwd`, `startedAt`) (`CLISessionReader.swift:43-59`). | Newest `~/.kiro/sessions/<hash>/sess_*/session.json` created after the spawn whose `workspacePaths` or `rootPaths` contain the folder; agents named `wf-*` skipped (`:167-191`). |
| Working | `sessions/<pid>.json` `status == "busy"` and pid alive (`:11-21`). | `session.json` `status == "in_progress"`. |
| Model | last `"model"` in the transcript tail, or `/model` confirmation text, else launch model, else `settings.json` `model` (`:86-94`, `GhosttyChat.swift:419-428`). | `session.json` `modelId`, overridden by the footer. |
| Mode | Screen footer text: "plan mode on", "accept edits on", "auto mode on", "bypass permissions on", "don't ask on", "manual mode on"; else "? for shortcuts" means default (`:99-109`). | `session.json` `agentMode`, or footer first part "Default" or "Spec" (`:120-136`). |
| Effort | `settings.json` `effortLevel` (per-model first) (`:78-84`). | Footer, only once set. |
| Context | transcript tail `usage` (`:277-286`). | `messages.jsonl` `contextUsage` (`:297-300`). |
| Transcript file | `<configDir>/projects/<project key>/<id>.jsonl`. `<configDir>` is `CLAUDE_CONFIG_DIR` or `~/.claude`. | `~/.kiro/sessions/<hash>/sess_<id>/messages.jsonl`. |

### 1.4 Notifications, close, quit, awake

| ID | Feature | Where | Behaviour |
| --- | --- | --- | --- |
| A12 | **Alerts settings** (page "Notifications"): two cards "A chat finishes" and "A chat needs approval"; each has Sound (None or 10 names) and Bounce Dock icon. Only while Kore is not the front app. No banner. | `Settings/KoreSettings.swift:125-153`, `Settings/SettingsView.swift:496-528` | Keys `kore.alert.finished.sound`, `kore.alert.finished.bounce`, `kore.alert.approval.sound`, `kore.alert.approval.bounce`. Never fires in CLI mode (F4). Kiro 85 % checkpoint (`kore.kiro.contextCheckpoint`, default on; prompt text at `KoreSettings.swift:23-29`) also never fires there (F6). |
| A13 | **Close tab while the agent works** asks first (the tab turns into the question; Yes or a second ⌘W after a double-click interval closes). | `Workspace.swift:483-531`, `:32-36` in `ChatTab` (`isBusy` includes `shell?.agentWorking`) | Works for shell tabs. |
| A14 | **Quit confirmation** "N chats are working" / "Work is running in Kore". | `KoreApp.swift:106-118`; count `Workspace.swift:798-802` | `workingChats` counts `tabs.compactMap(\.chat)`, which excludes shell tabs, so an agent in a shell tab is not counted (inferred bug). |
| A15 | **Stay Awake**: cup button in the title row (steam while holding, cold cup waiting, warning dot paused), right-click for modes, ⌥⌘A, app menu items. Modes: While Agents Work (default), Always, 1 Hour, 4 Hours. Holds 2 minutes after the last agent ends (`grace`). Pauses under 20 % battery. Hold is `ProcessInfo.beginActivity` (idle sleep, App Nap, sudden termination off; display may sleep). Mode and on/off persist, a timer does not. | `StayAwake.swift:1-100`, `:345-360`; `StayAwakeButton.swift:1-76`; keys `stayAwake.on`, `stayAwake.mode` | In use by Rohit. |
| A16 | Account popup (⌘,): sign-in, plan, account switching with extra login profiles (`Core/CLIProfiles.swift`), privacy toggle `accountPrivacy`. Rohit has no extra profiles (`accounts.json`: `added = {}`). | `Chat/Composer/AccountPopup.swift` (1143 lines), `KoreApp.swift:` `AccountCommands`, `Workspace.swift:793-796` | Out for MeowTerm (the CLI's own `/login` does it). |
| A17 | Per-provider settings (page "New Chats" and "Agent Tabs"): harness switches; per provider default Model, Effort, Mode ("Last used" default); Kiro checkpoint switch; default emoji per provider on idle tabs. | `Settings/SettingsView.swift:290-313` (Agent Tabs), `:317-430` (`ProviderDefaults`); keys `Settings/KoreSettings.swift:30-39`, `kore.providerIcons` | Defaults reach the CLI only through the history-open path (`Chat/Chat.swift:193-196` sets `launchModel`, `launchEffort`, mode); the badge ignores them (A3). Last mode is remembered per provider, `lastMode.<provider>` (`Chat/Controls/ControlsStore.swift:139-153`; Rohit: `lastMode.claude = auto`). |

---

## 2. MeowTerm design: driving the CLIs in terminal tabs

Constants first. The vendored header `vendor/ghostty/ghostty.h` already has `ghostty_surface_foreground_pid` (`:1220`), `ghostty_surface_process_exited` (`:1212`), `ghostty_surface_read_text` (`:1265`) and `ghostty_surface_text`; `ghostty/surface_view.zig` wraps only `sendText` (`:62`) and the key call (`:357`). New wrappers needed there: `readScreen`, `foregroundPid`, `pressKey(code, mods)`, `processExited`.

### 2.1 Decision: one tab kind, an agent is a foreground process

Do not add a "chat tab" type. A MeowTerm tab is a terminal. A tab **becomes an agent tab** while its PTY foreground process is `claude` or `kiro-cli` (Kore's A8 rule, same name list), and **reverts** when it exits. Launch buttons only type a command into the tab's shell, so the CLI always returns to the shell on exit, and the tab always has a prompt. History open creates a new tab in the session's folder and types the resume command. One mechanism for all three entry points (typed by hand, button, history).

Cost accepted: the command is visible in scrollback and in zsh history (a leading space avoids history where `HIST_IGNORE_SPACE` is set; do not rely on it). Gain: no environment forwarding, user PATH and aliases apply, no second code path.

### 2.2 Launch buttons

| Kore | MeowTerm | Detail |
| --- | --- | --- |
| A2 one capsule, menu (Claude, Kiro) | **Two direct buttons** in the agent strip when no agent runs: [Claude logo + "Claude"] [Kiro logo + "Kiro"], 24 pt tall, same strip height as the status bar so the surface never resizes when an agent starts. Rohit calls them buttons; Kore hid them in a menu. Config `agent-launch = buttons` (default) or `menu` (Kore's capsule). | Logos: copy SVGs from `Logos.swift:5` and `:24` into `assets/`. A missing CLI shows the button dimmed with a tooltip "Not installed". Missing check: `command -v` through the login shell once at launch and on focus. |
| A3 command | Claude new: `claude --session-id <uuid> --permission-mode <mode>` plus `--model <m>` when `agent-claude-model` is set, plus `--effort <e>` when set. Kiro new: `kiro-cli chat [--model <m>] [--effort <e>] [--mode default\|spec]`. The mode, model and effort come from the settings keys in 5.2 (Kore's badge ignored them; fix that). | Both CLIs accept these (checked in `--help`: Claude `--session-id`, `--permission-mode` choices `acceptEdits, auto, bypassPermissions, manual, dontAsk, plan`, `--model`, `--effort`, `-n/--name`, `--resume`; Kiro `chat` `--resume-id`, `--model`, `--effort`, `--mode default\|spec`, `--agent`, `--list-models`, `--list-sessions`). **Open point:** Kore passes `default` as Claude's manual mode and `claude --permission-mode default --version` and `manual --version` both exit 0; the help lists `manual`. Test `--permission-mode manual` at build time and use whichever the footer confirms. |
| A5 folder | Window folder, else `default-folder` (4, M1). The command is typed after `cd` is already right because the tab was created with that cwd (`NewTabCwd`, `config.zig:10`). | |
| A6 CLI lookup | Not needed for typed commands (the shell resolves). Needed for the background helpers (Kiro `--list-models`, `--list-sessions`, Claude usage): run them as `$SHELL -lc '<cmd>'` so PATH matches Terminal. | key `agent-path` as an override only. |
| Name the tab | Claude: add `-n "<tab title>"` only when the user renamed the tab first. Otherwise the tab shows the session title (3.6). | |

### 2.3 Detect, poll, status

Port `CLISessionReader` as `agent/session_files.zig`, pure functions plus tests, run on a 1 s timer on a worker thread (not the UI thread), heavy read every second tick, exactly as `GhosttyChat.swift:88-95`. State record per agent tab: `{provider, pid, session_id, working, model, mode, effort, context, remote, sub_agents, polled}`.

| Kore | MeowTerm |
| --- | --- |
| A8 detection | Timer 1 s per tab with a surface. `foregroundPid` then process name via `proc_pidpath` and `KERN_PROCARGS2` for node shims (same rules as `ShellTab.swift:121-148`). Skip hidden tabs' heavy reads (they are occluded, DESIGN R6) but still poll `working` so alerts work in the background. |
| A9 | Same files, same markers. Add schema guards: every parse failure leaves the previous value (Kore does `reading.mode = shown` and clears on nil, `GhosttyChat.swift:412-416`). |
| A10 badges | Sidebar row: working underline or spinner in the provider colour, second line "Claude · model" and "folder · Working or Idle · N agents" (needs row height 2 lines, `sidebar-detail = true`). Dot on a folded group while any member works. A new state **"needs you"** that Kore never lit in CLI mode: Claude is idle and the screen footer or last lines match an approval prompt, or Kiro's status is not `in_progress` and `status` is `waiting` (value unverified). Mark it inferred and test against live sessions. |
| A11 Agents and Commands buttons | Not built. The sidebar line "N agents" replaces them. Cannot work: avatar map, per-agent timeline, background command list (all need a transcript renderer). Closest equivalent: open the sub-agent's transcript file in a new tab (`less`-style, `tail -f`) from a row context menu. Optional, later. |

### 2.4 The bottom bar

A native strip under the surface of an agent tab, 28 pt (match Kore's capsule 20 pt + 4 pt padding, `Space.xl` bottom), hidden when no agent runs, replaced by the launch buttons (2.2) in the same slot. Same five-step shedding as Kore (`ChatStatusBar.swift:18-24`): effort, labels, meters, usage gauge.

| Kore | MeowTerm control | How it reaches the CLI | Cannot work or differs |
| --- | --- | --- | --- |
| B1 mode | Capsule menu: Manual, Edit automatically, Plan, Auto (Claude); Default, Spec (Kiro). Icons from `ModeIcons.swift`. | Claude: `pressKey(tab, shift)` N times with the closed loop on `readScreen` (350 ms wait, stop when `claudeScreenMode` matches, up to N+4). Kiro: relaunch is destructive in a typed-command model (the shell is the parent): send Ctrl+C, wait for the shell prompt, type `kiro-cli chat --resume-id <id> --mode spec`. Only when idle; queue otherwise (B9). | Kiro mid-turn switch has no non-restart path. Kiro Plan has no flag. Claude "Bypass" and "Don't ask" are not offered, as in Kore. |
| B2, B3 usage | Gauge chip opens a popover with the 5-hour and weekly bars; meters per provider. | Claude: spawn `claude -p --input-format stream-json --output-format stream-json --verbose` as `$SHELL -lc`, write one `initialize` and one `control_request` `get_usage` with `skip_behaviors: true`, read the reply, close (Kore: `Core/ClaudeSession.swift:57-80`, `:259-261`). Refresh older than 180 s, poll 60 s while visible. Kiro: `—`. | The `get_usage` request is experimental in the CLI (comment at `ClaudeSession.swift:257-258`). Phase it last; if it breaks, the meters show "—". Exact JSON framing must be copied from `Core/ClaudeSession.swift` when built. |
| B4 session id, copy | Same. Copy `cd '<folder>' && claude --resume <id>`. | pasteboard | none |
| B5 context | Same meter. | read files | Claude window size is a guess (200 k or 1 M), reads a little low (Kore's own note). |
| B6 Remote Control | Claude only. | type `/remote-control <tab title>` + Return key | none |
| B7 effort, B8 model | Same menus. Kiro model list: `kiro-cli chat --list-models --format json`, `models[].model_id`, `model_name`, `rate_multiplier` (`CLIControl.swift:106-116`). | type `/effort <l>`, `/model <id>` + Return key | Claude's model list is not available from the CLI; keep Kore's behaviour (Default plus aliases from a saved list, "More models…" types `/model`). Save the list when read from the transcript (`agent-known-models` in app support). |
| B9 pending queue | Same state machine, port `PendingChange` (`CLIControl.swift:141-181`) with its tests. Label "· pending". | | |
| B10 safe typing | Port exactly: read screen first (Claude), cut a one-line draft with Ctrl+E, Ctrl+U, refuse multi-line, send text, wait 80 ms, send Return as key. | `sendText` then `pressKey(return)` | Needs `pressKey`. `ghostty_surface_text` as a paste with `\r` does not submit. |
| B13 Stop | Menu "Stop" (⌘.) when the tab has a working agent: send Escape for Claude (its interrupt), Ctrl+C for Kiro. | key event | Verify both keys against the live CLIs before shipping (not tested here). |
| Attach | Not built. Dropping a file on the terminal already pastes its path in Ghostty. | | Images: Claude Code reads image paths in the prompt; no custom UI. |

### 2.5 What cannot work without a chat renderer

Approval cards, question cards, plan approval UI, per-message fork and restore buttons, the transcript, changes modal, image viewer, agent map and its avatars, sub-agent tab, queued-message list, "Continue at reset" scheduling, import of a chat into another CLI, Document and Classic styles. All are out. None is used in CLI mode (Rohit: `kore.chatStyle = cli`).

### 2.6 Alerts, awake, close, quit

| Kore | MeowTerm design |
| --- | --- |
| A12 finish alert | On the polled edge `working: true → false` for an agent tab: `notify.alert(.finished, background_tab)` through the existing `alert_policy.zig` (`shouldAlert`, `bounce`). Add `.approval` kind from the new "needs you" state with critical bounce. Settings keys `notify-sound-finished`, `notify-bounce-finished`, `notify-sound-approval`, `notify-bounce-approval`. Banner: UNUserNotificationCenter exists (`notify.zig`), include title "Claude finished" and the tab title. |
| F6 Kiro checkpoint | Optional, off by default (Rohit's own workflow, not a general feature). When Kiro context ≥ 0.85, state idle, once per session: type `agent-checkpoint-prompt` + Return. Prompt text is a config file path, not hard-coded paths. Key `agent-kiro-checkpoint` (bool, default false). Needs Rohit's decision; Kore had it on by default. |
| A13 close | Close tab, close window and quit counts use the polled `working` of every agent tab (fixes A14). Reuse `ui/confirm.zig`. |
| A15 Stay Awake | `agent-stay-awake = off\|agents\|always\|1h\|4h`; hold with `IOPMAssertionCreateWithName(PreventUserIdleSystemSleep)` or `NSProcessInfo.beginActivity`, driven by the count of working agent tabs, 120 s grace, battery floor 20 %. Title row cup button and menu item ⌥⌘A as in Kore (`StayAwake.swift`). The grace and floor values are constants in Kore (`:70-75`). |
| F7 restore | Persist for each agent tab `{provider, session_id, folder}` in `model/persist.zig`. On relaunch the tab opens in the folder and shows a one-line prompt "Resume Claude session?" typed but not submitted, or auto-types the resume command when `agent-restore = resume` (default `ask`). Never auto-resume without the key, since resuming starts a billed CLI. |

---

## 3. History view (everything Kore's does, plus the stores)

### 3.1 Entry points, size and structure in Kore

| Part | Kore | Where |
| --- | --- | --- |
| Entry | Clock button, last item at the right end of the title row (`clock`, hover fill, tooltip "History"). No menu item and no keyboard shortcut opens it (the menus in `KoreApp.swift` have none). | `History/HistoryPanel.swift:8-31`; `WorkspaceView.swift:439` |
| Panel | Drawn inside the window, not a popover (a popover can leave the window and swallows the closing click). Hangs under the clock, **width `min(380, max(window width − 16, 200))`**, top padding 8, trailing 10, bottom 12. Height hugs the list, scrolls when long. Corner marks animate when it opens. Stays mounted while closed (hidden) so focus is not reset. | `FolderWindow.swift:60-75`; `HistoryPanel.swift:33-36`, `:102-116` |
| Modal ("View details", the `arrow.up.left.and.arrow.down.right` button in the panel's search bar) | Fills the window less 12 pt each side (`geometry − 2 × Space.xl`, `Space.xl = 12`), dimmed backdrop `black 35 %`, one panel with header, filters, selection bar, list. Delete confirmation is a 520 pt wide card on a second dimmer. | `History/HistoryModal.swift:38-57`, `:273`; `FolderWindow.swift:107`; `Shared/Theme/Metrics.swift:22-26` |
| Scope | **One folder**: the window's folder only. There is no folder filter and no all-folders view. | `Workspace.swift:875-905` (`load` per `folder`) |
| Refresh | On open, `workspace.refresh()` re-reads every enabled provider's list; a CLI that has not answered keeps the previous rows; each list shows as it arrives. | `HistoryPanel.swift:125-139`; `Workspace.swift:867-905` |

### 3.2 What a row shows and does (panel)

Row = provider logo (`Size.logoRow`), title (1 line, tail truncation, secondary colour when archived), optional "from X" tag for an imported chat (`Core/` handoff record), flexible space, age. Hover or arrow-key highlight swaps the age for three icon buttons.

| Action | How | Where | Effect |
| --- | --- | --- | --- |
| Open | Click the row, or Return on the lit row, or context menu "Open" | `HistoryPanel.swift:229-250`, `:318-322` | Closes the panel. Archived row: unarchive then open. Otherwise `Workspace.open(session)`: focus the tab already showing that session (same id and provider), else reuse the empty active tab, else a new tab; start the CLI with resume (1.1 A5). |
| Rename | Pencil (hover), or context menu "Rename…". Inline field in place of the title, Return saves, Esc cancels, losing focus also saves (only the first of the two counts). | `HistoryPanel.swift:358-386`, `:297-300`; `Workspace.swift:942-963` | Writes `session-titles.json` (3.7) first, so the row changes at once and after a restart. Then applies in the CLI: an open Claude tab gets `/rename <name>` when idle; a chat not open is resumed headless just long enough to rename it (backend path, not used in CLI mode, inferred). Kiro and Codex: Kore's file only. Empty name does nothing; empty title saved forgets the name (`Core/SessionBulk.swift:57-63`). |
| Star ("important") | Star (hover; shown permanently, filled, when starred), or context menu "Mark important" / "Unmark important". | `HistoryPanel.swift:305-307`, `:320`; `Workspace.swift:1038-1040` | Toggles the id in `important.json`. |
| Archive, unarchive | Archivebox (hover; changes to `tray.and.arrow.up` in the archived list), or context menu. | `HistoryPanel.swift:308-311`; `Workspace.swift:926-940`, `:1032-1036` | Closes the session's open tab without remembering it, calls the provider (`setArchived`), flips the row. Claude and Kiro: Kore's own hidden id list (`archivedClaudeSessions` in UserDefaults; Kiro reuses it because ids are unique across CLIs) (`Providers/Claude/ClaudeProvider.swift:60-72`, `Providers/Kiro/KiroProvider.swift:20-31`). Codex: its own `thread/archive`. A fork the CLI never made is let go instead of archived. |
| Delete | **Not in the panel.** Only in the modal. | `HistoryModal.swift:158-161` | See 3.4. |
| Context menu | Kore's own menu: Open, Rename…, Mark important, Archive or Unarchive. | `HistoryPanel.swift:318-322` | |
| Accessibility | VoiceOver actions "Rename" and "Archive" exist on every row. | `:324-325` | |

Age text: `now`, `Nm`, `Nh`, `Nd` up to 6 days, then `Mon D` (`HistoryPanel.swift:401-412`). It is the only date shown. No absolute time, no tooltip with a date.

### 3.3 Filters, sort, search

| Control | Kore behaviour | Where |
| --- | --- | --- |
| Search | Text field "Search chats…" (becomes "Search archived…" in the archive view), focused on open. Case-insensitive **substring of the title only**, after trimming. No message-content search, no id search. | `HistoryPanel.swift:146-158`; `Core/ImportantSessions.swift:48-58` (`filter`) |
| Agent | Funnel menu: "All harnesses" or one enabled provider; the funnel shows the provider name when set. Disabled providers leave the menu but their entries stay in the store. | `HistoryPanel.swift:205-227` |
| Starred | Star toggle: "Show important chats only". | `:160-172` |
| Archived | Archivebox toggle with a count of archived chats: switches the list between live and archived (never both at once). | `:173-188`, `:67` |
| Sort | **Fixed: newest first** by `updated`, merged across providers. No control. | `Workspace.swift:893-897` |
| Date | **No date filter.** "updated" = Claude: the last user or assistant message time (not the file mtime, because a resume appends bookkeeping lines) (`Core/SessionHistory.swift:41-56`, `:584-620`); Kiro: `updatedAt` from the list. | |
| Folder | **No folder filter**, one folder per window. | |
| Deleted | Always hidden. | `Core/SessionBulk.swift:81-86` |
| Lit row | The pointer's row or the keys' row; first row lit until either moves. Changing any filter or the query clears the lit row. | `HistoryPanel.swift:54-56`, `:121-124` |

### 3.4 The modal and bulk edits

| Feature | Kore | Where |
| --- | --- | --- |
| Header | Title "History" and a close `xmark`. | `HistoryModal.swift:81-95` |
| Filters row | Same search, harness menu, star toggle, and an "Archived" **chip** with text. | `:97-132` |
| Selection bar | "Select all" / "Deselect all" (acts on the **filtered** rows only), counter ("N chats", or "K of N selected", plus ", R running (skipped by Archive and Delete)"), then Archive (or Restore in the archived view) and Delete. Both disabled with nothing selected. | `:134-163` |
| Rows | Checkbox square, logo, title, star if starred, age. Click anywhere toggles the selection. No per-row buttons, no rename, no open. | `:182-207` |
| Selection hygiene | Selection is intersected with the visible ids whenever the filter changes, so a bulk action never reaches a hidden row. | `:59`, `:36` |
| Bulk archive and restore | Run per session, skipping any session whose tab is working (`isRunning`), then clear the selection. | `Workspace.swift:981-996` |
| Bulk delete step 1 | Card "Delete N chats from History?", text "Only Kore's entries are removed. The agents' own session files are not touched, so the chats can still be resumed from the CLI." Buttons Cancel, "Also delete agent files…", "Delete entries". | `:211-232` |
| Bulk delete step 2 | "Delete the agents' own files too?" lists every file or folder that exists (Claude `<id>.jsonl` and its sibling `<id>/` directory; Kiro `~/.kiro/sessions/*/sess_<id>/`; Codex rollout), max height 220, then Cancel, "Delete entries only", and "Move files to Trash and delete" (red). Files go to the **Trash**, not unlinked. | `:233-270`; `Workspace.swift:1010-1030`; `Core/SessionBulk.swift:93-100` |
| Esc | Closes the confirmation first, then the modal. | `:62-67`, `:75-77` |
| Delete entries | Closes the sessions' open tabs, writes the ids to `deleted-sessions.json`, removes the rows. Restoring is supported in code (`DeletedSessions.restore`) but no UI calls it. | `Workspace.swift:999-1008`; `Core/SessionBulk.swift:5-31` |
| **Not in Kore's modal** | Bulk star, bulk unstar, bulk rename, sort control, date filter, folder filter, open from the modal, undo of delete. | absence confirmed by reading `HistoryModal.swift` end to end |

### 3.5 Keyboard (panel only; the modal has Esc alone)

Handled by a local monitor while the panel is open (`HistoryPanel.swift:255-280`), only without ⌘ ⌃ ⌥, and not during a rename:

| Key | Action |
| --- | --- |
| ↑ / ↓ | Move the lit row, stop at the ends; from none the first row is already lit (`:236-241`). |
| Return | Open the lit row (also from the search field, `:158`, `:229-233`). |
| Esc | Close the panel (a rename takes Esc first and cancels itself, `:366`). |
| typing | Goes to the search field (focused on open). |
| click outside | Closes the panel and still delivers the click; the clock's own frame is excluded so it toggles (`:271-279`). |

### 3.6 Data sources per provider

| Provider | Listing | Title | Updated | Where |
| --- | --- | --- | --- | --- |
| Claude | Every `*.jsonl` under `<configDir>/projects/<key>/`, `<key>` = the folder's `realpath` with every character except ASCII letters and digits replaced by `-`. A file with no user prompt at all is skipped. | newest `custom-title` entry, else newest `ai-title`, else the first non-sidechain user prompt's first line (skipping text starting `<`, and "Message from X" for a peer message as last resort). Reads only the first and last 128 KB. | last user or assistant `timestamp` in that window, else file mtime | `Core/SessionHistory.swift:41-56`, `:551-571`, `:584-635` |
| Kiro | Kore: `kiro-cli acp` then `session/list {cwd}` | `title` | `updatedAt` | `Core/KiroACP.swift:229-238` |
| Codex | app-server `thread/list` (off for Rohit) | | | `Core/SessionHistory.swift:637-700` |

Observed on this machine: Kiro titles can be long system-prompt text (for example `[SESSION CONTEXT -- background reference only…`), so a title needs a 1-line, 200-character cap and a rename.

### 3.7 Where Kore stores history metadata

All files are in `~/Library/Application Support/Kore/usage/` (`Core/KoreUsage.swift:37-38` builds `UsagePaths.current.support`; the folder name `usage` was confirmed by listing it), except the archive list.

| What | File and key | Schema | Where (code) |
| --- | --- | --- | --- |
| Starred ("important") | `important.json` | JSON array of session id strings, sorted. Written atomically. | `Core/ImportantSessions.swift:1-48` |
| Deleted entries | `deleted-sessions.json` | same array format (it is an `ImportantSessions` instance) | `Core/SessionBulk.swift:5-31` |
| Renames | `session-titles.json` | JSON object `{ "<session id>": "<title>" }`; empty title removes the key | `Core/SessionBulk.swift:33-79` |
| Forks Kore made | `forks.json` | array of `{cli, folder, key, id, title, from, at, source?, t, made}` | `Core/KoreForks.swift:11-54` |
| Archived (Claude and Kiro) | UserDefaults domain `dev.kore.Kore`, key `archivedClaudeSessions` | array of session id strings | `Providers/Claude/ClaudeProvider.swift:62-72` |
| Archived (Codex) | Codex's own `archived_sessions` | | `Core/SessionHistory.swift:678-690` |
| Usage snapshots | `snapshots.jsonl` (655 KB on Rohit's Mac), `sessions.jsonl` | one JSON object per line | `Core/KoreUsage.swift:37-38` |
| Open tabs per folder | UserDefaults `openTabs.<folder>`, JSON `Saved {tabs[{provider, session, title, file, draft, board, group}], active, closed, drafts, groups}` | | `Workspace.swift:1067-1121` |

Design flaws to avoid: ids are not namespaced by provider (assumed unique); the star, delete and rename files are three different formats; archive lives in a different store from the rest (UserDefaults); a deleted id is never un-hidden; no per-folder key; no timestamps, so "starred at" and sort by activity are impossible; writes are whole-file, so two windows can overwrite each other (`ImportantSessions.set` rereads under a lock inside one process only).

### 3.8 MeowTerm design for the history view

**Principle.** CLI session files are read, never written (no edit of `~/.claude/projects/**` or `~/.kiro/sessions/**`, no `/rename` typed behind the user's back for history-only edits). All user metadata lives in one MeowTerm-owned store.

#### Store

| Item | Design |
| --- | --- |
| Location | `<MeowTerm app support dir>/history.json` (the directory `paths.zig` already provides for `session.json`; do not invent a second one). One file for all windows. |
| Schema v1 | `{ "version": 1, "sessions": { "<provider>:<session id>": { "title": "<user title or absent>", "starred": true, "archived": true, "deleted": true, "starred_at": 1764600000, "archived_at": 1764600000, "renamed_at": 1764600000, "folder": "/abs/path" } } }`. Provider is `claude` or `kiro`. Absent keys mean false. Only sessions the user touched appear. |
| Writes | Whole file, write to `history.json.tmp` then `rename`, under an in-process mutex, plus a `flock` on a lock file so two MeowTerm processes (the CLI `meow` and the app) do not interleave. Reread before each write and merge by key with newest `*_at` winning. |
| Corruption | A file that fails to parse is moved to `history.json.bad-<ts>` and a fresh file is started; the UI shows one line "History data was reset" once. |
| Migration from Kore | A one-time "Import Kore history data" button in Settings ▸ History reads `important.json`, `deleted-sessions.json`, `session-titles.json` and Kore's `archivedClaudeSessions` (via `defaults read dev.kore.Kore archivedClaudeSessions`) and writes `claude:`/`kiro:` keys (provider of an id is decided by which listing contains it). Read-only on Kore's files. Rohit's counts to expect: 3 starred, 3 renamed, about 14 KB of deleted ids, 2 archived. |
| Never | Never write `title`, `archived`, `starred` into the CLI's files. Never delete CLI files except through the explicit "Move agent files to Trash" step, which uses `NSFileManager trashItemAtURL` as Kore does. |

#### Listing

| Provider | MeowTerm source |
| --- | --- |
| Claude | Scan `~/.claude/projects/*/` (or `CLAUDE_CONFIG_DIR`). Per file: first and last 128 KB, same title rule and same last-message time as Kore (3.6). Folder of a session: the project key is lossy (non-alphanumerics become `-`), so read the `cwd` of the first JSON line that has one (inferred field name, verify) and fall back to matching the key of the current folder. Cache by `(path, size, mtime)` in memory so reopening is instant. |
| Kiro | `kiro-cli chat --list-sessions --format json` (run once per open of History; the all-workspaces flag is shown in `--help` at the `--list-sessions` entry, "span every workspace (local stores only)"; copy its exact spelling when building, it was not captured here). Fallback if the command is slow or fails: read `~/.kiro/sessions/*/sess_*/session.json` (`id`, `title`, `lastModifiedAt`, `workspacePaths`, `status`) directly. |
| Status | Show a small "running" dot for a session whose tab is open and working, and skip it in bulk archive and delete (Kore's `isRunning`). |

#### Panel and modal sizes

| Surface | Kore | MeowTerm |
| --- | --- | --- |
| Panel (quick list) | 380 pt wide max, under the clock, hugs content. | Same: `min(380, window width − 16)`, top-right under the History button (`ui/titlerow.zig`). Reused by the sidebar button too. |
| Modal | window − 24 pt in both directions (12 pt margin), dimmer 35 %. | Window − 24 pt, minimum 560 × 400, so it never covers less than Kore's. At 900 × 700 that is 876 × 676. Columns when wide enough (≥ 760 pt): checkbox, logo, title, folder, date, state. Below that, Kore's single-line row. |
| Delete confirmation | 520 pt wide card. | 520 pt. |
| Detail view | Kore's "detail view" is the modal itself ("View details" tooltip says "select, archive or delete many chats"). There is no per-session detail pane. | Same entry. Add a **side detail strip** inside the modal for the selected row (optional, phase 2): full title, session id, folder, provider, model if known, first prompt line, created and updated timestamps, file path, resume command with Copy. Read only. |

#### Feature map

| Kore feature | MeowTerm design |
| --- | --- |
| Open session | Row click or Return: new tab in the session's folder (or focus the tab already running that `session_id`), type the resume command (2.1). Archived row: unarchive, then open. Command: Claude `claude --resume <id>`; Kiro `kiro-cli chat --resume-id <id>`. Add `--permission-mode <default mode>` for Claude only when `agent-claude-mode` is set (Kore did this, `GhosttyChat.swift:108-112`). |
| Rename | Inline as Kore; saves `title` in `history.json` only. A checkbox in Settings, `history-rename-in-cli = false`, lets an **open** Claude tab also receive `/rename <name>` (B12); off by default because it types into the user's prompt. Empty name clears the user title. 200-character cap. |
| Star | Toggle on hover, in the context menu, and in the modal bar. Sets `starred` and `starred_at`. Panel star filter as Kore. |
| Archive, unarchive | Same, store flag `archived`. Archiving an open session closes its tab only after the "close while agent works" question (A13), not silently. |
| Search | Case-insensitive substring over title (user title first, else CLI title), as Kore. Additions, each behind its own switch, default on: also match folder name and session id. Content search is not built (needs full transcript scan). |
| Filters | Agent (All, Claude, Kiro), Folder (This folder, All folders; default This folder when the window is a folder window, All folders for a plain window), Starred, Archived, plus **Date** (Any, Today, 7 days, 30 days) and **Sort** (Updated, Created, Title, Starred first). Kore had no sort, date or folder filter; these are additions that the request asks for. Defaults match Kore: newest updated first. |
| Counter | Archived count on the toggle as Kore (`HistoryPanel.swift:178`). |
| Modal selection | Checkbox rows, Select all acts on filtered rows only, selection pruned on filter change. Shift-click range select and ⌘A are additions. |
| Bulk actions | Archive or Restore, Delete (as Kore). Additions: **Star or Unstar**, **Rename** (one dialog with a pattern `{title} {n}` or a prefix; applies to `title` in the store only), **Move agent files to Trash** only through the second confirmation. All skip running sessions and say so in the counter. |
| Delete | Step 1 entries only (`deleted: true`); step 2 lists CLI files and moves them to the Trash. Add **Undo** for entries: the Archived view gets a "Deleted" chip, since Kore wrote the data to restore but never exposed it. |
| Keyboard | Panel: ↑ ↓ Return Esc as Kore (3.5). Additions: ⌘F focus search, ⌘⇧H open the panel (no shortcut exists in Kore; key `history-toggle` in `keys.zig`; check it does not clash with Ghostty), in the modal Space toggles the lit row, ⌘A select all, Delete key opens the delete confirmation, Esc closes confirmation then modal. Keys must be rebindable like the rest of `keys.zig`. |
| Refresh | On open, same "each list shows as it arrives" rule. Claude is a file scan; Kiro is a process. Show Claude rows first. |
| Imported tag ("from X") | Not built (no import). |
| Forks | Not built (fork buttons are chat-only; Rohit has them off). |

---

## 4. Missed non-agent features and defaults (not in KORE-PARITY.md or KORE-LOOK.md)

| ID | Kore feature | Where | MeowTerm design | Phase |
| --- | --- | --- | --- | --- |
| M1 | **Default folder.** Kore has no setting; the effective default is the recent list (`recentFolders`, max 20, newest first, only folders that still exist) offered on Welcome, and a window per folder that restores its `openTabs.<folder>`. Rohit's data: one recent folder, `~/Developer`. | `AppModel.swift:12-13`, `:39-55`, `:99-108`; `WelcomeView.swift:42-70` | Key `default-folder` (path, `~` allowed, default `~`). Used for: a new window with no folder, a new tab when `new-tab-cwd = home`, the Open Folder panel's start directory, and the Welcome window's first recent row. Settings ▸ General: "Default folder" with Choose… and a "Use ~/Developer" is not hard-coded (set by Rohit). Reuse `config.expandHome` (`config.zig:171`). | 2 |
| M2 | CLI search path and Locate… for the CLIs. | `Core/CLILocator.swift`, `Core/CLIExecutable.swift:216`; prefs `cliSearchPath`, `cliSearchPath.dev` | Not needed for typed commands. Helper processes use `$SHELL -lc`. Key `agent-path` override only. | 4 |
| M3 | Per-session tab look (icon, colour) restored with the session. | `Settings/TabLooks.swift` (known as L4) | Store inside `history.json` keys `icon`, `color` for agent sessions, so a resumed session keeps them. | 4 |
| M4 | Stay Awake. | A15 | See 2.6. | 4 |
| M5 | Reload Tab (⌘R) and Reload Window (⇧⌘R): a chat closes its CLI and reopens from its history, same model and draft; waits until the turn ends. | `KoreApp.swift:` `ExplorerCommands`; `Workspace.swift:442-481` | `Reload agent` = Ctrl+C, wait for prompt, type the resume command. Only for agent tabs; for plain terminals ⌘R is not bound. Key `reload_agent`. | 5 |
| M6 | Stop (⌘.). | `KoreApp.swift:` `ExplorerCommands`; `Workspace.swift:` `perform(.stop)` | B13. | 4 |
| M7 | Quit counts agents; close asks while working. | A13, A14 | 2.6. | 4 |
| M8 | Go to File (⌘P), Go to Line, Search (⇧⌘F), Save, Auto Save, Show/Hide Explorer (⇧⌘E). | `KoreApp.swift:` `SaveCommands`, `ExplorerCommands` | Belong to R5 (IDE features) in KORE-LOOK; listed here only so the menu rows are not forgotten: each is a menu item with its key. | R5 |
| M9 | Terminal menu: Show/Hide Terminal (⌃`), Rename Terminal…, New Terminal (⌃⇧`). | `KoreApp.swift:` `TerminalCommands`; `Terminal/TerminalPanel.swift` | R3 (bottom panel). Kore's panel also lists **agent background commands**; chat-only, not built. | R3 |
| M10 | Account… on ⌘, (the Kore settings window is on ⌥⌘,). | `KoreApp.swift:` `AccountCommands` | MeowTerm: ⌘, opens Settings (KORE-PARITY K5). Account is out. | n/a |
| M11 | `kore <folder>` command line and `kore-cli` (a dev REPL for the core). | `Sources/kore-cli/main.swift:1-20` | `meow` CLI exists (`ipc/`). Add `meow agent claude\|kiro [--resume id]` that opens a tab and types the command, and `meow history [--json]` listing the store. | 4 |
| M12 | Energy attribution: CLIs run through Kore's own binary with disclaim so Activity Monitor does not charge their builds to Kore. | `Core/Disclaim.swift:1-61` | Not applicable: libghostty spawns the child. Note only. | none |
| M13 | Child reaper: ends CLIs left behind when Kore dies. | `Core/ChildReaper.swift:1-30` | Not applicable to terminals: closing the PTY hangs the process group up. Note only. | none |
| M14 | Usage tracking: plan snapshots and per-session usage log, a Usage page. | `Core/KoreUsage.swift`, `Core/UsageIndex.swift`, `Core/PlanSnapshot.swift`; `snapshots.jsonl` is 655 KB on Rohit's Mac | Out for the first agent release. Only the 5-hour meters (B3) are built. Decision for Rohit whether the history of snapshots matters. | later |
| M15 | Link (phone companion socket and title-row mark). | `Sources/KoreLink/`, `LinkViews.swift`, `WorkspaceView.swift:434-437` | Out. No Link data in Rohit's support folder. | none |
| M16 | Chat import between CLIs, Board tiles for chats. | `Import/`, `Board/BoardTiles.swift` | Import out. Board is R6; its tiles would show agent state from 2.3. | R6 |
| M17 | Work lines in macOS energy: `NetworkWatch` (waits when offline) and `CronSchedule` (Claude `CronCreate` next-run display). | `NetworkWatch.swift`, `Core/CronSchedule.swift` | Chat only. Out. | none |
| M18 | Dock drop of a folder, `open -a Kore <folder>`. | `KoreApp.swift:` `application(_:open:)` | Already W2. | 4 |

---

## 5. Proposed build order and config keys

### 5.1 Order

Each step is usable on its own. Test files named are unit tests that need no app launch (`zig build test`).

| Step | Deliverable | Depends on | Tests |
| --- | --- | --- | --- |
| 1 | Surface wrappers: `readScreen`, `foregroundPid`, `pressKey`, `processExited` in `ghostty/surface_view.zig`. | none | compile only |
| 2 | `agent/session_files.zig`: ports of `claudeWorking`, `claudeScreenMode`, `claudeDraft`, `kiroSession`, `kiroFooter`, `kiroContext`, `claudeContext`, `claudeSettings`, `lastMatch`, `tail`; plus `agent/control.zig`: `resumeCommand`, `modeAction`, `PendingChange`, `quote`. | none | Port Kore's tests: `Tests/KoreUITests` for these (look for `CLIControl` and `CLISessionReader` tests); use fixture strings for footers. |
| 3 | History store `model/history.zig` (3.8) and Kore import. | none | round trip, merge, corrupt file, concurrent write |
| 4 | Detection and badges: 1 s poll, tab state, sidebar second line, working underline, close and quit counts, finish alert. | 1, 2 | state transitions as pure tests |
| 5 | Launch buttons and typed command, resume on relaunch. | 1, 4 | command builder tests |
| 6 | History panel (list, search, agent, starred, archived, rename, star, archive, open, keyboard). | 3, 5 | filter and sort pure tests |
| 7 | Bottom bar: mode, model, effort, session id, context, then pending queue and safe typing. | 2, 4 | PendingChange tests |
| 8 | History modal: select, bulk archive, bulk star, bulk rename, delete with two-step confirmation and Trash. Date, sort and folder filters. | 6 | selection hygiene tests |
| 9 | Stay Awake, Remote Control button, Stop, Reload agent. | 4, 7 | |
| 10 | Usage meters (`get_usage`), Kiro checkpoint option, detail strip. | 7 | |

### 5.2 Config keys (MeowTerm `config` file style: `key = value`)

| Key | Values | Default | Replaces in Kore |
| --- | --- | --- | --- |
| `default-folder` | path | `~` | none (M1) |
| `agent-launch` | `buttons`, `menu` | `buttons` | badge menu |
| `agent-enabled-claude`, `agent-enabled-kiro` | bool | true | `kore.harness.enabled.<id>` |
| `agent-claude-mode` | `manual`, `acceptEdits`, `plan`, `auto`, `last` | `last` | `kore.defaultMode.claude`, `lastMode.claude` |
| `agent-claude-model`, `agent-claude-effort` | string | empty (CLI default) | `kore.defaultModel.claude`, `kore.defaultEffort.claude` |
| `agent-kiro-mode` | `default`, `spec` | `default` | `kore.defaultMode.kiro` |
| `agent-kiro-model`, `agent-kiro-effort` | string | empty | `kore.defaultModel.kiro`, `kore.defaultEffort.kiro` |
| `agent-path` | path list | empty | `cliSearchPath` |
| `agent-restore` | `ask`, `resume`, `off` | `ask` | none (F7) |
| `agent-bar` | bool | true | none |
| `agent-bar-meters` | bool | true | none |
| `agent-sidebar-detail` | bool | true | vertical tabs detail (`WorkspaceView.swift:1629`) |
| `agent-kiro-checkpoint` | bool | false | `kore.kiro.contextCheckpoint` (default true) |
| `agent-kiro-checkpoint-prompt` | path to a text file | empty | `KoreSettings.swift:23-29` |
| `agent-stay-awake` | `off`, `agents`, `always`, `1h`, `4h` | `off` | `stayAwake.on`, `stayAwake.mode` |
| `notify-sound-finished`, `notify-sound-approval` | system sound name or `none` | `none` | `kore.alert.*.sound` |
| `notify-bounce-finished`, `notify-bounce-approval` | bool | false | `kore.alert.*.bounce` |
| `history-rename-in-cli` | bool | false | none |
| `history-scope` | `folder`, `all` | `folder` | none |
| `history-sort` | `updated`, `created`, `title`, `starred` | `updated` | none |
| `history-search-extra` | bool | true | none |
| `history-toggle` (keybind action) | key | `cmd+shift+h` (check clashes) | none |

Per-tab data (not config): provider icons per CLI (`kore.providerIcons`, empty in Rohit's prefs) are dropped; `icon` and `color` per session live in `history.json` (M3).

---

## 6. Not checked

| Item | Why |
| --- | --- |
| No live run of Kore, Claude or Kiro agents | instruction: do not launch Kore or MeowTerm. The `--permission-mode manual` against `default` question, the Escape and Ctrl+C stop keys, Kiro's "waiting" status value, the `cwd` field in Claude transcripts, and the all-workspaces flag spelling of `kiro-cli chat --list-sessions` are unverified. |
| Content of Kore's metadata files | only names, sizes and counts were read (privacy). Schemas come from the code. |
| `Tests/` of Kore | not opened; step 2 says to port them. |
| Codex, Link, Board internals, Usage popup internals, Account popup | out or later; read only enough to classify. |
| MeowTerm's `paths.zig` app-support location | named by reference in 3.8; confirm the directory when building. |
| Whether `Chat.isBusy` is false in CLI mode | inferred from the absence of backend events; F4, F5, B13, A11, A14 depend on that. |
| Another chat is editing MeowTerm | line numbers into `src/` were not cited except header lines of `ghostty.h`, `surface_view.zig:62`, `config.zig:10,171`; they may move. |
