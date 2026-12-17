#!/usr/bin/env bash
# The detached tail of `go` survives the workspace takeover or the caller's
# respawn into sync. Sync updates Claude across running labs, so the launchpad
# waits for the fleet. Go captures the epoch before sync starts to rule out
# stale completion markers. A timeout lets the launchpad open if sync stalls.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Wait for sync, open the launchpad if supplied, and focus the sync window on failure."
    echo "Usage: morning-wait.sh <epoch> <sync-window> [launchpad-cmd [args...]]"
    exit 0
fi

EPOCH="${1:-}"
WINDOW="${2:-}"
[ -n "$EPOCH" ] && [ -n "$WINDOW" ] || { echo "Usage: morning-wait.sh <epoch> <sync-window> [launchpad-cmd [args...]]" >&2; exit 2; }
shift 2

# Preserve sync's exit status under set -e so the launchpad opens either way.
sync_rc=0
sync.sh --wait "$EPOCH" || sync_rc=$?
"$@"
# Let the launchpad keep focus on success. A failed sync holds its dispatch
# pane for inspection, if the user has left the window open.
if [[ "$sync_rc" -ne 0 ]]; then
    tmux select-window -t "$WINDOW" 2>/dev/null || true
fi
