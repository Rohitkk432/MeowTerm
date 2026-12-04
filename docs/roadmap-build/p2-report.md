# Roadmap P2: find and move

Status: code written, `zig build` passes (exit 0). Not launched, no unit tests or E2E run, nothing committed. Test blocks were written but never compiled (`zig build` skips them), so the first `zig build test` may show typos.

## Per improvement

| # | Improvement | Built | Files |
|---|---|---|---|
| 2 | Command palette and tab switcher | `Cmd+K` (action `command_palette`, Edit > Command Palette) opens the Go to File picker as a palette. Rows come in three groups: Tabs (title, then "Claude · folder · state"), Actions (menu title, shortcut at the right) and History (newest 60 live chats, "Claude · folder · age"). Fuzzy match on the title, then on the second line at a lower weight. Matched letters in the accent. Groups are capped at 8, 8 and 6 and ordered by their best match, so Enter runs the best hit overall; an empty query shows Tabs, Actions, History. Enter or a click: selects the tab, runs the action, or resumes the chat (`manager.openSession`). Also lists "Start Claude in This Tab" and "Start Kiro in This Tab". The picker gained group captions (`section_fn`) and a right-aligned key (`Row.key`); Go to File is unchanged. | `model/palette.zig` (new, ranking), `ui/palette.zig` (new), `ui/picker.zig`, `ui/keys.zig`, `ui/commands.zig`, `app/app.zig`, `tests.zig` |
| 16 | Sidebar keyboard control | With the sidebar focused (`⌥⌘E`): typing filters the rows by title and folder name (fuzzy, folded groups searched, a group header stays when a member matches); a 28 pt field replaces the strip while a query exists; Backspace edits, Escape clears first and leaves second, Return keeps the tab and returns to the terminal; Up and Down walk the rows left. `F2` renames the active tab inline. `⌘↑` and `⌘↓` move the tab. `Space` with an empty query folds the active tab's group. Clicking a row, the strip or empty space ends the query; dragging is off while filtered. The 2 pt teal focus ring was already there from P0. | `model/workspace.zig` (`tabMatches`, `rowsMatching`), `ui/sidebar.zig`, `ui/window.zig` (`changed` lists the matches), `ui/look.zig` (`sidebar.find_h`) |
| 17 | Rich tab tooltip | A terminal or agent tab's tooltip is now: title (semibold), `~/folder · branch`, `Claude · Opus 4.5 · 1h 12m`, the row's state line when the row hides it (collapsed rail, compact rows), `session <id>`. Branch is read from `.git/HEAD` (also a worktree's `gitdir:` file), up to 16 folders upward. The overlay tooltip now draws several lines: first line semibold, second secondary, rest tertiary, width of the widest line (max 320). File tabs keep their path text. The text is rebuilt at most every 2 s per tab. | `model/tabtip.zig` (new), `ui/overlay.zig`, `ui/sidebar.zig` (`richTip`) |
| 15 | Pin tabs | `Cmd+Opt+P` (action `toggle_pin`, File menu, and "Pin Tab" or "Unpin Tab" in the tab menu). Pinned tabs form a block above everything else, outside any group, and keep their order. A pinned row shows a pin glyph where the close mark is (teal on hover or when selected, tertiary otherwise) and a hairline closes the block. Click on the glyph selects; Close Tab stays in the tab menu (and `Cmd+W` still closes). A pin survives restart (`pinned` key in the session file, absent means false). Drops and moves are clamped to the block by `normalizePins`; a pinned tab cannot join a group. The horizontal strip shows the glyph too. | `model/workspace.zig` (`Tab.pinned`, `setPinned`, `pinnedCount`, `normalizePins`), `model/persist.zig`, `ui/sidebar.zig`, `ui/tabstrip.zig`, `ui/commands.zig` (`togglePin`) |
| 9 | Notifications centre | Bell in the title row, left of the waiting chip, with a teal point while events are unseen. Its popover (340 wide, E2, radius 18) lists the last 50 events newest first: a finished agent turn, an agent that needs you, a terminal notification (OSC 9/777 title and body), a command that ended in a background tab. Each row: kind point, title, verb, "Claude · folder · 14m ago". Click or Return selects the tab and brings its window forward; Up, Down, Escape work; "Clear" empties the list. In memory only. New setting Settings > Notifications > Notifications centre > "Keep history" (`notify-history`, default on); off hides the bell and records nothing. Action `open_notifications` (File > Notifications, no default key). | `model/inbox.zig` (new), `ui/notifications.zig` (new), `ui/titlerow.zig`, `ui/geometry.zig` (`.bell` button), `ui/look.zig` (`notifications` tokens), `agent/manager.zig` (`recordEvent`), `ui/commands.zig` (`activity`), `ghostty/actions.zig`, `app/config.zig`, `model/settings.zig` |

## New settings and keys

| Key | Default | Where |
|---|---|---|
| `notify-history` | true | Settings > Notifications > Notifications centre > Keep history |
| `command_palette` | `Cmd+K` | rebindable `keybind` action |
| `toggle_pin` | `Cmd+Opt+P` | rebindable |
| `open_notifications` | none | rebindable |

## Deviations from the spec, and what was not built

| Item | Note |
|---|---|
| Palette dwell on History | The chats are copied at every keystroke from the last scan. A scan that finishes while the palette is open shows its chats with the next keystroke, not by itself. |
| Palette shortcut | `Cmd+K` is Terminal's "clear screen" in other terminals. It is taken here as specified; rebind with `keybind = cmd+k=unbind` if the shell needs it. |
| Palette, History content | Titles only. Search inside chats is item 3 (Phase 3). |
| Tab tooltip, dirty star | The branch has no `*` for uncommitted changes: it needs `git status`, which is item 7 (Phase 3, off the main thread). `shortcut:` comment in `tabtip.branchOf`. |
| Tab tooltip, length | Up to five lines for an agent (title, folder, agent, state, session). The spec mock shows three; the extra lines appear only on the collapsed rail or compact rows (state) and when a session id is known. |
| Pin, close | `Cmd+W` and the File menu still close a pinned tab. The spec says closing needs the menu; the mouse path does. |
| Pin, rail | The collapsed rail shows no pin mark (no room beside the mark). |
| Sidebar typing, highlights | The query is shown in the field; matched letters are not highlighted in rows. |
| Sidebar typing, field place | The field covers the strip while a query exists, instead of sliding in above it (no layout shift). |
| Bell, windows | One list for all windows. A click goes to the tab's own window. |
| Notifications, agent "finished" | Recorded for every finished agent turn of at least the existing minimum length, not only for background tabs (the sound and Dock rules are unchanged). |

## Risks and limits

| Item | Note |
|---|---|
| Picker sections | `picker.zig` now measures rows with captions; Go to File and project search use no sections and should draw as before. The first thing to look at if either list is off by a row. |
| Title row | The bell adds 34 pt to the right cluster, so the folder name and the strip lose that room. At 700 pt wide and under the folder name may disappear sooner. |
| Tooltip buffer | Raised to 640 bytes; a longer text is cut. |
| Test blocks | New: `model/palette.zig` (3), `model/inbox.zig` (4), `model/tabtip.zig` (3), `workspace.zig` (pins 2, find 1), `persist.zig` (pin round trip), `geometry.zig` (bell), `keys.zig` (palette and pin keys). None compiled or run. |

## Hand-check list

1. `Cmd+K` in a window with several tabs, one agent: the list shows Tabs, Actions, History with captions; type `rel`: the best group comes first and matched letters are teal; Enter on a tab selects it, on an action runs it, on a chat opens it in a new tab.
2. Palette with an empty query: Tabs (up to 8), Actions (up to 8, shortcuts at the right), History (up to 6). Arrow keys scroll past a caption without hiding the selected row. Escape closes.
3. Go to File (`Cmd+P`) and project search still look and scroll as before.
4. Sidebar focus (`Cmd+Opt+E`), type `api`: only matching tabs (and their group headers) stay; the field replaces the strip; Backspace to empty restores the list; Escape once clears, twice returns to the terminal.
5. In that state press Up and Down: the selected tab changes among the matches only. Click a row: that tab opens and the full list returns.
6. `F2` renames the selected tab in place; `Cmd+Up` and `Cmd+Down` move it; `Space` on a grouped tab folds its group.
7. Hover a shell tab for about a second: tooltip shows title, `~/path · branch`; inside a git worktree the branch still shows; outside a repository only the path.
8. Hover an agent tab: second line `Claude · Opus 4.5 · 1h 12m`, last line `session <id>`; collapsed rail and compact rows also show the state line. A file tab still shows its path.
9. Pin a tab (`Cmd+Opt+P`, and from the tab menu): it moves under no group to the top, gets a pin glyph, a hairline follows the block. Drag another tab into the block: it lands under it. Drag the pinned tab down: it stays in the block. Drop a tab onto a pinned tab and hold: no group forms.
10. Click the pin glyph: the tab selects, nothing closes. Tab menu > Close Tab closes it. Quit and reopen: the pin is still there.
11. Pin a tab inside a group: it leaves the group. Unpin: it stays just under the block.
12. Make an agent finish or ask for approval while another tab is selected: the bell gets a teal point; open it: the event is listed with tab name, verb, "Claude · folder", age; the point goes. Click the row: that tab selects.
13. Send `printf '\e]9;Build done\a'` in a tab: it appears as a notice. Clear empties the list and the popover shrinks.
14. Settings > Notifications > Keep history off: the bell disappears and the folder name gets its room back; on again: the bell returns (the list is empty).
15. Theme switch (Nord, a light theme): only colours change in the palette, the bell popover and the sidebar field.

Skipped or unchecked: nothing launched, no unit tests run, no screenshots. Risk: the picker's section layout, the multi-line tooltip and the title-row widths are unverified on screen.
