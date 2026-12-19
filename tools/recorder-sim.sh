#!/usr/bin/env bash
# tools/recorder-sim.sh [DEVICE] — #5514's done-when in the simulator: the app's recorder (PhoneRecorder) driven by
# DebugRecorderProbe, with no computer: a recording paused, resumed and saved; one killed mid-recording and one killed
# while paused, each kept as a recording by the next launch's rescue, as far as it was written (ADTS), not cut off.
# Runs on the Mac (from Linux: tools/mac.sh tools/recorder-sim.sh). The simulator's microphone is the Mac's.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

DEVICE=${1:-"iPhone 17 Pro"}
BUNDLE=sh.nightdrive.app

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet

xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true      # an empty recordings' folder
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"

# run STEPS SECONDS N: the app launched with the probe's steps, killed after SECONDS (as iOS ends a suspended app),
# the screen then in build/recorder-N.png
run() {
  echo "==> $1"
  local since
  since=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl launch "$DEVICE" "$BUNDLE" -recorderprobe "$1" >/dev/null
  sleep "$2"
  xcrun simctl io "$DEVICE" screenshot "build/recorder-$3.png" >/dev/null 2>&1
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  sleep 1
  xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "recprobe:"' | grep -o 'recprobe: .*' \
    || echo "(no probe lines)"
}

run "record,wait:3,pause,wait:1,resume,wait:2,save" 14 1
[ -n "${ONLY_FIRST:-}" ] && exit 0
run "record,wait:5,hang" 10 2
run "rescue" 6 3
run "record,wait:4,pause,wait:1,hang" 10 4
run "record,wait:2,save" 10 5
