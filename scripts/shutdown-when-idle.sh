#!/usr/bin/env bash
# Power the machine off once no agent on it is working.
#
# A start leaves a detached watcher behind and returns, so the Claude session it
# was typed in can go idle and be counted like any other. The watcher holds a
# flock while it lives. That lock says a watch is running, not the pid file: the
# state dir survives the power-off the watch ends in.
#
# Working is a session, on the host or in a running docker lab, that is busy or
# has a child process alive for CHILD_SECS; or a fork or Codex run on the host
# whose transcript still moves. A list of sessions, processes, containers or forks
# that cannot be read counts as working: a wrong "idle" costs somebody's work, a
# wrong "working" only electricity.
#
# Usage: shutdown-when-idle.sh [--dry-run | --status | --cancel | --help]
set -uo pipefail

POLL_SECS=30
HOLD_POLLS=6
# From the first idle poll to the last.
HOLD_SECS=$((POLL_SECS * (HOLD_POLLS - 1)))

usage() {
    echo "Usage: shutdown-when-idle.sh [--dry-run | --status | --cancel | --help]"
}

case "${1:-}" in
    --help | -h)
        echo "Power the machine off once no agent on it is working."
        usage
        echo
        echo "  (no args)  start the watch in the background; it shuts down after $HOLD_SECS s of idle"
        echo "  --dry-run  the same watch, but it only logs that it would shut down"
        echo "  --status   the watch, what is working now, and labs stalled mid-work"
        echo "  --cancel   stop the watch, and the shutdown if its countdown already runs"
        exit 0 ;;
    "" | --dry-run | --status | --cancel | _watch) ;;
    *) usage >&2; exit 2 ;;
esac

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SELF_DIR/lab-lib.sh" || exit 1

DELAY_SECS=60
# The status line respawns every 5 s under each session on screen.
CHILD_SECS=10
FORK_SECS=300
QUERY_SECS=20

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/shutdown-when-idle"
LOCK="$STATE_DIR/lock"
PID_FILE="$STATE_DIR/pid"
PHASE_FILE="$STATE_DIR/phase"
LOG="$STATE_DIR/log"
ERRORS="$STATE_DIR/errors"

# --- what is working ----------------------------------------------------------

# ask <cmd...> — run a command or a lab-lib function, for QUERY_SECS at most. In
# a new shell, since timeout cannot run a function. Without the watch's lock: a
# timeout leads its own process group, so it outlives a cancelled watcher.
ask() {
    timeout -k 5 "$QUERY_SECS" bash -c 'source "$1" && shift && "$@"' _ "$SELF_DIR/lab-lib.sh" "$@" </dev/null 9>&-
}

# sessions <lab-or-empty> [--all] — its sessions as a JSON array, or a failure.
sessions() {
    local lab=$1 json
    shift
    json=$(ask lab_session_claude "$lab" agents --json "$@") || return 1
    jq -cs 'if length == 1 and (.[0] | type == "array" and all(.[]; type == "object")) then .[0]
        else error("claude agents --json did not print a list of sessions") end' <<<"$json"
}

# Prints "<parent> <child>" for each live child, $1 seconds old or more, of the
# pids after it. Bash and /proc only: a container need not have ps.
# shellcheck disable=SC2016
OLD_CHILDREN='
    min=$1; shift; parents=" $* "
    read -r up _ </proc/uptime; up=${up/./}
    hz=$(getconf CLK_TCK 2>/dev/null) || hz=100
    for f in /proc/[0-9]*/stat; do
        s=""
        { IFS= read -r -d "" s <"$f"; } 2>/dev/null
        [ -n "$s" ] || continue
        # After the command name: state ppid …, the start time the 20th.
        set -- ${s##*) }
        [[ $parents == *" $2 "* && $1 != [ZX] ]] || continue
        (( up - ${20} * 100 / hz < min * 100 )) || echo "$2 ${s%% *}"
    done
    exit 0'

# working <key> <name> <reason> — one line per key, its reasons joined.
working() {
    if [ -z "${REASONS[$1]:-}" ]; then
        KEYS+=("$1")
        NAMES[$1]=$2
        REASONS[$1]=$3
    elif [[ ", ${REASONS[$1]}, " != *", $3, "* ]]; then
        REASONS[$1]+=", $3"
    fi
}
unreadable() {
    UNREADABLE=1
    working "unreadable $1" "$1" "$2"
}

# check_sessions <lab-or-empty> <where> — the sessions of one Claude daemon.
check_sessions() {
    local lab=$1 where=$2 rows pid id status name child children
    local pids=()
    local -A ids=()
    rows=$(sessions "$lab" | jq -r '.[] | select(.pid != null)
        | [.pid, .sessionId // "pid \(.pid)", .status // "missing", .name // (.cwd // "?" | split("/") | last)]
        | map(tostring | gsub("[[:cntrl:]]+"; " ")) | join("\u001f")') \
        || { unreadable "$where" "cannot list its Claude sessions"; return; }
    [ -n "$rows" ] || return 0
    while IFS=$'\x1f' read -r pid id status name; do
        pids+=("$pid")
        ids[$pid]=$id
        LISTED[$id]=$name
        case "$status" in
            busy) working "$id" "$name" busy ;;
            idle | waiting) ;;
            *) working "$id" "$name" "unknown status $status" ;;
        esac
    done <<<"$rows"
    children=$(ask lab_session_run "$lab" bash -c "$OLD_CHILDREN" _ "$CHILD_SECS" "${pids[@]}") \
        || { unreadable "$where" "cannot list its processes"; return; }
    while read -r pid child; do
        [ -n "$pid" ] || continue
        working "${ids[$pid]}" "${LISTED[${ids[$pid]}]}" "child process $child"
    done <<<"$children"
}

# Open entries whose owner is alive and whose transcript moves: what
# fork-recover.sh lists as running. Read in one pass, for thousands of entries.
# One can be pruned or half-written meanwhile, so a bad file only skips itself.
check_forks() {
    local root="${FORK_REGISTRY_ROOT:-$HOME/.claude/forks}" now rows pid id transcript cwd changed
    [ -d "$root" ] || return 0
    [ -r "$root" ] && [ -x "$root" ] || { unreadable forks "cannot read the registry"; return; }
    now=$(date +%s)
    # The end row tells an empty list from a jq that died; the exit status cannot,
    # as grep and jq also fail on no match and on a file pruned meanwhile.
    rows=$(find "$root" -mindepth 2 -maxdepth 2 -name meta.json -exec grep -lZE '"status": *"open"' {} + 2>/dev/null \
        | xargs -0 jq -Rrn '(reduce inputs as $line ({}; .[input_filename // ""] += $line + "\n") | .[] | fromjson?
            | select(.status == "open")
            | [.pid // "", .session_id // "", .fork_transcript // "", .cwd // "?"] | map(tostring) | join("\u001f")), "end"' 2>/dev/null)
    [[ $rows == *end ]] || { unreadable forks "cannot read the registry"; return; }
    while IFS=$'\x1f' read -r pid id transcript cwd; do
        [ "$pid" != end ] || continue
        [ -z "$pid" ] || [ -d "/proc/$pid" ] || continue
        changed=$(stat -c %Y -- "$transcript" 2>/dev/null) || continue
        ((now - changed <= FORK_SECS)) || continue
        id=${id:-$transcript}
        working "$id" "${LISTED[$id]:-${cwd##*/}}" "live fork"
    done <<<"$rows"
}

# Asks docker itself: lab-list.sh hides a docker failure and calls coder.
check_docker() {
    local names container key prefix lab
    command -v docker >/dev/null 2>&1 || return 0
    names=$(timeout -k 5 "$QUERY_SECS" docker ps --format '{{.Names}}' </dev/null 9>&-) \
        || { unreadable docker "cannot list its containers"; return; }
    lab_conf_load
    for container in $names; do
        for key in $LAB_PROJECTS; do
            prefix=$(lab_conf_key "$key" CONTAINER_PREFIX)
            [ -n "$prefix" ] && [[ $container == "$prefix"* ]] || continue
            lab=${container#"$prefix"}
            lab_is_lab "$lab" && [ "$(lab_backend "$lab")" = docker ] || continue
            export LAB_PROJECT_KEY=$key
            check_sessions "$lab" "$container"
            break
        done
    done
}

# check — fill WORKING with one line per session that counts as working.
check() {
    local key
    WORKING=() KEYS=() UNREADABLE=""
    unset NAMES REASONS LISTED
    declare -gA NAMES=() REASONS=() LISTED=()
    check_sessions "" host
    check_forks
    check_docker
    for key in "${KEYS[@]}"; do WORKING+=("${NAMES[$key]}: ${REASONS[$key]}"); done
}

# --- stalled labs -------------------------------------------------------------

# find_stalled — fill STALLED with the host labs whose session ended or went
# quiet mid-work. Only a report: none of them holds the shutdown back. Reads the
# last check, so that a session counted as working is not called stalled too.
find_stalled() {
    local rows kind dir id sid lab detail line
    STALLED=()
    # A working session without a process was cut off as surely as a failed one.
    rows=$(sessions "" --all | jq -r 'group_by(.cwd)[]
        | map(select(.pid != null)) as $live
        | if $live != [] then $live[] | select(.status == "idle" and .state == "working") | ["idle", .]
          else max_by(.startedAt) | select(.state == "failed" or .state == "working") | ["died", .] end
        | [.[0], .[1].cwd, .[1].id // "", .[1].sessionId // ""] | join("\u001f")') \
        || { STALLED=("cannot tell: past sessions cannot be listed"); return; }
    [ -n "$rows" ] || return 0
    while IFS=$'\x1f' read -r kind dir id sid; do
        [ -d "$dir" ] && [ -z "${REASONS[$sid]:-}" ] || continue
        [[ ${dir##*/} =~ -(hlab-.+)$ ]] && lab_is_lab "${BASH_REMATCH[1]}" || continue
        line="${dir##*/}: died mid-work"
        [ "$kind" = died ] || line="${dir##*/}: idle mid-work, it may have stopped or be between steps of a loop"
        detail=$(jq -r '.detail // "" | gsub("[[:cntrl:]]+"; " ")' \
            "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/jobs/$id/state.json" 2>/dev/null)
        STALLED+=("$line${detail:+: $detail}")
    done <<<"$rows"
}

# --- the watch ----------------------------------------------------------------

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"; }
joined() { local out; printf -v out '%s; ' "$@"; printf '%s' "${out%; }"; }
on_wsl() { [[ $(uname -r) == *[Mm]icrosoft* ]]; }

# watcher_pid — the pid of the running watch. The recorded pid can belong to
# anything after a reboot, so it counts only while it has the lock file open.
watcher_pid() {
    local pid="" fd
    [ -f "$PID_FILE" ] && read -r pid <"$PID_FILE"
    [ -n "$pid" ] || return 1
    for fd in "/proc/$pid/fd/"*; do
        [ "$fd" -ef "$LOCK" ] && { printf '%s' "$pid"; return 0; }
    done
    return 1
}

# describe <"already "-or-empty> <pid> — one line on the running watch.
describe() {
    local phase="" mode=""
    read -r phase mode <"$PHASE_FILE"
    if [ "$phase" = pending ]; then
        echo "Shutdown pending: the machine powers off within $DELAY_SECS s, --cancel stops it."
    else
        echo "A shutdown watch is ${1}running since $(date -r "$PID_FILE" +%H:%M) (${mode:+dry run, }pid $2)."
    fi
}

start() {
    local mode=$1 pid i line phase="" running=""
    mkdir -p "$STATE_DIR" || exit 1
    exec 9>>"$LOCK" || exit 1
    if ! flock -n 9; then
        pid=$(watcher_pid) || { echo "Another shutdown watch is just starting."; exit 0; }
        line=$(describe "already " "$pid")
        read -r phase running <"$PHASE_FILE"
        case "$phase:$running:$mode" in
            watching:dry:) line+=" It will not power the machine off: --cancel it first, then start again." ;;
            watching::dry) line+=" It is not a dry run and will power the machine off." ;;
        esac
        echo "$line"
        exit 0
    fi
    if on_wsl && ! command -v shutdown.exe >/dev/null 2>&1; then
        echo "The shutdown watch did not start: shutdown.exe is not on PATH." >&2
        exit 1
    fi
    # The watcher inherits the lock, so it is never free in between.
    setsid "$SELF_DIR/${BASH_SOURCE[0]##*/}" _watch "$mode" </dev/null >>"$LOG" 2>&1 &
    pid=$!
    exec 9>&-
    for ((i = 0; i < 100; i++)); do
        if [ "$(watcher_pid)" = "$pid" ]; then
            echo "Shutdown watch started: after $HOLD_SECS s without a working agent it ${mode:+only logs that it }powers the machine off. Log: $LOG"
            exit 0
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.05
    done
    # One still alive here is out of --cancel's reach.
    kill -TERM -- "-$pid" 2>/dev/null
    echo "The shutdown watch did not start, see $LOG" >&2
    exit 1
}

# A child that can outlive the watcher must not hold the lock, so each gets the
# descriptor closed. Never on a function call here: that moves the descriptor in
# the watcher itself, and watcher_pid can miss it.
watch() {
    local mode=$1 idle=0 state last="" held="" line
    # The lab the watch was started in can be dropped under it.
    cd "$HOME" || cd /
    # Without these --cancel cannot find the watch or its countdown.
    echo "watching $mode" >"$PHASE_FILE" || exit 1
    echo "$$" >"$PID_FILE" || exit 1
    log "start${mode:+ (dry run)}"
    check 2>"$ERRORS"
    find_stalled
    for line in "${STALLED[@]}"; do log "stalled: $line"; done
    while :; do
        check 2>"$ERRORS"
        if [ "${#WORKING[@]}" -gt 0 ]; then
            idle=0 state="working${UNREADABLE:+, unreadable}"
            held=$(joined "${WORKING[@]}")
        else
            idle=$((idle + 1)) state=idle
        fi
        if [ "$state" != "$last" ]; then
            case "$state" in
                idle) log "idle${held:+, last working: $held}" ;;
                *) log "working: $held" ;;
            esac
            [ -s "$ERRORS" ] && cat "$ERRORS" >>"$LOG"
            last=$state
        fi
        ((idle < HOLD_POLLS)) || break
        sleep "$POLL_SECS" 9>&-
    done
    if [ -n "$mode" ]; then
        log "dry run: would shut down now"
        exit 0
    fi
    # Before the command, so a --cancel that lands between the two still aborts.
    echo pending >"$PHASE_FILE" || { log "cannot record the countdown, the machine stays on"; exit 1; }
    log "shutting down in $DELAY_SECS s"
    if on_wsl; then
        shutdown.exe /s /t "$DELAY_SECS" 9>&- || { log "shutdown.exe failed, the machine stays on"; exit 1; }
        sleep "$DELAY_SECS" 9>&-
    else
        sleep "$DELAY_SECS" 9>&-
        systemctl poweroff 9>&- || { log "systemctl poweroff failed, the machine stays on"; exit 1; }
    fi
}

cancel() {
    local pid phase="" i out
    pid=$(watcher_pid) || { echo "No shutdown watch is running."; exit 0; }
    # The watcher leads its process group, which takes its sleep along.
    kill -TERM -- "-$pid"
    for ((i = 0; i < 100; i++)); do
        watcher_pid >/dev/null || break
        sleep 0.05
    done
    if watcher_pid >/dev/null; then echo "The shutdown watch (pid $pid) does not stop." >&2; exit 1; fi
    read -r phase _ <"$PHASE_FILE"
    log "cancelled"
    if [ "$phase" = pending ] && on_wsl; then
        out=$(shutdown.exe /a 2>&1) || {
            echo "The watch is stopped, but shutdown.exe /a failed, so the PC may still power off: $out" >&2
            exit 1
        }
    fi
    if [ "$phase" = pending ]; then echo "Shutdown aborted, the watch is stopped."; else echo "Shutdown watch stopped."; fi
}

status() {
    local pid
    if pid=$(watcher_pid); then describe "" "$pid"; else echo "No shutdown watch is running."; fi
    check
    if [ "${#WORKING[@]}" -gt 0 ]; then
        echo "Working:"
        printf '  %s\n' "${WORKING[@]}"
    else
        echo "Nothing is working."
    fi
    find_stalled
    if [ "${#STALLED[@]}" -gt 0 ]; then
        echo "Stalled labs, which hold nothing back:"
        printf '  %s\n' "${STALLED[@]}"
    else
        echo "No stalled labs."
    fi
}

case "${1:-}" in
    "") start "" ;;
    --dry-run) start dry ;;
    _watch) watch "${2:-}" ;;
    --cancel) cancel ;;
    --status) status ;;
esac
