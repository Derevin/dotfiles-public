#!/usr/bin/env bash
# A script that opens a named window takes <base>, <base>2, <base>3, … — the
# first not open in the session. Runs the openers themselves on a private server.
#
# Safety: TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is
# unset, so every bare `tmux` reaches a server of ours.
#
# Usage: test-window-names.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the window-naming test (base, base2, base3)."
    echo "Usage: test-window-names.sh"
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
export TMUX_TMPDIR="$TMP/tmux" HOME="$TMP/home"
mkdir -p "$TMUX_TMPDIR" "$HOME/repos/dotfiles" "$TMP/bin" "$TMP/Widget" "$TMP/Widget-hlab-tmp1" "$TMP/a.b"
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE

# The panes' commands are not under test.
for cmd in claude claude-update.sh sync.sh taskania labania lab-shell; do
    printf '#!/usr/bin/env bash\nexec sleep 1000\n' > "$TMP/bin/$cmd"
done
printf '#!/usr/bin/env bash\necho hlab-tmp1\n' > "$TMP/bin/lab-list.sh"
chmod +x "$TMP/bin"/*
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"
printf 'LAB_WIDGET_CHECKOUT=%s\n' "$TMP/Widget" > "$TMP/lab.conf"
export LAB_CONF="$TMP/lab.conf"
cd "$TMP/Widget"

tmux -f /dev/null new-session -d -s t -x 200 -y 60 'exec bash --noprofile --norc'
tmux set-option -g base-index 1
tmux set-option -g pane-base-index 1
tmux set-option -g default-command 'exec bash --noprofile --norc'
# Two panes, so a workspace script opens a window rather than take this one over.
tmux rename-window -t t caller
tmux split-window -dt t
CALLER=$(tmux display-message -t t: -p '#{pane_id}')

names() { tmux list-windows -t t -F '#{window_name}' | grep -vx caller | paste -sd' '; }
# opened <command> [window]... — the windows open after running it beside those.
opened() {
    local cmd=$1 name
    shift
    tmux kill-window -a -t "$CALLER"
    for name; do tmux new-window -d -t t -n "$name"; done
    tmux select-window -t "$CALLER"
    tmux run-shell -t "$CALLER" "cd $TMP/Widget; $cmd >$TMP/out 2>&1; echo \$? >$TMP/rc"
    echo "$(names)|$(cat "$TMP/rc")"
}

# each_name <base> <command>
each_name() {
    ok "${2%% *}: $1 is free"             "$(opened "$2")" "$1|0"
    ok "${2%% *}: $1 is open"             "$(opened "$2" "$1")" "$1 ${1}2|0"
    ok "${2%% *}: $1 and ${1}2 are open"  "$(opened "$2" "$1" "${1}2")" "$1 ${1}2 ${1}3|0"
}
each_name labs "launchpad.sh $TMP/Widget"
each_name inflight lab-inflight.sh
each_name Widget "workspace-solo.sh $TMP/Widget"
each_name Widget "workspace-dual.sh $TMP/Widget"
each_name dotfiles workspace-dotfiles.sh

each_name foo "launchpad.sh $TMP/Widget --window foo"
ok "a window whose name only matches as a pattern is no clash" \
    "$(opened "workspace-solo.sh $TMP/a.b" aXb)" "aXb a.b|0"
ok "a window whose name only contains the base is no clash" \
    "$(opened "launchpad.sh $TMP/Widget" mylabs)" "mylabs labs|0"

report
