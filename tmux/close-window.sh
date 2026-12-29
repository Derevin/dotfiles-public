#!/usr/bin/env bash
# Close current window and reap pane-owned backend processes.

if [[ "${1:-}" == "--help" ]]; then
    echo "Close the current window, reaping lab backend processes first."
    echo "Usage: close-window.sh"
    exit 0
fi

WINDOW_NAME=$(tmux display-message -p '#{window_name}')

# kill-window only SIGHUPs the local docker-exec/coder-ssh clients, orphaning
# what they started in the container/workspace. Cleanup runs detached, so its
# SIGTERM grace period doesn't delay the close.
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if source "$SCRIPT_DIR/lab-view-lib.sh"; then
    tmux list-panes -t ":${WINDOW_NAME}" -F '#{pane_id} #{@lab} #{@lab_checkout}' |
        while read -r pid lab checkout; do
            [[ -n "$lab" ]] || continue
            lab_cleanup_pane "$lab" "$pid" "$checkout" </dev/null
        done
fi

tmux kill-window -t ":${WINDOW_NAME}"
