#!/bin/bash
# On a running emulator: the whole app against a stand-in Plex server, then the real, signed APK as an update to the
# latest release. CI puts the two APKs in old/ and new/, in the repository's folder.
cd "$(dirname "$0")/.." || exit 1
export PATH=$PATH:$ANDROID_HOME/platform-tools
mkdir -p shots
app=app.pillowcast.pillowcast
failed=0

adb logcat -c
adb logcat > shots/phone-log.txt &
log=$!
(cd pillowcast-android && ./gradlew connectedDebugAndroidTest) || failed=1
kill $log
grep "AppTestStuck" shots/phone-log.txt | cut -c1-220 | head -400

# Fails when it isn't running a while after opening.
opens() {
  adb logcat -c
  adb shell monkey -p $app -c "$1" 1 > /dev/null
  sleep 12
  adb exec-out screencap -p > "shots/$2.png"
  if ! adb shell pidof $app > /dev/null || adb logcat -d | grep -A25 "FATAL EXCEPTION"; then
    echo "::error::$2: the app closed by itself"
    adb logcat -d | grep -i "pillowcast\|AndroidRuntime" | tail -40
    return 1
  fi
}
category=android.intent.category.LAUNCHER
if adb shell getprop ro.build.characteristics | grep -q tv; then category=android.intent.category.LEANBACK_LAUNCHER; fi

adb uninstall $app > /dev/null 2>&1
if adb install old/Pillowcast-android.apk; then
  opens $category old-release || failed=1
  adb shell am force-stop $app
  # The same name, key and a higher number: Android has to take it as an update.
  adb install -r new/Pillowcast-android.apk || { echo "::error::The new version doesn't install over the released one"; failed=1; }
  opens $category updated || failed=1
else
  echo "::error::The released version didn't install"
  failed=1
fi
exit $failed
