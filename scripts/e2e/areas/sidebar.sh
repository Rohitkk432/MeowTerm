area_sidebar() {
  T SID-01 "Sidebar: one tab row, selected, 220 wide"
  expect '.tabs==1 and .sidebar_w==220 and .sidebar_visible==true' "1 tab, sidebar 220"
  expect_el '[.elements[]|select(.role=="AXButton" and (.name|test("tab 1 of 1, selected")))]|length==1' "a selected tab row"
  shot SID-01-initial; E

  T SID-02 "Cmd+T adds a tab and selects it"
  key "cmd+t"; sleep_ms 600
  expect '.tabs==2' "2 tabs"
  expect_el '[.elements[]|select(.name|test("tab 2 of 2, selected"))]|length==1' "tab 2 selected"
  shot SID-02-two-tabs; E

  T SID-03 "Click the first tab row selects it"
  click_re "tab 1 of 2"; sleep_ms 400
  expect_el '[.elements[]|select(.name|test("tab 1 of 2, selected"))]|length==1' "tab 1 selected"; E

  T SID-04 "Right-click a tab opens the drawn menu inside the window"
  rclick_re "tab 1 of 2"; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="menu"' "overlay menu"
  shot SID-04-tab-menu; E

  T SID-05 "Escape closes the menu"
  key escape; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="none"' "no overlay"; E

  T SID-06 "Double-click a row edits its name in the row, Return commits"
  click_re "tab 1 of 2" "" 2; sleep_ms 600
  shot SID-06-rename-field
  key "cmd+a"; typ "build"; key return; sleep_ms 500
  expect_el '[.elements[]|select(.name|test("^build, tab 1 of 2"))]|length==1' "a row titled build"
  shot SID-06b-renamed; E

  T SID-07 "Tab menu: Move to group, New group makes a group header"
  rclick_re "tab 1 of 2"; sleep_ms 300
  shot SID-07a-menu-items
  click_re "^Move to group"; sleep_ms 400
  shot SID-07b-group-submenu
  click_re "^New group"; sleep_ms 700
  expect_el '[.elements[]|select(.name|test("[Gg]roup"))]|length>=1' "a group row"
  shot SID-07c-group; E

  T SID-09 "Sidebar toggle (Cmd+backslash) hides and shows it"
  key 'cmd+\'; sleep_ms 600
  expect '.sidebar_visible==false' "sidebar hidden"
  shot SID-09-hidden
  key 'cmd+\'; sleep_ms 600
  expect '.sidebar_visible==true' "sidebar back"; E

  T SID-11 "Cmd+B turns the rows into icons and back"
  key 'cmd+b'; sleep_ms 600
  expect '.sidebar_w<100 and .sidebar_visible==true' "narrow sidebar"
  shot SID-11-icons
  key 'cmd+b'; sleep_ms 600
  expect '.sidebar_w==220' "wide again"; E

  T SID-12 "View > Show Tabs, Top: no sidebar, tabs in the title row, rename there; and back"
  click_name title:more; click_re "^Show tabs in"; click_re "^Top"; sleep_ms 900
  expect '.sidebar_visible==false' "no sidebar"
  expect_el '[.elements[]|select(.name|test("tab [12] of 2"))]|length==2 and all(.[];.frame.y<40)' "both tabs in the title row"
  shot SID-12-top
  key "cmd+shift+r"; sleep_ms 500; key "cmd+a"; typ "on top"; key return; sleep_ms 500
  expect_el '[.elements[]|select(.name|test("^on top, tab"))]|length==1' "renamed on top"
  shot SID-12b-top-renamed
  click_name title:more; click_re "^Show tabs in"; click_re "^Sidebar"; sleep_ms 900
  expect '.sidebar_visible==true and .sidebar_w==220' "sidebar back"; E

  T SID-10 "Close mark on a hovered tab closes it"
  hover_re "tab 2 of 2"
  shot SID-10-hover
  p=$(xy_of_re "tab 2 of 2"); read -r hx hy <<<"$p"
  # The mark is centred 18 in from the row's right edge.
  cx=$(elements | jq -r '[.elements[]|select(.name|test("tab 2 of 2"))][0].frame|.x+.w-18')
  click_xy "$cx" "$hy"; sleep_ms 600
  # A shell that is still busy asks first, as in the reference design; that is the app working, so answer it.
  k=$(state | jq -r '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)')
  [ "$k" = "dialog" ] && dismiss_dialog Close
  expect '.tabs==1' "1 tab after the close mark (overlay after the click: $k)"; E
}
