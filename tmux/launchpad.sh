#!/usr/bin/env bash
# Open a lab window: four launchpad quadrants. Labs come back with the rest of
# the tmux state when `go` replays it, not from here.
#
# A launchpad is a plain shell at the project's main checkout with no lab
# attached — what a quadrant is before and after a lab. It stands for no backend:
# which one a lab lives in is decided when the lab is created, not by the
# quadrant it was started from.
# lab-attach.sh converts one in place; lab-release.sh converts it back.
#
# Four quadrants is the cap, and they are @unclosable: a quadrant changes what
# it shows, not whether it exists.
#
# Usage: launchpad.sh <checkout> [--window NAME]
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Open a 2x2 lab window of launchpads for a project."
    echo "Usage: launchpad.sh <checkout> [--window NAME]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# pane-lib.sh sits beside this script once installed; in the repo the tmux and
# script helpers are kept apart.
for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts"; do
    [ -f "$d/pane-lib.sh" ] && { source "$d/pane-lib.sh"; break; }
done
declare -F next_window_name >/dev/null || { echo "launchpad.sh: cannot find pane-lib.sh" >&2; exit 1; }

DIR="${1:-}"
[ -d "$DIR" ] || { echo "launchpad: no checkout at '${DIR}'" >&2; exit 1; }
shift
WINDOW="labs"
while [ $# -gt 0 ]; do
    case "$1" in
        --window) WINDOW="${2:?launchpad: --window needs a name}"; shift 2 ;;
        *) echo "launchpad: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

# A second labs window gets its own name, labs2, … so the two stay apart.
if [[ -n "${TMUX:-}" ]]; then
    WINDOW=$(next_window_name "$WINDOW")
    tmux new-window -n "$WINDOW" -c "$DIR"
else
    if tmux has-session -t "$WINDOW" 2>/dev/null; then
        exec tmux attach-session -t "$WINDOW"
    fi
    tmux new-session -d -s "$WINDOW" -c "$DIR"
    tmux rename-window -t "${WINDOW}:1" "$WINDOW"
fi

SESSION=$(tmux display-message -p '#{session_name}' 2>/dev/null || echo "$WINDOW")

W="$SESSION:$WINDOW"
tmux setw -t "$W" automatic-rename off
# Row-based 2x2 so the horizontal mid-line is shared and up/down resize moves
# both columns together. Spatial: 1 TL, 2 TR, 3 BL, 4 BR (row-first). Pane
# ids, not indices — tmux renumbers indices by position as panes are added.
tl=$(tmux display-message -t "$W.1" -p '#{pane_id}')
bl=$(tmux split-window -v -c "$DIR" -t "$tl" -P -F '#{pane_id}')
tr=$(tmux split-window -h -c "$DIR" -t "$tl" -P -F '#{pane_id}')
br=$(tmux split-window -h -c "$DIR" -t "$bl" -P -F '#{pane_id}')

q=1
for id in "$tl" "$tr" "$bl" "$br"; do
    tmux set-option -pt "$id" @unclosable 1
    tmux set-option -pt "$id" @quadrant "$q"
    q=$((q + 1))
done

# @split-dir per row: top quadrants split upward, bottom downward — each
# away from the shared mid-line.
tmux set-option -pt "$tl" @split-dir up
tmux set-option -pt "$tr" @split-dir up
tmux set-option -pt "$bl" @split-dir down
tmux set-option -pt "$br" @split-dir down

tmux select-pane -t "$tl"

if [[ -z "${TMUX:-}" ]]; then
    exec tmux attach-session -t "$WINDOW"
fi
