#!/bin/bash
# The MeowTerm E2E suite. One command:   scripts/e2e/run.sh            (everything)
#                                        scripts/e2e/run.sh sidebar    (named areas only)
# Builds once with -Dtest-mode, starts the test app with `open -g -n` (it never takes the focus),
# drives it over its own socket with events delivered inside the app, saves window-only PNGs with
# screencapture -l, quits its own pid, then captures the reference design's existing windows. docs/e2e/latest/ is
# replaced each run. See docs/dev-notes/e2e/E2E-SPEC.md. Exit 0 all pass, 1 a check failed, 3 focus was taken.
set -u
E2E_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$E2E_DIR/../.." && pwd)
export E2E_DIR ROOT
# Isolation (docs/fix-w-report.md): the test build has its own bundle id, data folder (HOME, XDG, support and the
# control socket all move under E2E_HOME), log (~/Library/Logs/MeowTerm/meowterm-test.log), in-memory WebKit store,
# and no updater, usage reads, sign-in checks or claude.ai sync. It can run beside the user's own MeowTerm.
# FOCUS GUARD: start only with `open -g -n`; guard() aborts the run when the test app becomes the front app. Never
# use `open` without -g, never activate the test app, never quit or signal any pid but the one found below.
E2E_HOME=${MEOWTERM_E2E_HOME:-$HOME/Developer/tmp/meowterm-e2e}
case "$E2E_HOME" in */meowterm-e2e) ;; *) echo "MEOWTERM_E2E_HOME must end in /meowterm-e2e"; exit 2 ;; esac
export E2E_HOME
OUT=$ROOT/docs/e2e/latest
export OUT
SOCK=$E2E_HOME/support/meowterm.sock
APP="$ROOT/zig-out-e2e/MeowTerm E2E.app"
BUNDLE_ID=dev.rohit.meowterm.e2e
GUARD_N=0; PEAK_KB=0; PID=""; OUR_ASN=""
unset MEOWTERM_SOCKET MEOWTERM_TAB MEOWTERM_PANE MEOWTERM_HOME
. "$E2E_DIR/lib.sh"

AREAS=${*:-welcome sidebar titlerow splits panel agentbar history settings fileview dialogs menus zoom}

finish_report() {
  [ -f "$OUT/results.tsv" ] && python3 "$E2E_DIR/report.py" "$OUT" > "$OUT/summary.md"
}

# Fresh output folder: only the latest run is kept.
mkdir -p "$ROOT/docs/e2e"
[ -d "$OUT" ] && find "$OUT" -mindepth 1 -delete
mkdir -p "$OUT/shots" "$OUT/reference"
: > "$OUT/results.tsv"; : > "$OUT/focus.log"
date +%s > "$OUT/started"
DISK0=$(df -k / | awk 'NR==2{print $4}')
FRONT0=$(lsappinfo front)
echo "front before: $FRONT0" | tee -a "$OUT/focus.log"

free_gb() { df -k /System/Volumes/Data | awk 'NR==2{printf "%d", $4/1048576}'; }
disk_guard() {
  local g; g=$(free_gb)
  if [ "$g" -lt 8 ]; then echo "BLOCKED: only ${g} GB free on /System/Volumes/Data (need 8)"; echo "LOW_DISK ${g}GB" > "$OUT/BLOCKED"; [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null; exit 4; fi
}
# 1. Build once (test mode into zig-out-e2e; the normal zig-out is not touched).
disk_guard
echo "== build"
( cd "$ROOT" && zig build -Dtest-mode --prefix zig-out-e2e > "$E2E_HOME.build.log" 2>&1 ) || { echo "build failed:"; tail -20 "$E2E_HOME.build.log"; exit 2; }
find "$(dirname "$E2E_HOME")" -maxdepth 1 -name 'meowterm-e2e.build.log' -delete

disk_guard
# 2. Fresh data folder and fixture. Only paths inside E2E_HOME are touched.
if [ -d "$E2E_HOME" ]; then find "$E2E_HOME" -mindepth 1 -delete; fi
mkdir -p "$E2E_HOME"
python3 "$E2E_DIR/fixture.py" "$E2E_HOME" > /dev/null || { echo "fixture failed"; exit 2; }
defaults write $BUNDLE_ID MeowTermE2EHome "$E2E_HOME"
PROJ=$E2E_HOME/work/proj
export PROJ

# 3. Launch: open -g -n never activates. The pid is the one that was not there before.
BEFORE=$(pgrep -f "$APP/Contents/MacOS/meowterm" | sort | tr '\n' ' ')
open -g -n "$APP"
for i in $(seq 1 60); do
  [ -S "$SOCK" ] && break
  sleep 0.5
done
[ -S "$SOCK" ] || { echo "the test app did not start (no socket)"; exit 2; }
for p in $(pgrep -f "$APP/Contents/MacOS/meowterm"); do
  case " $BEFORE " in *" $p "*) ;; *) PID=$p ;; esac
done
[ -n "$PID" ] || { echo "no pid"; exit 2; }
OUR_ASN=$(lsappinfo find pid="$PID" | head -1)
echo "test app pid $PID asn $OUR_ASN" | tee -a "$OUT/focus.log"
sleep 2
guard

# 4. Base state: one window for the fixture folder.
ctl "$(jq -nc --arg p "$PROJ" '{cmd:"folder.open",path:$p}')"
sleep_ms 1500
sample_rss

# 5. The areas.
for a in $AREAS; do
  AREA=$a
  f=$E2E_DIR/areas/$a.sh
  [ -f "$f" ] || { echo "no area $a"; continue; }
  echo "== $a"
  . "$f"
  "area_$a"
  reset_ui
done

AREA=suite
T SUITE-01 "Integrity: both windows still open and the app never active"
expect '.terminal_windows==2 and .active==false' "2 terminal windows, app not active"; E

# 6. Quit our own pid. The app was never active.
ACTIVE_END=$(state | jq -r '.active')
sample_rss
kill "$PID" 2>/dev/null
for i in $(seq 1 20); do kill -0 "$PID" 2>/dev/null || break; sleep 0.25; done
[ -S "$SOCK" ] && find "$(dirname "$SOCK")" -name 'meowterm.sock' -delete
echo "$PEAK_KB" > "$OUT/peak_rss_kb"
echo "$GUARD_N" > "$OUT/guard_count"
echo "active_at_end=$ACTIVE_END" >> "$OUT/focus.log"

# 7. The reference design, one app at a time, after MeowTerm is gone.
"$E2E_DIR/reference.sh" || echo "reference capture failed"

# 8. Disk and report.
DISK1=$(df -k / | awk 'NR==2{print $4}')
echo $(( DISK0 - DISK1 )) > "$OUT/disk_delta_kb"
du -sk "$OUT" | awk '{print $1}' > "$OUT/out_kb"
du -sk "$E2E_HOME" | awk '{print $1}' > "$OUT/home_kb"
du -sk "$ROOT/zig-out-e2e" | awk '{print $1}' > "$OUT/build_kb"
# The test build is deleted once the screenshots are saved (disk is tight); the next run rebuilds.
find "$ROOT/zig-out-e2e" -mindepth 1 -delete 2>/dev/null; rmdir "$ROOT/zig-out-e2e/MeowTerm E2E.app" "$ROOT/zig-out-e2e/bin" "$ROOT/zig-out-e2e" 2>/dev/null
finish_report
cat "$OUT/summary.md"
grep -q $'\tFAIL\t' "$OUT/results.tsv" && exit 1
exit 0
