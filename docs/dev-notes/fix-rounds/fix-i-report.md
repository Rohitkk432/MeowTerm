# Fix round I: PARITY-AUDIT-4 WP1, WP2, WP3

Result: `zig build` exit 0. `zig build test`: **389 of 389 passed** (the last report said 297 after round B; this round added 4 tests, the rest came from rounds C to H). Nothing committed. No screenshots, no fake input, no on-screen scripts. One launch of `zig-out/MeowTerm.app` at Rohit's request (pid 24482, before the group popover and WP3 code); the final relaunch did not happen, see "Left".

## Rows closed

| ID | What | Where |
| --- | --- | --- |
| Q3 | CSV up to 50 MB, JSON and notebook up to 20 MB open in their renderer; other kinds keep 5 MB. Bytes go to the renderer only; the source toggle stays on the too-large state (`hasToggle`) so Open Anyway and the way back both work. A renderer that cannot show a big file leaves the too-large state. `Kind.byteLimit`, `textfile.readLimit`; the unused `common.fits` and `render_limit` are removed | `model/renderkind.zig:30`, `model/textfile.zig` (`readLimit`), `ui/fileview.zig:465-480`, `:535` |
| Q4 | JSON index built from the bytes like `JSONIndex.swift`: a tokenizer, iterative (a 20,000-deep file does not overflow), nodes in document order with start and length. Strings keep their escapes, numbers read as written (`1.0`, `1e3`), every member of an object stays (repeated key). Copy Value decodes a string and copies anything else as written (`Tree.copyText`). Array items have no label (Kore `hasKey`); the filter no longer matches an empty container's `{0 keys}` text | `model/jsonindex.zig:1-330`, `ui/render/jsontree.zig` (`copyValue`) |
| Q1 | Preview / Source as two words in one bordered box (22 pt high, 8 pt padding, hairline between, selected word on the hover fill), tooltips "Show Preview (⇧⌘V)" and "Show Source (⇧⌘V)" on the word not selected, hover lights a word, click sets the view it names. Default key ⇧⌘V (`toggle_source`, config name `toggle_source`) | `ui/fileview.zig:542-575` (geometry, tooltip, `setRaw`), path row draw, `mouseDown`, `mouseMoved`, `viewTip`; `ui/keys.zig` (`toggle_source`); `ui/commands.zig`, `ui/files.zig` (`toggleSource`); `look.zig` (`segment`) |
| Q2 | Group popover rewritten with its own drawing: name well with placeholder "Name this group", name applied as typed, colour dots with the colour's name as tooltip, icon row (Emoji field, 😀 with tooltip, Image…, None), link well with Fetch, "Close group" with "N tabs", hover rows, Return and Esc close, accent ring on the focused well. Text fields are system views without bezel or background; no `NSButton` left | `ui/grouppop.zig` (whole file; `layout` :63, `fieldChanged` :319, `show` :356) |
| L1 | Copy over a selection that holds a picture or diagram writes `![alt](src)` or a mermaid fence in its place, as Kore does; other selections copy as before | `ui/render/markdown.zig:252-300` (`mark`, `copyAction`, `MTMdTextView`) |
| L2 | Picture alt text as a tooltip in MeowTerm's own tip, only over the picture | `ui/render/markdown.zig:303` (`pictureTip`) |
| L3 | The compact bar's one swatch opens MeowTerm's menu of the five colours (Red, Yellow, Green, Blue, White, current one checked) | `ui/render/image.zig:172` (`penColorMenu`, `penPicked`) |
| L4 | Only the last four diagram web views are kept; the one longest unused (and not near) is released and made again when it scrolls back | `ui/render/markdown.zig:397` (`dropOldViews`, `keep_views`) |

## Tests added

| Test | File |
| --- | --- |
| values as written: `1.0`, `1e3`, `"\u00e9"` (shown escaped, copied decoded), repeated key, `-0.50`, a container copied as written | `model/jsonindex.zig` |
| bad documents refused (`[1,]`, `{"a" 1}`, `tru`, `{} x`, unclosed string); 20,000-deep nesting | `model/jsonindex.zig` |
| byte limits: CSV 50 MB, JSON and notebook 20 MB, rest 5 MB | `model/renderkind.zig` |
| ⇧⌘V is `toggle_source`, config name parses | `ui/keys.zig` |
| existing tests updated: array items have an empty label | `model/jsonindex.zig` |

## Left

| Item | Why |
| --- | --- |
| Final relaunch of `zig-out/MeowTerm.app` | `osascript -e 'quit app "MeowTerm"'` was refused (privilege violation -10004) and the app is still running the earlier build. Quit it yourself, then `open <repo>/zig-out/MeowTerm.app` (the bundle is current) |
| UI tests for the Preview / Source box, group popover, markdown copy and tooltip, pen menu, diagram eviction | Those files call AppKit and are not in `tests.zig`; covered by the checklist below |
| Group popover: inline note on a failed fetch, "Fetching" state | Kore shows a note under the link row; MeowTerm keeps its existing alert from `groupimage.zig`. Not in the WP |
| Group popover: Kore's collapsible "Icon" section | Kore folds the icon row behind an "Icon" header; MeowTerm shows it always (as before). Not in the WP |
| Notebooks: copy swaps for pictures | Notebook pictures use `appendImage` directly and carry no Markdown mark |

Leftovers for Rohit: none (no logs or temp files made; caches stayed in `.zig-cache`).

## Manual test checklist

1. Open a CSV of 8 to 50 MB: the grid shows, status row has the facts. Click Source: "is N MB" state with Open Anyway; the Preview word is still there and goes back.
2. Open a JSON of 6 to 20 MB and a notebook of 6 to 20 MB: both render. A 25 MB JSON shows the too-large state.
3. In a JSON file with `{"a":1.0,"b":1e3,"c":"\u00e9","a":2}`: the tree shows `1.0`, `1e3`, `"\u00e9"` and two `a` rows. Right-click the `c` row, Copy Value: pasting gives `é`. Copy Value on `1.0` gives `1.0`.
4. Open a Markdown file: the path row shows "Preview | Source" in one box; the unselected word shows its tooltip with ⇧⌘V; ⇧⌘V flips the view; clicking the lit word does nothing; the terminal's ⇧⌘V is not affected when a terminal is in front (the key is consumed there too: check it does not matter).
5. Group header, open the popover: placeholder "Name this group" on an empty name; typing renames at once; hover a dot for its colour name; 😀 opens the system palette into the Emoji field; None clears the icon; "Close group" shows "N tabs"; Return and Esc close.
6. Markdown with text, a local picture, a mermaid fence, text: select across all and ⌘C: pasting gives text, `![alt](src)`, the fence, text. Select text only and ⌘C: formatting kept as before.
7. Hover a picture with alt text for the tooltip; hover next to it: none.
8. Image in a narrow pane, pen on: the one swatch opens the colour menu; picking changes the stroke colour.
9. Markdown with more than four mermaid fences: scroll through all, back to the first: it draws again.
