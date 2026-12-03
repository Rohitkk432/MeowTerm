# Fix round E: PARITY-AUDIT-2 WP4, WP6, WP7, WP9 and the round D leftovers

2026-12-02. Code only, then `zig build` and `zig build test`. Nothing was launched, screenshotted, committed or sent input. No sub-agents. No Claude or Kiro session was started. Paths are relative to `<repo>/src`; line numbers are as of this round.

## 1. Result

| Check | Result |
| --- | --- |
| `zig build` | passes |
| `zig build test` | **351 of 351 passed** (336 before; 15 new tests) |
| Rows closed | N8, F5 (WP4); N11, F8 (WP6); N21, N22 (WP7); N9, F4 last part (WP9); round D: working spinner, selected-focused 16 percent, panel list scroll |
| Rows left | see section 3 |

## 2. Rows closed

### WP4 Editor commands (N8, F5)

| What | Where |
| --- | --- |
| Auto-pair `( [ {` and quotes, only before a space, tab, line end, closer, comma or semicolon; a quote not after a word character or the same quote | `model/editbuf.zig:253` `typeChar` |
| Step over a closer or quote that follows the caret | `model/editbuf.zig:253` (`move_only` edit, no text change, no undo step) |
| Wrap selection: a bracket or quote typed over a selection wraps it and keeps it selected | `model/editbuf.zig:253` |
| Pair delete and Backspace to the tab stop (spaces only; tabs use the text view's own) | `model/editbuf.zig:276` `backspace`; hook `ui/fileview.zig:899` (`deleteBackward:`) |
| Typing hook: a single ASCII key typed in the editor while it is first responder, code and markup only (not plain text or Markdown) | `ui/fileview.zig:843` `shouldChange`, `:838` `pairsOn` |
| ⌘] ⌘[ shift lines | `ui/fileview.zig:939` `shiftLines` (uses `editbuf.indent` and `outdent`) |
| ⌘L select line, grows by one line each press | `model/editbuf.zig:304` `selectLine`; `ui/fileview.zig` `selectLine` |
| ⇧⌘K delete lines (the last line takes the newline before it) | `model/editbuf.zig:311` `deleteLines` |
| ⌥↑ ⌥↓ move lines, ⇧⌥↑ ⇧⌥↓ copy lines, selection follows | `model/editbuf.zig:321` `moveLines` |
| ⌥Z word wrap; on from the start for Markdown and plain text, as Kore | `ui/fileview.zig:980` `toggleWrap`, `:986` `applyWrap` |
| Keys and menu: nine actions in the key table and the Edit menu; a terminal in front lets the keys through to the shell (`tableAction` skips them, `validateItem` greys the items without a text editor) | `ui/keys.zig:309` `isEditorAction`; `ghostty/surface_view.zig:408`; `app.zig:383`, `:247` |
| Trimmed context menu: Cut, Copy, Paste, Select All, Transformations (upper, lower, capitalise); no Speech, Layout Orientation or Substitutions; drawn by MeowTerm's own menu, not the system one | `ui/fileview.zig:1017` `textMenu` (text view switched to an empty subclass `MTEditorText`) |
| Esc closes an open change peek or any menu | `ui/fileview.zig` `doCommand`, `cancelOperation:` (the peek is a MeowTerm menu, which also takes Esc itself) |

### WP6 Quick Open (N11, F8)

| What | Where |
| --- | --- |
| Recently opened files on empty input, caption "recently opened", 20 per window, each once | `model/recents.zig:31` `remember`; `ui/window.zig` `recent_files`; `ui/files.zig:202` `qoQuery` |
| `:` line mode replaces the Go to Line prompt: the list hides, the placeholder reads "Go to line 1–N" or "Open a file to go to a line", Return goes to the line; ⌃G and the status row's Go to Line open it with `:` in the field | `ui/files.zig:169` `goToLine`, `:248` `qoAccept`; `ui/picker.zig:120` `hidden` |
| Accent on matched characters (title semibold, folder part regular), file name matched first | `model/fileindex.zig:150` `match` (Kore `FuzzyMatch`, same scoring); `ui/files.zig:271` `qoRow`; `ui/picker.zig:380` `drawMarked` |
| Git tint on a file's row | `ui/explorer.zig` `tintOf`, used by `qoRow` |
| Empty states: "No recently opened files", "No matching files" | `ui/files.zig` `qoEmpty` |
| A pick no longer reads the source after it was freed (the picker freed it when the popover closed, before `pick` ran) | `ui/picker.zig` `choose`, `closedCb` (`picking`) |

### WP7 Strip leftovers (N21, N22)

| What | Where |
| --- | --- |
| Tabs start past a docked explorer: `max(base, dock + 8)`, top strip only | `ui/geometry.zig:161` `setDock`, `stripX0`; set in `ui/tabstrip.zig` `compute` and `ui/titlerow.zig` `winOf`, `sync`; the row redraws on every explorer layout |
| Others slide while one drags: the dragged tab follows the pointer inside the strip, the tabs and chips it passes move one slot, glided over 0.15 s (off under Reduce Motion) | `ui/strip_layout.zig:195` `dragTarget` with `clampDrag`, `tabShift`, `chipShift`; `ui/tabstrip.zig:154` `trackDrag`, `:465` `dragged` |
| Drop lands where the slide showed (the old gap line is gone) | `ui/tabstrip.zig` `up` |
| Working point on a folded chip: the text colour while a tab in it works, sand while one waits; the chip is wider by the point | `agent/manager.zig:228` `groupState`; `ui/tabstrip.zig` `drawChip`, `chipWidth` |

### WP9 Agent turn marks (N9, F4 last part)

Decision followed: only Claude's session file is read, through `agent/session_files.zig`; nothing is written or modified.

| What | Where |
| --- | --- |
| Turn parser: the files the latest turn (from the last prompt) changed with Edit, MultiEdit, Write or NotebookEdit, lines added and removed (shared head and tail lines are not counted), a call with no result yet is `writing`; sub-agent lines skipped | `agent/session_files.zig:580` `claudeTurnTouches` |
| Per agent entry, refreshed from the transcript tail the poll already reads, only when the tail changed | `agent/manager.zig:44` `refreshTouches`, `:70` `fileTouch`, `folderTouched` |
| Explorer: "+n −m" in place of the git letter, a point while it writes; a folder holding a changed file gets a point | `ui/explorer.zig:373` `drawTouch`, `:612` |
| Path row: "+n −m this turn" before the source toggle | `ui/fileview.zig:1523` |
| Notice bar: "Claude changed this file in the running turn (its last turn). Your edits aren't saved.", the name in the accent | `ui/fileview.zig:1564` |
| Redraws follow a change of the touches | `ui/agentbar.zig` `onChange` calls `ui/files.zig` `agentTouched` |

### Round D leftovers

| What | Where |
| --- | --- |
| Tinted working spinner in the sidebar and the strip: twelve spokes, Claude's orange, white for the others, one step in 83 ms, still under Reduce Motion; the strip redraws at 30 frames a second while one works | `ui/draw.zig:129` `spinner`; `ui/rowanim.zig:25` `spokeAlpha`, `spinnerStep`; `ui/sidebar.zig:357`; `ui/tabstrip.zig` `spinTick` |
| Selected-focused 16 percent: the active row takes the accent at 16 percent while the sidebar has the keyboard (the ring stays) | `ui/sidebar.zig:469`; `look.zig` `alpha.selected_focused` |
| Dimmed alphas: `alpha.dimmed` 0.7 and `alpha.unread` 0.5 added | `look.zig` |
| Terminal panel list scrolls: wheel over the list, rows clipped under the header, limit from the rows and the panel height, hit tests follow the scroll | `ui/geometry.zig:415` `panelListMax`, `panelRowRect`, `panelRowAt`; `ui/panel.zig:420` `scrollWheel`, `drawRect` |

## 3. Rows left, and why

| Row | Why |
| --- | --- |
| Kiro turn marks | Kiro's `messages.jsonl` was not read for file writes: the tool names of its write calls are not known from the code in this repo, and guessing them would mark wrong files. Only Claude marks show |
| Counts from the transcript, not from git | Kore replaces them with the turn's final git diff, which also sees files a shell command changed. Here a file written by a shell command in the turn is not marked, a `Write` counts every line as added, and the transcript tail is the last 128 KB, so a very long turn shows its later files only |
| "View changes" on the path row's turn mark | Kore opens the chat's changes list; MeowTerm has no such list. The mark is a label. Hover text "Changed by …" is not drawn in the explorer |
| Pulsing point and sub-agent avatar on a turn mark | Need an animation tick and the avatar set; marked `shortcut:` in `ui/explorer.zig` `drawTouch` |
| Board tab spinner | Kore also spins in a board's mark; MeowTerm keeps the grid with the accent point |
| Quick Open detail cut at the head | Kore truncates the folder part from the head; MeowTerm cuts it at the tail |
| Drop on a tab's middle third groups two tabs (Kore dwell) | Not in the rows given; the drag only reorders |
| Dragged tab does not glide into its slot on drop | It jumps from the pointer to its slot; the others glide |
| Dimmed and unread alphas | Tokens only; Kore uses them where MeowTerm has no matching control (queued, usage, empty tab) |

## 4. Not checked

| Item | Why |
| --- | --- |
| Anything rendered or typed | no launch, no input (rule) |
| The typing hook on a live text view | `textView:shouldChangeTextInRange:replacementString:` on the delegate and the `MTEditorText` class swap compile; their effect is unseen. The pure rules are tested |
| The menu key equivalents with the find bar field focused | the items check that a text editor is in front, not which view has focus |
| Word wrap on a live editor | the container and frame arithmetic follow Kore's `setWrap`; unseen |
| The strip slide, the spinner and the panel scroll in motion | timers and redraws are unseen; the arithmetic is tested |
| Whether a real Claude transcript line has exactly the keys the parser reads | the parser follows the JSON lines the CLI writes (`type`, `message.content[]`, `tool_use`, `tool_result`, `isSidechain`, `isMeta`); tested on fixtures only |

## 5. Manual test checklist

1. Open a Swift or Zig file. Type `(`: `()` with the caret between. Type `)`: the caret steps over. Backspace between `(` and `)` removes both. Type `"` after a letter: a single quote.
2. Select a word and type `[`: it wraps as `[word]` and stays selected. In a `.txt` or `.md` file nothing pairs.
3. On a line with 6 leading spaces and a 4 space indent, Backspace goes back to column 4.
4. ⌘] and ⌘[ shift the selected lines. ⌘L selects the line, again adds the next. ⇧⌘K deletes the lines; on the last line without a final newline the line before it keeps its end.
5. ⌥↓ and ⌥↑ move the lines and the selection with them. ⇧⌥↓ and ⇧⌥↑ copy them. In a terminal tab ⌥↑ and ⌥↓ still reach the shell (history, word keys).
6. ⌥Z toggles word wrap. A `.md` file starts wrapped.
7. Right-click in a file: Cut, Copy, Paste, Select All, Transformations, in MeowTerm's menu (no Speech, no Substitutions).
8. Click the gutter bar of a changed line: the peek opens; Esc closes it.
9. ⌘P with nothing typed: "recently opened" and the files opened in this window, newest first. Type `main`: matched letters in the accent. Type `zzzz`: "No matching files". In a new window: "No recently opened files".
10. In ⌘P type `:`: the list hides, the placeholder reads "Go to line 1–N". Type `:40` and Return: the caret goes to line 40. With a terminal in front the placeholder reads "Open a file to go to a line" and Return does nothing. ⌃G opens the same with `:` in the field.
11. Vertical Tabs off, explorer open (⇧⌘E): the tabs start 8 points past the explorer's right edge; drag its right edge and the tabs follow. Close it: they move back.
12. Drag a tab in the strip: it follows the pointer, the tabs it passes slide aside, a group's chip with them. Let go: it lands where the slide showed.
13. Fold a group that has a working agent: the chip shows a point (white), a waiting one a sand point.
14. Ask Claude in a tab to edit a file. The file's row in the explorer shows `+n −m` (and a point while it writes), its folders a point. Open the file: the path row reads `+n −m this turn`. Edit the file yourself, then let Claude change it again: the notice bar reads "Claude changed this file in the running turn. Your edits aren't saved."
15. A working agent tab shows a twelve-spoke spinner, orange for Claude, white for Kiro, in the sidebar and the strip; it returns to the logo or emoji when idle.
16. Press ⌥⌘E (focus sidebar): the active row fills with the accent at 16 percent and keeps its ring.
17. Open four terminals in the panel in a short window: the list scrolls with the wheel, rows clip under the header, a click on a scrolled row picks that row.

## 6. Leftovers for Rohit

Own logs in `.zig-cache/`: `buildE1.log buildE2.log buildE3.log testE1.log testE2.log testE3.log testE4.log`, removed with single-file `rm`. Older logs of earlier rounds remain: `build1.log buildB1.log buildB2.log buildB3.log buildB4.log buildC1.log test1.log test2.log testB1.log testB2.log testB3.log testC1.log`. Delete them with `rm <repo>/.zig-cache/*.log`.

Skipped or not checked: everything rendered (no launch allowed); Kiro turn marks. Risk: the editor commands are Edit menu items with key equivalents, so ⌘L, ⌘] and ⌘[ also reach the menu when a text editor is in front and a find field has focus; and `validateItem` now answers for nine more menu items (it returns true for every other).
