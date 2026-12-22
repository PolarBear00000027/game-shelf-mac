#!/bin/bash
# Runs one Windows program in the free Wine setup. The Game Shelf app uses this for its tiles.
#
# usage: run-game.sh fast|compatible LOGFILE PROGRAM [ARGUMENTS...]
#   fast        Mach9, built for Apple Silicon (needs macOS 27)
#   compatible  WineCX 26.3, built from CrossOver's public source, through Rosetta
# PROGRAM is the Mac path of an .exe or .msi. It runs in its own folder.

BASE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$1"; LOG="$2"; PROGRAM="$3"; shift 3

mkdir -p "$(dirname "$LOG")"
exec >> "$LOG" 2>&1 < /dev/null
: > "$LOG"
echo "=== $(date) ==="
echo "Engine: $ENGINE"
echo "Program: $PROGRAM $*"

[ -f "$PROGRAM" ] || { echo "The program file is missing."; exit 66; }

export WINEDEBUG=-all
case "$ENGINE" in
  fast)
    WINE="$BASE/wine-mach9-0.8.1/wine/bin/wine"
    export WINEPREFIX="$BASE/prefix-mach9"
    export WINEDLLOVERRIDES="d3dx9_41=n,b"
    # Mach9 stretches older games to HDR by default, which washes out bright areas.
    export MTLD3D_CONFIG="color.hdr.enable=false"
    # Victoria II runs close to its 4 GB memory limit, so keep the spare graphics buffers small.
    # To go back to Wine's classic, slower graphics, which leave it more memory:
    #   export WINE_COMPATDB='exe=v2game.exe;d3d9=wined3d'
    case "$PROGRAM" in
      */v2game.exe)
        MTLD3D_CONFIG="$MTLD3D_CONFIG;memory.vbibRetentionCapMB=96;memory.pageboxPoolCapMB=16"
        # The speed-up helper for Victoria II (winmm.dll in the prefix, see tools/faster-victoria).
        # Remove this line to play without it.
        WINEDLLOVERRIDES="$WINEDLLOVERRIDES;winmm=n,b"
        ;;
    esac
    ;;
  compatible)
    WINE="$BASE/wine-cx26.3/wswine.bundle/bin/wine"
    export WINEPREFIX="$BASE/prefix-cx"
    export WINEMSYNC=1
    export WINEDLLOVERRIDES="d3dx9_41=n,b"
    export MVK_CONFIG_LOG_LEVEL=0
    ;;
  *) echo "Unknown engine: $ENGINE"; exit 64 ;;
esac
[ -x "$WINE" ] || { echo "The $ENGINE engine is missing: $WINE"; exit 67; }

cd "$(dirname "$PROGRAM")" || exit 66
NAME="$(basename "$PROGRAM")"
# "start /wait" lets macOS treat the program as an app of its own, waits for it to end and
# also opens .msi installers.
"$WINE" start /wait "$NAME" "$@"
STATUS=$?
echo "=== ended with code $STATUS at $(date) ==="
exit $STATUS
