# Game Shelf

Play Windows games on an Apple Silicon Mac with free Wine. Game Shelf is a small Mac app that shows
your games and starts them with one click. Behind it are two ready-made Wine engines, the Windows
version of Steam, and the scripts that tie them together.

![The Game Shelf window: a large picture of the selected game with a Play button, and a row of game covers below it](docs/game-shelf.jpg)

It began as a way to play **Victoria II** with the **Greater Flavor Mod** (GFM), and that is the game
it is tuned for and tested with most. It includes a helper that makes Victoria II faster, keeps it from
slowing down so much in a long sitting, and makes it comfortable to play on a trackpad.

## Who made this

Claude, the AI model made by Anthropic, wrote the code and these pages. The project's owner had the
idea, made the decisions and plays on it. It is a hobby project, shared as it is and without support.
It has only been used on one Mac so far, a MacBook Pro with an M5 chip.

## How fast it is

Victoria II with GFM, the 1836 Grand Campaign at top speed:

| Setup | Game days per second in 1836 | Main menu after |
|---|---|---|
| Compatible engine (built from CrossOver's public source) | 3.0 | about 68 s |
| Fast engine (Mach9) | 5.9 | about 20 s |
| **Fast engine with the speed-up helper** | **6.8** | about 20 s |

After 16 game years in one sitting, the Fast engine alone was down to 4.1 days per second. With the
helper it still did 5.6. [docs/notes.md](docs/notes.md) has all measurements and what they mean.

## Playing Victoria II on a trackpad

With the helper, the game understands a Mac trackpad:

| Gesture or key | What it does |
|---|---|
| **Slide two fingers** | Moves the map, or scrolls the list under the pointer |
| **Pinch** | Zooms the map around the pointer |
| **Tap Control** | Right-click, for example to send the selected armies somewhere |
| **Hold Option and move the pointer** | Draws a box around armies or drags a slider, without pressing |
| **=** | Speeds the game up, like +, which needs Shift on most keyboards |

A click that slips a little still counts as a click, and brushing the edge of the screen no longer moves
the map. The wheel of a mouse zooms as before. The [helper's page](tools/faster-victoria/README.md) has
the details, and says how to turn this off.

## What you need

- A Mac with Apple silicon and macOS 27 or newer
- Apple's command line tools: `xcode-select --install`
- Rosetta, only for Steam and the Compatible engine: `softwareupdate --install-rosetta`
- Your own copy of each game. Victoria II needs version 3.04 (with Heart of Darkness) for GFM and for
  the helper.

This project contains no game files, no Microsoft files and no Wine engines. The steps below get them
from their makers or from your own copy of the game.

## Setup

Everything lives in one folder. The app and the scripts find each other there, so it can have any name
and place. Open Terminal and go through the steps in order.

**1. Get this project.** Copy its address from the green **Code** button above, then:

```
git clone ADDRESS "$HOME/Documents/Game Shelf"
cd "$HOME/Documents/Game Shelf"
```

**2. Get the Fast engine,** [Mach9](https://github.com/athei/mach9) 0.8.1:

```
curl -LO https://github.com/athei/mach9/releases/download/v0.8.1/wine-v0.8.1-macos-arm64.tar.xz
echo "8919bf14223fe977c82be975122d651f3c5d4e9508d28d2f9ad1a7598b933a25  wine-v0.8.1-macos-arm64.tar.xz" | shasum -a 256 -c
mkdir wine-mach9-0.8.1 && tar -xJf wine-v0.8.1-macos-arm64.tar.xz -C wine-mach9-0.8.1
WINEPREFIX="$PWD/prefix-mach9" wine-mach9-0.8.1/wine/bin/wine wineboot -u
```

The second line must answer `OK`. Do not change anything inside the engine's `wine.app`: it is signed.

**3. Get the Compatible engine,** a
[build of WineCX 26.3](https://github.com/diacunap/wine-cx-sikarugir). Steam needs it. Skip this step
if you only want Victoria II and already have its Windows files.

```
curl -LO https://github.com/diacunap/wine-cx-sikarugir/releases/download/WS12WineCX26.3_2/WS12WineCX26.3_2.tar.xz
echo "be5f5e0f3189140c18c9c93ab22978a2209cb2969ed3c784ecbdc21fe82d8db8  WS12WineCX26.3_2.tar.xz" | shasum -a 256 -c
mkdir wine-cx26.3 && tar -xJf WS12WineCX26.3_2.tar.xz -C wine-cx26.3
WINEPREFIX="$PWD/prefix-cx" WINEMSYNC=1 wine-cx26.3/wswine.bundle/bin/wine wineboot -u
```

**4. Build the app:**

```
tools/game-shelf/build.sh
```

Open **Game Shelf** in the same folder. macOS asks once whether it may use your Documents folder. The
**+** button adds any Windows game you already have.

For Steam and Victoria II, go on with the next two parts.

## Steam

1. Download Valve's installer and run it:
   ```
   curl -LO https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe
   WINEPREFIX="$PWD/prefix-cx" WINEMSYNC=1 wine-cx26.3/wswine.bundle/bin/wine SteamSetup.exe /S
   ```
2. Steam's windows stay black under Wine without a small fix, `tools/steam-ui-fix`. Build it with
   [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) and install it:
   ```
   (cd tools/steam-ui-fix && x86_64-w64-mingw32-clang -shared -O2 -o winmm.dll winmm_proxy.c winmm.def)
   S32="$PWD/prefix-cx/drive_c/windows/system32"
   mv "$S32/winmm.dll" "$S32/winmm.dll.wine-placeholder"
   cp wine-cx26.3/wswine.bundle/lib/wine/x86_64-windows/winmm.dll "$S32/winmm_orig.dll"
   cp tools/steam-ui-fix/winmm.dll "$S32/winmm.dll"
   WINEPREFIX="$PWD/prefix-cx" wine-cx26.3/wswine.bundle/bin/wine reg add \
     'HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides' /v winmm /t REG_SZ /d native,builtin /f
   ```
   It changes no Steam files, so Steam keeps updating itself.
3. Open Steam from Game Shelf and sign in. The first start downloads about 330 MB before any window
   appears. Games you install in Steam show up on the shelf.

## Victoria II

1. **The game.** Install Victoria II in Steam as above, then copy it to where the scripts look for it:
   ```
   mkdir game
   cp -cR "prefix-cx/drive_c/Program Files (x86)/Steam/steamapps/common/Victoria 2" game/
   ```
   For GFM, download [version 3.0](https://github.com/Historical-Expansion-Mod/Greater-Flavor-Mod/releases)
   and put its `GFM` folder and `GFM.mod` into `game/Victoria 2/mod`.
2. **Microsoft's D3DX9.** With Wine's own version, the game stops at "Loading Map-Sprites". Microsoft's
   comes with the game, in its `dx` folder:
   ```
   for P in prefix-mach9 prefix-cx; do
     D="$P/drive_c/windows/syswow64"; [ -d "$D" ] || continue
     mv "$D/d3dx9_41.dll" "$D/d3dx9_41.dll.wine-placeholder"
     tar -xOf "game/Victoria 2/dx/Mar2009_d3dx9_41_x86.cab" d3dx9_41.dll > "$D/d3dx9_41.dll"
   done
   ```
3. **The helper** (recommended), for more speed and the trackpad controls. The start scripts turn it on
   when it is there:
   ```
   tools/faster-victoria/build.sh
   D=prefix-mach9/drive_c/windows/syswow64
   mv "$D/winmm.dll" "$D/winmm_orig.dll"
   cp tools/faster-victoria/winmm.dll tools/faster-victoria/trackpad.so "$D/"
   ```
   It works in memory only and changes no game or mod file.
   [Its own page](tools/faster-victoria/README.md) explains what it does and how to switch it off. If
   you already have an older version of the helper, leave out the line with `mv`.
4. **GFM's loading screens.** They are stored in a way that takes minutes to load on the Compatible
   engine. This keeps the originals in `backups` and converts them:
   ```
   L="game/Victoria 2/mod/GFM/gfx/loadingscreens"; B=backups/GFM-loadingscreens
   mkdir -p "$B" && cp "$L"/load_[1-6].dds "$B"
   for N in 1 2 3 4 5 6; do python3 tools/dds_fix.py "$B/load_$N.dds" "$L/load_$N.dds"; done
   ```

To play, start **Victoria II, Greater Flavor Mod** on the shelf. Click **Single Player**, choose **The
Grand Campaign** at the top left for the 1836 start, pick a country and click **Play**.

Saves are in `Documents/Paradox Interactive/Victoria II`, outside this project's folder.

**Tips**

- Setting `autosave="YEARLY"` in that folder's `GFM/settings.txt` halves the number of autosave pauses,
  which take 2 to 3 seconds each. A crash can then cost up to a year of play.
- The game has a memory limit of 4 GB. In a very long sitting, save and restart it now and then: every
  8 game years or so without the helper. With it, 16 game years in one sitting were no problem.
- The helper has not been tried in multiplayer.

## If a game does not start

- Open the **...** menu of the game in Game Shelf, switch **Engine** from Fast to Compatible and try
  again. **Show Log** in the same menu often tells what went wrong.
- Some Steam games only run when Steam starts them. Game Shelf does that for every game it finds in
  Steam, so those always use the Compatible engine.
- After an update of GFM, repeat step 4 of the Victoria II part.

**Run an Installer** and **Change Cover** in the app are not tested yet. Apple is removing most of
Rosetta in macOS 28. The Fast engine does not need it, but Steam and the Compatible engine still do.

## Privacy

Game Shelf downloads nothing and sends nothing anywhere. It reads covers from files already on your
Mac, and keeps your list of games in `library.json` in its own folder.

## Removing it

Delete the folder. Your saves in Documents stay.

## Credits

- [Wine](https://www.winehq.org) and [CodeWeavers](https://www.codeweavers.com), whose work makes all
  of this possible
- [Mach9](https://github.com/athei/mach9), the Fast engine, and
  [FEX](https://fex-emu.com), the translator inside it
- [wine-cx-sikarugir](https://github.com/diacunap/wine-cx-sikarugir), the build of the Compatible engine
- The [Greater Flavor Mod](https://github.com/Historical-Expansion-Mod/Greater-Flavor-Mod) team
- The [EU5-on-Mac community guide](https://gist.github.com/cameronwlewis/a0e2a06b026b4e6537dabb6312378b92),
  where the idea for the Steam window fix comes from

The painting in the picture above is Adolph Menzel's *Iron Rolling Mill* (1875).

## Licence

The code in this project is under the [MIT licence](LICENSE). The engines, Steam, the games and the mod
are not part of it and have their own licences.

This is an unofficial fan project. It is not made, checked or approved by Paradox Interactive, Valve,
CodeWeavers, Apple or the makers of Mach9 and GFM. Game names belong to their owners.
