area_titlerow() {
  T TIT-01 "Title row: five buttons with 30 pt frames, 40 pt row"
  expect_el '[.elements[]|select(.role=="titlebutton")]|length==5 and all(.[]; .frame.w==30 and .frame.h==30)' "five 30 pt buttons"
  expect_el '[.elements[]|select(.class=="MTTitleRow" and .role=="view")][0].frame.h==40' "row 40 high"
  shot TIT-01-row; E

  T TIT-02 "Hover on the cog shows a tooltip drawn in the window"
  hover_name title:settings; sleep_ms 600
  shot TIT-02-tooltip; E

  T TIT-03 "Plus button adds a tab"
  click_name title:new_tab; sleep_ms 600
  expect '.tabs==2' "2 tabs"; E

  T TIT-04 "Right-click on plus opens its menu"
  rclick_name title:new_tab; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="menu"' "menu open"
  shot TIT-04-plus-menu; key escape; E


  T TIT-06 "Stay Awake button: right-click menu with modes"
  rclick_name title:awake; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="menu"' "menu open"
  shot TIT-06-awake-menu; key escape; E

  T TIT-07 "Cog opens Settings, History button opens the panel"
  click_name title:settings; sleep_ms 900
  expect '[.windows[]|select(.title=="Settings")]|length==1' "Settings window"
  shot TIT-07-settings Settings
  key "cmd+w" Settings; sleep_ms 400
  click_name title:history; sleep_ms 3000
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="popover"' "history popover"
  shot TIT-07b-history; key escape; E
}
