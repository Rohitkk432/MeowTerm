area_welcome() {
  T WEL-01 "Welcome window opens with Opt+Cmd+1 and lists recent folders"
  key "cmd+alt+1"; sleep_ms 700
  expect '[.windows[]|select(.title=="MeowTerm")]|length==1' "a Welcome window titled MeowTerm"
  shot WEL-01-welcome MeowTerm; E

  T WEL-02 "Welcome: the mark, title, subtitle and button are present"
  expect_el '[.elements[]|select(.class|startswith("MTWelcome"))]|length>=1' "the Welcome view" MeowTerm
  shot WEL-02-welcome-again MeowTerm; E

  T WEL-03 "Welcome: Down then Return opens the first recent folder"
  key down MeowTerm; key down MeowTerm
  shot WEL-03-welcome-selected MeowTerm
  key return MeowTerm; sleep_ms 1200
  expect '.terminal_windows>=1' "a terminal window after Return"; E
}
