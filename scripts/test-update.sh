#!/bin/bash
# End-to-end test of the Mac updater, run by CI after the app is built and signed.
#
# An old build (0.0.1) is launched with the update check pointed at a local copy of GitHub's
# "latest release" answer for a new build (99.0.0). The old app must download the new one,
# check its checksum and signature, replace itself, and open the new version.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
PORT=8765
SERVER=""
cleanup() {
    [[ -n "$SERVER" ]] && kill "$SERVER" 2>/dev/null || true
    pkill -f "$WORK/Applications/Pillowcast.app/Contents/MacOS/Pillowcast" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "Building the new version (99.0.0)…"
PILLOWCAST_VERSION=99.0.0 ./scripts/build.sh >/dev/null
# The updater asks for the download made for this kind of Mac.
if [[ "$(uname -m)" == arm64 ]]; then ASSET=Pillowcast-mac-apple-silicon.dmg; else ASSET=Pillowcast-mac-intel.dmg; fi
./scripts/make-dmg.sh build/Pillowcast.app "$WORK/$ASSET" >/dev/null
SHA="$(shasum -a 256 "$WORK/$ASSET" | cut -d' ' -f1)"

echo "Building the old version (0.0.1)…"
PILLOWCAST_VERSION=0.0.1 ./scripts/build.sh >/dev/null
mkdir -p "$WORK/Applications"
ditto build/Pillowcast.app "$WORK/Applications/Pillowcast.app"
APP="$WORK/Applications/Pillowcast.app"

cat > "$WORK/latest" <<EOF
{"tag_name": "v99.0.0", "assets": [{"name": "$ASSET",
  "browser_download_url": "http://127.0.0.1:$PORT/$ASSET", "digest": "sha256:$SHA"}]}
EOF
(cd "$WORK" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) &
SERVER=$!
sleep 1

echo "Launching 0.0.1 and waiting for it to update itself…"
PILLOWCAST_UPDATE_API="http://127.0.0.1:$PORT/latest" PILLOWCAST_UPDATE_NOW=1 \
    "$APP/Contents/MacOS/Pillowcast" >"$WORK/app.log" 2>&1 &

version=""
for _ in $(seq 1 120); do
    version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$version" == "99.0.0" ]] && break
    sleep 1
done
if [[ "$version" != "99.0.0" ]]; then
    echo "::error::The app didn't update itself (still $version)."
    cat "$WORK/app.log"
    exit 1
fi
echo "Installed 99.0.0 in place."

codesign --verify --strict "$APP"
echo "The installed app's signature is intact."
if ls -d "$APP".old-* >/dev/null 2>&1; then
    echo "::error::The old app was left behind."
    exit 1
fi

running=""
for _ in $(seq 1 30); do
    if pgrep -f "$APP/Contents/MacOS/Pillowcast" >/dev/null; then running=yes; break; fi
    sleep 1
done
if [[ -z "$running" ]]; then
    echo "::error::The new version wasn't opened after installing."
    exit 1
fi
echo "The new version is running. The updater works."
