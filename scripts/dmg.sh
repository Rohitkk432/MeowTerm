#!/bin/sh
# Packs zig-out/MeowTerm.app into zig-out/MeowTerm-<version>.dmg: the app and an Applications link
# in one window, compressed. Run `zig build` first. The app is ad-hoc signed (scripts/bundle.sh), so
# a copy that is downloaded needs right click, Open once on another Mac. Not notarised.
# usage: scripts/dmg.sh [version]
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=$ROOT/zig-out/MeowTerm.app
[ -d "$APP" ] || { echo "dmg: $APP is missing; run zig build first" >&2; exit 1; }
VERSION=${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")}
OUT=$ROOT/zig-out/MeowTerm-$VERSION.dmg
STAGE=$(mktemp -d /tmp/meowterm-dmg.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
codesign --verify --deep "$APP" 2>/dev/null || { echo "dmg: the app signature is not valid; run zig build" >&2; exit 1; }
# ditto keeps the signature and the symlinks of the bundle intact.
ditto "$APP" "$STAGE/MeowTerm.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT"
hdiutil create -quiet -volname "MeowTerm $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT"
hdiutil verify -quiet "$OUT"
echo "$OUT"
