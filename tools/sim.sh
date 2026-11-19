#!/usr/bin/env bash
# tools/sim.sh URL [DEVICE] — builds the debug app for the simulator, opens Companion's page at URL in it with the
# probe on (Nightdrive/DebugProbe.swift), prints the probe's lines and saves a screenshot in build/sim.png. Runs on the
# Mac (from Linux: tools/mac.sh tools/sim.sh URL). The Mac must be on the same tailnet, as the computer's own user.
# DEVICE is a simulator's name, by default an iPad.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

URL=${1:?usage: tools/sim.sh URL [DEVICE]}
DEVICE=${2:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
WAIT_S=12        # the page loads, the probe reports; the speech check listens 1.5 s

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet

xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
# The app's own microphone permission, as a user's Allow would give it; the page's comes from MicrophonePermission
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"

echo "==> launching with the probe"
since=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "$URL" -probe YES >/dev/null
sleep "$WAIT_S"
xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o 'probe: .*' || echo "(no probe lines)"
xcrun simctl io "$DEVICE" screenshot build/sim.png >/dev/null 2>&1
echo "==> screenshot: build/sim.png"
