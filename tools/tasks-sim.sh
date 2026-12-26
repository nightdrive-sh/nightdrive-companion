#!/usr/bin/env bash
# tools/tasks-sim.sh [DEVICE] — Tasks in the app through the Hub (Nightdrive #3401), its done-when in the simulator:
# a test Hub on the Mac (nightdrive-hub), a "computer" syncing with it (Nightdrive's config/hub and Tasks' library, which
# tools/mac.sh copies beside this tree as ../nightdrive-computer) and Companion's demo for the page's copy. With the
# computer's Companion off and the Hub out of reach, a task is added and another ticked in the page's Tasks view; with
# the Hub back both reach it, the computer's next sync has them and numbers the new one, and the open app shows that
# number. Prints each check and the page's last "probe:" line, saves build/tasks-*.png. Runs on the Mac (from Linux:
# tools/mac.sh tools/tasks-sim.sh). DEVICE is a simulator's name, by default an iPhone. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18762
DATA=$(mktemp -d -t tasks-sim)
HUB_PID='' DEMO_PID=''
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib" "$COMPUTER/config/signals"; do [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }; done
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config" "$DATA/run"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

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
hub_stop() { if [ -n "$HUB_PID" ]; then kill "$HUB_PID" 2>/dev/null || true; wait "$HUB_PID" 2>/dev/null || true; fi; HUB_PID=; : >"$DATA/hub.log"; }
demo_start() {
  # The desktop's Tasks code and icons the page shares (Nightdrive #4198) from the computer's copy beside it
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

# The computer: Tasks' files and the Hub's state in a home of its own
computer() {
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" NIGHTDRIVE_HUB_NO_TIMER=1 \
    "$PYTHON" "$COMPUTER/config/hub/lib/cli.py" "$@"
}
seed() {   # FILE UID NUMBER TITLE [PROPS...]
  local f=$1 uid=$2 n=$3 title=$4; shift 4
  mkdir -p "$(dirname "$f")"
  { printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Nightdrive//Tasks//EN\r\nBEGIN:VTODO\r\nUID:%s\r\n' "$uid"
    printf 'DTSTAMP:20261201T080000Z\r\nCREATED:20261201T080000Z\r\nSUMMARY:%s\r\nX-NIGHTDRIVE-NUMBER:%s\r\n' "$title" "$n"
    printf 'STATUS:NEEDS-ACTION\r\n'; for p in "$@"; do printf '%s\r\n' "$p"; done
    printf 'END:VTODO\r\nEND:VCALENDAR\r\n'; } >"$f"
}
task_file() { grep -l "SUMMARY:$1" "$DATA/computer/tasks"/*/*.ics 2>/dev/null | head -1; }

fail=0
check() {   # NAME COMMAND...: waits up to 40 s for COMMAND to succeed; says how long it took
  local name=$1 start=$SECONDS; shift
  for _ in $(seq 80); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name ($((SECONDS - start)) s)"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
  probe | tail -3 | sed 's/^/        /'
}
probe() { xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
last_rows() { probe | grep '"rows"' | tail -1; }
rows_say() { last_rows | grep -Eq "$1"; }
probe_says() { probe | grep -Eq "$1"; }
launch() {   # [STEPS]
  since=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$DEMO_PORT/" -hub.url "http://127.0.0.1:$PORT" \
    -hubprobe YES -tasksprobe YES -tasks.do "view:home${1:+|$1}" >/dev/null
}
shot() { xcrun simctl io "$DEVICE" screenshot "build/tasks-$1.png" >/dev/null 2>&1; }
has() { grep -q "$2" "$1"; }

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
mkdir -p build

echo "==> a computer with its tasks on a test Hub"
hub_start 0
mkdir -p "$DATA/computer/tasks/home"
printf 'Home\n' >"$DATA/computer/tasks/home/displayname"
seed "$DATA/computer/tasks/home/bill.ics" bill 40 "Pay the electricity bill"
seed "$DATA/computer/tasks/home/books.ics" books 41 "Return the library books"
# Needs you from the tasks' own files (Nightdrive #4198): one a session said waits for you, one Claude said is done,
# in a project with its own icon and colour
seed "$DATA/computer/tasks/home/garage.ics" garage 38 "Book the car's service" \
  "X-NIGHTDRIVE-WAITING:Which garage: the one in town or by the highway?" "X-NIGHTDRIVE-WAITING-AT:20261201T080000Z"
mkdir -p "$DATA/computer/tasks/nightdrive"
printf 'Nightdrive\n' >"$DATA/computer/tasks/nightdrive/displayname"
printf 'rocket\n' >"$DATA/computer/tasks/nightdrive/icon"
printf '#c071eb\n' >"$DATA/computer/tasks/nightdrive/color"
seed "$DATA/computer/tasks/nightdrive/docs.ics" docs 39 "Docs: the Tasks view" "CATEGORIES:feature" \
  "X-NIGHTDRIVE-SESSION:sim-session" "X-NIGHTDRIVE-READY:20261202T100000Z"
computer join "http://127.0.0.1:$PORT" --no-timer >/dev/null
check "the computer's tasks are on the Hub" curl -sf "http://127.0.0.1:$PORT/v1/c/tasks/files/home/bill.ics"

echo "==> the app, the computer's Companion on: its page and the Hub's tasks"
demo_start
launch
check "the Tasks view shows the Hub's tasks, numbered" rows_say '"t":"Pay the electricity bill","n":"#40"'
shot online
launch "view:needs|undo:18a3f"
check "Needs you has the waiting and the ready task" rows_say '"t":"Book the car.s service","n":"#38".*"t":"Docs: the Tasks view","n":"#39"'
check "an undo of the computer's goes on to it (#6034)" probe_says '"passed":"18a3f","status":200'
shot needs

echo "==> the computer's Companion off and no Hub: a task added, another ticked"
demo_stop
hub_stop
launch "add:Buy coffee|done:Pay the electricity bill"
check "the new task shows, \"new\" (no number yet)" rows_say '"t":"Buy coffee","n":"new"'
check "the ticked one shows done" rows_say '"t":"Pay the electricity bill","n":"#40","d":true'
check "both wait in the app (unreachable, 2 pending)" probe_says 'reach=unreachable pending=2'
sleep 2
shot offline
launch "undone:Book the car's service|view:needs"
check "done by mistake and undone, the computer off: it waits for the same again (#6034)" \
  probe_says '"undone":200,"was":true,"left":"","done":false,"waiting":"Which garage'
check "with the computer off, Needs you from the copy's files" rows_say '"t":"Docs: the Tasks view","n":"#39"'
shot needs-offline
launch       # Home's list again, where the new task's number is to come

echo "==> the Hub back: both reach it, the computer has them and numbers the new one"
hub_start "$PORT"
check "nothing waits in the app" probe_says 'reach=reachable pending=0'
computer sync --quiet || true
check "the computer has the new task" sh -c "grep -l 'SUMMARY:Buy coffee' '$DATA'/computer/tasks/home/*.ics"
NEW=$(task_file "Buy coffee")
check "the computer gave it the next number, #42" has "$NEW" 'X-NIGHTDRIVE-NUMBER:42'
check "the ticked task is done on the computer" has "$DATA/computer/tasks/home/bill.ics" 'STATUS:COMPLETED'
check "the number reaches the open app" rows_say '"t":"Buy coffee","n":"#42"'
shot numbered

echo "==> a task's page (Nightdrive #4199): its note, its conversation and its field with the computer on; read only off"
# One with a session the demo has a conversation for (Companion's taskruns.DEMO_THREADS) and a note with boxes
seed "$DATA/computer/tasks/nightdrive/release.ics" release 4101 "Release notes for 0.7" "CATEGORIES:feature" \
  "X-NIGHTDRIVE-SESSION:demo-session-4101" "DESCRIPTION:Draft from the release lines.\\n\\n- [x] Gather the lines (#3706)\\n- [ ] The picture"
computer sync --quiet || true
demo_start
launch "view:nightdrive|open:Release notes for 0.7"
check "its page opens, with its note" probe_says '"page":"Release notes for 0.7"'
sleep 4     # the check may read the last launch's lines: the page has its time to come
shot page-note
launch "view:nightdrive|open:Release notes for 0.7|pane:1"
check "its conversation, from the computer, and the field" probe_says '"page":"Release notes for 0.7","msgs":[1-9][0-9]*,"field":true,"off":""'
check "its bar: Edit, Later, Done" probe_says '"buttons":"Edit,Later,Done"'
sleep 4     # the check may read the last launch's lines: the page has its time to come
shot page-claude
demo_stop
launch "view:nightdrive|open:Release notes for 0.7|pane:1"
check "the computer off: the conversation as kept, no field" probe_says '"page":"Release notes for 0.7","msgs":[1-9][0-9]*,"field":false,"off":"[^"]*The computer is off'
sleep 4     # the check may read the last launch's lines: the page has its time to come
check "the computer off: Later dimmed, Edit and Done not" probe_says '"buttons":"Edit,Later [(]off[)],Done"'
shot page-offline

echo "      $(last_rows)"
echo "==> screenshots: build/tasks-online.png build/tasks-needs.png build/tasks-offline.png build/tasks-needs-offline.png build/tasks-numbered.png build/tasks-page-{note,claude,offline}.png"
exit $fail
