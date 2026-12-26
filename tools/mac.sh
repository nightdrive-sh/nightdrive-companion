#!/usr/bin/env bash
# tools/mac.sh COMMAND [ARG...] — copies this tree to the Mac that builds it and runs COMMAND there, in its copy.
# The code is written on Linux and Xcode is only on the Mac. Its ssh address (user@host) is $NIGHTDRIVE_MAC or the
# git-ignored .mac file, so no machine of ours is named in the repo.
#   tools/mac.sh ./build.sh                # TestFlight
#   tools/mac.sh tools/sim.sh URL          # the simulator, with Companion's page at URL
set -euo pipefail
cd "$(dirname "$0")/.."
HOST=${NIGHTDRIVE_MAC:-$(cat .mac 2>/dev/null || true)}
: "${HOST:?put the ssh address of the Mac (user@host) in .mac or NIGHTDRIVE_MAC}"
# An address starting with "-" would be an option to ssh and rsync (-oProxyCommand=…), not a host
case $HOST in -*) echo "tools/mac.sh: not an ssh address: $HOST" >&2; exit 2 ;; esac
# NIGHTDRIVE_MAC_DIR: a copy of its own on the Mac, for a worktree whose runs mustn't meet another's there
REMOTE_DIR=${NIGHTDRIVE_MAC_DIR:-Projects/nightdrive-companion}
[ $# -gt 0 ] || { echo "usage: tools/mac.sh COMMAND [ARG...]" >&2; exit 2; }

# .git goes too: the build number is the commit count. The Mac's build/ and .env stay (excluded, so --delete leaves them).
# shellcheck disable=SC2029  # REMOTE_DIR is meant to expand here: a path under the Mac's home
ssh "$HOST" "mkdir -p $REMOTE_DIR"
rsync -a --delete --exclude build/ --exclude .env --exclude .mac ./ "$HOST:$REMOTE_DIR/"
# The Hub's repo beside it, for the sync's tests and the simulator's test Hub (tools/test.sh, tools/hub-sim.sh)
HUB_REPO=${NIGHTDRIVE_HUB:-../nightdrive-hub}
if [ -d "$HUB_REPO/hub" ]; then
  rsync -a --delete --exclude .git/ --exclude __pycache__/ "$HUB_REPO/" "$HOST:Projects/nightdrive-hub/"
fi
# Companion's page beside it, for the app's copy in the simulator (tools/web-sim.sh): Nightdrive's config/companion
WEB_REPO=${NIGHTDRIVE_COMPANION_WEB:-../../dotfiles/config/companion}
if [ -f "$WEB_REPO/lib/server.py" ]; then
  rsync -a --delete --exclude __pycache__/ "$WEB_REPO/" "$HOST:Projects/nightdrive-companion-web/"
fi
# A computer's side of the Hub beside it, for the Tasks test (tools/tasks-sim.sh): Nightdrive's config/hub and its Tasks,
# Notes', Files' and Inbox's libraries, in their places (the Hub's rules find them from their own path)
DOT_REPO=${NIGHTDRIVE_DOTFILES:-$(dirname "$WEB_REPO")/..}
if [ -f "$DOT_REPO/config/hub/lib/cli.py" ]; then
  ssh "$HOST" "mkdir -p Projects/nightdrive-computer/config Projects/nightdrive-computer/plugins"
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/hub/" "$HOST:Projects/nightdrive-computer/config/hub/"
  # Inbox's store and merge, which the Hub's inbox rule imports (config/hub/lib/inbox_rule.py)
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/inbox/" "$HOST:Projects/nightdrive-computer/config/inbox/"
  # Companion's libraries, which the bus's remind_hub.py imports (phones.py) for the Hub's remind rule (#5814)
  ssh "$HOST" "mkdir -p Projects/nightdrive-computer/config/companion"
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/companion/lib/" "$HOST:Projects/nightdrive-computer/config/companion/lib/"
  # The snippets' reader, which the Hub's snippets rule imports (config/hub/lib/snippets_rule.py, #5814)
  ssh "$HOST" "mkdir -p Projects/nightdrive-computer/config/hypr"
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/hypr/scripts/" "$HOST:Projects/nightdrive-computer/config/hypr/scripts/"
  # The kit's folder watch, which the Hub's rules import (config/hub/lib/tree_watch.py, #6034)
  ssh "$HOST" "mkdir -p Projects/nightdrive-computer/config/quickshell/kit"
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/quickshell/kit/" "$HOST:Projects/nightdrive-computer/config/quickshell/kit/"
  # The signal bus's paths, which Companion's calendarview imports from its tree (wire.py, Nightdrive #3816)
  rsync -a --delete --exclude __pycache__/ "$DOT_REPO/config/signals/" "$HOST:Projects/nightdrive-computer/config/signals/"
  for p in tasks notes files recorder mail podcasts reader maps; do     # the Hub's rules import these plugins' libraries (recorder: Nightdrive #4263, mail: #5814, podcasts, which uses Reader's: #5741, maps: #6034)
    [ -d "$DOT_REPO/plugins/$p" ] || continue
    rsync -a --delete --exclude __pycache__/ "$DOT_REPO/plugins/$p/" "$HOST:Projects/nightdrive-computer/plugins/$p/"
  done
  # What the page's Tasks view shares with the desktop (Companion's lib/sharedjs.py, Nightdrive #4198): Tasks' app/ is
  # above; its icons' code points and font
  ssh "$HOST" "mkdir -p Projects/nightdrive-computer/config/quickshell Projects/nightdrive-computer/fonts"
  # and Ask Claude's reading of a conversation, for the page's Ask Claude view (Nightdrive #4397, tools/ask-sim.sh)
  rsync -a "$DOT_REPO/config/quickshell/Icons.qml" "$DOT_REPO"/config/quickshell/AskClaude*.js \
    "$HOST:Projects/nightdrive-computer/config/quickshell/"
  rsync -a "$DOT_REPO/fonts/lucide-light.ttf" "$HOST:Projects/nightdrive-computer/fonts/"
fi
# shellcheck disable=SC2029  # as above; the command's words are quoted for the remote shell by printf %q
ssh "$HOST" "cd $REMOTE_DIR && $(printf '%q ' "$@")"
