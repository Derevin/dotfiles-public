#!/usr/bin/env bash
# The detached tail of `go` survives the caller's respawn into sync. Go
# captures the epoch before sync starts to rule out stale completion markers.
set -euo pipefail

USAGE="Usage: morning-wait.sh <epoch> <sync-window>"
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Wait for sync and focus the sync window on failure."
    echo "$USAGE"
    exit 0
fi

[[ $# -eq 2 && -n $1 && -n $2 ]] || { echo "$USAGE" >&2; exit 2; }
EPOCH=$1
WINDOW=$2

# A failed sync holds its dispatch pane for inspection, if the user has left
# the window open.
if ! sync.sh --wait "$EPOCH"; then
    tmux select-window -t "$WINDOW" 2>/dev/null || true
fi
