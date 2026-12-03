# Fix round G: PARITY-AUDIT-3 WP1, WP2, WP5

Nothing was launched, no screenshot or fake input, no commit. Checks run: `zig build` (clean), `zig build test`.

| Check | Result |
| --- | --- |
| `zig build` | success, no output |
| `zig build test` | 373 of 373 tests pass (round F: 369) |
| New unit tests | keys 1 (New Group has no key), fold 3 (guide levels, folds across edits, reveal), syntax 1 changed (link is one `link` token) |

## Rows closed

| Row | What changed | Where |
| --- | --- | --- |
| P1 | New Group has no key; ⇧⌘G is Find Previous. Default binding removed, menu item has no key equivalent | `src/ui/keys.zig` (default table, `new_group` line removed), `src/app.zig:368-369` |
| P12 | App menu: About MeowTerm (opens Settings > About), Hide Others (⌥⌘H), Show All. Edit: Emoji & Symbols (⌃⌘Space). View: Enter Full Screen (⌃⌘F). Window: Zoom, Bring All to Front (window list already follows `setWindowsMenu:`) | `src/app.zig:327-332, 384, 413, 457-459`; `showAbout` handler `mtAbout:` |
| P13 | Menu and label text as Kore: "Close Tab", "Reload Tab", "Move Tab Right" (⌃⇧PgDn) and "Move Tab Left" (⌃⇧PgUp) | `src/app.zig:348, 355-356, 428`; `src/ui/keys.zig` label table |
| P2 | Indent guides: 1 pt lines at each indent stop, in the border colour, a blank line keeps the line above's count, none under a fold | `src/ui/fileview.zig` `drawGuides`, `src/model/fold.zig` `guideLevels` |
| P3 | " ⋯ " chip (22 x 14, surface fill, chip radius, secondary glyph) after a folded line; a click opens that fold. Folds survive edits (move with edits before them, stay after, open when touched). A search hit, go to line or a caret landing in hidden text opens only the fold it lands in | `src/ui/fileview.zig` `placeChips`, `drawDeco`, `decoHit`, `decoDown`, `storageEdited`, `flushOpened`, `revealSelection`; `src/model/fold.zig` `edited`, `hiding`; `src/look.zig` `fold_chip_*` |
| P4 | Change peek is a bordered box under the change's last line: close ×, hunk strip, removed lines (old numbers, red) and added lines (new numbers, green), scrolls past 320 pt and sideways, "Diff too large to preview" past 2000 lines, Esc or × closes, a second click on the same bar closes, an edit closes. Tooltip "Close (Esc)" | `src/ui/fileview.zig` `togglePeek`, `buildPeekRows`, `drawPeek`, `peekDown`, `peekScroll`, `peekTip` |
| P5 | `linechanges.read` runs on a worker thread; the result is applied on the main queue and dropped when a newer read started or the view is gone | `src/ui/fileview.zig` `loadChanges`, `diffWorker`, `diffDone`, `live_views` |
| P11 (link colour) | A Markdown link, text and URL, is one `link` token in the accent colour | `src/model/syntax.zig` (`Kind.link`, `scanMarkdown`), `src/ui/fileview.zig` `kindColor` |
| P10 | Search view tooltips: "Match Case (⌥⌘C)", "Match Whole Word (⌥⌘W)", "Use Regular Expression (⌥⌘R)", "Include and exclude", a file row's relative path, a hit row's "Line n" | `src/ui/esearch.zig` `tipAt`, `src/ui/explorer.zig` `tooltipFor` |
| P14 | Explorer hover on a turn mark: "Changed by Claude · <tab name>", several agents comma separated | `src/agent/manager.zig` `touchHelp`, `src/ui/explorer.zig` `touchLeft`, `tooltipFor` |
| P15 | Settings > Tabs: "Right-click a tab ▸ Add Tab to Group, or hold a dragged tab on another tab's middle." and "Right-click its header (or its chip in the top row): name, colour and icon." Settings > Text: the relaunch row is "Redraw everything" with Kore's note and a "Relaunch MeowTerm" button | `src/ui/settings.zig:365-366`, `src/model/settings.zig:121` |

## Rows left, and why

| Row | Why |
| --- | --- |
| P11 multi-line markup tag | Not in this round's list (WP2 names only the Markdown link colour). Still a `shortcut:` in `model/syntax.zig` |
| P15 "Redraw everything" card | The row stays in its own "Restart" card; Kore places it as the last row of the Fonts card. Wording and action match |
| Fold regions at idle | Regions are still worked out on every edit (Kore waits 300 ms). Folds themselves now follow edits |
| Git marks after typing | Bars refresh at load and save only, as before. Kore also shifts them while typing |
| Edit ▸ Delete | In AUDIT-3 P12 text but not in WP1's list |

## Notes for review

| Item | Detail |
| --- | --- |
| Guides and chips are one transparent view over the visible rect of the text view | `hitTest:` answers only inside a chip, so clicks reach the text elsewhere. Kore uses shape layers under the text; here the lines draw over it at 9 percent |
| Peek close tooltip | Answered by the file view's tooltip provider, so no tooltip registration leaks per peek |
| `new_group` key | A user config line `keybind = cmd+shift+g=new_group` still works, and then wins over Find Previous |
| Untested by running | Everything drawn (guides, chip, peek box), menu items, tooltips. Only models have unit tests |

## Manual test checklist

1. Menu bar: MeowTerm menu shows About MeowTerm, Hide MeowTerm, Hide Others, Show All, Quit. About opens Settings on the About page.
2. File menu: "Close Tab", "Move Tab Left", "Move Tab Right", "New Group" with no key. Agent menu: "Reload Tab".
3. Open a file, press ⇧⌘G: Find Previous runs (no new group appears). Find Next is ⌘G.
4. Edit ▸ Emoji & Symbols opens the character palette. View ▸ Enter Full Screen (⌃⌘F) toggles full screen. Window menu has Minimize, Zoom, Bring All to Front.
5. Open an indented source file: faint vertical lines at each indent stop; a blank line inside a block keeps them; folded lines have none.
6. Fold a region with the gutter chevron: " ⋯ " appears after the header line. Click it: the region opens.
7. Fold two regions, type on a line above both: both stay folded. Type inside one: only that one opens.
8. Fold a region, then Search in Files and click a hit inside it, and use Go to Line (⌃G) on a hidden line: only that fold opens, the other stays.
9. In a tracked file with changes, click a change bar in the gutter: a bordered box opens under the changed lines with the close ×, a hunk strip, red old lines and green new lines. Click the same bar again, press Esc, click ×, or type: it closes. Hover × : "Close (Esc)". A long change scrolls inside the box.
10. Open a large tracked file in a big repo: the editor appears at once; change bars arrive a moment later.
11. Open a `.md` file: `[text](url)` is drawn whole in the accent colour.
12. Search view: hover Aa, ab, .*, the ellipsis button, a file row (relative path) and a hit row ("Line n").
13. Run an agent turn that edits a file, hover the +/− counts in the explorer: "Changed by Claude · <tab>".
14. Settings > Tabs and > Text: wording as listed above.

## Leftovers for Rohit

Old logs from earlier rounds remain in `<repo>/.zig-cache/`: `build1.log`, `buildB1.log` to `buildB4.log`, `buildC1.log`, `test1.log`, `test2.log`, `testB1.log` to `testB3.log`, `testC1.log`. This round's log and scratch directory were removed.

Not checked: any rendered result (no launch, by rule), a `meow` config file with a `new_group` binding, full-screen behaviour of folder and Welcome windows.
