#!/bin/sh
# Builds the pinned Ghostty commit once and vendors libghostty-internal.a and ghostty.h.
set -eu
PIN=7c727a2563c0f343ba6fc9a026b9cd73ba69d9f3
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${GHOSTTY_SRC:-$ROOT/.ghostty-src}
OUT=$ROOT/vendor/ghostty

# Clones Ghostty on the first run (blobless, to keep it quick); GHOSTTY_SRC points at an existing clone.
[ -d "$SRC/.git" ] || git clone --filter=blob:none https://github.com/ghostty-org/ghostty.git "$SRC"
git -C "$SRC" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$SRC" fetch origin "$PIN"
git -C "$SRC" checkout --detach "$PIN"
HEAD=$(git -C "$SRC" rev-parse HEAD)
[ "$HEAD" = "$PIN" ] || { echo "checkout $PIN in $SRC first (is $HEAD)" >&2; exit 1; }

(cd "$SRC" && zig build -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast)

XC=$(find "$SRC/macos" -maxdepth 2 -name 'GhosttyKit.xcframework' | head -1)
[ -n "$XC" ] || { echo "xcframework not found" >&2; exit 1; }
LIB=$(find "$XC" -name 'libghostty-internal.a' | head -1)
HDR=$(find "$XC" -name ghostty.h | head -1)
mkdir -p "$OUT"
cp "$LIB" "$OUT/libghostty-internal.a"
cp "$HDR" "$OUT/ghostty.h"
for d in "$XC"/*/Headers; do [ -d "$d/ghostty" ] && cp -R "$d/ghostty" "$OUT/" ; done
echo "$PIN" > "$OUT/PIN"
echo "vendored into $OUT"
