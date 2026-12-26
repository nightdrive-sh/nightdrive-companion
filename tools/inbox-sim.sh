#!/usr/bin/env bash
# tools/inbox-sim.sh [DEVICE] — Inbox in the app through the Hub (Nightdrive #4246, #4262), tried with the page in the
# simulator (Nightdrive #4234): a test Hub on the Mac (nightdrive-hub), a "computer" syncing its inbox with it
# (Nightdrive's config/hub and config/inbox, which tools/mac.sh copies beside this tree as ../nightdrive-computer) and
# Companion's demo for the page's copy. The Hub's messages show in the page's Inbox view; with the computer's Companion
# off and the Hub out of reach a message opens with its text (read), is archived, and the archive and the search answer
# from the copy; with the Hub back the computer has the message read and archived. Prints each check and saves
# build/inbox-*.png. Runs on the Mac (from Linux: tools/mac.sh tools/inbox-sim.sh). DEVICE is a simulator's name, by
# default an iPhone. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
DEMO_PORT=18764
DATA=$(mktemp -d -t inbox-sim)
INBOX=$DATA/computer/data/nightdrive/inbox      # config/inbox/store.py's root under the computer's XDG_DATA_HOME
HUB_PID='' DEMO_PID='' PORT=0
for d in "$HUB_REPO/hub" "$WEB_REPO/lib" "$COMPUTER/config/hub/lib" "$COMPUTER/config/signals" "$COMPUTER/config/inbox"; do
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

# The computer: its inbox and the Hub's state in a home of its own (an inbox folder: it syncs Inbox)
computer() {
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" XDG_CACHE_HOME="$DATA/computer/cache" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" \
  NIGHTDRIVE_HUB_NO_TIMER=1 "$PYTHON" "$COMPUTER/config/hub/lib/cli.py" "$@"
}
post() {   # ID TITLE AT BODY [ARCHIVED_AT]: a message as config/inbox/store.py writes it (inbox_sync_test.py's Inbox.post)
  mkdir -p "$INBOX/$1"
  "$PYTHON" - "$INBOX/$1/message.json" "$@" <<'EOF'
import json, sys
path, mid, title, at, body = sys.argv[1:6]
archived = sys.argv[6] if len(sys.argv) > 6 else None
with open(path, "w") as f:
    json.dump({"v": 1, "id": mid, "title": title, "body": body, "at": at, "updated": at, "read": archived,
               "archived_at": archived, "host": "laptop", "from": {"kind": "app", "app": "Mail"}, "task": None,
               "attachments": [], "actions": []}, f, indent=1)
EOF
}
field() { "$PYTHON" -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; sys.exit(0 if v else 1)' "$INBOX/$1/message.json" "$2"; }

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
    -hubprobe YES -inboxprobe YES -inbox.do "${1:-}" >/dev/null
}
steps_done() { probe_says "\"step\":\"$1"; }
shot() { xcrun simctl io "$DEVICE" screenshot "build/inbox-$1.png" >/dev/null 2>&1; }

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

echo "==> a computer with its inbox on a test Hub"
hub_start 0
post 20261203-090000-aaaa "Trip to Lapland" 2026-12-03T09:00:00+02:00 "Pack wool socks and the thermos."
post 20261203-080000-bbbb "Electricity invoice" 2026-12-03T08:00:00+02:00 "Due on the 15th."
post 20261201-070000-cccc "Old receipt" 2026-12-01T07:00:00+02:00 "Kept for the books." 2026-12-01T08:00:00+02:00
computer join "http://127.0.0.1:$PORT" --no-timer >/dev/null
check "the computer's messages are on the Hub" curl -sf "http://127.0.0.1:$PORT/v1/c/inbox/files/20261203-090000-aaaa/message.json"

echo "==> the app, the computer's Companion on: the Hub's messages"
demo_start
launch
check "the Inbox view shows the Hub's messages, unread, the archived one not" \
  look_says '"rows":\[\{"t":"Trip to Lapland","u":true\},\{"t":"Electricity invoice","u":true\}\]'
sleep 2
shot online

echo "==> the computer's Companion off and no Hub: a message read and archived, the archive, the search"
demo_stop
hub_stop
launch "open:Trip to Lapland|do:archive|scope:archive"
check "the steps are done" steps_done "scope:"
check "the message opened with its text" probe_says '"msg":"Trip to Lapland","text":"[^"]*Pack wool socks'
check "the archive has it and the older one" look_says '"rows":\[\{"t":"Trip to Lapland","u":false\},\{"t":"Old receipt","u":false\}\]'
check "the change waits in the app (unreachable, 1 pending)" probe_says 'reach=unreachable pending=1'
sleep 2
shot archive-offline
launch "search:invoice"
check "the search finds the invoice alone" look_says '"rows":\[\{"t":"Electricity invoice","u":true\}\]'
sleep 2
shot search-offline

echo "==> the Hub back: the computer has the message read and archived"
hub_start "$PORT"
check "nothing waits in the app" probe_says 'reach=reachable pending=0'
computer sync --quiet || true
check "the computer has it read" field 20261203-090000-aaaa read
check "the computer has it archived" field 20261203-090000-aaaa archived_at
check "the invoice stays unread there" sh -c "! '$PYTHON' -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))[\"read\"] else 1)' '$INBOX/20261203-080000-bbbb/message.json'"

echo "      $(last_look)"
echo "==> screenshots: build/inbox-online.png build/inbox-archive-offline.png build/inbox-search-offline.png"
exit $fail
