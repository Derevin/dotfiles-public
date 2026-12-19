#!/usr/bin/env bash
# Kill the in-backend process tree left behind by a closing or released lab pane.
#
# `tmux kill-pane` only SIGHUPs the LOCAL `docker exec` / `coder ssh` client.
# That client has no signal proxying, so everything it started INSIDE the
# container/workspace — the leader bash and whatever it launched (GUIs, mock
# daemons, `just` recipes) — is orphaned and keeps running. Those processes are
# reachable only by the LAB_PANE_ID env tag that lab-shell/lab-run injected; every
# child inherits it, even after reparenting to init (so a host-side pstree walk
# would miss them). Match on it, spare the Claude daemon's tree, then SIGTERM
# and SIGKILL stragglers.
#
# Usage: lab-cleanup.sh <lab> <pane-id>
#   lab:      a lab or legacy fixture; a host lab is a no-op (kill-pane reaps
#             ordinary children itself)
#   pane-id:  tmux pane id, e.g. %12  (matches LAB_PANE_ID set at launch)
#
# Meant to be run detached — it sleeps through a SIGTERM grace period, so callers
# background it (setsid … &) and the pane closes instantly.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Kill the in-backend process tree of a closing or released lab pane (by LAB_PANE_ID)."
    echo "Usage: lab-cleanup.sh <lab> <pane-id>"
    exit 0
fi

LAB="${1:-}"
PANE_ID="${2:-}"
if [[ -z "$LAB" || -z "$PANE_ID" ]]; then
    echo "usage: lab-cleanup.sh <lab> <pane-id>" >&2
    exit 2
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# lab-lib.sh sits beside this script once installed; in the repo the tmux and
# script helpers are kept apart, and the private tmux scripts a level further.
for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts" "$SCRIPT_DIR/../public/scripts"; do
    [ -f "$d/lab-lib.sh" ] && { source "$d/lab-lib.sh"; break; }
done
# A miss is otherwise silent: every lab_* call expands to nothing and the caller
# degrades instead of stopping — a pane with no Claude, a recipe on the host.
declare -F lab_resolve >/dev/null || { echo "lab-cleanup.sh: cannot find lab-lib.sh" >&2; exit 1; }

# An attach client can start a daemon with its pane tag. Workers inherit it
# and can outlive their parent during a daemon restart.
read -r -d '' KILLER <<'SH' || true
pane_id="$1"
daemon_tree() {
    local p=$1 stat
    local argv=()
    while [ "$p" -gt 1 ]; do
        mapfile -d '' -n 4 -t argv < "/proc/$p/cmdline" || return 0
        if [[ "${argv[0]:-}" = 'claude daemon run' ||
              "${argv[0]:-}" = 'claude bg-pty-host' ||
              "${argv[0]:-}" = 'claude bg-spare' ||
              "${argv[1]:-} ${argv[2]:-}" = 'daemon run' ||
              "${argv[2]:-} ${argv[3]:-}" = 'daemon run' ]]; then
            return 0
        fi
        read -r stat < "/proc/$p/stat" || return 0
        stat=${stat##*) }
        stat=${stat#* }
        p=${stat%% *}
    done
    return 1
}
pids=""
for f in $(grep -azlxF "LAB_PANE_ID=$pane_id" /proc/*/environ 2>/dev/null); do
    p=${f#/proc/}; p=${p%/environ}
    daemon_tree "$p" 2>/dev/null || pids="$pids $p"
done
[ -n "${pids// }" ] || exit 0
kill -TERM $pids 2>/dev/null || true
for _ in $(seq 1 20); do
    sleep 0.25
    alive=""
    for p in $pids; do
        grep -azqxF "LAB_PANE_ID=$pane_id" "/proc/$p/environ" 2>/dev/null &&
            ! daemon_tree "$p" 2>/dev/null && alive="$alive $p"
    done
    pids="$alive"
    [ -n "${pids// }" ] || exit 0
done
kill -KILL $pids 2>/dev/null || true
SH

# Single-quote each token so `coder ssh --` (which space-joins remote argv and
# lets the workspace shell re-tokenize) reparses the script back into one word.
_coder_cmdline() {
    local a out=""
    for a in "$@"; do out+=" '${a//\'/\'\\\'\'}'"; done
    printf '%s' "$out"
}

lab_resolve "$LAB" 2>/dev/null || exit 0
case "$LAB_BACKEND" in
    docker) docker exec "$LAB_CONTAINER" bash -c "$KILLER" _ "$PANE_ID" ;;
    coder) coder ssh "$LAB_CONTAINER" -- "$(_coder_cmdline bash -c "$KILLER" _ "$PANE_ID")" ;;
    *) exit 0 ;;
esac
