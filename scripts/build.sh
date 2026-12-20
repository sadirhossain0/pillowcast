#!/bin/bash
# Builds Pillowcast.app into ./build. Needs only Apple's Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f Resources/AppIcon.icns ]]; then
    echo "Drawing the app icon…"
    swift scripts/make-icon.swift Resources
fi

# PILLOWCAST_ARCH=arm64 builds for Apple Silicon, x86_64 for Intel. Unset: this Mac's own.
ARCH_ARGS=()
if [[ -n "${PILLOWCAST_ARCH:-}" ]]; then ARCH_ARGS=(--arch "$PILLOWCAST_ARCH"); fi

echo "Compiling${PILLOWCAST_ARCH:+ for $PILLOWCAST_ARCH}…"
swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"}

BIN="$(swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --show-bin-path)/Pillowcast"
APP="build/Pillowcast.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Pillowcast"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Release builds carry the release's version, which the updater compares with GitHub's latest.
if [[ -n "${PILLOWCAST_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $PILLOWCAST_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${PILLOWCAST_BUILD:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $PILLOWCAST_BUILD" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sign with a fixed local identity when there is one (scripts/make-signing-identity.sh makes it).
# macOS lets only the app that saved a Keychain item read it back; a fixed identity makes every
# new build count as that same app, so the saved Plex sign-in survives updates.
# Without it, fall back to an ad-hoc signature: the app runs, but each build may have to sign in again.
# CI sets PILLOWCAST_SIGNING_IDENTITY to the fixed "Pillowcast" certificate from the repository's
# secrets, so every downloaded build and every update counts as the same app.
IDENTITY="${PILLOWCAST_SIGNING_IDENTITY:-Pillowcast Local Signing}"
if [[ -n "${PILLOWCAST_SIGNING_IDENTITY:-}" ]]; then
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
elif security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP" >/dev/null 2>&1
else
    echo "No \"$IDENTITY\" certificate: signing ad hoc (run scripts/make-signing-identity.sh once to keep sign-ins across builds)."
    codesign --force --sign - --timestamp=none "$APP" >/dev/null
fi
echo "Built $(pwd)/$APP"
