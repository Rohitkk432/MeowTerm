#!/bin/bash
# Kore, after MeowTerm has quit (one app at a time). Window-only captures of screens that need no input.
# Kore already running: nothing is launched, quit or sent to it; its existing windows are captured.
# Kore not running: `open -g` starts it, and only that pid is terminated afterwards.
set -u
E2E_DIR=${E2E_DIR:-$(cd "$(dirname "$0")" && pwd)}
OUT=${OUT:?}
E2E_HOME=${E2E_HOME:?}
WL=$E2E_HOME.winlist
[ -x "$WL" ] || swiftc -O "$E2E_DIR/winlist.swift" -o "$WL" 2>/dev/null
KORE_BIN="Kore.app/Contents/MacOS/Kore"
mkdir -p "$OUT/kore"
PID=$(pgrep -f "$KORE_BIN\$" | head -1)
STARTED=""
if [ -z "$PID" ]; then
  open -g /Applications/Kore.app
  for i in $(seq 1 40); do PID=$(pgrep -f "$KORE_BIN\$" | head -1); [ -n "$PID" ] && break; sleep 0.5; done
  STARTED=$PID
  sleep 3
  echo "kore started by the run: pid $PID" > "$OUT/kore/NOTE.txt"
else
  echo "kore was already running: pid $PID; nothing was launched, quit or sent to it" > "$OUT/kore/NOTE.txt"
fi
[ -z "$PID" ] && { echo "kore unavailable" >> "$OUT/kore/NOTE.txt"; exit 0; }
n=0
# Only the windows that show no work: Welcome ("New Window") and Settings. A folder window of Kore holds the
# user's own sessions, so it is never captured.
"$WL" "$PID" all | awk -F'\t' '$7>300 && $8>200 && $4==0 && ($10=="New Window" || $10=="Settings")' | while IFS=$'\t' read -r z pid num layer x y w h owner name; do
  n=$((n+1))
  f="$OUT/kore/kore-$num-${w%.*}x${h%.*}.png"
  for try in 1 2 3 4; do /usr/sbin/screencapture -l "$num" -o -x "$f" 2>/dev/null; [ -s "$f" ] && break; sleep 1; done
  echo "$num ${w}x${h} title=\"$name\"" >> "$OUT/kore/windows.txt"
done
[ -n "$STARTED" ] && kill "$STARTED" 2>/dev/null
exit 0
