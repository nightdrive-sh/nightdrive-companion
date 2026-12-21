#!/usr/bin/env bash
# tools/desktop-sim.sh [VNC_HOST VNC_PORT VNC_USER VNC_PASSWORD [DEVICE]] — #4363's done-when in the simulator: the
# page's Desktop card opens the app's view of a test wayvnc's screen, a tap clicks and the keyboard types; and #4396's:
# Extend asks for a screen of the view's size, the pick is kept, an old Nightdrive gets "Update Nightdrive".
# Without a wayvnc (no arguments) only #4396's test runs, its screens not connecting; DEVICE alone: `- DEVICE`.
# A test computer (tools/desktop-computer.py: Companion's demo with /api/vnc/start and /stop) hands out the wayvnc at
# VNC_HOST:VNC_PORT, e.g. a Nightdrive sandbox's on the tailnet (`nightdrive sandbox vnc`, with relax_encryption so it
# offers Apple Diffie-Hellman, which RoyalVNCKit speaks). The UI test (NightdriveUITests/DesktopUITests) taps the
# card, waits for the screen, taps its right half and types a line there; this script then checks the app stopped the
# share when it closed. What the click and the keys did is for the sandbox's side to check (its /tmp/typed.txt).
# Saves build/desktop-{home,screen,typed}.png. Runs on the Mac (from Linux: tools/mac.sh tools/desktop-sim.sh …).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
export PATH="/opt/homebrew/bin:$PATH"
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
COMPUTER=${NIGHTDRIVE_COMPUTER:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v python3)}
REAL=''
if [ $# -ge 4 ]; then
  export DESKTOP_VNC_HOST=$1 DESKTOP_VNC_PORT=$2 DESKTOP_VNC_USER=$3 DESKTOP_VNC_PASSWORD=$4
  REAL=1
  DEVICE=${5:-"iPad Pro 13-inch (M5)"}
elif [ $# -le 2 ]; then
  # Nothing listens there: the screens fail to connect, after the starts this test is about
  export DESKTOP_VNC_HOST=127.0.0.1 DESKTOP_VNC_PORT=9 DESKTOP_VNC_USER=test DESKTOP_VNC_PASSWORD=test
  DEVICE=${2:-"iPad Pro 13-inch (M5)"}
else
  echo "usage: tools/desktop-sim.sh [VNC_HOST VNC_PORT VNC_USER VNC_PASSWORD [DEVICE]] | - DEVICE" >&2; exit 2
fi
BUNDLE=sh.nightdrive.app
DEMO_PORT=18766
DATA=$(mktemp -d -t desktop-sim)
SHOTS=$PWD/build/desktop-shots
DEMO_PID='' SHOOTER_PID=''
for d in "$WEB_REPO/lib" "$COMPUTER/config/signals"; do [ -d "$d" ] || { echo "missing $d" >&2; exit 2; }; done
SIM=$(xcrun simctl list devices available | sed -n "s/^ *$DEVICE (\([0-9A-F-]*\)).*/\1/p" | head -1)
[ -n "$SIM" ] || { echo "no simulator named $DEVICE" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$COMPUTER/config/signals" "$DATA/root/config/signals"

cleanup() {
  for p in $DEMO_PID $SHOOTER_PID; do kill "$p" 2>/dev/null || true; done
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> the test computer (demo + vnc), its screen at $DESKTOP_VNC_HOST:$DESKTOP_VNC_PORT"
if [ -n "$REAL" ]; then
  nc -z -w 3 "$DESKTOP_VNC_HOST" "$DESKTOP_VNC_PORT" || { echo "nothing listens at $DESKTOP_VNC_HOST:$DESKTOP_VNC_PORT" >&2; exit 2; }
fi
(cd "$DATA/root/config/companion/lib" && COMPANION_SHARED_FROM="$COMPUTER" exec "$PYTHON" "$OLDPWD/tools/desktop-computer.py" "$DEMO_PORT") \
  >"$DATA/computer.log" 2>&1 &
DEMO_PID=$!
for _ in $(seq 100); do
  curl -sf "http://127.0.0.1:$DEMO_PORT/mock/calls" >/dev/null && break
  sleep 0.2
done
curl -sf "http://127.0.0.1:$DEMO_PORT/mock/calls" >/dev/null || { echo "the computer didn't start:"; cat "$DATA/computer.log"; exit 1; }

# The UI test's pictures: it writes NAME.want and waits for NAME.png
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

echo "==> the UI test"
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
fail=0
ONLY=NightdriveUITests/DesktopUITests
[ -n "$REAL" ] || ONLY=$ONLY/testExtendAsksForThisScreenAndIsKept
TEST_RUNNER_DESKTOP_COMPUTER="http://127.0.0.1:$DEMO_PORT/" TEST_RUNNER_DESKTOP_SHOTS="$SHOTS" \
TEST_RUNNER_DESKTOP_VNC_REAL=$REAL \
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build/uitest -only-testing:"$ONLY" test 2>&1 \
  | grep -E "error:|XCTAssert|failed|Test Case .*(passed|failed)|\*\* TEST" || fail=1

echo "==> the keys the app got:"
xcrun simctl spawn "$SIM" log show --last 3m --style compact \
  --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "desktopprobe:"' | grep -o 'desktopprobe: .*' | tr '\n' ' ' || true
echo
calls=$(curl -sf "http://127.0.0.1:$DEMO_PORT/mock/calls")
echo "==> the app asked the computer: $calls"
if [ -n "$REAL" ]; then
  if [[ $calls == *'/api/vnc/start'* && $calls == *'/api/vnc/stop'* ]]; then
    echo "ok    started the share, and stopped it when it closed"
  else
    echo "FAIL  no start, or no stop when it closed"; fail=1
  fi
fi
for n in home screen typed extend old; do [ -f "$SHOTS/$n.png" ] && cp "$SHOTS/$n.png" "build/desktop-$n.png"; done
shots=(build/desktop-*.png)
[ -e "${shots[0]}" ] || shots=()
echo "==> screenshots: ${shots[*]}"
exit $fail
