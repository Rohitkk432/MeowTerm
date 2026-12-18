#!/usr/bin/env bash
# Open MeowTerm Dev as a brand-new user, in a throwaway HOME, beside the normal MeowTerm Dev.
# Usage: scripts/dev-fresh.sh [--reset] [--keep-agents] [--direct]
#   (default)      reuse the fresh home (second run = returning user) and launch a separate instance
#   --reset        delete ONLY the fake home (exact expected path), then exit
#   --keep-agents  link nothing; just explain how to share agent data (never done automatically)
#   --direct       exec the binary instead of open(1) (macOS permissions then follow the launching terminal)
# See docs/dev-fresh.md. No source edits needed: the Dev build derives every path from $HOME.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/zig-out-dev/MeowTerm Dev.app"
FAKE="$HOME/Developer/tmp/meowterm-fresh-home"   # the only folder this script creates or deletes
RESET=0; KEEP=0; DIRECT=0
for a in "$@"; do
  case "$a" in
    --reset) RESET=1 ;;
    --keep-agents) KEEP=1 ;;
    --direct) DIRECT=1 ;;
    -h|--help) sed -n 2,8p "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

# pids of instances started with our fake HOME (reads the environment of your own processes only)
running_pids() { ps eww -ax -o pid=,command= | grep -F "HOME=$FAKE " | grep -F "MeowTerm Dev" | grep -v grep | awk '{print $1}' || true; }

if [ "$RESET" = 1 ]; then
  [ "$FAKE" = "$HOME/Developer/tmp/meowterm-fresh-home" ] || { echo "refusing: unexpected path $FAKE" >&2; exit 1; }
  echo "fake home: $FAKE"
  if [ ! -e "$FAKE" ] && [ ! -L "$FAKE" ]; then echo "nothing to reset"; exit 0; fi
  [ ! -L "$FAKE" ] || { echo "refusing: $FAKE is a symlink" >&2; exit 1; }
  p="$(running_pids | tr '\n' ' ')"
  [ -z "${p// /}" ] || { echo "refusing: the fresh instance is still running (pid $p). Quit it with Cmd+Q first." >&2; exit 1; }
  rm -rf -- "$FAKE"
  echo "deleted $FAKE"
  exit 0
fi

[ -d "$APP" ] || { echo "not found: $APP (build with: zig build -Ddev=true --prefix zig-out-dev)" >&2; exit 1; }

first=0; [ -d "$FAKE" ] || first=1
mkdir -p "$FAKE/tmp" "$FAKE/xdg" "$FAKE/Library/Application Support" "$FAKE/Library/Logs" "$FAKE/Library/Caches"
chmod 700 "$FAKE"

if [ "$KEEP" = 1 ]; then
  cat <<MSG
--keep-agents: nothing is linked. Agents are not found in the fresh home on purpose.
To share one agent's data yourself (read-write for that agent, so only do it knowingly):
  ln -s ~/.claude "$FAKE/.claude"      # Claude history, settings and sign-in files
  ln -s ~/.codex  "$FAKE/.codex"
  ln -s ~/.kiro   "$FAKE/.kiro"
MSG
fi

# Clear the agent location variables so nothing points back at the real folders.
ENVS=(
  --env "HOME=$FAKE"
  --env "XDG_CONFIG_HOME=$FAKE/xdg"
  --env "TMPDIR=$FAKE/tmp/"
  --env "CLAUDE_CONFIG_DIR=$FAKE/.claude"
  --env "CODEX_HOME=$FAKE/.codex"
  --env "ZDOTDIR=$FAKE"
)

echo "fake home : $FAKE ($([ $first = 1 ] && echo 'new user' || echo 'returning user'))"
if [ "$DIRECT" = 1 ]; then
  env HOME="$FAKE" XDG_CONFIG_HOME="$FAKE/xdg" TMPDIR="$FAKE/tmp/" CLAUDE_CONFIG_DIR="$FAKE/.claude" \
      CODEX_HOME="$FAKE/.codex" ZDOTDIR="$FAKE" \
      nohup "$APP/Contents/MacOS/meowterm" >"$FAKE/tmp/launch.out" 2>&1 &
  echo "launched directly, pid $!"
else
  open -n "${ENVS[@]}" "$APP"
fi

# open(1) env passing is inferred, not proven: confirm the app really used the fake home.
data="$FAKE/Library/Application Support/MeowTerm Dev"
for _ in $(seq 1 20); do [ -d "$data" ] && break; sleep 1; done
if [ -d "$data" ]; then
  echo "ok: the instance created $data"
else
  echo "WARNING: no data folder appeared under the fake home after 20 s." >&2
  echo "         The app may have ignored HOME and used your real folders. Quit it, and retry with --direct." >&2
fi

cat <<MSG
data      : $data
logs      : $FAKE/Library/Logs/MeowTerm/meowterm-dev.log
quit      : focus the fresh window and press Cmd+Q (it is the instance whose process env has HOME=$FAKE)
find pid  : ps eww -ax -o pid=,command= | grep -F 'HOME=$FAKE ' | grep -F 'MeowTerm Dev'
start over: scripts/dev-fresh.sh --reset   (after quitting)
not isolated: macOS permissions (TCC), Keychain, network. See docs/dev-fresh.md.
MSG
