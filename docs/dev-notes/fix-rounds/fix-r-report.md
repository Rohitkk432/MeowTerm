# Fix round R: explorer removed, title-row icons, usage meters, Settings redesign

Nothing is committed. `zig build` passes. `zig build test` and the E2E suite were not run (Rohit runs them). The app was
not launched during the work and nothing was seen on screen: every visual claim below comes from reading code.

## 1. Explorer removed

Removed files are backed up under `~/Developer/tmp/meowterm-removed/<same relative path>`:

| Backed up | What it was |
|---|---|
| `src/ui/explorer.zig` | the explorer panel (tree, header, drag and drop, context menu, undo) |
| `src/ui/esearch.zig` | the explorer's Search view (Search in Files, Cmd+Shift+F) |
| `src/ui/folderwatch.zig` | the FSEvents watcher only the explorer used |
| `src/model/gitstatus.zig` | git colours of tree rows |
| `src/model/fileops.zig` | Compress, move, copy, trash done from the tree |
| `src/model/search.zig` | the project search engine behind esearch |
| `scripts/e2e/areas/explorer.sh`, `scripts/e2e/areas/search.sh` | the explorer and project-search E2E areas |

To undo: copy the files back and revert the edits listed below.

Edits that follow from it:

| File | Change |
|---|---|
| `src/ui/filemarks.zig` (new, 55 lines) | keeps the two things the file views still need: `rootFor` (Go to File's folder) and `drawTouch` with `pulse_wanted` (the "+n -m" marks and pulsing dot in a file's path row) |
| `src/ui/files.zig` | `root` uses `filemarks.rootFor`; removed `showSearch`, the explorer reveal, refresh and redraw calls; Go to File rows lose the git tint (it came from the explorer's status) |
| `src/ui/fileview.zig` | uses `filemarks`; removed the git refresh after save and the "Reveal in Explorer" item of the path-row crumb menu |
| `src/ui/window.zig`, `src/ui/panel.zig`, `src/ui/tabstrip.zig`, `src/ui/commands.zig` | removed the explorer fields, show/hide, dock reserve and layout, and the toggle and search actions |
| `src/ui/titlerow.zig`, `src/ui/geometry.zig` | removed the explorer button (`TitleButton.explorer`), its unsaved dot, and the dock width. The tab strip now starts right after the traffic lights (82 pt, 10 pt in full screen) |
| `src/ui/draw.zig` | removed `explorerGlyph` |
| `src/ui/keys.zig`, `src/app.zig` | removed the actions `toggle_explorer` (Cmd+Shift+E) and `show_search` (Cmd+Shift+F), their menu items "Show or Hide Explorer" and "Search in Files…", and their key-table tests. Cmd+Opt+E (focus sidebar) is kept. A `keybind` line naming either action in a user's config is now ignored |
| `src/model/persist.zig` | removed `explorer` and `explorer_width` from the saved window; old session files still load (unknown fields are ignored) |
| `src/testexec.zig`, `src/tests.zig` | removed the `explorer` state field, the explorer title button and the three model tests |
| `scripts/e2e/` | removed the explorer and search areas from `run.sh` and `spec.py`, check TIT-05 from `titlerow.sh`, and the EXP and SRC rows of the spec |

Kept and working without the explorer: file tabs, the editor and the viewers, opened by Go to File (Cmd+P), `meow file`, drag-in and the crumb menu.
`model/filetree.zig` stays (its sort and hidden-name helpers are used by Go to File and the crumb menu). `look.explorer` stays: the JSON tree renderer reads its row sizes.
There were no settings or `meow` commands that existed only for the explorer: `auto-save` is used by the editor and stays.

## 2. Title row: collapse and +

What drew them and why they looked wrong (from the code):

| Finding | Detail |
|---|---|
| Two rows, two looks | The + button was in the title row (30 pt, 13 pt medium symbol, `surface` hover fill). The collapse button was 40 pt lower in the sidebar's top bar (28 pt, 14 pt regular symbol, a different hover fill at 60 percent, no change of colour on hover). The two never matched and sat far apart |
| + sat next to the traffic lights | With vertical tabs there is no strip, so the + floated at x = 116 (after the explorer button) over the sidebar |

Change:

| File | Change |
|---|---|
| `src/look.zig` | `sidebar.strip_button` 28 to 30, `strip_symbol` 14 to 13, `strip_top` 4 to 1 (the bar stays 32 high): the same size as the title-row buttons |
| `src/ui/sidebar.zig` | the top bar draws `sidebar.left` at the left and `plus` at the right, both 30 pt, medium weight, `surface` fill on hover, text colour on hover. Click on + is New Tab. Right-click on + gives New Tab and New Board. Tooltip "New tab (⌘T)". A collapsed bar (52 wide) shows the collapse button only |
| `src/ui/geometry.zig` | new `Part.plus` and `plusButtonX`. The title row's own + is hidden while the sidebar is wide (`setPlusInSidebar`), so there is one + at a time. With horizontal tabs, or a collapsed or hidden sidebar, the title-row + is back |
| `src/ui/titlerow.zig`, `src/testexec.zig` | `plusInSidebar`, `plusMenu`. The E2E element name `title:new_tab` points at whichever + is showing, so TIT-04 still works |

## 3. Usage meters

Cause, in `src/agent/usage.zig`, `src/agent/manager.zig`, `src/ui/agentbar.zig`:

| # | Cause | Effect |
|---|---|---|
| 1 | The meters text was `Claude {5-hour}%  Kiro —` | Only the 5-hour number was shown, the week never, and a permanent "Kiro —" dash that can never fill (Kiro has no plan windows) |
| 2 | The script closed `claude -p`'s input after a fixed `sleep 6` | A slow start (plugins, network) was cut off before the `get_usage` answer. No answer meant "Claude —" |
| 3 | A failed read replaced the last good reading with nothing, and the next try waited the full 3 minutes | One failure blanked the meters for 3 minutes. Kore keeps the last good reading |
| 4 | The answer line was found by the exact text `"request_id":"mt2"` | A CLI that prints a space after the colon was never matched |
| 5 | The hover text was the fixed "Plan usage" | No reset time |

Fix:

| Where | Change |
|---|---|
| `usage.zig` `script` | takes the answer file as `$2`; input stays open until the `mt2` answer appears in it (20 s at most), then closes. The answer is copied to the file with `tee` |
| `usage.zig` `parse` | matches `"mt2"` and `request_id` on a line, whatever the spacing |
| `usage.zig` `resetText` | new: "resets in 2 h 10 min" |
| `manager.zig` | passes the answer path (`usage-answer.txt` in the app support folder), alarm 30 s, keeps the last good reading, sets `usage_failed`, retries a failed read after 60 s |
| `agentbar.zig` | draws two meters, each a label, a 34 pt bar and a percent: `5h` and `7d`. The bar turns amber from 70 percent and red from 90. No Kiro dash. States: "Reading usage…", "Usage unavailable", "Claude signed out", "No plan limits". Hover text lists each window with its use and reset time (Kore's wording) |

Not verified: the real `claude -p` answer was not requested (it starts the CLI, which writes under `~/.claude`). The parse follows Kore's `PlanUsage.swift` and the existing parser test.

## 4. Settings

### 4a. Page list, before and after

| Before (9 pages) | After (8 pages) |
|---|---|
| Appearance | Appearance (theme grid, unchanged) |
| Tabs | General (new: start, windows, closing, terminal panel) |
| Windows | Tabs & Sidebar (sidebar, new tabs, group help) |
| Terminal panel | Text (size, font, live preview) |
| Text | Agents (Advanced group added) |
| Notifications | Notifications |
| Shortcuts | Shortcuts |
| About | About |
| Agents | |

Windows and Terminal panel are now cards of General. The page order is Kore-like: look, behaviour, text, agents, alerts, keys, about.

### 4b. Inventory: every key traced from config to the code that reads it

Every key of the old table is read by live code. None was dead. The new page and control are shown.

| Key | Read by | Page, control | Status |
|---|---|---|---|
| `default-folder` | `runtime.defaultFolder` | General, folder | kept |
| `window-binding` | `window.zig` open path | General, segmented | kept |
| `welcome-at-launch` | `app.zig` | General, switch | kept |
| `restore-session` | `app.zig` | General, switch | kept |
| `panel-visible`, `panel-height` | `window.zig`, `panel.zig` | General, switch and slider | kept |
| `close-confirm` | `app.zig`, `surface_view.zig` | General, segmented | kept |
| `vertical-tabs`, `sidebar-visible`, `sidebar-width`, `sidebar-collapsed` | window, sidebar, titlerow | Tabs, switches and slider | kept, one bug fixed (below) |
| `sidebar-theme` | `runtime.zig` | Tabs, segmented | kept |
| `new-tab-position`, `new-tab-cwd`, `tab-title`, `tab-numbering` | `commands.zig`, `runtime.zig`, `sidebar.zig` | Tabs, segmented and switch | kept |
| `font-family`, text size (zoom) | `runtime.zig`, `zoom.zig` | Text | kept, live preview added |
| `notify-*` (6 keys) | `notify.zig` | Notifications | kept |
| `agent-launch`, `agent-enabled-claude`, `agent-enabled-kiro` | `agentbar.zig`, `manager.zig` | Agents, Launch | kept |
| `agent-claude-mode`, `-model`, `-effort`, `agent-kiro-mode`, `-model`, `-effort` | `manager.zig` launch | Agents, New chats | kept (Claude auto, opus, high) |
| `agent-bar`, `agent-bar-meters`, `agent-sidebar-detail`, `agent-stay-awake`, `agent-restore` | `manager.zig`, `agentbar.zig` | Agents | kept |
| `history-scope`, `history-sort` | `historyui.zig` | Agents, History | kept |
| `agent-claude-args` | `manager.zig` | Agents, Advanced | moved to Advanced |
| `agent-kiro-agent`, `-trust-all`, `-trust-workspace`, `-args` | `manager.zig` | Agents, Advanced | moved to Advanced |
| `agent-kiro-checkpoint`, `-checkpoint-prompt` | `manager.zig` | Agents, Advanced | moved to Advanced |
| `agent-icon-claude`, `agent-icon-kiro` | `sidebar.zig` | Agents, Advanced | moved to Advanced |
| `history-search-extra`, `history-rename-in-cli` | `historyui.zig`, `manager.zig` | Agents, Advanced | moved to Advanced |
| Import from Kore | `manager.importKoreHistory` | Agents, Advanced | moved to Advanced |
| `relaunch` (action) | `commands.relaunch` | Text | kept |

Config keys with no control, kept as they were: `auto-save` (File menu), `agent-path`, `group-colors`, `resources-dir`, `keybind`, `sidebar-position` (accepts only `left`), and the old spellings `notify-sound` and `notify-dock-bounce`.

Removed: nothing of the table was dead, and no setting existed only for the explorer. The page "Terminal panel" and "Windows" went into General; the "Sidebar colours", "Tab title" and similar rows keep their keys.

Fixed:

| Bug | Cause | Fix |
|---|---|---|
| Changing any setting reset every window's sidebar | `commit` always called `window.applySettings`, which copies `sidebar-visible`, `sidebar-width` and `sidebar-collapsed` from the file into every window. The Collapse button and a dragged divider are never written to the file, so changing a sound or a font re-expanded a collapsed sidebar | `commit` calls `applySettings` only for those three keys (`model.movesSidebar`). Restore Defaults still calls it |
| A page rebuild jumped to the top | `rebuildCurrent` threw the scroll position away | it now keeps the scroll offset (used by Advanced, Choose folder, Restore Defaults) |
| Custom `Cmd+S` | the Save button was a system button with a key equivalent; the custom button has none | the window handles `Cmd+S` itself (`rootKey`) |

### 4c. Redesign

| Area | Change |
|---|---|
| Controls | New `src/ui/setctl.zig` (329 lines): a drawn switch (38 x 22, accent when on), a segmented control, a slider (custom track and thumb), a button (primary, normal, danger; dims when disabled) and a rounded text field. No NSSwitch, NSSlider or bezel buttons remain. Pop-ups were already MeowTerm's own (`overlay.makePopupButton`) |
| Fixed sets | Two or three short choices are segmented controls: Windows, Closing, Sidebar colours, New tab position, Starts in, Tab name, Start agents with, Kiro mode, History show |
| Cards | Each card has a title with a one-line description under it (`model.cardNote`), then rows with a title and a one-line note |
| Page list | A coloured rounded tile with a white symbol per page, hover fill, the accent for the selected row |
| Page header | The tile at 36 pt, the title, the one-line summary |
| Advanced | Agents has a collapsed "Advanced" row (chevron, hover). It holds extra flags, Kiro options, checkpoint, tab icons, history options and Import from Kore. Closed when the app starts |
| Text page | A live preview card (the terminal font at the interface size, on the theme's colours), Text size slider, Code font pop-up |
| Save bar | Revert and Save are custom buttons and dim when there is nothing to save |
| Not changed | The Appearance page (`ui/themes.zig`) still uses a system search field and three small system buttons. It already previews each theme live |

## Tests written (not run)

| File | Test |
|---|---|
| `src/agent/usage.zig` | `reset text`, `answer with spaced JSON is read` |
| `src/model/settings.zig` | `advanced items come after the plain ones on a page, and every card has a note`, `a segmented control has labels for every value and few of them`, `snap rounds to the step and clamps`, `only the three sidebar keys move the sidebars`; the page-table test now expects 9 Tabs rows and General first |
| `src/ui/geometry.zig` | the title-row test now starts the strip at 82 and has no explorer or dock; `hit` test covers `Part.plus` and the collapsed bar |
| `src/ui/keys.zig`, `src/model/persist.zig` | the explorer and search key tests and the explorer persistence assertions were removed |

## Hand-check list

1. Open the app. The title row has no explorer button. Cmd+Shift+E and Cmd+Shift+F do nothing.
2. Cmd+P opens a file: it shows in a tab and the path row still shows "+n -m" while an agent edits it.
3. Sidebar top: the collapse and + buttons are the same size as the title-row buttons. Hover: grey fill, text colour. Click +: a new tab. Right-click +: New Tab, New Board. Collapse: only the collapse button shows and the title-row + comes back.
4. Switch to horizontal tabs (Settings, Tabs & Sidebar): the strip starts after the traffic lights and the + follows it.
5. Start a Claude tab. The bar shows `5h` and `7d` bars with percents within about 10 s. Hover for the reset time. Turn Usage meters off in Settings, Agents, Agent bar: they go away.
6. Settings: eight pages. Click each. Page list tiles and hover look right.
7. General: set a default folder with Choose, then Clear. Change Closing with the segmented control.
8. Tabs & Sidebar: drag Width. With Vertical tabs off, Show sidebar and Width dim.
9. Collapse the sidebar with the button, then change a notification sound: the sidebar stays collapsed.
10. Text: move Text size; the preview and the window follow. Pick a code font: the preview changes.
11. Agents: Claude defaults show auto, opus, high. Open Advanced: flags, Kiro options and Import from Kore appear and the page does not jump to the top.
12. Change the theme, press Cmd+S: it saves.
13. Cmd+W closes Settings.

## Skipped or not checked

The app was not run, so layout, hover and the real usage answer are unseen. Colours of the segmented control's selected segment use the theme accent and may need a look on light themes. The Advanced row and the page-list tiles are new drawing code with no tests.

## Build and open

`zig build` passed (final run). The normal quit (`osascript -e 'tell application "MeowTerm" to quit'`) was refused with error -10004, so the running MeowTerm was left alone and no second copy was opened. Press Cmd+Q in MeowTerm, then open `<repo>/zig-out/MeowTerm.app`.
