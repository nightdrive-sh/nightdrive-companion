#!/usr/bin/env bash
# tools/reload-sim.sh [DEVICE] — the page's own Reload brings the computer's new files (Nightdrive #4214). With the app
# open in front, a file of Companion's page changes on the computer: the page offers "New version available", and its
# Reload must open the new files, the offer gone, without the app going to the background (which looks at the computer
# anyway). The page is the copy's (nightdrive://) and the demo serves the desktop's shared files (shared/, the lucide
# font) from ../nightdrive-computer, as Nightdrive's #4198 added them. The demo's copy of the page gets a test line that
# taps the offer once. Prints the probe lines and saves build/reload-before.png and build/reload-after.png. Runs on the
# Mac (from Linux: tools/mac.sh tools/reload-sim.sh). Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-$(cd .. && pwd)/nightdrive-companion-web}
SHARED_FROM=${COMPANION_SHARED_FROM:-$(cd .. && pwd)/nightdrive-computer}
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3.12 || command -v python3)}
DEVICE=${1:-"iPhone 18 Pro"}
BUNDLE=sh.nightdrive.app
PORT=18763
DATA=$(mktemp -d -t reload-sim)
DEMO_PID=
[ -f "$WEB_REPO/lib/server.py" ] || { echo "no Companion at $WEB_REPO" >&2; exit 2; }
[ -d "$SHARED_FROM/config/signals" ] || { echo "missing $SHARED_FROM/config/signals" >&2; exit 2; }
# Companion in a Nightdrive tree's place: its lib finds config/signals (calendarview's wire) three folders up
mkdir -p "$DATA/root/config" "$DATA/run"
cp -R "$WEB_REPO" "$DATA/root/config/companion"
ln -s "$SHARED_FROM/config/signals" "$DATA/root/config/signals"
# The test's tap: the first "New version available" this page shows is tapped once, as a person would
cat >>"$DATA/root/config/companion/web/app.js" <<'EOF'

let seen = 0;        // shown for 5 s first, for the test's picture of it
setInterval(() => {
  const b = document.querySelector(".update:not([hidden])");
  if (!b || sessionStorage.getItem("tapped")) return;
  seen ||= Date.now();
  if (Date.now() - seen > 5000) { sessionStorage.setItem("tapped", "1"); b.click(); }
}, 250);
EOF

demo_start() {
  (cd "$DATA/root/config/companion/lib" && XDG_RUNTIME_DIR="$DATA/run" COMPANION_SHARED_FROM="$SHARED_FROM" exec "$PYTHON" -c "import server; server.serve($PORT, True)") \
    >"$DATA/demo.log" 2>&1 &
  DEMO_PID=$!
  for _ in $(seq 50); do
    curl -sf -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" >/dev/null && return 0
    sleep 0.1
  done
  echo "the demo didn't start:"; cat "$DATA/demo.log"; exit 1
}
cleanup() {
  [ -n "$DEMO_PID" ] && kill "$DEMO_PID" 2>/dev/null || true
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  rm -rf "$DATA"
}
trap cleanup EXIT
fail=0
probes() { xcrun simctl spawn "$DEVICE" log show --start "$1" --style compact \
    --predicate 'process == "Nightdrive" AND eventMessage CONTAINS "probe:"' | grep -o 'probe: {"what":"web".*' || true; }
check() { if echo "$2" | grep -Eq "$3"; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }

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

demo_start
echo "    manifest: $(curl -s -H "Host: 127.0.0.1:$PORT" "http://127.0.0.1:$PORT/api/app/manifest" | grep -o '"shared/[^"]*"' | tr '\n' ' ')"
since=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch "$DEVICE" "$BUNDLE" -machine.url "http://127.0.0.1:$PORT/" -webprobe YES >/dev/null
sleep 11
first=$(probes "$since" | tail -1)
echo "      $first"
check "the page is the copy's, with no offer yet" "$first" '"url":"nightdrive://.*"reload":false'

echo "==> a file changes on the computer while the app is in front"
printf '\n:root { --probe: "v2"; }\n' >>"$DATA/root/config/companion/web/app.css"
since=$(date '+%Y-%m-%d %H:%M:%S')
sleep 4
xcrun simctl io "$DEVICE" screenshot build/reload-before.png >/dev/null 2>&1 || true
sleep 22          # the state's next look (1.5 s) brings the offer, the tap reloads, the new page's probe after 9 s
after=$(probes "$since" | tail -1)
echo "      $after"
xcrun simctl io "$DEVICE" screenshot build/reload-after.png >/dev/null 2>&1 || true
check "after Reload the page has the new app.css" "$after" '"probe":"[^}]*v2'
check "from the app's copy, caught up (bridge 4)" "$after" '"url":"nightdrive://'
check "and no offer to reload again" "$after" '"reload":false'
echo "==> screenshots: build/reload-before.png build/reload-after.png"
exit $fail
