#!/usr/bin/env bash
# tools/demo-sim.sh [DEVICE TYPE] — #5770's done-when: the demo opens on a clean install. A simulator is made for the
# run and deleted after it (the computers are in the keychain, which outlives an uninstall), and DemoUITests taps "Try
# the demo" there. No computer or server is needed: the demo is in the app. The last screen is build/demo.png. Runs on
# the Mac (from Linux: tools/mac.sh tools/demo-sim.sh). RUNTIME picks a runtime's identifier, by default simctl's own.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
TYPE=${1:-"iPhone 17 Pro"}
RESULT=build/demo.xcresult
SIM=$(xcrun simctl create "Nightdrive demo $$" "$TYPE" ${RUNTIME:+"$RUNTIME"})
cleanup() {
  xcrun simctl shutdown "$SIM" 2>/dev/null || true
  xcrun simctl delete "$SIM" 2>/dev/null || true
}
trap cleanup EXIT
xcrun simctl bootstatus "$SIM" -b >/dev/null
rm -rf "$RESULT" build/demo-shots build/demo.png
fail=0
out=$(TEST_RUNNER_DEMO_CLEAN=1 xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive \
  -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath build/uitest -resultBundlePath "$RESULT" \
  -only-testing:NightdriveUITests/DemoUITests test 2>&1) || fail=1
echo "$out" | grep -E "error:|Test Case .*(passed|failed|skipped)|\*\* TEST" || echo "$out" | tail -30
# A run whose test was skipped succeeds too: it has to have passed
echo "$out" | grep -Eq "Test Case .*DemoUITests.* passed" || fail=1
xcrun xcresulttool export attachments --path "$RESULT" --output-path build/demo-shots >/dev/null 2>&1 || true
for f in build/demo-shots/*.png; do [ -f "$f" ] && cp "$f" build/demo.png; done
if [ "$fail" = 0 ]; then echo "ok: the demo opens on a clean install"; else echo "FAILED: the demo didn't open"; fi
exit $fail
