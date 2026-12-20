#!/usr/bin/env bash
# Set a lab's status, shown on its Claude statusline but kept out of the
# conversation. It lives in the lab's own backend, where that Claude runs, at
# ${XDG_STATE_HOME:-~/.local/state}/lab-status/<encoded repo root>. From M-j
# (JUST_CALLER_PANE set) a caller pane bound to a lab gets it written there via
# lab-run; anything else is written here, for the cwd. Any folder works.
#
# Usage: lab-status.sh <status...> | clear | --pick
#   --pick  menu of clear / 󰔟 PR / custom (typed); prints the choice
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Set or clear this lab's status, shown on its Claude statusline."
    echo "Usage: lab-status.sh <status...> | clear | --pick"
    exit 0
fi

if [[ "${1:-}" == --pick ]]; then
    # 󰔟 is nf-md-timer_sand: waiting for PR.
    choice=$(printf '%s\n' clear '󰔟 PR' custom | fzf --prompt 'status> ' --no-sort) || exit 0
    if [[ $choice == custom ]]; then
        # fzf over no input is a line editor: Enter on the unmatched query exits
        # 1, still printing it; Esc exits 130.
        rc=0
        choice=$(fzf --print-query --prompt 'custom> ' --no-info </dev/null) || rc=$?
        ((rc <= 1)) || exit 0
        choice=${choice%%$'\n'*}
    fi
    [[ -n $choice ]] && printf '%s\n' "$choice"
    exit 0
fi

[[ $# -gt 0 ]] || { echo "Usage: lab-status.sh <status...> | clear | --pick" >&2; exit 1; }

# Shipped whole into a backend, which has none of these scripts: self-contained.
write_status() {
    local root dir key
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/lab-status"
    key=${root//[^a-zA-Z0-9]/-}
    if [[ $* == clear ]]; then
        rm -f "$dir/$key"
        return
    fi
    mkdir -p "$dir"
    # The statusline may read mid-write; the rename hands it whole.
    printf '%s\n' "$*" >"$dir/.$key.$$"
    mv -f "$dir/.$key.$$" "$dir/$key"
}

lab=""
if [[ -n ${JUST_CALLER_PANE:-} ]]; then
    lab=$(TMUX= tmux show-options -pvt "$JUST_CALLER_PANE" @lab 2>/dev/null) || lab=""
fi
if [[ -n $lab ]]; then
    # lab-run starts in the lab's worktree, so the root is the backend's own.
    exec lab-run "$lab" -- bash -c "$(declare -f write_status); write_status \"\$@\"" _ "$@"
fi
write_status "$@"
