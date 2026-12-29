#!/bin/bash
# Select a pane by quadrant tag (fallback index), or move focus in a direction.
# Keeps the window zoomed either way.
# Usage: select-pane.sh <number|L|R|U|D>

if [[ "${1:-}" == "--help" ]]; then
    echo "Select a pane by quadrant tag/index, or move focus L/R/U/D. Keeps the window zoomed."
    echo "Usage: select-pane.sh <number|L|R|U|D>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# pane-lib.sh sits beside this script once installed; in the repo the tmux and
# script helpers are kept apart.
for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts"; do
    [ -f "$d/pane-lib.sh" ] && { source "$d/pane-lib.sh"; break; }
done
declare -F pane_layout_cell >/dev/null || { echo "select-pane.sh: cannot find pane-lib.sh" >&2; exit 1; }

n=$1

case "$n" in
[LRUD])
    # select-pane wraps at the window edge, so the move needs an edge guard;
    # unzooming to run tmux's own edge test would make an edge press churn.
    if cell=$(pane_layout_cell); then
        read -r w h x y rw rh <<< "$cell"
        case "$n" in
            L) ((x == 0)) ;;
            U) ((y == 0)) ;;
            R) ((x + w == rw)) ;;
            D) ((y + h == rh)) ;;
        esac && exit 0
    fi
    tmux select-pane -Z "-$n" 2>/dev/null || true
    ;;
*)
    p=$(tmux list-panes -F '#{@quadrant} #{pane_id}' 2>/dev/null | awk -v n="$n" '$1==n{print $2; exit}')
    tmux select-pane -Z -t "${p:-$n}" 2>/dev/null || true
    ;;
esac

# The focused pane moved; refresh the status-bar zoom arrow for its new place.
"$(dirname "$0")/zoom-dir.sh"
