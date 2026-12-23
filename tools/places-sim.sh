#!/usr/bin/env bash
# tools/places-sim.sh [DEVICE TYPE] — Nightdrive #5791's done-when: with the places' switch on, a simulated route home →
# away → home brings the reminder for arriving home, straight to the computer and through the Hub with the computer off,
# and a crossing with the app ended is told too (NightdriveUITests/PlacesUITests). Run it on Linux, as the reminder is
# the real one there: tools/places-computer.py runs Nightdrive's places, reminders and bus ($NIGHTDRIVE_DOTFILES, by
# default ~/dotfiles) in a throwaway home joined to a test Hub ($NIGHTDRIVE_HUB, by default ../nightdrive-hub), and the
# simulator on the Mac reaches both over ssh, on its own 127.0.0.1. The simulator is made for the run and deleted after
# it, so iOS asks for the location. Pictures: build/places/. Takes about 2 minutes. Exit 1 when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
TYPE=${1:-"iPhone 17 Pro"}
export NIGHTDRIVE_DOTFILES=${NIGHTDRIVE_DOTFILES:-$HOME/dotfiles}
export NIGHTDRIVE_HUB=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
export NIGHTDRIVE_COMPANION_WEB=${NIGHTDRIVE_COMPANION_WEB:-$NIGHTDRIVE_DOTFILES/config/companion}
export PLACES_AWAY=${PLACES_AWAY:-20}
MAC=${NIGHTDRIVE_MAC:-$(cat .mac 2>/dev/null || true)}
: "${MAC:?put the ssh address of the Mac (user@host) in .mac or NIGHTDRIVE_MAC}"
case $MAC in -*) echo "not an ssh address: $MAC" >&2; exit 2 ;; esac
PORT=18771 HUB_PORT=18772
# Not simctl's own newest: the iOS 27.0 simulator watches no regions (isMonitoringAvailable is false there; a phone does)
RUNTIME=${RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-26-5}
DATA=$(mktemp -d -t places-sim.XXXXXX)
HUB_PID='' COMPUTER_PID='' TUNNEL_PID=''
# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() {
  for p in $TUNNEL_PID $COMPUTER_PID $HUB_PID; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true      # the computer takes its throwaway home away as it ends
  rm -rf "$DATA"
}
trap cleanup EXIT

echo "==> a test Hub, the test computer and the way to them from the Mac"
(cd "$NIGHTDRIVE_HUB" && exec python3 -m hub serve --data "$DATA/hub" --port "$HUB_PORT") >"$DATA/hub.log" 2>&1 &
HUB_PID=$!
for _ in $(seq 50); do curl -sf "http://127.0.0.1:$HUB_PORT/v1/info" >/dev/null && break; sleep 0.1; done
python3 tools/places-computer.py "$PORT" "http://127.0.0.1:$HUB_PORT" >"$DATA/computer.log" 2>&1 &
COMPUTER_PID=$!
up=
for _ in $(seq 100); do curl -sf "http://127.0.0.1:$PORT/mock/state" >/dev/null && { up=1; break; }; sleep 0.2; done
[ -n "$up" ] || { echo "the test computer didn't start:"; cat "$DATA/hub.log" "$DATA/computer.log"; exit 1; }
ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes -R "127.0.0.1:$PORT:127.0.0.1:$PORT" \
  -R "127.0.0.1:$HUB_PORT:127.0.0.1:$HUB_PORT" "$MAC" &
TUNNEL_PID=$!

echo "==> the UI test"
fail=0
tools/mac.sh env PLACES_TYPE="$TYPE" PLACES_AWAY="$PLACES_AWAY" PLACES_PORT="$PORT" PLACES_HUB_PORT="$HUB_PORT" RUNTIME="$RUNTIME" \
  tools/places-uitest.sh || fail=1
echo "==> the computer heard:"
grep 'places-computer: ' "$DATA/computer.log" | sed 's/^/      /' || true
rm -rf build/places
mkdir -p build/places
scp -q -o BatchMode=yes "$MAC:${NIGHTDRIVE_MAC_DIR:-Projects/nightdrive-companion}/build/places-shots/*.png" build/places/ || true
exit $fail
