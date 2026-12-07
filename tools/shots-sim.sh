#!/usr/bin/env bash
# tools/shots-sim.sh [DEVICE] — pictures of the app for a release and the docs (Nightdrive #3054): Companion's demo
# (made-up sessions, tasks and events, nothing of anyone's) on the Mac's 127.0.0.1, the app on its side in the
# simulator with a tidy status bar (9:41, full battery): the home, the Sessions view's tiles and a session's own view,
# opened by a UI test's taps (NightdriveUITests/ShotsUITests). Saves build/shot-{home,sessions,session}.png. Runs on the Mac
# (from Linux: tools/mac.sh tools/shots-sim.sh). DEVICE is a simulator's name, by default an iPad. SHOTS_SESSION picks
# the session to open by its topic (by default the demo's "Thread sort order", with a question).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
NAME=nightdrive     # the computer's name in the top bar: the Mac's own host name is someone's ("Jane's MacBook")
PORT=18766          # the demo lets in only its own Host, 127.0.0.1:PORT
DATA=$(mktemp -d -t shots-sim)
SHOTS=$PWD/build/shots
DEMO_PID='' SHOOTER_PID=''
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
[ -d "$COMPUTER/config/signals" ] || { echo "missing $COMPUTER/config/signals (tools/mac.sh copies it)" >&2; exit 2; }
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() {
  for p in $DEMO_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  xcrun simctl status_bar "$SIM" clear 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> Companion's demo"
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"
# and Tasks' library (taskview: the home's Tasks tile), Ask Claude's reading and the icons (sharedjs) beside it
ln -s "$COMPUTER/plugins" "$DATA/root/plugins"
ln -s "$COMPUTER/config/quickshell" "$DATA/root/config/quickshell"
ln -s "$COMPUTER/fonts" "$DATA/root/fonts"
LIB=$DATA/root/config/companion/lib
# A picture for users: no "Demo" badge in the top bar (the copy's alone)
sed -i '' 's/<span class="demo">Demo<\/span>//' "$LIB/../web/app.js"
grep -q 'class="demo">Demo' "$LIB/../web/app.js" && { echo "the Demo badge is still there" >&2; exit 2; }
# The six action slots filled, as a user's would be (the demo keeps them in XDG_RUNTIME_DIR: lib/control.py)
mkdir -p "$DATA/run/nightdrive"
printf '%s\n' '{"actions": [{"preset": "lock"}, {"preset": "mic"}, {"preset": "dnd"}, {"preset": "play"},
  {"preset": "next"}, {"preset": "claude"}]}' >"$DATA/run/nightdrive/companion-demo.json"
(cd "$LIB" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c \
  "import socket; socket.gethostname = lambda: '$NAME'; import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
DEMO_PID=$!
for _ in $(seq 50); do
  curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && break
  sleep 0.1
done
curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null \
  || { echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1; }

# The UI test asks for a picture by writing NAME.want and waits for NAME.png
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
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

echo "==> the UI test"
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 \
  --wifiBars 3 --cellularMode notSupported
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$SIM" "$BUNDLE" 2>/dev/null || true     # a fresh app: no computers or Hub of a test before
fail=0
TEST_RUNNER_SHOTS_COMPUTER="http://127.0.0.1:$PORT/" TEST_RUNNER_SHOTS_DIR="$SHOTS" \
TEST_RUNNER_SHOTS_SESSION="${SHOTS_SESSION:-Thread sort order}" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/ShotsUITests test 2>&1 \
  | grep -E "shots-ui:|error:|XCTAssert|Test Case .*(passed|failed)|\*\* TEST" || fail=1
for n in start home sessions session; do [ -f "$SHOTS/$n.png" ] && cp "$SHOTS/$n.png" "build/shot-$n.png"; done
echo "==> screenshots: build/shot-home.png build/shot-sessions.png build/shot-session.png"
exit $fail
