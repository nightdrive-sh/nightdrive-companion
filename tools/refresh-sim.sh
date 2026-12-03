#!/usr/bin/env bash
# tools/refresh-sim.sh [DEVICE] — #4382's done-when in the simulator: a long time in the background, then the front.
# A test Hub and Companion's demo as the computer; the UI test (NightdriveUITests/BackgroundUITests) opens the page,
# sends the app to the background, where iOS runs the Hub's background refresh (BGAppRefreshTask through
# DebugRefreshProbe: build 126 trapped there), this script then ends the page's web content process, as iOS does after
# a while away (simctl has no memory warning to send), and the app comes back to the front. Checks: the same process
# all along, the refresh ran off the main thread and completed, the page loaded again, and a task put on the Hub while
# the app was away is in its copy. Saves build/refresh-front.png and build/refresh-back.png. Runs on the Mac (from
# Linux: tools/mac.sh tools/refresh-sim.sh). DEVICE is a simulator's name or UDID. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro Max"}     # an iOS 27 one, as the phones run, and one other runs leave alone
BUNDLE=sh.nightdrive.app
DEMO_PORT=18766     # the demo lets in only its own Host, 127.0.0.1:PORT
DATA=$(mktemp -d -t refresh-sim)
STEPS=$PWD/build/refresh-steps
HUB_PID='' DEMO_PID='' STEPPER_PID='' PORT=''
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/signals"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[[ $DEVICE =~ ^[0-9A-F-]{36}$ ]] && SIM=$DEVICE
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

cleanup() {
  for p in $HUB_PID $DEMO_PID $STEPPER_PID; do { kill "$p" && wait "$p"; } 2>/dev/null || true; done
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> a test Hub and the computer (Companion's demo)"
(cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
for _ in $(seq 50); do
  PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2 || true)
  [ -n "$PORT" ] && break
  sleep 0.1
done
[ -n "$PORT" ] || { echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1; }
(cd "$DATA/root/config/companion/lib" && exec "$PYTHON" -c "import server; server.serve($DEMO_PORT, True)") \
  >"$DATA/demo.log" 2>&1 &
DEMO_PID=$!
for _ in $(seq 50); do
  curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest" >/dev/null && break
  sleep 0.1
done
curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest" >/dev/null \
  || { echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1; }

# The web content processes of this simulator's apps: the Mac's own processes, children of the simulator's launchd_sim
# (its command line has the UDID). Only the app under test runs a web view in a fresh simulator.
web_content() {
  local sim_launchd
  sim_launchd=$(pgrep -f "launchd_sim .*/Devices/$SIM/" | head -1)
  [ -n "$sim_launchd" ] || return 0
  ps ax -o pid=,ppid=,command= | awk -v l="$sim_launchd" '$2 == l && /com\.apple\.WebKit\.WebContent/ { print $1 }'
}

# The UI test's steps: it writes NAME.want and waits for NAME.done
rm -rf "$STEPS"
mkdir -p "$STEPS"
( while true; do
    for w in "$STEPS"/*.want; do
      [ -e "$w" ] || continue
      n=$(basename "$w" .want)
      rm -f "$w"
      case $n in
        front|back) xcrun simctl io "$SIM" screenshot "build/refresh-$n.png" >/dev/null 2>&1 || true ;;
        away)
          pids=$(web_content)
          echo "      web content processes: ${pids:-none}" >"$STEPS/away.log"
          # shellcheck disable=SC2086  # one pid a word
          [ -n "$pids" ] && kill -9 $pids
          # A task from another device while the app is away: it must reach the app's copy once it is back
          curl -sf -X PUT --data-binary 'while away' "http://127.0.0.1:$PORT/v1/c/tasks/files/work/away.ics?base=0" \
            >/dev/null || echo "      the Hub didn't take the task" >>"$STEPS/away.log"
          sleep 1 ;;
      esac
      : >"$STEPS/$n.done"
    done
    sleep 0.2
  done ) &
STEPPER_PID=$!

echo "==> the UI test"
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$SIM" "$BUNDLE" 2>/dev/null || true
since=$(date '+%Y-%m-%d %H:%M:%S')
fail=0
TEST_RUNNER_REFRESH_COMPUTER="http://127.0.0.1:$DEMO_PORT/" TEST_RUNNER_REFRESH_HUB="http://127.0.0.1:$PORT" \
TEST_RUNNER_REFRESH_STEPS="$STEPS" \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:NightdriveUITests/BackgroundUITests test 2>&1 \
  | grep -E "refresh-ui:|error:|XCTAssert|Test Case .*(passed|failed)|\*\* TEST" || fail=1
[ -f "$STEPS/away.log" ] && cat "$STEPS/away.log"

log() { xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
lines=$(log)
check() {   # NAME PATTERN: some probe line matches PATTERN (grep -E)
  if echo "$lines" | grep -Eq "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
check "the refresh's handler ran, off the main thread as on a phone" \
  'refreshprobe: launch handler ran \(main thread: no\)'
check "the refresh completed" 'refreshprobe: completed success=yes'
web=$(echo "$lines" | grep -c '^probe: .*"url"' || true)
if [ "$web" -ge 2 ]; then echo "ok    the page loaded again after its process ended ($web loads)"; else
  echo "FAIL  the page loaded again after its process ended ($web loads)"; fail=1; fi
COPY="$(xcrun simctl get_app_container "$SIM" "$BUNDLE" data 2>/dev/null)/Library/Application Support/Hub/files/tasks"
if [ "$(cat "$COPY/work/away.ics" 2>/dev/null)" = 'while away' ]; then
  echo "ok    the Hub sync came back: a task made while away is in the app's copy"
else
  echo "FAIL  the Hub sync came back: a task made while away is in the app's copy"; fail=1
fi
echo "==> the app said:"
echo "$lines" | grep -E 'refreshprobe:|hubprobe: (start|reach)' | sed 's/^/      /' | tail -12
echo "==> screenshots: build/refresh-front.png build/refresh-back.png"
exit $fail
