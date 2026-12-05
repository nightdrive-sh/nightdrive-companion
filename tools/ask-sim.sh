#!/usr/bin/env bash
# tools/ask-sim.sh [DEVICE] — Ask Claude through the Hub while the computer is off (Nightdrive #4422), its done-when in
# the simulator: Companion's demo as the computer, a test Hub, and a stand-in for the Hub's Ask Claude
# (tools/hub-ask-demo.py: Companion's demo Ask Claude with "hub": true), which the debug build's -hubask.url points
# to. With the computer on the home's Ask Claude tile is the computer's; with it off and the Hub's Ask Claude there the
# tile isn't dimmed and says "On the Hub", its view says what Claude reaches there, and a request written in it goes to
# the Hub's and its answer shows; with no Hub's Ask Claude the tile is dimmed as before. Prints each check and saves
# build/ask-*.png. Runs on the Mac (from Linux: tools/mac.sh tools/ask-sim.sh). Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18766
ASK_PORT=18771
DATA=$(mktemp -d -t ask-sim)
HUB_PID='' DEMO_PID='' ASK_PID='' PORT=0
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/quickshell" "$COMPUTER/config/signals"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"
LIB=$DATA/root/config/companion/lib

hub_start() {
  (cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
  HUB_PID=$!
  for _ in $(seq 50); do
    PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2 || true)
    [ -n "$PORT" ] && return 0
    sleep 0.1
  done
  echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1
}
demo_start() {
  (cd "$LIB" && COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c "import server; server.serve($DEMO_PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
ask_start() {
  "$PYTHON" tools/hub-ask-demo.py "$LIB" "$ASK_PORT" >"$DATA/ask.log" 2>&1 &
  ASK_PID=$!
  for _ in $(seq 50); do curl -sf "http://127.0.0.1:$ASK_PORT/api/ask/state" >/dev/null && return 0; sleep 0.1; done
  echo "the Hub's Ask Claude didn't start:"; cat "$DATA/ask.log"; exit 1
}
stop() { if [ -n "$1" ]; then kill "$1" 2>/dev/null || true; wait "$1" 2>/dev/null || true; fi; }
app_stop() { xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; }
cleanup() { stop "$HUB_PID"; stop "$DEMO_PID"; stop "$ASK_PID"; app_stop; rm -rf "$DATA"; }
trap cleanup EXIT

fail=0
check() {   # NAME COMMAND...: waits up to 40 s for COMMAND to succeed; says how long it took
  local name=$1 start=$SECONDS; shift
  for _ in $(seq 80); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name ($((SECONDS - start)) s)"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
  last_look | sed 's/^/        /'
}
probe() { xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
last_look() { probe | grep '"tile"' | tail -1; }
look_says() { last_look | grep -Eq "$1"; }
launch() {   # [STEPS]
  since=$(date '+%Y-%m-%d %H:%M:%S')
  app_stop
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$DEMO_PORT/" -hub.url "http://127.0.0.1:$PORT" \
    -hubask.url "http://127.0.0.1:$ASK_PORT" -askprobe YES -ask.do "${1:-}" >/dev/null
}
shot() { xcrun simctl io "$DEVICE" screenshot "build/ask-$1.png" >/dev/null 2>&1; }

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
app_stop
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
mkdir -p build
hub_start

echo "==> the computer on: its own Ask Claude (and the page's copy made)"
demo_start
launch
check "the tile is the computer's, lit, its line as before" look_says '"off":false,"hub":false,"tile":"lit","line":"Answered"'
sleep 2
shot on

echo "==> the computer off, no Hub's Ask Claude: the tile dimmed, as before"
stop "$DEMO_PID"; DEMO_PID=
launch
check "the tile is dimmed" look_says '"off":true,"hub":false,"tile":"dimmed"'
sleep 2
shot off-dimmed

echo "==> the computer off, the Hub's Ask Claude there: the tile lit, a request answered on the Hub"
ask_start
launch "open|ask:Add a task: buy milk"
check "the Hub is found and the tile lit" look_says '"off":true,"hub":true,"tile":"lit"'
check "the view says what Claude reaches on the Hub" look_says '"hubLine":"On the Hub: Tasks, Notes and Inbox only"'
check "the request reached the Hub's Ask Claude" grep -q '^POST /api/ask$' "$DATA/ask.log"
check "the request shows in the view" look_says '"you":\[[^]]*"Add a task: buy milk"'
check "the Hub's answer shows in the view" look_says 'would answer “Add a task: buy milk'
check "no error on the page" look_says '"errors":\[\]'
sleep 1
shot hub-view

echo "==> back home: the tile says On the Hub"
launch
check "the tile is lit and says On the Hub" look_says '"off":true,"hub":true,"tile":"lit","line":"On the Hub"'
sleep 2
shot hub-home

echo "      $(last_look)"
echo "==> screenshots: build/ask-on.png build/ask-off-dimmed.png build/ask-hub-view.png build/ask-hub-home.png"
exit $fail
