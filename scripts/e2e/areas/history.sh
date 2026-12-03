area_history() {
  T HIS-01 "History panel opens from the clock and lists the fixture chats"
  click_name title:history; sleep_ms 2500
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="popover"' "popover open"
  shot HIS-01-panel; E

  T HIS-02 "Typing in the search well narrows the list"
  typ "parser"; sleep_ms 700
  shot HIS-02-search; E

  T HIS-03 "Escape closes the panel; Cmd+Shift+H opens it again"
  key escape; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="none"' "closed"
  key "cmd+shift+h"; sleep_ms 1200
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="popover"' "reopened"
  shot HIS-03-reopened; key escape; E

  T HIS-01b "The panel lists the five fixture chats"
  key "cmd+shift+h"; sleep_ms 1500
  expect_el '[.elements[]|select(.name=="Fix the parser bug" or .name=="Refactor the sidebar")]|length==2' "fixture chats listed"
  shot HIS-01b-rows; E

  T HIS-04 "History modal opens from the well's expand button, found by its name"
  click_re "^View details"; sleep_ms 1200
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="popover"' "modal open"
  expect_el '[.elements[]|select(.class=="MTHistoryView" and .role=="view")][0].frame.w > 600' "modal width"
  shot HIS-04-modal; key escape; E
}
