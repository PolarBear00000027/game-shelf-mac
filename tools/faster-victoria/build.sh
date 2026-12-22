#!/bin/bash
# Builds winmm.dll and trackpad.so with the clang and python3 of Apple's command line tools.
set -e
cd "$(dirname "$0")"
clang -target i686-pc-windows-msvc -O2 -ffreestanding -fno-builtin -fms-extensions -mno-stack-arg-probe \
    -fno-stack-protector -fshort-wchar -Wall -Wno-empty-body -c faster_game.c -o faster_game.obj
python3 -I link.py faster_game.obj winmm.def winmm.dll
clang -arch arm64 -mmacosx-version-min=14.0 -dynamiclib -O2 -fobjc-arc -fvisibility=hidden -Wall \
    -framework Cocoa trackpad.m -o trackpad.so
