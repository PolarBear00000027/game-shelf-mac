# Faster Victoria II

A small helper that makes Victoria II (version 3.04, `v2game.exe`) run faster under Wine, most of all
in long sittings, and comfortable to play on a Mac trackpad. It works in memory only and changes no
game or mod file.

For speed it does three things:

1. It hands out the game's memory itself, so that objects of the same kind lie side by side. The
   processor then waits less often for memory, and more of the game's 4 GB stays free.
2. It replaces three small routines that the game calls millions of times a day (64-bit division,
   decimal to whole number, name look-up) with shorter ones that give the same results.
3. It remembers each country's capital. The game looks that up by walking through a list that gets
   longer the longer you play, which slows a long sitting down more and more.

Measured on a MacBook Pro M5 with the Greater Flavor Mod, one sitting from 1836 to 1851 at top speed:

|                                   | without | with |
|-----------------------------------|--------:|-----:|
| game days per second in 1836      | 5.9     | 6.8  |
| game days per second in 1851      | 4.1     | 5.6  |
| free memory at the end            | 344 MB  | 725 MB |

## Playing on a trackpad

| Gesture or key | What it does |
|---|---|
| slide two fingers | moves the map as far as the fingers move; over a list it scrolls the list |
| pinch | zooms the map around the pointer (so does sliding with Command held) |
| tap Control | right-click, for example to send the selected armies somewhere; so does Control with a click on the map |
| hold Option and move the pointer | holds the left button without pressing: draws a box around armies, drags a slider |
| = | speeds the game up, like +, which needs Shift on most keyboards |

A click that slips a little stays a click instead of drawing a box, and the map only starts to move at
the edge of the screen once the pointer has rested there for a quarter of a second. Which way the map
goes follows the "Natural scrolling" switch in the Mac's settings, and the game's own sliders for
scroll and zoom speed still count. The wheel of a mouse zooms as before.

Wine passes a slide of two fingers on as turns of a mouse wheel, which the game takes for zooming, and
does not pass a pinch on at all. So this part has a second half, `trackpad.so`, a Mac library that the
helper loads into the game's own process. It sees the gestures just before Wine does. That needs no
permission from the Mac, because it only sees what is meant for the game.

## Installing

In the Wine folder ("prefix") of the game, in `drive_c/windows/syswow64`:

1. Build the helper (see below), then rename Wine's own `winmm.dll` to `winmm_orig.dll`. If an older
   version of the helper is there, skip the renaming: Wine's own already has that name.
2. Copy the new `winmm.dll` and `trackpad.so` there.
3. Start the game with `winmm=n,b` added to `WINEDLLOVERRIDES`. `launch.sh` and `run-game.sh` in this
   repo already do that.

Without `winmm=n,b` Wine uses its own file and the helper is not loaded. With it, three variables switch
parts of it off: `VIC2_FAST_MEMORY=0` (part 1), `VIC2_FAST_CODE=0` (parts 2 and 3) and `VIC2_TRACKPAD=0`
(the trackpad). With any other program or another version of the game it does nothing except pass every
call on to Wine. The trackpad part was made for [Mach9](https://github.com/athei/mach9) 0.8.1, a Wine for
Apple Silicon; where `trackpad.so` does not load, the trackpad works the way it does without it.

## Building

`./build.sh` builds `winmm.dll` from `faster_game.c` and `trackpad.c`, and `trackpad.so` from
`trackpad.m`. It needs only Apple's command line tools: `link.py` is a small linker, and `winmm.def`
lists the functions that are passed on to Wine.
