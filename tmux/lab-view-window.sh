#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "View a lab's Claude session in a tmux window of its own."
    echo "Usage: lab-view-window.sh <lab>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

LAB="${1:-}"
[ -n "${TMUX:-}" ] || { echo "lab-view-window: must run inside tmux" >&2; exit 1; }
[ "$#" -eq 1 ] && [ -n "$LAB" ] || { echo "usage: lab-view-window.sh <lab>" >&2; exit 2; }
lab_resolve "$LAB"

# tmux prints an empty id, and exits 0, for a pane that is gone.
SESSION=$(tmux display-message -pt "${TMUX_PANE:?lab-view-window: no caller pane}" '#{session_id}')
[ -n "$SESSION" ] || { echo "lab-view-window: no pane $TMUX_PANE" >&2; exit 1; }

FOUND=$(lab_window_find "$LAB" "$LAB_CHECKOUT")
read -r WINDOW SOURCE HIDDEN <<< "$FOUND"
CWD=$(lab_view_cwd)
if [ "$HIDDEN" = 1 ]; then
    if [ "$(tmux display-message -pt "$SOURCE:" '#{session_attached}')" != 0 ]; then
        echo 'lab-view-window: this lab already has a popup open' >&2
        exit 1
    fi
    PANE=$(lab_claude_pane "$WINDOW" "$CWD")
    tmux move-window -d -s "$SOURCE:$WINDOW" -t "$SESSION:"
    trap 'lab_hide_window "$WINDOW" "$SESSION" "$CWD" >/dev/null' EXIT
elif [ -n "$WINDOW" ]; then
    tmux select-window -t "$SOURCE:$WINDOW"
    exit 0
else
    # Keep Labania current while a stopped session reopens.
    NAME=$(lab_window_name "$LAB_PROJECT" "$LAB")
    IDS=$(tmux new-window -d -t "$SESSION:" -n "$NAME" -P -F '#{window_id} #{pane_id}')
    read -r WINDOW PANE <<<"$IDS"
    trap 'tmux kill-window -t "$WINDOW" 2>/dev/null || true' EXIT
    lab_tag_window "$WINDOW" "$LAB" "$LAB_CHECKOUT"
fi
lab_tag_claude_pane "$PANE" "$LAB" "$LAB_CHECKOUT" "$LAB_BACKEND"
LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" "$SCRIPT_DIR/lab-attach.sh" --pane "$PANE" "$LAB" --continue
tmux select-window -t "$SESSION:$WINDOW"
trap - EXIT
