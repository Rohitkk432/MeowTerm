area_agentbar() {
  T AGB-01 "Agent bar shows the Claude and Kiro launch buttons (no agent started)"
  read -r ax ay aw ah <<<"$(class_frame MTAgentBar)"
  expect_el '[.elements[]|select(.class=="MTAgentBar" and .role=="view")][0].frame.h==28' "28 pt strip"
  shot AGB-01-launch-strip; E

  T AGB-02 "Hover a launch button shows its tooltip"
  hover_xy "$(python3 -c "print($ax+60)")" "$(python3 -c "print($ay+14)")"
  shot AGB-02-hover; E

  T AGB-03 "Cup button click toggles Stay Awake, click again turns it off"
  click_name title:awake; sleep_ms 400; shot AGB-03-awake-on
  click_name title:awake; sleep_ms 400; E
}
