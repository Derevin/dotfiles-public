#!/usr/bin/env bash
# Open a lab window: four launchpad quadrants, then restore whatever was last
# put in them.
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
# --all also opens every other window with saved placements that isn't open, so
# labs put in labs2, labs3, … come back too. Focus stays on the first window.
#
# Usage: launchpad.sh <checkout> [--window NAME] [--all]
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Open a 2x2 lab window of launchpads for a project, then restore its labs."
    echo "Usage: launchpad.sh <checkout> [--window NAME] [--all]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

DIR="${1:-}"
[ -d "$DIR" ] || { echo "launchpad: no checkout at '${DIR}'" >&2; exit 1; }
shift
WINDOW="labs"
ALL=
while [ $# -gt 0 ]; do
    case "$1" in
        --window) WINDOW="${2:?launchpad: --window needs a name}"; shift 2 ;;
        --all) ALL=1; shift ;;
        *) echo "launchpad: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

PROJECT=$(cd "$DIR" && find-project.sh) || { echo "launchpad: cannot name the project at $DIR" >&2; exit 1; }

# Own window-name family, allocated deterministically: the placement state keys
# on the name, so a second labs window of the same project gets a distinct name
# rather than collide in the state file.
if [[ -n "${TMUX:-}" ]]; then
    while tmux list-windows -F '#{window_name}' | grep -qx "$WINDOW"; do
        NUM="${WINDOW#labs}"
        NUM="${NUM:-1}"
        WINDOW="labs$((NUM + 1))"
    done
    tmux new-window -n "$WINDOW" -c "$DIR"
else
    if tmux has-session -t "$WINDOW" 2>/dev/null; then
        exec tmux attach-session -t "$WINDOW"
    fi
    tmux new-session -d -s "$WINDOW" -c "$DIR"
    tmux rename-window -t "${WINDOW}:1" "$WINDOW"
fi

SESSION=$(tmux display-message -p '#{session_name}' 2>/dev/null || echo "$WINDOW")

# build <name> — split the window into quadrants, then restore its labs.
build() {
    local w="$SESSION:$1" tl tr bl br id q=1
    tmux setw -t "$w" automatic-rename off
    # Row-based 2x2 so the horizontal mid-line is shared and up/down resize moves
    # both columns together. Spatial: 1 TL, 2 TR, 3 BL, 4 BR (row-first). Pane
    # ids, not indices — tmux renumbers indices by position as panes are added.
    tl=$(tmux display-message -t "$w.1" -p '#{pane_id}')
    bl=$(tmux split-window -v -c "$DIR" -t "$tl" -P -F '#{pane_id}')
    tr=$(tmux split-window -h -c "$DIR" -t "$tl" -P -F '#{pane_id}')
    br=$(tmux split-window -h -c "$DIR" -t "$bl" -P -F '#{pane_id}')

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

    lab-restore.sh "$PROJECT" "$1"
    tmux select-pane -t "$tl"
}

build "$WINDOW"

# An open window already shows its labs, so only closed ones are opened. -d
# keeps focus on the first.
if [[ -n "$ALL" ]]; then
    OPEN=$(tmux list-windows -t "$SESSION:" -F '#{window_name}')
    while read -r NAME; do
        grep -qxF -- "$NAME" <<<"$OPEN" && continue
        tmux new-window -d -t "$SESSION:" -n "$NAME" -c "$DIR"
        build "$NAME"
    done < <(lab_state_windows "$PROJECT")
fi

if [[ -z "${TMUX:-}" ]]; then
    exec tmux attach-session -t "$WINDOW"
fi
