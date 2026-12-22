#!/bin/bash
# Launches Victoria II with the Greater Flavor Mod.
#
# Engine: WineCX 26.3 (Wine 11.0 built from CodeWeavers' public CrossOver 26.3
# source, from github.com/diacunap/wine-cx-sikarugir release WS12WineCX26.3_2).
# It includes msync (fast thread syncing) and the Rosetta 32-bit fix, and runs
# Victoria II about 45% faster in-game than stock Wine 11.23.

BASE="$(cd "$(dirname "$0")" && pwd)"
WINE="$BASE/wine-cx26.3/wswine.bundle/bin/wine"
GAME="$BASE/game/Victoria 2"
LOG="$BASE/logs/last-run.log"

export WINEPREFIX="$BASE/prefix-cx"
export WINEMSYNC=1                 # CrossOver's Mach-semaphore thread syncing
export WINEDEBUG=-all              # quieter and slightly faster; use "fixme-all" when debugging
# mscoree= : no .NET needed; stops the Mono install prompt
# d3dx9_41=n : use Microsoft's D3DX9 (from the game's own dx folder); Wine's own
#              version stalls the game at "Loading Map-Sprites"
export WINEDLLOVERRIDES="mscoree=;d3dx9_41=n,b"
export MVK_CONFIG_LOG_LEVEL=0      # silence MoltenVK info messages

mkdir -p "$BASE/logs"
{
  echo "=== $(date) ==="
  "$WINE" --version
} > "$LOG" 2>&1

cd "$GAME" || { echo "Game folder not found: $GAME" >> "$LOG"; exit 1; }
"$WINE" v2game.exe -mod=mod/GFM.mod >> "$LOG" 2>&1
echo "=== exited with code $? at $(date) ===" >> "$LOG"
