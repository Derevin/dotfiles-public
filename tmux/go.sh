#!/usr/bin/env bash
# `go` is the morning bootstrap. On a fresh one-window server it replays the
# last tmux state and hands the caller pane to sync. Otherwise it runs sync in
# the caller pane, which stays a plain shell.
#
# Replay captures the epoch before starting sync so a stale marker cannot
# release the replayed commands into a fleet mid-update. The waiter runs under
# setsid so it survives the caller pane's respawn.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Replay tmux state on a fresh server, then sync."
    echo "Usage: go.sh"
    exit 0
fi

# Taking over the caller pane hangs up its session, and a cold boot can delay
# setsid past that. Return only once the waiter leads its own session.
start_sync_waiter() {
    setsid morning-wait.sh "$@" </dev/null >"${XDG_RUNTIME_DIR:-/tmp}/morning-wait.log" 2>&1 &
    local pid=$! stat fields
    for _ in {1..100}; do
        read -r stat 2>/dev/null < "/proc/$pid/stat" || return 0
        read -ra fields <<< "${stat##*) }"
        [[ ${fields[3]} != "$pid" ]] || return 0
        sleep 0.05
    done
}

load_pane_lib() {
    local dir d
    dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    for d in "$dir" "$dir/../scripts"; do
        if [[ -f $d/pane-lib.sh ]]; then
            source "$d/pane-lib.sh"
            break
        fi
    done
    declare -F pane_into_dispatch >/dev/null && return
    echo "go.sh: cannot find pane-lib.sh — not replaying" >&2
    return 1
}

# The library goes before the replayed mark, so a go after a repaired install
# still replays.
if [[ -n ${TMUX:-} && -n ${TMUX_PANE:-} ]] &&
    SYNC_WINDOW=$(tmux display-message -t "$TMUX_PANE" -p '#{window_id}') &&
    [[ -n $SYNC_WINDOW && $(tmux list-windows -a -F '#{window_id}' | sort -u) == "$SYNC_WINDOW" ]] &&
    command -v tmux-state.sh >/dev/null && tmux-state.sh show >/dev/null &&
    load_pane_lib &&
    tmux set-option -so @tmux-state-replayed 1 2>/dev/null; then
    # Omit the bootstrap pane from the seed even if shutdown interrupts replay
    # before the sync command can take it over.
    PANE_HOLD=$(tmux show-options -pvt "$TMUX_PANE" remain-on-exit 2>/dev/null || true)
    tmux set-option -pt "$TMUX_PANE" remain-on-exit failed
    T0=$(date +%s)
    if tmux-state.sh restore --after-update "$T0"; then
        start_sync_waiter "$T0" "$SYNC_WINDOW"
        # Respawning this pane kills go, so the gated launches and the waiter
        # must already be in place.
        pane_into_dispatch "$TMUX_PANE" sync.sh
        exit
    else
        if [[ -n $PANE_HOLD ]]; then
            tmux set-option -pt "$TMUX_PANE" remain-on-exit "$PANE_HOLD" || true
        else
            tmux set-option -put "$TMUX_PANE" remain-on-exit || true
        fi
        tmux set-option -su @tmux-state-replayed || true
    fi
fi

exec sync.sh
