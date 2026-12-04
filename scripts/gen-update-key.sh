#!/bin/sh
# One-time setup of the update signing key. Creates an Ed25519 key OUTSIDE the repository
# (default ~/.config/meowterm-release/ed25519.key, mode 600) and writes its PUBLIC half into
# src/app/update_pubkey.zig, which is built into the app. Commit that one file. Back the key file up
# somewhere safe (a password manager, an encrypted disk): without it no update can be signed, and
# every installed copy would need a new hand install. The private key is never printed or committed.
# usage: scripts/gen-update-key.sh [key-file]
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
KEY=${1:-${MEOWTERM_UPDATE_KEY:-$HOME/.config/meowterm-release/ed25519.key}}
case "$KEY" in "$ROOT"/*) echo "gen-update-key: the key must live outside the repository" >&2; exit 1 ;; esac
TOOL=$ROOT/zig-out/bin/meowterm-update-sign
[ -x "$TOOL" ] || zig build
[ -x "$TOOL" ] || { echo "gen-update-key: $TOOL was not built" >&2; exit 1; }
if [ -e "$KEY" ]; then echo "gen-update-key: $KEY already exists; not overwriting it" >&2; exit 1; fi
mkdir -p "$(dirname "$KEY")"
chmod 700 "$(dirname "$KEY")"
PUB=$("$TOOL" keygen "$KEY")
cat > "$ROOT/src/app/update_pubkey.zig" <<ZIG
//! The Ed25519 public key that update signatures are checked against, as 64 lower case hex digits.
//! Written by scripts/gen-update-key.sh. A public key is not a secret; the private key stays outside the repository.
pub const hex = "$PUB";
ZIG
echo "public key: $PUB"
echo "key file:   $KEY  (back it up; it is not in the repository)"
echo "next: commit src/app/update_pubkey.zig, then build and release the first updater-capable version."
