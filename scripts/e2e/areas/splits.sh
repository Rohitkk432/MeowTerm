area_splits() {
  T SPL-01 "Cmd+D splits the pane to the right"
  key "cmd+d"; sleep_ms 800
  expect_el '[.elements[]|select(.class=="MTSurfaceView" and .role=="view")]|length==2' "two terminal views"
  shot SPL-01-split-right; E

  T SPL-02 "Cmd+Shift+D splits the focused pane downward"
  key "cmd+shift+d"; sleep_ms 800
  expect_el '[.elements[]|select(.class=="MTSurfaceView" and .role=="view")]|length==3' "three terminal views"
  shot SPL-02-split-down; E

  T SPL-03 "Divider drag moves the split"
  read -r sx sy sw sh <<<"$(class_frame MTSurfaceView)"
  drag_xy "$(python3 -c "print($sx+$sw)")" 300 "$(python3 -c "print($sx+$sw-120)")" 300
  shot SPL-03-divider-dragged; E

  T SPL-04 "Typing reaches the focused pane (ghostty_surface_key)"
  typ "echo e2e-marker"; key return; sleep_ms 600
  shot SPL-04-typed
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].focus)=="MTSurfaceView"' "terminal focused"; E

  # Back to one pane, never closing the window: each close is confirmed (an idle shell counts as running).
  local k=0 n
  n=$(elements | jq '[.elements[]|select(.class=="MTSurfaceView" and .role=="view")]|length')
  while [ "$n" -gt 1 ] && [ $k -lt 6 ]; do
    key "cmd+w"; dismiss_dialog Close; sleep_ms 400
    n=$(elements | jq '[.elements[]|select(.class=="MTSurfaceView" and .role=="view")]|length'); k=$((k+1))
  done
}
