# Roadmap P1: agent signals

Status: code written, `zig build` passes. Not launched, no unit tests or E2E run, nothing committed. Test blocks were written but never compiled, so the first `zig build test` may show typos.

## Per improvement

| # | Improvement | Built | Files |
|---|---|---|---|
| 1 | Needs-you cue and jump | Amber 1 pt ring with a 14 pt glow on the row, an amber "needs you" pill at the right of the name line, state line in amber. `Cmd+Shift+U` (action `jump_waiting`, also File > Go to Waiting Agent) selects the tab that has waited longest in the window. Title row shows an amber chip "N waiting · ⇧⌘U" (bare "N" under 700 pt) left of Stay Awake; clicking it jumps. | `agent/state.zig` (`needs_since`, `oldestWaiting`), `agent/manager.zig` (`waiting`), `ui/sidebar.zig`, `ui/draw.zig` (`glowRing`, `pill`), `ui/titlerow.zig`, `ui/geometry.zig` (`.waiting` button, label and chip widths), `ui/keys.zig`, `ui/commands.zig`, `app/app.zig` |
| 6 | Agent rows | Row is 54 pt, two lines: name (rounded) with the model in tertiary after it when 48 pt of room remains, then "Working · 4m · Edit view.zig", "Needs you · 2m · api" or "Idle · 18m · docs" (+ " · N agents"). While working, the last tool (Claude and Kiro transcript tails) replaces the folder. Working cue is three paw dots in the provider colour (1.2 s loop, 150 ms stagger, 0.25 to 1; static at 0.6 under Reduce Motion), replacing the sliding band and the spinner on detail rows. Folder, model and state go to the row tooltip. New setting "Compact agent rows" (32 pt, one line, default off). | `agent/state.zig` (`detailLines`, `rowState`, `elapsedText`), `agent/session_files.zig` (`claudeLastAction`, `kiroLastAction`), `agent/manager.zig` (`sidebarInfo`), `ui/look.zig` (`agent_row_h` 54, `agent_name_y` 18, `agent_line1_y` 37, paw and pill tokens), `ui/rowanim.zig` (`pawAlpha`), `ui/sidebar.zig`, `app/config.zig`, `model/settings.zig` |
| 4 | Agent bar meter | One threshold rule (`state.meterLevel`: amber from 70, red from 85) now drives the context bar and the usage meters (usage was red at 90). One 400 ms ring pulse when context crosses 85 (not under Reduce Motion; fires on a crossing seen after the agent has been attached for a few polls). Context tooltip: "Context 78% · 156k of 200k tokens" (Claude; Kiro shows the percentage only). 56 by 6 bar with ticks was already done in P0. | `agent/state.zig`, `agent/manager.zig` (`startCtxPulse`), `ui/agentbar.zig`, `ui/look.zig` |
| 8 | Group header counts | A folded group shows a teal "● n" for working and an amber "● n" for waiting beside the tab count. Collapsed rail: the group's dot is amber when anything waits, else teal. Unfolded groups unchanged. | `agent/manager.zig` (`groupCounts`), `ui/sidebar.zig` (`drawGroupCount`) |
| 14 | Collapsed rail | Badge dot on the mark: amber waiting, provider colour working, none idle. Amber count chip on the corner of the collapse button while any agent waits. Tooltip gives name, "Claude · model", folder and state line. | `ui/sidebar.zig`, `agent/manager.zig` (`agentState`) |
| 19 | Idle time and cleanup | `idle_since` tracked per agent; row shows "Idle · 3h". Setting "Dim idle agents" (off, 1, 2, 4, 8 h; default off) fades an idle, unselected row to `alpha.dimmed`. Command "Close Idle Agents…" (File menu, no default key, action `close_idle_agents`) opens a dialog listing agents idle past the dim time (2 h when dimming is off), each with its own Keep checkbox; Close closes the unticked tabs through the normal close path (unsaved-file prompt included). Never automatic. | `agent/state.zig`, `agent/manager.zig` (`idleAgents`), `ui/commands.zig` (`closeIdleAgents`), `ui/overlay.zig` (`keep_list` option on dialogs), `app/config.zig`, `model/settings.zig` |
| 23 | Close confirmation | Closing a tab whose agent works or waits asks `Close "name"?` with "Claude is working (running 4m). Closing stops the turn. Reopen with ⌘⇧T." (or the waiting wording). Buttons Close (red) and Keep; Keep is the default (Return), Escape keeps. An idle agent closes with no question. | `agent/state.zig` (`closeBody`, `closeNeedsAsk`), `agent/manager.zig` (`closeInfo`), `ui/commands.zig` (`askAgentClose`) |
| 13 | Title row labels | From 700 pt wide, Stay Awake and History carry "Awake" and "History" next to the icon; narrower, icons only. Stay Awake holding gets a teal 16 percent tint and a teal icon and label. Tooltips unchanged. Folder-name room and strip room follow the wider buttons. | `ui/titlerow.zig`, `ui/geometry.zig`, `ui/look.zig` |

## P0 leftovers done here

| Item | State |
|---|---|
| Agent row 54 pt, two lines | Done (see #6). |
| E1 card shadows | Done: each card has a plain rounded shadow layer (0 10 24, 38 percent dark, 14 percent light; Core Animation radius 12) inserted below the cards in the split view's layer, re-placed on layout, sidebar drag and theme change. `ui/window.zig` `placeShadows`, `ui/look.zig` `shadow`. |
| Working pulse, needs-you ring and glow | Done (see #1, #6). |
| Paw mark in empty states | Not done: belongs to #12 (Phase 4). |
| Row hover 120 ms fade, panel appear animation | Not done. The roadmap lists them under motion, not under any P1 item. |
| SF Rounded on Settings page titles and Welcome | Not done (native text fields). |

## New settings (Settings > Agents > Agent bar)

| Key | Default | Notes |
|---|---|---|
| `agent-row-compact` | false | Needs "Detail in the sidebar". |
| `agent-idle-dim` | off | off, 1h, 2h, 4h, 8h. Also sets the limit for Close Idle Agents (2 h when off). |

New action keys: `jump_waiting` (default `Cmd+Shift+U`), `close_idle_agents` (no default key). Both can be rebound in the config.

## Not built, and why

| Item | Why |
|---|---|
| Cost pill in the agent bar (#4) | Neither CLI writes a cost figure into the session files MeowTerm reads (read-only rule). The spec says "when the CLI reports it", so nothing is drawn. |
| Unsaved-edit count in the close question (#23) | Files with unsaved edits already get their own Save, Don't Save, Cancel question before this one; this question therefore never sees them. |
| Group close and window close wording (#23) | Spec names the tab. Group, window and quit questions keep their text. |
| Needs-you cue when "Detail in the sidebar" is off | The row is a plain row then and has no state; the title chip and Cmd+Shift+U still work. |
| Jump across windows (#1) | Cmd+Shift+U and the chip look at the current window only. |

## Risks and limits

| Item | Note |
|---|---|
| Last action while the tab is hidden | The transcript tail is read only for the visible tab (existing rule), so a background agent keeps its last known action. |
| Last action for Kiro | Read from `toolName` and `path` or `command` in `messages.jsonl`; checked against the format the existing touch parser documents, not against a live session. |
| Elapsed time refresh | Rows redraw on state change and every fifth poll, so "4m" can lag by a few seconds. |
| E1 shadow direction | The y offset follows the dialog shadow's sign (down on screen). If it lands above the card, flip `e1_dy` sign in `placeShadows`. |
| Dialog Keep list | New `keep_list` option reports ticked line numbers as "0,2," in the callback text; only Close Idle Agents uses it. |
| Pulse trigger | The 85 percent pulse is suppressed in the first four polls after attach, so an agent attached already full does not pulse. |
| Tests | Written for: row text, elapsed text, idle clock and dim limit, needs-you clock and oldest wait, close body, meter levels, paw alpha, last-action parsing, kept-line matching, title button widths with labels and chip, config defaults. None compiled or run. |

## Hand-check list

1. Start an agent that works: row is 54 pt; line 2 reads "Working · Nm · <tool> <file>"; three paw dots pulse at the right of the name line in the provider colour; the mark does not spin. With Reduce Motion on, the dots are still.
2. Agent asks for approval (or fake it with a Claude permission prompt): row gets an amber ring with glow, "needs you" pill, amber state line; title row shows "1 waiting · ⇧⌘U" past 700 pt and "1" below.
3. Press Cmd+Shift+U with two waiting agents: the one that waited longest is selected. With none waiting: nothing happens.
4. Click the title-row chip: same jump. Hover it: stronger fill and the tooltip.
5. Fold a group holding a working and a waiting agent: teal "● 1" and amber "● 1" before the tab count. Unfold: gone.
6. Collapse the sidebar to the rail: waiting agent has an amber dot on its mark, working one a provider-colour dot, idle none; an amber count chip sits on the collapse button; hovering a row shows name, model, folder and state.
7. Let an agent idle: "Idle · 1m", "Idle · 1h" and so on. Set "Dim idle agents" to 1 hour (or edit the config) and check the row fades while another tab is selected, and does not fade while it is the selected tab.
8. File > Close Idle Agents…: dialog lists idle agents with a Keep box each; tick one, choose Close: only the unticked tabs close. With none idle an alert says so.
9. Close a tab with a working agent: `Close "name"?`, body names Claude or Kiro, run time and Cmd+Shift+T; Return keeps it, Escape keeps it, Close closes it. Close an idle agent tab: no question. Close a plain shell with a running command: the old question.
10. Context meter: amber from 70 percent, red from 85; usage meters use the same colours; hover the context bar for token counts; the ring pulses once when it crosses 85 (not with Reduce Motion).
11. Window wider than 700 pt: title row shows "Awake" and "History" labels; narrower: icons only; folder name still fits between the cog and the chip. Stay Awake set to "while agents work" with one working: teal tint behind the button.
12. Settings > Agents: "Compact agent rows" gives 32 pt agent rows with name, mark, paw dots or pill, and idle time at the right. "Dim idle agents" saves and takes effect without a restart.
13. Sidebar and terminal cards show a soft shadow below and around them on the dark backdrop (lighter on a light theme); it follows a sidebar drag and a window resize; at zoom 0.6 and 2.5 the corners still match.
14. Rebind `jump_waiting` in the config file: the new key works and the menu shows it.
15. Switch themes (Nord, then a light one): sizes stay, only colours change; the amber and teal cues stay readable.

Skipped or unchecked: nothing launched, no unit tests run, no screenshots. Risk: the shadow layers, the glow and the title-row widths are unverified on screen.
