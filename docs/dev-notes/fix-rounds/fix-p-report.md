# Fix round P: per-agent launch defaults, tests, E2E

Date: 2026-12-02. Nothing is committed.

## Results

| Step | Result |
| --- | --- |
| `zig build test` | 436 of 436 pass (round O's never-compiled tests included) |
| E2E run 1 (before final fixes) | 79 pass, 1 fail (AGT-04, suite), 0 skip |
| E2E run 2 (`docs/E2E-REPORT-2.md`) | 79 pass, 0 fail, 1 skip (AGT-05) |
| `zig build` | passes; MeowTerm was not running, `zig-out/MeowTerm.app` opened once for Rohit |

## Part A: per-agent launch defaults

Flags read from `claude --help` and `kiro-cli chat --help` (login shell) and `kiro-cli chat --list-models`. Kore passes no launch flags (it resumes with `claude --resume ID` / `kiro-cli chat --resume-id ID`).

| Agent | Setting (config key) | Flag | Values from the CLI | Default |
| --- | --- | --- | --- | --- |
| Claude | Permission mode (`agent-claude-mode`) | `--permission-mode` | acceptEdits, auto, bypassPermissions, manual, dontAsk, plan (the menu offers last, manual, acceptEdits, plan, auto) | auto |
| Claude | Model (`agent-claude-model`) | `--model` | alias (`opus`, `sonnet`) or full name | opus |
| Claude | Effort (`agent-claude-effort`) | `--effort` | low, medium, high, xhigh, max | high |
| Claude | Extra flags (`agent-claude-args`) | typed verbatim | any, for example `--chrome`, `--add-dir` | empty |
| Kiro | Mode (`agent-kiro-mode`) | `--mode` | default, spec | default |
| Kiro | Model (`agent-kiro-model`) | `--model` | ids from `--list-models` (for example `claude-opus-5.5`) | empty |
| Kiro | Effort (`agent-kiro-effort`) | `--effort` | low, medium, high, xhigh, max | empty |
| Kiro | Agent profile (`agent-kiro-agent`) | `--agent` | profile name | empty |
| Kiro | Trust all tools (`agent-kiro-trust-all`) | `--trust-all-tools` | on/off | off |
| Kiro | Trust the workspace (`agent-kiro-trust-workspace`) | `--trust-workspace` | on/off | off |
| Kiro | Extra flags (`agent-kiro-args`) | typed verbatim | any, for example `--tui` | empty |

An empty value leaves the flag out. Because Claude now has non-empty defaults, Settings writes an empty choice as `key =` (not removing the key), so "CLI default" survives a reload.

| Change | Files |
| --- | --- |
| `Launch` gains Kiro agent, trust flags and extra flags; `command` emits them; `--permission-mode` gets `manual` for MeowTerm's `default` (the CLI's choices list `manual`, not `default`); `safeExtra` refuses `; & | < > ` $ \ ( )` and control characters | `src/agent/control.zig` |
| New keys, Claude defaults auto/opus/high, validation | `src/config.zig` |
| Settings rows (Permission mode, Model, Effort, Extra flags for Claude; Mode, Model, Effort, Agent profile, two trust toggles, Extra flags for Kiro); empty-value write | `src/model/settings.zig`, `src/ui/settings.zig` |
| `defaultLaunch` is the one builder used by the launch buttons and `meow agent`; history resume uses it too (mode only when not "Last used"); restart restore adds mode and flags but keeps each tab's own model and effort; the bar's mode relaunch is unchanged | `src/agent/manager.zig` |
| `test.launch` (test mode): returns the command a launch would type | `src/testcmd.zig`, `src/testexec.zig` |

New unit tests: "launch command carries the per-agent defaults and the extra flags" (`src/agent/control.zig`), "per-agent launch keys" and changed defaults test (`src/config.zig`), "launch command names a provider" (`src/testcmd.zig`). Existing launch test updated for `manual`.

## Part B

| # | Item | Result | Files |
| --- | --- | --- | --- |
| 1 | `zig build test` | One failure: Welcome height test expected 386; the layout gives 388, which is Kore's capture height. Test corrected. Everything else, including round O's tests, passed first time. | `src/model/recents.zig` |
| 2 | E2E run, app failures | None left: TIT-07, HIS-01, EXP-01, SID-10, HIS-04 pass. | |
| 2 | HIS-01 settled | `clicks.log`: the clock click hits `MTTitleRow`, overlay `none`, and the panel opens. The earlier failure was the "Close this terminal?" dialog from the stray Cmd+W, plus the history view's missing `mt_ptr`. | |
| 2 | Part A E2E | AGT-01 to AGT-04 pass; AGT-05 skipped | `scripts/e2e/areas/settings.sh` |
| 3 | Re-run, report | `docs/E2E-REPORT-2.md` | |

## What is left

| Item | Note |
| --- | --- |
| `opus` alias | I assume it names Opus 5.5; confirm in a real Claude tab (`/model`). If you need the exact id, type it in Settings > Agents > Model. |
| Claude `--permission-mode manual` and `auto` | Names from `--help`; not tried in a session. |
| Kiro trust switches | Not covered by E2E (NSSwitch ignores injected clicks); unit-tested only. |
| Kiro `--mode default` | Typed on every new Kiro launch (as before this round). |
| Delete nothing left over | `zig-out-e2e` was removed by the suite. |

## Hand check

1. Settings > Agents: Claude shows Auto, `opus`, High; Kiro shows CLI default model and effort.
2. Click the Claude launch button in an empty tab: the line typed is `claude --session-id '...' --permission-mode 'auto' --model 'opus' --effort 'high'`; the CLI starts in auto mode. Check `/model`.
3. Set Effort to CLI default, relaunch: no `--effort` in the line.
4. Type `--chrome` in Claude Extra flags: it is appended; `;` in the field is refused (config diagnostic).
5. Kiro: turn on Trust all tools, launch: `--trust-all-tools` appears.
6. History: open a Claude row: `claude --resume 'id' --model 'opus' --effort 'high'` (mode is left alone while Mode is Last used).
7. Change mode in the agent bar: only that tab changes.

Not checked: no real agent session was started; defaults on a live CLI are unverified.
