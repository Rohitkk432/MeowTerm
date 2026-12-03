# Kore parity audit for MeowTerm

Read-only audit of `<kore>` (565 commits; sources under `Sources/KoreUI` and `Sources/KoreCore`). Nothing in Kore was built or run. Everything below comes from reading code. Where a claim is an inference from code and not something seen on screen, it says "inferred".

Paths are relative to `<kore>/Sources/KoreUI` unless they start with `/`.

## 0. What the audit changes in DESIGN.md section 8

The first parity table in DESIGN.md section 8 is mostly right. These points are wrong or missing, and they change the plan.

| # | DESIGN.md says | Kore actually does | Consequence |
| --- | --- | --- | --- |
| D1 | Shortcuts: "every menu shortcut remappable" | The Shortcuts page is a read-only list read from the menu bar. Remapping is delegated to macOS App Shortcuts (`Settings/SettingsView.swift:533-534`, button at `:555-559`). | Remapping is new work in MeowTerm (the `keybind` table), not parity. No Kore UI to copy. |
| D2 | Session restore of tabs, groups and cwd, listed as parity | Kore does not save plain terminal tabs at all. `saved` and `persistenceSnapshot` filter out `shell != nil` (`Workspace.swift:1100`, `:1126`). Closing a terminal tab is not remembered either (`Workspace.swift:415`), so Reopen Closed Tab never brings back a shell. Groups are saved only for the tabs that are saved. | Terminal session restore and terminal reopen are new in MeowTerm. They are in the plan (Phase 2 check 4) but are not parity, so there is no Kore behavior to match. |
| D3 | Tab looks: "per-tab emoji and color" | Kore offers Tab Icon and Tab Colour only on chat tabs (`WorkspaceView.swift:1517-1530`; `Settings/TabLooks.swift:36-37` returns nil unless `tab.chat != nil`). A terminal tab has no icon or colour. | Per-tab emoji and colour on terminals are new. Low risk, same data model. |
| D4 | Notifications: "10 sounds, Dock bounce" | Kore plays the sound and bounces the Dock only for two chat events, `turnFinished` and `approvalRequested`, and only while the app is not frontmost (`Settings/KoreSettings.swift:127-131`, `:139-153`). Terminal bell, OSC 9 and command-finished are ignored: the Ghostty action callback returns false for everything except title and mouse shape (`Terminal/GhosttyRuntime.swift:130-152`). Banners are not supported (`KoreSettings.swift:138`). | MeowTerm keeps the 10-sound list and the Dock bounce but binds them to new triggers: bell, `DESKTOP_NOTIFICATION`, `COMMAND_FINISHED`. This is an adaptation, not parity. |
| D5 | Text: "not MeowTerm settings, Ghostty applies" | Kore has a code-font picker (monospaced families only, `KoreSettings.swift:121-123`, `SettingsView.swift:472-478`) and an app-wide zoom of 60% to 250% per display that scales the chrome and the terminal font (`Shared/Theme/Zoom.swift:25-36`; terminal size is `12 * Zoom.shared.scale`, `Terminal/GhosttyRuntime.swift:91`). Rohit said "theme selections and all i need just like kore had". | Keep a font family and size control in the settings window, written through the same override file as the theme (row Z1, Z2). Decide whether sidebar chrome zoom is wanted (Q3). |
| D6 | "Tabs: vertical on or off" | Kore's default is a horizontal strip with a `»N` overflow list. The vertical sidebar is optional and has a collapsed icon-only mode (`WorkspaceView.swift:1162-1166`, `:1224-1226`; key `kore.verticalTabsCollapsed`). | MeowTerm is vertical only (DESIGN Q4). The collapsed mode is missing from DESIGN and should be added as `sidebar-collapsed` (row T3). |
| D7 | "Kore: UI colors from any Ghostty theme ... the terminal uses the user's own Ghostty theme directly" | Kore ignores the user's Ghostty config. It writes its own temp config from its own palette and a code font, and overrides cursor and selection colors (`Terminal/GhosttyRuntime.swift:75-107`). A comment at `Terminal/GhosttySurfaceView.swift:16` says "fed the user's Ghostty config", which the code does not do. | MeowTerm reads the real config, so the theme picker needs an override layer that does not edit the user's Ghostty file (row A3). |
| D8 | Folder windows not mentioned | Kore is one window per folder. New tabs start in that folder, tabs are saved per folder, `kore <folder>` and Dock drops open or focus the folder's window, and a Welcome window lists recent folders (`KoreApp.swift:73-83`, `:129-131`; `AppModel.swift:6-8`, `:98-127`; `Workspace.swift:93-100`, `:1281-1283`). | Not covered by DESIGN. In scope, adapted (rows W1 to W3). Needs a decision (Q1). |

## 1. Scope rules used

- Out: chat view, agent tabs, accounts, usage and plan limits, provider defaults, anything that exists only to serve a chat.
- In: anything a terminal user sees or sets.
- Unsure: marked in scope, with the reason.

## 2. In-scope features

Columns: ID, Kore feature with file:line, MeowTerm mechanism, DESIGN section 10 phase today, and a recommended phase where it differs.

### 2.1 Theme and appearance

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| A1 | Settings page "Appearance": a card for every theme, search field "Search N themes", a "Current" card with 6 role swatches (`Settings/SettingsView.swift:157-212`, section list at `:9-35`). Cards show a mini prompt line and 8 ANSI dots in the theme's own colors (`:214-264`). | Settings window, Appearance page: `NSCollectionView` of theme cards, search `NSSearchField`, a current-theme strip. Cards parse the theme file lazily and cache the result (Kore does the same at `Settings/Appearance.swift:215-224`). | 5 | See A4 |
| A2 | Theme list: user folder `~/.config/ghostty/themes` first, then `/Applications/Ghostty.app/Contents/Resources/ghostty/themes`, deduplicated by name, sorted case-insensitive, "Kore" built-in entry first (`Settings/Appearance.swift:157-166`). If only the built-in exists, a hint says to install Ghostty or add files (`SettingsView.swift:181-184`). This machine has 819 themes in the Ghostty folder. | List names from `<user config dir>/themes` then `<resources-dir>/themes`. `resources-dir` is `GHOSTTY_RESOURCES_DIR`, else `/Applications/Ghostty.app/Contents/Resources/ghostty`, else the `resources-dir` MeowTerm key (DESIGN section 6). Keep user-wins-on-same-name. No built-in "MeowTerm" palette: with no theme set, Ghostty's default colors apply and the sidebar derives from them. Show the same hint when the list is empty. | 3 | 3 |
| A3 | Apply live: clicking a card calls `Appearance.preview(name)`, which reloads the palette and restyles the terminals (`Settings/Appearance.swift:173-182`). Kore's terminal restyle writes a temp config and calls `ghostty_app_update_config` (`Terminal/GhosttyRuntime.swift:114-120`). | Build a fresh config: `ghostty_config_new`, `ghostty_config_load_default_files`, `ghostty_config_load_recursive_files`, then `ghostty_config_load_file` on a MeowTerm-owned file `~/Library/Application Support/MeowTerm/theme.conf` that holds one line, `theme = <name>`, then `ghostty_config_finalize`, then `ghostty_app_update_config`, then free the old config. The override file is loaded last, so it wins over the user's `theme` line. Never write to the user's Ghostty config, because Ghostty.app reads it too. Check `ghostty_config_diagnostics_count` after finalize and keep the old config if the new one has errors. All symbols exist in `vendor/ghostty/ghostty.h` (`:1171-1197`). | 3 (check 1) | 3, with the picker (A4) |
| A4 | Preview then Save or Revert: a click previews everywhere, "Previewing X: not saved", Save (Cmd+S) keeps it, Revert goes back, closing the window without Save reverts (`SettingsView.swift:72`, `:128-151`; `Appearance.swift:184-189`). | Same behavior. Save writes `theme = <name>` to the MeowTerm config (new key `theme`, empty means "use Ghostty's own") and regenerates `theme.conf`. Revert re-applies the saved value. Also `meow theme ls`, `meow theme set NAME`, `meow theme current`. | 5 | Move a minimal picker to Phase 3 (see section 5). The full settings window in Phase 5 embeds the same view. |
| A5 | UI colors derived from the theme (`Settings/Appearance.swift:52-83`): background = theme bg, surface/hover/raised = bg mixed 5%, 9%, 14% toward fg, text = fg, secondary = fg mix from 62% raised until contrast 4.5, tertiary from 50% until 4.0 (`:90-98`), danger = ANSI 1, accent = ANSI 12 else ANSI 4, light/dark = bg luminance above 0.5. Only `background`, `foreground` and `palette = N=#rrggbb` are read from a theme file (`:107-131`). | `src/theme.zig` (already named in DESIGN.md:186). Port these formulas exactly. Source of the colors: after each config load, call `ghostty_config_get` with keys `background`, `foreground` and `palette` (types `ghostty_config_color_s` and `ghostty_config_palette_s`, `ghostty.h:554-578`), not a second theme-file parser. This follows `theme = light:A,dark:B` and user overrides for free, and handles X11 color names that Kore's 6-digit hex parser (`:246-251`) would reject. Keep the file parser only for the picker's card previews. | 3 | 1 (the sidebar is drawn in Phase 1, so its colors must come from config from the start) |
| A6 | Group and role colors from the theme: group colors take the bright ANSI colors on dark themes and the plain ones on light themes (blue 4, teal 6, green 2, sand 3, rose 1, violet 5, orange = mix of 1 and 3, grey = secondary) (`Settings/Appearance.swift:64-82`). Fixed fallbacks for the Kore theme at `:23-31`. | Same table in `theme.zig`. Fallback colors apply only when the palette has fewer than 16 entries. | 3 | 3 |
| A7 | Light and dark: Kore never follows macOS appearance. `isLight` comes only from the theme's background (`Appearance.swift:147`, `:211`). | Ghostty supports `theme = light:A,dark:B`. Call `ghostty_app_set_color_scheme` (`ghostty.h:1200`) from the app's effective appearance and on `NSApp` appearance change. The sidebar follows because its colors are read back from config (A5). Window `NSAppearance` is set from the derived `isLight` so system controls and menus match. | none | 3 (small, free once A5 is done). Picker pair UI in Phase 5. |
| A8 | Cursor and selection colors: Kore forces cursor = accent and selection = surfaceRaised over the theme (`Terminal/GhosttyRuntime.swift:84-94`). | Do not override. Ghostty themes carry `cursor-color`, `selection-background` and so on (checked in the installed Dracula theme). | none | 3 |
| A9 | A theme change makes every SwiftUI view re-resolve its dynamic colors. Kore flips the color scheme for 16 ms to force this (`Appearance.swift:148-149`, `:177-181`) and reads a global from any thread (`:140`). | One `theme_changed` function on the main thread that sets the colors on the sidebar views and calls `setNeedsDisplay`. No global read from other threads. | 3 | 3 |
| A10 | Restore Defaults: sidebar footer button behind a destructive alert; resets every `kore.*` key except per-tab looks, theme to Kore's, zoom to 100% (`SettingsView.swift:621-639`; `KoreSettings.swift:72-83`). | `meow reset` and a menu item, same alert text adapted. Clears the MeowTerm config values it owns and `theme.conf`. Keeps `session.json`. | 5 | 5 |

### 2.2 Sidebar and tabs

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| T1 | Vertical tabs on or off, View menu toggle "Vertical Tabs" (`KoreApp.swift:298-301`; setting `SettingsView.swift:268-286`). | `sidebar-visible` and a View menu toggle. No horizontal strip. | 3 | 2 (the toggle is a one-line model flag once the sidebar exists; do it with the sidebar) |
| T2 | Width 160 to 360 step 10, default 220 (`SettingsView.swift:277-279`; `WorkspaceView.swift:1153-1154`). | `sidebar-width`, slider in settings, drag handle on the sidebar edge. | 3 | 2 |
| T3 | Collapsed mode: icons only, one icon button plus padding wide, toggled by a button at the top of the sidebar (`WorkspaceView.swift:1162-1166`, `:1224-1226`). Group headers collapse to the mark (`:1277-1279`). | New key `sidebar-collapsed`, default `false`. Rows show icon or number only. | none | 2 |
| T4 | Rows: 30 pt high, zoomed (`WorkspaceView.swift:1156`), active row filled with the surface color, hover fill (`:1483-1486`), title truncates, close button on the row, tooltip with full title. Chat rows can show two detail lines (`:1157-1161`); that part is out of scope. | Fixed-height rows from one constant. Active row = `surface`, hover = `surfaceHover`. Close button on each row. `tab-numbering` shows 1 to 9. | 2 | 2 |
| T5 | Terminal tab title is the fixed text "Terminal · <folder>" (`Terminal/ShellTab.swift:38-39`). The OSC title is stored on the view (`Terminal/GhosttyRuntime.swift:136-141`) but `ShellTab.title` does not use it. | `tab-title = terminal | cwd | command` (DESIGN section 6), from `SET_TITLE` and `PWD` actions. A user rename wins over all three and survives OSC titles. | 2 | 2 |
| T6 | Rename: context menu "Rename…" is enabled only for chat tabs (`WorkspaceView.swift:1517`). A Terminal menu item "Rename Terminal…" exists for the bottom panel only (`KoreApp.swift:334-337`). | `rename_tab` action, row menu item, `meow tab rename`. Inline editor in the row that returns focus to the pane when it ends (see bug B1). | 2 | 2 |
| T7 | Context menu for a tab: Keep Open (preview tabs, out), Rename, Tab Icon, Tab Colour, Attach to board (out), New Group, Add or Move Tab to Group (submenu of groups), Remove from Group, Close Tab (`WorkspaceView.swift:1514-1560`). | Same menu minus out-of-scope items, plus Duplicate in the same cwd (new-tab-cwd). | 2 | 2 |
| T8 | Select by click, Cmd+1 to 8 pick that tab, Cmd+9 the last, counted along the visible strip, folded groups skipped (`Workspace.swift:543-548`; `KoreApp.swift:232-240`). Ctrl+Tab and Ctrl+Shift+Tab next and previous, wrapping, folded groups skipped (`Workspace.swift:535-540`; `KoreApp.swift:226-231`). | Actions `goto_tab:N`, `next_tab`, `previous_tab`. Keep "visible rows, top to bottom" as the rule and write it in the README. | 2 (actions), 3 (rebinding) | 2 |
| T9 | Move Tab Right and Left with Ctrl+Shift+PageDown and PageUp (`KoreApp.swift:243-249`; `Workspace.swift:684`). | `move_tab_down`, `move_tab_up` (DESIGN names). | 2 | 2 |
| T10 | Drag to reorder: 4 pt start threshold (`Shared/Theme/Metrics.swift:116`), an accent line shows the landing spot, light haptic tick per new spot, trackpad only (`WorkspaceView.swift:1332-1357`, `:1324-1328`, `:1413-1416`). | Drag with `NSDraggingSource` or a manual mouse loop, same 4 pt threshold, accent drop line, `NSHapticFeedbackManager` tick. Drop target is computed by the model from row index, not from view frames (bug B4). | 2 | 2 |
| T11 | Drop a tab onto another tab's middle and hold 300 ms to group them; target tab outlined in the group color, stronger tick (`WorkspaceView.swift:1340-1356`, `:1361-1374`; dwell at `Shared/Theme/TabGroupTheme.swift:42`; outline `:15-17`). Dropping onto a tab already in a group joins that group (`TabGroups.swift:116-142`). A newly made group opens its name popup (`WorkspaceView.swift:1383-1385`). | Same gesture and same 300 ms dwell. | 2 | 2 |
| T12 | New Tab (Cmd+T) opens a login shell in the window's folder and selects it (`Workspace.swift:216-234`). New tab goes at the end. | `new_tab`; `new-tab-position = end | after-current`; `new-tab-cwd = inherit | home`. | 2 | 2 |
| T13 | Close Tab (Cmd+W), Close Window (Shift+Cmd+W), Reopen Closed Tab (Shift+Cmd+T). Up to 20 closed tabs kept, restored at their old index (`Workspace.swift:1205-1262`, limit `:1221`). Not for terminal tabs (D2). Ctrl-based and Cmd-based tab keys go through a local key monitor before the views (`TabKeys.swift:30-64`). | `close_tab`, `reopen_tab`. Reopen for a terminal restores cwd and title, not the process. | 2 | 2 |
| T14 | Closing the active tab selects the tab now at the same index, i.e. the right neighbor, or the last (`Workspace.swift:425-438`, line 437). | Keep the right-neighbor rule for parity. Add `close-select = neighbor | recent` only if asked. | 2 | 2 |
| T15 | Quit confirmation when work is running: an alert "Work is running in Kore", Cancel is the default (`KoreApp.swift:95-118`). Close of a shell tab never asks (bug B9). | Ask on quit and on tab close through `ghostty_surface_needs_confirm_quit` and `ghostty_app_needs_confirm_quit` (`ghostty.h:1198`, `:1211`), honoring Ghostty's `confirm-close-surface` (DESIGN section 5, line 213). | 2 | 2 |

### 2.3 Groups

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| G1 | Group fields: name, one of 8 colors in fixed order blue, teal, green, sand, orange, rose, violet, grey, folded flag, optional icon (`TabGroups.swift:6-32`). A new group takes the first color not in use, else cycles (`:51-54`). | Same fields. `group-colors` key overrides the list. | 2 | 2 |
| G2 | A group header row: chevron, mark, name in the group color, member count, close-group button (`WorkspaceView.swift:1275-1322`). Clicking folds, right-click gives Edit Group, New Tab in Group, Ungroup (`:1301-1309`). The tabs of a group show a colored line along their left edge (`:1258-1263`). | Same layout. | 2 | 2 |
| G3 | Fold: the active tab of a folded group stays visible (`TabGroups.swift:109-112`; `WorkspaceView.swift:1207-1217`). Selecting a hidden tab by any route unfolds its group (`Workspace.swift:199-203`). | Same two rules, written as model invariants with tests. | 2 | 2 |
| G4 | Group popup: name field focused when a group is just made, 8 color swatches, "New tab in group", "Ungroup", "Close group" (asks once if a chat works), icon section (`TabGroupViews.swift:103-282`). | AppKit popover with the same controls. Close group asks if any member needs confirm-quit. | 2 | 2 (name and color), 5 (icon) |
| G5 | Group icon: an emoji (typed or system picker), an image from a file, or an image from an http(s) link. Images are copied into app storage so a moved file keeps its icon; size limit and decode check (`TabGroupViews.swift:284-318`, `:349-400`). | Emoji in Phase 2. Image from file in Phase 5. Image from URL: in scope only because Kore has it, but it needs a network fetch with size and type limits. Recommend dropping it, see Q5. | 2 | emoji 2, image 5 |
| G6 | Whole-group drag exists only in the horizontal strip (`WorkspaceView.swift:342-364`, `:598`; `TabGroups.swift:255-266`). The vertical header has no drag gesture (`:1275-1322`). | Add header drag in the sidebar: it moves the whole group as a unit (an improvement over Kore). | none | 2 |
| G7 | Operations: add tab to group, remove from group (placed just past the group's end), rename, recolor, set icon, ungroup, close group, new tab in group, move tab into a group at an index (`TabGroups.swift:157-266`). | Same operations, plus CLI `meow group new|rename|fold|delete` and `meow tab move --group` (DESIGN section 7). | 2, 4 | 2, 4 |

### 2.4 Tab looks

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| L1 | Per-tab emoji from 12 presets, or the provider logo (`Settings/TabLooks.swift:16`; menu `WorkspaceView.swift:1520-1523`). | `tab-icon` per tab from the row menu or `meow tab icon ID EMOJI`. Keep the 12 presets as the first row of the picker and allow a typed emoji. | 2 | 2 |
| L2 | Per-tab title color from the 8 group colors (`TabLooks.swift:8-11`, menu `WorkspaceView.swift:1524-1528`). | `tab-color`, row menu, `meow tab color`. | 2 | 2 |
| L3 | A default emoji per provider (Agent Tabs page, `SettingsView.swift:290-313`). Out for providers. | Replacement: default icon per foreground command (`ssh`, `nvim`). DESIGN already lists this as optional. Needs the foreground process name; Ghostty does not expose it directly, so use `tcgetpgrp` and `proc_pidpath` on the pty fd, or drop it. | none | 5, optional |
| L4 | Looks are stored under the chat's session id so they return with the chat (`TabLooks.swift:28-30`, with a known limit comment at `:29`). | Looks are stored in `session.json` with the tab. | 2 | 2 |

### 2.5 Keyboard, menus, shortcuts

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| K1 | Menu bar. App: Settings… (Opt+Cmd+,), Stay Awake (out). File: New Tab Cmd+T, Close Tab Cmd+W, Reopen Closed Tab Shift+Cmd+T, Close Window Shift+Cmd+W, Show Next and Previous Tab, Go to Tab submenu, Move Tab Right and Left, Open Folder… Cmd+O, New Window Opt+Cmd+1 (`KoreApp.swift:197-261`). View: Vertical Tabs, Zoom In, Zoom Out, Actual Size (Cmd+=, Cmd+-, Cmd+0) (`:55-64`, `:298-301`). Terminal menu: Show or Hide Terminal Ctrl+`, Rename Terminal…, New Terminal Ctrl+Shift+` (`:327-342`). | App, File, Edit, View, Window menus. Items map to the actions in DESIGN section 6. Menu key equivalents are generated from the MeowTerm key table so the menu always shows the real binding. | 1 (Quit only), 2 | 2 |
| K2 | Copy, Paste, Select All inside a terminal go to Ghostty binding actions; every Ctrl-without-Cmd chord goes to the child process (`Terminal/GhosttySurfaceView.swift:281-298`). | Key resolution order from DESIGN section 6: MeowTerm table, then `ghostty_surface_key_is_binding`, then text. | 1, 3 | 1 (the order is a Phase 1 property, see bug B11) |
| K3 | Tab keys are handled by a local key monitor ahead of views and menu (`TabKeys.swift:30-64`). Zoom keys are menu items (`KoreApp.swift:60-64`). | One key table, one place (`keys.zig`). No monitor. | 3 | 2 for the default table, 3 for rebinding |
| K4 | Shortcuts settings page lists every menu shortcut read from the live menu bar (`SettingsView.swift:535-581`). | Settings page lists the key table with its source (MeowTerm default, MeowTerm config, Ghostty config). Rebinding by editing `keybind` lines, then by a recorder control in Phase 5. | 5 | 5 |
| K5 | Settings opens with Opt+Cmd+, and from a cog in the title row (`KoreApp.swift:42-44`; `SettingsView.swift:587-617`). Cmd+, is used for Account in Kore. | Cmd+, opens Settings (macOS convention), since there is no Account. | 5 | 5 |
| K6 | Open Folder… Cmd+O; New Window Opt+Cmd+1 (`KoreApp.swift:250-259`). | See W1 and W2. | 2 | 2 |

### 2.6 Notifications

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| N1 | Sound picker with 10 names Glass, Ping, Pop, Purr, Hero, Submarine, Funk, Tink, Blow, Bottle, or None; plays a preview on change; "only while Kore isn't the front app" (`Settings/KoreSettings.swift:133`; `SettingsView.swift:514-528`). | `notify-sound` (name from `/System/Library/Sounds` or `none`), preview on change. Triggers: `RING_BELL`, `DESKTOP_NOTIFICATION`, `COMMAND_FINISHED` in a background tab or when the app is inactive. | 1 (check 5), 5 | 3 for the keys, the actions are Phase 1 |
| N2 | Dock bounce: informational for a finished turn, critical for an approval (`KoreSettings.swift:151`). | `notify-dock-bounce`. Informational on bell or finish. Critical only for `DESKTOP_NOTIFICATION`. | 5 | 3 |
| N3 | Per-event cards: "A chat finishes" and "A chat needs approval" (`SettingsView.swift:496-500`). | Two cards: "A command finishes" and "A terminal sends a notification". Bell shares the second. | 5 | 5 |
| N4 | No macOS banner; known limit comment (`KoreSettings.swift:138`). | Banners via `UNUserNotificationCenter` need a signed bundle (DESIGN R10). Phase 1 check 5 expects a notification, so ship ad-hoc signing in Phase 1. | 1, 5 | 1 |
| N5 | Sidebar badge for activity: Kore only shows a dot on a folded group chip for chat work (`TabGroupViews.swift:59-75`). | Badge on a row for bell or finished command in a background tab, cleared on select (Phase 2 check 3). New, not parity. | 2 | 2 |

### 2.7 Terminal surface

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| X1 | Real libghostty surface in an NSView with keyboard, mouse (press, release, right button), scroll, IME through `NSTextInputClient`, clipboard read and write for plain text, cursor shape from `MOUSE_SHAPE`, process-exit close, Ghostty app focus follows `NSApp` active state (`Terminal/GhosttySurfaceView.swift:19`, `:206-225`, `:281-298`, `:394-397`, `:445`; `Terminal/GhosttyRuntime.swift:36-71`). Kore has no splits, search, inspector or secure input (`GhosttySurfaceView.swift:16-20`). | `surface_view.zig` (Phase 1 list). Splits, search and secure input are additions. | 1 | 1 |
| X2 | Shell exit closes the tab without remembering it (`Terminal/ShellTab.swift:23`; `Workspace.swift:227-230`). | Same. Respect Ghostty `wait-after-command`. | 2 | 2 |
| X3 | A plain terminal can have an agent CLI started in it and then follows it as a chat tab (`Terminal/ShellTab.swift:5-9`, detection `:75-150`). Out of scope. | Not built. | none | none |
| X4 | Bottom terminal panel toggled with Ctrl+` with its own shells, SwiftTerm based, used for agent commands (`Terminal/TerminalPanel.swift:76-100`; `Terminal/TerminalShell.swift:8-9`). Marked out: tabs and splits cover the use. | Not built. The "second shell without leaving this tab" use case is a split (Phase 2). | none | none, see Q2 |
| X5 | Ghostty config of the user is ignored (D7). | Read it. Keybind clash handled by DESIGN section 6 order. | 3 | 3 |

### 2.8 Text, font, zoom

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| Z1 | Code font picker listing fixed-pitch families only, with a sample line (`Settings/KoreSettings.swift:121-123`; `SettingsView.swift:472-490`). Kore resolves the family to a PostScript name because font matching falls back silently (`KoreSettings.swift:87-95`). | Picker writes `font-family` into `theme.conf` (rename this file `overrides.conf`, since it carries more than a theme) and reloads through the same path as A3. Keep fixed-pitch filtering. Verify Ghostty accepts the family name rather than PostScript name, since Ghostty resolves families itself. | 5 | 5 |
| Z2 | Text size: slider 60% to 250% and Cmd+= Cmd+- Cmd+0 (`Shared/Theme/Zoom.swift:25-50`; `SettingsView.swift:467-471`). Level remembered per display (`Zoom.swift:5-8`, `:99-101`). | Terminal size: Ghostty `increase_font_size`, `decrease_font_size`, `reset_font_size` on Cmd+= Cmd+- Cmd+0, plus a `font-size` control writing to `overrides.conf`. Per-display memory is not in DESIGN. Skip unless asked (Q3). | 3 | 3 |
| Z3 | "Relaunch Kore" button because open views keep an old font (`KoreSettings.swift:104-118`; `SettingsView.swift:479-481`). | Not needed: `ghostty_app_update_config` reaches every surface. If a font change does not reach open surfaces, add a relaunch button then. | none | none |

### 2.9 Windows, app and session

| ID | Kore feature (file:line) | MeowTerm mechanism | Phase in DESIGN | Recommended |
| --- | --- | --- | --- | --- |
| W1 | One window per folder. Opening a folder that has a window focuses it (`KoreApp.swift:73-83`; `AppModel.swift:149-160`). New tabs start in that folder (`Workspace.swift:220-223`). | A window is a workspace. `meowterm <dir>` and Open Folder… open a new tab with cwd set, or a window if Q1 says so. | none | 2 |
| W2 | `kore <folder>` and Dock drops open folders (`KoreApp.swift:129-131`). | `meowterm <dir>` through the same binary (DESIGN section 7). Dock drop of a folder opens a tab there. | 4 | 4 |
| W3 | Welcome window with recent folders, arrow keys and Return (`WelcomeView.swift:4-12`, `:111-112`); Dock menu "New Window" (`KoreApp.swift:134-140`). | Dock menu: New Window, New Tab, recent directories. A Welcome window is not needed for a terminal. | none | 5 |
| W4 | Hidden title bar, custom title row, tabs after the traffic lights; full-screen handling moves the bar down when the title bar slides in (`KoreApp.swift:82`; `FolderWindow.swift:30-40`, `:191-194`; CHANGELOG 0.1.1). Default 880 x 760, minimum 360 x 300 (`Shared/Theme/Metrics.swift:77-85`). | Standard titlebar with the sidebar below or a full-size content view. Same default and minimum sizes. | 1 | 1 |
| W5 | Window frame autosave with pruning of stale keys (`KoreApp.swift:161-182`). | Fixed autosave name (bug B10). | 1 | 1 |
| W6 | Window close remembers a snapshot so a closed window can be reopened (`Workspace.swift:102-109`; `KoreApp.swift:222`). | `session.json` per window. Reopen window is optional. | 2 | 5 |
| W7 | Quit flushes persistence (`KoreApp.swift:95-104`). | `persist.zig` writes on every change (R8). | 2 | 2 |
| W8 | Stay Awake (`StayAwake.swift:1-10`). Defined as keeping the Mac awake while agents work. Marked out because it exists for agent turns. | Not built. A manual "keep awake" toggle for long builds is a different feature; not in Kore. | none | none |

## 3. Out of scope

Each of these is out because it exists only for chats, agents, accounts, usage, or is an IDE feature beyond a terminal, with the reason.

| Kore area | Where | Reason | Note |
| --- | --- | --- | --- |
| Chat view, composer, transcript, approvals, questions, plan mode | `Chat/` (about 30 files) | Chat | |
| Agent tabs and sub-agent map | `Chat/Agents/`, `Workspace.swift:274-287` | Agents | |
| Providers (Claude, Codex, Kiro), models, effort, modes, harness toggles, "New Chats" page, Agent Tabs page | `Providers/`, `SettingsView.swift:315-422` | Providers and chat defaults | |
| Accounts, logins, plan usage, usage popup, account popup | `Account/`, `Chat/Composer/UsagePopup.swift`, `AccountPopup.swift`, `KoreCore/PlanUsage.swift` | Accounts and usage | |
| Chat History panel, import of chats from other tools, fork and restore | `History/`, `Import/`, `Workspace.swift:289-400`, `:866-1060` | Chat | |
| Message buttons, chat style, full-width composer, copy on selection (chat selection) | `SettingsView.swift:427-465` | Chat | |
| Auto-compact, vault checkpoint | `SettingsView.swift:317-343`, `KoreSettings.swift:16-29` | Chat | |
| Local link (companion app control) | `LinkViews.swift`, `Sources/KoreLink` | Control channel for chats. MeowTerm's socket (DESIGN section 7) replaces it. | |
| Stay Awake | `StayAwake.swift`, `StayAwakeButton.swift` | Agent turns | |
| Agent detection inside a terminal tab, agent badge picker | `Terminal/ShellTab.swift:75-150`, `Terminal/ShellTabView.swift:27-52` | Agents | |
| Bottom terminal panel for agent commands | `Terminal/TerminalPanel*.swift`, `TerminalHistory.swift`, `TerminalDraft.swift` | Serves agent commands. Plain-shell use is covered by tabs and splits. | Q2 |
| Board tabs (tiles of chats, files, terminals) | `Board/` | Tiles hold chats. Terminal side-by-side is covered by splits. | Q2 |

## 4. IDE features in Kore that need a decision

Kore also opens files in tabs: a code editor, an explorer, quick open, project search and about 18 file renderers (JSON, PDF, Markdown, images, notebooks, hex, and more). These are not chat features, and nothing in the request excludes them. By the rule "when unsure, mark in scope" they are in scope. They are also larger than all of DESIGN.md put together: `Files/` has `CodeEditor.swift` at 1589 lines, `ExplorerView.swift` at 824, and renderers of 500 to 780 lines each, and the vertical sidebar and keys have no hook for them.

| ID | Feature | Where | Status |
| --- | --- | --- | --- |
| I1 | Explorer sidebar, Show or Hide Explorer Shift+Cmd+E | `KoreApp.swift:303-309`; `Files/ExplorerView.swift` | In scope by the rule, deferred. Recommend out. See Q4. |
| I2 | Project search Shift+Cmd+F, quick open Cmd+P, Go to Line Ctrl+G | `KoreApp.swift:277-282`, `:310-312` | Same |
| I3 | File tabs, code editor, save, auto save, renderers | `Files/` | Same |
| I4 | Reload Tab Cmd+R, Reload Window Shift+Cmd+R, Stop Cmd+. | `KoreApp.swift:314-322` | Out. They reload chats. Cmd+R and Cmd+. would also steal keys the shell uses. |

Until Rohit answers Q4, none of these gets a phase.

## 5. Known Kore bugs and the MeowTerm rule that avoids each

Evidence: there is no `TODO`, `FIXME` or `HACK` comment in `Sources/KoreUI` or `Sources/KoreCore`. The only "shortcut:" notes are `Settings/TabLooks.swift:29`, `Settings/KoreSettings.swift:138` and `TabGroupViews.swift:329`. The git log shows repeated fixes in this area: `c116027` (right-click menus never showed on macOS 27), `081520c` (theme apply moved after the list's selection callback because of an NSTableView re-entrancy warning), `4e103c7` (focus previews after their view is ready), `1e164fb` (tabs move down under full-screen title bar). The causes below are read from code. None was reproduced, because Kore must not be run.

| # | Symptom (inferred) | Cause in code | MeowTerm design rule |
| --- | --- | --- | --- |
| B1 | Typing goes nowhere after clicking a tab, or after finishing a rename. | Focus returns to the terminal only as a side effect of a SwiftUI update: `GhosttySurface.updateNSView` calls `makeFirstResponder` asynchronously, and skips it when the current first responder is any `NSTextView` (`Chat/GhosttyChat.swift:572-579`). A rename or search field editor is an `NSTextView`, so focus stays there. Clicking the already-active row changes no state, so no update runs. | Focus is an explicit call, `focus.zig`, after every model change (select, close, rename end, group edit end, window activate). Sidebar rows refuse first responder. The rename editor calls `focus_pane` when editing ends. Phase 2 check 2 already tests this. |
| B2 | Brief flash, resize or scroll jump when switching tabs. | `WorkspaceView` renders only the active tab and gives it `.id(tab.id)` (`WorkspaceView.swift:12-23`). Every switch removes one surface view from the window and adds another. `viewDidMoveToWindow` then re-syncs scale, size and occlusion (`Terminal/GhosttySurfaceView.swift:217-225`). | Every surface stays a subview of one container for its whole life. Switching sets hidden and calls `ghostty_surface_set_occlusion`. A surface is never removed from the window except on close (DESIGN R6). |
| B3 | Dragging a row switches the visible terminal, and click versus drag can misfire. | `reorder` calls `workspace.select(tab)` on the first drag step (`WorkspaceView.swift:1336`). The gesture is attached with `simultaneousGesture` to a row that also owns a button, hover and a context menu (`:1272`). | Selection happens on mouse-up without drag. A drag never changes selection. Use one mouse-down handler per row that decides click or drag at the 4 pt threshold. |
| B4 | Wrong drop position after scrolling the list or with mixed row heights. | Drop target comes from row frames stored in a dictionary by `onGeometryChange` in global coordinates, matched against the pointer in thirds with a 2 pt reach (`WorkspaceView.swift:1270`, `:1361-1374`). Header frames are tracked separately. Rows have two heights (`:1156-1161`). | One row height. The sidebar converts the pointer to a row index with arithmetic. The model's `move(tab, to_index, group)` takes an index and is unit tested (Phase 2 check 1). |
| B5 | A tab silently leaves its group, or a group splits, after a move. | Groups and order are two structures (`tabs` array and a `member` dictionary). `normalize` repairs them after each edit and drops members that fall outside the first run (`TabGroups.swift:72-88`). Every mutation must remember to call it (`:139`, `:152`, `:165`, `:179`, `:227`, `:250`, `:265`). | One structure: a window holds an ordered list of items, each either a tab or a group that owns its tabs. A tab cannot be in two places and a group cannot be non-contiguous. No repair pass. |
| B6 | Cmd+number lands on a different tab than the row count suggests when a group is folded; selecting from elsewhere changes fold state. | Number keys count `stripTabs`, which hides folded members except the active one (`TabGroups.swift:109-112`; `Workspace.swift:543-548`). `select` unfolds the group (`:199-203`). | Number keys address visible rows top to bottom, stated in the README. Fold changes only on explicit fold or when the selected tab is inside it. Test both. |
| B7 | Closing a tab picks a neighbor without regard to groups or recency. | `activeID = tabs[min(index, count - 1)]` (`Workspace.swift:437`). | Same rule for parity, in one function with a test. Optional `close-select = recent` later. |
| B8 | Quitting loses every terminal tab and its place. | Shell tabs excluded from `saved` (`Workspace.swift:1100`, `:1126`) and from the closed list (`:415`). | Persist tab list, groups, titles, colors, icons, cwd on every change (R8). Cwd comes from the `PWD` action. |
| B9 | Closing a terminal tab silently kills a running `vim` or build. | `ChatTab.isBusy` is true for a shell only when an agent runs in it (`Workspace.swift:33`), so `closeStep` never asks (`:493-499`). Quit asks only for chats and panel terminals (`KoreApp.swift:95-98`). | Ask through `ghostty_surface_needs_confirm_quit` for close, close group and quit. |
| B10 | Window resizing slows down over time. | SwiftUI frame-autosave keys include a build address and pile up: 850 keys, about 85 ms per resize step; Kore prunes them 2 s after launch (`KoreApp.swift:166-182`). | One fixed `setFrameAutosaveName`. |
| B11 | Some Ctrl shortcuts reach the shell instead of the app. | `performKeyEquivalent` returns true for every Ctrl chord without Cmd, handing it to the terminal (`Terminal/GhosttySurfaceView.swift:292-296`). Tab keys work only because a separate local monitor sees them first (`TabKeys.swift:30-64`), and that monitor does not cover Move Tab (Ctrl+Shift+PageUp and PageDown) or the Terminal menu keys, which are only reachable through other workarounds (`Terminal/TerminalPanelView.swift:288-289`). Inferred, not reproduced. | One key table consulted before the surface, in `performKeyEquivalent` and `keyDown`, as DESIGN section 6 says. |
| B12 | Every terminal tab looks identical, and cannot be renamed. | Fixed title (`Terminal/ShellTab.swift:39`), Rename enabled only for chats (`WorkspaceView.swift:1517`), no icon or color for shells (D3). | `tab-title` modes, rename, icon and color for terminals (T5, T6, L1, L2). |
| B13 | Theme switch needed a one-frame scheme flip, and applying a theme inside a selection callback warned about NSTableView re-entrancy. | `Appearance.flip` (`Settings/Appearance.swift:148-149`, `:177-181`), commit `081520c`. | One `theme_changed` call on the main thread, scheduled after the click handler returns (A9). |
| B14 | The settings window's theme preview reverts when the window closes. Easy to lose a pick. | `.onDisappear { appearance.revert() }` (`SettingsView.swift:72`). | Keep Save and Revert for parity, but make the closing behavior explicit: closing with an unsaved preview asks Save, Revert or Cancel. |

## 6. Rows that should move earlier than DESIGN.md has them

In priority order.

1. **A5 (sidebar colors read back from Ghostty config) into Phase 1.** The sidebar is drawn in Phase 1. If it is drawn with fixed colors, every later phase repaints it. The cost is one `ghostty_config_get` call for `background`, `foreground` and `palette`, and the derive formulas. Add to Phase 1 check 1: the sidebar background and text match the theme.
2. **Theme selection (A2, A3, A4, A7, A8, A9) into Phase 3 as its own deliverable, not Phase 5.** Phase 3 already loads config and reloads live. Add the theme list, the override file, apply-live and Save and Revert, shown in a small window with the card grid and search. `meow theme set NAME` can wait for Phase 4. Phase 5 embeds the same view in the settings window. Check: pick a theme in the window and see the terminal and sidebar change with no restart, then Revert.
3. **B1 and B2 rules (explicit focus, surfaces never leave the window) into Phase 1.** They are structural. Retrofitting them after tabs exist means rewriting the view container. Phase 1 check 6 already covers the click-then-type case for one surface.
4. **K2 (key resolution order) into Phase 1.** The order MeowTerm table, then `ghostty_surface_key_is_binding`, then text is a property of `surface_view.zig`. Ship it with a table of three entries (quit, copy, paste) and extend it in Phase 2.
5. **T1, T2, T3 (sidebar toggle, width, collapsed) into Phase 2.** They are model flags with no dependency on config parsing. Phase 3 then only maps config keys to them.
6. **N1, N2 (sound and Dock bounce keys) into Phase 3.** Small and tied to the actions Phase 1 already receives. Phase 5 keeps only the settings page for them.
7. **G6 (drag a whole group in the sidebar) into Phase 2.** Kore lacks it in vertical mode, and it is cheap once groups own their tabs (B5).
8. **N4 (ad-hoc signing and bundle) into Phase 1.** Phase 1 check 5 needs a notification to show. DESIGN R10 puts signing in Phase 5, which contradicts that check.
9. **Z1, Z2 (font and size controls) stay in Phase 5**, but write them through the same override file as the theme so no new mechanism is needed.

## 7. Questions for Rohit

| # | Question | Recommendation |
| --- | --- | --- |
| Q1 | Kore is one window per folder, with tabs saved per folder. MeowTerm's DESIGN has one session per window (Q6 there). Keep folder-bound windows? | No. Plain windows, with Open Folder and `meowterm <dir>` opening a tab at that cwd. Folder-bound windows tie restore to a path and are the source of Kore's per-folder save keys (`Workspace.swift:1281-1283`). |
| Q2 | Kore's bottom terminal panel (Ctrl+`) and Board tiles are marked out. Is a quick bottom shell or a tiled board wanted? | Out. Splits cover side-by-side. A drop-down panel can come after Phase 5 if missed. |
| Q3 | Kore zoom scales the whole UI, including the sidebar, per display. Keep UI zoom, or only terminal font size through Ghostty? | Terminal font size only. Sidebar size fixed at one value, with a `sidebar-font-size` key if it is ever needed. |
| Q4 | Kore's file explorer, editor, search and renderers: any of them wanted? | None. They are a separate product inside Kore and would dwarf the terminal. |
| Q5 | Group icons: emoji only, or also an image from a file or a link? | Emoji, plus image from a file in Phase 5. Skip image from a link: it needs a network fetch with limits. |
| Q6 | The theme picker saves to a MeowTerm file and never edits `~/.config/ghostty/config`, so Ghostty.app is unchanged. Is that the intended behavior? | Yes. Add a "Use Ghostty's theme" option that clears the override. |

## 8. Not checked

- Kore was not built or run, so every symptom in section 5 is inferred from code and git history.
- The `Link`, `Storylines` and `Tests` trees were not read beyond file names; `Tests/KoreUITests/VerticalTabsCollapseTests.swift` was seen and not opened.
- Whether Ghostty accepts a family name for `font-family` in the same form Kore stores it (Z1) was not tested.
- Whether Ghostty resolves a `theme = Name` line from `~/.config/ghostty/themes` before the resources folder was not tested. Kore uses that order (`Appearance.swift:157-160`) and DESIGN section 3 assumes it.
- The colors in A6 for a theme with fewer than 16 palette entries fall back to Kore's own table; no check was made of how many shipped themes have a partial palette.
