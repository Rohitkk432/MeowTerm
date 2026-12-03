# Fix round J report

Date: 2026-12-02. Nothing committed. Built with `zig build` (exit 0) and `zig build test`: 391 of 391 passed.
The app was not launched, no screenshots, no fake input, no Claude or Kiro session started.

## 1. "Claude Code was not found"

**Cause.** `installedWorker` (`src/agent/manager.zig`) ran `command -v claude` through `$SHELL -lc`. That is a login shell that is not interactive, so `~/.zshrc` never loaded. nvm puts `~/.nvm/versions/node/v22.23.2/bin` on PATH from `.zshrc`, and an app started from Finder has a bare PATH. The check said "no", and `agentbar.zig:383` showed the alert and refused to launch.
Kore does it differently (`Sources/KoreCore/CLIExecutable.swift`, `loginShellPATH`): `$SHELL -ilc 'printf MARK%sMARK "$PATH"'`, a 5 to 10 s kill timer, stdin from /dev/null, the PATH read between markers.

**Launch path.** `manager.launch` types the command into the tab's own interactive shell, so it already found `claude`. Only the pre-check was wrong.

**Changes.**

| File | Change |
|---|---|
| `src/agent/control.zig` | New `path_marker`, `markedPath` (PATH between two markers, ignores rc-file banners, null on a partial answer) and `pathHas` (executable in a `:` list, with an injected probe). 2 new tests. |
| `src/agent/manager.zig` | `readLoginPath`: `perl alarm 10` plus `$SHELL -ilc`, `</dev/null`, result kept in a static buffer behind an atomic length. |
| `src/agent/manager.zig` | `cliExists`: shell PATH, then the app's PATH, then usual installer folders (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.claude/local`, `~/.bun/bin`, `~/.npm-global/bin`, `~/.volta/bin`, `~/.kiro/bin`), then each `~/.nvm/versions/node/*/bin`. |
| `src/agent/manager.zig` | `installedWorker`: when the shell never answered (timeout, broken rc file) both CLIs count as installed, so a failed check never blocks a launch that would work. |
| `src/agent/manager.zig` | `installed()` re-probes the folders (a few `access` calls) while its flag says no, so a CLI installed after start-up counts at once. |
| `src/agent/manager.zig` | `shellLine` (Kiro model list, Kiro session list) now exports the resolved login PATH first, so `kiro-cli` is found too. |

I ran the same command by hand: `perl -e 'alarm 10; exec @ARGV' /bin/zsh -ilc 'printf "__MT_PATH__%s__MT_PATH__" "$PATH"' </dev/null` prints the marked PATH including the nvm folder.

## 2. History empty

**What I checked.** The parsers work on the real data: 78 Claude transcripts in 9 project folders (63 have a usable title by my read of the same head and tail rule), 3,476 Kiro `session.json` files (190 workflow sessions are skipped on purpose, none fail to parse). The path (`~/.claude/projects`, `~/.kiro/sessions/<hash>/sess_*/session.json`) matches.

**Causes found.**

1. The scan only ran when the History panel opened, and then the list showed "Loading…" or "No chats yet" until the thread finished.
2. The default scope is "This folder" (`history_scope = folder`), an exact match of the window's folder against each session's `cwd`. A window in a folder with no sessions (for example `~/Desktop/MeowTerm`) shows nothing and looks like lost history.
3. The Kiro list command ran through the same non-interactive shell as item 1, so it also failed (the file scan covered for it).
4. Kore import: only a manual button, and it ran with an empty session list (providers guessed from the id shape).

**Changes.**

| File | Change |
|---|---|
| `src/agent/manager.zig` | `installedDone` starts `refreshListing()`, so the first scan runs at launch, after the PATH is known. |
| `src/agent/manager.zig` | `autoImportKore`: runs once, from `listingDone` after the first scan (so ids match their provider). Marker file `~/Library/Application Support/MeowTerm/kore-import-done`. Not marked when Kore left no data. Only reads Kore's files. Settings, Agents, Import from Kore still works. |
| `src/ui/historyui.zig` | `widenIfEmpty`: if "This folder" has no chats while sessions exist, the panel switches itself to "All folders" once (not while searching, not in Archived or Deleted). The chip still toggles back. |

## 3. Dialog and overlay polish

Kore shows alerts as macOS alerts (`NSAlert`, SwiftUI `.alert`) and styles its own buttons with `SubtleButtonStyle` (padding 6 x 12, 13 pt medium, `Radius.control` 8, surface fill, border; small and prominent: accent at 14 percent, line at 60 percent, danger the same in red) and `FieldWell` (chip radius 7, background fill, accent line while focused). The dialog now follows those.

New token block `look.dialog` in `src/look.zig`; `overlay_layout.zig` and `overlay.zig` read it.

| Item | Before | After |
|---|---|---|
| Card padding | 10 | 20 |
| Default width | 400 | 380 (520 with a list, unchanged) |
| Title | 13 medium | 13 semibold |
| Title to body | 8 | 6 |
| Gap between body, list, field, check box | 8 | 12 |
| Last block to buttons | 8 | 18 |
| Button placement | first button flush left, the rest right (an alert's single OK sat at the left) | all buttons at the trailing edge, in order |
| Button gap | 8 | 8 (token `button_gap`) |
| Button width | text + 24 | text + 32, minimum 72 |
| Button font | 12 medium | 13 medium |
| Button fill, normal | raised surface | surface, hover surface_hover, border 9 percent (22 percent hover) |
| Button fill, default | raised surface, accent line | accent at 14 percent (24 hover), accent line, accent text |
| Button fill, danger | raised surface, red text | red at 14 percent (24 hover), red line, red text |
| Confirm default | Cancel | the action (Return confirms); a danger action leaves Return on Cancel |
| Text field | 28 high, text flush to the left edge, 13 pt | 24 high, 8 inset, 12 pt, chip radius, accent line |
| List well radius | 8 | 7 (chip) |
| History delete dialogs | Cancel drawn as the default (accented) | Cancel drawn as a normal button |

Other sweeps (all through `look.zig`):

| File | Before | After |
|---|---|---|
| `src/ui/agentbar.zig` | literals `z(24)`, `z(110)`, `z(13)`, `z(14)`, `z(28)` | `look.agent_bar.control_h`, `launch_menu_w`, `mark`, `mark_x`, `label_x` (same values) |
| `src/ui/sidebar.zig` inline rename | font literal 13 | `look.font.body` (same value) |

Menu, tooltip and popover chrome already used Kore's tokens (radius 12 panel, 28 pt rows, 7 pt chip tooltip), so they are unchanged.

## Test counts

`zig build test`: 391 of 391 passed. New or changed tests: `markedPath`, `pathHas`, trailing `buttonRow` with minimum width.

## Left open

- The wider sweep of settings pages, history window, welcome and find bar found no mixed font sizes in the code (they already read `look.font.*`). I did not see them drawn, so spacing there is unchecked by eye.
- The Kore import runs once per machine; delete `kore-import-done` to run it again.
- Kiro's `--list-sessions` can be slow with 3,476 sessions; the file scan still runs first and the CLI list only refines titles.
- `rm -r` is blocked, nothing to clean. My build log was deleted.

## Manual checklist

1. Quit and open MeowTerm from Finder. Click the Claude button in an agent tab. It should launch, with no "Not installed" alert.
2. Open History. Chats from Claude and Kiro should list within a few seconds, from any folder.
3. In a folder with no chats, History should show all folders and the chip should read "All folders".
4. Check that stars, names and archive from Kore appear (first launch only).
5. Open any dialog (Settings, Agents, Import from Kore): buttons at the right, default one tinted, title bold, even padding.
6. Rename a group and a file: the field should have an inset and the accent outline.
7. Delete a history entry: Return should land on Cancel, the red button is a normal click.
