area_agentbar() {
  T AGB-01 "Agent bar shows Start Claude and Start Kiro (no agent started)"
  expect_el '[.elements[]|select(.class=="MTAgentBar" and .role=="view")][0].frame.h==36' "36 pt bar"
  expect_el '[.elements[]|select(.class=="MTAgentBar" and (.name=="Start Claude" or .name=="Start Kiro"))]|length==2' "both start buttons"
  shot AGB-01-start; E

  T AGB-02 "Hover a start button shows its tooltip"
  hover_name "Start Claude"
  shot AGB-02-hover; E
}
