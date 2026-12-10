#!/bin/sh
# Release build: version from build.zig.zon, ReleaseFast without test mode, ad-hoc signed app,
# dist/MeowTerm-<version>.dmg and its .sha256. Not notarised (needs an Apple Developer ID).
# Needs vendor/ghostty/libghostty-internal.a (scripts/build-ghostty.sh). Commits and tags nothing.
# The build writes zig-out/MeowTerm.app; run a plain `zig build` afterwards for a debug app again.
# The DMG is also signed for the updater: dist/MeowTerm-<version>.dmg.sig (Ed25519 over the version and the
# DMG's SHA-256) with the key from scripts/gen-update-key.sh (MEOWTERM_UPDATE_KEY, default
# ~/.config/meowterm-release/ed25519.key). Upload the .dmg, .dmg.sha256 and .dmg.sig to the GitHub release.
# usage: scripts/release.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
VERSION=$(sed -n 's/^ *\.version = "\(.*\)",.*/\1/p' build.zig.zon)
[ -n "$VERSION" ] || { echo "release: no .version in build.zig.zon" >&2; exit 1; }
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
echo "release: MeowTerm $VERSION (build $BUILD), ReleaseFast"
# A release must bundle claude-multi from the tracked file or CLAUDE_MULTI_BIN, never a stray ~/.local/bin copy.
export REQUIRE_CLAUDE_MULTI=1
zig build -Doptimize=ReleaseFast -Dtest-mode=false "-Dbuild-number=$BUILD"
# The app bundle is signed by the build; dmg.sh signs the copy inside the image and verifies it.
codesign --verify --deep --strict zig-out/MeowTerm.app
# The signing key must match the public key built into this app, or no installed copy would accept the update.
KEY=${MEOWTERM_UPDATE_KEY:-$HOME/.config/meowterm-release/ed25519.key}
SIGN=$ROOT/zig-out/bin/meowterm-update-sign
[ -f "$KEY" ] || { echo "release: no signing key at $KEY (run scripts/gen-update-key.sh once)" >&2; exit 1; }
EMBEDDED=$(sed -n 's/^pub const hex = "\(.*\)";/\1/p' src/app/update_pubkey.zig)
[ -n "$EMBEDDED" ] || { echo "release: src/app/update_pubkey.zig has no key (run scripts/gen-update-key.sh)" >&2; exit 1; }
[ "$EMBEDDED" = "$("$SIGN" pub "$KEY")" ] || { echo "release: the key at $KEY does not match src/app/update_pubkey.zig" >&2; exit 1; }
DMG=$(sh scripts/dmg.sh "$VERSION")
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "release: $DMG"
cat "$DMG.sha256"
"$SIGN" sign "$KEY" "$VERSION" "$DMG" >/dev/null
echo "release: $DMG.sig"
echo "release: upload $(basename "$DMG"), $(basename "$DMG").sha256 and $(basename "$DMG").sig to the GitHub release v$VERSION"
