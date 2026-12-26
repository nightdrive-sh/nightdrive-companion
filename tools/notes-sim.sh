#!/usr/bin/env bash
# tools/notes-sim.sh [DEVICE] — Notes in the app through the Hub (Nightdrive #4074), its done-when in the simulator:
# a test Hub on the Mac (nightdrive-hub), a "computer" syncing its ~/Notes with it (Nightdrive's config/hub and Notes'
# library, which tools/mac.sh copies beside this tree as ../nightdrive-computer) and Companion's demo for the page's
# copy. With the computer's Companion off and the Hub out of reach, a note is edited and a new one written in the page's
# Notes view; with the Hub back both are in the computer's ~/Notes. Then a note edited on the computer and in the app
# before they synced: both texts kept, the app's as "Title (iPhone).md". Prints each check and saves build/notes-*.png.
# Runs on the Mac (from Linux: tools/mac.sh tools/notes-sim.sh). DEVICE is a simulator's name, by default an iPhone.
# Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18763
DATA=$(mktemp -d -t notes-sim)
NOTES=$DATA/computer/Notes
HUB_PID='' DEMO_PID='' PORT=0
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib" "$COMPUTER/config/signals" "$COMPUTER/plugins/notes/lib"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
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
  (cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c "import server; server.serve($DEMO_PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
demo_stop() { if [ -n "$DEMO_PID" ]; then kill "$DEMO_PID" 2>/dev/null || true; wait "$DEMO_PID" 2>/dev/null || true; fi; DEMO_PID=; }
app_stop() { xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; }
cleanup() { hub_stop || true; demo_stop || true; app_stop; rm -rf "$DATA"; }
trap cleanup EXIT

# The computer: its ~/Notes and the Hub's state in a home of its own (a notes folder: it syncs Notes)
computer() {
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" XDG_CACHE_HOME="$DATA/computer/cache" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" \
  NOTES_DIR="$NOTES" NIGHTDRIVE_HUB_NO_TIMER=1 "$PYTHON" "$COMPUTER/config/hub/lib/cli.py" "$@"
}

fail=0
check() {   # NAME COMMAND...: waits up to 40 s for COMMAND to succeed; says how long it took
  local name=$1 start=$SECONDS; shift
  for _ in $(seq 80); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name ($((SECONDS - start)) s)"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
  probe | tail -2 | sed 's/^/        /'
}
probe() { xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o '[a-z]*probe: .*' || true; }
last_look() { probe | grep '"rows"' | tail -1; }
look_says() { last_look | grep -Eq "$1"; }
probe_says() { probe | grep -Eq "$1"; }
launch() {   # [STEPS]
  since=$(date '+%Y-%m-%d %H:%M:%S')
  app_stop
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$DEMO_PORT/" -hub.url "http://127.0.0.1:$PORT" \
    -hubprobe YES -notesprobe YES -notes.do "${1:-}" >/dev/null
}
steps_done() { probe_says "\"step\":\"$1"; }
shot() { xcrun simctl io "$DEVICE" screenshot "build/notes-$1.png" >/dev/null 2>&1; }
has() { grep -q "$2" "$1"; }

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

echo "==> a computer with its notes on a test Hub"
hub_start 0
mkdir -p "$NOTES/Work"
printf '# Plan\n\nBuy milk\n' >"$NOTES/Plan.md"
printf '# Shopping list\n\n- [ ] Coffee\n' >"$NOTES/Shopping list.md"
printf '# Release 0.7\n\nCompanion'"'"'s Notes #work\n' >"$NOTES/Work/Release 0.7.md"
computer join "http://127.0.0.1:$PORT" --no-timer >/dev/null
check "the computer's notes are on the Hub" curl -sf "http://127.0.0.1:$PORT/v1/c/notes/files/Plan.md"

echo "==> the app, the computer's Companion on: the Hub's notes"
demo_start
launch "open:Release 0.7"
check "the Notes view shows the Hub's notes" look_says '"rows":\[[^]]*"Plan"'
check "a note opens with its text" look_says '"note":"Release 0.7","text":"Companion.s Notes #work"'
sleep 2
shot online

echo "==> the computer's Companion off and no Hub: a note edited, a new one written"
demo_stop
hub_stop
launch 'open:Plan|append:\nWritten on the phone.|new:# Packing for Lapland\n\n- [ ] Wool socks'
check "the steps are done" steps_done "new:"
check "the new note shows" look_says '"rows":\["Packing for Lapland"'
check "both wait in the app (unreachable, 2 pending)" probe_says 'reach=unreachable pending=2'
sleep 2
shot offline

echo "==> the Hub back: both reach it, and the computer's ~/Notes"
hub_start "$PORT"
check "nothing waits in the app" probe_says 'reach=reachable pending=0'
computer sync --quiet || true
check "the computer has the new note" has "$NOTES/Packing for Lapland.md" 'Wool socks'
check "the computer has the edit" has "$NOTES/Plan.md" 'Written on the phone.'

echo "==> the same note edited on both before they synced: two files, no text lost"
app_stop
hub_stop
printf '# Shopping list\n\n- [ ] Coffee\n- [ ] Bread from the computer\n' >"$NOTES/Shopping list.md"
launch 'open:Shopping list|append:\n- [ ] Eggs from the phone'
check "the edit waits in the app" probe_says 'reach=unreachable pending=1'
app_stop
hub_start "$PORT"
computer sync --quiet || true       # the computer's edit reaches the Hub first
launch
check "the app keeps its side as \"Shopping list (iPhone)\"" look_says '"Shopping list [(]iPhone[)]"'
check "nothing waits in the app" probe_says 'reach=reachable pending=0'
sleep 2
shot conflict
computer sync --quiet || true
check "the computer's edit stays in its place" has "$NOTES/Shopping list.md" 'Bread from the computer'
check "the phone's edit is beside it, its heading saying so" sh -c \
  "grep -q '^# Shopping list (iPhone)' '$NOTES/Shopping list (iPhone).md' && grep -q 'Eggs from the phone' '$NOTES/Shopping list (iPhone).md'"

echo "      $(last_look)"
echo "==> screenshots: build/notes-online.png build/notes-offline.png build/notes-conflict.png"
exit $fail
