#!/usr/bin/env bash
# tools/hub-sim.sh [DEVICE] — the app's Hub sync in the simulator against a test Hub on the Mac (the nightdrive-hub
# repo's server on 127.0.0.1, which the simulator reaches as its own): the copy of `tasks` comes over; with the Hub
# stopped a task written in the app waits in the copy; with the Hub back it is on the Hub. Prints the app's
# "hubprobe:" lines (DebugHub) and each check, saves build/hub-sim.png. Runs on the Mac (from Linux:
# tools/mac.sh tools/hub-sim.sh). DEVICE is a simulator's name, by default an iPad. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
DATA=$(mktemp -d -t hub-sim)
HUB_PID=

hub_start() {     # PORT (0: a free one); sets PORT
  (cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port "$1") >"$DATA/hub.log" 2>&1 &
  HUB_PID=$!
  for _ in $(seq 50); do
    PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2 || true)
    [ -n "$PORT" ] && return 0
    sleep 0.1
  done
  echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1
}
hub_stop() { [ -n "$HUB_PID" ] && kill "$HUB_PID" 2>/dev/null && wait "$HUB_PID" 2>/dev/null; HUB_PID=; : >"$DATA/hub.log"; }
cleanup() { hub_stop || true; xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; rm -rf "$DATA"; }
trap cleanup EXIT
fail=0
check() {   # NAME COMMAND...: waits up to 40 s for COMMAND to succeed
  local name=$1; shift
  for _ in $(seq 80); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
}
on_hub() { [ "$(curl -s "http://127.0.0.1:$PORT/v1/c/tasks/files/$1")" = "$2" ]; }
in_copy() { [ "$(cat "$COPY/$1" 2>/dev/null)" = "$2" ]; }
probe_says() { xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "hubprobe:"' | grep -q "$1"; }
launch() {
  since=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" -hub.url "http://127.0.0.1:$PORT" -hubprobe YES "$@" >/dev/null
}

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true      # a copy from an earlier run's Hub would be another
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
COPY="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)/Library/Application Support/Hub/files/tasks"

echo "==> a test Hub with a task from another device"
hub_start 0
curl -sf -X PUT --data-binary 'from the laptop' "http://127.0.0.1:$PORT/v1/c/tasks/files/work/seed.ics?base=0" >/dev/null
launch
check "the app's copy has the Hub's task" in_copy work/seed.ics 'from the laptop'
curl -sf -X PUT --data-binary 'edited on the laptop' "http://127.0.0.1:$PORT/v1/c/tasks/files/work/seed.ics?base=1" >/dev/null
check "a change on the Hub reaches the open app (waiting request)" in_copy work/seed.ics 'edited on the laptop'

echo "==> the Hub out of reach: a task written in the app waits"
hub_stop
launch -hub.write 'work/offline.ics=added offline'
check "the app wrote it into its copy" in_copy work/offline.ics 'added offline'
check "the app says it waits (unreachable, 1 pending)" probe_says 'reach=unreachable pending=1'

echo "==> the Hub back: the task goes"
hub_start "$PORT"
check "the task is on the Hub" on_hub work/offline.ics 'added offline'
check "nothing waits in the app" probe_says 'reach=reachable pending=0'

xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "hubprobe:"' | grep -o 'hubprobe: .*' | tail -8
xcrun simctl io "$DEVICE" screenshot build/hub-sim.png >/dev/null 2>&1
echo "==> screenshot: build/hub-sim.png"
exit $fail
