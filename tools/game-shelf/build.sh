#!/bin/bash
# Builds "Game Shelf.app" into this project's folder, or into the folder given as an option. Needs only Apple's command line tools.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$(cd "$HERE/../.." && pwd)}/Game Shelf.app"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
SDK="$(xcrun --show-sdk-path)"

APP="$WORK/Game Shelf.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 -sdk "$SDK" \
  "$HERE"/Sources/*.swift -o "$APP/Contents/MacOS/GameShelf"
swiftc -swift-version 5 -sdk "$SDK" "$HERE/make-icon.swift" -o "$WORK/make-icon"
"$WORK/make-icon" "$WORK/GameShelf.iconset"
iconutil -c icns "$WORK/GameShelf.iconset" -o "$APP/Contents/Resources/GameShelf.icns"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
codesign --force -s - "$APP"
rm -rf "$OUT"
ditto "$APP" "$OUT"
echo "Built $OUT"
