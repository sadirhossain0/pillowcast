#!/bin/bash
# Packs Pillowcast.app into a disk image that opens as an installer window: the app, an arrow and
# an Applications shortcut, so installing is one drag. The layout lives in scripts/dmg-settings.py.
# Usage: scripts/make-dmg.sh path/to/Pillowcast.app path/to/Pillowcast.dmg
set -euo pipefail

APP="$1"
DMG="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/Pillowcast.app"
rm -f "$DMG"

# dmgbuild writes Finder's window layout itself, so this works without a logged-in Finder (CI).
# It needs Python 3.11 or later; the Mac's own python3 is older, so look for a newer one.
PY=""
for candidate in python3.14 python3.13 python3.12 python3.11 python3; do
    if command -v "$candidate" >/dev/null &&
        "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        PY="$candidate"; break
    fi
done
VENV="${PILLOWCAST_DMG_VENV:-$HOME/.cache/pillowcast-dmgbuild}"
if [[ -n "$PY" && ! -x "$VENV/bin/dmgbuild" ]]; then
    "$PY" -m venv "$VENV" && "$VENV/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==2.0.0" || true
fi

if [[ -x "$VENV/bin/dmgbuild" ]]; then
    "$VENV/bin/dmgbuild" -s "$HERE/dmg-settings.py" -D app="$STAGE/Pillowcast.app" -D root="$HERE/.." "Pillowcast" "$DMG" >/dev/null
elif [[ -n "${CI:-}" ]]; then
    echo "dmgbuild is not available, so the installer window can't be laid out" >&2
    exit 1
else
    # Without dmgbuild: a plain window, still with the Applications shortcut to drag onto.
    echo "Note: making a plain disk image (needs Python 3.11+ for the installer window)" >&2
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -quiet -volname "Pillowcast" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
fi
# Sign the disk image too, with the same certificate as the app, when there is one.
if [[ -n "${PILLOWCAST_SIGNING_IDENTITY:-}" ]]; then
    codesign --force --sign "$PILLOWCAST_SIGNING_IDENTITY" --timestamp=none "$DMG"
fi
hdiutil verify -quiet "$DMG"
echo "Made $DMG"
