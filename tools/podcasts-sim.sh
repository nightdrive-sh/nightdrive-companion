#!/usr/bin/env bash
# tools/podcasts-sim.sh [DEVICE TYPE] — #5741's done-when in the simulator: an episode plays on the phone with the app
# in the background and the computer off, and the computer goes on from the same place; one started on the computer
# meanwhile stops the phone's; Up Next's episodes come by themselves and play with their server gone, one after another.
# A test Hub on the Mac (nightdrive-hub), a "computer" with Nightdrive's Podcasts syncing with it (../nightdrive-computer,
# which tools/mac.sh copies, or $NIGHTDRIVE_COMPUTER) and made-up podcasts (tools/podcasts-feeds.py), the player driven
# by DebugPodcastsProbe. Runs on the Mac (from Linux: tools/mac.sh tools/podcasts-sim.sh), on a simulator made for the
# run; about a minute after the build. With PODCASTS_UI=1 the second part instead (PodcastsUITests): the page's Podcasts
# view as a person uses it (Companion's demo from $NIGHTDRIVE_COMPANION_WEB's copy, but the app's own library), and the
# screen locked for 10 s with the lock screen's buttons pressed; pictures in build/podcasts-*.png. The sound comes out
# of the Mac: silence, but a real sound file.
# Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
HUB_REPO=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
BUNDLE=sh.nightdrive.app
for d in "$HUB_REPO/hub" "$COMPUTER/config/hub/lib" "$COMPUTER/plugins/podcasts/lib"; do
  [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }
done
DATA=$(mktemp -d -t podcasts-sim)
HUB_PID='' FEEDS_PID='' DEMO_PID=''
# shellcheck source=tools/uitest-lib.sh
. tools/uitest-lib.sh
cleanup() {
  local pid
  for pid in $HUB_PID $FEEDS_PID $DEMO_PID; do kill "$pid" 2>/dev/null || true; done
  drop_simulator
  rm -rf "$DATA"
}
trap cleanup EXIT
make_simulator "Nightdrive podcasts" "${1:-iPhone 18 Pro}"

# line FILE PATTERN — the first match in FILE, once it is there
line() {
  for _ in $(seq 100); do
    grep -o "$2" "$1" 2>/dev/null | head -1 | grep . && return 0
    sleep 0.1
  done
  echo "nothing in $1:" >&2; cat "$1" >&2; return 1
}
computer() {      # CLI ARGS... in a home of its own
  local cli=$1; shift
  HOME="$DATA/computer" XDG_CONFIG_HOME="$DATA/computer/config" XDG_STATE_HOME="$DATA/computer/state" \
  XDG_DATA_HOME="$DATA/computer/data" XDG_CACHE_HOME="$DATA/computer/.cache" NIGHTDRIVE_TASKS_DIR="$DATA/computer/tasks" \
  NIGHTDRIVE_HUB_NO_TIMER=1 NIGHTDRIVE_HOST=desk "$PYTHON" "$COMPUTER/$cli" "$@"
}
podcasts() { computer plugins/podcasts/lib/cli.py "$@"; }
hub() { computer config/hub/lib/cli.py "$@"; }

fail=0
check() {   # NAME COMMAND...: waits up to 20 s for COMMAND to succeed; says how long it took
  local name=$1 start=$SECONDS; shift
  for _ in $(seq 40); do
    if "$@" >/dev/null 2>&1; then echo "ok    $name ($((SECONDS - start)) s)"; return 0; fi
    sleep 0.5
  done
  echo "FAIL  $name"; fail=1
  tail -4 "$LOG" | sed 's/^/        /'
}
launch() {        # STEPS
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -f "$LOG"
  # The computer off: nothing answers at its address
  xcrun simctl launch "$SIM" "$BUNDLE" -machine.url "http://127.0.0.1:9/" -hub.url "http://127.0.0.1:$PORT" \
    -podcasts.saveEvery 3 -podprobe "$1" >/dev/null
}
says() { grep -Eq "$1" "$LOG"; }
last() { grep '^state' "$LOG" | tail -1; }
now_says() { last | grep -Eq "$1"; }
at() { last | grep -o ' at=[0-9]*' | cut -d= -f2; }
# past SECONDS — the sound is further than that, in the background
past() { now_says '^state back playing' && [ "$(at)" -gt "$1" ]; }
# the computer has a place for the episode that is within 8 s of where the phone is
computer_has_place() {
  hub sync --quiet || return 1
  local there; there=$(podcasts now --json | "$PYTHON" -c 'import json,sys; e=json.load(sys.stdin); print(int(e["place"]) if e["title"]==sys.argv[1] else -99)' "$1")
  echo "      the computer: $there s, the phone: $(at) s" >&3
  [ "$there" -gt 0 ] && [ $(($(at) - there)) -le 8 ] && [ $((there - $(at))) -le 8 ]
}
exec 3>&1

echo "==> building for the simulator"
if [ -n "${PODCASTS_UI:-}" ]; then
  build_uitests
else
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath build/sim build -quiet || { echo "the build failed" >&2; exit 1; }
fi

echo "==> a computer with a podcast on a test Hub"
"$PYTHON" - "$DATA" <<'PY'
import sys, wave
for name, secs in (("long", 600), ("short", 12), ("other", 600)):
    with wave.open("%s/%s.wav" % (sys.argv[1], name), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(22050)
        w.writeframes(bytes(2 * 22050 * secs))
PY
for n in long short other; do afconvert "$DATA/$n.wav" -f m4af -d aac "$DATA/$n.m4a"; done
"$PYTHON" tools/podcasts-feeds.py "$DATA" >"$DATA/feeds.log" 2>&1 &
FEEDS_PID=$!
(cd "$HUB_REPO" && exec python3 -m hub serve --data "$DATA/hub" --port 0) >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
PORT=$(line "$DATA/hub.log" '127\.0\.0\.1:[0-9]*' | cut -d: -f2)
FEEDS=$(line "$DATA/feeds.log" 'http://127\.0\.0\.1:[0-9]*')
mkdir -p "$DATA/computer/.cache/nightdrive" "$DATA/computer/tasks"
echo podcasts >"$DATA/computer/.cache/nightdrive/plugins"
podcasts subscribe "$FEEDS/mill.xml" >/dev/null
hub join "http://127.0.0.1:$PORT" --no-timer >/dev/null
hub sync --quiet

wait "$BOOT_PID" || true
if [ -n "${PODCASTS_UI:-}" ]; then
  echo "==> the page and the lock screen"
  WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
  WEB_PORT=18769      # the demo lets in only its own Host, 127.0.0.1:PORT
  mkdir -p "$DATA/root/config" "$DATA/run"
  cp -R "$WEB_REPO" "$DATA/root/config/companion"
  for d in config/signals config/quickshell plugins fonts; do ln -s "$COMPUTER/$d" "$DATA/root/$d"; done
  (cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c \
    "import server; server.serve($WEB_PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  line "$DATA/demo.log" '.*' >/dev/null || true
  export TEST_RUNNER_PODCASTS_COMPUTER="http://127.0.0.1:$WEB_PORT/" TEST_RUNNER_PODCASTS_HUB="http://127.0.0.1:$PORT" \
    TEST_RUNNER_PODCASTS_DIR="$PWD/build"
  run_uitests PodcastsUITests || fail=1
  LOG="$(xcrun simctl get_app_container "$SIM" "$BUNDLE" data)/Library/Caches/podprobe.log"
  grep -E '^state back' "$LOG" | sed -n '1p;$p' | sed 's/^/      /' || true
  locked=$(grep -c '^state back playing' "$LOG" || true)
  if [ "$locked" -ge 9 ]; then echo "ok    it went on with the screen locked ($locked s)"; else echo "FAIL  it stopped with the screen locked"; fail=1; fi
  [ $fail = 0 ] || { echo "      the app's lines:"; grep -v '^state' "$LOG" | tail -8; tail -4 "$LOG"; tail -4 "$DATA/feeds.log"; }
  # Its buttons there: paused, 30 s on, played again
  if grep -q '^state back paused' "$LOG" && [ "$(at)" -ge 45 ]; then echo "ok    the lock screen's buttons ($(at) s)"; else echo "FAIL  the lock screen's buttons"; fail=1; fi
  echo "==> screenshots: build/podcasts-list.png build/podcasts-playing.png build/podcasts-now.png build/podcasts-locked.png"
  exit $fail
fi
xcrun simctl install "$SIM" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
LOG="$(xcrun simctl get_app_container "$SIM" "$BUNDLE" data)/Library/Caches/podprobe.log"

echo "==> it plays on the phone, the app in the background, the computer off"
launch 'known:The long one|play:The long one|wait:3|seek:200|act:{"do":"queue","episode":"{The short one}"}|act:{"do":"queue","episode":"{The other one}"}'
check "the subscription came through the Hub, its episode plays from where it was put" now_says '^state front playing "The long one" at=20[0-9] '
xcrun simctl launch "$SIM" com.apple.Preferences >/dev/null
check "it goes on in the background" past 206
check "Up Next's two came by themselves" now_says 'have=2 coming=0'
check "the computer goes on from the same place" computer_has_place "The long one"

echo "==> the computer starts another: the phone's stops"
podcasts now "$(podcasts new --json | "$PYTHON" -c 'import json,sys; print(next(e["id"] for e in json.load(sys.stdin) if e["title"]=="The other one"))')" >/dev/null
hub sync --quiet
check "the phone stopped, and says where it plays" says 'trouble It plays on desk'
podcasts queue --json >"$DATA/queue.json"

echo "==> the computer plays further with the app closed: the phone goes on from there, not from its own old place"
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
other=$(podcasts now --json | grep -o '"id": *"[0-9a-f]*/[0-9a-f]*"' | head -1 | cut -d'"' -f4)
podcasts place "$other" 6:40 >/dev/null
hub sync --quiet
launch 'resume'
check "it goes on from the computer's place" now_says '^state front playing "The other one" at=4[0-9][0-9] '
stands() {
  hub sync --quiet && "$PYTHON" -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["place"] < 400)' \
    "$DATA/computer/data/nightdrive/podcasts/places/$other.json"
}
check "the computer's place stands" stands

echo "==> no server: Up Next plays from the phone's own files, one after another"
kill "$FEEDS_PID"; wait "$FEEDS_PID" 2>/dev/null || true; FEEDS_PID=''
launch 'known:The short one|play:The short one'
check "a downloaded one plays" now_says '^state front playing "The short one"'
xcrun simctl launch "$SIM" com.apple.Preferences >/dev/null
check "the next one plays by itself, in the background" now_says '^state back playing "The [a-z]* one" at=[0-9]* length=600 '
check "what was heard has gone from the phone" now_says 'queue=\["The long one"\] have=2 '
# The computer's own files say that episode is heard, whichever others are
heard() {
  hub sync --quiet || return 1
  "$PYTHON" - "$DATA/computer/data/nightdrive/podcasts" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
ids = [f.stem + "/" + e["id"] for f in root.glob("feeds/*.json") for e in json.loads(f.read_text())["episodes"] if e["title"] == "The short one"]
places = [json.loads(p.read_text()) for p in root.glob("places/*/*.json")]
sys.exit(not any(p["played"] and p["id"] == i for p in places for i in ids))
PY
}
check "it is heard on the computer too" heard

echo "==> the last lines:"; tail -3 "$LOG" | sed 's/^/      /'
[ $fail = 0 ] && echo "==> all as it should be"
exit $fail
