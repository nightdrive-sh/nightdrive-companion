#!/usr/bin/env bash
# tools/here-sim.sh [DEVICE TYPE] — the Maps view's location button in the app (Nightdrive #6022): HereUITests on a simulator
# made for the run, against Companion's demo on the Mac's 127.0.0.1 from a copy of Nightdrive ($NIGHTDRIVE_DOTFILES: its
# config, plugins and fonts, as awake-sim.sh). The map comes from the real map services. Pictures: build/here-shots.
# Runs on the Mac (from Linux: tools/mac.sh env NIGHTDRIVE_DOTFILES=DIR tools/here-sim.sh). Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
NIGHTDRIVE=${NIGHTDRIVE_DOTFILES:?a copy of the config, plugins and fonts of Nightdrive on the Mac}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
PORT=18775
SHOTS=$PWD/build/here-shots
DATA=$(mktemp -d -t here-sim)
SIM='' DEMO_PID='' SHOOTER_PID=''
. tools/uitest-lib.sh
cleanup() {
  for p in $DEMO_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  drop_simulator
  rm -rf "$DATA"
}
trap cleanup EXIT
make_simulator "Nightdrive here" "${1:-iPhone 17 Pro}"
build_uitests
wait "$BOOT_PID"
# The map's files are in the page's copy only with the Maps plugin on (config/companion/lib/mapsfiles.py)
mkdir -p "$DATA/home/.cache/nightdrive"
echo maps >"$DATA/home/.cache/nightdrive/plugins"
(cd "$NIGHTDRIVE/config/companion/lib" && HOME=$DATA/home exec "$PYTHON" -c "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
DEMO_PID=$!
up=
for _ in $(seq 50); do
  curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && { up=1; break; }
  sleep 0.1
done
[ -n "$up" ] || { echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1; }
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
# The UI test's pictures: it writes NAME.want and waits for NAME.png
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
export TEST_RUNNER_HERE_COMPUTER="http://127.0.0.1:$PORT/" TEST_RUNNER_PUSH_SHOTS="$SHOTS"
run_uitests HereUITests
