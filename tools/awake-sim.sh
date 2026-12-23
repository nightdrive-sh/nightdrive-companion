#!/usr/bin/env bash
# tools/awake-sim.sh [DEVICE] — what keeps the screen on in the app's page (Nightdrive #5731), in the simulator, against
# Companion's demo on the Mac's 127.0.0.1 from a copy of Nightdrive ($NIGHTDRIVE_DOTFILES: its config, plugins and fonts, as
# Control reads Studio's own code: git archive dev config plugins fonts | ssh MAC tar x -C DIR). Prints
# DebugAwakeProbe's lines (the browser's Wake Lock, the bridge's awake, Studio's Control, each with the app's idle
# timer) and exits 1 unless the bridge and Control hold it and let go, and a reload lets go. The Wake Lock's lines are
# only told. Runs on the Mac (from Linux: tools/mac.sh tools/awake-sim.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
DEVICE=${1:-"iPad Pro 13-inch (M5)"}
BUNDLE=sh.nightdrive.app
NIGHTDRIVE=${NIGHTDRIVE_DOTFILES:?a copy of the config, plugins and fonts of Nightdrive on the Mac}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
PORT=18764          # not web-sim.sh's, so both can run
DATA=$(mktemp -d -t awake-sim)
DEMO_PID=
cleanup() { [ -z "$DEMO_PID" ] || kill "$DEMO_PID" 2>/dev/null || true; rm -rf "$DATA"; }
trap cleanup EXIT
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration Debug \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/sim build -quiet
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
(cd "$NIGHTDRIVE/config/companion/lib" && exec "$PYTHON" -c "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
DEMO_PID=$!
up=
for _ in $(seq 50); do
  curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && { up=1; break; }
  sleep 0.1
done
[ -n "$up" ] || { echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1; }
since=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$PORT" -awakeprobe YES >/dev/null
lines=
for _ in $(seq 15); do     # the steps take about 20 s
  sleep 3
  lines=$(xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "awake: "' | grep -o 'awake: .*' || true)
  case $lines in *step=reloaded*) break ;; esac
done
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
echo "${lines:-(no awake lines)}"
fail=0
check() {   # NAME PATTERN
  if echo "$lines" | grep -Eq "$2"; then echo "ok: $1"; else echo "FAILED: $1"; fail=1; fi
}
check "the bridge keeps it on" 'step=bridge idleTimerDisabled=yes'
check "the bridge lets go" 'step=bridge-off idleTimerDisabled=no'
check "Control keeps it on" 'song=.* step=control idleTimerDisabled=yes'
check "leaving Control lets go" 'step=control-left idleTimerDisabled=no'
check "a reload lets go" 'step=reloaded idleTimerDisabled=no'
exit $fail
