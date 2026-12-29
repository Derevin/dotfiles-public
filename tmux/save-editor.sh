#!/usr/bin/env bash
# Save micro before Alt+w closes the pane or popup. Exit 0 lets the caller close
# it; non-zero means something may be unsaved, and the pane has to stay.
# - A foreground micro, which can be nested under the command tmux reports, gets
#   SaveAll and has to report that nothing is unsaved. Otherwise a message says
#   why, and a second call on the pane 0.3 to 4 s later exits 0 at once.
# - One lab-popup opened in a Coder workspace, whose pane runs only ssh and is
#   tagged @remote_micro, gets SaveAll and a wait for the key to cross. It exits 0
#   even when that is not confirmed.
# Usage: save-editor.sh [pane-id]

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Save the target pane's editor (micro) before it is closed."
    echo "Usage: save-editor.sh [pane-id]"
    echo "Exits non-zero, with a tmux message, when the pane should stay open."
    exit 0
fi

MESSAGE_MS=4000
QUEUED_MS=300
# init.lua writes this on SaveAll: how many panes still hold unsaved changes.
REPORT="${MICRO_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/micro}/save-report"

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

now_ms() {
    local us=${EPOCHREALTIME/[.,]/}
    echo "$((us / 1000))"
}

# Print the reported count, or fail if micro does not report in 2 s.
await_report() {
    local deadline=$(($(now_ms) + 2000)) unsaved
    while (($(now_ms) < deadline)); do
        # The file can be seen after micro creates it and before it is filled.
        unsaved=$(cat "$REPORT" 2>/dev/null)
        if [[ "$unsaved" =~ ^[0-9]+$ ]]; then
            echo "$unsaved"
            return 0
        fi
        sleep 0.02
    done
    return 1
}

# Keep the pane open: say why, and remember when for the second press.
refuse() {
    local window client_window client
    window=$(tmux display-message -p "${target[@]}" '#{window_id}')
    # Name the clients: tmux's own pick can be another popup on the same server.
    while read -r client_window client; do
        [[ "$client_window" == "$window" ]] || continue
        tmux display-message -d "$MESSAGE_MS" -c "$client" "$1" </dev/null >/dev/null 2>&1
    done < <(tmux list-clients -F '#{window_id} #{client_name}')
    tmux set-option -p "${target[@]}" @save_refused "$(now_ms)"
    exit 1
}

# A dead pane, held open to show an error, has no editor left to save.
[[ "$(tmux display-message -p "${target[@]}" '#{pane_dead}')" != 1 ]] || exit 0

refused=$(tmux show-options -pqv "${target[@]}" @save_refused 2>/dev/null)
if [[ -n "$refused" ]]; then
    age=$(($(now_ms) - refused))
    # tmux runs a press made during the wait right after the refusal. It came
    # before the message, so it does not answer it.
    ((age < 0 || age >= QUEUED_MS)) || exit 1
    ((age < 0 || age >= MESSAGE_MS)) || exit 0
fi

if local_micro; then
    # An earlier save's report must not confirm this one. If it cannot be removed,
    # no report can be trusted.
    rm -f "$REPORT" 2>/dev/null || REPORT=/dev/null
    # Copy mode would take the key instead of micro.
    tmux copy-mode -q "${target[@]}"
    # micro binds F9 to SaveAll, which writes every open tab.
    tmux send-keys "${target[@]}" F9
    unsaved=$(await_report) || refuse "micro: save not confirmed, Alt+w again to close"
    ((unsaved == 0)) || refuse "micro: unsaved changes, Alt+w again to discard"
    exit 0
fi

remote=$(tmux display-message -p "${target[@]}" '#{@remote_micro}' 2>/dev/null)
[[ -n "$remote" ]] || exit 0

tmux copy-mode -q "${target[@]}"
tmux send-keys "${target[@]}" F9

# Killing the pane hangs up remote micro, so wait until the key has crossed: a
# no-op sent after it over the same ssh master has to come back. ProxyCommand
# makes a missing master fail at once instead of opening a new connection.
if ! timeout 2 ssh -o "ControlPath=${remote#* }" -o ControlMaster=no -o ProxyCommand=false \
    -o BatchMode=yes "${remote%% *}" -- true </dev/null >/dev/null 2>&1; then
    # On the main server: the caller may close the popup next.
    TMUX= tmux display-message -d "$MESSAGE_MS" "micro: remote save not confirmed" >/dev/null 2>&1
    exit 0
fi
# Let the editor flush to disk before the caller kills the pane.
sleep 0.2
