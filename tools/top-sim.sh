#!/usr/bin/env bash
# tools/top-sim.sh [DEVICE_TYPE] — Nightdrive #5971's done-when: a tap on the status bar scrolls what is in view to its
# start. Companion's demo on the Mac's 127.0.0.1, the app on it in a simulator made for the run, and TopTapUITests, which
# taps the status bar over the home, a list, an open sheet and, on an iPad, a list and a page side by side
# (DebugTopProbe is its side in the page). Exits 1 when one isn't at its start, or something was pressed. Pictures:
# build/top-DEVICE_TYPE/. Runs on the Mac (from Linux: tools/mac.sh tools/top-sim.sh); the page is
# $NIGHTDRIVE_COMPANION_WEB's, as mac.sh copies it. DEVICE_TYPE is simctl's, by default an iPhone's.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
TYPE=${1:-"iPhone 17 Pro"}
PORT=${PORT:-18771}      # the demo lets in only its own Host, 127.0.0.1:PORT
DATA=$(mktemp -d -t top-sim)
SHOTS="$PWD/build/top-$TYPE"
SIM='' DEMO_PID='' SHOOTER_PID='' BOOT_PID=''
# shellcheck source=tools/uitest-lib.sh
. tools/uitest-lib.sh
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() {
  for p in $DEMO_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  drop_simulator
  rm -rf "$DATA"
}
trap cleanup EXIT

make_simulator top-sim "$TYPE"
# Companion in a Nightdrive tree's place, as tools/added-sim.sh has it
mkdir -p "$DATA/root/config" "$DATA/run"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"
ln -s "$COMPUTER/plugins" "$DATA/root/plugins"
ln -s "$COMPUTER/config/quickshell" "$DATA/root/config/quickshell"
ln -s "$COMPUTER/fonts" "$DATA/root/fonts"
(cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" -c \
  "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
DEMO_PID=$!
up=
for _ in $(seq 50); do
  curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && { up=1; break; }
  sleep 0.1
done
[ -n "$up" ] || { echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1; }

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

echo "==> the UI test on $TYPE"
build_uitests
wait "$BOOT_PID"
fail=0
TEST_RUNNER_TOP_COMPUTER="http://127.0.0.1:$PORT/" TEST_RUNNER_TOP_DIR="$SHOTS" run_uitests TopTapUITests || fail=1
exit $fail
