area_dialogs() {
  T DLG-01 "Closing a tab with a running command asks inside the window"
  typ "sleep 100"; key return; sleep_ms 800
  key "cmd+w"; sleep_ms 600
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="dialog"' "confirm dialog"
  shot DLG-01-confirm; E

  T DLG-02 "Escape cancels the dialog; the tab stays"
  key escape; sleep_ms 400
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="none"' "no overlay"; E
  dismiss_dialog 'Keep.*'
  key "ctrl+c"

  T DLG-03 "Rename Tab (Cmd+Shift+R) edits the name in the sidebar row, no dialog"
  key "cmd+shift+r"; sleep_ms 600
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="none"' "no dialog, the field is in the row"
  shot DLG-03-inline-rename; key escape; E

  T DLG-04 "New Board (Cmd+Shift+B)"
  key "cmd+shift+b"; sleep_ms 1000
  shot DLG-04-board; E
}
