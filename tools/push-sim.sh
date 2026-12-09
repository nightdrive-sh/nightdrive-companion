#!/usr/bin/env bash
# tools/push-sim.sh [DEVICE] — #4360's done-when in the simulator: a notification from a computer, end to end.
# A test Hub with a computer's task (#40, for the page's Tasks), a test computer (tools/push-computer.py: Companion's
# demo with the push side of Nightdrive #2894's contract), and Ferry's relay code as Companion's relay (topic
# sh.nightdrive.app) handing pushes to the simulator with simctl. The UI test (NightdriveUITests/PushUITests) turns
# notifications on, waits for the subscription, sends a Tasks question with the app in the background, checks the
# banner's title and body and taps it; this script then checks the page opened task #40. Saves build/push-banner.png
# and build/push-opened.png. Runs on the Mac (from Linux: tools/mac.sh tools/push-sim.sh); needs php and uv
# (Homebrew) and Ferry's repo at $FERRY_REPO or ../ferry. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
export PATH="/opt/homebrew/bin:$PATH"
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
FERRY_REPO=${FERRY_REPO:-$(cd .. && pwd)/ferry}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18765
RELAY_PORT=47290
DATA=$(mktemp -d -t push-sim)
SHOTS=$PWD/build/push-shots
HUB_PID='' DEMO_PID='' RELAY_PID='' SHOOTER_PID='' PORT=0
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib" "$COMPUTER/config/signals" "$FERRY_REPO/relay/public"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

cleanup() {
  for p in $HUB_PID $DEMO_PID $RELAY_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> a computer with its tasks on a test Hub"
(cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
for _ in $(seq 50); do
  PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2 || true)
  [ -n "$PORT" ] && break
  sleep 0.1
done
[ -n "$PORT" ] || { echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1; }
mkdir -p "$DATA/computer/tasks/home"
printf 'Home\n' >"$DATA/computer/tasks/home/displayname"
printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Nightdrive//Tasks//EN\r\nBEGIN:VTODO\r\nUID:bill\r\nDTSTAMP:20261201T080000Z\r\nCREATED:20261201T080000Z\r\nSUMMARY:Pay the electricity bill\r\nX-NIGHTDRIVE-NUMBER:40\r\nSTATUS:NEEDS-ACTION\r\nEND:VTODO\r\nEND:VCALENDAR\r\n' \
  >"$DATA/computer/tasks/home/bill.ics"
HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" NIGHTDRIVE_HUB_NO_TIMER=1 \
  "$PYTHON" "$COMPUTER/config/hub/lib/cli.py" join "http://127.0.0.1:$PORT" --no-timer >/dev/null

echo "==> the test computer (demo + push) and the relay"
(cd "$DATA/root/config/companion/lib" && COMPANION_SHARED_FROM="$COMPUTER" exec uv run -q -p "$PYTHON" --with cryptography \
  python3 "$OLDPWD/tools/push-computer.py" "$DEMO_PORT") >"$DATA/computer.log" 2>&1 &
DEMO_PID=$!
# Ferry's relay code with Companion's topic, as #4359 installs it (its config.php has the topic written in)
cp -R "$FERRY_REPO/relay" "$DATA/relay"
# (written in as such, or as the default of FERRY_RELAY_TOPIC since Ferry's 3b17b2e)
sed -i '' "/'topic' =>/s/'fi.feature.ferry'/'$BUNDLE'/" "$DATA/relay/config.php"
grep -q "'topic' => .*'$BUNDLE'" "$DATA/relay/config.php" || { echo "the relay's topic didn't change" >&2; exit 2; }
FERRY_RELAY_DB="$DATA/relay.sqlite" FERRY_RELAY_ORIGIN="http://127.0.0.1:$RELAY_PORT" FERRY_RELAY_APNS=simctl \
  FERRY_RELAY_SIMULATOR="$SIM" php -S "127.0.0.1:$RELAY_PORT" -t "$DATA/relay/public" >"$DATA/relay.log" 2>&1 &
RELAY_PID=$!
for _ in $(seq 100); do
  curl -sf "http://127.0.0.1:$DEMO_PORT/api/push" >/dev/null && break
  sleep 0.2
done
curl -sf "http://127.0.0.1:$DEMO_PORT/api/push" >/dev/null || { echo "the computer didn't start:"; cat "$DATA/computer.log"; exit 1; }

# The UI test's pictures: it writes NAME.want and waits for NAME.png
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
xcrun simctl uninstall "$SIM" "$BUNDLE" 2>/dev/null || true   # iOS asks for notifications again
since=$(date '+%Y-%m-%d %H:%M:%S')
fail=0
TEST_RUNNER_PUSH_COMPUTER="http://127.0.0.1:$DEMO_PORT/" TEST_RUNNER_PUSH_HUB="http://127.0.0.1:$PORT" \
TEST_RUNNER_PUSH_RELAY="http://127.0.0.1:$RELAY_PORT/" TEST_RUNNER_PUSH_SHOTS="$SHOTS" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/PushUITests test 2>&1 \
  | grep -E "push-ui:|error:|XCTAssert|Test Case .*(passed|failed)|\*\* TEST" || fail=1

probe() { xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
if probe | grep -q '"page":"Pay the electricity bill"'; then
  echo "ok    the tap opened task #40's page"
else
  echo "FAIL  the tap didn't open task #40's page"; probe | tail -2 | sed 's/^/        /'; fail=1
fi
echo "==> the notification extension said:"
xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --predicate 'subsystem == "sh.nightdrive.app" AND category == "push"' | grep -o 'push: .*' | sed 's/^/      /' || true
echo "==> the computer and the relay said:"
grep 'push-computer:' "$DATA/computer.log" | sed 's/^/      /'
grep -v '^\[.*\] 127.0.0.1:[0-9]* \(Accepted\|Closing\)' "$DATA/relay.log" | tail -5 | sed 's/^/      /'
for n in banner opened; do [ -f "$SHOTS/$n.png" ] && cp "$SHOTS/$n.png" "build/push-$n.png"; done
echo "==> screenshots: build/push-banner.png build/push-opened.png"
exit $fail
