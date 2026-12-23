#!/usr/bin/env bash
# tools/awake-sim.sh [DEVICE] — what keeps the screen on in the app's page (Nightdrive #5731), in the simulator: the
# demo's computer, so no other is needed. Prints DebugAwakeProbe's lines (the browser's Wake Lock, then the bridge's
# awake, each with the app's idle timer) and exits 1 unless the bridge holds it, lets go, and a reload lets go. The
# Wake Lock's lines are only told. Runs on the Mac (from Linux: tools/mac.sh tools/awake-sim.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app

xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
since=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "https://demo.nightdrive.invalid" -awakeprobe YES >/dev/null
lines=
for _ in $(seq 15); do     # the steps take about 12 s
  sleep 3
  lines=$(xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "awake: "' | grep -o 'awake: .*' || true)
  case $lines in *step=reloaded*) break ;; esac
done
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
echo "${lines:-(no awake lines)}"
fail=0
check() {   # NAME PATTERN
  if echo "$lines" | grep -Eq "$2"; then echo "ok: $1"; else echo "FAILED: $1"; fail=1; fi
}
check "the bridge keeps it on" 'step=bridge idleTimerDisabled=yes'
check "the bridge lets go" 'step=bridge-off idleTimerDisabled=no'
check "a reload lets go" 'step=reloaded idleTimerDisabled=no'
exit $fail
