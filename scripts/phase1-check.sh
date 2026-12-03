#!/bin/sh
# Runs the Phase 1 checks through MEOWTERM_SELFTEST (src/testing/selftest.zig) and collects the evidence
# into docs/evidence/. Needs Screen Recording permission for screencapture.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
EV=$ROOT/docs/evidence
# The app runs outside the caller's sandbox (through open) and both sides must see the same files.
# Not under ~/Desktop: a LaunchServices-launched app needs a TCC grant to write there.
T=${MEOWTERM_SELFTEST_DIR:-$HOME/Developer/tmp/meowterm-selftest}
mkdir -p "$T" "$EV"
rm -f "$T"/shot-* "$T"/done "$T"/paste-dst.txt "$T"/copy.txt "$T"/focus.txt

# 10 KB of numbered lines, short enough for any tty line limit.
i=0; : > "$T/paste-src.txt"
while [ "$(wc -c < "$T/paste-src.txt")" -lt 10240 ]; do
  i=$((i + 1)); printf 'line %04d the quick brown fox jumps over the lazy dog 0123456789 ~!@#$%%^&*()\n' "$i" >> "$T/paste-src.txt"
done

(cd "$ROOT" && zig build)
# open, not a direct exec: Ghostty runs the shell through setuid /usr/bin/login, which a sandboxed
# caller cannot exec.
defaults write dev.rohit.meowterm MeowTermSelftest -string "$T"
trap 'defaults delete dev.rohit.meowterm MeowTermSelftest 2>/dev/null || true' EXIT
open -n "$ROOT/zig-out/MeowTerm.app"

end=$(( $(date +%s) + 120 ))
while [ ! -f "$T/done" ] && [ "$(date +%s)" -lt "$end" ]; do
  for req in "$T"/shot-*; do
    [ -f "$req" ] || continue
    name=${req##*/shot-}
    screencapture -x -o -l "$(cat "$req")" "$EV/p1-$name.png" || echo "screencapture failed for $name"
    # Banners show at the top right of the main display, outside the window.
    case $name in 5-notify) screencapture -x -R 1070,30,400,160 "$EV/p1-5-notify-banner.png" || true ;; esac
    echo "shot $name"
    rm -f "$req"
  done
  sleep 0.2
done
[ -f "$T/done" ] || echo "selftest did not finish in 120 s"
pkill -f zig-out/MeowTerm.app/Contents/MacOS/meowterm || true

cp "$T/app.log" "$EV/phase1-app.log"
{
  echo "paste: src $(wc -c < "$T/paste-src.txt") bytes, dst $(wc -c < "$T/paste-dst.txt" 2>/dev/null || echo missing) bytes"
  if cmp -s "$T/paste-src.txt" "$T/paste-dst.txt"; then echo "paste: identical"; else echo "paste: DIFFERENT"; fi
  if grep -q COPY-MARKER-4242 "$T/copy.txt" 2>/dev/null; then echo "copy: marker on pasteboard"; else echo "copy: marker NOT on pasteboard"; fi
  if [ -f "$T/focus.txt" ]; then echo "focus: $(cat "$T/focus.txt")"; else echo "focus: file missing"; fi
} | tee "$EV/phase1-results.txt"
