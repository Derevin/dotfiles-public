#!/usr/bin/env bash
# Send SaveAll to micro before Alt+w closes the pane or popup: to a foreground
# micro, which can be nested under the command tmux reports, or to one lab-popup
# opened in a Coder workspace, whose pane runs only ssh and is tagged @remote_micro.
# Usage: save-editor.sh [pane-id]

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Save the target pane's editor (micro) before it is closed."
    echo "Usage: save-editor.sh [pane-id]"
    exit 0
fi

target=()
[[ -z "${1:-}" ]] || target=(-t "$1")

local_micro() {
    local pane_tty processes
    [[ "$(tmux display-message -p "${target[@]}" '#{pane_current_command}')" != micro ]] || return 0
    # Git Bash lacks ps -t. Recognize direct micro via tmux before trying ps.
    pane_tty=$(tmux display-message -p "${target[@]}" '#{pane_tty}') || return 1
    processes=$(ps -t "$pane_tty" -o stat=,comm= 2>/dev/null) || return 1
    # '+' marks the foreground group. A stopped member cannot read the key.
    awk '$1 ~ /\+/ && $1 !~ /^[Tt]/ && $2 == "micro" && NF == 2 { found = 1 }
         END { exit !found }' <<< "$processes"
}

remote=""
if ! local_micro; then
    # A dead pane, held open to show an error, has no editor left to save.
    remote=$(tmux display-message -p "${target[@]}" '#{?pane_dead,,#{@remote_micro}}' 2>/dev/null)
    [[ -n "$remote" ]] || exit 0
fi

# micro binds F9 to SaveAll, which writes every open tab.
tmux send-keys "${target[@]}" F9

# Killing the pane hangs up remote micro, so wait until the key has crossed: a
# no-op sent after it over the same ssh master has to come back. ProxyCommand
# makes a missing master fail at once instead of opening a new connection.
if [[ -n "$remote" ]]; then
    if ! timeout 2 ssh -o "ControlPath=${remote#* }" -o ControlMaster=no -o ProxyCommand=false \
        -o BatchMode=yes "${remote%% *}" -- true </dev/null >/dev/null 2>&1; then
        # On the main server: the caller may close the popup next.
        TMUX= tmux display-message -d 4000 "micro: remote save not confirmed" >/dev/null 2>&1
        exit 0
    fi
fi
# Let the editor flush to disk before the caller kills the pane.
sleep 0.2
