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
- `scripts/e2e/kore.sh` captures windows of the Kore reference app when it is installed. A failure there does not fail the run.

## Code layout

See the table in `README.md`. `src/ui/look.zig` holds every UI constant (sizes, colours, durations). Change a visual value there, not inline in a view. Custom MeowTerm popups, menus and tooltips are used throughout; do not introduce system alerts or menus.

## Style

- Run `zig fmt` on changed files.
- Doc comments (`//!`, `///`) say what a file or function does and why, in plain sentences.
- A known limit gets a comment starting `shortcut:` with the limit and when to revisit it.
- UI strings are English only.

## Commits and pull requests

- Branch names: `feat/<slug>`, `fix/<slug>`.
- Commit messages: a short imperative subject, then a body when the reason is not obvious.
- Merge the main branch into your branch; do not rebase a branch others use.
- Pull requests need a title, a short description of the behaviour change, and a note on which tests were run.
- Do not commit build output, Ghostty binaries, secrets or personal paths.
