area_settings() {
  T SET-01 "Cmd+Opt+, opens Settings (900 x 620)"
  key "cmd+alt+,"; sleep_ms 1000
  expect '[.windows[]|select(.title=="Settings")]|length==1' "Settings window"
  elements Settings > "$OUT/elements-settings.json"
  shot SET-01-settings Settings; E

  local n=1 page
  for page in Appearance Customizability General "Tabs & sidebar" Agents Plugins "Phone remote" Notifications Shortcuts "Permissions & system" About; do
    n=$((n + 1))
    T "SET-$(printf %02d $n)" "Settings page $page"
    click_name "$page" Settings; sleep_ms 500
    expect_el '[.elements[]|select(.class=="MTSettingsList" and .role=="AXButton")]|length==11' "eleven pages" Settings
    shot "SET-$(printf %02d $n)-page" Settings; E
  done

  T LOK-01 "Customizability: a look changes the window at once, and Restore defaults brings it back"
  click_name Customizability Settings; sleep_ms 500
  click_name "Icons only" Settings; sleep_ms 700
  expect '.sidebar_w<100' "icons in the window"
  shot LOK-01-icons Settings
  click_name "Restore defaults" Settings; sleep_ms 700
  expect '.sidebar_w==220' "two lines again"; E

  T SET-13 "Settings search finds a row on another page"
  click_name "Search settings" Settings; typ "webhook" Settings; sleep_ms 500
  key "cmd+a" Settings; typ "bounce" Settings; sleep_ms 600
  shot SET-13-search Settings; key "cmd+a" Settings; key backspace Settings; sleep_ms 300; E

  # Settings > Agents: per-agent launch defaults. The command a launch button would type is read from
  # the app (test.launch); no agent is started and nothing is typed into a terminal.
  launch_cmd() { python3 "$E2E_DIR/mt.py" "$SOCK" "$(jq -nc --arg p "$1" '{cmd:"test.launch",text:$p}')" | jq -r '.command // "ERR"'; }
  click_name Agents Settings; sleep_ms 700

  T AGT-01 "Settings > Agents: the three agents, and model, mode and effort for Claude"
  shot AGT-01-agents Settings
  expect_el '[.elements[]|select(.name=="Claude" or .name=="Kiro" or .name=="Codex" or .name=="Model" or .name=="Permission mode" or .name=="Effort")]|length>=6' "agents and Claude's options" Settings
  E

  T AGT-02 "Launch command: Claude defaults to auto mode, opus, high effort; Kiro adds nothing"
  c=$(launch_cmd claude); k=$(launch_cmd kiro)
  [ "$c" = "claude --permission-mode 'auto' --model 'opus' --effort 'high'" ] || CHECK_ERR="${CHECK_ERR}claude command was: $c; "
  [ "$k" = "kiro-cli chat --mode 'default'" ] || CHECK_ERR="${CHECK_ERR}kiro command was: $k; "
  echo "$c | $k" > "$OUT/launch-commands.txt"
  E

  T AGT-03 "Typing a Claude model in Settings changes the launch command; clearing it drops the flag"
  click_name Model Settings; key "cmd+a" Settings; typ "sonnet" Settings; key return Settings; sleep_ms 700
  c=$(launch_cmd claude)
  case "$c" in *"--model 'sonnet'"*) ;; *) CHECK_ERR="${CHECK_ERR}after typing: $c; " ;; esac
  shot AGT-03-model-typed Settings
  click_name Model Settings; key "cmd+a" Settings; key backspace Settings; key return Settings; sleep_ms 700
  c=$(launch_cmd claude)
  case "$c" in *"--model"*) CHECK_ERR="${CHECK_ERR}after clearing: $c; " ;; esac
  E

  T AGT-04 "Choosing Claude effort Max in Settings puts --effort 'max' in the launch command"
  click_name Effort Settings; sleep_ms 500
  shot AGT-04-effort-menu Settings
  click_re '^Max' Settings; sleep_ms 700
  c=$(launch_cmd claude)
  case "$c" in *"--effort 'max'"*) ;; *) CHECK_ERR="${CHECK_ERR}after picking Max: $c; " ;; esac
  # Back to CLI default: the key is written empty, so the flag disappears (default is high, not "unset").
  click_name Effort Settings; sleep_ms 500; click_re '^CLI default' Settings; sleep_ms 700
  c=$(launch_cmd claude)
  case "$c" in *"--effort"*) CHECK_ERR="${CHECK_ERR}after CLI default: $c; " ;; esac
  E

  key "cmd+w" Settings; sleep_ms 400
}
