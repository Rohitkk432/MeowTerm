# Fix round Q: History hides Kiro sub-agent sessions

## Field that marks a sub-agent session
`rootConversationId` in `~/.kiro/sessions/<hash>/sess_<id>/session.json`. It holds the id of the main
session that spawned it and differs from the session's own `id`. Main sessions have no such field.

Example path (no content read here): `~/.kiro/sessions/c1d5e6dcc7899e3e/sess_<session-id>/session.json`
(`agentMode` `wf-coder`, `rootConversationId` set).

Checked on all 3,592 session.json files (read only): 220 carry the field, every one differs from its own id, and
all 220 have an `agentMode` of `wf-coder` 140, `semantic_reviewer` 30, `wf-workflow-creator` 24, `wf-planner` 21,
`wf-code-reviewer` 4, `wf-pr-submitter` 1. The other 3,372 have no field. `kiro-cli chat --list-sessions` returned no
sessions in this folder, so its JSON shape was not checked for the field; the code also reads it there if present.
Kore was not needed for the rule.

## Files changed
- `src/agent/listing.zig`: `kiroIsSub`, `kiroClassify` (returns null for a sub-agent and records its id), `kiroFromListSkipping`;
  `scanKiroFiles` now takes a list that collects the hidden ids; `scanClaude` skips top-level `agent-*.jsonl`.
- `src/agent/manager.zig`: both `scanKiroFiles` callers updated; the CLI-list merge skips ids found to be sub-agents
  (without this, the CLI list could have re-added them).

Hidden at the scan, so the History panel, the large History window, search and counts all lose them. The existing `wf-*` rule is kept.
MeowTerm never listed Kiro sub-agent sessions as openable transcripts (only Claude `subagents/agent-*.jsonl`, in `subagents.zig`, unchanged).

## Claude sidechains
Not affected. Sub-agent transcripts live in `<session>/subagents/` and `scanClaude` reads only top-level `*.jsonl`. Of the 67 top-level files,
none contains `"isSidechain":true`, and none is named `agent-*`. I added a skip for top-level `agent-*.jsonl` as a guard for older Claude builds.

## Counts (current ~/.kiro/sessions)
| | Sessions |
|---|---|
| Total session.json | 3,592 |
| Hidden (sub-agent) | 220 |
| Shown | 3,372 |
| Newly hidden by this round (`semantic_reviewer`) | 30 (the 190 `wf-*` were already hidden) |

## New test (written, not run)
`kiro sub-agent sessions are told apart by rootConversationId and hidden` in `src/agent/listing.zig`: fake main, sub-agent and
own-root session JSON, plus a CLI-list JSON where sub-agents are dropped by recorded id and by their own field.
Run later with `zig build test`.

## Build and app
`zig build` passes. The osascript quit was refused (`A privilege violation occurred. (-10004)`), so the running MeowTerm
(pid 2004) was left untouched. I ran `open` on the bundle once; it is the same app, so no second copy and the old build keeps running.

## Hand check
1. Press Cmd+Q on MeowTerm and relaunch `<repo>/zig-out/MeowTerm.app`.
2. Open History: no `semantic_reviewer` or `wf-*` sessions appear; count is about 220 lower than before for Kiro.
3. Open the large History window and search a title of a known sub-agent session: no hit.
4. A normal Kiro chat you started still appears, and Claude sessions are unchanged.
