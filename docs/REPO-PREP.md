# Repository preparation

Prepared 2026-12-03. Nothing is committed, no GitHub repository exists, nothing is pushed.

## Result

| Check | Result |
|---|---|
| `zig build` after the restructure | Passes (exit 0). `zig build test` and E2E were not run, as instructed. |
| Files that would be committed | 239 files, about 21 MB |
| Largest files | `assets/vendor/mermaid.min.js` 5.4 MB (bundled Mermaid 12.2.0); four 1.8-1.9 MB SVGs in `assets/icon/options-3/` (kept, as decided); icon PNGs about 1 MB each |
| README icon | `assets/readme/icon.png`, a copy of `assets/icon/options-3/1-tuxedo-front-teal/appicon-256.png` |

## Source tree

```
src/
  main.zig, tests.zig      entry point and unit-test root (must stay at src/ root)
  app/       config, confwatch, paths, crashlog, notify, notify_id, alert_policy, objc_util, logos, app
  ui/        views, overlays, settings, look.zig, render/
  model/     pure models and algorithms
  agent/     Claude and Kiro session handling
  ghostty/   libghostty bridge
  ipc/       socket server, client, protocol
  testing/   selftest, testcmd, testexec
```

Moved with `git`-free `mv` and every `@import` rewritten by script: `app.zig`, `config.zig`, `confwatch.zig`, `paths.zig`, `crashlog.zig`, `notify.zig`, `notify_id.zig`, `alert_policy.zig`, `objc_util.zig`, `logos.zig` to `src/app/`; `look.zig` to `src/ui/`; `selftest.zig`, `testcmd.zig`, `testexec.zig` to `src/testing/`. No code changed other than import paths, comment references and the test-data edits listed under the scan.

## Docs tree

```
docs/DESIGN.md
docs/reference/      KORE-AGENT.md, KORE-LOOK.md, KORE-PARITY.md
docs/dev-notes/      README.md, phases/, fix-rounds/, audits/, e2e/ (E2E-SPEC.md, reports)
docs/REPO-PREP.md
```

Updated references: `build.zig`, `src/` comments, `scripts/e2e/spec.py` (writes `docs/dev-notes/e2e/E2E-SPEC.md`), `scripts/e2e/run.sh`, `scripts/*-check.sh`. Links inside the historical dev notes still use the old source paths; `docs/dev-notes/README.md` says so.

New root files: `README.md`, `CONTRIBUTING.md`, `LICENSE` (MIT, Rohit Kodam 2026), `THIRD_PARTY_NOTICES.md`. `assets/icon/` was not modified; `assets/readme/icon.png` is a new copy.

## .gitignore

Ignored: `.zig-cache/`, `zig-cache/`, `zig-out/`, `zig-out-e2e/`, `zig-pkg/`, `*.app/`, `*.dmg`, `vendor/ghostty/*.a` (151 MB), `.ghostty-src/`, `docs/e2e/` (31 MB test output), `docs/evidence/` (8.8 MB logs and screenshots with local paths), `work/`, `*.log`, `tmp/`, `.DS_Store`, editor files, `.env*`, and the rejected icon rounds `assets/icon/options/`, `options-2/`, `variants/`. `git status --ignored` shows only the expected build and test entries.

## Scan results

| Hit | Action |
|---|---|
| Tokens, keys, `.env`, connection strings, emails | None found (only `e2e@example.invalid` in the E2E fixture) |
| Employer, company or customer names | None found |
| Real session id in `fix-q-report.md` | Replaced with `<session-id>` |
| `/Users/rohit/...` paths in docs and dev notes (about 130) | Replaced by `<repo>`, `<kore>`, `<scratch>`, `~` |
| `scripts/build-ghostty.sh` default clone path in `/Users/rohit/...` | Now clones Ghostty into `.ghostty-src` (override with `GHOSTTY_SRC`); checks out the pin |
| `scripts/e2e/run.sh` and `spec.py` default data folder | Now `$HOME/.meowterm-e2e` |
| Test data `/Users/rohit/...`, `rohit@mac` in unit tests | Changed to `/Users/x/...`, `user@mac` (test expectation changed with it; not run) |
| "Rohit's own rule / call" in two `manager.zig` comments | Reworded |
| Name "Rohit" in docs (Open questions in DESIGN.md, dev notes) | Left; it is the author's name |
| Bundle id `dev.rohit.meowterm` in `scripts/bundle.sh` and check scripts | Left (see decisions) |
| UUID `123e4567-...` in `control.zig` | Standard example UUID, left |
| `docs/evidence/` and `docs/e2e/` contain `/Users/rohit` and screenshots | Ignored, not committed |

## Next-step plan: icon picker (not built)

- Setting: new config key `app-icon` (values `tuxedo-teal` default, `tuxedo-apricot`, `aussie-slate`, `aussie-plum`) in `src/app/config.zig`, row on the Settings Appearance page (`src/model/settings.zig`, `src/ui/settings.zig`), four tiles drawn by `src/ui/themes.zig`-style cards.
- Runtime: `NSApp setApplicationIconImage:` with a PNG loaded from `Contents/Resources/icons/`; `scripts/bundle.sh` copies the four `appicon-1024.png` files. The Dock icon of a running app changes; the Finder icon stays the `.icns` built from tuxedo teal.

## Decisions for Rohit

1. Bundle id `dev.rohit.meowterm`: keep, or change to a name tied to the GitHub account (changing it resets preferences and notification permission).
2. Rejected icon rounds (`options`, `options-2`, `variants`, about 6 MB) are ignored, not published. Say if they should be committed.
3. `docs/dev-notes/` (round reports) and `docs/reference/` (Kore notes with Kore source paths) are published as they are. Remove them if you prefer a clean public tree.
4. `assets/logos/` holds the Claude and Kiro logos copied from Kore; they are third-party trademarks (noted in `THIRD_PARTY_NOTICES.md`).
5. `bundle.sh` stages in `/tmp` (`mktemp`); unchanged.

## Leftovers for Rohit to remove (rm -r is blocked)

- `~/Developer/tmp/restructure.py`, `~/Developer/tmp/mt-files.txt`, `~/Developer/tmp/mt-text.txt` (scratch from this step).
- Old empty `~/Developer/meowterm` (rmdir, from earlier).

## Not checked

`zig build test` compiles `src/tests.zig`, whose imports were rewritten; it was not run, so a missed import there would show only then. The README config key list and CLI list come from `config.zig` and the `meow` usage text, not from a run.
