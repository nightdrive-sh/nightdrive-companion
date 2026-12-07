#!/usr/bin/env bash
# tools/added-sim.sh [DEVICE] — Nightdrive #4484's done-when: the tasks a run added are one card in its thread on the
# page, as in Tasks on the desktop, and the card's buttons work. Companion's demo on the Mac's 127.0.0.1 (task #4101's
# thread has two such cards: taskruns.DEMO_THREADS), the app on its side in the simulator, and a UI test
# (NightdriveUITests/AddedUITests) that opens #4101's page, presses Do task on one card and Undo on the other. Saves
# build/added-{cards,opened,undone}.png. Runs on the Mac (from Linux: tools/mac.sh tools/added-sim.sh); the page is
# $NIGHTDRIVE_COMPANION_WEB's, as mac.sh copies it. DEVICE is a simulator's name, by default an iPad.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
PORT=18767          # the demo lets in only its own Host, 127.0.0.1:PORT
DATA=$(mktemp -d -t added-sim)
SHOTS=$PWD/build/added
DEMO_PID='' SHOOTER_PID=''
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
[ -d "$COMPUTER/config/signals" ] || { echo "missing $COMPUTER/config/signals (tools/mac.sh copies it)" >&2; exit 2; }
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() {
  for p in $DEMO_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> Companion's demo"
# Companion in a Nightdrive tree's place, as tools/shots-sim.sh has it: Tasks' library (the demo's Tasks view) beside it
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"
ln -s "$COMPUTER/plugins" "$DATA/root/plugins"
ln -s "$COMPUTER/config/quickshell" "$DATA/root/config/quickshell"
ln -s "$COMPUTER/fonts" "$DATA/root/fonts"
LIB=$DATA/root/config/companion/lib
mkdir -p "$DATA/run"
(cd "$LIB" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c \
  "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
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
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$SIM" "$BUNDLE" 2>/dev/null || true     # a fresh app: no computers or Hub of a test before
fail=0
TEST_RUNNER_ADDED_COMPUTER="http://127.0.0.1:$PORT/" TEST_RUNNER_ADDED_DIR="$SHOTS" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/AddedUITests test 2>&1 \
  | grep -E "added-ui:|error:|XCTAssert|Test Case .*(passed|failed)|\*\* TEST" || fail=1
grep -E "POST /api/tasks/(undo|[0-9]+/do)" "$DATA/demo.log" || true
for n in start page cards unopened opened undone; do [ -f "$SHOTS/$n.png" ] && cp "$SHOTS/$n.png" "build/added-$n.png"; done
[ -f "$SHOTS/tree.txt" ] && cp "$SHOTS/tree.txt" build/added-tree.txt
echo "==> screenshots: build/added-cards.png build/added-opened.png build/added-undone.png"
exit $fail
