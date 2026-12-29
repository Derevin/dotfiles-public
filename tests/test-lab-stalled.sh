#!/usr/bin/env bash
# Tests tmux/lab-stalled.sh: which labs count as cut off mid-work, and what
# --reopen does to them.
#
# The host labs are worktrees of throwaway repos, one declared in lab.conf and
# one not. A container or a workspace is a directory with a home of its own.
# Claude is the shared stand-in, with its roster, timelines and conversations
# written here.
#
# Usage: test-lab-stalled.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test the listing and reopening of labs whose session was cut off mid-work."
    echo "Usage: test-lab-stalled.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export FIXTURE=$TMP CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh"
export XDG_RUNTIME_DIR="$TMP/run" LAB_CONF="$TMP/lab.conf" LAB_SESSION_WAIT=1
export TEST_HOST_PATH=$PATH
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE LAB_NAME CODER_WORKSPACE_NAME
# The caller's project must not decide where another project's lab is looked for.
export LAB_PROJECT_OVERRIDE=widget
mkdir -p "$TMP"/{bin,box-bin,run}

cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = agents ] && [ -n "${LISTING+x}" ]; then printf '%s' "$LISTING"; exit 0; fi
# Its stdin must not be the script's list of labs.
if [ "$1" = respawn ]; then cat >/dev/null; fi
if [ "$1" = respawn ] && [ "$2" = id-broken ]; then printf 'no such\nconversation\n' >&2; exit 1; fi
exec "$CLAUDE_STUB" "$@"
STUB
stub_chrt "$TMP/bin"
printf '#!/usr/bin/env bash\necho "$*" >> "$FIXTURE/tmux.log"\nexit 1\n' > "$TMP/bin/tmux"

# box <container-or-workspace> <workdir> <cmd...> — run it in there, with what a
# container is sure to have: no jq.
cat > "$TMP/bin/box" <<'STUB'
#!/usr/bin/env bash
export HOME="$BOXES/$1" PATH="$FIXTURE/box-bin" CLAUDE_STUB_DIR="$BOXES/$1"
[ ! -e "$HOME/broken" ] || { printf 'connection\nlost\n' >&2; exit 255; }
[ ! -e "$HOME/hangs" ] || exec "$FIXTURE/box-bin/sleep" 30
cd "$2" && shift 2 && exec "$@"
STUB
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$BOXES/docker.log"
[ ! -e "$BOXES/docker-down" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
name=${*: -1}
case "$1 $2" in
    "ps -a") cd "$BOXES" && for state in */state; do
        [ ! -f "$state" ] || echo "${state%/state} $(cat "$state")"
    done ;;
    "container inspect") cat "$BOXES/$name/started" ;;
    "start "*)
        [ ! -e "$BOXES/$name/no-start" ] || { echo "port is taken" >&2; exit 1; }
        # Its roster lives and dies with the running container.
        [ "$(cat "$BOXES/$name/state")" = running ] || rm -f "$BOXES/$name/roster.json"
        [ ! -e "$BOXES/$name/on-start" ] || cp "$BOXES/$name/on-start" "$BOXES/$name/roster.json"
        echo running > "$BOXES/$name/state" ;;
    "exec "*)
        shift
        while [[ $1 == -* ]]; do
            case "$1" in -e) shift 2 ;; -w) workdir=$2; shift 2 ;; *) shift ;; esac
        done
        [ "$(cat "$BOXES/$1/state")" = running ] || { echo "container $1 is not running" >&2; exit 1; }
        exec box "$1" "$workdir" "${@:2}" ;;
    *) exit 1 ;;
esac
STUB
cat > "$TMP/bin/coder" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$BOXES/coder-down" ] || { echo "You are not logged in" >&2; exit 1; }
[ "$*" = "list --output json" ] && cat "$BOXES/workspaces.json"
STUB
# lab-run's ControlMaster is already up.
cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != -O ] || exit 0
while [[ $1 == -* ]]; do case "$1" in -o) shift 2 ;; *) shift ;; esac; done
name=${1%.coder} cmd=${*: -1}
echo "$name" >> "$BOXES/ssh.log"
exec box "$name" / bash -c "${cmd/cd \/workspace/cd \"$BOXES\/$name\/workspace\"}"
STUB
cat > "$TMP/box-bin/claude" <<'STUB'
#!/usr/bin/env bash
PATH=$TEST_HOST_PATH exec "$CLAUDE_STUB" "$@"
STUB
printf '#!/usr/bin/env bash\n[ ! -e "$HOME/no-mounts" ]\n' > "$TMP/box-bin/mountpoint"
chmod +x "$TMP/bin/"* "$TMP/box-bin/"*
for cmd in bash cat env grep sleep tail tr; do ln -s "$(command -v "$cmd")" "$TMP/box-bin/$cmd"; done

for repo in Widget gadget; do
    git init -q "$TMP/$repo"
    git -C "$TMP/$repo" -c user.email=t@t -c user.name=T commit -q --allow-empty -m init
done
cat > "$LAB_CONF" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/Widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
CONF

# --- fixtures -----------------------------------------------------------------

at() { date -u -d "2026-12-26 $1" "+${2:-%s000}"; }
LAB_BOOT_SECS=$(at 10:00 %s)
export LAB_BOOT_SECS

# reset — a Claude home, containers and workspaces of its own for the next case.
# The worktrees stay.
CASE=0
reset() {
    CASE=$((CASE + 1))
    ROWS=()
    export HOME="$TMP/home$CASE" CLAUDE_STUB_DIR="$TMP/claude$CASE" BOXES="$TMP/boxes$CASE"
    mkdir -p "$HOME/.claude/projects" "$CLAUDE_STUB_DIR" "$BOXES"
    : > "$CLAUDE_STUB_DIR/claude.log"
    : > "$BOXES/docker.log"
    echo '[]' > "$BOXES/workspaces.json"
}
# lab <dir name> — its worktree, made on first use.
lab() {
    [ -d "$TMP/$1" ] || git -C "$TMP/${1%%-*}" worktree add -q --detach "$TMP/$1"
}
# row <dir name> <session> <pid|null> <status> <state> <started> [kind] — one session.
row() {
    ROWS+=("$(jq -cn --arg cwd "$TMP/$1" --arg s "$2" --argjson pid "$3" --arg status "$4" \
        --arg state "$5" --argjson t "$(at "$6")" --arg kind "${7:-background}" \
        '{id: "id-\($s)", sessionId: "sid-\($s)", name: "name-\($s)", cwd: $cwd, kind: $kind,
          pid: $pid, status: (if $status == "" then null else $status end), state: $state, startedAt: $t}')")
}
dead() { lab "$1"; row "$1" "$2" null "" "${3:-failed}" "${4:-08:00}"; }
live() { lab "$1"; row "$1" "$2" 1 "$3" "$4" "$5"; }
# turn <session> <time> <state> — one more line in its timeline.
turn() {
    mkdir -p "$HOME/.claude/jobs/id-$1"
    jq -cn --arg at "$(at "$2" %FT%T.250Z)" --arg s "$3" '{at: $at, state: $s, text: "x"}' \
        >> "$HOME/.claude/jobs/id-$1/timeline.jsonl"
}
detail() { jq -n --arg d "$2" '{detail: $d}' > "$HOME/.claude/jobs/id-$1/state.json"; }
transcript() {
    local dir="$HOME/.claude/projects/${TMP//[^a-zA-Z0-9]/-}-$1"
    mkdir -p "$dir"
    echo '{}' > "$dir/$2.jsonl"
}
# talk <cwd> <session> <entry...> — write a conversation. The entries:
#   prompt, tool, end        a user prompt, a tool call, the end of the turn
#   sent:<id> agent:<id>     a tool result: a command or an agent in the background
#   slow:<id>                the same for a command that ran into its timeout
#   done:<id> queued:<id>    its report, at rest and in the middle of a turn
#   esc declined takenback   the user stops the turn, declines its tool call, or
#                            stops it before the first word of an answer
#   other names              see below
talk() {
    local dir="$HOME/.claude/projects/${1//[^a-zA-Z0-9]/-}" sid=$2 e
    mkdir -p "$dir"
    shift 2
    for e in "$@"; do
        [ "$e" != nul ] || { head -c 64 /dev/zero; continue; }
        jq -cn --arg e "${e%%:*}" --arg id "toolu_${e#*:}" --arg sid "$sid" '
            def user($c): {type: "user", message: {role: "user", content: $c}};
            def result($text): user([{type: "tool_result", tool_use_id: $id, content: $text}]);
            def report: "<task-notification>\n<task-id>x</task-id>\n<tool-use-id>\($id)</tool-use-id>\n</task-notification>";
            {isSidechain: false, entrypoint: "cli", sessionId: $sid, promptId: "p"} + (
            if $e == "prompt" then user("do it") + {origin: {kind: "human"}}
            elif $e == "typed" then {type: "attachment", attachment: {type: "queued_command", prompt: "do it", origin: {kind: "human"}}}
            elif $e == "quoting" then user("[Request interrupted by user] is what it says, do it") + {origin: {kind: "human"}}
            elif $e == "esc" then user([{type: "text", text: "[Request interrupted by user for tool use]"}])
                + {rowSource: "harness", interruptedMessageId: "msg_1"}
            elif $e == "declined" then user([{type: "text", text: "[Request interrupted by user for tool use]"}]) + {rowSource: "harness"}
            elif $e == "takenback" then {type: "last-prompt", leafUuid: null, explicit: true, rewound: true, cutUuid: "u"}
            elif $e == "peer" then user("Another Claude session sent a message") + {isMeta: true, origin: {kind: "peer"}}
            elif $e == "unanswered" then {type: "assistant", message: {model: "<synthetic>", stop_reason: "stop_sequence", content: [{type: "text", text: "No response requested."}]}}
            elif $e == "tool" then {type: "assistant", message: {stop_reason: "tool_use", content: [{type: "tool_use", id: $id}]}}
            elif $e == "end" then {type: "assistant", message: {stop_reason: "end_turn", content: [{type: "text", text: "ok"}]}}
            elif $e == "sent" then result("Command running in background with ID: b1. Output is being written to: /x")
            elif $e == "agent" then result([{type: "text", text: "Async agent launched successfully. (internal)"}])
            elif $e == "slow" then result("Command did not complete within its 600s timeout and was moved to the background (ID: b1)")
                + {toolUseResult: {backgroundTaskId: "b1"}}
            elif $e == "quote" then result("notes.md: Command running in background with ID: b1")
            elif $e == "done" then user(report) + {origin: {kind: "task-notification"}}
            elif $e == "recorded" then user(report) + {origin: {kind: "task-notification"}, queueTranscriptOnly: true}
            elif $e == "reminder" then user("<system-reminder>x</system-reminder>") + {isMeta: true, queueTranscriptOnly: true}
            elif $e == "queued" then {type: "attachment", attachment: {type: "queued_command", prompt: report}}
            elif $e == "side" then user("sub") + {isSidechain: true}
            elif $e == "caveat" then user("<local-command-caveat>x</local-command-caveat>") + {isMeta: true, promptId: "q"}
            elif $e == "command" then user("/model") + {promptId: "q"}
            elif $e == "clear" then user("<command-name>/clear</command-name>") + {promptId: null}
            elif $e == "clear-caveat" then user("<local-command-caveat>x</local-command-caveat>") + {isMeta: true, promptId: null}
            elif $e == "summary" then user("This session is being continued") + {isCompactSummary: true}
            elif $e == "system" then {type: "system", subtype: "turn_duration"}
            elif $e == "headless" then user("do it") + {entrypoint: "sdk-cli"}
            else error("no such entry: " + $e) end)'
    done > "$dir/$sid.jsonl"
}
roster() { printf '%s\n' "${ROWS[@]}" | jq -s . > "$CLAUDE_STUB_DIR/roster.json"; }
# stalled [arg...] — run the script; sets OUT, ERR and RC.
stalled() {
    OUT=$(lab-stalled.sh "$@" 2>"$TMP/err"); RC=$?
    ERR=$(cat "$TMP/err")
}
line() { local IFS=$'\t'; echo "$*"; }
of() { grep "$(printf '\t')$1$(printf '\t')" <<<"$OUT"; }

# --- listing ------------------------------------------------------------------

reset
stalled
ok "no session at all: nothing to list" "$RC|$OUT|$ERR" "0||"

reset
dead Widget-hlab-001-died died
turn died 08:30 blocked; turn died 09:00 working
detail died $'local CI\trunning;\nlessons learned next'
roster
stalled
ok "died: every field, the detail on one line" "$RC|$OUT|$ERR" \
    "0|$(line died Widget-hlab-001-died name-died id-died - 'local CI running; lessons learned next')|"

reset
dead Widget-hlab-001-died prompted; turn prompted 08:30 blocked; turn prompted 09:00 running
dead Widget-hlab-002-reaped reaped working
dead Widget-hlab-003-reaped-on-record recorded working; turn recorded 09:00 working
dead Widget-hlab-004-waited waited; turn waited 08:30 working; turn waited 09:00 blocked
dead Widget-hlab-005-finished finished; turn finished 08:30 working; turn finished 09:00 "done"
dead Widget-hlab-006-stopped stopped stopped; turn stopped 09:00 working
dead Widget-hlab-007-done over "done"; turn over 09:00 working
dead Widget-hlab-008-no-timeline bare
dead Widget-hlab-009-torn torn; turn torn 09:00 working
head -c 64 /dev/zero >> "$HOME/.claude/jobs/id-torn/timeline.jsonl"
dead Widget-hlab-010-newer older; turn older 08:30 working
dead Widget-hlab-010-newer newer "done" 09:00
dead Widget-hlab-011-pane behind; turn behind 09:00 working
row Widget-hlab-011-pane pane 1 idle working 11:00 interactive
dead Widget-dlab-012-docker docker; turn docker 09:00 working
dead Widget main; turn main 09:00 working
dead gadget-hlab-001-died other; turn other 09:00 working
row Widget-hlab-013-dropped dropped null "" failed 08:00; turn dropped 09:00 working
roster
stalled
ok "dead sessions: which are listed, and as what" "$(cut -f1,2 <<<"$OUT")" "$(
    line died Widget-hlab-001-died
    line died Widget-hlab-002-reaped
    line died Widget-hlab-003-reaped-on-record
    line unknown Widget-hlab-008-no-timeline
    line unknown Widget-hlab-009-torn
    line died Widget-hlab-011-pane
    line died gadget-hlab-001-died)"
ok "a pane's own Claude does not stand in for the lab session" "$(of Widget-hlab-011-pane | cut -f4)" id-behind

reset
live Widget-hlab-001-reopened reopened idle working 10:05; turn reopened 09:00 working
live Widget-hlab-002-row-says-blocked blocked idle blocked 10:05; turn blocked 09:00 working
live Widget-hlab-003-waiting waiting idle blocked 10:05; turn waiting 09:00 blocked
live Widget-hlab-004-continued continued idle working 10:05; turn continued 09:00 working; turn continued 10:06 working
live Widget-hlab-005-updated updated idle working 11:00; turn updated 10:30 working
live Widget-hlab-006-older-start started idle working 08:00; turn started 09:00 working
live Widget-hlab-007-no-timeline bare idle working 10:05
live Widget-hlab-008-busy busy busy working 10:05; turn busy 09:00 working
live Widget-hlab-009-asks asks waiting blocked 10:05; turn asks 09:00 working
live Widget-hlab-010-two first idle working 10:05; turn first 09:00 working
live Widget-hlab-010-two second idle working 10:10; turn second 10:20 working
live Widget-hlab-011-newest-busy quiet idle working 10:05; turn quiet 09:00 working
live Widget-hlab-011-newest-busy moving busy working 10:10; turn moving 10:20 working
live Widget-hlab-012-old-dead alive idle blocked 10:05; turn alive 10:20 blocked
dead Widget-hlab-012-old-dead gone; turn gone 09:00 working
roster
stalled
ok "live sessions: which are listed, and as what" "$(cut -f1-4 <<<"$OUT")" "$(
    line reopened Widget-hlab-001-reopened name-reopened id-reopened
    line reopened Widget-hlab-002-row-says-blocked name-blocked id-blocked
    line idle Widget-hlab-004-continued name-continued id-continued
    line idle Widget-hlab-005-updated name-updated id-updated
    line idle Widget-hlab-006-older-start name-started id-started
    line idle Widget-hlab-007-no-timeline name-bare id-bare
    line idle Widget-hlab-010-two name-second id-second)"
ok "listing reopens nothing" "$(cat "$CLAUDE_STUB_DIR/claude.log")" ""

reset
live Widget-hlab-001-reopened reopened idle working 10:05
turn reopened 09:00 working
sed -i 's/"at":"2026-/"at":"2001-/' "$HOME/.claude/jobs/id-reopened/timeline.jsonl"
roster
LAB_BOOT_SECS="" stalled
ok "the boot time is the kernel's unless set" "$(cut -f1 <<<"$OUT")" reopened

reset
dead Widget-hlab-001-died died; turn died 09:00 working
live Widget-hlab-001-reopened reopened idle working 10:05; turn reopened 09:00 working
sed -i 's/Z"/+00:00"/' "$HOME"/.claude/jobs/id-{died,reopened}/timeline.jsonl
roster
stalled
ok "a time in another format drops no lab" "$(cut -f1,2 <<<"$OUT")" "$(
    line died Widget-hlab-001-died
    line idle Widget-hlab-001-reopened)"

# The user stopped the turn, so the lab waits for them, whatever its session reads.
reset
halted() { "$1" "Widget-hlab-$2" "$3" "${@:4}"; turn "$3" 09:00 working; }
said() { talk "$TMP/Widget-hlab-$1" "sid-$2" "${@:3}"; }
halted dead 001-died died; said 001-died died prompt tool esc
halted live 002-reopened reopened idle working 10:05; said 002-reopened reopened prompt tool esc
halted live 003-idle idle idle working 08:00; said 003-idle idle prompt tool esc
dead Widget-hlab-004-no-timeline bare; said 004-no-timeline bare prompt tool esc
halted dead 005-declined declined; said 005-declined declined prompt tool declined
halted dead 006-taken-back takenback; said 006-taken-back takenback prompt end prompt takenback
halted dead 007-background background; said 007-background background prompt sent:a tool esc
halted dead 008-reported reported; said 008-reported reported prompt sent:a esc done:a reminder tool
halted dead 009-reopened-since since; said 009-reopened-since since prompt tool esc unanswered
halted dead 010-messaged messaged; said 010-messaged messaged prompt tool esc peer tool
halted dead 011-cleared cleared; said 011-cleared cleared prompt tool; said 011-cleared after prompt tool esc
jq -n '{resumeSessionId: "sid-after"}' > "$HOME/.claude/jobs/id-cleared/state.json"
halted dead 012-prompted-since again; said 012-prompted-since again prompt tool esc prompt tool
halted dead 013-typed-since typed; said 013-typed-since typed prompt sent:a esc done:a tool typed tool
halted live 014-prompted-and-reopened anew idle working 10:05; said 014-prompted-and-reopened anew prompt esc prompt tool
halted dead 015-quoted quoted; said 015-quoted quoted prompt end quoting tool
halted dead 016-cleared-since restarted; said 016-cleared-since restarted prompt tool esc; said 016-cleared-since anew-2 prompt tool
jq -n '{resumeSessionId: "sid-anew-2"}' > "$HOME/.claude/jobs/id-restarted/state.json"
halted dead 017-another another; said 017-another another prompt tool; said 017-another later prompt tool esc
halted dead 018-no-conversation gone
halted dead 019-torn torn; said 019-torn torn nul
halted dead 020-unreadable locked; said 020-unreadable locked prompt tool
chmod 000 "$HOME"/.claude/projects/*020-unreadable/sid-locked.jsonl
roster
stalled
ok "stopped by the user: not listed until they prompt again" "$RC|$ERR|$(cut -f1,2 <<<"$OUT")" "0||$(
    line died Widget-hlab-012-prompted-since
    line died Widget-hlab-013-typed-since
    line reopened Widget-hlab-014-prompted-and-reopened
    line died Widget-hlab-015-quoted
    line died Widget-hlab-016-cleared-since
    line died Widget-hlab-017-another
    line died Widget-hlab-018-no-conversation
    line died Widget-hlab-019-torn
    line died Widget-hlab-020-unreadable)"

reset
halted dead 001-died died; said 001-died died prompt tool esc
halted dead 012-prompted-since again; said 012-prompted-since again prompt tool esc prompt tool
roster
stalled --reopen
ok "stopped by the user: not reopened" "$RC|$ERR|$(cat "$CLAUDE_STUB_DIR/claude.log")" "0||respawn|id-again"

# --- reopening ----------------------------------------------------------------

reset
dead Widget-hlab-001-same one; turn one 09:00 working; detail one "local CI running"
dead gadget-hlab-001-same two; turn two 09:00 working
dead Widget-hlab-002-broken broken; turn broken 09:00 working
dead Widget-hlab-003-no-transcript lost; turn lost 09:00 working
dead Widget-hlab-004-unknown unknown
live Widget-hlab-005-reopened reopened idle working 10:05; turn reopened 09:00 working
live Widget-hlab-006-idle idle idle working 10:05; turn idle 10:20 working
transcript Widget-hlab-001-same sid-one
transcript gadget-hlab-001-same sid-two
transcript Widget-hlab-002-broken sid-broken
transcript Widget-hlab-003-no-transcript sid-older
transcript Widget-hlab-004-unknown sid-unknown
roster
running() { jq -r --arg cwd "$TMP/$1" '.[] | select(.cwd == $cwd and .pid != null) | .id' "$CLAUDE_STUB_DIR/roster.json"; }
untouched() { jq -c 'map(select(.name | IN("name-unknown", "name-reopened", "name-idle")))' "$CLAUDE_STUB_DIR/roster.json"; }
before=$(untouched)
stalled --reopen
ok "reopen: each line names the session now running" "$OUT" "$(
    line died Widget-hlab-001-same name-one id-one - 'local CI running'
    line unknown Widget-hlab-004-unknown name-unknown id-unknown - ''
    line reopened Widget-hlab-005-reopened name-reopened id-reopened - ''
    line idle Widget-hlab-006-idle name-idle id-idle - ''
    line died gadget-hlab-001-same name-two id-two - '')"
ok "reopen: the sessions run" "$(running Widget-hlab-001-same) $(running gadget-hlab-001-same)" "id-one id-two"
ok "reopen: a failure is one stderr line, after which the rest still run" "$RC|$ERR" \
    "1|Widget-hlab-002-broken: lab: cannot reopen Claude session id-broken: no such conversation
Widget-hlab-003-no-transcript: lab: its conversation is gone"
ok "reopen: a lab whose conversation is gone goes on with no other one" \
    "$(running Widget-hlab-003-no-transcript)|$(grep -c -- --continue "$CLAUDE_STUB_DIR/claude.log")" "|0"
ok "reopen: no other kind is touched" "$(untouched)" "$before"
ok "reopen: opens no pane" "$(cat "$TMP/tmux.log" 2>/dev/null)" ""

reset
dead Widget-hlab-001-same one; turn one 09:00 working
transcript Widget-hlab-001-same sid-one
roster
printf '%s\n' '{"env":{"CLAUDE_CODE_SHELL_PREFIX":"idle-run.sh"}}' > "$HOME/.claude/settings.json"
# A PATH without an installed idle-run.sh, whatever this machine has.
PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:/usr/bin:/bin" stalled --reopen
ok "host reopen leaves prefix installation to the host installer" "$RC|$(cut -f4 <<<"$OUT")|$ERR" "0|id-one|"

reset
dead Widget-hlab-001-same one; turn one 09:00 working
transcript Widget-hlab-001-same sid-one
roster
TEST_POLICY=SCHED_IDLE stalled --reopen
ok "idle-class host reopen refuses to start Claude and shows the rerun" \
    "$RC|$OUT|$ERR|$(cat "$CLAUDE_STUB_DIR/claude.log")" \
    '1||Widget-hlab-001-same: lab: starting a Claude daemon here would make it idle-class. Rerun the whole command as IDLE_RUN=0 <command>.|'

reset
dead Widget-hlab-001-same one; turn one 09:00 working
roster
stalled --reopen
ok "reopen: with no conversation left it fails, and starts no blank session" \
    "$RC|$OUT|$ERR|$(cat "$CLAUDE_STUB_DIR/claude.log")" "1||Widget-hlab-001-same: lab: its conversation is gone|"

# --- docker and Coder ---------------------------------------------------------

PROMPT_END="and your background work died with it, so check first what survived. If you were waiting for my OK, keep waiting."
DOCKER_PROMPT="continue
The PC was switched off $PROMPT_END"
CODER_PROMPT="continue
Your session was cut off $PROMPT_END"

# box <container> <state> [started] — a container, with its lab's worktree. It
# shares the host's conversations.
box() {
    mkdir -p "$BOXES/$1/.claude" "$TMP/Widget-${1#widget-}"
    ln -sfn "$HOME/.claude/projects" "$BOXES/$1/.claude/projects"
    echo "$2" > "$BOXES/$1/state"
    at "${3:-10:30}" %FT%T.123456789Z > "$BOXES/$1/started"
}
# workspace <name> <status> [started]
workspace() {
    mkdir -p "$BOXES/$1/workspace"
    jq --arg n "$1" --arg s "$2" --arg t "$(at "${3:-10:30}" %FT%T.123456Z)" \
        '. + [{name: $n, latest_build: {status: $s, created_at: $t}}]' "$BOXES/workspaces.json" > "$BOXES/w.json"
    mv "$BOXES/w.json" "$BOXES/workspaces.json"
}
# into <container-or-workspace> <cmd...> — a fixture command for in there.
into() { local HOME="$BOXES/$1"; "${@:2}"; }
box_roster() { printf '%s\n' "${ROWS[@]}" | jq -s . > "$BOXES/$1/roster.json"; ROWS=(); }
box_sessions() { jq -c "$2" "$BOXES/$1/roster.json"; }

# stopped <lab> <entry...> — a container that is not running, and what was said in it.
stopped() { box "widget-$1" exited; talk "$TMP/Widget-$1" "sid-${1:5:3}" "${@:2}"; }

reset
stopped dlab-001-cut prompt tool
stopped dlab-002-result prompt tool sent:a
stopped dlab-003-ended prompt tool sent:a done:a end system
stopped dlab-004-no-report prompt tool sent:a end system
stopped dlab-005-agent prompt sent:a done:a agent:b end
stopped dlab-006-slow prompt slow:a end
stopped dlab-007-reported-in-turn prompt sent:a tool queued:a end
stopped dlab-008-moved-on prompt sent:a end prompt end
stopped dlab-009-report-unread prompt sent:a end done:a
stopped dlab-010-torn-end prompt end nul
stopped dlab-011-torn-cut prompt tool nul
stopped dlab-012-nothing-left nul
stopped dlab-013-command prompt end caveat command
stopped dlab-014-side prompt end side
stopped dlab-015-quote prompt quote end
stopped dlab-016-asked prompt
box widget-dlab-017-never-used exited
stopped dlab-018-newer prompt end
for older in a-sorts-first z-sorts-last; do
    talk "$TMP/Widget-dlab-018-newer" "$older" prompt tool
    touch -d '1 hour ago' "$HOME"/.claude/projects/*dlab-018-newer/"$older.jsonl"
done
stopped dlab-019-headless prompt end
talk "$TMP/Widget-dlab-019-headless" sid-headless headless tool
touch -d '1 hour ago' "$HOME"/.claude/projects/*dlab-019-headless/sid-019.jsonl
stopped dlab-020-no-worktree prompt tool
mv "$TMP/Widget-dlab-020-no-worktree" "$TMP/moved"
stopped dlab-021-compacted prompt end summary caveat command
stopped dlab-024-reported-for-the-record prompt agent:a end reminder recorded:a
stopped dlab-023-cleared clear-caveat clear system
stopped dlab-022-compacted-in-turn prompt sent:a summary end
stopped dlab-025-stopped-by-user prompt tool esc
stopped dlab-026-stopped-with-work-out prompt sent:a tool esc
stopped dlab-027-stopped-then-reopened prompt tool esc unanswered
stopped dlab-028-taken-back prompt takenback
stopped dlab-029-prompted-since prompt tool esc prompt tool
stopped dlab-030-quoted prompt sent:a end quoting end
stopped dlab-031-quoted-cut prompt end quoting tool
for other in postgres widget-dwt1 widget-notalab other-dlab-001-cut; do box "$other" exited; done
stalled
ok "stopped containers: which are listed, and as what" "$RC|$ERR|$(cut -f1-4,6 <<<"$OUT")" "0||$(
    forgotten() { line "$1" "Widget-$2" "Widget-$2" - "${3:-}"; }
    forgotten died dlab-001-cut
    forgotten died dlab-002-result
    forgotten died dlab-004-no-report 'its background work never reported back'
    forgotten died dlab-005-agent 'its background work never reported back'
    forgotten died dlab-006-slow 'its background work never reported back'
    forgotten died dlab-009-report-unread
    forgotten died dlab-011-torn-cut
    forgotten unknown dlab-012-nothing-left
    forgotten died dlab-016-asked
    forgotten died dlab-022-compacted-in-turn 'its background work never reported back'
    forgotten died dlab-029-prompted-since
    forgotten died dlab-031-quoted-cut)"
ok "listing starts no container" "$(grep -vc '^ps ' "$BOXES/docker.log")" 0

# The PC came up at 10:00, the containers at 10:30.
reset
box widget-dlab-001-died running
row Widget-dlab-001-died died null "" failed 10:31
into widget-dlab-001-died turn died 10:40 working
into widget-dlab-001-died detail died "local CI running"
box_roster widget-dlab-001-died
box widget-dlab-002-reopened running
row Widget-dlab-002-reopened reopened 1 idle working 10:35
into widget-dlab-002-reopened turn reopened 10:15 working
box_roster widget-dlab-002-reopened
box widget-dlab-003-idle running
row Widget-dlab-003-idle idle 1 idle working 10:50
into widget-dlab-003-idle turn idle 10:45 working
box_roster widget-dlab-003-idle
box widget-dlab-004-busy running
row Widget-dlab-004-busy busy 1 busy working 10:35
box_roster widget-dlab-004-busy
talk "$TMP/Widget-dlab-004-busy" sid-busy prompt tool
box widget-dlab-005-waited running
row Widget-dlab-005-waited waited null "" failed 10:35
into widget-dlab-005-waited turn waited 10:40 blocked
box_roster widget-dlab-005-waited
talk "$TMP/Widget-dlab-005-waited" sid-waited prompt tool
box widget-dlab-006-restarted running
talk "$TMP/Widget-dlab-006-restarted" sid-restarted prompt tool
box widget-dlab-007-pane running
row Widget-dlab-007-pane pane 1 busy working 10:35 interactive
box_roster widget-dlab-007-pane
talk "$TMP/Widget-dlab-007-pane" sid-pane prompt tool
box widget-dlab-008-stopped-by-user running
row Widget-dlab-008-stopped-by-user halted null "" failed 10:31
into widget-dlab-008-stopped-by-user turn halted 10:40 working
box_roster widget-dlab-008-stopped-by-user
talk "$TMP/Widget-dlab-008-stopped-by-user" sid-halted prompt tool esc
box widget-dlab-009-stopped-and-idle running
row Widget-dlab-009-stopped-and-idle resting 1 idle working 10:35
into widget-dlab-009-stopped-and-idle turn resting 10:15 working
box_roster widget-dlab-009-stopped-and-idle
talk "$TMP/Widget-dlab-009-stopped-and-idle" sid-resting prompt tool esc
box widget-dlab-010-prompted-since running
row Widget-dlab-010-prompted-since anew null "" failed 10:31
into widget-dlab-010-prompted-since turn anew 10:40 working
box_roster widget-dlab-010-prompted-since
talk "$TMP/Widget-dlab-010-prompted-since" sid-anew prompt tool esc prompt tool
stalled
ok "running containers: by their own roster, timeline and start, else by the conversation" "$RC|$ERR|$OUT" "0||$(
    line died Widget-dlab-001-died name-died id-died - 'local CI running'
    line reopened Widget-dlab-002-reopened name-reopened id-reopened - ''
    line idle Widget-dlab-003-idle name-idle id-idle - ''
    line died Widget-dlab-006-restarted Widget-dlab-006-restarted - - ''
    line died Widget-dlab-010-prompted-since name-anew id-anew - '')"

reset
workspace widget-clab-001-died running
row "boxes$CASE/widget-clab-001-died/workspace" died null "" failed 10:31
into widget-clab-001-died turn died 10:40 working
into widget-clab-001-died talk "$BOXES/widget-clab-001-died/workspace" sid-died prompt end
box_roster widget-clab-001-died
workspace widget-clab-002-reopened running
row "boxes$CASE/widget-clab-002-reopened/workspace" reopened 1 idle working 10:35
into widget-clab-002-reopened turn reopened 10:15 working
into widget-clab-002-reopened talk "$BOXES/widget-clab-002-reopened/workspace" sid-reopened prompt end
box_roster widget-clab-002-reopened
workspace widget-clab-003-forgotten running
into widget-clab-003-forgotten talk "$BOXES/widget-clab-003-forgotten/workspace" sid-forgotten prompt tool
workspace widget-clab-004-ended running
into widget-clab-004-ended talk "$BOXES/widget-clab-004-ended/workspace" sid-ended prompt end
workspace widget-clab-006-stopped-by-user running
row "boxes$CASE/widget-clab-006-stopped-by-user/workspace" halted null "" failed 10:31
into widget-clab-006-stopped-by-user turn halted 10:40 working
into widget-clab-006-stopped-by-user talk "$BOXES/widget-clab-006-stopped-by-user/workspace" sid-halted prompt tool esc
box_roster widget-clab-006-stopped-by-user
workspace widget-clab-007-stopped-and-forgotten running
into widget-clab-007-stopped-and-forgotten talk "$BOXES/widget-clab-007-stopped-and-forgotten/workspace" sid-over prompt tool esc
workspace widget-clab-005-off stopped
workspace somebody-elses running
stalled
ok "workspaces: the running ones by the same rules, the others named as not checked" "$RC|$ERR|$OUT" "0||$(
    line died Widget-clab-001-died name-died id-died - ''
    line reopened Widget-clab-002-reopened name-reopened id-reopened - ''
    line died Widget-clab-003-forgotten Widget-clab-003-forgotten - - ''
    line unchecked Widget-clab-005-off - - - 'its workspace is stopped')"
TEST_POLICY=SCHED_IDLE stalled --reopen
ok "a workspace that is not running, or no lab's, is never connected to" \
    "$(grep -c 'clab-005\|somebody' "$BOXES/ssh.log")" 0
ok "Coder: each stalled lab is told as part of the reopen" "$RC|$ERR|$(cut -f1,2,5 <<<"$OUT")" "0||$(
    line died Widget-clab-001-died told
    line reopened Widget-clab-002-reopened told
    line died Widget-clab-003-forgotten told
    line unchecked Widget-clab-005-off -)"
ok "Coder: a known session goes on under its own id, with the lab's name and label" \
    "$(box_sessions widget-clab-001-died '.[] | [.id, .name, .settings.env.CLAUDE_LABEL, .args]')" \
    "$(jq -cn --arg p "$CODER_PROMPT" '["id-died", "Widget-clab-001-died", "clab-001", ["--effort", "medium", "--resume", "sid-died", $p]]')"
ok "Coder: a forgotten session goes on in a copy of its conversation" \
    "$(box_sessions widget-clab-003-forgotten '.[] | [.name, .settings.env.CLAUDE_LABEL, .args]')" \
    "$(jq -cn --arg p "$CODER_PROMPT" '["Widget-clab-003-forgotten", "clab-003", ["--effort", "medium", "--continue", $p]]')"

# --- reopening docker labs ----------------------------------------------------

reset
stopped dlab-001-cut prompt tool
echo high > "$HOME/.claude/projects/${TMP//[^a-zA-Z0-9]/-}-Widget-dlab-001-cut/.effort"
stopped dlab-002-ended prompt end
stopped dlab-003-unknown nul
box widget-dlab-004-died running
row Widget-dlab-004-died died null "" failed 10:31
into widget-dlab-004-died turn died 10:40 working
box_roster widget-dlab-004-died
talk "$TMP/Widget-dlab-004-died" sid-died prompt tool
box widget-dlab-005-reopened running
row Widget-dlab-005-reopened reopened 1 idle working 10:35
into widget-dlab-005-reopened turn reopened 10:15 working
box_roster widget-dlab-005-reopened
talk "$TMP/Widget-dlab-005-reopened" sid-reopened prompt tool
box widget-dlab-006-idle running
row Widget-dlab-006-idle idle 1 idle working 10:50
box_roster widget-dlab-006-idle
dead Widget-hlab-001-same one; turn one 09:00 working
transcript Widget-hlab-001-same sid-one
roster
TMUX_PANE=%1 stalled --reopen
copy=$(jq -r '.[].id' "$BOXES/widget-dlab-001-cut/roster.json")
ok "docker: each line names the session that runs, and whether it was told" "$RC|$ERR|$OUT" "0||$(
    line died Widget-hlab-001-same name-one id-one - ''
    line died Widget-dlab-001-cut Widget-dlab-001-cut "$copy" told ''
    line unknown Widget-dlab-003-unknown Widget-dlab-003-unknown - - ''
    line died Widget-dlab-004-died Widget-dlab-004-died id-died told ''
    line reopened Widget-dlab-005-reopened Widget-dlab-005-reopened id-reopened told ''
    line idle Widget-dlab-006-idle name-idle id-idle - '')"
ok "docker: a forgotten session goes on in a copy, at the effort it last had" \
    "$(box_sessions widget-dlab-001-cut '.[] | [.cwd, .name, .settings.env, .args]')" \
    "$(jq -cn --arg p "$DOCKER_PROMPT" --arg cwd "$TMP/Widget-dlab-001-cut" '[$cwd, "Widget-dlab-001-cut",
        {CLAUDE_LABEL: "dlab-001", TMUX: "", TMUX_PANE: "", LAB_PANE_ID: "", JUST_CALLER_PANE: "", CLAUDE_CODE_DISABLE_AUTO_MEMORY: "1"},
        ["--effort", "high", "--continue", $p]]')"
ok "docker: a session that died in a running container goes on under its own id" \
    "$(box_sessions widget-dlab-004-died '.[] | [.id, .pid != null, .settings.env.CLAUDE_LABEL, .args]')" \
    "$(jq -cn --arg p "$DOCKER_PROMPT" '["id-died", true, "dlab-004", ["--effort", "medium", "--resume", "sid-died", $p]]')"
ok "docker: an idle reopened one is stopped first, so that it is no copy" \
    "$(box_sessions widget-dlab-005-reopened '.[] | [.id, .sessionId, .args[2:4]]')|$(head -1 "$BOXES/widget-dlab-005-reopened/claude.log")" \
    '["id-reopened","sid-reopened",["--resume","sid-reopened"]]|stop|id-reopened'
ok "docker: an idle one is left alone" "$([ -e "$BOXES/widget-dlab-006-idle/claude.log" ] || echo untouched)" untouched
ok "docker: only containers of labs to reopen are started" \
    "$(grep '^start ' "$BOXES/docker.log")" "$(printf 'start widget-dlab-%s\n' 001-cut 004-died 005-reopened)"
ok "docker: opens no pane" "$(cat "$TMP/tmux.log" 2>/dev/null)" ""

reset
stopped dlab-001-no-mounts prompt tool
touch "$BOXES/widget-dlab-001-no-mounts/no-mounts"
stopped dlab-002-no-start prompt tool
touch "$BOXES/widget-dlab-002-no-start/no-start"
box widget-dlab-003-gone running
row Widget-dlab-003-gone gone null "" failed 10:31
into widget-dlab-003-gone turn gone 10:40 working
box_roster widget-dlab-003-gone
talk "$TMP/Widget-dlab-003-gone" sid-another prompt tool
stopped dlab-004-attached prompt tool
row Widget-dlab-004-attached attached 1 busy working 10:59
printf '%s\n' "${ROWS[@]}" | jq -s . > "$BOXES/widget-dlab-004-attached/on-start"
ROWS=()
stopped dlab-005-cut prompt tool
TEST_POLICY=SCHED_IDLE stalled --reopen
ok "docker: a failure is one stderr line with its reason, after which the rest still run" \
    "$RC|$(cut -f1,2,5 <<<"$OUT")|$ERR" "1|$(line died Widget-dlab-005-cut told)|$(cat <<'REASONS'
Widget-dlab-001-no-mounts: lab: its container has no private session mounts, so its Claude needs a pane: attach to it by hand
Widget-dlab-002-no-start: port is taken lab: cannot start container widget-dlab-002-no-start
Widget-dlab-003-gone: lab: conversation sid-gone is gone
Widget-dlab-004-attached: lab: Claude session id-attached runs in it by now, so nothing was sent
REASONS
)"
ok "docker: a session at work is not stopped" "$([ -e "$BOXES/widget-dlab-004-attached/claude.log" ] || echo untouched)" untouched

# --- backends that do not answer ----------------------------------------------

reset
dead Widget-hlab-001-same one; turn one 09:00 working
roster
stopped dlab-001-cut prompt tool
box widget-dlab-002-broken running
touch "$BOXES/widget-dlab-002-broken/broken"
box widget-dlab-003-hangs running
touch "$BOXES/widget-dlab-003-hangs/hangs"
workspace widget-clab-001-broken running
touch "$BOXES/widget-clab-001-broken/broken"
LAB_QUERY_SECS=2 stalled
ok "a lab that does not answer is a line on stderr, the others are listed" "$RC|$(cut -f1,2 <<<"$OUT")|$ERR" "1|$(
    line died Widget-hlab-001-same
    line died Widget-dlab-001-cut)|Widget-dlab-002-broken: connection lost
Widget-dlab-003-hangs: no answer within 2 s
Widget-clab-001-broken: connection lost"

touch "$BOXES/docker-down" "$BOXES/coder-down"
stalled
ok "so is a backend that does not" "$RC|$(cut -f1,2 <<<"$OUT")|$ERR" "1|$(line died Widget-hlab-001-same)|docker: Cannot connect to the Docker daemon
coder: You are not logged in"
rm "$BOXES/coder-down" "$BOXES/docker-down" "$BOXES/widget-dlab-003-hangs/hangs"
for listing in "" "not json" '{"message": "x"}'; do
    printf '%s' "$listing" > "$BOXES/workspaces.json"
    stalled
    ok "a workspace list of '$listing' is a failure, not an empty list" \
        "$RC|$(grep -c '^coder: ' <<<"$ERR")" "1|1"
done

# A PATH without docker, coder or chrt, whatever this machine has.
mkdir "$TMP/sys"
for cmd in bash cat date dirname env find flock git grep head jq mktemp mv rm sed tail timeout tr; do
    ln -s "$(command -v "$cmd")" "$TMP/sys/$cmd"
done
ln -s "$TMP/bin/claude" "$TMP/sys/claude"
PATH="$TMP/sys:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux" stalled
ok "docker and coder not installed: silently skipped" "$RC|$(cut -f1,2 <<<"$OUT")|$ERR" "0|$(line died Widget-hlab-001-same)|"
touch "$BOXES/docker-down"
cp "$LAB_CONF" "$TMP/lab-no-prefix.conf"
sed -i '/PREFIX/d' "$TMP/lab-no-prefix.conf"
echo '[]' > "$BOXES/workspaces.json"
LAB_CONF="$TMP/lab-no-prefix.conf" stalled
ok "no project with docker or Coder labs: neither is asked" "$RC|$ERR" "0|"
transcript Widget-hlab-001-same sid-one
PATH="$TMP/sys:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux" stalled --reopen
ok "a host lab can reopen without chrt" "$RC|$ERR|$(cat "$CLAUDE_STUB_DIR/claude.log")" "0||respawn|id-one"

# --- status -------------------------------------------------------------------

reset
live Widget-hlab-001-reopened busy busy working 10:05
live gadget-hlab-001-same idle idle working 10:05
row Widget-hlab-001-reopened pane 1 idle working 11:00 interactive
roster
box widget-dlab-001-cut running
ROWS=()
row Widget-dlab-001-cut boxed 1 busy working 10:35
box_roster widget-dlab-001-cut
box widget-dlab-002-ended running
workspace widget-clab-001-died running
row "boxes$CASE/widget-clab-001-died/workspace" far 1 waiting blocked 10:35
box_roster widget-clab-001-died
stalled --status Widget-hlab-001-reopened gadget-hlab-001-same Widget-hlab-009-none Widget-dlab-001-cut \
    Widget-dlab-002-ended Widget-clab-001-died
ok "status: every lab from its own backend" "$RC|$ERR|$OUT" "0||$(
    line Widget-hlab-001-reopened busy
    line gadget-hlab-001-same idle
    line Widget-hlab-009-none gone
    line Widget-dlab-001-cut busy
    line Widget-dlab-002-ended gone
    line Widget-clab-001-died waiting)"
touch "$BOXES/widget-dlab-001-cut/broken"
stalled --status Widget-dlab-001-cut nonsense Widget-dlab-002-ended
ok "status: a lab that cannot be asked is a line on stderr" "$RC|$OUT|$ERR" "1|$(line Widget-dlab-002-ended gone)|$(cat <<'REASONS'
Widget-dlab-001-cut: connection lost
nonsense: no such lab
REASONS
)"

# --- failures -----------------------------------------------------------------

reset
dead Widget-hlab-001-same one; turn one 09:00 working
transcript Widget-hlab-001-same sid-one
roster
for listing in "" "not json" '{"sessions": []}' '["x"]'; do
    LISTING=$listing stalled --reopen
    ok "a listing of '$listing' is a failure with a reason, not an empty list" \
        "$RC|$OUT|${ERR:+reason}" "2||reason"
done
CLAUDE_STUB_AGENTS_FAIL=1 stalled --reopen
ok "a failed listing: exit 2 with Claude's reason" "$RC|$OUT|$(grep -c 'agents failed' <<<"$ERR")" "2||1"
ok "the listing behind a reopen takes no output for a failure too" \
    "$(LISTING="" bash -c 'source lab-lib.sh; lab_session_rows "$PWD" "" && echo listed || echo failed')" failed
ok "a failed listing reopens nothing" "$(cat "$CLAUDE_STUB_DIR/claude.log")" ""

# --- arguments ----------------------------------------------------------------

stalled --help
ok "help" "$RC|$(grep -c '^Usage: ' <<<"$OUT")|$(cat "$CLAUDE_STUB_DIR/claude.log")" "0|1|"
stalled --status
ok "status needs a lab" "$RC|$OUT|$(grep -c '^Usage: ' <<<"$ERR")" "2||1"
stalled --nonsense
ok "an unknown argument is refused" "$RC|$OUT|$(grep -c '^Usage: ' <<<"$ERR")" "2||1"

report
