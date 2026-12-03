area_menus() {
  T MNU-01 "Main menu has File, Edit, View, Agent, Board, Terminal, Window"
  menus > "$OUT/menus.json"
  jq -e '[.menus[].title]|index("File") and index("Edit") and index("View") and index("Agent") and index("Board") and index("Terminal") and index("Window")' "$OUT/menus.json" >/dev/null || CHECK_ERR="${CHECK_ERR}top-level menus missing; "; E

  T MNU-02 "File > New Tab adds a tab through the menu"
  n0=$(state | jq '.tabs'); menu "File/New Tab"; sleep_ms 600
  expect ".tabs==$((n0+1))" "one more tab"; E

  T MNU-03 "View > Toggle Sidebar through the menu"
  menu "View/Toggle Sidebar"; expect '.sidebar_visible==false' "hidden"
  menu "View/Toggle Sidebar"; expect '.sidebar_visible==true' "shown"; E

  T MNU-04 "Context menu of a tab (kit menu, 280 wide)"
  rclick_re "tab 1 of"; sleep_ms 400
  expect_el '[.elements[]|select(.role=="AXMenu" or .role=="AXMenuItem")]|length>3' "menu items listed"
  shot MNU-04-tab-menu; key escape; E
}
