#!/usr/bin/env bash
# Run Codex non-interactively on the prompt from stdin, registered in the fork
# registry like a Claude fork: ~/.claude/forks/<run-id>/meta.json is open while
# Codex runs and closed on every exit, its transcript the Codex rollout file, so
# fork-recover.sh lists and pings it. The run's prompt, event log and (without -o)
# final message live in that entry's scratch directory.
#
# Stdout starts with the run id before Codex starts. With --report, a successful
# run follows it with the claims check and the final message. Run failures
# exit non-zero with the reason on stderr.
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run Codex (gpt-6.2-sol) on the prompt from stdin, registered in the fork registry."
    echo "Usage: codex-run.sh [-l LABEL] [-e EFFORT] [-s SANDBOX|bypass] [-C DIR] [-o FILE] [--schema FILE] [--report] [--max-5h N] [--max-week N] [--resume ID | --resume-latest | --fork ID | --fork-latest] < prompt"
    echo
    echo "  -l LABEL         what the run is for (implement, cold-read, review), kept in meta.json"
    echo "  -e EFFORT        reasoning effort; unset leaves Codex's default"
    echo "  -s SANDBOX       read-only | workspace-write | danger-full-access | bypass"
    echo "  -C DIR           working root (default: current directory)"
    echo "  -o FILE          final message (default: the entry's scratch/final.md)"
    echo "  --schema FILE    require a JSON final message under this schema"
    echo "  --report         print the claims check and final message after a successful run"
    echo "  --max-5h N       5-hour usage % from which no run starts (default 93)"
    echo "  --max-week N     weekly usage % that stops the run (default 98)"
    echo "  --resume ID      continue Codex session ID with the prompt as the next turn"
    echo "  --resume-latest  continue the newest closed run with this label and DIR;"
    echo "                   exit 3 when there is none, before any side effect"
    echo "  --fork ID        start a new session with the context of session ID"
    echo "  --fork-latest    fork the same run --resume-latest would select"
    echo
    echo "Exits 75 when Codex can't take the run and nothing ran, for the caller to"
    echo "fall back to Claude: before any side effect when either usage window is at"
    echo "or past its max, or once Codex refuses the first turn over its usage limit"
    echo "or credits. Exits 76 when Codex hits that limit mid-run: the tree may hold"
    echo "its work, for the fallback to continue."
    exit 0
fi

MODEL=gpt-6.2-sol
MAX_5H=93
MAX_WEEK=98
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT="${FORK_REGISTRY_ROOT:-$HOME/.claude/forks}"
SESSIONS="${CODEX_HOME:-$HOME/.codex}/sessions"

die() { echo "codex-run.sh: $1" >&2; exit "${2:-1}"; }

LABEL="" EFFORT="" SANDBOX="" DIR="$PWD" OUTPUT="" SCHEMA=""
MODE="" SESSION="" LATEST=0 REPORT=0
while [ $# -gt 0 ]; do
    case "$1" in
    -l|-e|-s|-C|-o|--schema|--max-5h|--max-week)
        [ $# -ge 2 ] || die "$1 needs a value" 2
        case "$1" in
        -l) LABEL=$2 ;; -e) EFFORT=$2 ;; -s) SANDBOX=$2 ;;
        -C) DIR=$2 ;; -o) OUTPUT=$2 ;;
        --schema) SCHEMA=$2; [ -n "$SCHEMA" ] || die "--schema needs a file" 2 ;;
        --max-5h) MAX_5H=$2 ;; --max-week) MAX_WEEK=$2 ;;
        esac
        shift ;;
    --report) REPORT=1 ;;
    --resume|--resume-latest|--fork|--fork-latest)
        [ -z "$MODE" ] || die "--resume, --resume-latest, --fork and --fork-latest are mutually exclusive" 2
        MODE=${1#--}
        if [[ "$MODE" == *-latest ]]; then
            MODE=${MODE%-latest}
            LATEST=1
        else
            [ -n "${2:-}" ] && [[ "$2" != --* ]] || die "$1 needs a session ID" 2
            SESSION=$2
            shift
        fi ;;
    *) die "unknown argument: $1" 2 ;;
    esac
    shift
done
# A non-integer would fail the -ge test below and read as headroom.
[[ "$MAX_5H" =~ ^[0-9]+$ && "$MAX_WEEK" =~ ^[0-9]+$ ]] || die "--max-5h and --max-week take whole percents" 2

# -s: a symlinked -o is replaced, not its target deleted by the rm below.
[ -z "$OUTPUT" ] || OUTPUT=$(realpath -ms -- "$OUTPUT")
if [ -n "$SCHEMA" ]; then
    [ -f "$SCHEMA" ] || die "no such schema file: $SCHEMA" 2
    SCHEMA=$(realpath -ms -- "$SCHEMA") || die "cannot resolve schema path: $SCHEMA" 2
fi
cd "$DIR" 2>/dev/null || die "no such directory: $DIR" 2
DIR=$PWD

# A lab worktree serves one task, so its newest closed run under a label is that
# task's run. Closed only: an open entry is still going, or died mid-turn. A refused
# run (exit 75) holds no work to continue.
if [ "$LATEST" = 1 ]; then
    # Parsable codex entries only: one broken file would fail a slurp of all, and
    # read as nothing to continue.
    runs=()
    mapfile -t codex < <(grep -l '"agent_type": *"codex"' "$ROOT"/*/meta.json 2>/dev/null)
    for f in "${codex[@]}"; do
        jq -e . "$f" >/dev/null 2>&1 && runs+=("$f")
    done
    [ "${#runs[@]}" -gt 0 ] && SESSION=$(jq -rs --arg l "$LABEL" --arg c "$DIR" '
        [ .[] | select(.agent_type == "codex" and .status == "closed"
                       and (.label // "") == $l and .cwd == $c
                       and (.codex_session_id // "") != ""
                       and (.exit // 0) != 75) ]
        | sort_by(.started // "") | last | .codex_session_id // empty' \
        "${runs[@]}" 2>/dev/null)
    [ -n "$SESSION" ] || die "no closed '$LABEL' run to $MODE in $DIR" 3
fi

command -v codex >/dev/null || die "codex not found" 127

# No snapshot reads as headroom: a fresh install has logged none yet.
if read -r used5 usedweek _ < <("$SCRIPT_DIR/codex-usage.sh" 2>/dev/null) \
    && { [ "$used5" -ge "$MAX_5H" ] || [ "$usedweek" -ge "$MAX_WEEK" ]; }; then
    die "codex near its usage limit (5h $used5%, week $usedweek%)" 75
fi

ID="codex-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
ENTRY="$ROOT/$ID"
SCRATCH="$ENTRY/scratch"
META="$ENTRY/meta.json"
mkdir -p "$SCRATCH" || die "cannot create $ENTRY"
[ -n "$OUTPUT" ] || OUTPUT="$SCRATCH/final.md"
mkdir -p "$(dirname "$OUTPUT")" || die "cannot create $(dirname "$OUTPUT")"
rm -f "$OUTPUT"

# Through a tmp file: a failed jq would otherwise leave a truncated meta.json,
# which lists as neither open nor closed.
meta_set() {
    jq "$@" "$META" >"$META.tmp" 2>/dev/null && mv "$META.tmp" "$META"
}

transcript=""
if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    for t in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/"$CLAUDE_CODE_SESSION_ID".jsonl; do
        [ -f "$t" ] && { transcript=$t; break; }
    done
fi

# pid is this wrapper's, not the Claude session's: fork-recover.sh reads a dead pid
# under an open entry as DEAD, which for a Codex run is exactly a killed wrapper.
jq -n --arg id "$ID" --arg label "$LABEL" --arg sess "${CLAUDE_CODE_SESSION_ID:-}" \
    --arg cwd "$DIR" --arg st "$transcript" --arg out "$OUTPUT" --arg pid "$$" \
    --arg started "$(date -Iseconds)" --arg mode "$MODE" --arg source "$SESSION" \
    '{agent_id: $id, agent_type: "codex", label: $label, session_id: $sess, cwd: $cwd,
      session_transcript: $st, fork_transcript: "", codex_session_id: "",
      output: $out, pid: $pid, started: $started, status: "open"}
      + (if $mode == "fork" then {forked_from: $source} else {} end)' >"$META" \
    || die "cannot write $META"

cpid=""
rc=1
close() {
    # Codex leads its own process group, so the commands it started go with it.
    [ -n "$cpid" ] && { kill -- "-$cpid" 2>/dev/null; wait "$cpid" 2>/dev/null; }
    meta_set --arg ended "$(date -Iseconds)" --argjson rc "$rc" \
        '. + {status: "closed", ended: $ended, exit: $rc}'
}
trap close EXIT
trap 'rc=143; exit 143' TERM
trap 'rc=130; exit 130' INT
trap 'rc=129; exit 129' HUP

echo "$ID"
cat >"$SCRATCH/prompt.md"

args=(-m "$MODEL" --json -o "$OUTPUT")
[ -n "$SCHEMA" ] && args+=(--output-schema "$SCHEMA")
[ -n "$EFFORT" ] && args+=(-c "model_reasoning_effort=\"$EFFORT\"")
if [ "$SANDBOX" = bypass ]; then
    args+=(--dangerously-bypass-approvals-and-sandbox)
elif [ -n "$SANDBOX" ]; then
    if [ -n "$MODE" ]; then args+=(-c "sandbox_mode=\"$SANDBOX\""); else args+=(-s "$SANDBOX"); fi
fi
if [ -n "$MODE" ]; then
    # Resume and fork take the cwd from the process and sandbox mode from config.
    cmd=(codex exec "$MODE" "${args[@]}" "$SESSION" -)
else
    cmd=(codex exec "${args[@]}" -C "$DIR" -)
fi

sid="" rollout=""
[ "$MODE" = resume ] && { sid=$SESSION; meta_set --arg s "$sid" '.codex_session_id = $s'; }
# The first event names the session; the rollout file named after it appears
# once Codex writes its first turn.
discover() {
    if [ -z "$sid" ]; then
        sid=$(jq -nr 'first(inputs | select(.type == "thread.started") | .thread_id // empty)' \
            "$SCRATCH/events.jsonl" 2>/dev/null)
        [ -n "$sid" ] && meta_set --arg s "$sid" '.codex_session_id = $s'
    fi
    if [ -n "$sid" ] && [ -z "$rollout" ]; then
        rollout=$(find "$SESSIONS" -name "rollout-*-$sid.jsonl" -print -quit 2>/dev/null)
        [ -n "$rollout" ] && meta_set --arg r "$rollout" '.fork_transcript = $r'
    fi
}

# A resume appends to the same rollout. Take the byte boundary before launching.
rollout_start=1
if [ "$MODE" = resume ]; then
    discover
    if [ -n "$rollout" ]; then
        if rollout_size=$(stat -c %s -- "$rollout"); then
            rollout_start=$((rollout_size + 1))
        else
            rollout_start=
        fi
    fi
fi

setsid "${cmd[@]}" <"$SCRATCH/prompt.md" >"$SCRATCH/events.jsonl" 2>"$SCRATCH/stderr.log" &
cpid=$!
# Bounded: each try walks the whole sessions tree, and a rollout that never
# appears would otherwise be searched for all run long.
tries=0
while [ -z "$rollout" ] && [ "$tries" -lt 300 ] && kill -0 "$cpid" 2>/dev/null; do
    sleep 1
    tries=$((tries + 1))
    discover
done
wait "$cpid"
rc=$?
cpid=""
discover

if [ "$rc" -ne 0 ]; then
    # A failed turn's reason reaches only the event log, not stderr.
    reason=$(jq -r 'select(.type == "turn.failed") | .error.message // empty' \
        "$SCRATCH/events.jsonl" 2>/dev/null)
    # Out of credits, or past a window the gate's last snapshot hadn't caught up
    # with. Before any item, Codex did nothing for a fallback to build on; past
    # one, the fallback continues what it started.
    if [ -n "$rollout" ] && [ -n "$rollout_start" ] \
        && tail -c "+$rollout_start" -- "$rollout" 2>/dev/null \
            | grep -E '"codex_error_info": *"usage_limit_exceeded"' >/dev/null; then
        if ! grep -qE '"type": *"item\.' "$SCRATCH/events.jsonl" 2>/dev/null; then
            rc=75
            die "codex refused the run over its usage limit, nothing ran: $reason" 75
        fi
        rc=76
        die "codex hit its usage limit mid-run, its work may be in the tree: $reason" 76
    fi
    echo "codex-run.sh: codex exited $rc" >&2
    [ -n "$reason" ] && echo "$reason" >&2
    tail -n 20 "$SCRATCH/stderr.log" >&2
    exit "$rc"
fi
# Codex's bwrap sandbox needs an unprivileged user namespace; where it can't get
# one, every command fails and Codex still exits 0, reporting what it couldn't read.
# Any command that succeeded means the sandbox ran: its output may just quote the error.
if jq -se '[.[] | select(.type == "item.completed" and .item.type == "command_execution") | .item]
        | any((.aggregated_output // "") | contains("No permissions to create a new namespace"))
          and all(.exit_code != 0)' "$SCRATCH/events.jsonl" >/dev/null 2>&1; then
    rc=1
    die "codex sandbox got no user namespace (bwrap), so codex read nothing; see $SCRATCH/events.jsonl"
fi
if [ ! -s "$OUTPUT" ]; then
    rc=1
    die "codex returned no final message"
fi
if [ -n "$SCHEMA" ] && ! jq -es 'length == 1' "$OUTPUT" >/dev/null 2>&1; then
    rc=1
    die "codex returned a final message that is not JSON: $OUTPUT"
fi
if [ "$REPORT" = 1 ]; then
    # Read before printing a report. A sentinel preserves trailing newlines.
    final=$(cat -- "$OUTPUT" && printf '.') || { rc=1; die "cannot print final message: $OUTPUT"; }
    if claims=$("$SCRIPT_DIR/codex-claims.sh" "$ID" 2>&1); then
        printf '%s\n' "$claims"
    else
        printf 'claims check failed: %s\n' "$claims"
    fi
    printf '%s' "${final%.}"
fi
exit 0
