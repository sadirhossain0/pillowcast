#!/bin/bash
# Starts an emulator on GitHub Actions and returns once it can be relied on: start-emulator.sh <system image> <device>
# Android drops the adb connection for a moment as it finishes starting. A ready-made action that types its first
# command right then fails, so this waits until the connection has held for a while.
image=$1 device=$2
tools=$ANDROID_HOME/cmdline-tools/latest/bin
adb=$ANDROID_HOME/platform-tools/adb
log=${RUNNER_TEMP:-/tmp}/emulator.log
# avdmanager and the emulator don't agree on where devices live unless they're told.
export ANDROID_AVD_HOME=$HOME/.android/avd
mkdir -p "$ANDROID_AVD_HOME"

yes | "$tools/sdkmanager" --licenses > /dev/null
for try in 1 2 3; do
  "$tools/sdkmanager" --install platform-tools emulator "$image" > /dev/null && break
  [ $try = 3 ] && { echo "::error::The emulator couldn't be downloaded"; exit 1; }
  sleep 15
done

echo no | "$tools/avdmanager" create avd --force -n test --package "$image" --device "$device" || exit 1
printf 'hw.cpu.ncore=2\nhw.ramSize=4096M\ndisk.dataPartition.size=6000M\n' >> "$ANDROID_AVD_HOME/test.avd/config.ini" || exit 1

# On a fresh machine adb and the emulator would each make adb's key at the same moment, and an emulator that
# read the one that lost refuses adb for good ("device unauthorized"). So the key is there before it starts.
mkdir -p "$HOME/.android"
[ -s "$HOME/.android/adbkey" ] || "$adb" keygen "$HOME/.android/adbkey" || exit 1
"$adb" start-server || exit 1

nohup "$ANDROID_HOME/emulator/emulator" -port 5554 -avd test -no-window -gpu swiftshader_indirect -noaudio \
  -no-boot-anim -no-snapshot -camera-back none > "$log" 2>&1 &
emulator=$!

steady=0
for _ in $(seq 300); do
  if ! kill -0 $emulator 2> /dev/null; then break; fi
  if [ "$(timeout 10 "$adb" -s emulator-5554 shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = 1 ] &&
    timeout 10 "$adb" -s emulator-5554 shell pm path android > /dev/null 2>&1; then
    steady=$((steady + 1))
  else
    steady=0
  fi
  if [ $steady -ge 8 ]; then
    "$adb" -s emulator-5554 shell input keyevent 82
    for scale in window_animation_scale transition_animation_scale animator_duration_scale; do
      "$adb" -s emulator-5554 shell settings put global $scale 0 || exit 1
    done
    echo "The emulator is ready."
    exit 0
  fi
  sleep 2
done
echo "::error::The emulator didn't start"
tail -60 "$log"
exit 1
