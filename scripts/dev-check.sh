#!/bin/bash
# Quits MeowTerm Dev normally, waits until it has exited, opens the new dev build and prints what to look at.
# Touches only "MeowTerm Dev" (bundle id dev.rohit.meowterm.dev), never /Applications/MeowTerm.app.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/zig-out-dev/MeowTerm Dev.app"
# "is running" does not launch the app, and matches the Dev bundle id only (not a process whose command line holds a path).
running() { [ "$(osascript -e 'application id "dev.rohit.meowterm.dev" is running' 2>/dev/null)" = "true" ]; }
[ -d "$APP" ] || { echo "No dev build at $APP (run the dev build first)"; exit 1; }

if running; then
  osascript -e 'tell application id "dev.rohit.meowterm.dev" to quit'
  for _ in $(seq 1 60); do
    running || break
    sleep 0.5
  done
  if running; then
    echo "MeowTerm Dev did not quit in 30 s (a dialog may be open). Close it and run this again."
    exit 1
  fi
fi

open "$APP"
echo "Check in MeowTerm Dev:"
echo "1. No bottom bar. Sidebar footer: a short 'CPU 11% · 12.2G' line. Hover it for the System usage card."
echo "2. System usage card and agent usage card: smaller, and the Memory row fits ('12.2/16.0 GB · 76%')."
echo "3. Sidebar tiles: Claude (real mark on cream), Kiro ghost, shell prompt, git/vim/docker/node coloured."
echo "4. No bar or dot between the sidebar and the terminal. Drag that spot: the sidebar still resizes."
echo "5. Themes: pick MeowTerm and Save (Midnight Ink stays). A light/dark pair keeps your own themes."
echo "6. Settings > Tabs: Compact usage cards, Redrawn brand tiles, No bar beside the sidebar each switch off."
