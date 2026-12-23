#!/usr/bin/env bash
# tools/places-uitest.sh — the Mac's half of tools/places-sim.sh: PlacesUITests on a simulator made for the run, against
# the test computer and Hub at 127.0.0.1:$PLACES_PORT and :$PLACES_HUB_PORT (the ssh tunnel's). Not run by itself.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
SHOTS=$PWD/build/places-shots
curl -sf "http://127.0.0.1:${PLACES_PORT:?run by tools/places-sim.sh}/mock/state" >/dev/null || { echo "no test computer: is the tunnel up?" >&2; exit 2; }
SIM=$(xcrun simctl create "Nightdrive places $$" "$PLACES_TYPE" ${RUNTIME:+"$RUNTIME"})
SHOOTER_PID=
cleanup() {
  [ -z "$SHOOTER_PID" ] || kill "$SHOOTER_PID" 2>/dev/null || true
  xcrun simctl shutdown "$SIM" 2>/dev/null || true
  xcrun simctl delete "$SIM" 2>/dev/null || true
}
trap cleanup EXIT
xcrun simctl bootstatus "$SIM" -b >/dev/null
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
# The UI test's pictures: it writes NAME.want and waits for NAME.png
( while true; do
    for w in "$SHOTS"/*.want; do
      [ -e "$w" ] || continue
      n=$(basename "$w" .want)
      xcrun simctl io "$SIM" screenshot "$SHOTS/$n.tmp.png" >/dev/null 2>&1 && mv "$SHOTS/$n.tmp.png" "$SHOTS/$n.png"
      rm -f "$w"
    done
    sleep 0.2
  done ) &
SHOOTER_PID=$!
since=$(date '+%Y-%m-%d %H:%M:%S')
fail=0
out=$(TEST_RUNNER_PLACES_COMPUTER="http://127.0.0.1:$PLACES_PORT/" TEST_RUNNER_PLACES_HUB="http://127.0.0.1:$PLACES_HUB_PORT" \
  TEST_RUNNER_PLACES_AWAY="$PLACES_AWAY" TEST_RUNNER_PUSH_SHOTS="$SHOTS" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/PlacesUITests test 2>&1) || fail=1
echo "$out" | grep -E "places-ui:|error:|warning: .*Location|Test Case .*(passed|failed|skipped)|\*\* TEST" || echo "$out" | tail -30
echo "$out" | grep -Eq "Test Case .*PlacesUITests.* passed" || fail=1
echo "==> the app said:"
xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --info --predicate 'subsystem == "sh.nightdrive.app" AND category == "places"' | grep -o 'places: .*' | sed 's/^/      /' || true
exit $fail
