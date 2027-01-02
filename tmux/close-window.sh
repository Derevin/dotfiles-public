#!/usr/bin/env bash
# Close current window and reap pane-owned backend processes. In a lab popup,
# only hide the popup.

if [[ "${1:-}" == "--help" ]]; then
    echo "Close the current window, reaping lab backend processes first."
    echo "In a lab popup, hide the popup and kill nothing."
    echo "Usage: close-window.sh [pane-id]"
    exit 0
fi

# By id: a name can be shared, hold a `.`, or read as another window's index.
TARGET=()
[[ -z ${1:-} ]] || TARGET=(-t "$1")
IDS=$(tmux display-message "${TARGET[@]}" -p '#{window_id} #{?@lab_hidden,#{session_id},}') || exit 1
read -r WINDOW HIDDEN <<< "$IDS"
if [[ -n "$HIDDEN" ]]; then
    tmux detach-client -s "$HIDDEN"
    exit $?
fi

# kill-window only SIGHUPs the local docker-exec/coder-ssh clients, orphaning
# what they started in the container/workspace. Cleanup runs detached, so its
# SIGTERM grace period doesn't delay the close.
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if source "$SCRIPT_DIR/lab-view-lib.sh"; then
    tmux list-panes -t "$WINDOW" -F '#{pane_id} #{@lab} #{@lab_checkout}' |
        while read -r pid lab checkout; do
            [[ -n "$lab" ]] || continue
            lab_cleanup_pane "$lab" "$pid" "$checkout" </dev/null
        done
fi

tmux kill-window -t "$WINDOW"
