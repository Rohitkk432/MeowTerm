#!/bin/sh
# Runs the Phase 3 checks through src/testing/selftest.zig (modes c and d) and collects the evidence into
# docs/evidence/. Run C: config reload, key rebinding, sound and bounce, theme picker, splits and
# divider drags, then Cmd+Q. Run D relaunches and checks the saved theme and the divider ratios.
# All config and session files of the run live in $T (the MeowTermConfigDir default), so neither the
# user's Ghostty config nor ~/.config/meowterm nor the real session.json is read or written.
# Needs Screen Recording permission for screencapture.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
EV=$ROOT/docs/evidence
T=${MEOWTERM_SELFTEST_DIR:-$HOME/Developer/tmp/meowterm-selftest}
APP=zig-out/MeowTerm.app/Contents/MacOS/meowterm
mkdir -p "$T/support" "$EV"
rm -f "$T"/shot-* "$T"/done-* "$T"/focus-steps.txt "$T"/focus-expected.txt "$T"/app-c.log "$T"/app-d.log \
  "$T"/ghostty-bound.txt "$T"/divider-ratios.txt "$T"/support/*
printf 'theme = Dracula\n' > "$T/ghostty-config"
: > "$T/meowterm-config"

(cd "$ROOT" && zig build)
defaults write dev.rohit.meowterm MeowTermSelftest -string "$T"
defaults write dev.rohit.meowterm MeowTermConfigDir -string "$T"
cleanup() {
  defaults delete dev.rohit.meowterm MeowTermSelftest 2>/dev/null || true
  defaults delete dev.rohit.meowterm MeowTermConfigDir 2>/dev/null || true
  pkill -f "$APP" 2>/dev/null || true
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

run_phase c 420
cp "$T/support/session.json" "$EV/phase3-session.json" 2>/dev/null || echo "no session.json after run C"
cp "$T/meowterm-config" "$EV/phase3-meowterm-config.txt"
cp "$T/ghostty-config" "$EV/phase3-ghostty-config.txt"
cp "$T/support/theme.conf" "$EV/phase3-theme.conf.txt" 2>/dev/null || true
run_phase d 90

cp "$T/app-c.log" "$EV/phase3-app-c.log"
cp "$T/app-d.log" "$EV/phase3-app-d.log"
{
  grep -h "CHECK" "$T/app-c.log" "$T/app-d.log" | sed 's/^.*CHECK //'
  echo "---"
  echo "pass: $(grep -h 'CHECK' "$T/app-c.log" "$T/app-d.log" | grep -c ': PASS')"
  echo "fail: $(grep -h 'CHECK' "$T/app-c.log" "$T/app-d.log" | grep -c ': FAIL')"
  echo "typed lines that reached the shell after bad config lines: $(grep -c . "$T/focus-steps.txt" 2>/dev/null || echo 0)"
} | tee "$EV/phase3-results.txt"
