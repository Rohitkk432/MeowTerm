fv() { # ID title file shotname
  T "$1" "$2"
  dismiss_dialog 'Keep.*'; key escape
  open_file "$PROJ/$3"; sleep_ms 1200
  expect "(.tab_title|ascii_downcase)==(\"$(basename "$3")\"|ascii_downcase)" "the active tab is $(basename "$3")"
  expect '(.window as $w|[.windows[]|select(.number==$w)][0].overlay)=="none"' "no overlay over the file"
  shot "$1-$4"; E
}
area_fileview() {
  fv FIL-01 "Code file (zig) with line numbers and colours" src/main.zig code
  T FIL-02 "Cmd+F opens the find bar, typing counts matches"
  key "cmd+f"; typ "filler"; sleep_ms 600
  shot FIL-02-find; key escape; E
  T FIL-03 "Cmd+P quick open lists files"
  key "cmd+p"; sleep_ms 700; typ "main"; sleep_ms 500
  shot FIL-03-quickopen; key escape; E
  T FIL-04 "Go to line (Ctrl+G, 40)"
  key "ctrl+g"; sleep_ms 500; typ "40"; key return; sleep_ms 500
  shot FIL-04-line40; E
  fv FIL-05 "Markdown preview: table, quotes, code blocks, list, picture" README.md markdown
  T FIL-06 "Markdown source view (Shift+Cmd+V)"
  key "cmd+shift+v"; sleep_ms 700
  shot FIL-06-markdown-source; key "cmd+shift+v"; E
  fv FIL-07 "JSON tree" data.json json
  fv FIL-08 "JSON Lines" lines.jsonl jsonl
  fv FIL-09 "CSV grid" table.csv csv
  fv FIL-10 "Tall image fits with margins" pic.png image-tall
  fv FIL-11 "Wide image" wide.png image-wide
  fv FIL-12 "Plain text" notes.txt text
  fv FIL-13 "Same file name in two folders shows the folder hint" a/index.txt dup-a
  T FIL-14 "The second file of that name shows its own folder"
  open_file "$PROJ/b/index.txt"
  expect_el '[.elements[]|select(.name|test("^index.txt, tab"))]|length>=1' "a row for index.txt"
  shot FIL-14-dup-b; E
}
