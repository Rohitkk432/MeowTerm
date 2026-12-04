# Release 0.3.0

| Item | Result |
|---|---|
| Version | 0.3.0 (`build.zig.zon`, `scripts/bundle.sh` fallback, README badge, status line and Install section, CHANGELOG entry, CONTRIBUTING release step) |
| Build | `scripts/release.sh`, ReleaseFast, `-Dtest-mode=false`, ad-hoc signed. Passed. Build number 3. |
| DMG | `dist/MeowTerm-0.3.0.dmg`, 14,660,864 bytes |
| SHA-256 | `da5e3f59cb18077cd24b197703d25789d99cf4a5c9c9127e12ee5fbe11f7c269` |
| Signature | `dist/MeowTerm-0.3.0.dmg.sig`, 129 bytes, Ed25519 over version plus SHA-256 |
| Public key (embedded in `src/app/update_pubkey.zig`) | `289b94fc04e9f253ff904adf20f6952b91209ed657db3dc60ef89f3f917f5184` |
| Private key | `~/.config/meowterm-release/ed25519.key`, mode 600, directory 700, outside the repository, never printed or committed. Back it up (password manager or encrypted disk). Losing it means every installed copy needs a hand install. |
| `hdiutil verify` | Checksum valid |
| `codesign --verify --deep --strict` | Passed on the app inside the mounted image |
| Mounted version | CFBundleShortVersionString 0.3.0, CFBundleVersion 3. Unmounted afterwards. |
| Secret scan | No keys, tokens, emails, connection strings or local absolute paths in the diff or the new files. |
| Commit | One commit on `main`, repo-local noreply identity. Sha: `git rev-parse HEAD`. |
| Remote `main` | Still `08d5ca9` until the push below runs. The shell rule `git push origin main*` denies the agent's push. |
| Not run | Unit tests, E2E, app launch, screenshots. `/Applications/MeowTerm.app` and Library data untouched. |
| Not notarised | Ad-hoc signed. 0.2.0 has no updater, so 0.3.0 is installed by hand once. |

## Commands to run, in order

```
cd /Users/rohit/Desktop/MeowTerm
git push origin main
gh release create v0.3.0 dist/MeowTerm-0.3.0.dmg dist/MeowTerm-0.3.0.dmg.sha256 dist/MeowTerm-0.3.0.dmg.sig --repo Rohitkk432/MeowTerm --target "$(git rev-parse HEAD)" --title "MeowTerm 0.3.0" --notes-file docs/RELEASE-0.3.0-notes.md
```

The notes (`docs/RELEASE-0.3.0-notes.md`) give the install step for macOS 15: System Settings > Privacy & Security > Open Anyway, or `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`.
