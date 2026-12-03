area_zoom() {
  T ZOM-01 "Cmd+= three times zooms the whole UI to 130 percent"
  key "cmd+="; key "cmd+="; key "cmd+="; sleep_ms 900
  expect '.zoom>1.29 and .zoom<1.31' "zoom 1.3"
  shot ZOM-01-main-130; E

  T ZOM-02 "Settings and Welcome follow the zoom"
  key "cmd+alt+,"; sleep_ms 900; shot ZOM-02-settings-130 Settings; key "cmd+w" Settings
  key "cmd+alt+1"; sleep_ms 900; shot ZOM-02b-welcome-130 MeowTerm; key "cmd+w" MeowTerm; E

  T ZOM-03 "Overlays at 130: a context menu and a tooltip grow"
  rclick_re "tab 1 of"; sleep_ms 400; shot ZOM-03-menu-130; key escape
  hover_name title:settings; shot ZOM-03b-tooltip-130; E

  T ZOM-04 "Cmd+0 returns to 100 percent"
  key "cmd+0"; sleep_ms 700
  expect '.zoom==1' "zoom 1"
  shot ZOM-04-main-100; E
}
