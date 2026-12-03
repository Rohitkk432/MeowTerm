#!/bin/sh
# Runs the Phase 2 checks through src/testing/selftest.zig and collects the evidence into docs/evidence/.
# Run A builds the state (tabs, groups, drags, renames, badges, splits, windows) and quits through
# Cmd+Q. Run B relaunches and shows what the session restore brought back.
# Needs Screen Recording permission for screencapture. An existing session.json is set aside and
# put back at the end.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
EV=$ROOT/docs/evidence
T=${MEOWTERM_SELFTEST_DIR:-$HOME/Developer/tmp/meowterm-selftest}
SESS="$HOME/Library/Application Support/MeowTerm/session.json"
APP=zig-out/MeowTerm.app/Contents/MacOS/meowterm
mkdir -p "$T" "$EV"
rm -f "$T"/shot-* "$T"/done-* "$T"/focus-steps.txt "$T"/focus-expected.txt "$T"/restore-pwd.txt "$T"/app-*.log
[ -f "$SESS" ] && mv "$SESS" "$SESS.bak-phase2"

(cd "$ROOT" && zig build)
defaults write dev.rohit.meowterm MeowTermSelftest -string "$T"
cleanup() {
  defaults delete dev.rohit.meowterm MeowTermSelftest 2>/dev/null || true
  pkill -f "$APP" 2>/dev/null || true
  if [ -f "$SESS.bak-phase2" ]; then mv "$SESS.bak-phase2" "$SESS"; fi
}
trap cleanup EXIT

run_phase() {
  echo "$1" > "$T/mode"
  open -n "$ROOT/zig-out/MeowTerm.app"
  end=$(( $(date +%s) + ${2:-240} ))
  while [ ! -f "$T/done-$1" ] && [ "$(date +%s)" -lt "$end" ]; do
    for req in "$T"/shot-*; do
      [ -f "$req" ] || continue
      name=${req##*/shot-}
      screencapture -x -o -l "$(cat "$req")" "$EV/p$name.png" || echo "screencapture failed for $name"
      echo "shot $name"
      rm -f "$req"
    done
    sleep 0.2
  done
  if [ ! -f "$T/done-$1" ]; then echo "phase $1 did not finish in time"; fi
  # Run A quits itself through Cmd+Q; give it a moment before forcing.
  i=0
  while pgrep -f "$APP" >/dev/null && [ $i -lt 50 ]; do sleep 0.2; i=$((i+1)); done
  if pgrep -f "$APP" >/dev/null; then
    echo "phase $1: app still running after quit, killing"
    pkill -f "$APP" || true
    sleep 1
  else
    echo "phase $1: app exited by itself"
  fi
}

run_phase a 300
cp "$SESS" "$EV/phase2-session.json" 2>/dev/null || echo "no session.json after run A"
run_phase b 90

cp "$T/app-a.log" "$EV/phase2-app-a.log"
cp "$T/app-b.log" "$EV/phase2-app-b.log"
{
  echo "focus checks (expected pane from the model, then the pane id the shell reported):"
  n=0; ok=0
  while read -r exp; do
    n=$((n+1))
    if grep -qx "$exp" "$T/focus-steps.txt" 2>/dev/null; then ok=$((ok+1)); else echo "  MISSING OR WRONG: $exp"; fi
  done < "$T/focus-expected.txt"
  echo "  $ok of $n typed lines reached the active pane"
  echo "restore: pwd in the restored active tab = $(cat "$T/restore-pwd.txt" 2>/dev/null || echo missing)"
} | tee "$EV/phase2-results.txt"
