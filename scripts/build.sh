#!/bin/bash
# Builds Pillowcast.app into ./build. Needs only Apple's Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f Resources/AppIcon.icns ]]; then
    echo "Drawing the app icon…"
    swift scripts/make-icon.swift Resources
fi

echo "Compiling…"
swift build -c release

BIN="$(swift build -c release --show-bin-path)/Pillowcast"
APP="build/Pillowcast.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Pillowcast"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: enough to run on this Mac.
codesign --force --sign - --timestamp=none "$APP" >/dev/null
echo "Built $(pwd)/$APP"
