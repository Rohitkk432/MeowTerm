area_settings() {
  T SET-01 "Cmd+Opt+, opens Settings (900 x 620 content, not resizable)"
  key "cmd+alt+,"; sleep_ms 1000
  expect '[.windows[]|select(.title=="Settings")]|length==1' "Settings window"
  elements Settings > "$OUT/elements-settings.json"
  shot SET-01-settings Settings; E

  # The page list is one drawn view (MTSettingsList): rows 30 high, 2 apart, from space.lg.
  # Names are read from the screenshots; the order is the page order of ui/settings.zig.
  for n in 0 1 2 3 4 5 6 7; do
    T "SET-$(printf %02d $((n+2)))" "Settings page $((n+1)) of the list"
    click_xy 100 "$((28 + 32 * n))" Settings; sleep_ms 700
    shot "SET-$(printf %02d $((n+2)))-page$((n+1))" Settings; E
  done

  # Settings > Agents: per-agent launch defaults. The command a launch button would type is read from
  # the app (test.launch); no agent is started and nothing is typed into a terminal.
  launch_cmd() { python3 "$E2E_DIR/mt.py" "$SOCK" "$(jq -nc --arg p "$1" '{cmd:"test.launch",text:$p}')" | jq -r '.command // "ERR"'; }
  agent_fields() { # editable text fields of the Agents page (220 x 24), top to bottom: "x y" per line
    elements Settings | jq -r '[.elements[]|select(.class=="MTSetField" and .frame.w==220 and .frame.h==24)]|sort_by(.frame.y)|.[]|"\(.frame.x+.frame.w/2) \(.frame.y+.frame.h/2)"'
  }
  click_xy 100 156 Settings; sleep_ms 700  # Agents is the fifth page

  T AGT-01 "Settings > Agents: popups and text fields for the launch options, for Claude and Kiro"
  shot AGT-01-agents Settings
  expect_el '[.elements[]|select(.class=="MTOvPopupButton")]|length>=5' "at least 5 popups (Claude mode and effort, Kiro effort, stay awake, ...)" Settings
  nf=$(agent_fields | wc -l | tr -d ' ')
  [ "$nf" -ge 5 ] || CHECK_ERR="${CHECK_ERR}expected 5 or more text fields, found $nf; "
  E

  T AGT-02 "Launch command: Claude defaults to auto mode, opus, high effort; Kiro adds nothing"
  c=$(launch_cmd claude); k=$(launch_cmd kiro)
  [ "$c" = "claude --permission-mode 'auto' --model 'opus' --effort 'high'" ] || CHECK_ERR="${CHECK_ERR}claude command was: $c; "
  [ "$k" = "kiro-cli chat --mode 'default'" ] || CHECK_ERR="${CHECK_ERR}kiro command was: $k; "
  echo "$c | $k" > "$OUT/launch-commands.txt"
  E

  T AGT-03 "Typing a Claude model in Settings changes the launch command; clearing it drops the flag"
  read -r fx fy <<<"$(agent_fields | sed -n 1p)"
  if [ -z "${fx:-}" ]; then CHECK_ERR="${CHECK_ERR}no model field; "; else
    click_xy "$fx" "$fy" Settings; key "cmd+a" Settings; typ "sonnet" Settings; key return Settings; sleep_ms 700
    c=$(launch_cmd claude)
    case "$c" in *"--model 'sonnet'"*) ;; *) CHECK_ERR="${CHECK_ERR}after typing: $c; " ;; esac
    shot AGT-03-model-typed Settings
    click_xy "$fx" "$fy" Settings; key "cmd+a" Settings; key backspace Settings; key return Settings; sleep_ms 700
    c=$(launch_cmd claude)
    case "$c" in *"--model"*) CHECK_ERR="${CHECK_ERR}after clearing: $c; " ;; esac
  fi
  E

  T AGT-04 "Choosing Claude effort Max in Settings puts --effort 'max' in the launch command"
  pp=$(elements Settings | jq -r '[.elements[]|select(.class=="MTOvPopupButton")]|sort_by(.frame.y)|.[1]|if .==null then empty else "\(.frame.x+.frame.w/2) \(.frame.y+.frame.h/2)" end')
  if [ -z "$pp" ]; then CHECK_ERR="${CHECK_ERR}no effort popup; "; else
    read -r px py <<<"$pp"
    click_xy "$px" "$py" Settings; sleep_ms 500
    shot AGT-04-effort-menu Settings
    click_re '^Max$' Settings; sleep_ms 700
    c=$(launch_cmd claude)
    case "$c" in *"--effort 'max'"*) ;; *) CHECK_ERR="${CHECK_ERR}after picking Max: $c; " ;; esac
    # Back to CLI default: the key is written empty, so the flag disappears (default is high, not "unset").
    click_xy "$px" "$py" Settings; sleep_ms 500; click_re '^CLI default$' Settings; sleep_ms 700
    c=$(launch_cmd claude)
    case "$c" in *"--effort"*) CHECK_ERR="${CHECK_ERR}after CLI default: $c; " ;; esac
  fi
  E

  T AGT-05 "Kiro trust switches: not driven (a synthetic click does not flip an NSSwitch)"
  skip "NSSwitch runs its own tracking loop; the injected mouse-up does not reach it. The flag path is covered by unit tests and AGT-02/03/04."
  E

  key "cmd+w" Settings; sleep_ms 400
}
