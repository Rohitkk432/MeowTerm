#!/bin/sh
# Release build: version from build.zig.zon, ReleaseFast without test mode, ad-hoc signed app,
# dist/MeowTerm-<version>.dmg and its .sha256. Not notarised (needs an Apple Developer ID).
# Needs vendor/ghostty/libghostty-internal.a (scripts/build-ghostty.sh). Commits and tags nothing.
# The build writes zig-out/MeowTerm.app; run a plain `zig build` afterwards for a debug app again.
# usage: scripts/release.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
VERSION=$(sed -n 's/^ *\.version = "\(.*\)",.*/\1/p' build.zig.zon)
[ -n "$VERSION" ] || { echo "release: no .version in build.zig.zon" >&2; exit 1; }
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
echo "release: MeowTerm $VERSION (build $BUILD), ReleaseFast"
zig build -Doptimize=ReleaseFast -Dtest-mode=false "-Dbuild-number=$BUILD"
# The app bundle is signed by the build; dmg.sh signs the copy inside the image and verifies it.
codesign --verify --deep --strict zig-out/MeowTerm.app
DMG=$(sh scripts/dmg.sh "$VERSION")
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "release: $DMG"
cat "$DMG.sha256"
