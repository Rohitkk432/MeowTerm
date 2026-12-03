# Fix round B: PARITY-AUDIT work packages WP7 to WP10, and the round A leftovers

2026-12-02, after midnight IST. Source: `docs/PARITY-AUDIT.md` section 4 and `docs/fix-a-report.md` section 2. Kore read only at `<kore>/Sources/KoreUI` and `KoreCore`. Paths below are relative to `<repo>/src`. Line numbers are as of this report.

Nothing was launched, screenshotted, committed or sent input. The running MeowTerm was not quit. Only `zig build` and `zig build test` ran, one at a time. No sub-agents.

## Result

| Check | Result |
| --- | --- |
| `zig build` | exit 0 (after four rounds of compile errors, all fixed) |
| `zig build test` | **297 of 297 pass** (round A ended at 269) |
| New test blocks | regex 7, search 7, findmodel 4, diff 3, fileops 5, editbuf 1, filetree 2; geometry and textfile tests edited; the old `fileindex` search test moved to `model/search.zig` |
| Not covered by a unit test | everything that draws or uses AppKit: the find bar, the search view, the states, the notice bar, the Compare panel, drag and drop, the FSEvents stream, the glyph, pinch and the image viewer (no way to run them without launching) |

## 1. Rows closed

| Audit ID | WP | What changed | Where |
| --- | --- | --- | --- |
| F6, S18 | 7 | Own find bar, no `NSTextFinder`. Top right of the editor, 360 wide, 12 from the sides. Chevron toggle, find field with `Aa` `ab` `.*` toggles inside it, `N of M` count, previous, next, close; under it the replace field with Replace and Replace All. Every match on the find fill (accent 22 percent), the current one 45 percent, at most 2000 filled. A 6 by 2 accent tick per match on the scroller. Invalid regex or no match outlines the field in danger. Return and Shift+Return step, Esc closes. Replace takes a regex template (`$1`, backslash escapes) over the found text as `NSRegularExpression` does. Replace All goes from the end in one undo group. Keys: ⌘F, ⌥⌘F (with replace), ⌘G, ⇧⌘G, ⌘E; ⇧⌘1 Replace and ⌥⌘↩ Replace All while the replace row shows. The bar's tooltips use Kore's words. | `ui/fileview.zig:1587` (`barLayout`), `:1777` (`drawBar`), `:1956` (`findOpen`), `:2099` (`replaceOne`), `:2121` (`replaceAll`), `:2151` (`drawTicks`); `model/findmodel.zig:15`; `app.zig:331` (menu), `ui/keys.zig:70` (actions), `ui/commands.zig:151` |
| F7, I2, S17 | 7 | Project search is the explorer's Search view, as in Kore (not a popover). Header "Search" with Refresh, Clear and Collapse All or Expand All (hover) and the magnifier that swaps back to the tree. Query box with the three toggles, the `…` button (lit while a filter is set) that opens "files to include" and "files to exclude", a summary line ("Searching… N results", "N results in M files", "10,000+ results in N files · capped", "No results found." with Clear filters, the regex error in danger), then the results grouped by file as they stream in (a batch every 16 ms), the first 20 files open. File row: chevron, icon in the git colour, name, folder (head cut), count. Hit row: the line from 24 characters before the first match, indentation dropped, matches on the find fill. Click opens a preview at the match, double click keeps it, Down from the field enters the list, arrows move and preview, Return opens, Left and Right fold, Esc in an empty field goes back to the tree. ⌥⌘C, ⌥⌘W, ⌥⌘R flip the toggles while Search shows. | `ui/esearch.zig:343` (`worker`), `:705` (`paint`), `:651` (`key`), `:495` (`flip`); `ui/explorer.zig:786` (`showSearch`), `:816` (`keyEquivalent`); `ui/files.zig:198`; `model/search.zig:75` (globs), `:258` (`searchData`), `:305` (`Results`); `model/regex.zig:732` |
| I2, F7 (engine) | 7 | Zig has no regex, so `model/regex.zig` is a backtracking engine for ICU's common subset: classes, `\d \w \s \b`, groups, alternation, `* + ? {n,m}` and the lazy forms, backreferences, lookahead, `(?i)`, a step limit against `(a+)+b`. Globs are Kore's own translation to a regex (`*.zig`, `src/**`, `{a,b}`, `[!x]`; no slash means any depth, a folder covers what is under it). A comma inside braces no longer splits a glob (Kore splits it in two). | `model/regex.zig`, `model/search.zig:75` |
| F9, S20 | 8 | Binary and large files show Kore's state in place of the hex dump: 28 pt tertiary glyph, title, line, buttons (`Open with Default App`, `Reveal in Finder`; `Open Anyway`, `Reveal in Finder`; `Try Again`; `Close`), 320 wide, centred. Open Anyway opens plain, read-only, unhighlighted text, "Read-only" in the status row. A NUL after the first 8000 bytes no longer makes a file binary. | `ui/fileview.zig:1335` (`stateInfo`), `:1361` (`stateLayout`), `:619` (`openAnyway`); `model/textfile.zig:110` |
| F15 | 8 | Reload Tab (⌘R) reads a file with no edits again in place (only the changed span is replaced, caret and scroll stay, the new lines flash green for 1.2 s) and leaves a file with edits alone, as Kore does. A file that changed on disk while it has edits shows the notice bar (32 pt, point, line, buttons) with Compare, Reload, Keep Mine. A deleted file shows "This file was deleted on disk." with Save and Close. A failed Auto Save shows "Auto Save couldn't save this file. …" with Retry, tried again after the next edit. Auto Save first checks the file is there, unchanged and writable. Compare opens a panel with the unified diff (3 lines of context, hunk strips, two number columns, sign column, add and remove fills) and a floating bar with Done. | `ui/fileview.zig:1055` (`reload`), `:1074` (`reloadInPlace`), `:1122` (`flashLines`), `:1169` (`checkDisk`), `:1034` (`autoSaveFired`), `:1384` (`drawRect`), `:1495` (`mouseDown`), `:2184` (`openCompare`); `model/diff.zig:49`; `model/editbuf.zig:327` |
| F2 | 9 | Explorer menu has Compress after Reveal in Finder. Finder's rules: `X.zip` beside one item (`X 2.zip` when taken), `Archive.zip` in the common folder of several; `ditto` into a scratch folder beside the target, renamed into place, scratch removed either way; the zip is selected. A failure alerts "MeowTerm couldn't compress “X”." | `ui/explorer.zig:1265`; `model/fileops.zig:256` (`compress`), `:94` |
| F3 | 9 | Drag and drop. A row drags as a file URL (into another folder, or out to Finder). Drops land in the folder row, beside a file row, or in the root below the rows; the target and what is under it fill with the accent at 10 percent. Several items ask "Move N items into “folder”?" first. A taken name asks Cancel, Keep Both, Replace ("Apply to all" tick when there are several); Replace sends the old one to the Trash. ⌥ copies; a drop from outside the root copies. Moved folders keep their open state, open tabs follow. One undo step per drop: ⌘Z puts it back (a copy goes to the Trash, a replace brings the old file back), ⇧⌘Z does it again. | `ui/explorer.zig:1361` (`beginDrag`), `:1394` (`dragPerform`), `:1468` (`askNext`), `:1583` (`undoDrop`); `model/fileops.zig:94` (`transfer`), `:145` (`undo`); `ui/overlay.zig:777` (check box in the dialog); `model/filetree.zig` (`follow`) |
| F4 | 9 | Type to find: letters jump to the next row whose name starts with them, the typed part shows on the name in the accent and strong, a pause of one second starts over, Esc clears. File watcher: one FSEvents stream (0.2 s, file events) on the root reloads the folders that changed, asks git again unless the change is under an ignored path or in `.git` outside the index, HEAD and refs, and tells open files to check their disk. | `ui/explorer.zig:870` (`typeFind`), `:1233` (`watched`); `model/filetree.zig:281`; `ui/folderwatch.zig:54`; `build.zig` (CoreServices) |
| S19 | 9 | Collapse or Expand All toggle in the Search header, as in Kore; the tree's header keeps Collapse all. | `ui/esearch.zig:523`, `ui/explorer.zig` (`buttonSymbol`) |
| Row fills | 9 | Tree rows now fill as Kore's `TreeRow`: selection is the accent at 16 percent while the tree has the keyboard, else `surface` (`surface_hover` on a floating panel); hover is that colour at 60 percent. | `ui/explorer.zig:519` |
| S14 | 10 | Pinch zoom. The text editor magnifies from 1 to 3 (native scroll view magnification). Images open in a scroll view like Kore's `ImageScrollView`: 5 percent to 1600, fit at first and kept fitting while the pane resizes (never above actual size), centred when smaller, drag to pan, double click toggles fit and 100 percent, pinch, and ⌘= ⌘- ⌘0 zoom the picture (a quarter each step) while an image is in front. | `ui/fileview.zig:355` (`loadImage`), `:449` (`imageFit`), `:475` (`imageKey`), `:570`; `ui/commands.zig` (zoom keys) |
| Round A: ExplorerGlyph | A | Kore's glyph drawn by hand on a 16 point box: back sheet stroked with the front sheet's rounded area clipped out, front sheet, fold with its rounded corner, all 1.3 wide with round caps and joins, in the text colour while open or hovered. | `ui/draw.zig:337`; `ui/titlerow.zig` (explorer button) |
| Round A: button order | A | Title row left to right as Kore's `TabBar`: Explorer, strip, `+`, space, Settings, folder name, Stay Awake, History. The `+` follows the strip (or the explorer button with vertical tabs). The strip's room now ends before the `+`, a 12 pt spacer and the cog. The folder name sits between the cog and the cup and gives way first. | `ui/geometry.zig:175` (`titleButtonX`), `:190` (`stripRoomEnd`), `ui/titlerow.zig:92` (`sync`), `ui/tabstrip.zig:101` |

## 2. Rows left, and why

| Item | Why |
| --- | --- |
| Chained single-child folders (F4: "a / b / c" on one row, each name selectable and a drop target) | Changes the row model (a row has several paths), the selection and the drop target logic. Each folder is a row here. |
| Search skips `.gitignore` | Kore lists files with `rg` or git. MeowTerm walks the folder and skips `.git`, `node_modules`, `.zig-cache`, build and cache folders (`model/fileindex.zig`). A repo with other ignored folders shows hits from them. |
| Regex features | No lookbehind, named groups, possessive quantifiers or `\p{…}`; case folding is ASCII only (ICU folds Unicode). `^` and `$` match at the ends of the text in the editor and of the line in Search, as Kore's two expressions do. |
| Latin-1 and UTF-16 files | Kore reads UTF-16 with a mark and falls back to ISO Latin-1. Here such a file is the binary state. |
| Compare panel look | Kore's Compare is the whole changes modal (file list, sticky header with Open in editor, floating bar). One file here: header (path, counts, close), rows, bar with Done. Not pixel checked. |
| Notice bar variant naming an agent ("Claude changed this file in the running turn") | Needs the agent-turn data (`turnTouches`); the plain line shows. |
| Move across volumes by drop | `rename` fails with EXDEV; the drop says "Couldn't move the item." Copy works. |
| Drag auto scroll, drag of several rows | Kore has neither. |
| Search result "Searching… N results" while the file walk runs | The count starts when the first file with hits arrives (the walk of a big folder is silent). |
| Pinch with the gutter | The editor's gutter is an `NSRulerView`; its numbers do not grow with the magnified text, only follow its lines. Unchecked by eye. |
| Page zoom restored per tab (Kore `PinchZoom` pages) | A file view keeps its magnification while its tab lives; nothing else is saved across a close. |
| Image toolbar (pen, colours, undo) | Not in WP10; only zoom, fit and keys. |

## 3. Notes where this report differs from the audit or from Kore

1. **Search is a sidebar view, not the popover.** The audit rows F7, I2 and S17 name `ui/files.zig`; the popover (`picker.zig`) stays for Go to File only. `files.showSearch` now opens the explorer's Search.
2. **Find menu.** The system find bar (`performTextFinderAction:`) is gone; Edit > Find has Find…, Replace…, Find Next, Find Previous, Use Selection for Find, all through actions (`find_open`, `find_replace`, `find_next`, `find_prev`, `find_selection`) appended to the key table.
3. **⌘R on a dirty file** does nothing now (Kore skips dirty files in `Workspace.reload`); the audit text "drops edits" was MeowTerm's old behaviour.
4. **Brace globs.** `*.{png,jpg}` is one glob here; Kore splits at the comma.
5. **Explorer selection colours** changed for the tree too (they were `surface_hover` and `surface` at 50 percent), because Search rows needed Kore's and the two lists share one look.

## 4. Tests

| Test | File | Covers |
| --- | --- | --- |
| literals, quantifiers, alternation, groups, backreferences, lookahead, case, bad patterns, groups and expand, multi-byte | `model/regex.zig` | the engine, including the runaway pattern |
| plain, whole word, regex, long line cut, room limit, globs, results grouping and rows, binary and counts | `model/search.zig` | hits, include and exclude, Kore's glob reading, the grouped rows the view draws |
| plain search and count label, whole word and regex and invalid, step wraps, replacement text | `model/findmodel.zig` | the find bar's decisions |
| one change with context, hunks apart or shared, equal and added and removed | `model/diff.zig` | Compare |
| `canDrop`, move with Keep Both then undo and redo, Replace and undo, Cancel, `unusedName` and `zipPath`, `shellQuote` | `model/fileops.zig` | drag and drop, undo, Compress naming |
| `changedSpan` | `model/editbuf.zig` | the in-place reload |
| type to find, `follow` | `model/filetree.zig` | explorer |
| title row buttons in Kore's order (rewritten) | `ui/geometry.zig` | order, strip room, name room, full screen, zoom |
| decode: a NUL past 8000 bytes | `model/textfile.zig` | binary rule |

## 5. Leftovers for Rohit

| Item | Action |
| --- | --- |
| `<repo>/.zig-cache/buildB1.log` to `buildB4.log`, `testB1.log` to `testB3.log` | optional delete |
| `<repo>/.zig-cache/fm` (from round A) | `rm -rf <repo>/.zig-cache/fm` (`rm -r` is blocked for the agent) |
| Running MeowTerm | not quit; it still runs the old binary. Quit and reopen to see this round (`zig-out/MeowTerm.app` is new). |
| Unused code kept | `textfile.hexLine` (no caller now, its test stays). |

## Manual test checklist for Rohit

1. Open a text file. ⌘F: the bar shows top right (not the macOS find bar). Type: matches fill, the count reads `1 of N`, ticks show at the right edge. Return and ⇧Return step; Esc closes and the fills go.
2. Toggle `Aa`, `ab`, `.*` in the bar. Type `(` with `.*` on: the field outlines red. Type a word with no match: red and "No results".
3. ⌥⌘F: the replace row opens. Replace with ⇧⌘1 and with the arrow button; Replace All with ⌥⌘↩ and the button. ⌘Z undoes all of Replace All in one step. With `.*` on, find `(\w+)@(\w+)` and replace with `$2:$1`.
4. ⇧⌘F: the explorer shows Search. Type a word: results stream in grouped by file, first 20 files open. Click a hit: preview tab at the match. Double click: kept, keyboard in the file. Down arrow from the field, Return, Left and Right.
5. `…` shows include and exclude. Try `*.zig`, `src/**`, and `*.{md,txt}` in exclude. ⌥⌘C, ⌥⌘W, ⌥⌘R flip the toggles. Header buttons: Refresh, Clear, Collapse All and Expand All. The magnifier goes back to the tree; Esc in an empty query does too.
6. Open a file over 5 MB: state with "Open Anyway" (read only, no colours). Open a binary: "This file is binary." with Open with Default App and Reveal in Finder. Open a file you cannot read: lock state, Try Again.
7. Edit a file, then change it in another editor: notice bar with Compare, Reload, Keep Mine. Compare shows the diff panel; Esc or Done closes. Reload brings the disk text and flashes the new lines. ⌘R on a file with edits does nothing; on a clean file it reloads in place with the caret kept.
8. Delete an open file: "This file was deleted on disk." with Save (writes it back) and Close. Make a file read only, edit it with Auto Save on: "Auto Save couldn't save this file. This file is read-only…" with Retry.
9. Explorer: right click, Compress on a file, a folder: `X.zip` appears beside it and is selected; again: `X 2.zip`.
10. Drag a file onto another folder: it fills in the accent; the move happens; ⌘Z puts it back. Drag two Finder items in: a confirm asks, then they copy. Drop a name that exists: Keep Both, Replace, Cancel; with several clashes, "Apply to all". Hold ⌥ to copy.
11. Click a row and type letters: the selection jumps and the typed part shows in the accent; wait a second, type again, it restarts. Create a file in Terminal inside the folder: the row appears without refresh.
12. Pinch in a text file: it grows from 1 to 3 times. Open an image: it fits; pinch, drag to pan, double click toggles fit and 100 percent, ⌘= ⌘- ⌘0 zoom the picture, not the window.
13. Title row: Explorer glyph is the two documents (back sheet cut round the front one). Buttons run Explorer, tabs, `+`, Settings, folder name, cup, clock. Resize the window narrow: the folder name goes first, then the tabs scroll. Try vertical tabs on and off.

Not checked: every drawing and key above, the FSEvents callback, the drag session, pinch with the gutter, whether the Compare panel reads like Kore's, field focus outlines after a window switch.
