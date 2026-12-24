#!/bin/sh
# Wraps a meowterm binary (default zig-out/bin/meowterm) in an ad-hoc signed zig-out/MeowTerm.app.
# Notifications need a bundle id. zig build runs it with the fresh binary.
# The bundle is built and signed in a temporary folder, then its files are moved into place one by
# one. A move gives the executable a new file, so a MeowTerm that is already running keeps its old
# one and is not killed by a changed code signature.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN=${1:-$ROOT/zig-out/bin/meowterm}
# MEOWTERM_E2E=1 (a -Dtest-mode build): another folder and another bundle id, so the test app shares
# no path and no preferences domain with the one in use.
if [ -n "${MEOWTERM_E2E:-}" ]; then
  APP="$ROOT/zig-out-e2e/MeowTerm E2E.app"
  BUNDLE_ID=dev.rohit.meowterm.e2e
elif [ -n "${MEOWTERM_DEV:-}" ]; then
  # -Ddev=true: MeowTerm Dev, a normal app that runs beside the main one (own bundle id, folders and web-view store).
  APP="$ROOT/zig-out-dev/MeowTerm Dev.app"
  BUNDLE_ID=dev.rohit.meowterm.dev
else
  APP=$ROOT/zig-out/MeowTerm.app
  BUNDLE_ID=dev.rohit.meowterm
fi
DISPLAY_NAME=MeowTerm
[ -n "${MEOWTERM_E2E:-}" ] && DISPLAY_NAME="MeowTerm E2E"
[ -n "${MEOWTERM_DEV:-}" ] && DISPLAY_NAME="MeowTerm Dev"
STAGE=$(mktemp -d /tmp/meowterm-bundle.XXXXXX)
S=$STAGE/MeowTerm.app
mkdir -p "$S/Contents/MacOS" "$S/Contents/Resources"
cp "$BIN" "$S/Contents/MacOS/meowterm"
# The icon is made elsewhere (assets/icon); the build works without it.
ICON=$ROOT/assets/icon/MeowTerm.icns
ICONKEY=""
if [ -f "$ICON" ]; then
  cp "$ICON" "$S/Contents/Resources/MeowTerm.icns"
  ICONKEY="<key>CFBundleIconFile</key><string>MeowTerm</string>"
fi
# The four selectable app icons (Settings, Appearance), used for the Dock icon, About and Welcome.
mkdir -p "$S/Contents/Resources/icons"
for pair in tuxedo-teal:1-tuxedo-front-teal tuxedo-apricot:2-tuxedo-threequarter-apricot aussie-slate:3-aussie-merle-front-slate aussie-plum:4-aussie-merle-threequarter-plum; do
  [ -f "$ROOT/assets/icon/options-3/${pair#*:}/appicon-1024.png" ] && cp "$ROOT/assets/icon/options-3/${pair#*:}/appicon-1024.png" "$S/Contents/Resources/icons/${pair%%:*}.png"
done
# Provider logos, drawn in the sidebar, the agent bar and the history list.
for n in claude kiro codex; do
  [ -f "$ROOT/assets/logos/$n.svg" ] && cp "$ROOT/assets/logos/$n.svg" "$S/Contents/Resources/logo-$n.svg"
done
# claude-multi (Settings > Plugins, built in): copied into Resources/claude-multi for every build. Source, first that exists:
# assets/vendor/claude-multi (tracked), $CLAUDE_MULTI_BIN, then ~/.local/bin/claude-multi. It must be a regular file (not a
# link) with an arm64 slice (thin or universal). Anything else is skipped with a warning, so the build still works and the app
# shows "Not included in this build". REQUIRE_CLAUDE_MULTI=1 (a release build) turns the warning into a failure.
CM=""
CM_WHY=""
# A release build (REQUIRE_CLAUDE_MULTI=1) never takes the home fallback: only the tracked file or CLAUDE_MULTI_BIN.
HOME_CM="$HOME/.local/bin/claude-multi"
[ "${REQUIRE_CLAUDE_MULTI:-}" = "1" ] && HOME_CM=""
for cand in "$ROOT/assets/vendor/claude-multi" "${CLAUDE_MULTI_BIN:-}" "$HOME_CM"; do
  [ -n "$cand" ] || continue
  [ -e "$cand" ] || [ -L "$cand" ] || continue
  if [ -L "$cand" ]; then CM_WHY="$cand is a symlink"; continue; fi
  if [ ! -f "$cand" ]; then CM_WHY="$cand is not a regular file"; continue; fi
  if ! lipo -archs "$cand" 2>/dev/null | grep -qw arm64; then CM_WHY="$cand has no arm64 slice"; continue; fi
  CM=$cand
  break
done
if [ -n "$CM" ]; then
  cp "$CM" "$S/Contents/Resources/claude-multi"
  chmod 755 "$S/Contents/Resources/claude-multi"
  # The program is signed with the same (ad hoc) identity as the app; the bundle signature below covers it as a resource.
  # shortcut: ad hoc signature only. A Developer ID release must sign this nested binary with the release identity and hardened runtime.
  codesign --force --sign - "$S/Contents/Resources/claude-multi" 2>/dev/null || true
  echo "bundle: claude-multi from $CM ($(lipo -archs "$CM"), sha256 $(shasum -a 256 "$CM" | cut -c1-16)...)"
else
  echo "bundle: WARNING: no claude-multi binary bundled${CM_WHY:+ ($CM_WHY)}. Put one at assets/vendor/claude-multi or set CLAUDE_MULTI_BIN. The app will show 'Not included in this build'." >&2
  if [ "${REQUIRE_CLAUDE_MULTI:-}" = "1" ]; then echo "bundle: REQUIRE_CLAUDE_MULTI=1, stopping." >&2; exit 1; fi
fi
# mermaid.js for the diagram renderer (assets/vendor, with its licence).
for f in mermaid.min.js mermaid-LICENSE.txt; do
  [ -f "$ROOT/assets/vendor/$f" ] && cp "$ROOT/assets/vendor/$f" "$S/Contents/Resources/$f"
done
# The licences of others, shown by Settings > About > Licences.
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$S/Contents/Resources/"
# `meow` is the same binary under another name (client mode).
[ -z "${MEOWTERM_E2E:-}" ] && [ -z "${MEOWTERM_DEV:-}" ] && ln -sf meowterm "$ROOT/zig-out/bin/meow" 2>/dev/null || true
cat > "$S/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>$DISPLAY_NAME</string>
<key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
$ICONKEY
<key>CFBundleExecutable</key><string>meowterm</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>${MEOWTERM_BUILD:-1}</string>
<key>CFBundleShortVersionString</key><string>${MEOWTERM_VERSION:-0.7.1}</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Folder</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSItemContentTypes</key><array><string>public.folder</string></array>
</dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$S" 2>/dev/null
# Move into place. Directories are created first; each file is moved over its old one.
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/icons" "$APP/Contents/_CodeSignature"
mv -f "$S/Contents/MacOS/meowterm" "$APP/Contents/MacOS/meowterm"
for f in "$S"/Contents/Resources/*; do [ -f "$f" ] && mv -f "$f" "$APP/Contents/Resources/"; done
for f in "$S"/Contents/Resources/icons/*; do [ -f "$f" ] && mv -f "$f" "$APP/Contents/Resources/icons/"; done
mv -f "$S/Contents/Info.plist" "$APP/Contents/Info.plist"
mv -f "$S/Contents/_CodeSignature/CodeResources" "$APP/Contents/_CodeSignature/CodeResources"
# Clean the temporary folder without rm -r.
rm -f "$S"/Contents/Resources/* 2>/dev/null || true
rmdir "$S/Contents/Resources/icons" "$S/Contents/Resources" "$S/Contents/MacOS" "$S/Contents/_CodeSignature" "$S/Contents" "$S" "$STAGE" 2>/dev/null || true
