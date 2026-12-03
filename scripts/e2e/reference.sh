#!/bin/bash
# A reference app, after MeowTerm has quit (one app at a time). Window-only captures of screens that need no input.
# Runs only when REFERENCE_APP names an .app bundle; unset, the step is skipped.
# App already running: nothing is launched, quit or sent to it; its existing windows are captured.
# App not running: `open -g` starts it, and only that pid is terminated afterwards.
set -u
E2E_DIR=${E2E_DIR:-$(cd "$(dirname "$0")" && pwd)}
OUT=${OUT:?}
E2E_HOME=${E2E_HOME:?}
WL=$E2E_HOME.winlist
[ -x "$WL" ] || swiftc -O "$E2E_DIR/winlist.swift" -o "$WL" 2>/dev/null
[ -d "${REFERENCE_APP:-}" ] || { mkdir -p "$OUT/reference"; echo "skipped: REFERENCE_APP not set" > "$OUT/reference/NOTE.txt"; exit 0; }
APP_NAME=$(basename "$REFERENCE_APP" .app)
APP_BIN="$APP_NAME.app/Contents/MacOS/$APP_NAME"
mkdir -p "$OUT/reference"
PID=$(pgrep -f "$APP_BIN\$" | head -1)
STARTED=""
if [ -z "$PID" ]; then
  open -g "$REFERENCE_APP"
  for i in $(seq 1 40); do PID=$(pgrep -f "$APP_BIN\$" | head -1); [ -n "$PID" ] && break; sleep 0.5; done
  STARTED=$PID
  sleep 3
  echo "reference app started by the run: pid $PID" > "$OUT/reference/NOTE.txt"
else
  echo "reference app was already running: pid $PID; nothing was launched, quit or sent to it" > "$OUT/reference/NOTE.txt"
fi
[ -z "$PID" ] && { echo "reference app unavailable" >> "$OUT/reference/NOTE.txt"; exit 0; }
n=0
# Only the windows that show no work: Welcome ("New Window") and Settings. A folder window of the reference app holds the
# user's own sessions, so it is never captured.
"$WL" "$PID" all | awk -F'\t' '$7>300 && $8>200 && $4==0 && ($10=="New Window" || $10=="Settings")' | while IFS=$'\t' read -r z pid num layer x y w h owner name; do
  n=$((n+1))
  f="$OUT/reference/ref-$num-${w%.*}x${h%.*}.png"
  for try in 1 2 3 4; do /usr/sbin/screencapture -l "$num" -o -x "$f" 2>/dev/null; [ -s "$f" ] && break; sleep 1; done
  echo "$num ${w}x${h} title=\"$name\"" >> "$OUT/reference/windows.txt"
done
[ -n "$STARTED" ] && kill "$STARTED" 2>/dev/null
exit 0
