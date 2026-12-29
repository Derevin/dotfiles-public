#!/usr/bin/env bash
# Send SaveAll to foreground micro before Alt+w closes the pane or popup.
# The editor can be nested under the command tmux reports.
# Usage: save-editor.sh [pane-id]

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Save the target pane's editor (micro) before it is closed."
    echo "Usage: save-editor.sh [pane-id]"
    exit 0
fi

target=()
[[ -z "${1:-}" ]] || target=(-t "$1")

if [[ "$(tmux display-message -p "${target[@]}" '#{pane_current_command}')" != micro ]]; then
    # Git Bash lacks ps -t. Recognize direct micro via tmux before trying ps.
    pane_tty=$(tmux display-message -p "${target[@]}" '#{pane_tty}') || exit 0
    processes=$(ps -t "$pane_tty" -o stat=,comm= 2>/dev/null) || exit 0
    # '+' marks the foreground group. A stopped member cannot read the key.
    awk '$1 ~ /\+/ && $1 !~ /^[Tt]/ && $2 == "micro" && NF == 2 { found = 1 }
         END { exit !found }' <<< "$processes" || exit 0
fi

# micro binds F9 to SaveAll, which writes every open tab.
tmux send-keys "${target[@]}" F9
# Let the editor flush to disk before the caller kills the pane.
sleep 0.2
