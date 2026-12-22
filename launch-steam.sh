#!/bin/bash
# Starts the Windows version of Steam in the free Wine setup (same engine and prefix as
# the Victoria II launcher). Extra options are passed on, e.g. "-applaunch 1775550" to start
# a game or "-shutdown" to close Steam. Games installed here land in
# prefix-cx/drive_c/Program Files (x86)/Steam/steamapps/common.

BASE="$(cd "$(dirname "$0")" && pwd)"
WINE="$BASE/wine-cx26.3/wswine.bundle/bin/wine"
LOG="$BASE/logs/steam-last-run.log"

export WINEPREFIX="$BASE/prefix-cx"
export WINEMSYNC=1
export WINEDEBUG=-all
# .NET stays on here: some Steam games start through a .NET launcher.
export WINEDLLOVERRIDES="d3dx9_41=n,b"
export MVK_CONFIG_LOG_LEVEL=0

mkdir -p "$BASE/logs"
echo "=== $(date) ===" > "$LOG"
cd "$WINEPREFIX/drive_c/Program Files (x86)/Steam" || exit 1
# Steam's built-in browser (CEF) is more reliable under Wine without its sandbox and GPU
# compositing.
"$WINE" steam.exe -no-cef-sandbox -cef-disable-gpu-compositing -cef-disable-gpu "$@" >> "$LOG" 2>&1
echo "=== exited with code $? at $(date) ===" >> "$LOG"
