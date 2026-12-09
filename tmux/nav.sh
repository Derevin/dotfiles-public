#!/usr/bin/env bash
# Navigate to next/prev window, skipping any window tagged with @hidden.
# Stops at the ends rather than wrapping.
# Usage: nav.sh next|prev

if [[ "${1:-}" == "--help" ]]; then
    echo "Navigate to next/prev window, skipping windows tagged with @hidden."
    echo "Usage: nav.sh next|prev"
    exit 0
fi

# Hidden windows print empty and drop out in word splitting.
WINS=($(tmux list-windows -F '#{?@hidden,,#{window_index}}'))
CURRENT=$(tmux display-message -p '#{window_index}')

# Nearest visible window strictly past CURRENT, so a hidden caller works too.
if [[ "$1" == "next" ]]; then
    for w in "${WINS[@]}"; do
        (( w > CURRENT )) && exec tmux select-window -t "$w"
    done
else
    for ((i=${#WINS[@]}-1; i>=0; i--)); do
        (( WINS[i] < CURRENT )) && exec tmux select-window -t "${WINS[$i]}"
    done
fi
exit 0
