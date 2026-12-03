# Repository publication

| Item | Value |
|---|---|
| Repository | https://github.com/Rohitkk432/MeowTerm |
| Visibility (`gh repo view --json visibility,url`) | `PRIVATE` |
| Commit | `38bcaf0e75b553b2c80722c09667b15ebbf974c5` on `main`, "Initial commit: MeowTerm, a native Zig + libghostty terminal for macOS" |
| Author | Rohit Kodam <74586376+Rohitkk432@users.noreply.github.com> (repo-local git config) |
| Staged | 241 files, about 24 MB on disk (16 MB text, the rest PNG and icon files) |
| `zig build` | Passes (exit 0); `codesign -vv` reports the bundle valid |
| Tests | `zig build test` and E2E not run |

## Icon picker: files changed

- `src/app/config.zig`: `AppIcon` enum, `app-icon` key, parse test.
- `src/ui/appicon.zig` (new): sets the Dock icon from `Resources/icons/<id>.png`.
- `src/app/app.zig`: applies the icon at launch and on every config reload.
- `src/ui/themes.zig`, `src/ui/look.zig`: row of four icon tiles on Settings > Appearance; a click writes `app-icon` to the config.
- `src/ui/settings.zig`, `src/ui/welcome.zig`, `src/ui/draw.zig`: About and Welcome draw the chosen app icon.
- `scripts/bundle.sh`: copies the four PNGs into `Contents/Resources/icons/`.
- `assets/icon/MeowTerm.icns` and `MeowTerm.iconset`: rebuilt from `options-3/1-tuxedo-front-teal`.

## Notes

- The running MeowTerm refused the normal quit (error -10004) and was left running. Press Cmd+Q and open `zig-out/MeowTerm.app` to see the new build.
- The old cat logos `assets/icon/MeowTerm-logo*.svg` and `MeowTerm.svg` are no longer used by the app but remain in the tree.
- The privacy scan of the final tree found no secrets, personal paths or employer names; the only `/Users/rohit` text is in `docs/REPO-PREP.md`, which describes the scan.
- This report is not part of the pushed commit.
