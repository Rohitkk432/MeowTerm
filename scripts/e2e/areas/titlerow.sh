area_titlerow() {
  T TIT-01 "Title row: every button is 30 pt wide, in a 40 pt row"
  expect_el '[.elements[]|select(.name|test("^title:(side|new_tab|history|bell|awake|settings|more)$"))]|length==7 and all(.[]; .frame.w==30)' "seven 30 pt buttons"
  expect_el '[.elements[]|select(.class=="MTTitleRow" and .role=="view")][0].frame.h==40' "row 40 high"
  shot TIT-01-row; E

  T TIT-02 "Hover on More shows a tooltip drawn in the window"
  hover_name title:more; sleep_ms 600
  shot TIT-02-tooltip; E

  T TIT-03 "Plus button adds a tab"
  click_name title:new_tab; sleep_ms 600
  expect '.tabs==2' "2 tabs"; E

  T TIT-04 "Right-click on plus opens its menu"
  rclick_name title:new_tab; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="menu"' "menu open"
  expect_el '[.elements[]|select(.name|test("^(Terminal|Claude|Kiro|Open folder)"))]|length>=4' "what a new tab can be"
  shot TIT-04-plus-menu; key escape; E

  T TIT-06 "The cup in the title row lists the awake modes"
  click_name title:awake; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="menu"' "menu open"
  expect_el '[.elements[]|select(.name|test("With the lid closed"))]|length==1' "the modes"
  shot TIT-06-awake-menu; key escape; E

  T TIT-07 "The gear in the title row opens Settings"
  click_name title:settings; sleep_ms 900
  expect '[.windows[]|select(.title=="Settings")]|length==1' "Settings window"
  shot TIT-07-settings Settings
  key "cmd+w" Settings; sleep_ms 400; E
}
