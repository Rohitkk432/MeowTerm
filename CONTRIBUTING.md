# Contributing

## Setup

1. Install Zig 0.17.1 (the minimum is 0.17.0) and the Xcode command line tools.
2. Run `scripts/build-ghostty.sh` once. It builds the pinned Ghostty commit and writes `vendor/ghostty/libghostty-internal.a`.
3. Run `zig build`. The result is `zig-out/MeowTerm.app`.

## Tests

| Command | Purpose |
|---|---|
| `zig build test` | Unit tests. They cover pure code in `src/model/`, `src/agent/`, `src/ipc/` and the parsers. |
| `scripts/e2e/run.sh [area...]` | End-to-end suite. See `docs/dev-notes/e2e/E2E-SPEC.md`. |

Add a unit test for every changed behaviour. Keep logic that can be tested out of AppKit code and in `src/model/` or another pure module.

### E2E harness rules

The harness must not move the cursor or take keyboard focus from the person running it.

- The test app is built with `zig build -Dtest-mode --prefix zig-out-e2e`. The normal build contains none of that code.
- It starts with `open -g -n`, uses its own bundle id and data folder (`~/.meowterm-e2e` by default, `MEOWTERM_E2E_HOME` to change it), and is driven by JSON commands on its own socket.
- Screenshots use `screencapture -l` on the window only.
- A focus guard stops the run (exit 3) if MeowTerm becomes the frontmost app.
- The run stops (exit 4) when free disk drops under 8 GB. Run one heavy step at a time.

## Code layout

See the table in `README.md`. `src/ui/look.zig` holds every UI constant (sizes, colours, durations). Change a visual value there, not inline in a view. Custom MeowTerm popups, menus and tooltips are used throughout; do not introduce system alerts or menus.

## Style

- Run `zig fmt` on changed files.
- Doc comments (`//!`, `///`) say what a file or function does and why, in plain sentences.
- A known limit gets a comment starting `shortcut:` with the limit and when to revisit it.
- UI strings are English only.

## Releases

1. Set `.version` in `build.zig.zon`. It is the only place the version is written: the build passes it to `Info.plist`, the About page and `--version`.
2. Add an entry to `CHANGELOG.md`.
3. Run `scripts/release.sh`. It builds with `-Doptimize=ReleaseFast` (test mode off, build number from the commit count), signs the app ad hoc, and writes `dist/MeowTerm-<version>.dmg` and `dist/MeowTerm-<version>.dmg.sha256`. `dist/` is not committed.
4. Check the image: `hdiutil verify`, mount it read-only (`hdiutil attach -readonly -nobrowse`), read `Contents/Info.plist`, run `codesign --verify --deep --strict` on the app inside, then detach.
5. Tag and publish the release by hand. The app is not notarised (that needs an Apple Developer ID), so on macOS 15 a new user must choose Open Anyway in System Settings > Privacy & Security, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`. Upload the `.dmg`, `.dmg.sha256` and `.dmg.sig` files so the in-app updater can install it.

## Commits and pull requests

- Branch names: `feat/<slug>`, `fix/<slug>`.
- Commit messages: a short imperative subject, then a body when the reason is not obvious.
- Merge the main branch into your branch; do not rebase a branch others use.
- Pull requests need a title, a short description of the behaviour change, and a note on which tests were run.
- Do not commit build output, Ghostty binaries, secrets or personal paths.
