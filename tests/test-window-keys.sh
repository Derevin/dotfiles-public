#!/usr/bin/env bash
# M-o and M-p step through the windows and stop at the ends. Runs the commands
# .tmux.conf binds them to on a private server.
#
# Safety: TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is
# unset, so every bare `tmux` reaches a server of ours.
#
# Usage: test-window-keys.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the window key test (M-o, M-p)."
    echo "Usage: test-window-keys.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }

TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT
export TMUX_TMPDIR="$TMP/tmux" HOME="$TMP"
mkdir -p "$TMUX_TMPDIR"
unset TMUX TMUX_PANE

tmux -f /dev/null new-session -d -s t 'sleep 1000'
tmux set-option -g default-command 'sleep 1000'
tmux new-window -d -t t:4
tmux new-window -d -t t:10
# press <key> <window> — the window current after pressing key in that one.
press() {
    sed -n "s/^bind -n $1 //p" "$SCRIPT_DIR/../tmux/.tmux.conf" > "$TMP/command"
    [ -s "$TMP/command" ] || return
    tmux select-window -t "t:$2"
    tmux source-file "$TMP/command" >/dev/null 2>&1
    tmux display-message -t t: -p '#{window_index}'
}
ok "M-o selects the previous window" "$(press M-o 10)" 4
ok "M-p selects the next window" "$(press M-p 4)" 10
ok "M-o stays on the first window" "$(press M-o 0)" 0
ok "M-p stays on the last window" "$(press M-p 10)" 10

report
