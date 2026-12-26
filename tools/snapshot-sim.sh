#!/usr/bin/env bash
# tools/snapshot-sim.sh [DEVICE] — the sessions' snapshot (Nightdrive #4073), its done-when in the simulator: a test Hub
# on the Mac (nightdrive-hub), Companion's demo as the computer (Nightdrive's config/companion, which tools/mac.sh
# copies beside this tree as ../nightdrive-companion-web) and its snapshot written to the Hub by Companion's own
# writer (lib/snapshot.py, with Nightdrive's config/hub/lib from ../nightdrive-computer), as its server does before it
# stops. With the computer on, the live tiles; with it off, the app shows the snapshot dimmed, a session's question and
# last line, the time it was read and no buttons, and a tap on a Tasks run's tile opens its task's page in the
# Tasks view (#4192); with the computer back, the live tiles again. Prints each check and saves build/snap-*.png. Runs on the Mac (from Linux: tools/mac.sh
# tools/snapshot-sim.sh). DEVICE is a simulator's name, by default an iPad. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18776     # not tasks-sim.sh's, so both can run; the demo lets in only its own Host, 127.0.0.1:PORT
DATA=$(mktemp -d -t snapshot-sim)
HUB_PID='' DEMO_PID='' PORT=''
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib" "$COMPUTER/config/signals"; do [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }; done
[ -f "$WEB_REPO/lib/snapshot.py" ] || { echo "Companion at $WEB_REPO has no snapshot.py (Nightdrive #4073)" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config" "$DATA/run"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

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
hub_stop() { if [ -n "$HUB_PID" ]; then kill "$HUB_PID" 2>/dev/null || true; wait "$HUB_PID" 2>/dev/null || true; fi; HUB_PID=; }
demo_start() {
  (cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c "import server; server.serve($DEMO_PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
demo_stop() { if [ -n "$DEMO_PID" ]; then kill "$DEMO_PID" 2>/dev/null || true; wait "$DEMO_PID" 2>/dev/null || true; fi; DEMO_PID=; }
cleanup() { hub_stop || true; demo_stop || true; xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; rm -rf "$DATA"; }
trap cleanup EXIT

# The computer's Tasks, the run's task among them, on the Hub (the app's Tasks view reads its copy from there, #4192)
computer() {
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" NIGHTDRIVE_HUB_NO_TIMER=1 \
    "$PYTHON" "$COMPUTER/config/hub/lib/cli.py" "$@"
}
seed_task() {   # NUMBER TITLE: a task in the computer's Nightdrive list
  mkdir -p "$DATA/computer/tasks/nightdrive"
  printf 'Nightdrive\n' >"$DATA/computer/tasks/nightdrive/displayname"
  { printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Nightdrive//Tasks//EN\r\nBEGIN:VTODO\r\nUID:task-%s\r\n' "$1"
    printf 'DTSTAMP:20261201T080000Z\r\nCREATED:20261201T080000Z\r\nSUMMARY:%s\r\nX-NIGHTDRIVE-NUMBER:%s\r\n' "$2" "$1"
    printf 'STATUS:NEEDS-ACTION\r\nEND:VTODO\r\nEND:VCALENDAR\r\n'; } >"$DATA/computer/tasks/nightdrive/task-$1.ics"
}

# The computer's server writes its sessions as it stops: here the demo's sessions, through the same writer
write_snapshot() {
  (cd "$DATA/root/config/companion/lib" && PYTHONPATH="$COMPUTER/config/hub/lib" "$PYTHON" -c "
import time, sessions, snapshot
w = snapshot.Writer(config=lambda: {'url': 'http://127.0.0.1:$PORT'})
w.latest = (snapshot.public(sessions.Demo().look()), time.time())
assert w.flush(), 'not written'
print(w.name)")
}

fail=0
check() {   # NAME COMMAND...: waits up to 40 s for COMMAND to succeed; says how long it took
  local name=$1 start=$SECONDS; shift
  for _ in $(seq 80); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name ($((SECONDS - start)) s)"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
  last | sed 's/^/        /'
}
probe() { xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
last() { probe | grep '"what":"snap"' | tail -1; }
says() { last | grep -Eq "$1"; }
no_buttons() { last | grep -q '"buttons":0' && ! last | grep -Eq '"buttons":[1-9]'; }
launch() {
  since=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$DEMO_PORT/" -hub.url "http://127.0.0.1:$PORT" \
    -snapprobe YES >/dev/null
}
shot() { sleep 1; xcrun simctl io "$DEVICE" screenshot "build/snap-$1.png" >/dev/null 2>&1; }

echo "==> building for the simulator"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
xcrun simctl privacy "$DEVICE" grant speech-recognition "$BUNDLE" 2>/dev/null || true
xcrun simctl privacy "$DEVICE" grant speech "$BUNDLE" 2>/dev/null || true
mkdir -p build

echo "==> the computer on: the live tiles"
hub_start
seed_task 3919 "Companion: Tasks' runs"
computer join "http://127.0.0.1:$PORT" --no-timer >/dev/null
check "the run's task is on the Hub" curl -sf "http://127.0.0.1:$PORT/v1/c/tasks/files/nightdrive/task-3919.ics"
demo_start
launch
check "the live sessions show, no snapshot" says '"off":false,"shown":false,"live":[1-9]'
shot on

echo "==> the computer shuts down mid-session: its snapshot goes to the Hub"
HOST=$(write_snapshot)
check "the snapshot is on the Hub" curl -sf "http://127.0.0.1:$PORT/v1/c/companion/files/$HOST/sessions.json"
demo_stop

echo "==> the computer off: the app shows the snapshot, read only"
launch
check "the snapshot shows in place of Sessions" says '"off":true,"shown":true'
check "in Sessions' view, opened from its tile on the home" says '"app":"sessions"'
shot off
check "with the time it was read" says '"note":"As it was at [0-9]'
check "a session's open question" says '"text":"Which order should threads sort in'
check "a session's last line" says '"text":"Keep the old relay port as a fallback'
check "no buttons on its tiles" no_buttons
check "a Tasks run's tile asks for its task" says '"tapped":3919'
check "and opens it in the Tasks view" says '"app":"tasks","page":"Companion: Tasks'"'"' runs","meta":"#3919'
shot task

echo "==> the computer back: live again"
demo_start
check "the live tiles, the snapshot gone" says '"off":false,"shown":false,"live":[1-9]'
shot back

echo "      $(last | cut -c1-400)"
echo "==> screenshots: build/snap-on.png build/snap-off.png build/snap-task.png build/snap-back.png"
exit $fail
