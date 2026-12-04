# Release 0.2.0

| Item | Result |
|---|---|
| Version | 0.2.0 (`build.zig.zon`, README badge and status line, `scripts/bundle.sh` fallback, CHANGELOG entry) |
| Build | `scripts/release.sh`, ReleaseFast, `-Dtest-mode=false`, ad-hoc signed. Passed. Build number 2 (commit count before the release commit). |
| DMG | `dist/MeowTerm-0.2.0.dmg`, 14,557,687 bytes |
| SHA-256 | `149e2c898d7e0eade3ff82ba7efe83e1548544b052f2cd000452dea6d0fc0ca9` |
| `hdiutil verify` | Checksum valid |
| `codesign --verify --deep --strict` | Passed on the app inside the mounted image |
| Mounted version | CFBundleShortVersionString 0.2.0, CFBundleVersion 2. Unmounted afterwards. |
| Secret scan | No keys, tokens, emails or connection strings in the diff. Two local absolute paths in `docs/roadmap-build/` replaced with `<repo>`. |
| Local commit | single commit on `main` (73 files; its sha is `git rev-parse HEAD`, 40933de before this doc was last edited), repo-local noreply identity |
| Remote `main` | Still `08d5ca9022ba9b698285ea5387d11105b33b34c4`. The push was denied by the rule `git push origin main*` in `/Users/rohit/.kiro/settings/permissions.yaml`. |
| GitHub release | Not created (the push was blocked). |

## Commands to run, in order

```
cd /Users/rohit/Desktop/MeowTerm
git push origin main
gh release create v0.2.0 dist/MeowTerm-0.2.0.dmg dist/MeowTerm-0.2.0.dmg.sha256 --repo Rohitkk432/MeowTerm --target "$(git rev-parse HEAD)" --title "MeowTerm 0.2.0" --notes-file docs/RELEASE-0.2.0-notes.md
```

`docs/RELEASE-0.2.0-notes.md` holds the release notes (the 0.2.0 changelog entry plus the not-notarised note).
