#!/bin/bash
# Launches Victoria II with the Greater Flavor Mod.
#
# Engine: Mach9 0.8.1 (github.com/athei/mach9), a Wine built for Apple Silicon. It needs
# macOS 27 or newer and does not use Rosetta. Its own translator (FEX) runs the game's old
# x87 math fast: about 60% more game days per second than the WineCX 26.3 engine.
#
# Previous launcher, in case this one misbehaves (copy it over this file):
#   launch-cx26.3.sh     WineCX 26.3 engine, through Rosetta

BASE="$(cd "$(dirname "$0")" && pwd)"
WINE="$BASE/wine-mach9-0.8.1/wine/bin/wine"
GAME="$BASE/game/Victoria 2"
LOG="$BASE/logs/last-run.log"

export WINEPREFIX="$BASE/prefix-mach9"
export WINEDEBUG=-all
# Microsoft's D3DX9 (copied into the prefix); Wine's own version stops the game at
# "Loading Map-Sprites". winmm is the speed-up helper for Victoria II (winmm.dll in the prefix,
# see tools/faster-victoria); remove ";winmm=n,b" to play without it.
export WINEDLLOVERRIDES="d3dx9_41=n,b;winmm=n,b"
# Graphics: Mach9's own Direct3D 9 (mtld3d). At top game speed it draws about 45 frames a
# second, against about 17 with Wine's classic one, so clicks and army orders respond sooner.
# It uses more of the game's 4 GB memory limit, so its spare buffers are kept small. Memory
# still fills up slowly during a long sitting; saving and restarting the game clears it.
# HDR is off because it washes out bright areas. To go back to the classic graphics:
#   export WINE_COMPATDB='exe=v2game.exe;d3d9=wined3d'
export MTLD3D_CONFIG="color.hdr.enable=false;memory.vbibRetentionCapMB=96;memory.pageboxPoolCapMB=16"

mkdir -p "$BASE/logs"
{
  echo "=== $(date) ==="
  "$WINE" --version
} > "$LOG" 2>&1

cd "$GAME" || { echo "Game folder not found: $GAME" >> "$LOG"; exit 1; }
# "start /wait" makes macOS treat the game as an app of its own, with Game Mode.
"$WINE" start /wait v2game.exe -mod=mod/GFM.mod >> "$LOG" 2>&1
echo "=== exited with code $? at $(date) ===" >> "$LOG"
