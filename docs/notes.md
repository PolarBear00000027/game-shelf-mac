# Measurements and notes

How the numbers in the README were measured, and what was learned on the way. Everything here comes
from one Mac, a MacBook Pro with an M5 chip, playing Victoria II 3.04 with the Greater Flavor Mod 3.0.

## Measured results

1836 Grand Campaign with GFM at top speed, first game year, on macOS 27:

| Engine | Game days per second | Main menu after |
|---|---|---|
| WineCX 26.3 | 3.0 | 67 to 69 s |
| Mach9, classic graphics | 4.8 to 5.0 | about 22 s |
| **Mach9, its own graphics (what the scripts use)** | **5.4 to 6** | about 20 s |

Earlier, on macOS 26 with the 1830 scenario, stock Wine 11.23 with CodeWeavers' fix (see the end) managed about
2.2 days per second and WineCX about 3.2. Turning msync or threaded graphics off made no
measurable difference there.

Mach9 ran for about three and a half game years with each kind of graphics without a crash, and
saving and reloading worked. With the speed-up helper it ran from 1836 to 1851 in one sitting. Later
years are not tested yet.

## The speed-up helper, year by year

One sitting from 1836 to 1851 as Morocco at top speed, with event pop-ups clicked away by a script:

| Year | Days per second without | with | Free memory without | with |
|---|---|---|---|---|
| 1836 | 5.9 | 6.8 | 850 MB | 989 MB |
| 1839 | 5.0 | 6.0 | 691 MB | 919 MB |
| 1842 | 4.8 | 6.1 | 597 MB | 866 MB |
| 1847 | 4.2 | 5.9 | 438 MB | 794 MB |
| 1849 | 4.4 | 5.8 | 375 MB | 742 MB |
| 1851 | 4.1 | 5.6 | 344 MB | 725 MB |

Free memory is what was left at the end of the year. The helper was also checked
against the original: 40 million blocks of memory, 4 million numbers, 217,000 names and more than
9 million capital look-ups, all without a mistake. Loading a save, and loading a second one in the same
sitting, worked too.

## The trackpad controls

They were tested in a hidden copy of the game with made-up gestures, and then played by hand.

- A slide of two fingers moves the map as far as the fingers move, to within a point or two. After a
  pinch, the spot under the pointer is still there.
- About 2,500 random gestures, clicks and keys caused no crash and no strange jump of the map. The last
  of these runs had the clock at top speed, for nine months of game time.
- They cost no speed that could be measured: 6.7 to 7.3 game days per second with them and 6.3 to 6.9
  without, in short runs from a save of January 1835.
- They work with GFM and without mods.

## Why Mach9 is faster

Victoria II does nearly all its work on one thread. Under Rosetta, a profile showed about 81% of
that thread's time inside Rosetta's own helper routines and only about 10% in the game's
translated code. About a third of the game's floating-point code is old x87 math, which Rosetta
emulates slowly. Mach9 is built for Apple Silicon, so Wine itself needs no translating, and its
x86 emulator (FEX) runs x87 math at reduced precision by default, which is much quicker.

## Graphics and memory

Clicks and army orders only show up when the game draws its next frame, so slow frames feel like
slow clicks. At top speed in 1836:

| | Frames per second | Time spent in freezes over 0.1 s |
|---|---|---|
| Wine's classic graphics (wined3d) | about 17 | 22 to 36% |
| Mach9's own graphics (mtld3d) | about 45 | about 4% |

The scripts therefore use mtld3d. It keeps copies of the map and textures inside the game's 4 GB
address space, so less memory is left:

| Free memory | Early in the game | August to November 1839 |
|---|---|---|
| wined3d | 1413 MB (main menu) | 1034 MB |
| mtld3d, default settings | 877 MB (main menu) | 528 MB |
| mtld3d, as the scripts set it | 909 MB (spring 1836) | 704 MB |

The scripts set `MTLD3D_CONFIG` to keep its spare buffers small
(`memory.vbibRetentionCapMB=96;memory.pageboxPoolCapMB=16`), which costs no speed, and to turn off
HDR, which washes out bright areas. Free memory falls by roughly 60 to 70 MB per game year with
either kind of graphics, measured without the speed-up helper. Restarting and loading a July 1839 autosave brought it back to 1004 MB.

To go back to the classic graphics, add this to `launch.sh`, and to the `fast` part of
`run-game.sh`: `export WINE_COMPATDB='exe=v2game.exe;d3d9=wined3d'`

## Stock Wine

Stock Wine 11.23 crashes 32-bit games under Rosetta (WineHQ bugs
[60034](https://bugs.winehq.org/show_bug.cgi?id=60034) and 60494). WineCX already includes CodeWeavers'
fix for it, and Mach9 does not need it.
