#!/usr/bin/env bash
# tools/remind-sim.sh [DEVICE] — Nightdrive #4498's done-when in the simulator: a reminder's notification has the
# desktop banner's Done and Later, and a press is answered on the computer without the app opening. A test computer
# (tools/push-computer.py: Companion's demo, whose POST /api/remind/ID/done|later prints what remind would run) and
# Ferry's relay code as Companion's relay, as tools/push-sim.sh has them. The UI test (NightdriveUITests/RemindUITests)
# subscribes, sends two reminders with the app in the background, holds each banner open, checks its four buttons and
# presses Done on one and Tomorrow 9:00 on the other; this script then checks the computer got both. Two more, whose
# presses the computer doesn't answer, must be on a test Hub as Nightdrive's protocol.md has them (#5734). The simulator
# doesn't run the notification extension for a simctl push, so the computer's /mock/remind hands it over with the
# category the extension sets on a phone (PushMessage.category, RemindActionTests). Saves build/remind-{banner,buttons,
# pressed}.png. Runs on the Mac (from Linux: tools/mac.sh tools/remind-sim.sh); needs php and uv (Homebrew) and Ferry's
# repo at $FERRY_REPO or ../ferry. Exit 1 when a check fails.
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
DEMO_PORT=18768
RELAY_PORT=47291
DATA=$(mktemp -d -t remind-sim)
SHOTS=$PWD/build/remind-shots
DEMO_PID='' RELAY_PID='' SHOOTER_PID='' HUB_PID='' HUB_PORT=''
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/signals" "$FERRY_REPO/relay/public"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() {
  for p in $DEMO_PID $RELAY_PID $SHOOTER_PID $HUB_PID; do kill "$p" 2>/dev/null || true; done
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> a test Hub"
(cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
for _ in $(seq 50); do
  HUB_PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2 || true)
  [ -n "$HUB_PORT" ] && break
  sleep 0.1
done
[ -n "$HUB_PORT" ] || { echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1; }

# Its reminders are on, as `nightdrive hub setup … rules on` leaves them
HUB_ID=$(curl -sf "http://127.0.0.1:$HUB_PORT/v1/info" | python3 -c 'import json, sys; print(json.load(sys.stdin)["server"])')
service="{\"on\": true, \"hub\": \"$HUB_ID\", \"service\": \"sim\"}"
curl -sf -X PUT --data-binary "$service" -H "Hub-Hash: $(printf %s "$service" | shasum -a 256 | cut -d' ' -f1)" \
  "http://127.0.0.1:$HUB_PORT/v1/c/remind/files/service.json?base=0" >/dev/null || { echo "the Hub took no service.json" >&2; exit 1; }

echo "==> the test computer (demo + push) and the relay"
(cd "$DATA/root/config/companion/lib" && PUSH_SIM="$SIM" COMPANION_SHARED_FROM="$COMPUTER" \
  exec uv run -q -p "$PYTHON" --with cryptography python3 "$OLDPWD/tools/push-computer.py" "$DEMO_PORT") \
  >"$DATA/computer.log" 2>&1 &
DEMO_PID=$!
cp -R "$FERRY_REPO/relay" "$DATA/relay"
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
TEST_RUNNER_PUSH_COMPUTER="http://127.0.0.1:$DEMO_PORT/" TEST_RUNNER_PUSH_RELAY="http://127.0.0.1:$RELAY_PORT/" \
TEST_RUNNER_PUSH_SHOTS="$SHOTS" TEST_RUNNER_PUSH_HUB="http://127.0.0.1:$HUB_PORT" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/RemindUITests test 2>&1 \
  | grep -E "push-ui:|error:|XCTAssert|Test Case .*(passed|failed)|\*\* TEST" || fail=1

sleep 2   # the second press's request
for want in "done r1" "later r2 tomorrow"; do
  if grep -q "companion: remind: $want\$" "$DATA/computer.log"; then
    echo "ok    the computer ran remind $want"
  else
    echo "FAIL  the computer never ran remind $want"; fail=1
  fi
done
# The presses the computer didn't answer: ID, action, how far Later's time is from the press, the text
while read -r id action wait text; do
  if got=$(curl -sf "http://127.0.0.1:$HUB_PORT/v1/c/remind/files/answers/laptop-0a1b2c3d/$id.json") &&
    python3 -c 'import json, sys, time
a, (rid, action, wait, text) = json.loads(sys.argv[1]), sys.argv[2:]
ok = (a["id"], a["action"], a["message"]) == (rid, action, text) and abs(time.time() - a["made"]) < 300
sys.exit(not (ok and a.get("at", a["made"]) - a["made"] == int(wait)))' "$got" "$id" "$action" "$wait" "$text"; then
    echo "ok    the Hub has $id's $action"
  else
    echo "FAIL  the Hub hasn't $id's $action: ${got:-nothing}"; fail=1
  fi
done <<'ANSWERS'
off-1 done 0 Water the plants
off-2 later 900 Feed the cat
ANSWERS
echo "==> the app said:"
xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --predicate 'subsystem == "sh.nightdrive.app" AND category == "push"' | grep -o 'push: .*' | sed 's/^/      /' || true
echo "==> the computer said:"
grep -E 'push-computer:|companion: remind|/api/remind' "$DATA/computer.log" | sed 's/^/      /'
for n in banner buttons pressed; do [ -f "$SHOTS/$n.png" ] && cp "$SHOTS/$n.png" "build/remind-$n.png"; done
echo "==> screenshots: build/remind-banner.png build/remind-buttons.png build/remind-pressed.png"
exit $fail
