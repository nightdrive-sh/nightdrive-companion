#!/usr/bin/env bash
# tools/start-sim.sh [DEVICE] — a cold start of the app in the simulator, timed and filmed (Nightdrive #4392), against
# Companion's demo on the Mac's 127.0.0.1 (as tools/web-sim.sh): the computer on, off (the demo stopped: refused at
# once) and out of reach (the demo frozen with SIGSTOP: its port takes the connection and never answers, as a computer
# gone from the tailnet does). Each start is launched cold with the probe (DebugStartProbe: ms from the process's start
# to the shell, the web view's load, the index answered and the home's first frame with tiles) while simctl records the
# screen; the film's frames at 0.2 s steps go into build/start-<case>.png, and a frame that is one flat colour (a
# black screen: no mark, no page) is counted. Runs on the Mac (from Linux: tools/mac.sh tools/start-sim.sh). DEVICE is
# a simulator's name, by default one of this script's own ("Nightdrive start", an iPhone 17 Pro), so its runs don't
# meet another script's. CONFIG=Release times a release build (optimised as TestFlight's, with the probe compiled
# in). Exit 1 when a check fails. START_UITEST=1 runs StartUITests too after each filmed start, the
# computer in the same state.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
export PATH="/opt/homebrew/bin:$PATH"     # ffmpeg, magick
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v python3)}
DEVICE=${1:-"Nightdrive start"}
BUNDLE=sh.nightdrive.app
PORT=18763          # not web-sim.sh's, so the two can run together
CONFIG=${CONFIG:-Debug}
# The home's frame within FRAME_MS of the process's start: 0.8–0.95 s in the simulator, debug or release, ~0.3 s of
# it WebKit launching the page's web content process; before #4392, 6.4 s with the computer out of reach
FRAME_MS=${FRAME_MS:-1000}
DATA=$(mktemp -d -t start-sim)
DEMO_PID=
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
# As in Nightdrive's tree, config/companion beside config/signals, whose bus paths its server imports (pushwatch.py)
SIGNALS=${NIGHTDRIVE_SIGNALS:-$(cd .. && pwd)/nightdrive-computer/config/signals}
mkdir -p "$DATA/config"
cp -R "$WEB_REPO" "$DATA/config/companion"
cp -R "$SIGNALS" "$DATA/config/signals"
URL="http://127.0.0.1:$PORT/"

demo_start() {
  (cd "$DATA/config/companion/lib" && exec "$PYTHON" -c "import server; server.serve($PORT, True)") >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$PORT" "${URL}api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
demo_stop() {
  if [ -n "$DEMO_PID" ]; then kill -CONT "$DEMO_PID" 2>/dev/null || true; kill "$DEMO_PID" 2>/dev/null || true
    wait "$DEMO_PID" 2>/dev/null || true; fi
  DEMO_PID=
}
cleanup() { demo_stop || true; xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true; rm -rf "$DATA"; }
trap cleanup EXIT
fail=0
uitest() {     # StartUITests against the computer as it is now
  local out
  out=$(TEST_RUNNER_START_COMPUTER=$URL xcodebuild test-without-building -configuration "$CONFIG" \
    -project Nightdrive.xcodeproj -scheme Nightdrive -destination "platform=iOS Simulator,name=$DEVICE" \
    -derivedDataPath build/start -only-testing:NightdriveUITests/StartUITests 2>&1 || true)
  echo "$out" | grep -E "start-ui:|error:" | grep -v "xcrun: error" | sed 's/^/      /' || true
  ok "$1: StartUITests" "$(echo "$out" | grep -q "Test Suite 'StartUITests' passed" && echo 1)"
}
ok() { if [ "$2" = 1 ]; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }

# A cold start of CASE, filmed: the probe's line in $probe, the frames in build/start-CASE.png
start() {
  local case=$1 since rec film="$DATA/$1.mp4"
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  sleep 1
  xcrun simctl io "$DEVICE" recordVideo --codec=h264 --force "$film" 2>"$DATA/rec.log" &
  rec=$!
  for _ in $(seq 50); do grep -q "Recording started" "$DATA/rec.log" && break; sleep 0.1; done
  sleep 0.3
  since=$(date '+%Y-%m-%d %H:%M:%S')
  local t0; t0=$(python3 -c 'import time; print(time.time())')
  xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "$URL" -startprobe YES >/dev/null
  sleep 8         # out of reach, the page waited for the computer's 6 s timeout before #4392
  kill -INT "$rec"; wait "$rec" 2>/dev/null || true
  probe=$(xcrun simctl spawn "$DEVICE" log show --start "$since" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe: start"' | grep -o 'probe: start .*' | tail -1 || true)
  echo "      ${probe:-(no probe line)}"
  # The film from the launch on (it began ~0.3 s before), at 0.2 s steps, 3 s of it
  rm -rf "$DATA/frames" && mkdir -p "$DATA/frames"
  ffmpeg -loglevel error -ss 0.3 -i "$film" -t 3 -vf "fps=5,scale=-2:480" "$DATA/frames/%02d.png"
  local flat=0 n=0 list=""
  for f in "$DATA"/frames/*.png; do
    n=$((n + 1))
    # one colour across the frame (its deviation next to nothing): nothing on screen but the background. The status
    # bar's clock and the home indicator are left out (the middle 84%), as they are there on a blank screen too
    sd=$(magick "$f" -gravity center -crop 100%x84%+0+0 +repage -colorspace gray -format '%[fx:standard_deviation]' info:)
    if python3 -c "import sys; sys.exit(0 if float('$sd') < 0.004 else 1)"; then flat=$((flat + 1)); list="$list $(( (n - 1) * 200 ))ms"; fi
  done
  echo "      frames: $n at 0.2 s, flat (black or white): $flat${list:+ at$list}"
  flats=$flat
  mkdir -p build
  # each frame labelled with its time from the launch
  local args=() i=0
  for f in "$DATA"/frames/*.png; do args+=(-label "$((i * 200)) ms" "$f"); i=$((i + 1)); done
  magick montage -font /System/Library/Fonts/Supplemental/Arial.ttf -pointsize 14 -fill white "${args[@]}" \
    -tile 15x -geometry +3+3 -background '#333' "build/start-$case.png"
  cp "$film" "build/start-$case.mp4"
}
field() { echo "$probe" | grep -o "\"$1\":[0-9a-z]*" | cut -d: -f2 || true; }

FLAGS=
[ "$CONFIG" = Debug ] || FLAGS="SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG"
echo "==> building for the simulator ($CONFIG)"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration "$CONFIG" $FLAGS \
  -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/start build-for-testing -quiet 2>/dev/null || {
  # this script's own simulator, made the first time
  xcrun simctl list devices | grep -q "$DEVICE (" || xcrun simctl create "$DEVICE" "iPhone 17 Pro" >/dev/null
  xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive -configuration "$CONFIG" $FLAGS \
    -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/start build-for-testing -quiet
}
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl uninstall "$DEVICE" "$BUNDLE" 2>/dev/null || true
xcrun simctl install "$DEVICE" build/start/Build/Products/$CONFIG-iphonesimulator/Nightdrive.app
xcrun simctl privacy "$DEVICE" grant microphone "$BUNDLE"
xcrun simctl privacy "$DEVICE" grant speech-recognition "$BUNDLE" 2>/dev/null || true
xcrun simctl ui "$DEVICE" appearance light      # iOS's light mode: the launch screen mustn't flash white either

echo "==> the first open: the app's copy and the page's kept state"
demo_start
xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "$URL" -startprobe YES >/dev/null
sleep 8

for case in on off frozen; do
  case $case in
    on) echo "==> a cold start, the computer on" ;;
    off) echo "==> a cold start, the computer off (refused)"; demo_stop ;;
    frozen) echo "==> a cold start, the computer out of reach (its port never answers)"; demo_start; kill -STOP "$DEMO_PID" ;;
  esac
  start "$case"
  frame=$(field frame)
  ok "$case: the home's frame drawn (${frame:-none} ms, within $FRAME_MS)" "$([ -n "$frame" ] && [ "$frame" -le "$FRAME_MS" ] && echo 1)"
  ok "$case: no black frame" "$([ "$flats" = 0 ] && echo 1)"
  if [ "${START_UITEST:-}" = 1 ]; then uitest "$case"; fi
done
demo_stop
xcrun simctl ui "$DEVICE" appearance dark
echo "==> frames: build/start-on.png build/start-off.png build/start-frozen.png (and .mp4)"
exit $fail
