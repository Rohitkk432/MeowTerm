area_panel() {
  T PAN-01 "Ctrl+\` shows the bottom terminal panel"
  key 'ctrl+`'; sleep_ms 900
  expect '.panel==true' "panel visible"
  shot PAN-01-panel; E

  T PAN-02 "Ctrl+Shift+~ adds a second panel shell (list appears)"
  key 'ctrl+shift+~'; sleep_ms 900
  shot PAN-02-two-shells; E

  T PAN-03 "Hover the panel header shows button tooltips"
  read -r px py pw ph <<<"$(class_frame MTPanelView)"
  [ -n "${px:-}" ] && [ "$px" != "null" ] && hover_xy "$(python3 -c "print($px+$pw-40)")" "$(python3 -c "print($py+14)")"
  shot PAN-03-panel-hover; E

  T PAN-04 "Ctrl+\` hides the panel"
  key 'ctrl+`'; sleep_ms 600
  expect '.panel==false' "panel hidden"; E
}
