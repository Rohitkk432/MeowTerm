#!/bin/sh
# Packs zig-out/MeowTerm.app into dist/MeowTerm-<version>.dmg: the app and an Applications link in
# one window, compressed (UDZO). The app copy is ad-hoc signed again and verified. It is not
# notarised: a downloaded copy needs right click, Open once (or `xattr -dr com.apple.quarantine`).
# No staging folder is used: the files go into a temporary writable image under .zig-cache, which
# is converted and then deleted with rm -f.
# usage: scripts/dmg.sh [version]   (default: the version in the app's Info.plist)
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=$ROOT/zig-out/MeowTerm.app
[ -d "$APP" ] || { echo "dmg: $APP is missing; run zig build first" >&2; exit 1; }
VERSION=${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")}
mkdir -p "$ROOT/dist" "$ROOT/.zig-cache"
OUT=$ROOT/dist/MeowTerm-$VERSION.dmg
RW=$ROOT/.zig-cache/MeowTerm-rw.dmg
MNT=
cleanup() {
  [ -n "$MNT" ] && hdiutil detach -quiet "$MNT" 2>/dev/null || true
  rm -f "$RW"
}
trap cleanup EXIT
rm -f "$RW" "$OUT"
hdiutil create -quiet -size 250m -fs HFS+ -volname "MeowTerm $VERSION" -ov "$RW"
MNT=$(hdiutil attach -nobrowse -noverify -noautoopen "$RW" | sed -n 's/.*\(\/Volumes\/.*\)$/\1/p' | head -1)
[ -d "$MNT" ] || { echo "dmg: could not mount the temporary image" >&2; exit 1; }
# ditto keeps the symlinks and attributes of the bundle intact.
ditto "$APP" "$MNT/MeowTerm.app"
ln -s /Applications "$MNT/Applications"
codesign --force --deep -s - "$MNT/MeowTerm.app"
codesign --verify --deep --strict "$MNT/MeowTerm.app"
sync
hdiutil detach -quiet "$MNT"
MNT=
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT"
hdiutil verify -quiet "$OUT"
echo "$OUT"
