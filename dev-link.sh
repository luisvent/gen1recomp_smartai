#!/usr/bin/env bash
# Symlink this mod into a gen1recomp checkout so the game loads it live.
#
#   ./dev-link.sh                    links into ../gen1recomp/mods/
#   ./dev-link.sh /path/to/game
#
# The loader resolves symlinked mod directories (see Loader:_discover), so
# edits here take effect in the game with no copying -- F5 reloads them.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
GAME="${1:-${GEN1RECOMP:-}}"

# No path given: find a checkout beside us.  The folder does not have to be
# called "gen1recomp" -- src/core/Data.lua is what identifies one.
if [ -z "$GAME" ]; then
  for dir in "$HERE"/../*/; do
    if [ -f "$dir/src/core/Data.lua" ]; then GAME="${dir%/}"; break; fi
  done
fi

[ -f "$GAME/src/core/Data.lua" ] || {
  echo "not a gen1recomp checkout: $GAME" >&2; exit 1; }

mkdir -p "$GAME/mods"
TARGET="$GAME/mods/smart_ai"
[ -L "$TARGET" ] && rm "$TARGET"
[ -e "$TARGET" ] && { echo "$TARGET exists and is not a symlink; move it first" >&2; exit 1; }

ln -s "$HERE" "$TARGET"
echo "linked $TARGET -> $HERE"
echo "run the game with: POKEPORT_DEV=1 love $GAME"
