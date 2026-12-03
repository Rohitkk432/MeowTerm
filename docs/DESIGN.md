# MeowTerm design

Status: feasibility spike and design. No app code exists yet.
Date: 2026-12-01.
Evidence: Ghostty `main` at commit `7c727a2` (shallow clone at `<scratch>/ghostty-ref`), the reference app's source, one throwaway probe at `<scratch>/meowterm-probe`.

## 1. Goal

A lightweight macOS terminal workspace written in Zig. It replaces an existing Swift terminal workspace (the reference app), whose vertical tabs are buggy.

- Ghostty is the terminal. MeowTerm embeds libghostty and reads the same config file, themes, shell integration and OSC notifications.
- A vertical tab sidebar on the left: reorder, rename, close, grouping, activity badge, and focus that is never lost.
- No chat view. No Electron, no webview.
- The reference app's level of customization.

## 2. Verdict

Feasible. Two conditions apply.

1. Zig is the host language, but Ghostty is consumed as a C library (`ghostty.h` plus a static library), not as a Zig package. Section 3 explains why.
2. The embedding API is Ghostty's internal API and is unversioned. MeowTerm must pin one Ghostty commit and upgrade on purpose.

Neither condition blocks the project. The reference app already does the same thing from Swift (Section 3.6), so the pattern is proven by a shipping app on this machine.

What was verified and what was not:

| Claim | Status |
| --- | --- |
| Embedding API covers surface, input, IME, clipboard, config, actions | Verified by reading the header and `embedded.zig` |
| Zig 0.17.1 (installed) satisfies Ghostty's pin | Verified |
| Zig can build an NSWindow, NSSplitView, NSTableView sidebar with a Zig-defined data source, and a Zig-defined NSView subclass | Verified by running the probe |
| Zig can link the libghostty static library and create a surface | Not verified. No Ghostty build was run (memory pressure on the host, one build at a time rule) |
| Zig-defined NSTextInputClient (IME) works | Not verified. Risk R2 |

## 3. Findings on libghostty

### 3.1 Is the full embedding API usable from Zig, or only from C?

Only from C. Ghostty does not export the embedded apprt as a Zig module.

- The embedded API is a set of `export fn` C functions in `src/apprt/embedded.zig` (for example `ghostty_app_new` at line 1704, `ghostty_surface_new` at 1842, `ghostty_surface_set_size` at 1996, `ghostty_surface_key` at 2073, `ghostty_surface_preedit` at 2134). The header is `include/ghostty.h` (1317 lines).
- The only Zig module Ghostty publishes to dependents is libghostty-vt: `src/build/GhosttyZig.zig:170-184` calls `b.addModule(module_name, ...)` on `src/lib_vt.zig`. The example `example/zig-vt/build.zig` imports that module as `ghostty-vt`.
- `build.zig:293-306` builds the "macOS Ghostty Library" (`GhosttyLib.initShared` and `initStatic`, root `src/main_c.zig`), but the install step is guarded by `!isDarwin`. The comment at `build.zig:287-291` says: "This is NOT libghostty ... It is just the glue between Ghostty GUI on macOS and the full Ghostty GUI core" and "we don't currently build on macOS this way ironically".
- On macOS the library is produced only through the xcframework path: `build.zig:314-340`, option `-Demit-xcframework` (`src/build/Config.zig:625`), target `native` or `universal` (`src/build/xcframework.zig:3`).

So MeowTerm's Zig code talks to Ghostty through `ghostty.h`. In Zig 0.17 that means a translate-c step on the header, not `@cImport`. zig-objc already does this (its `build.zig` has a `translateCModule` function, seen in the fetched package), and Ghostty ships its own `pkg/translate-c` (`build.zig.zon:11`).

### 3.2 Is it stable and versioned?

No, for the full embedding API.

- `include/ghostty.h:1-10` says: "Ghostty's internal embedder API ... The only consumer of this API is the macOS app ... tailored to the needs of the macOS app and not designed for external use ... most functions are undocumented and some are macOS-specific". It tells external embedders to use libghostty-vt instead.
- The header has no version constant for this API. `ghostty_info()` (line 1167) returns the Ghostty build version string only.
- Consequence: pin an exact commit, vendor the built `libghostty-internal.a` and `ghostty.h` together (the reference app does this in `Vendor/GhosttyKit.xcframework`), and treat each upgrade as a task with a diff of `ghostty.h` and `macos/Sources/Ghostty/`.

### 3.3 What about libghostty-vt?

It is stable and documented but is not a terminal widget.

- `include/ghostty/vt.h:1-9`: "libghostty-vt - Virtual terminal emulator library ... parsing and handling terminal escape sequences as well as maintaining terminal state such as styles, cursor position, screen, scrollback". Line 11: "The C ABI is stable from 1.0."
- `README.md` (section on libghostty): "The functionality is extremely stable ... but the API signatures are still in flux." The two statements conflict slightly, so read the 1.0 promise as recent.
- It is released separately, with `vt-X.Y.Z` tags (`PACKAGING-LIBGHOSTTY.md:8-11`).
- It has no pty, no font shaping, no Metal renderer and no input handling for a view. Using it would mean writing the renderer, font stack, IME and selection ourselves. That is a terminal emulator project, and it would not match "same config, themes, shell integration" without rebuilding them.

Decision: use libghostty-internal now. Keep libghostty-vt as a later option for headless features (for example scanning a tab's screen text from the CLI). Do not build on it for rendering.

### 3.4 Zig version and Zig package dependency

- Ghostty pins `.minimum_zig_version = "0.17.0"` (`build.zig.zon:7`, enforced by `build.zig:19-22` and `src/build/zig.zig`). Installed here: Zig 0.17.1 at `/opt/homebrew/bin/zig`. The probe built with it.
- Can MeowTerm depend on Ghostty through `build.zig.zon` instead of a prebuilt xcframework? Not for the embedded API (3.1). It can for libghostty-vt (`example/zig-vt/build.zig.zon` shows the URL form).
- Recommended: `scripts/build-ghostty.sh` checks out the pinned commit, runs `zig build -Demit-xcframework -Dxcframework-target=native -Doptimize=ReleaseFast`, and copies `libghostty-internal.a` and `ghostty.h` into `vendor/ghostty/`. `build.zig` of MeowTerm links that. The Ghostty build needs Xcode and its Metal toolchain (`src/build/SharedDeps.zig:146-147` creates the metallib step). Not run in this spike.
- Untested alternative: add Ghostty as a path or URL dependency and call its xcframework step from our `build.zig`. Try it in Phase 0. If it works, `vendor/` goes away.

### 3.5 How a host gives Ghostty a surface, and how input flows

Surface creation and rendering:

1. The host creates an `NSView` and passes it in `ghostty_surface_config_s.platform.macos.nsview` (`include/ghostty.h:503-515`, `ghostty_platform_macos_s`). `Platform.init` rejects a null view (`src/apprt/embedded.zig:411-418`, error `NSViewMustBeSet`).
2. Ghostty creates its own `IOSurfaceLayer` and installs it on that view: it sets the view's `layer` property, then `wantsLayer = true` (`src/renderer/Metal.zig:91-108`). The host never creates a `CAMetalLayer`. The view must not set its own layer.
3. `ghostty_surface_config_s` also carries `scale_factor`, `font_size`, `working_directory`, `command`, `env_vars`, `initial_input`, `wait_after_command`, `context` (window, tab or split) and `userdata` (`ghostty.h:520-537`).
4. Swift reference: `macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift:389` calls `ghostty_surface_new`.

Resize and scale:

- `ghostty_surface_set_size(surface, w, h)` takes backing pixels, not points. Ghostty's Swift converts with `convertToBacking` (`SurfaceView_AppKit.swift:487-497`) and comments that the size passed to `sizeDidChange` must be used, not the frame, during animations.
- `ghostty_surface_set_content_scale` is called when the backing scale changes (`SurfaceView_AppKit.swift:914`).

Focus:

- `ghostty_surface_set_focus(surface, bool)` (`SurfaceView_AppKit.swift:458`) per surface, and `ghostty_app_set_focus` for app activation (the reference app's `GhosttyRuntime.swift` does both).

Keyboard and IME:

- Key events go to `ghostty_surface_key` with `ghostty_input_key_s` (`ghostty.h:405-415`: action, mods, consumed_mods, keycode, text, unshifted_codepoint, composing). Return value true means Ghostty consumed the event, so the host must not also handle it.
- `ghostty_surface_key_is_binding` and `ghostty_app_key` (`ghostty.h:1194`, `1227`) let the host ask whether a key is a Ghostty binding before the menu system takes it.
- IME: the view implements `NSTextInputClient`. `setMarkedText` calls `ghostty_surface_preedit` (`SurfaceView_AppKit.swift:1974`, `2171-2177`), `insertText` calls `ghostty_surface_text` (`2102`, `2269`), and `firstRect(forCharacterRange:)` asks `ghostty_surface_ime_point` for the candidate window position (`2044-2074`).

Mouse:

- `ghostty_surface_mouse_button`, `mouse_pos`, `mouse_scroll`, `mouse_pressure`, `mouse_captured` (`ghostty.h:1233-1246`).

Clipboard:

- The host supplies four callbacks in `ghostty_runtime_config_s` (`ghostty.h:1118-1128`): `read_clipboard_cb`, `confirm_read_clipboard_cb`, `write_clipboard_cb`, and `close_surface_cb`. Ghostty asks, the host answers later with the pasteboard text. The reference app's implementation (`GhosttyRuntime.swift`) is a 40-line reference.

Event loop:

- Ghostty runs its own IO threads. It calls `wakeup_cb` from any thread. The host must schedule `ghostty_app_tick(app)` on the main thread (`embedded.zig:1730-1733`). The reference app does this with `DispatchQueue.main.async`. In Zig, call `dispatch_async_f` from libSystem.

Actions (how Ghostty tells the host what happened):

- `action_cb(app, target, action)` returns true if handled. Relevant tags in `ghostty.h`: `SET_TITLE` (1006), `PWD` (1010), `RING_BELL` (1025), `DESKTOP_NOTIFICATION` (1005, OSC 9 and OSC 777), `PROGRESS_REPORT` (1032, OSC 9;4), `COMMAND_FINISHED` (1034), `NEW_TAB` (975), `CLOSE_TAB` (976), `GOTO_TAB` (988), `NEW_SPLIT` (977), `CONFIG_CHANGE` (1023), `RELOAD_CONFIG` (1022).
- Splits are owned by the host. Ghostty's own Swift keeps the split tree in `macos/Sources/Features/Splits/SplitTree.swift`. The core only emits `NEW_SPLIT`. So MeowTerm must implement the pane tree. This is also what makes tabs and panes map cleanly (Section 5.3).

Config:

- `ghostty_config_new`, `ghostty_config_load_default_files`, `ghostty_config_load_recursive_files`, `ghostty_config_load_cli_args`, `ghostty_config_load_file`, `ghostty_config_finalize`, `ghostty_config_get`, `ghostty_config_diagnostics_count` (`ghostty.h:1171-1186`). `ghostty_app_update_config` and `ghostty_surface_update_config` apply a new config live (`1197`, `1210`).
- `ghostty_config_load_default_files` reads the user's normal Ghostty config. That is the interop requirement, with one call.

Resources (themes, shell integration, terminfo):

- Release builds read `GHOSTTY_RESOURCES_DIR` (`src/os/resourcesdir.zig:42`). The reference app sets it to `/Applications/Ghostty.app/Contents/Resources/ghostty` when unset (`GhosttyRuntime.swift`, init). MeowTerm does the same by default, with a `meowterm-resources-dir` override, and bundles its own copy when it ships.

### 3.6 Existing proof on this machine

the reference app (Swift, `an installed copy`, version 0.1.1) embeds libghostty already: `Vendor/GhosttyKit.xcframework/macos-arm64/{Headers/ghostty.h, libghostty-internal.a}`, with a 149-line `GhosttyRuntime.swift` and a 494-line `GhosttySurfaceView.swift`. The reference app is MIT and Ghostty is MIT, so those files are a usable porting guide.

One difference: the reference app deliberately does not read the user's Ghostty config (its comment says the config is "a file it owns in the temp folder"). MeowTerm will read it.

## 4. UI in Zig on macOS

Use the Objective-C runtime through `mitchellh/zig-objc`, the library Ghostty itself uses (`build.zig.zon:55-58`, hash `zig_objc-0.0.0-Ir_Sp_4tAQDXtPi51nW_jD9LOEzBvU9lofwO9Pzi6IB4`).

Probe result (`<scratch>/meowterm-probe`, built with Zig 0.17.1, run once):

- Created `NSApplication`, `NSWindow`, `NSSplitView` (vertical), `NSScrollView` containing an `NSTableView`, and a second pane that is a view of a class defined in Zig.
- Defined two classes at run time with `allocateClassPair` and `addMethod`: an `NSObject` subclass used as the table's data source (`numberOfRowsInTableView:`, `tableView:objectValueForTableColumn:row:`) and an `NSView` subclass with a `drawRect:` override.
- Output: `rows_asked=2 cells_asked=3 draw_calls=1 surface_w=673`. The Zig callbacks were called by AppKit, and the Zig-defined view was drawn.
- That settles the main doubt: Zig can implement the delegate and data source classes AppKit needs, and can subclass `NSView`, which the Ghostty surface view requires.

What the probe did not test, and the next doubts:

- Protocol conformance. `NSTextInputClient` is a protocol. zig-objc exposes `Class.conformsToProtocol` and the raw runtime through `objc.c`, so `class_addProtocol` is reachable, but nothing was tried. Methods that take or return `NSRange` and `NSRect` by value need correct type encodings. `addMethod` builds the encoding from the Zig function type with `comptimeEncode`; check it for struct arguments.
- `NSOutlineView` drag and drop, inline rename and cell views, all through the runtime. Expected to work with the same mechanism, not tried.
- Event handling overrides such as `keyDown:`, `performKeyEquivalent:`, `flagsChanged:`, `viewDidChangeBackingProperties`, `setFrameSize:`. Same mechanism.

Recommendation for the sidebar: `NSOutlineView` with view-based cells, source list style. It gives native drag reorder, group items that fold, selection, accessibility and inline rename by field editor, and it avoids writing a custom list view. The Zig model is the source of truth. The outline view only renders it.

The alternative is a hand-drawn list view. It gives full control but loses accessibility and drag behaviour for free. Choose it only if the outline view's drop feedback proves too limited in Phase 2.

## 5. Architecture

### 5.1 Process model

One process, one main thread (AppKit). Libghostty runs its own IO and renderer threads internally.

- Main thread: AppKit, the model, the socket's command handlers, `ghostty_app_tick`.
- A small socket thread accepts connections and reads lines. It posts parsed commands to the main thread with `dispatch_async_f`. It never touches the model directly.
- No separate server process. The CLI is the same binary in client mode (Section 7).

### 5.2 Module layout

```
meowterm/
  build.zig, build.zig.zon
  vendor/ghostty/            libghostty-internal.a, ghostty.h (built by scripts/build-ghostty.sh)
  scripts/build-ghostty.sh
  src/
    main.zig                 entry: client mode (CLI) or app mode
    app.zig                  NSApplication setup, menu, lifecycle
    objc_util.zig            thin helpers over zig-objc: class definition, rect types, strings
    ghostty/
      c.zig                  translate-c of ghostty.h
      runtime.zig            ghostty_app_t, runtime callbacks, tick scheduling, config load
      surface_view.zig       NSView subclass: keys, IME, mouse, resize, focus
      actions.zig            action_cb dispatch: title, pwd, bell, notification, new tab
    model/
      workspace.zig          windows, tabs, groups, pane trees (pure Zig, no AppKit)
      ids.zig                stable ids
      persist.zig            session save and restore
    ui/
      window.zig             NSWindow, NSSplitView
      sidebar.zig            NSOutlineView, data source, delegate, drag and drop, rename
      pane_host.zig          lays out a pane tree of surface views
      focus.zig              the one place that changes first responder
      theme.zig              sidebar colors derived from the Ghostty theme
    config/
      meow_config.zig        MeowTerm's own file parser
      keybinds.zig           own key table
    ipc/
      server.zig             unix socket server
      protocol.zig           JSON line messages
      client.zig             CLI subcommands
  tests/
```

The `model/` directory has no AppKit or Ghostty imports. It can be unit-tested with `zig test`. This is where tab order, groups and the active tab live, and is the main defence against the sidebar bugs the reference app has.

### 5.3 Tabs and panes map to surfaces

- Window: one `NSWindow` holds one `NSSplitView`: sidebar on the left, content on the right. A window has an ordered list of items. An item is either a tab or a group of tabs.
- Tab: a pane tree. A leaf holds one `ghostty_surface_t` and its `NSView`. An inner node is a split (direction, ratio).
- Each surface has a stable id (our own `u64`), passed as `userdata` so callbacks find the tab and pane. Callbacks run on a Ghostty thread or the main thread, so they copy what they need and hop to the main thread, as the reference app does.
- Only the active tab's pane tree is attached to the window. Other tabs' views are detached but their surfaces stay alive, so shells keep running. Whether Ghostty keeps rendering a detached surface is unknown. Call `ghostty_surface_set_occlusion` (`ghostty.h:1217`) when hiding a tab. Open question Q3.
- Activity badge: set a tab's "unread activity" flag when a surface in a non-active tab gets `RING_BELL`, `DESKTOP_NOTIFICATION`, `COMMAND_FINISHED` or `PROGRESS_REPORT`. Clear it when the tab becomes active. The model owns the flag. Notification delivery uses `UNUserNotificationCenter` when the app is in the background, with the tab id in `userInfo` so a click selects the tab.
- Focus rule: the model has one `active_tab` and one `active_pane` per tab. `ui/focus.zig` is the only code allowed to call `makeFirstResponder`. Every selection change, rename end, drag end, window activation and tab close goes through `focus.restore()`, which makes the active pane's surface view first responder. This is the design answer to "focus never lost". The Phase 1 and 2 checks test it.

### 5.4 Sidebar behaviour

- Items: tab rows (icon, title, badge, close button on hover) and group rows (name, color, fold arrow, count).
- Reorder and grouping: drag within the outline view. Dropping on a group's row adds to the group, dropping between rows reorders. The drop handler only calls a model function (`move`, `group`, `ungroup`), then the view reloads from the model. The view never mutates its own state.
- Rename: double-click or a shortcut starts an inline edit. Commit and cancel both end in `focus.restore()`. An OSC-set title does not overwrite a user rename. A tab has `user_title` and `terminal_title`, and the row shows `user_title` when set.
- Close: closing the last pane closes the tab. A running process prompts according to Ghostty's `confirm-close-surface` config value, read through `ghostty_config_get`.
- Selection: the outline view's selection is derived from `active_tab`. Selection changes made by AppKit (a click) are turned into a model call and then re-applied, never trusted as truth.

## 6. Config model

Two layers.

1. Ghostty's own config: `~/.config/ghostty/config` (and the macOS Application Support path), loaded with `ghostty_config_load_default_files` plus `ghostty_config_load_recursive_files`. Themes, fonts, colors, shell integration, `keybind`, `window-padding`, clipboard options, and notification options come from here, unchanged. Edits to the file are picked up on reload (`RELOAD_CONFIG` action or our own reload command) via `ghostty_app_update_config`.
2. MeowTerm's file: `~/.config/meowterm/config`, same `key = value` syntax and `#` comments as Ghostty. A separate file is needed because Ghostty reports unknown keys as diagnostics, and writing `meowterm-*` keys into the Ghostty file would produce errors in Ghostty.app. We parse it ourselves (a small parser, about 100 lines) and reuse Ghostty's `keybind = trigger=action` syntax for our own key table.

Proposed MeowTerm keys (a starting set, to be refined in Phase 3):

| Key | Meaning | Default |
| --- | --- | --- |
| `sidebar-visible` | show the sidebar | `true` |
| `sidebar-width` | points, 160 to 360 | `220` |
| `sidebar-position` | `left` (right is out of scope) | `left` |
| `sidebar-theme` | `terminal` (derive from the Ghostty theme) or `system` | `terminal` |
| `tab-title` | `terminal`, `cwd`, `command` | `terminal` |
| `tab-numbering` | show 1 to 9 on rows | `true` |
| `tab-icon` | per-tab emoji, set from the CLI or the row menu | none |
| `tab-color` | per-tab and per-group color name | none |
| `group-colors` | list of the 8 color names | blue, teal, green, sand, orange, rose, violet, grey |
| `new-tab-position` | `end`, `after-current` | `after-current` |
| `new-tab-cwd` | `inherit`, `home` | `inherit` |
| `close-confirm` | defer to Ghostty `confirm-close-surface` or override | `ghostty` |
| `notify-sound` | name from `/System/Library/Sounds` or `none` | `Glass` |
| `notify-dock-bounce` | bounce the Dock icon in the background | `true` |
| `restore-session` | reopen tabs, groups and cwd at launch | `true` |
| `resources-dir` | override for Ghostty resources | auto |
| `keybind` | repeatable, MeowTerm actions | see below |

MeowTerm actions for `keybind`: `new_tab`, `close_tab`, `reopen_tab`, `next_tab`, `previous_tab`, `goto_tab:N`, `rename_tab`, `toggle_sidebar`, `new_group`, `move_tab_up`, `move_tab_down`, `focus_sidebar`, `focus_pane`. Pane actions (`new_split`, `goto_split`, `resize_split`, `toggle_split_zoom`) reuse Ghostty's names, handled through `NEW_SPLIT` and related actions.

Key resolution order in `performKeyEquivalent` and `keyDown`: MeowTerm table, then `ghostty_surface_key_is_binding`, then plain text. State (tab layout, group names, colors, rename titles) goes in `~/Library/Application Support/MeowTerm/session.json`, not in the config file, so the config stays hand-editable.

Open question Q2 below: Ghostty's `keybind` lines in the user's file may bind the same keys. The above order means MeowTerm's table wins. Say so in the README.

## 7. Control CLI and socket

Purpose: scripts and agents can list, create, focus and label tabs, and send text.

- Socket path: `~/Library/Application Support/MeowTerm/meowterm.sock`. The directory is mode `0700`, the socket `0600`. The server checks the peer uid with `getpeereid` and refuses others.
- Protocol: one JSON object per line, request and response, with an `id` field. Example request: `{"id":1,"cmd":"tab.new","cwd":"/tmp","title":"build"}`. Response: `{"id":1,"ok":true,"tab":"t7"}`. Errors: `{"id":1,"ok":false,"error":"no such tab"}`.
- Every shell started by MeowTerm gets `MEOWTERM_SOCKET`, `MEOWTERM_TAB` and `MEOWTERM_PANE` through `ghostty_surface_config_s.env_vars`. A script inside a tab can then run `meow tab rename "build"` against its own tab with no arguments.
- CLI: the same binary. `meowterm` opens the app, `meow <noun> <verb>` is the client. Commands:

| Command | Action |
| --- | --- |
| `meow ls [--json]` | windows, groups, tabs, active flag, badge |
| `meow tab new [--cwd D] [--title T] [-- cmd args]` | create a tab |
| `meow tab focus ID`, `close ID`, `rename ID TITLE` | |
| `meow tab move ID --to INDEX [--group G]` | reorder or regroup |
| `meow tab badge ID [--set N or --clear]` | agent-set badge |
| `meow tab icon ID EMOJI`, `meow tab color ID NAME` | |
| `meow group new NAME`, `rename`, `fold`, `delete` | |
| `meow send ID TEXT` | write text to the pane (`ghostty_surface_text`) |
| `meow notify ID MESSAGE` | raise a notification and a badge on a tab |
| `meow reload` | reload both config files |
| `meow events` | stream JSON events: tab created, closed, focused, title changed, bell, command finished |

- `meow events` is for agents that want to react to a finished command. It uses the `COMMAND_FINISHED` action.
- No remote access. Local socket only.

## 8. Customization parity with the reference app

Read from the reference app's `SettingsView.swift` (sections list at lines 9-35), `TabLooks.swift`, `TabGroups.swift`, `TabKeys.swift`, and `Appearance.swift`.

| Reference setting | In the reference app | MeowTerm |
| --- | --- | --- |
| Appearance: UI colors from any Ghostty theme | `Appearance.swift`, `GhosttyTheme` parser | Same, and the terminal uses the user's own Ghostty theme setting directly. Sidebar colors derived from the active theme (`sidebar-theme`) |
| Tabs: vertical on or off, width 160 to 360 step 10 | `VerticalTabs.key`, `widthKey` | `sidebar-visible`, `sidebar-width`. No horizontal tab strip planned. Open question Q4 |
| Tab groups: name, one of 8 colors, icon, folded flag; make by right-click or drag | `TabGroups.swift` | Same 8 colors, name, icon, fold. Drag onto a group row |
| Tab looks: emoji and color per tab, default icon per provider | `TabLooks.swift` | Per-tab emoji and color. Default icon per command name (for example `ssh`, `nvim`) as an addition, keyed by foreground process if reliably known. Otherwise dropped |
| Shortcuts: every menu shortcut remappable; close, reopen, next, previous, 1 to 9 | `TabKeys.swift`, Shortcuts section | `keybind` lines, same action set plus pane actions |
| Notifications: 10 sounds, Dock bounce | The reference app's sound settings | `notify-sound`, `notify-dock-bounce` |
| Text: code font, zoom | The reference app's code font and zoom settings | Not MeowTerm settings. Ghostty's `font-family`, `font-size` apply. Zoom via Ghostty's `increase_font_size` actions |
| Restore Defaults | Settings footer | `meow reset` and a menu item |
| Settings window | SwiftUI | Phase 5: a plain AppKit settings window that edits `~/.config/meowterm/config`. Until then, edit the file |
| Chat style, agent tabs, new chat defaults, accounts, ports, usage, auto-compact | Reference-app agent features | Out of scope. No chat view |
| Stay Awake, plan-limit and account items | Reference app | Out of scope |

The reference app stores settings in `UserDefaults`. MeowTerm uses text files so they can be versioned.

## 9. Risks and unknowns

| # | Risk or unknown | Impact | Plan |
| --- | --- | --- | --- |
| R1 | The embedding API is internal and changes without notice (`ghostty.h:1-10`) | An upgrade breaks the build or behaviour | Pin one commit, vendor the artifacts, script the build, diff `ghostty.h` and `macos/Sources/Ghostty` on each upgrade |
| R2 | Defining `NSTextInputClient` in Zig: protocol conformance, by-value `NSRange` and `NSRect` encodings | No IME, or crashes on CJK input | Phase 1 spike inside the real surface view. Fallback: a small Objective-C shim file compiled by the Zig build. That breaks the "Zig only" goal for that file, so ask first |
| R3 | The Ghostty xcframework build needs Xcode and the Metal toolchain; it was not run here | Phase 0 may take longer, or need extra tools | Phase 0 runs it once, alone |
| R4 | Linking `libghostty-internal.a` from a Zig build (C++ dependencies, frameworks such as Metal, CoreText, IOSurface, Carbon) | Link errors | Read `macos/Ghostty.xcodeproj` link list and the reference app's `Package.swift` for the framework list |
| R5 | Ghostty's `keybind` semantic: the core handles bindings inside `ghostty_surface_key` and may swallow keys we want | Wrong key precedence | Section 6 order. Test in Phase 3 |
| R6 | Detached surfaces: render cost and correctness when a tab is hidden | CPU use with many tabs | Use occlusion API. Measure in Phase 2 (only a check, not a tuning pass) |
| R7 | Mid-sized app in a language without an AppKit binding library: more manual code than Swift | Slower build, more crash risk from wrong message signatures | Keep `objc_util.zig` small, test every selector in the probe style before using it, wrap by-value structs in one place |
| R8 | Crash safety: a Zig panic inside an Objective-C callback aborts the app | Lost sessions | Persist the session every change (`persist.zig`), keep callbacks thin, never return errors across the C boundary |
| R9 | macOS minimum version and Apple silicon only | Scope | Same as the reference app: macOS 15 and arm64. Decide in Q1 |
| R10 | Signing and notarization needed for distribution and for `UNUserNotificationCenter` | Notifications do not show when unsigned | Use ad-hoc signing for local use. Revisit in Phase 5 |

Open questions for Rohit:

- Q1: Target macOS 15+ and Apple silicon only, like the reference app?
- Q2: Should MeowTerm's `keybind` table override Ghostty's `keybind` lines, or merge with Ghostty winning? Recommendation: MeowTerm wins for MeowTerm actions only.
- Q3: Is a detached tab allowed to stop rendering? Recommendation: yes, via occlusion.
- Q4: Is a horizontal tab strip ever wanted? Recommendation: no.
- Q5: If R2 forces a small Objective-C shim, is it acceptable? Recommendation: yes for that file only, after the Zig route is shown to fail.
- Q6: One window or several windows? Recommendation: support several from Phase 2, since the model is per window.

## 10. Build plan

Order matters. Each phase ends with a check that proves it. Build one thing at a time because of host memory pressure. Estimates assume one person and focused sessions, and exclude waiting on Ghostty builds.

### Phase 0: toolchain (half a day)

- Create the repo layout. Add `scripts/build-ghostty.sh`. Build the Ghostty xcframework once at the pinned commit. Vendor `libghostty-internal.a` and `ghostty.h`.
- Add translate-c of `ghostty.h` in `build.zig`. Try the "Ghostty as a dependency" route for the xcframework step and record the result.
- Check: `zig build` links a `main.zig` that calls `ghostty_init` and `ghostty_info`, and prints the Ghostty version.

### Phase 1: window, sidebar, one surface (3 to 5 days)

- NSApplication, menu bar with Quit, NSWindow, NSSplitView, sidebar with a static list, `surface_view.zig` with Metal layer ownership, resize, scale, focus, keyboard, mouse, clipboard, IME, action callbacks, wakeup tick.
- Check (all manual and recorded as screenshots plus a short log):
  1. A shell prompt appears in the surface and `ls --color` output has the user's Ghostty theme colors.
  2. `vim` and `htop` run. Resizing the window reflows them.
  3. A paste of 10 KB of text arrives intact. Copy from the terminal reaches the pasteboard.
  4. Input source switched to a Japanese or Chinese IME shows composing text and commits it.
  5. `printf '\e]9;hello\a'` raises a notification.
  6. Click the sidebar row, then type: the characters reach the shell (focus returns).

### Phase 2: tabs, groups, panes, focus rules (5 to 7 days)

- Model in `model/workspace.zig` with unit tests. Sidebar from the model. New, close, reorder by drag, rename, groups with fold and color, badge on activity. Splits through `NEW_SPLIT`. Several surfaces alive at once. `focus.zig`.
- Check:
  1. `zig test src/model/workspace.zig` passes: move, group, ungroup, close active, close last, reopen, rename vs OSC title.
  2. Manual script of 30 steps (create 5 tabs, 2 groups, drag in and out, rename while a command prints output, close the active tab, close a group) never loses typing focus. After each step, type `echo ok` and see `ok` in the active pane.
  3. Run `sleep 3; echo done; printf '\a'` in a background tab: its badge appears and clears when selected.
  4. Quit and relaunch: tabs, groups and cwd return (session restore).

### Phase 3: config and keybinds (3 to 4 days)

- Ghostty config load and live reload. MeowTerm config parser and the keys in Section 6. Key table and resolution order. Sidebar theme derived from the Ghostty theme.
- Check:
  1. Change `theme` in `~/.config/ghostty/config`, run `meow reload` (stub if Phase 4 is not done, otherwise menu Reload): terminal and sidebar colors change with no restart.
  2. A bad line in each file shows a diagnostic in a log, and the app keeps running.
  3. Rebind `new_tab` to another key: old key stops, new key works. A Ghostty-bound key not in the MeowTerm table still works.

### Phase 4: CLI and socket (3 to 4 days)

- Socket server, protocol, the `meow` client, environment variables for each shell, `meow events`.
- Check:
  1. From a tab: `meow tab rename "build"` renames that tab. `meow ls --json` lists it.
  2. A script runs `meow tab new -- sleep 5` ten times: ten tabs, no focus change unless asked.
  3. `meow events` prints a `command_finished` event when `sleep 2` ends in another tab.
  4. A second user account (or `sudo -u`) cannot connect to the socket.

### Phase 5: polish (open ended, start with 1 week)

- Settings window, `meow reset`, notification click selects the tab, app icon, menu items, signing, a DMG script, accessibility labels on sidebar rows, crash-safe persist, crash log.
- Check: a one-week daily-use trial with a list of bugs in `docs/BUGS.md`. Exit when a full week passes with no focus loss and no lost tab.

## 11. Not done in this spike

- No Ghostty or MeowTerm build was run. Only the probe was built and run.
- IME, drag-and-drop in an outline view and `NSOutlineView` from Zig were not tried.
- The reference app's keyboard shortcut list was read only for the tab actions (`TabKeys.swift`), not for the full menu.
- The reference app is a signed app in `/Applications`. Only its source tree was read, not the binary.
- Config key names in Section 6 are proposals, not checked against any user data.
