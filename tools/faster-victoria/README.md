# Faster Victoria II

A small helper that makes Victoria II (version 3.04, `v2game.exe`) run faster under Wine, most of all
in long sittings. It works in memory only and changes no game or mod file.

It does three things:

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

## Installing

In the Wine folder ("prefix") of the game, in `drive_c/windows/syswow64`:

1. Build the helper (see below), then rename Wine's own `winmm.dll` to `winmm_orig.dll`.
2. Copy the new `winmm.dll` there.
3. Start the game with `winmm=n,b` added to `WINEDLLOVERRIDES`. `launch.sh` and `run-game.sh` in this
   repo already do that.

Without `winmm=n,b` Wine uses its own file and the helper is not loaded. With it, two variables switch
parts of it off: `VIC2_FAST_MEMORY=0` (part 1) and `VIC2_FAST_CODE=0` (parts 2 and 3). With any other
program or another version of the game it does nothing except pass every call on to Wine.

## Building

`./build.sh` builds `winmm.dll` from `faster_game.c`. It needs only Apple's command line tools:
`link.py` is a small linker, and `winmm.def` lists the functions that are passed on to Wine.
