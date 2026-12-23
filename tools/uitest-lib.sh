#!/usr/bin/env bash
# tools/uitest-lib.sh — what push-sim.sh and remind-sim.sh share (sourced, not run): a simulator made for the run, the
# UI tests' build and the app's own log lines. The two scripts can run at the same time.

# make_simulator NAME TYPE — $SIM: a new one, booting in the background. Never one used before: the app's push state is
# in the Keychain, which outlives an uninstall, so the app would think its notifications are on and iOS never ask
# (#5814). $RUNTIME picks another iOS than simctl's newest.
make_simulator() {
  SIM=$(xcrun simctl create "$1 $$" "$2" ${RUNTIME:+"$RUNTIME"})
  xcrun simctl bootstatus "$SIM" -b >/dev/null &
  # shellcheck disable=SC2034  # the script waits for it before its tests
  BOOT_PID=$!
}

drop_simulator() {
  [ -n "${SIM:-}" ] || return 0
  xcrun simctl shutdown "$SIM" 2>/dev/null || true
  xcrun simctl delete "$SIM" 2>/dev/null || true
}

# build_uitests — the app and its UI tests for $SIM; one build at a time in build/uitest (xcodebuild fails on a second)
build_uitests() {
  local log=$DATA/build.log
  mkdir -p build
  lockf -k build/uitest.lock xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive \
    -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath build/uitest build-for-testing >"$log" 2>&1 ||
    { echo "the build failed:"; grep -E "error:|\*\* TEST" "$log" || tail -20 "$log"; return 1; }
}

# run_uitests CLASS — its tests on the booted $SIM; false when one fails or none passed
run_uitests() {
  local log=$DATA/uitest.log ok=0
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:"NightdriveUITests/$1" test-without-building >"$log" 2>&1 || ok=1
  grep -E "[a-z]+-ui:|error:|Test Case .*(passed|failed|skipped)|\*\* TEST" "$log" || tail -20 "$log"
  grep -Eq "Test Case .*$1.* passed" "$log" || ok=1
  return $ok
}

# app_said SINCE — the app's and its extension's push lines (--info: log show leaves the info ones out by itself)
app_said() {
  xcrun simctl spawn "$SIM" log show --start "$1" --style compact --info \
    --predicate 'subsystem == "sh.nightdrive.app" AND category == "push"' 2>/dev/null |
    grep -o 'push: .*' | sed 's/^/      /' || true
}
