#!/usr/bin/env bash
# Close pane with context-aware behavior (Alt+w).
# 1. Zoomed  → unzoom
# 2. A popup's Claude pane → hide the popup
# 3. Default → save micro, then kill pane; the pane stays if the save is refused

if [[ "${1:-}" == "--help" ]]; then
    echo "Close the current pane; a zoomed pane unzooms instead."
    echo "A pane whose micro has unsaved changes stays open until a second call within 4 s."
    echo "On a lab popup's Claude pane, hide the popup."
    echo "Usage: close-pane.sh [pane-id]"
    exit 0
fi

# Another client can change the active pane during the save, so name it throughout.
PANE_ID=${1:-$(tmux display-message -p '#{pane_id}')}
ZOOMED=$(tmux display-message -p -t "$PANE_ID" '#{window_zoomed_flag}')

# Zoomed → just unzoom
if [[ "$ZOOMED" == "1" ]]; then
    tmux resize-pane -Z -t "$PANE_ID"
    exit 0
fi

HIDDEN=$(tmux display-message -pt "$PANE_ID" '#{?#{&&:#{@lab_hidden},#{@lab_claude}},#{session_id},}')
if [[ -n "$HIDDEN" ]]; then
    tmux detach-client -s "$HIDDEN"
    exit $?
fi

# Unclosable pane (e.g. overview originals) → no-op
if [[ "$(tmux show-options -pv -t "$PANE_ID" @unclosable 2>/dev/null)" == "1" ]]; then
    exit 0
fi

# Default → save editor (if any), reap any in-backend process tree, then kill pane.
# A docker-exec/coder-ssh lab pane leaves its in-container processes running on
# kill-pane (the client has no signal proxying); lab-cleanup.sh SIGTERMs them by
# their inherited LAB_PANE_ID tag. Detached so the pane closes instantly. The
# lab itself is untouched — closing a pane is not a teardown.
# Exit 0 on a refused save: run-shell would print a failure into the pane.
save-editor.sh "$PANE_ID" || exit 0
LAB=$(tmux show-options -pv -t "$PANE_ID" @lab 2>/dev/null)
if [[ -n "$LAB" ]]; then
    CHECKOUT=$(tmux show-options -pv -t "$PANE_ID" @lab_checkout 2>/dev/null)
    SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    if source "$SCRIPT_DIR/lab-view-lib.sh"; then
        lab_cleanup_pane "$LAB" "$PANE_ID" "$CHECKOUT"
    fi
fi
tmux kill-pane -t "$PANE_ID"
