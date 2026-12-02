#!/usr/bin/env bash
# tools/test.sh [swift test ARGS] — the Hub sync's tests (Package.swift, Tests/HubSyncTests): the Hub's shared cases
# and the sync against a real Hub, the nightdrive-hub repo's Python server on 127.0.0.1. Runs on the Mac (from Linux:
# tools/mac.sh tools/test.sh, which copies ../nightdrive-hub there too); the Hub's repo is $NIGHTDRIVE_HUB or
# ../nightdrive-hub.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
export NIGHTDRIVE_HUB=${NIGHTDRIVE_HUB:-$(cd .. && pwd)/nightdrive-hub}
[ -d "$NIGHTDRIVE_HUB/hub" ] || { echo "no Hub repo at $NIGHTDRIVE_HUB" >&2; exit 2; }
swift test --scratch-path build/spm "$@"
