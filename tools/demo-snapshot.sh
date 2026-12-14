#!/usr/bin/env bash
# tools/demo-snapshot.sh — records Companion's demo into Nightdrive/Demo/companion-demo.json, which the app shows as
# its demo computer ("Try the demo", DemoProtocol, Nightdrive #4996). Runs on Linux, from Nightdrive's
# config/companion ($NIGHTDRIVE_COMPANION_WEB, by default ~/dotfiles/config/companion): its lib/demosnap.py runs the
# demo server in-process, with a throwaway home, so nothing of the user's goes in. Record it again when the page has
# changed enough to matter: the app's demo shows the page as it was then.
set -euo pipefail
cd "$(dirname "$0")/.."
WEB=${NIGHTDRIVE_COMPANION_WEB:-$HOME/dotfiles/config/companion}
[ -f "$WEB/lib/demosnap.py" ] || { echo "no demosnap.py in $WEB/lib (an older Nightdrive?)" >&2; exit 2; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
env -i HOME="$tmp" PATH=/usr/bin:/bin LANG=C.UTF-8 python3 -I "$WEB/lib/demosnap.py" Nightdrive/Demo/companion-demo.json
