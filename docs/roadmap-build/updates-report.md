# Updates: downloads indicator, auto-updater, quit confirmation

Status: code written; `zig build` passes. Not run: `zig build test`, E2E, the app, screenshots. No commit, no push, no release. `/Applications/MeowTerm.app` was not touched.
The test blocks of the five new pure modules were compiled with `zig test --test-no-exec` (no execution) to catch compile errors.

## 1. What was built, and where

| Piece | File | Notes |
|---|---|---|
| Semver | `src/model/semver.zig` | Parse and order (`v` prefix, pre-releases, build metadata). Unit tests. |
| Signature rules | `src/model/updsig.zig` | Signed message is `meowterm-update-v1\n<version>\n<sha256 hex>\n`, so a signature cannot be replayed under another version. Ed25519 via `std.crypto.sign.Ed25519`. Checksum-asset parser. Unit tests. |
| Download model | `src/model/download.zig` | Queue, bytes done/total, smoothed speed, ETA, states `queued, downloading, verifying, done, failed, cancelled`, retry, cancel, prune, text helpers. Unit tests. |
| Release logic | `src/model/update.zig` | GitHub release JSON parse (object or array, drafts and pre-releases handled), asset pinning to the release's own download path, due-time, back-off (403/429, Retry-After, reset header), saved state, staging paths, the swap shell step, release-notes cleanup. Unit tests. |
| Download engine | `src/app/downloader.zig` | One `curl` per transfer on a worker thread (https only for updates, redirects capped, size and time caps, stall limit). Progress is read on the main thread from the part file and `Content-Length`. Two transfers at once, the rest queue. |
| Updater | `src/app/updater.zig` | Check, download through the manager, SHA-256 and signature check, mount, copy, verify, stage, swap at quit. |
| Public key | `src/app/update_pubkey.zig` | Empty until `scripts/gen-update-key.sh` runs. |
| Indicator and list | `src/ui/downloads_ui.zig` | Pill at the bottom left of each window (ring plus count; ring only when the sidebar is collapsed). Click opens the Tuxedo modal listing every item: name, size, bar, speed, ETA, state, Cancel / Retry / Dismiss. Hidden when idle. Also shown (with a dot) while an update is staged and waiting for a restart. |
| Update windows | `src/ui/update_ui.zig` | Banner ("MeowTerm X is ready", Restart Now / Later; "available" and problem variants), update modal with release notes (scrollable) and state buttons, Restart question naming working agents. |
| Settings | `src/model/settings.zig`, `src/ui/settings.zig`, `src/app/config.zig` | New page **Updates**: Mode (Automatic / Manual / Off), Check every (1h, 6h, 12h, 24h; default 6), Include pre-releases (off), Check Now, plus current version, last check, status. Keys `update-mode`, `update-interval`, `update-prereleases`. |
| Menu and palette | `src/ui/keys.zig`, `src/ui/palette.zig`, `src/app/app.zig`, `src/ui/commands.zig` | MeowTerm menu "Check for Updates…" and palette command "Check for Updates". |
| Group icons | `src/ui/groupimage.zig` | The image-from-URL fetch now goes through the download manager (same limits: http or https, 15 s, 5 MiB). |
| Signing tool | `scripts/update_sign.zig` (built by `zig build` as `zig-out/bin/meowterm-update-sign`), `scripts/gen-update-key.sh`, `scripts/release.sh` | See section 3. |
| Quit confirmation | `src/model/quitconfirm.zig`, `src/app/app.zig` | See section 6. |

## 2. Download audit

| # | What | Where | How | Through the manager |
|---|---|---|---|---|
| 1 | Update disk image `MeowTerm-<v>.dmg` | `updater.zig` | curl, https only, 400 MB cap, 30 min | Yes (`owner = update`) |
| 2 | Release checksum `.dmg.sha256` and signature `.dmg.sig` | `updater.zig` | curl, https, 8 KB cap, read during the check | No: a few bytes, part of the check |
| 3 | Release list from `api.github.com` | `updater.zig` | curl, https, 2 MB cap | No: metadata, not a file |
| 4 | Group icon image from a link | `groupimage.zig` | curl, http or https, 5 MiB, 15 s | Yes (`owner = group_icon`) |
| 5 | Pull request number on tab rows (`tab-git-pr`, off by default) | `agent/gitwatch.zig` | runs the user's `gh`; MeowTerm opens no connection itself | No |
| 6 | Claude and Kiro CLIs | `agent/*` | Detected only (PATH, nvm). Never downloaded or installed. | n/a |

Nothing else fetches at run time: no remote scripts, fonts, telemetry or crash upload were found (searched `src/` for URLs, `curl`, `NSURLSession`, `std.http`). Links the user clicks open in the browser.

## 3. Key setup (Rohit, once)

1. `scripts/gen-update-key.sh` creates `~/.config/meowterm-release/ed25519.key` (mode 600, directory 700), prints only the public key, and writes it into `src/app/update_pubkey.zig`. It refuses to overwrite a key, and refuses a path inside the repository. `.gitignore` excludes `*.key`, `meowterm-release/`, `ed25519*`.
2. Back the key file up (password manager or encrypted disk). Losing it means every installed copy needs a hand install of a build with a new key.
3. Commit `src/app/update_pubkey.zig` (public, safe).
4. The first updater-capable version must be installed by hand. 0.2.0 has no key and no updater. Whoever has 0.2.0 installs the next release from the DMG once; after that updates are automatic.

## 4. Publishing an update

1. Bump `.version` in `build.zig.zon`, update `CHANGELOG.md`.
2. `scripts/release.sh`. It builds, checks that the key matches the embedded public key (stops otherwise), makes `dist/MeowTerm-<v>.dmg`, `.dmg.sha256` and `.dmg.sig`.
3. Create the GitHub release with tag `v<version>` and upload all three files. The release body is shown as release notes in the app. Mark a beta as pre-release.
4. The asset names must be exactly `MeowTerm-<v>.dmg`, `MeowTerm-<v>.dmg.sha256`, `MeowTerm-<v>.dmg.sig`. A release missing any of them is shown as "cannot be installed by the app" with the reason.

## 5. How an update installs

1. Check (launch plus 20 s, then every interval via a 5-minute heartbeat, menu, palette, Check Now). GitHub 403/429 or a rate-limit header backs off (Retry-After, else 15 min doubling to 6 h). Offline: failure message, same back-off.
2. Newer version (semver, pre-releases only when enabled): checksum and signature files are read.
3. Automatic: the DMG downloads at once. Manual: banner "available", Details, Download and Install.
4. Verify, in order: file size, SHA-256 against the checksum asset, Ed25519 signature over version plus SHA-256 with the built-in key. Any failure deletes the file and shows why ("the checksum does not match", "the signature does not match the update key").
5. Mount with `hdiutil attach -nobrowse -readonly -mountpoint <support>/Updates/mnt`, copy with `ditto` to `<bundle folder>/.MeowTerm-update/MeowTerm.app`, detach, then `codesign --verify --deep --strict`, version and bundle identifier match, and only then `xattr -dr com.apple.quarantine` on the staged copy.
6. Banner "MeowTerm X is ready": Restart Now or Later. Later installs when the app quits.
7. After the app exits, a background `sh` waits for the process, renames the old bundle aside, renames the staged one in, runs `codesign --verify`; on any failure it restores the old bundle and writes `Updates/result.txt` (read at next launch and shown in a banner). Only the old app bundle is removed. User data lives outside the bundle and is never touched.
8. The bundle may live outside `/Applications`. If its folder is not writable, the update is not attempted: the modal says so and offers "Open Release Page" (manual install).

## 6. Quit confirmation (added)

| Item | Detail |
|---|---|
| Behaviour | Cmd+Q, MeowTerm > Quit, and the Dock menu Quit all arrive at `applicationShouldTerminate`. With the setting on, MeowTerm's own dialog (the overlay kit `dialog`, same look as the other confirms) opens first: title "Quit MeowTerm?", body names running agent tabs, terminals with a live process, and unsaved files; buttons Cancel and Quit (default); checkbox "Don't ask again". |
| Order | Quit question, then the existing Save prompts (`files.guardQuit`, `quit_ok` unchanged), then the quit. Answering the question once is remembered through the Save prompts, so it is not asked twice. |
| Setting | Settings > General > Closing > "Confirm before quitting" (`quit-confirm`, default on). "Don't ask again" writes `quit-confirm = false`. With the setting off, the older busy-only question ("An agent is working…") still applies as before. |
| Update restart | Restart Now in the banner counts as the confirmation (it already names working agents) and skips the quit question. Later (install on quit) goes through the normal quit question. |
| Logic and test | `src/model/quitconfirm.zig`: `needed()` (on: asked; off: skipped; after update confirm or after the question: not asked again) and `body()`; three test blocks, compiled but not run. |

## 7. Security notes

- The `.sha256` asset comes from the same place as the DMG, so it proves only that the file is whole. The signature, made with a key that never leaves Rohit's Mac, is what proves origin. The signed text includes the version, so an old signed DMG cannot be offered as a newer version.
- Asset URLs must be under `https://github.com/Rohitkk432/MeowTerm/releases/download/<tag>/` and end in the asset name; curl is limited to https for updates, with redirects capped.
- A build without a public key refuses every update (message explains it).
- The private key is read only from its file by the signing tool. It is never printed, never passed on a command line, never in the repository.
- Paths given to shell steps are quoted; the swap step refuses paths with newlines or quotes it cannot quote.

## 8. Limits

- Not notarised, ad-hoc signed. The staged copy is checked with `codesign --verify` only (no Developer ID, no `spctl`). A notarised build should add `spctl --assess` in `updater.zig`.
- First install of an updater-capable version is by hand.
- A retried download starts over (no resume).
- The pill sits over the foot of the sidebar list; with a very full list it covers the bottom rows' edge.
- With vertical tabs off the pill floats at the window's bottom left over the terminal card.
- Banner is shown in the front window only; the indicator is in every window.
- Release notes are shown as plain text (Markdown marks stripped), not rendered.
- Cancelling a Restart that waits on a Save prompt: the relaunch flag expires after 2 minutes.
- Updates are disabled in test-mode builds and in check runs with a config override.

## 9. Hand-check list (Rohit)

1. `zig build`, open the new app. Settings now has an **Updates** page; Current version shows 0.2.0 (or the bumped one).
2. Updates > Check Now with no key: expect a clear message that this build has no update key only when a newer release exists; with none, "MeowTerm … is the latest version".
3. Run `scripts/gen-update-key.sh`; confirm the key file exists with mode 600 and `git status` shows only `src/app/update_pubkey.zig` changed.
4. Cut a test release (a pre-release `v0.2.1-test`, with Include pre-releases on) using `scripts/release.sh` and upload the three files. Install the key-bearing build by hand first.
5. Automatic mode: bottom-left pill appears with a ring and "1 download"; click it: list shows name, size, bar, speed, Cancel. Cancel, then Retry.
6. After the download: banner "MeowTerm X is ready" with Restart Now and Later. A dot shows on the pill.
7. Restart Now with a Claude or Kiro agent working: a question names the agent. Confirm: MeowTerm quits and reopens as the new version; Updates page shows the new version.
8. Later, then Cmd+Q: the Quit question appears; Quit installs the update without reopening.
9. Tamper test: upload a release whose `.sig` is from another key (or edit a byte of the DMG after signing): the app refuses and says why; nothing is installed.
10. Put a copy of the app in a read-only folder: the update offers "Open Release Page" instead of installing.
11. Manual mode: only a banner "available"; Details shows release notes and scrolls.
12. Turn Wi-Fi off, Check Now: "No connection to GitHub", no crash.
13. Two windows open: the pill appears in both; the banner in the front one.
14. Group icon: Image link Fetch still sets the icon; the pill flashes "1 download" while it runs.
15. **Quit confirmation:** Cmd+Q shows "Quit MeowTerm?" with counts of agent tabs, live terminals and unsaved files, in the Tuxedo dialog. Cancel keeps the app. With an unsaved file: Quit, then the Save prompt appears (once). Tick "Don't ask again", Quit: next Cmd+Q quits at once, and Settings > General > Closing > Confirm before quitting is off. Dock menu Quit shows the same question when the setting is on.

## 10. Not done or not checked

- No test, E2E or app run, by instruction. The new test blocks in `src/model/*.zig` compile but have not run. UI code compiles but has never been seen on screen: layout, colours and the ring direction are unchecked.
- No SigNoz change (MeowTerm is a local app with no telemetry exporter).
