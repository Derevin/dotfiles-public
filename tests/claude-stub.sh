#!/usr/bin/env bash
# Stand-in for `claude` in the lab tests, linked into a test's bin as `claude`.
# A plain launch is only logged. Background sessions are kept in a roster, so
# `agents --json`, `--bg`, `attach`, `respawn` and `stop` agree with each other
# the way the real daemon's do.
#
# CLAUDE_STUB_DIR holds roster.json; the log is CLAUDE_STUB_LOG, else claude.log
# there. One line per call:
#   plain     <CLAUDE_LABEL>|<args>
#   --bg      <settings' CLAUDE_LABEL>|<args less --bg, --name and --settings>
#   other     <verb>|<id>
# Faults: CLAUDE_STUB_AGENTS_FAIL (agents exits 1), CLAUDE_STUB_BG_DIES (--bg
# exits 0 and no session appears), CLAUDE_STUB_STOP_IGNORED (stop leaves it
# running). A row a test marks .stub_kill has its pid's process group killed on
# stop, as the real stop kills its session's shells.
set -uo pipefail

if [[ "${1:-}" == "--help" ]]; then
    echo "Test stand-in for claude: logs launches and keeps a background-session roster."
    echo "Usage: CLAUDE_STUB_DIR=<dir> claude-stub.sh [claude-args...]"
    exit 0
fi

: "${CLAUDE_STUB_DIR:?claude-stub: CLAUDE_STUB_DIR is not set}"
LOG=${CLAUDE_STUB_LOG:-$CLAUDE_STUB_DIR/claude.log}
ROSTER=$CLAUDE_STUB_DIR/roster.json

exec 9>"$CLAUDE_STUB_DIR/roster.lock"
flock 9
[ -s "$ROSTER" ] || echo '[]' > "$ROSTER"

log() { printf '%s\n' "$1" >> "$LOG"; }
update() {
    jq "$@" "$ROSTER" > "$ROSTER.tmp" && mv "$ROSTER.tmp" "$ROSTER"
}
now() {
    local n
    n=$(cat "$CLAUDE_STUB_DIR/clock" 2>/dev/null || echo 0)
    echo $((n + 1)) > "$CLAUDE_STUB_DIR/clock"
    echo $((n + 1))
}
has_row() { jq -e --arg id "$1" 'any(.[]; .id == $id)' "$ROSTER" >/dev/null; }
reopen() {
    update --arg id "$1" --argjson pid $$ --argjson t "$(now)" \
        'map(if .id == $id and .pid == null then .pid = $pid | .startedAt = $t | .status = "idle" | .state = "working" else . end)'
}

case "${1:-}" in
    agents)
        [ -z "${CLAUDE_STUB_AGENTS_FAIL:-}" ] || { echo "claude-stub: agents failed" >&2; exit 1; }
        all=0
        for a in "$@"; do [ "$a" = --all ] && all=1; done
        jq --argjson all "$all" '[.[] | select($all == 1 or .pid != null)]' "$ROSTER"
        ;;
    attach|respawn)
        log "$1|${2:-}"
        has_row "${2:-}" || { echo "No session matching '${2:-}'." >&2; exit 1; }
        reopen "$2"
        ;;
    stop)
        log "stop|${2:-}"
        has_row "${2:-}" || { echo "No session matching '${2:-}'." >&2; exit 1; }
        [ -z "${CLAUDE_STUB_STOP_IGNORED:-}" ] || exit 0
        kill_pid=$(jq -r --arg id "$2" '.[] | select(.id == $id and .stub_kill == true and .pid != null) | .pid' "$ROSTER")
        update --arg id "$2" 'map(if .id == $id then .pid = null | .status = null | .state = "stopped" else . end)'
        [ -z "$kill_pid" ] || kill -TERM -- "-$kill_pid" 2>/dev/null
        echo "stopped $2"
        ;;
    *)
        bg=0 name="" settings="{}" args=()
        while [ $# -gt 0 ]; do
            case "$1" in
                --bg) bg=1 ;;
                --name) name=$2; shift ;;
                --settings) settings=$2; shift ;;
                *) args+=("$1") ;;
            esac
            shift
        done
        if [ "$bg" = 0 ]; then
            log "${CLAUDE_LABEL:-}|${args[*]}"
            exit 0
        fi
        log "$(jq -r '.env.CLAUDE_LABEL // ""' <<<"$settings")|${args[*]}"
        [ -z "${CLAUDE_STUB_BG_DIES:-}" ] || exit 0
        # A resumed conversation goes on in its own session, or in a copy when
        # that one still runs.
        resumed=""
        for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" != --resume ] || resumed=${args[i + 1]}; done
        ! jq -e --arg s "$resumed" 'any(.[]; .sessionId == $s and .pid != null)' "$ROSTER" >/dev/null || resumed=""
        t=$(now)
        id=$(jq -r --arg s "$resumed" '.[] | select(.sessionId == $s) | .id' "$ROSTER")
        [ -n "$id" ] || id=$(printf '%08x' "$((0x5e55100 + t))")
        # Which pane variables reached the launch itself, set or not.
        leaked=""
        for v in TMUX TMUX_PANE LAB_PANE_ID JUST_CALLER_PANE CLAUDE_LABEL; do
            [ -z "${!v+x}" ] || leaked+="$v "
        done
        argv=$(for a in ${args[@]+"${args[@]}"}; do printf '%s' "$a" | jq -Rs .; done | jq -cs .)
        update --arg id "$id" --arg cwd "$PWD" --arg name "$name" --argjson t "$t" \
            --argjson pid $$ --argjson settings "$settings" --arg leaked "${leaked% }" \
            --argjson argv "$argv" --arg resumed "$resumed" \
            'map(select(.id != $id)) + [{id: $id,
                sessionId: (if $resumed != "" then $resumed else $id + "-0000-4000-8000-000000000000" end),
                cwd: $cwd, kind: "background", pid: $pid, startedAt: $t, name: $name,
                status: "idle", state: "working", settings: $settings,
                args: $argv, leaked: $leaked}]'
        echo "backgrounded · $id · $name"
        ;;
esac
