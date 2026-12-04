MeowTerm 0.3.0 for Apple silicon, macOS 15 or later.

The app is ad-hoc signed and not notarised. On macOS 15, open System Settings > Privacy & Security and choose Open Anyway for MeowTerm, or run `xattr -dr com.apple.quarantine /Applications/MeowTerm.app`.

Version 0.2.0 has no updater. Install this version from the DMG once; later versions can be installed by the app. Updates are verified with the SHA-256 checksum and an Ed25519 signature (`.dmg.sig`).

SHA-256 of the DMG: da5e3f59cb18077cd24b197703d25789d99cf4a5c9c9127e12ee5fbe11f7c269

### Added

- Roadmap phases P0 to P4: the remaining interface, launch and context, and polish work.
- Downloads indicator with a list of active downloads.
- Signed auto-updater with an Updates page in Settings and Check for Updates in the menu.
- Quit confirmation on Cmd+Q, with a Don't ask again option.

### Changed

- Fetching a group icon from a link now goes through the download manager.
