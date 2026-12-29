#!/usr/bin/env bash
# close-window.sh closes the window it runs in and no other, whatever that window
# is called, and starts each lab pane's cleanup before the window goes. The
# cleanup itself is test-lab-lifecycle.sh's; here a stand-in view library logs it.
#
# Safety: TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is
# unset, so every bare `tmux` reaches a server of ours.
#
# Usage: test-close-window.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the close-window.sh test (which window closes)."
    echo "Usage: test-close-window.sh"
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
export TMUX_TMPDIR="$TMP/tmux"
mkdir -p "$TMUX_TMPDIR"
unset TMUX TMUX_PANE

cp "$SCRIPT_DIR/../tmux/close-window.sh" "$TMP/"
cat > "$TMP/lab-view-lib.sh" <<STUB
lab_cleanup_pane() { cat >/dev/null; echo "\$1 \$2 \$3 \$(tmux display-message -t "\$2" -p '#{window_id}')" >> "$TMP/cleaned"; }
STUB

tmux -f /dev/null new-session -d -s t 'sleep 1000'
tmux set-option -g automatic-rename off
tmux set-option -g default-command 'sleep 1000'
windows() { tmux list-windows -t t -F '#{window_id}' | sort | paste -sd' '; }

# close_named <name> <other-name> — closes a lab window called <name> beside one
# called <other-name>; checks that only it went, after its lab panes' cleanup.
close_named() {
    local before other window lab lab2 pane
    other=$(tmux new-window -dP -t t -F '#{window_id}' -n "$2")
    before=$(windows)
    window=$(tmux new-window -P -t t -F '#{window_id}' -n "$1")
    lab=$(tmux split-window -dP -t "$window" -F '#{pane_id}')
    lab2=$(tmux split-window -dP -t "$lab" -F '#{pane_id}')
    for pane in "$lab" "$lab2"; do
        tmux set-option -pt "$pane" @lab dlab-tmp1
        tmux set-option -pt "$pane" @lab_checkout /co
    done
    : > "$TMP/cleaned"
    tmux run-shell -t "$window" "$TMP/close-window.sh" >/dev/null 2>&1
    ok "a window named '$1' beside '$2' is the one that closes" "$(windows)" "$before"
    ok "its lab panes are cleaned up before it goes" "$(cat "$TMP/cleaned")" \
        "$(printf '%s\n' "dlab-tmp1 $lab /co $window" "dlab-tmp1 $lab2 /co $window")"
    tmux kill-window -t "$other"
}
close_named plain other
close_named dup dup
close_named a.b other
close_named 0 other

report
