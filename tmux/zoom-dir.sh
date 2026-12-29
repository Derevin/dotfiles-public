#!/bin/bash
# Store a direction arrow for the active pane's place in the window, read by the
# status bar beside the zoom "Z". Window-thirds -> one of eight arrows; blank for
# a centred or sole pane, where no direction is meaningful.
# Usage: zoom-dir.sh

if [[ "${1:-}" == "--help" ]]; then
    echo "Set @zoom_dir to a direction arrow for the active pane's position (status-bar zoom indicator)."
    echo "Usage: zoom-dir.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# pane-lib.sh sits beside this script once installed; in the repo the tmux and
# script helpers are kept apart.
for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts"; do
    [ -f "$d/pane-lib.sh" ] && { source "$d/pane-lib.sh"; break; }
done
declare -F pane_layout_cell >/dev/null || { echo "zoom-dir.sh: cannot find pane-lib.sh" >&2; exit 1; }

# Place the pane's centre in a 3x3 grid, name the quadrant. Both sides of each
# comparison are doubled, which keeps a half-cell centre whole.
arrow=""
if cell=$(pane_layout_cell); then
    read -r w h x y rw rh <<< "$cell"
    cx=$((2 * x + w)) cy=$((2 * y + h))
    if ((cx * 3 < rw * 2)); then col=L; elif ((cx * 3 > rw * 4)); then col=R; else col=C; fi
    if ((cy * 3 < rh * 2)); then row=U; elif ((cy * 3 > rh * 4)); then row=D; else row=C; fi
    case "$row$col" in
        UL) arrow="↖" ;; UC) arrow="↑" ;; UR) arrow="↗" ;;
        CL) arrow="←" ;;                  CR) arrow="→" ;;
        DL) arrow="↙" ;; DC) arrow="↓" ;; DR) arrow="↘" ;;
    esac
fi
tmux set-option -w @zoom_dir "$arrow"
