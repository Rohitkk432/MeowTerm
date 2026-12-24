# Helpers for the E2E suite (sourced by run.sh and the area files). Bash.
# Rules the helpers keep: nothing here posts a system event, moves the pointer, activates an app or
# uses AppleScript. Every step goes to the test instance over its own socket, and the focus guard
# runs before each one.

mt() { # JSON request -> reply line; fails the current check when ok is not true
  guard
  local r
  r=$(python3 "$E2E_DIR/mt.py" "$SOCK" "$1")
  LAST="$r"
  if [ "$(printf '%s' "$r" | jq -r '.ok' 2>/dev/null)" != "true" ]; then
    CHECK_ERR="${CHECK_ERR}step failed: $1 -> $r; "
  fi
  printf '%s' "$r"
}

guard() { # abort the whole run when MeowTerm is the front app
  local f
  f=$(lsappinfo front 2>/dev/null)
  echo "$(date +%H:%M:%S) $f" >> "$OUT/focus.log"
  GUARD_N=$((GUARD_N + 1))
  if [ -n "${OUR_ASN:-}" ] && [ "$f" = "$OUR_ASN" ]; then
    echo "BLOCKED: MeowTerm became the front app ($f); aborting" | tee -a "$OUT/focus.log"
    echo "FOCUS_TAKEN" > "$OUT/BLOCKED"
    abort_run 3
  fi
}

abort_run() {
  [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null
  finish_report
  exit "$1"
}

sleep_ms() { python3 -c "import time,sys; time.sleep(int(sys.argv[1])/1000)" "$1"; }

# Steps
# Every click's reply (the view it hit, what was open over the window) goes to clicks.log.
click_log()  { printf '%s\t%s\t%s\n' "${CHECK_ID:-}" "$1" "$LAST" >> "$OUT/clicks.log"; }
click_name() { mt "$(jq -nc --arg n "$1" --arg w "${2:-}" --argjson i "${3:-0}" '{cmd:"test.click",name:$n,win:$w,index:$i}')" >/dev/null; click_log "$1"; sleep_ms 250; }
click_xy()   { mt "$(jq -nc --argjson x "$1" --argjson y "$2" --arg w "${3:-}" --argjson c "${4:-1}" '{cmd:"test.click",x:$x,y:$y,win:$w,clicks:$c}')" >/dev/null; click_log "$1,$2"; sleep_ms 250; }
rclick_name(){ mt "$(jq -nc --arg n "$1" --arg w "${2:-}" '{cmd:"test.click",name:$n,win:$w,right:true}')" >/dev/null; sleep_ms 300; }
rclick_xy()  { mt "$(jq -nc --argjson x "$1" --argjson y "$2" --arg w "${3:-}" '{cmd:"test.click",x:$x,y:$y,win:$w,right:true}')" >/dev/null; sleep_ms 300; }
hover_name() { mt "$(jq -nc --arg n "$1" --arg w "${2:-}" '{cmd:"test.move",name:$n,win:$w}')" >/dev/null; sleep_ms 900; }
hover_xy()   { mt "$(jq -nc --argjson x "$1" --argjson y "$2" --arg w "${3:-}" '{cmd:"test.move",x:$x,y:$y,win:$w}')" >/dev/null; sleep_ms 900; }
key()        { mt "$(jq -nc --arg c "$1" --arg w "${2:-}" '{cmd:"test.key",chord:$c,win:$w}')" >/dev/null; sleep_ms 300; }
typ()        { mt "$(jq -nc --arg t "$1" --arg w "${2:-}" '{cmd:"test.type",text:$t,win:$w}')" >/dev/null; sleep_ms 300; }
scroll_xy()  { mt "$(jq -nc --argjson x "$1" --argjson y "$2" --argjson dy "$3" --arg w "${4:-}" '{cmd:"test.scroll",x:$x,y:$y,dy:$dy,win:$w}')" >/dev/null; sleep_ms 300; }
drag_xy()    { mt "$(jq -nc --argjson x "$1" --argjson y "$2" --argjson x2 "$3" --argjson y2 "$4" --arg w "${5:-}" '{cmd:"test.drag",x:$x,y:$y,x2:$x2,y2:$y2,win:$w}')" >/dev/null; sleep_ms 300; }
menu()       { mt "$(jq -nc --arg p "$1" '{cmd:"test.menu",path:$p}')" >/dev/null; sleep_ms 400; }
ctl()        { mt "$1" >/dev/null; sleep_ms 400; }   # an ordinary meow command (folder.open, file.open, group.*)
open_file()  { ctl "$(jq -nc --arg p "$1" '{cmd:"file.open",path:$p,focus:true}')"; sleep_ms 600; }
state()      { guard; python3 "$E2E_DIR/mt.py" "$SOCK" '{"cmd":"test.state"}'; }
elements()   { guard; python3 "$E2E_DIR/mt.py" "$SOCK" "$(jq -nc --arg w "${1:-}" '{cmd:"test.elements",win:$w}')"; }
menus()      { guard; python3 "$E2E_DIR/mt.py" "$SOCK" '{"cmd":"test.menus"}'; }

# Element frame (centre) lookups, for coordinate clicks near a named element
frame_of() { # NAME [WIN] -> "x y w h" of the first element with that name
  elements "${2:-}" | jq -r --arg n "$1" '[.elements[]|select(.name==$n)][0].frame|"\(.x) \(.y) \(.w) \(.h)"'
}

# Window ids for screencapture -l
win_id() { # the key terminal window when no title is given
  if [ -z "${1:-}" ]; then state | jq -r '.window // empty'; else state | jq -r --arg t "$1" '[.windows[]|select(.title|contains($t))][0].number // empty'; fi
}

# Without the Screen Recording permission screencapture writes nothing. The app then draws its own window (test.shot).
CAPTURE_OK=1
shot() { # NAME [WINTITLE] -> $OUT/shots/NAME.png via screencapture -l (window only, no shadow, silent)
  local id
  id=$(win_id "${2:-}")
  [ -z "$id" ] && { CHECK_ERR="${CHECK_ERR}no window for shot $1; "; return; }
  sleep_ms 350
  local try
  [ "$CAPTURE_OK" = 1 ] && for try in 1 2 3; do
    /usr/sbin/screencapture -l "$id" -o -x "$OUT/shots/$1.png" 2>/dev/null
    [ -s "$OUT/shots/$1.png" ] && break
    sleep_ms 600
  done
  if [ ! -s "$OUT/shots/$1.png" ]; then
    [ "$CAPTURE_OK" = 1 ] && { CAPTURE_OK=0; echo "  screencapture is not permitted here: pictures are drawn by the app"; }
    mt "$(jq -nc --arg p "$OUT/shots/$1.png" --arg w "${2:-}" '{cmd:"test.shot",path:$p,win:$w}')" >/dev/null
  fi
  [ -s "$OUT/shots/$1.png" ] || CHECK_ERR="${CHECK_ERR}no picture for $1; "
  CHECK_SHOTS="${CHECK_SHOTS}$1.png "
}

# Checks
T() { # ID "title": starts a check
  CHECK_ID="$1"; CHECK_TITLE="$2"; CHECK_ERR=""; CHECK_SHOTS=""; CHECK_ASSERT=0
}
expect() { # JQ-PREDICATE [DESC]: asserts on the state JSON
  CHECK_ASSERT=$((CHECK_ASSERT + 1))
  s=$(state)
  if ! printf '%s' "$s" | jq -e "$1" >/dev/null 2>&1; then
    CHECK_ERR="${CHECK_ERR}expected ${2:-$1}; "
  fi
}
expect_el() { # JQ over the element list of WIN
  CHECK_ASSERT=$((CHECK_ASSERT + 1))
  s=$(elements "${3:-}")
  printf '%s' "$s" | jq -e "$1" >/dev/null 2>&1 || CHECK_ERR="${CHECK_ERR}expected ${2:-$1} (elements); "
}
skip() { CHECK_SKIP="$1"; }
E() { # ends a check: appends one TSV row
  local res=PASS
  [ -n "$CHECK_ERR" ] && res=FAIL
  [ -n "${CHECK_SKIP:-}" ] && { res=SKIP; CHECK_ERR="$CHECK_SKIP"; }
  CHECK_SKIP=""
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$CHECK_ID" "$AREA" "$res" "$CHECK_TITLE" "${CHECK_SHOTS% }" "$CHECK_ERR" >> "$OUT/results.tsv"
  echo "  $res $CHECK_ID $CHECK_TITLE${CHECK_ERR:+  [$CHECK_ERR]}"
  sample_rss
}

sample_rss() {
  local k
  k=$(python3 "$E2E_DIR/rss.py" "$PID")
  [ "${k:-0}" -gt "${PEAK_KB:-0}" ] && PEAK_KB=$k
  echo "$(date +%s) $k" >> "$OUT/rss.log"
}

# Back to one plain terminal window with one tab, nothing open over it
# A confirm card over the window (an idle shell counts as running: no shell integration here): press its button.
dismiss_dialog() { # BUTTON-LABEL
  local k
  k=$(state | jq -r '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)')
  [ "$k" = "dialog" ] && click_re "^$1\$" && sleep_ms 400
}

reset_ui() {
  local s
  key escape; key escape
  dismiss_dialog 'Keep.*'
  for t in "Settings" "Welcome" "MeowTerm"; do
    local id
    id=$(state | jq -r --arg t "$t" '[.windows[]|select(.title==$t)][0].number // empty')
    [ -n "$id" ] && key "cmd+w" "$t"
  done
  # Close every tab but one through the socket, then focus the first.
  local n i=0
  n=$(state | jq -r '.tabs // 1')
  while [ "$n" -gt 1 ] && [ $i -lt 12 ]; do
    key "cmd+w"
    dismiss_dialog Close
    n=$(state | jq -r '.tabs // 1')
    i=$((i + 1))
  done
  sleep_ms 300
}

# Clicks the first element whose name matches the regex (jq test), at its centre.
xy_of_re() { # REGEX [WIN] -> "x y" or empty
  elements "${2:-}" | jq -r --arg p "$1" '[.elements[]|select(.name|test($p))][0] | if .==null then empty else "\(.frame.x+.frame.w/2) \(.frame.y+.frame.h/2)" end'
}
click_re() {
  local p x y
  p=$(xy_of_re "$1" "${2:-}")
  if [ -z "$p" ]; then CHECK_ERR="${CHECK_ERR}no element matching /$1/; "; return; fi
  read -r x y <<<"$p"
  click_xy "$x" "$y" "${2:-}" "${3:-1}"
}
rclick_re() {
  local p x y
  p=$(xy_of_re "$1" "${2:-}")
  if [ -z "$p" ]; then CHECK_ERR="${CHECK_ERR}no element matching /$1/; "; return; fi
  read -r x y <<<"$p"
  rclick_xy "$x" "$y" "${2:-}"
}
hover_re() {
  local p x y
  p=$(xy_of_re "$1" "${2:-}")
  [ -z "$p" ] && { CHECK_ERR="${CHECK_ERR}no element matching /$1/; "; return; }
  read -r x y <<<"$p"
  hover_xy "$x" "$y" "${2:-}"
}
# Frame of the first view of a class (window units, top-left origin): "x y w h"
class_frame() { elements "${2:-}" | jq -r --arg c "$1" '[.elements[]|select(.class==$c and .role=="view")][0].frame|"\(.x) \(.y) \(.w) \(.h)"'; }
