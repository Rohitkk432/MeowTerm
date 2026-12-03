# MeowTerm Phase 0 and Phase 1 report

Date: 2026-12-01. Machine: macOS, arm64, Zig 0.17.1, Ghostty pinned at `7c727a2563c0f343ba6fc9a026b9cd73ba69d9f3`.
Project: `<repo>` (moved from `<old-location>` with `mv`; `git init` done, nothing committed).

## Summary

| Check | Result |
| --- | --- |
| P0 repo layout, pinned build script, vendored library and header | Pass |
| P0 translate-c of `ghostty.h` in `build.zig` | Pass |
| P0 "Ghostty as a dependency" route | Tried, not usable; vendoring kept |
| P0 `zig build` links and prints the Ghostty version | Pass |
| P1.1 shell prompt, `ls --color` in the user's theme colors | Pass |
| P1.1 (added) sidebar background and text match the theme | Pass |
| P1.2 `vim` and `htop` run and reflow on resize | Pass for `vim` and `top`; `htop` is not installed |
| P1.3 10 KB paste arrives intact; copy reaches the pasteboard | Pass |
| P1.4 Japanese or Chinese IME | Dropped (English-only scope) |
| P1.5 `printf '\e]9;hello\a'` raises a notification | Fail: macOS refuses authorization; MeowTerm side works |
| P1.6 click a sidebar row, then type: the text reaches the shell | Pass |
| Added: surfaces stay in one container, hidden plus occlusion, focus only through `focus.zig` (B1, B2) | Pass (structure, one surface) |
| Added: key order MeowTerm table, then Ghostty binding, then text (K2, B11) | Pass |
| Added: `zig build` makes an ad-hoc signed `MeowTerm.app` (N4) | Pass; the banner still needs the macOS permission |

## How the Phase 1 checks were run

`sh scripts/phase1-check.sh` does the whole run:

1. `zig build`, which also produces the ad-hoc signed `zig-out/MeowTerm.app`.
2. Writes a 10241-byte paste source and sets the user default `dev.rohit.meowterm MeowTermSelftest`. It deletes the default again on exit.
3. Starts the app with `open -n zig-out/MeowTerm.app`.
4. The app runs the steps in `src/selftest.zig`. It types by sending synthetic `NSEvent` key events through the window, so `keyDown`, `interpretKeyEvents` and `ghostty_surface_key` run as they do for real typing. Cmd shortcuts go through `NSApp sendEvent:`, which is the path a real keystroke takes through `performKeyEquivalent:` and the menu. The sidebar click is a synthetic mouseDown and mouseUp on row 1.
5. For each screenshot, the app writes a request file, and the script runs `screencapture -l <window>`.
6. The script compares the output files and writes `docs/evidence/phase1-results.txt`. The app log is `docs/evidence/phase1-app.log`.

Three things in this environment shaped that design:

- **Launch through `open`.** Ghostty on macOS always starts the shell through setuid `/usr/bin/login` (`src/termio/Exec.zig:1933` in the Ghostty clone). The agent sandbox cannot exec it: a direct start showed "exec syscall failed with unexpected error: EPERM". Through LaunchServices, the shell starts normally ("Last login ... on ttys005").
- **User default as the trigger.** `open` from the sandbox dropped `--args` and `--env`. The user default works, and so do `--selftest <dir>` and `MEOWTERM_SELFTEST` for direct runs. With none of them set, the selftest code does nothing.
- **Shared folder outside `~/Desktop`.** That folder is `~/Developer/tmp/meowterm-selftest`. A LaunchServices-started app needs a TCC grant to write under `~/Desktop`, and its writes there failed silently.

All results below come from the last full run, which finished at 16:29 with the app active.

## Phase 0

### P0 layout, build script, vendoring: Pass
- Layout follows DESIGN 5.2: `src/{main,app,objc_util,notify,selftest}.zig`, `src/ghostty/{runtime,surface_view,actions}.zig`, `src/ui/{window,sidebar,theme,focus,keys,tests}.zig`, `scripts/`, `vendor/ghostty/`, `docs/`.
- `scripts/build-ghostty.sh` pins `7c727a2563c0f343ba6fc9a026b9cd73ba69d9f3`. It checks that the clone at `<scratch>/ghostty-ref` is on that commit (override with `GHOSTTY_SRC`). It then builds with `-Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast` and copies the library and header.
- Vendored: `vendor/ghostty/libghostty-internal.a` (150805000 bytes), `vendor/ghostty/ghostty.h` (40409 bytes), `vendor/ghostty/PIN`. The build took about 4 minutes. Its log line is in `docs/evidence/ghostty-build.log`.
- After the move, the default source path in `build-ghostty.sh` was changed to the absolute `<scratch>/ghostty-ref`. No other file pointed at the old location; `build.zig` uses only relative paths.

### P0 translate-c: Pass
`build.zig` uses `b.addTranslateC` on `vendor/ghostty/ghostty.h` and imports the result as module `ghostty_c`.

### P0 Ghostty as a dependency: tried, not usable
The probe is at `<scratch>/meowterm-dep-probe`. Its `build.zig.zon` points at `../ghostty-ref`, and its `build.zig` calls `b.dependency("ghostty", .{ .@"emit-xcframework" = true, ... })`, then installs `g.path("macos/GhosttyKit.xcframework/macos-arm64/libghostty-internal.a")`.
- The dependency's install step put only the libghostty-vt headers (`zig-out/include/ghostty/vt/*.h`) into the probe's prefix.
- The xcframework is a file in the Ghostty source tree, not a LazyPath that the build produces. The probe found the library only because `build-ghostty.sh` had already built it there.
- The probe also fetched 25 packages into its own `zig-pkg/`.

Result: the dependency route does not regenerate the xcframework for a dependent project, so MeowTerm keeps the vendored library and the pinned script.

### P0 version print: Pass
```
$ zig build && ./zig-out/bin/meowterm --version
ghostty 1.4.1-main+7c727a2 build_mode=2
```
This was rerun from `<repo>` after the move.

## Phase 1

### P1.1 prompt and theme colors: Pass
- Config: `ghostty_config_load_default_files`, `ghostty_config_load_recursive_files`, then finalize. The log shows `config loaded, 0 diagnostics`. The user's config is `~/Library/Application Support/com.mitchellh.ghostty/config.ghostty` with `theme = violet-reverie`, which comes from `~/.config/ghostty/themes/violet-reverie`.
- `docs/evidence/p1-1-prompt.png` shows the login shell prompt. The `set_title` and `pwd` actions update the window title to `~`.
- `docs/evidence/p1-1-ls-color.png` shows `ls --color=always -la /Applications/Ghostty.app/Contents /etc`. Sampled pixels match the theme: the `Frameworks` directory name is #7f85e3 against palette 12 #8485e1, and the `/etc` symlink is #bb6dde against palette 5 #b94ade. Ghostty's default palette has no such violet-blue.

### P1.1 (added, A5) sidebar colors from the Ghostty config: Pass
- `src/ui/theme.zig` ports Kore's formulas (`Appearance.swift:52-98`): surface 5%, hover 9%, raised 14% toward the foreground, secondary from 62% to contrast 4.5, tertiary from 50% to 4.0, danger ANSI 1, accent ANSI 12, light when luminance is above 0.5. The role and group colors (A6) are Phase 3 and were not ported.
- The inputs come from `ghostty_config_get` for `background`, `foreground` and `palette` (`runtime.themePalette`), with no theme-file parser.
- The selected row uses `surface_raised`, drawn in `tableView:willDisplayCell:...`, and the system highlight is off.
- The log shows `theme: sidebar background #120e1c text #d5cee6 selected #2d2938`. The theme file has `background = #120e1c` and `foreground = #d5cee6`.
- On screen (`p1-1-prompt.png`), the sidebar background is #151123 and the terminal background is #151123. The sidebar text is #ddd7ea and the terminal foreground text is #dcd7e9. Both sides go through the same capture color conversion, so they match each other, not the raw hex values. An offscreen render of the sidebar alone gives the same shift (#151224).
- `zig build test` runs the unit tests in `theme.zig` and `keys.zig`; all 3 pass. One test pins the violet-reverie results, including raised #2d2938 and accent #8485e1.

### P1.2 vim and htop with resize: Pass (vim and top), htop not run
- `htop` is not installed (`which htop` finds nothing), and installing it was outside this item. `top -o cpu -s 1` stands in for it.
- `p1-2-vim.png` is at 1100x728: 41 file rows plus the status line, and the long lines fit.
- `p1-2-vim-resized.png` is at 760x460: 21 rows, with lines 4, 5 and 14 wrapped at the new width.
- `p1-2-top.png` and `p1-2-top-resized.png` show `top` redrawing its columns at both sizes.
- Size handling: `setFrameSize:` and `viewDidChangeBackingProperties` send backing pixels (`convertRectToBacking:`) to `ghostty_surface_set_size` and set the content scale. `MEOWTERM_LOG_SIZE=1` logs each size.
- Side finding, now fixed: the sidebar used to narrow from 220 pt to about 150 pt on resize. `splitView:shouldAdjustSizeOfSubview:` now keeps it at 220 pt.

### P1.3 paste and copy: Pass
- The paste source is 129 numbered lines, 10241 bytes, with the symbols `~!@#$%^&*()`. The test runs `cat > paste-dst.txt`, then Cmd+V, then Ctrl+D. Result: `paste: src 10241 bytes, dst 10241 bytes` and `paste: identical` (`cmp`).
- Cmd+V went through the MeowTerm table (log: `keys: paste from the MeowTerm table`), then `paste_from_clipboard`, then `read_clipboard_cb`, then `ghostty_surface_complete_clipboard_request`.
- Copy: the test runs `echo COPY-MARKER-4242`, then Cmd+A (Ghostty binding `select_all`), then Cmd+C (MeowTerm table, `copy_to_clipboard`). The log shows `clipboard write 2916 bytes`. The pasteboard text contains `COPY-MARKER-4242`, and `p1-3-copy.png` shows the screen at that point.
- The user's `copy-on-select = clipboard` also writes the pasteboard on select, so the copy step is covered twice.
- The first attempt used `stty -icanon` around `cat`. That made Ctrl+D a plain character, so later commands went into the file. The fault was in the test, not the app, and canonical mode is now used.

### P1.4 IME composing: not done (English-only scope)
Rohit types English only, so this check was dropped and the Objective-C shim question does not apply. Normal typing goes through `keyDown`, `interpretKeyEvents`, then `insertText:replacementRange:`, then `ghostty_surface_key` with text. The basic `NSTextInputClient` methods from the Ghostty and Kore port are in `surface_view.zig`, but marked text is untested. Option-key accents (dead keys) and the emoji picker are also not done or checked, for the same English-only scope.

### P1.5 OSC 9 notification: Fail (macOS permission)
- MeowTerm side, working: `printf '\e]9;hello from MeowTerm\a'` produced `action desktop_notification title= body=hello from MeowTerm`, and then `notification posted` (a `UNNotificationRequest` was added).
- Failure: `requestAuthorizationWithOptions` returns `granted=false error UNErrorDomain 1: Notifications are not allowed for this application`. No banner showed in `p1-5-notify-banner.png` (top right of the main display) or in `p1-5-notify.png`.
- The bundle is valid: `codesign -dv zig-out/MeowTerm.app` shows `Identifier=dev.rohit.meowterm`, `Signature=adhoc`, and `zig build` now produces it (N4).
- Likely cause: the first authorization request came from a run started directly from the sandboxed shell, and macOS recorded a denial for the bundle id. The notification database (`~/Library/Group Containers/group.com.apple.usernoted`) is not readable from the sandbox ("Operation not permitted"), so this was not confirmed.
- Needs Rohit: open System Settings, then Notifications, then MeowTerm, and allow notifications. If MeowTerm is not listed, launch `zig-out/MeowTerm.app` from Finder once and accept the prompt. Then rerun `sh scripts/phase1-check.sh`.

### P1.6 sidebar click then type: Pass
- Row 1 ("Build") was clicked with a synthetic mouseDown and mouseUp. The log shows `active=true key=true selected=1 first responder=MTSurfaceView`.
- The typed line `echo focus-ok > "$MEOWTERM_SELFTEST/focus.txt"; echo typed after sidebar click` ran, and `focus.txt` holds `focus-ok`. `p1-6-focus.png` shows the line and its output, with "Build" selected in the theme's raised color.
- An earlier run with MeowTerm in the background showed `selected=0`: AppKit treats a click on an inactive window as the click that brings it forward. Typing still reached the shell. The selftest now brings the app forward first, as a real user click would.

### Added (B1, B2): container, occlusion, focus: Pass (structure)
- `window.zig` keeps every surface view as a subview of one container `NSView` (autoresizing) for the surface's whole life. `show(surface)` hides the others with `setHidden:` plus `ghostty_surface_set_occlusion(false)` and shows the chosen one. `viewDidMoveToWindow` takes hidden into account.
- `src/ui/focus.zig` is the only caller of `makeFirstResponder:` (`grep -rn makeFirstResponder src` finds only that file). The sidebar selection callback and the surface's `mouseDown` both go through it.
- The table has `refusesFirstResponder = true`.
- Log: `first responder=MTSurfaceView hidden=false superview=NSView superview in split=true table refuses first responder=true`.
- With one surface, switching between surfaces was not exercised; that is Phase 2.

### Added (K2, B11): key order: Pass
- `src/ui/keys.zig` holds the 3-entry table: Cmd+Q quit, Cmd+C copy, Cmd+V paste. It has a unit test.
- `performKeyEquivalent:` on the surface (when it is first responder) checks the table, then `ghostty_surface_key_is_binding`, which hands the key to `keyDown` so Ghostty performs it. Otherwise it returns false so the menu or text path runs. `keyDown:` checks the table first too.
- Log from the run: Cmd+V and Cmd+C came `from the MeowTerm table`. Cmd+A and Cmd+K came through `Ghostty binding (flags=1)` and `(flags=9)`.
- `p1-k2-after-cmd-k.png` shows the screen cleared by Ghostty's `clear_screen` after `echo before-cmd-k`. Cmd+K is not in the MeowTerm table, so this confirms the fall-through order.

### Added (N4): signed bundle in the build: Pass
`build.zig` runs `scripts/bundle.sh <fresh binary>` as part of the install step, so `zig build` writes `zig-out/MeowTerm.app` with `Info.plist` (bundle id `dev.rohit.meowterm`, LSMinimumSystemVersion 15.0) and an ad-hoc signature. The banner result is under P1.5.

## Other changes made during the checks
- Launch crash fixed: the sidebar selected its first row while being built, and the selection callback called focus on a surface that did not exist yet, so the process exited with status 1. `window.zig` now guards that call.
- Removed the per-keystroke `insertText` and `setMarkedText` logs, which would have written typed text, including passwords, to stderr.

## Not checked, and why
- `htop`: not installed (see P1.2).
- IME, Option-key accents, emoji picker: English-only scope (see P1.4).
- The notification banner: blocked on the macOS permission (see P1.5).
- Real hardware keystrokes and clicks: all input was synthetic `NSEvent`s through AppKit's normal dispatch. Driving the real keyboard needs Accessibility permission; `osascript` with System Events hung waiting for it.
- A 1x external display: the 1920x1080 display is attached, but the window was not moved there.
- Multiple surfaces, tab switching and occlusion with more than one surface: Phase 2.

## Leftovers for Rohit (rm -r is blocked on this host)
- `<old-location>`: empty after the `mv`. Remove with `rmdir <old-location>`.
- `<scratch>/meowterm-dep-probe`: the dependency-route probe, with its own `zig-pkg` and `.zig-cache`.
- `<scratch>/meowterm-selftest`, `<scratch>/mt-tools` (window id and pixel helpers), `<scratch>/full.png`, `<scratch>/win.png`, `<scratch>/paste-src.txt`.
- The Ghostty build's intermediate output, `<scratch>/ghostty-ref/.zig-cache`, is 985 MB, under the 2 GB threshold, so it was kept. The built xcframework in the clone is 144 MB.

## Git
- `git init` done in `<repo>`, with no commits.
- `.gitignore` covers `.zig-cache/`, `zig-out/`, `zig-pkg/`, `vendor/ghostty/*.a`, `*.app/` and `.DS_Store`.
- `docs/evidence/` is 3.4 MB, so it is left tracked.
