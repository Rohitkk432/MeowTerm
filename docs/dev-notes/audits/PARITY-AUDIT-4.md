# MeowTerm vs Kore parity audit, round 4

Read-only. 2026-12-02. Nothing was built, run, launched, screenshotted, committed or sent input. No git, no sub-agents, no temp files. Only this file was written.

Paths: MeowTerm paths are relative to `<repo>/src`, line numbers as read today. Kore paths are relative to `<kore>/Sources/KoreUI`. Earlier rounds: `docs/PARITY-AUDIT-3.md`; fix reports `docs/fix-g-report.md` and `docs/fix-h-report.md`. Chat view is out of scope.

## 0. Method and limits

| Term | Meaning |
| --- | --- |
| match | The code exists and does what the Kore row does. I found the function at the file:line and read it, or grepped for the string. |
| partial | The code exists, a named part is absent. |
| differs | The code exists and gives a different result from Kore. |
| missing | grep and reading found no code. |
| by design | A decision on record, or Kore's side is chat-only so MeowTerm has no consumer. Not counted as a gap. |
| new | Not in AUDIT-3 or the fix reports. Ids `Q1` to `Q4`. |

| Step | What | Where |
| --- | --- | --- |
| 1 | Re-checked every AUDIT-3 row that was not match: 7 spec rows, N9, P1 to P17. I located each claim in the code, not in the fix reports. | section 2 |
| 2 | Regression sample in files rounds G and H edited: `app.zig` menus, `ui/keys.zig` defaults, `ui/fileview.zig` (guides, chips, fold edits, peek, async git, regions), `ui/render/{delimited,jsontree,markdown,notebook,kept,image,web}.zig`, `model/{fold,syntax,linechanges,csv,jsonindex,mdrender,notebook}.zig`, `ui/explorer.zig`, `ui/esearch.zig`, `ui/settings.zig`, `ui/window.zig`, `ui/sidebar.zig`, `ui/boardui.zig` | section 3 |
| 3 | Classified every "Rows left" item of fix G and fix H | section 4 |
| 4 | Fresh sweep of Kore. Every `.help("...")` string, every `Text`, `Button`, `Label`, `Toggle`, `Picker`, `Section`, `TextField`, `Menu` literal and every SF Symbol name in the non-chat files was grepped in MeowTerm's `src`. Every `keyboardShortcut`, `onKeyPress`, `onExitCommand` outside chat was read. Files read by hand: `TabGroupViews.swift`, `Files/Renderers/RendererKit.swift`, `RendererHost.swift`, `JSONIndex.swift`, `Shared/Theme/Renderers.swift`, `Files/FileEditorView.swift` (path row), `WorkspaceCommands.swift`, `Workspace.swift` (reload), `Settings/SettingsView.swift` (cards) | section 5 |

| Limit | Effect |
| --- | --- |
| No launch, no screenshot | Every verdict is a code read. A match is a code match; nothing was seen on screen. |
| No `zig build`, no `zig build test` | The pass counts in the fix reports (373, 386) were not re-run. |
| Systemic gap in the string sweep | `sed` on this Mac failed on strings with non-ASCII characters, so 24 tooltips were checked by hand instead (all found or by design, see section 5). |

## 1. Summary

| Source | In scope | match | partial | differs | missing | by design |
| --- | --- | --- | --- | --- | --- | --- |
| Spec rows (234), AUDIT-3 said 226 match | 234 | **228** | 5 | 0 | 0 | 1 (L3) |
| Sweep rows N1 to N34 | 31 | **31** | 0 | 0 | 0 | 3 (N15, N25, N34) |
| AUDIT-3 new rows P1 to P17 | 17 | **15** | 0 | 0 | 0 | 2 (P16, P17) |
| Round 4 new rows Q1 to Q4 | 4 | 0 | 1 | 3 | 0 | 0 |

**228 of 234 spec rows match (97.4 percent)**, up from 226 (96.6 percent). 31 of 31 sweep rows match. 15 of 15 in-scope P rows match. The four new rows came from reading Kore's renderer chrome, size limits and group popover, which no document listed. Six minor leftovers from fix H (section 4) are not counted as rows.

| Count | AUDIT-3 | Round 4 |
| --- | --- | --- |
| Gap rows (partial, differs, missing) | 25 | 5 spec + 4 new = **9** (of these, 2 are hand checks only) |
| Largest package | M | M (WP1) |
| L packages | 0 | 0 |

**Is there a gap a user would notice?** Yes, four, none blocking:

| # | What a user sees | Row |
| --- | --- | --- |
| 1 | A CSV between 5 and 50 MB, or a JSON or notebook between 5 and 20 MB, shows the "is N MB" too-large state. Kore draws them. | Q3 |
| 2 | The JSON tree shows decoded strings and re-printed numbers (`1.0` as `1`, `1e3` as `1000`), and a repeated key shows once. Kore shows each value as written. | Q4 |
| 3 | The Preview and Source switch is one icon with no tooltip and no ⇧⌘V. Kore has two words in a bordered box and the key. | Q1 |
| 4 | The group popover uses system buttons and text fields, has no name placeholder, no tab count on "Close group", no tooltips on the colour dots and no "None" button for the icon. | Q2 |

## 2. AUDIT-3 rows that were not match, re-checked in code

### 2.1 Spec rows

| ID | AUDIT-3 | Now | Evidence now | Left |
| --- | --- | --- | --- | --- |
| F10 Fold, occurrence, bars, peek, crumbs | partial | **match** | fold chip `ui/fileview.zig:3225` `placeChips`, `:3257` `drawDeco`, `:3316` `decoHit`; folds follow edits `:947` `storageEdited` calling `model/fold.zig:89` `edited`, `:955` `flushOpened`; reveal opens one fold `:937` `revealSelection` (no `unfoldAll` anywhere: grep finds none); peek `:3400` `togglePeek`, `:3443` `buildPeekRows`, `:3497` `drawPeek`, `:3555` `peekDown`, `:3578` `peekScroll`; git off the main thread `:3037` `loadChanges`, `:3062` `diffWorker`, `:3067` `diffDone` (drops a stale or dead result by `diff_gen` and `isLive`); bars move while typing `:909` calling `model/linechanges.zig:45` `shift`; regions 300 ms after the last edit `:3005` `scheduleRegions` | none |
| F11 Syntax | partial | **match** | link is one accent token (`model/syntax.zig` `scanMarkdown`, `ui/fileview.zig` `kindColor`); multi-line tag state `model/syntax.zig:20` `.tag`, `:431` `scanMarkup` (`in_tag = start == .tag`) | none |
| F13 Renderers | partial | **partial** | CSV, JSON, Markdown, notebook, Mermaid now drawn (section 2.3). Left: Q3 (size limits), Q4 (JSON values as written), six small leftovers in section 4 | Q3, Q4 |
| R5, R6 Aggregates | partial | **partial** | follow F13 | Q3, Q4 |
| N4 Notification banner | partial | **partial** | `notify.zig:134` exists; delivery unseen | hand check |
| X1 IME | partial | **partial** | `ghostty/surface_view.zig`; unseen | hand check |
| L3 Default icon per command | by design | by design | not a Kore feature | - |

### 2.2 Sweep row N9

| ID | Now | Evidence |
| --- | --- | --- |
| N9 Agent turn marks, "Changed by" hover | **match** | `agent/manager.zig:88` `touchHelp`; `ui/explorer.zig:820` `touchLeft`, `:847-848` builds "Changed by {s}" in `tooltipFor`. "View changes" has no list to open: by design (no chat) |

### 2.3 AUDIT-3 rows P1 to P17

| ID | Kore item | Now | Evidence now |
| --- | --- | --- | --- |
| P1 | ⇧⌘G is Find Previous, New Group has no key | match | `app.zig:369` `item(file, "New Group", .new_group, "", 0)`; `app.zig:~379` Find Previous `"G"`, cmd+shift; `ui/keys.zig` defaults table has no `new_group` entry (only the action list `:23`, `:371`, parse `:526`); a user config line still binds it |
| P2 | Indent guides | match | `ui/fileview.zig:3274` `drawGuides` (1 pt, `look.alpha.border`, skips lines inside a fold `:3293`), `model/fold.zig:79` `guideLevels` (a blank line carries the level above) |
| P3 | ` ⋯ ` chip, folds survive edits, reveal opens one fold | match | see F10 |
| P4 | Change peek as a bordered old and new box | match | see F10. Look unseen |
| P5 | Git off the main thread | match | see F10 |
| P6 | Markdown pictures, Mermaid, HTML block, nested quotes, file links | match | `ui/render/markdown.zig:219` `appendPicture`, `:176` `imageFrame`, `:244` `appendDiagram`, `:279` `reposition`, `:311` `linkClicked`; `model/mdrender.zig:62` `standaloneImage`, `:80` `attribute`, `:295` nested quotes; `ui/render/web.zig:96` `buildMermaidBlock`, `:198` `draw_js`. Small leftovers in section 4 |
| P7 | Notebook image outputs | match | `model/notebook.zig:54` `output`; `ui/render/notebook.zig:68` `appendOutput` |
| P8 | CSV grid by hand | match | `ui/render/delimited.zig:211` `drawGrid`, `:269` `drawNote`, `:336` `factsWith`, `:442` `headerDown`, `:538` `copyAction`; `model/csv.zig:32` `max_rows` 100,000, `:289` `Selection`, `:339` `tsv`, `:367` edge hit |
| P9 | JSON tree by hand, JSON Lines | match (drawing) | `ui/render/jsontree.zig:187` `drawTree`, `:124` `measureGutter`, `:273` `factsFor`; `model/jsonindex.zig:61` `parseLines`, `:170` `buildRows`, `:197` `defaultExpanded`. What the rows say is Q4 |
| P10 | Search view tooltips | match | `ui/esearch.zig:636` `tipAt` (three toggles with keys, "Include and exclude", file path, "Line n") |
| P11 | Markdown link in accent, tag over lines | match | see F11 |
| P12 | System menu items | match | `app.zig:327-332` About, Hide Others (⌥⌘H), Show All; Edit ▸ Delete, Emoji & Symbols (`:382-386`); View ▸ Enter Full Screen (⌃⌘F); Window ▸ Minimize, Zoom, Bring All to Front, `setWindowsMenu:` at the end of `buildMenu` |
| P13 | Menu labels | match | `app.zig:348,355-356,428`: "Close Tab", "Move Tab Left", "Move Tab Right", "Reload Tab" |
| P14 | "Changed by" hover | match | see N9 |
| P15 | Settings wording, "Redraw everything" | match | `ui/settings.zig:365-366` equal to `SettingsView.swift:282-283`; "Redraw everything" is the last row of the Code font card (`ui/settings.zig:389-396`, text `model/settings.zig:121`, Kore `SettingsView.swift:477`) |
| P16 | Dimmed and unread alphas | by design | Kore reads them in chat, usage and agent-map views and the empty-tab brand mark; MeowTerm has none of those views (fix H) |
| P17 | Sub-agent avatar on explorer turn marks | by design | the avatar index comes from Kore's chat agent map (`Files/ExplorerView.swift:491` `touch.agentIndex`); MeowTerm has no avatar set. `ui/explorer.zig:374` keeps the `shortcut:` comment |

## 3. Regression sample

| Area | File | Checked | Finding |
| --- | --- | --- | --- |
| Menus | `app.zig:316-446` | every item against `KoreApp.swift` | all present, labels match. No new defect |
| Keys | `ui/keys.zig:131-232` | duplicates against menu keys after the G and H edits | no collision found. New Group key removed, Hide Others ⌥⌘H, Enter Full Screen ⌃⌘F and Emoji ⌃⌘Space do not clash with a default |
| Fold model | `model/fold.zig:89-108` | `edited` | an edit before a fold moves it, after it leaves it, touching it opens it and records the new extent in `opened`. Correct on the three cases read |
| Async git | `ui/fileview.zig:3037-3085` | thread safety | worker only reads git; result applied on the main queue; stale results freed. No defect |
| Guides, chips | `ui/fileview.zig:3225-3320` | placement and hit test | uses layout-manager rects of the visible range; `decoHit` answers only inside a chip. No defect read |
| Regions at idle | `ui/fileview.zig:3005-3030` | 300 ms debounce, 2 MB cap | present; the cap is a documented `shortcut:` |
| Grip cursor | `ui/window.zig:479-523` | cursor built once, cached in `grip_cursors`, fallback to the system cursor | no leak per move |
| Explorer, search tooltips | `ui/explorer.zig:820-850`, `ui/esearch.zig:636` | strings against Kore | match |
| Settings | `ui/settings.zig:340-415` | wording and card | match |
| Size limits | `model/textfile.zig:8,218`, `ui/fileview.zig:442-490`, `ui/render/common.zig:145-150` | against `Shared/Theme/Renderers.swift:52-58` | **defect, row Q3**: the editor limit (5 MB) gates the renderers; `common.fits` is defined and used nowhere |
| JSON values | `model/jsonindex.zig:92-110` | against `JSONIndex.swift:56-72` | **defect, row Q4** |
| Renderer chrome | `ui/fileview.zig:518-531,1726-1730,1856` | against `RendererKit.swift:94-135` | **defect, row Q1** |
| Group popover | `ui/grouppop.zig:66-215` | against `TabGroupViews.swift:112-175,374-412` | **defect, row Q2** |
| CSV, JSON, notebook, Markdown drawing | `ui/render/*.zig` | function names and call sites only | exist; behaviour unseen |

## 4. "Rows left" of fix G and fix H

### 4.1 Fix G

| Row | Status | Evidence |
| --- | --- | --- |
| P11 multi-line markup tag | match | closed in round H, `model/syntax.zig:20,431` |
| P15 "Redraw everything" in its own card | match | moved into the Code font card (`ui/settings.zig:389`) |
| Fold regions at idle | match | `ui/fileview.zig:3005` |
| Git marks after typing | match | `model/linechanges.zig:45`, `ui/fileview.zig:909` |
| Edit ▸ Delete | match | `app.zig` Edit menu `system(edit, "Delete", "delete:", "")` |

### 4.2 Fix H

| Row | Status | Reason |
| --- | --- | --- |
| P17 avatar on turn marks | by design | Kore's index is the chat agent map; no consumer in MeowTerm |
| P16 dimmed and unread alphas | by design | no consumer view (chat, usage, agent map) |
| Markdown: one selection across a picture or diagram | partial (L1) | selection runs over text only; Kore selects across rows. Not seen by most users; S to M |
| Markdown: picture alt tooltip | partial (L2) | Kore uses a system help tag; MeowTerm has no hit area for the cell. S |
| Compact image toolbar: one swatch that cycles, Kore opens a menu of five | partial (L3) | S |
| Diagram web views made on first approach and kept until the tab closes; Kore keeps the last few | partial (L4) | memory only, not visible. S |
| JSON strings shown decoded, Kore as written | **differs, Q4** | not minor: numbers and repeated keys differ too (section 5) |
| Sub-pixel items (grid sort chevron weight, digit font weight) | not measurable | by code read; hand check |
| Markdown view moved to TextKit 1 | note | `ui/render/common.zig` `textView`; picture and diagram cells need it. No defect |
| `zig build test` printed `ipc: refused a connection from uid 501` once | note | transient, as the report says; not re-run here |

L1 to L4 are the four partial leftovers; none is a feature a user would call missing.

## 5. Fresh sweep of Kore: new rows

| # | Kore item | Where in Kore | MeowTerm | Status | Size | WP |
| --- | --- | --- | --- | --- | --- | --- |
| Q1 | Path row switch: two words, "Preview" and "Source", in one bordered box; the segment that is not selected carries ⇧⌘V; tooltips "Show Preview (⇧⌘V)" and "Show Source (⇧⌘V)" | `Files/Renderers/RendererKit.swift:94-137`, `RendererHost.swift:79-87` | one 34 pt icon (eye or `</>`) at `ui/fileview.zig:1726-1729`, hit test `:1856`, `toggleSource` `:518`; no key (grep for `toggleSource` finds no caller but the click), no tooltip (`viewTip` `:3885` has no case for it) | differs | S | 2 |
| Q2 | Group popover look: name field with the placeholder "Name this group"; colour dots with a tooltip of the colour name; icon row "Emoji", 😀, "Image…", "None"; link field with an inline note; "Close group" with its tab count ("3 tabs") as detail; name applied as typed; Return and Esc close; custom field wells and rows | `TabGroupViews.swift:112-175,374-412` | `ui/grouppop.zig:143-215`: system `NSTextField` with no placeholder on the name, system rounded `NSButton`s (`:130-139`), "Close group" with no count, no tooltips on the dots, no "None" button (an empty field clears), name applied on end editing (`:67`) | partial | S | 2 |
| Q3 | Renderer size limits: CSV 50 MB, JSON and notebook 20 MB, others 5 MB | `Shared/Theme/Renderers.swift:52-58`; `DelimitedRenderer.swift:38`, `JSONRenderer.swift:50`, `NotebookRenderer.swift:148` | `model/textfile.zig:8` `edit_limit` 5 MB and `:218` make every file over it `too_large`; `ui/fileview.zig:483-486` shows the state or hex; `ui/render/common.zig:145` `fits` has no caller | partial | M | 1 |
| Q4 | JSON tree shows each value as written (strings with escapes kept, numbers as in the file) and every member, a repeated key included; Copy Value decodes | `Files/Renderers/JSONIndex.swift:14-17,56-72` | `model/jsonindex.zig:92-110` parses with `std.json.Value`: strings decoded, floats re-printed with `{d}` (`1.0` shows `1`, `1e3` shows `1000`), an object map keeps one value per key | differs | M | 1 |

Sweep results that were checked and found equal (no row):

| Kore item | Result |
| --- | --- |
| Every non-chat `.help(...)` string (about 90) | found in MeowTerm, or chat/account only ("Stopped by an account change", "Denied this turn", "View changes") |
| Every non-chat `Text`, `Button`, `Label`, `Toggle`, `Picker`, `Section`, `TextField`, `Menu` literal | found, except: "Reload Window" and "Account…" (by design, N25 and chat), "Stop turn?" and "Pick one to install" (chat), "Name this group" and "Stop and close" (Q2 and a wording difference: MeowTerm's group close asks "Close this group?" for a running process or agent, `ui/commands.zig:357`; same effect), "Output is no longer available", "Showing the latest output", "Terminal name" (Kore's read-only command entries, N15, by design), "All harnesses" (the history chip row has an agent filter, `ui/historyui.zig:290`), "Chat's own (Off)" and "Relaunch Kore" (chat setting; MeowTerm says "Relaunch MeowTerm") |
| Every SF Symbol name in non-chat files | found, except `exclamationmark.circle.fill`, `exclamationmark.triangle.fill`, `stop.fill`: used for chat tile and tab marks and the board tile composer; chat only |
| `keyboardShortcut`, `onKeyPress`, `onExitCommand` outside chat | covered, except ⇧⌘V (Q1) and ⌘S in the Settings footer (MeowTerm's Settings window has its own Save button, `ui/settings.zig:816`; the ⌘S key there is unchecked) |
| Quick Look, vector page, QuickLook extensions | `ui/render/render.zig`, `ui/render/web.zig` |
| `NewTabInstall.swift`, `NetworkWatch.swift`, `AttachedMedia`, `Attachments` | chat or provider bar; out of scope (KORE-AGENT M17) |

## 6. Gap list as work packages

Order: data first (a file that cannot open is worse than a look gap), then look. S under about 150 lines of Zig, M 150 to 600.

| WP | Title | Size | Files | Rows |
| --- | --- | --- | --- | --- |
| 1 | Renderer data fidelity. (a) Let CSV (50 MB), JSON and notebook (20 MB) skip the 5 MB editor limit: read the file for the renderer without the editor text, keep the source toggle on the "Open Anyway" path. (b) Build the JSON index from the bytes (a tokenizer that records start and length of each key and scalar, as `JSONIndex.swift`), so strings, numbers and repeated keys show as written and Copy Value decodes. Add a test for `1.0`, `1e3`, `"\u00e9"` and a repeated key. | M | `model/textfile.zig`, `ui/fileview.zig` (`load`, 442-490), `model/jsonindex.zig`, `model/csv.zig`, `ui/render/jsontree.zig`, `ui/render/delimited.zig`, `ui/render/common.zig` (`fits`) | Q3, Q4, F13, R5, R6 |
| 2 | Look and keys. (a) Preview and Source switch: two words in a bordered box (Kore `Size.Segment`, `Radius.chip`, `Stroke.hairline`), tooltips "Show Preview (⇧⌘V)" and "Show Source (⇧⌘V)", a default key ⇧⌘V that flips it. (b) Group popover: placeholder "Name this group", colour tooltips, "None" icon button, tab count on "Close group", own field and row drawing instead of system bezel buttons. | S | `ui/fileview.zig` (1726, 1856, 3885), `ui/keys.zig`, `app.zig` (optional menu), `ui/grouppop.zig`, `look.zig` | Q1, Q2 |
| 3 | Minor leftovers from fix H: selection across a picture, picture alt tooltip, image pen colour menu, keep the last few diagram web views | S to M | `ui/render/markdown.zig`, `ui/render/image.zig` | L1 to L4 |
| 4 | Hand-check list for Rohit | - | none | every row whose look is unseen: all of fix G and fix H's checklists, N4 banner, X1 IME, sub-pixel grid items, ⌘S in the Settings footer |

No package is L.

## 7. By design (not gaps)

| Item | Where recorded |
| --- | --- |
| L3 default icon per command | AUDIT-3 |
| N15, N25 (⇧⌘R renames a tab, Kore: Reload Window; ⌘. stops an agent), N34 | AUDIT-2 section 7 |
| "View changes" on a turn mark (no chat, no changes list) | fix E |
| P16 dimmed and unread alphas | fix H; Kore reads them only in chat, usage and agent-map views |
| P17 avatar on turn marks | fix H; Kore's index comes from the chat agent map |
| Read-only command entries in the terminal panel ("Output is no longer available") | N15 |
| Account…, Stop turn, harness filter wording, "Relaunch Kore" | chat or provider settings |
| Compare shows one file; a tile dropped on another tile's middle swaps | fix F |
| Kore Link, Handoff, Account, Usage, import writers, `kore-cli` | KORE-PARITY.md:153 |

## 8. Not checked

| Item | Why |
| --- | --- |
| Anything rendered | no launch, no screenshots |
| `zig build`, `zig build test` | not run (instruction) |
| Whether a repeated JSON key survives in Kore | read from its byte-index design (`JSONIndex.swift:14-17`), not from running it |
| Behaviour of guides, chips, peek box, CSV grid, JSON tree, pictures, diagrams, grip cursor, drag from the sidebar onto a board | code exists and is wired; effect unseen |
| Agent manager, history, themes, IPC, config parsing | outside this round's file list; carried from earlier rounds |
| ⌘S in Kore's Settings footer against MeowTerm's Settings window | key handling of that window not read |
| Kore `Mermaid`, `Web`, `Media`, `QuickLook` internals | located by feature name only |
