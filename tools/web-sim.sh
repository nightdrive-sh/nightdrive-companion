#!/usr/bin/env bash
# tools/web-sim.sh [DEVICE] — the app's copy of Companion's page in the simulator (Nightdrive #4071), against
# Companion's demo on the Mac's 127.0.0.1 (Nightdrive's config/companion, which tools/mac.sh copies beside this tree
# as ../nightdrive-companion-web): the page opens from the copy (nightdrive://); with the demo stopped it still opens,
# its computer's parts dimmed with "isn't on" and when it was last seen; a file changed on the computer is in the app
# at the next open. Prints the page's "probe:" lines (DebugProbe's web probe) and each check, and saves build/web-on.png,
# build/web-off.png and build/web-new.png. Runs on the Mac (from Linux: tools/mac.sh tools/web-sim.sh). DEVICE is a
# simulator's name, by default an iPad. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
PORT=18762          # the demo lets in only its own Host, 127.0.0.1:PORT
WAIT_S=14           # the page loads, the probe reports 9 s after
DATA=$(mktemp -d -t web-sim)
DEMO_PID=
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
# As in Nightdrive's tree, config/companion beside config/signals, whose bus paths its server imports (calendarview's
# wire, Nightdrive #3816), as start-sim.sh does
SIGNALS=${NIGHTDRIVE_SIGNALS:-$(cd .. && pwd)/nightdrive-computer/config/signals}
[ -d "$SIGNALS" ] || { echo "no config/signals at $SIGNALS (tools/mac.sh copies it)" >&2; exit 2; }
mkdir -p "$DATA/config"
cp -R "$WEB_REPO" "$DATA/config/companion"
cp -R "$SIGNALS" "$DATA/config/signals"

demo_start() {
  (cd "$DATA/config/companion/lib" && exec "$PYTHON" -c "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
demo_stop() {
  if [ -n "$DEMO_PID" ]; then kill "$DEMO_PID" 2>/dev/null || true; wait "$DEMO_PID" 2>/dev/null || true; fi
  DEMO_PID=
}
cleanup() { demo_stop || true; xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; rm -rf "$DATA"; }
trap cleanup EXIT
fail=0
check() {   # NAME PATTERN: the last probe line matches PATTERN (grep -E)
  if echo "$probe" | grep -Eq "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
open_app() {   # SHOT: launches the app, waits for the page's probe, saves build/SHOT.png
  local since
  since=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$PORT/" -webprobe YES >/dev/null
  sleep "$WAIT_S"
  probe=$(xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o 'probe: .*' | tail -1 || true)
  echo "      ${probe:-(no probe line)}"
  xcrun simctl io "$DEVICE" screenshot "build/$1.png" >/dev/null 2>&1
}
copy_has() { grep -q "$1" "$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE" data)/Library/Application Support/Web/127.0.0.1-$PORT/current/$2"; }

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true      # no copy from an earlier run
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
# The app's permissions, as a user's Allow would give them: no dialog over the screenshots
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
xcrun simctl privacy "$DEVICE" grant speech-recognition "$BUNDLE" 2>/dev/null || true
mkdir -p build

echo "==> the computer on: the page from the app's copy"
demo_start
open_app web-on
check "the page is the copy's (nightdrive://)" '"url":"nightdrive://127\.0\.0\.1-'"$PORT"'/'
check "the computer's parts aren't dimmed" '"off":false'
check "the sessions came through the app" '"tiles":[1-9]'
check "a POST's body reached the computer (Away on)" '"posted":"200","away":true'

echo "==> the computer off: the app opens anyway"
demo_stop
open_app web-off
check "the page is the copy's" '"url":"nightdrive://'
check "Sessions, Dictate and Actions dimmed" '"off":true'
# No "isn't on · Last seen" to look for: the page dims the computer's parts with no words since Nightdrive #4391
check "a request while it is off gets 503 at once" '"posted":"503"'

echo "==> a file changed on the computer: in the app at the next open"
printf '\n:root { --probe: "v2"; }\n' >>"$DATA/config/companion/web/app.css"
demo_start
open_app web-sync
if copy_has 'v2' app.css; then echo "ok    the copy has the new app.css"; else echo "FAIL  the copy has the new app.css"; fail=1; fi
open_app web-new
check "the page has the new app.css" '"probe":"[^}]*v2'
check "the computer's parts aren't dimmed" '"off":false'
echo "==> screenshots: build/web-on.png build/web-off.png build/web-sync.png build/web-new.png"
exit $fail
