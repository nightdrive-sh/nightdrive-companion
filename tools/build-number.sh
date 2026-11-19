#!/usr/bin/env bash
# tools/build-number.sh — the build number of the commit checked out, for build.sh: a base plus the commit count.
# App Store Connect wants every upload's number above the last one's; the count only grows and names the tree a build
# came from (Ferry's tools/build-number.sh does the same).
set -euo pipefail
BASE=100
count=$(git -C "$(dirname "$0")" rev-list --count HEAD 2>/dev/null) || {
  echo "tools/build-number.sh: no commit yet: commit before a TestFlight build" >&2
  exit 1
}
echo $((BASE + count))
