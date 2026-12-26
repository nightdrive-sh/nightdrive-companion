#!/usr/bin/env bash
# tools/update-sim.sh OLD_APP [closed|open] — an update in the simulator (Nightdrive #6043): the first opening of this tree's
# build on the data an earlier build left. OLD_APP is that build's debug .app for the simulator. A test Hub has $TASKS
# made-up tasks (2700, one with a 250 KB note); the old build syncs them and is ended; the computer changes $CHANGED of
# them and Companion's page changes too; this build is installed over it and opened, Tasks in view, as the sync brings
# the changes. The Hub also has $PICTURES Inbox pictures of 1 MB (800), and the scans' kept hashes (state/hashes) are
# taken away before that opening, so the whole copy is read: build 189 held all it read and iOS ended it at 3.3 GB. The
# simulator has no such limit, so the check is the memory's peak, at most $MOST MB (700). With `open` the new build is installed while the old one is still open, which shows whether iOS ends an
# app being updated, and whether that leaves a report. One round, on a simulator of its own, as only a first opening
# counts; several can run at once with a DEMO_PORT each and $NEW_APP, this tree's build made before them.
# Checked: the app's process is the same one from its opening until $STAY s after its sync, it has every task, nothing is
# left waiting, and the Mac has no new crash report. Runs on the Mac (from Linux:
# tools/mac.sh tools/update-sim.sh …). Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
OLD_APP=${1:?usage: tools/update-sim.sh OLD_APP [ROUNDS]}
MODE=${2:-closed}
case $MODE in closed|open) ;; *) echo "closed or open, not $MODE" >&2; exit 2 ;; esac
TASKS=${TASKS:-2700} CHANGED=${CHANGED:-600} PICTURES=${PICTURES:-800} MOST=${MOST:-700} STAY=${STAY:-15}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${DEVICE:-"iPhone 17 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=${DEMO_PORT:-18791}
REPORTS=$HOME/Library/Logs/DiagnosticReports
DATA=$(mktemp -d -t update-sim)
HUB_PID='' DEMO_PID='' SIM=''
[ -d "$OLD_APP" ] || { echo "no app at $OLD_APP" >&2; exit 2; }
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib"; do [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }; done
# shellcheck source=tools/uitest-lib.sh
. tools/uitest-lib.sh
cleanup() {
  for p in "$HUB_PID" "$DEMO_PID"; do [ -z "$p" ] || kill "$p" 2>/dev/null || true; done
  drop_simulator
  rm -rf "$DATA"
}
trap cleanup EXIT

# Copies of its own: another run's tools/mac.sh may write the shared ones meanwhile
mkdir -p "$DATA/root/config" "$DATA/run"
cp -R "$COMPUTER" "$DATA/computer-code"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$DATA/computer-code/config/signals" "$DATA/root/config/signals"

wait_for() {   # SECONDS COMMAND...
  local end=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do [ $SECONDS -lt $end ] || return 1; sleep 0.5; done
}
hub_port() { PORT=$(grep -o '127\.0\.0\.1:[0-9]*' "$DATA/hub.log" | head -1 | cut -d: -f2); [ -n "$PORT" ]; }
(cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
for _ in $(seq 50); do if hub_port; then break; fi; sleep 0.2; done
[ -n "${PORT:-}" ] || { echo "the Hub didn't start:"; cat "$DATA/hub.log"; exit 1; }
demo_up() { curl -sf -H "Host: 127.0.0.1:$DEMO_PORT" "http://127.0.0.1:$DEMO_PORT/api/app/manifest"; }
demo_start() {
  (cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$DATA/computer-code" \
    exec "$PYTHON" -c "import server; server.serve($DEMO_PORT, True)") >>"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  wait_for 20 demo_up || { echo "the demo didn't start:"; tail -20 "$DATA/demo.log"; exit 1; }
}
demo_stop() { kill "$DEMO_PID" 2>/dev/null || true; wait "$DEMO_PID" 2>/dev/null || true; DEMO_PID=''; }
computer() {
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" NIGHTDRIVE_HUB_NO_TIMER=1 \
    "$PYTHON" "$DATA/computer-code/config/hub/lib/cli.py" "$@"
}
tasks() {   # FROM COUNT WORD: made-up tasks, a tenth of them done, some inside another, with the fields Tasks writes
  "$PYTHON" - "$DATA/computer/tasks" "$@" <<'PY'
import pathlib, sys
root, first, count, word = pathlib.Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
for n in range(first, first + count):
    folder = root / f"list{n % 5}"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "displayname").write_text(f"List {n % 5}\n")
    note = f"{word}: " + "Made-up words\\, with a comma and ä. - [ ] a box\\n" * (5000 if n == 7 else 20 + n % 40)
    lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Nightdrive//Tasks//EN", "BEGIN:VTODO", f"UID:t{n}",
             "DTSTAMP:20261201T080000Z", f"LAST-MODIFIED:202612{'02' if word == 'First' else '26'}T080000Z",
             "CREATED:20261201T080000Z", f"SUMMARY:{word} task {n}", f"X-NIGHTDRIVE-NUMBER:{n}", f"DESCRIPTION:{note}"]
    lines += ["STATUS:COMPLETED", "COMPLETED:20261201T090000Z"] if n % 10 == 0 else ["STATUS:NEEDS-ACTION"]
    if n % 7 == 0: lines += [f"X-NIGHTDRIVE-WAITING:a choice {n}", "X-NIGHTDRIVE-WAITING-AT:20261202T080000Z"]
    if n % 9 == 0 and n > 9: lines += [f"RELATED-TO;RELTYPE=PARENT:t{n - 5}"]
    (folder / f"t{n}.ics").write_text("\r\n".join(lines + ["END:VTODO", "END:VCALENDAR", ""]), newline="")
PY
}
pictures() {   # straight to the Hub, as another computer's messages
  "$PYTHON" - "$PORT" "$PICTURES" <<'PY'
import hashlib, http.client, os, sys
hub, block = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1])), os.urandom(1 << 20)
for i in range(int(sys.argv[2])):
    data = i.to_bytes(8, "big") + block[8:]
    hub.request("PUT", f"/v1/c/inbox/files/20261201-080000-{i:04x}/a.png?base=0", data,
                {"Hub-Hash": hashlib.sha256(data).hexdigest(), "Content-Type": "application/octet-stream"})
    answer = hub.getresponse()
    if answer.status != 200: sys.exit(f"the Hub refused a picture: {answer.status} {answer.read()[:200]}")
    answer.read()
PY
}
page() { printf '\n:root { --update-sim: %s; }\n' "$1" >>"$DATA/root/config/companion/web/app.css"; }

fail=0
say() { if [ "$1" = 0 ]; then echo "ok    $2"; else echo "FAIL  $2"; fail=1; fi; }
probe() { xcrun simctl spawn "$SIM" log show --start "$since" --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' 2>/dev/null | grep -o '[a-z]*probe: .*' || true; }
synced() { probe | grep -q 'reach=reachable pending=0 synced=2.*tasks fetched'; }
app_pid() { xcrun simctl spawn "$SIM" launchctl list | awk -v b="$BUNDLE" 'index($3, b) && $1 != "-" { print $1; exit }'; }
launch() {   # sets PID
  since=$(date '+%Y-%m-%d %H:%M:%S')
  PID=$(xcrun simctl launch "$SIM" "$BUNDLE" -machine.url "http://127.0.0.1:$DEMO_PORT/" -hub.url "http://127.0.0.1:$PORT" \
    -hubprobe YES -tasksprobe YES -tasks.do "view:list1" | awk '{ print $2 }')
}
reports() { find "$REPORTS" -name 'Nightdrive*' -o -name 'com.apple.WebKit.WebContent*' 2>/dev/null | sort; }
ours() {   # the new reports that are this simulator's
  comm -13 "$DATA/before" <(reports) | while read -r f; do if grep -q "$SIM" "$f"; then echo "$f"; fi; done
}
has_all() {   # the app's copy has as many tasks as the Hub, and the changed ones as changed
  local dir; dir=$(xcrun simctl get_app_container "$SIM" "$BUNDLE" data)/Library/Application\ Support/Hub/files/tasks
  local n c; n=$(find "$dir" -name 't*.ics' | wc -l | tr -d ' ')
  c=$(grep -rl "SUMMARY:$1 task" "$dir" | wc -l | tr -d ' ')
  echo "      $n tasks in the app, $c as last changed"
  [ "$n" = "$TASKS" ] && [ "$c" = "$2" ]
}
stays() {   # watches PID until its sync is through and $STAY s more; its memory's peak in PEAK (MB)
  local end=$((SECONDS + 180)) quiet=0
  PEAK=0
  while [ $SECONDS -lt $end ]; do
    kill -0 "$PID" 2>/dev/null || { echo "      ended $(($(date +%s) - $(date -j -f '%Y-%m-%d %H:%M:%S' "$since" +%s))) s after it opened"; return 1; }
    local mb; mb=$(($(ps -o rss= -p "$PID" 2>/dev/null | tr -d ' ' || echo 0) / 1024))
    [ "$mb" -le "$PEAK" ] || PEAK=$mb
    if [ $quiet = 0 ] && synced; then quiet=1; end=$((SECONDS + STAY)); echo "      synced"; fi
    sleep 0.5
  done
  [ $quiet = 1 ]
}

if [ -z "${NEW_APP:-}" ]; then
  echo "==> building"
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
    -destination "generic/platform=iOS Simulator" -derivedDataPath build/sim build -quiet
  NEW_APP=$PWD/build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
fi

echo "==> the old build with $TASKS tasks ($MODE)"
reports >"$DATA/before"
make_simulator "Nightdrive update" "$DEVICE"
tasks 1 "$TASKS" First
computer join "http://127.0.0.1:$PORT" --no-timer >/dev/null
pictures
demo_start
wait "$BOOT_PID"
xcrun simctl install "$SIM" "$OLD_APP"
xcrun simctl privacy "$SIM" grant microphone "$BUNDLE"
launch
if STAY=3 stays; then say 0 "the old build has synced (peak $PEAK MB)"; else say 1 "the old build has synced"; fi

echo "==> $CHANGED tasks and the page changed, the new build installed over it"
change() { tasks 1 "$CHANGED" Second; computer sync --quiet || true; }
if [ "$MODE" = open ]; then
  xcrun simctl install "$SIM" "$NEW_APP"
  sleep 2
  if kill -0 "$PID" 2>/dev/null; then echo "      installed while open: the old process goes on"
  else echo "      installed while open: iOS ended the old process, crash reports: $(ours | wc -l | tr -d ' ')"; fi
  change
else
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -rf "$(xcrun simctl get_app_container "$SIM" "$BUNDLE" data)/Library/Application Support/Hub/state/hashes"
  demo_stop
  page new
  change
  demo_start
  xcrun simctl install "$SIM" "$NEW_APP"
fi
launch
if stays; then say 0 "the new build's first opening goes on (peak $PEAK MB)"; else say 1 "the new build's first opening goes on"; fi
say "$([ "$PEAK" -le "$MOST" ] && echo 0 || echo 1)" "its memory's peak is at most $MOST MB ($PEAK)"
if has_all Second "$CHANGED"; then say 0 "no task is lost"; else say 1 "no task is lost"; fi
sleep 3
new=$(ours)
say "$([ -z "$new" ] && echo 0 || echo 1)" "no crash report"
if [ -n "$new" ]; then
  mkdir -p build/update-reports
  while read -r f; do cp "$f" build/update-reports/; done <<<"$new"
  echo "$new"
fi
exit $fail
