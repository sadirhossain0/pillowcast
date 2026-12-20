#!/bin/bash
# Packs Pillowcast.app into a disk image with an Applications shortcut beside it, so installing is a drag.
# Usage: scripts/make-dmg.sh path/to/Pillowcast.app path/to/Pillowcast.dmg
set -euo pipefail

APP="$1"
DMG="$2"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/Pillowcast.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Pillowcast" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
# Sign the disk image too, with the same certificate as the app, when there is one.
if [[ -n "${PILLOWCAST_SIGNING_IDENTITY:-}" ]]; then
    codesign --force --sign "$PILLOWCAST_SIGNING_IDENTITY" --timestamp=none "$DMG"
fi
hdiutil verify -quiet "$DMG"
echo "Made $DMG"
