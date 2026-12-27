#!/usr/bin/env bash
# Tests scripts/shutdown-when-idle.sh: what counts as working, the idle hold, the
# shutdown itself, its controls and the stalled-lab report.
#
# The script runs on a PATH of stand-ins and hand-picked system tools, so the
# real shutdown.exe, systemctl, docker and claude are out of its reach. `sleep`
# is a stand-in too: it logs the interval asked for, so the real ones are asserted
# without waiting them out.
#
# Usage: test-shutdown-when-idle.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test the shutdown watch against stand-ins for claude, docker and the power-off."
    echo "Usage: test-shutdown-when-idle.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
SCRIPT="$SCRIPT_DIR/../scripts/shutdown-when-idle.sh"

TMP=$(mktemp -d)
export FIXTURE=$TMP CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh" HOST_PATH=$PATH
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" FORK_REGISTRY_ROOT="$TMP/forks"
export LAB_CONF="$TMP/lab.conf" LAB_BOOT_SECS=1000
unset CLAUDE_CONFIG_DIR LAB_PROJECT_OVERRIDE
mkdir -p "$TMP"/{bin,sys,box-bin,home,host,box,forks,repos}
LOG="$XDG_STATE_HOME/shutdown-when-idle/log"

PIDS=()
cleanup() {
    PATH=$BOX "$SCRIPT" --cancel >/dev/null 2>&1
    { kill -KILL "${PIDS[@]}"; wait; } 2>/dev/null
    rm -rf "$TMP"
}

for cmd in bash basename cat cut date dirname env find flock getconf grep head jq mkdir \
    mv rm sed setsid stat tail touch tr xargs; do
    ln -s "$(command -v "$cmd")" "$TMP/sys/$cmd"
done
BOX="$TMP/bin:$TMP/sys:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux"
trap cleanup EXIT

# --- stand-ins ----------------------------------------------------------------

# A poll interval runs the test's on-poll hook with how many there were so far.
# The countdown holds until the test releases it, or is gone: a --cancel that
# fails leaves the stand-in behind, and it would poll for good.
cat > "$TMP/bin/sleep" <<'STUB'
#!/usr/bin/env bash
PATH=$HOST_PATH
case "$1" in
    0.*) exec sleep "$1" ;;
    60)
        echo "$1" >> "$FIXTURE/sleeps"
        until [ -e "$FIXTURE/release" ] || [ ! -d "$FIXTURE" ]; do sleep 0.05; done
        ;;
    *)
        echo "$1" >> "$FIXTURE/sleeps"
        [ ! -x "$FIXTURE/on-poll" ] || "$FIXTURE/on-poll" "$(wc -l < "$FIXTURE/sleeps")"
        sleep 0.02
        ;;
esac
STUB
cat > "$TMP/bin/timeout" <<'STUB'
#!/usr/bin/env bash
PATH=$HOST_PATH
echo "$3" >> "$FIXTURE/timeouts"
secs=$3
[ ! -e "$FIXTURE/short-timeout" ] || secs=1
shift 3
export PATH=$BOX_PATH
exec "$REAL_TIMEOUT" -k 5 "$secs" "$@"
STUB
REAL_TIMEOUT=$(command -v timeout)
export REAL_TIMEOUT BOX_PATH=$BOX
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
PATH=$HOST_PATH
[ ! -e "$FIXTURE/raw" ] || { cat "$FIXTURE/raw"; exit 0; }
[ ! -e "$FIXTURE/all-fails" ] || [[ " $* " != *" --all "* ]] || { echo "roster gone" >&2; exit 1; }
[ ! -e "$FIXTURE/claude-fails" ] || export CLAUDE_STUB_AGENTS_FAIL=1
CLAUDE_STUB_DIR=$FIXTURE/host exec "$CLAUDE_STUB" "$@"
STUB
cat > "$TMP/bin/uname" <<'STUB'
#!/usr/bin/env bash
cat "$FIXTURE/kernel"
STUB
for cmd in shutdown.exe systemctl; do
    cat > "$TMP/bin/$cmd" <<'STUB'
#!/usr/bin/env bash
echo "${0##*/} $*" >> "$FIXTURE/power"
[ ! -e "$FIXTURE/power-fails" ] || { echo "Access denied."; exit 5; }
STUB
done
# The container has no ps and no jq.
cat > "$TMP/docker" <<'STUB'
#!/usr/bin/env bash
PATH=$HOST_PATH
case "$1" in
    ps)
        [ ! -e "$FIXTURE/docker-ps-fails" ] || { echo "cannot connect" >&2; exit 1; }
        if [ "$2" = -a ]; then
            printf 'postgres running\nwidget-dlab-007-boxed running\nwidget-dlab-008-cut exited\nwidget-dlab-009-halted exited\n'
        else
            printf 'postgres\nwidget-notalab\nwidget-dlab-007-boxed\n'
        fi
        ;;
    container) echo 1970-01-01T00:16:40Z ;;
    exec)
        [ ! -e "$FIXTURE/docker-exec-fails" ] || exit 1
        [ ! -e "$FIXTURE/docker-exec-hangs" ] || { touch "$FIXTURE/hanging"; exec sleep 30; }
        [ ! -e "$FIXTURE/docker-children-fail" ] || [[ " $* " == *" agents "* ]] || exit 1
        while [ "$1" != widget-dlab-007-boxed ]; do
            [ "$1" != -w ] || cd "$2" 2>/dev/null
            shift
        done
        shift
        PATH="$FIXTURE/box-bin" exec "$@"
        ;;
esac
STUB
cat > "$TMP/box-bin/claude" <<'STUB'
#!/usr/bin/env bash
PATH=$HOST_PATH CLAUDE_STUB_DIR=$FIXTURE/box exec "$CLAUDE_STUB" "$@"
STUB
for cmd in bash cat env tail tr; do ln -s "$(command -v "$cmd")" "$TMP/box-bin/$cmd"; done
chmod +x "$TMP/bin/"* "$TMP/box-bin/claude" "$TMP/docker"
cat > "$LAB_CONF" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/repos/widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
CONF

# --- fixtures -----------------------------------------------------------------

swi() { PATH=$BOX "$SCRIPT" "$@"; }

# reset — nothing running, nothing listed, no faults; a WSL machine.
reset() {
    swi --cancel >/dev/null 2>&1
    rm -rf "$XDG_STATE_HOME" "$TMP/forks" "$TMP/repos" "$TMP"/{bin/docker,sleeps,timeouts,power,release,on-poll,raw} \
        "$TMP"/{claude-fails,power-fails,docker-ps-fails,docker-exec-fails,docker-exec-hangs,docker-children-fail,hanging,all-fails,short-timeout}
    mkdir -p "$TMP/forks" "$TMP/repos"
    : > "$TMP/sleeps"; : > "$TMP/power"; : > "$TMP/timeouts"
    echo 5.15.0-microsoft-standard-WSL2 > "$TMP/kernel"
    sessions host '[]'
    sessions box '[]'
}

# sessions <host|box> <json> — replace a daemon's session list in one step.
sessions() {
    printf '%s\n' "$2" > "$TMP/$1/roster.new"
    mv "$TMP/$1/roster.new" "$TMP/$1/roster.json"
}

# session <pid|null> <status> <state> [name] [cwd] [startedAt] — one row.
session() {
    jq -cn --argjson pid "$1" --arg status "$2" --arg state "$3" --arg name "${4:-one}" \
        --arg cwd "${5:-$TMP/repos/plain}" --argjson t "${6:-1}" \
        '{id: ("id-" + $name), sessionId: ("sid-" + $name), name: $name, cwd: $cwd, startedAt: $t,
          pid: $pid, kind: (if $state == "" then "interactive" else "background" end)}
         + (if $status == "" then {} else {status: $status} end)
         + (if $state == "" then {} else {state: $state} end)'
}

# until_ok <cmd...> — wait up to 20 s for the command to succeed.
until_ok() {
    local i
    for ((i = 0; i < 400; i++)); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    return 1
}
polls() { grep -cx 30 "$TMP/sleeps"; }
polled() { [ "$(polls)" -ge "$1" ]; }
logged() { grep -q "$1" "$LOG"; }
power() { cat "$TMP/power"; }
powered() { [ -s "$TMP/power" ]; }
running() { [ "$(swi --status 2>/dev/null | head -1)" != "No shutdown watch is running." ]; }
stopped() { ! running; }

# holds <name> — ten polls pass, more than the hold, and the PC stays on.
holds() {
    swi >/dev/null
    until_ok polled 10
    ok "$1: the watch is still polling" "$(polled 10 && running && echo yes)" yes
    ok "$1: no shutdown" "$(power)" ""
}

# shuts_down <name> [polls] — the PC goes off after that many poll intervals.
shuts_down() {
    swi >/dev/null
    until_ok powered
    ok "$1: shut down once" "$(power)" "shutdown.exe /s /t 60"
    ok "$1: poll intervals before it" "$(polls)" "${2:-5}"
}

# parent <child command> — a process whose child is that; sets PARENT.
parent() {
    bash -c "$1" &
    PARENT=$!
    PIDS+=("$PARENT")
}
parent 'sleep 1000 & echo $! > "$FIXTURE/old-child"; wait'; OLD=$PARENT
parent 'while :; do sleep 2; done'; YOUNG=$PARENT
# The exec'd sleep never reaps the shell's child.
parent 'sleep 0.1 & exec sleep 1000'; ZOMBIE=$PARENT
parent 'exec sleep 1000'; CHILDLESS=$PARENT
STARTED=$SECONDS
until_ok test -s "$TMP/old-child"
PIDS+=("$(cat "$TMP/old-child")")
bash -c 'exit 0' & GONE=$!
wait "$GONE"

ok "the power-off commands are stand-ins" \
    "$(PATH=$BOX; command -v shutdown.exe systemctl)" "$TMP/bin/shutdown.exe
$TMP/bin/systemctl"

# --- working ------------------------------------------------------------------

reset
sessions host "[$(session "$CHILDLESS" busy working)]"
holds "a busy session"

reset
sessions host "[$(session "$CHILDLESS" busy "" pane)]"
holds "a busy pane-owned session"

# fork <id> <pid> <transcript age> [status] [session id] — one registry entry.
fork() {
    mkdir -p "$TMP/forks/$1"
    printf 'x\n' > "$TMP/forks/$1/transcript"
    touch -d "$3 seconds ago" "$TMP/forks/$1/transcript"
    jq -n --arg id "$1" --arg pid "$2" --arg t "$TMP/forks/$1/transcript" --arg status "${4:-open}" \
        --arg sess "${5-sid-one}" \
        '{agent_id: $id, session_id: $sess, cwd: "/x/plain", pid: $pid, fork_transcript: $t, status: $status}' \
        > "$TMP/forks/$1/meta.json"
}
reset
sessions host "[$(session "$CHILDLESS" idle blocked)]"
fork live "$CHILDLESS" 200
# A torn entry must not hide the ones read after it; which those are is up to
# the filesystem, hence many.
for i in {1..20}; do
    mkdir -p "$TMP/forks/torn-$i"
    echo '{"status": "open", "pid"' > "$TMP/forks/torn-$i/meta.json"
done
holds "a live fork"
swi --cancel >/dev/null
ok "a live fork: named as the reason" "$(swi --status | grep -c '^  one: live fork$')" 1

reset
sessions host "[$(session "$CHILDLESS" idle blocked)]"
fork dead "$GONE" 5
fork stale "$CHILDLESS" 400
fork closed "$CHILDLESS" 5 closed
shuts_down "dead, stale and closed forks"

reset
fork codex "$CHILDLESS" 5 open ""
holds "a Codex run outside any session"
swi --cancel >/dev/null
ok "a Codex run outside any session: named by its directory" "$(swi --status 2>&1)" "No shutdown watch is running.
Working:
  plain: live fork
No stalled labs."

# The registry's jq dies; the other jq calls work.
reset
fork live "$CHILDLESS" 5
cat > "$TMP/bin/jq" <<'STUB'
#!/usr/bin/env bash
[ "$1" != -Rrn ] || exit 5
PATH=$HOST_PATH exec jq "$@"
STUB
chmod +x "$TMP/bin/jq"
holds "an unreadable fork registry"
ok "an unreadable fork registry: the log says so" "$(grep -c 'cannot read the registry' "$LOG")" 1
swi --cancel >/dev/null
rm "$TMP/bin/jq"

# --- idle ---------------------------------------------------------------------

reset
sessions host "[$(session "$CHILDLESS" idle blocked), $(session "$CHILDLESS" idle "" pane),
    $(session "$CHILDLESS" waiting blocked asking), $(session "$CHILDLESS" idle "done" finished),
    $(session null "" "done" past)]"
shuts_down "idle, blocked, waiting and pane-owned sessions"
ok "the countdown is waited out" "$(tail -1 "$TMP/sleeps")" 60
ok "status during the countdown" "$(swi --status | head -1 | grep -c '^Shutdown pending')" 1
ok "a second start during the countdown starts none" "$(swi | grep -c '^Shutdown pending')" 1
touch "$TMP/release"
until_ok stopped
ok "the watch ends with the countdown" "$(running || echo ended)" ended
ok "nothing further is issued" "$(power)" "shutdown.exe /s /t 60"

reset
echo 6.8.0-generic > "$TMP/kernel"
swi >/dev/null
until_ok grep -qx 60 "$TMP/sleeps"
ok "native Linux: nothing issued before the 60 s are over" "$(power)" ""
touch "$TMP/release"
until_ok powered
ok "native Linux: powers off after them" "$(power)" "systemctl poweroff"

reset
touch "$TMP/power-fails"
swi >/dev/null
until_ok powered
until_ok stopped
ok "a refused shutdown ends the watch" "$(running || echo ended)" ended
ok "a refused shutdown is logged with its output" "$(grep -c 'Access denied\|shutdown.exe failed' "$LOG")" 2

# A shutdown that --cancel could not find or abort must not be issued.
reset
mkdir -p "$XDG_STATE_HOME/shutdown-when-idle/pid"
swi >/dev/null 2>&1; rc=$?
ok "a pid that cannot be written fails the start, and no watch stays behind" \
    "$rc $(flock -n "$XDG_STATE_HOME/shutdown-when-idle/lock" echo free)" "1 free"

reset
sessions host "[$(session "$CHILDLESS" busy working)]"
swi >/dev/null
rm "$XDG_STATE_HOME/shutdown-when-idle/phase"
mkdir "$XDG_STATE_HOME/shutdown-when-idle/phase"
sessions host '[]'
until_ok stopped
ok "a countdown that cannot be recorded issues no shutdown" \
    "$(running || echo ended) $(power)$(grep -c 'the machine stays on' "$LOG")" "ended 1"

# Working from the third interval to the fifth: polls 6 to 11 are the six in a row.
reset
sessions host "[$(session "$CHILDLESS" idle blocked)]"
session "$CHILDLESS" busy working > "$TMP/busy-row"
cat > "$TMP/on-poll" <<'HOOK'
#!/usr/bin/env bash
roster() { printf '%s\n' "$1" > "$FIXTURE/host/r" && mv "$FIXTURE/host/r" "$FIXTURE/host/roster.json"; }
case "$1" in
    3) roster "[$(cat "$FIXTURE/busy-row")]" ;;
    5) roster '[]' ;;
esac
HOOK
chmod +x "$TMP/on-poll"
shuts_down "work during the hold restarts the count" 10
ok "the log names what was working, then what was last" \
    "$(cut -d' ' -f3- "$LOG" | sed -n '2,4p')" "idle
working: one: busy
idle, last working: one: busy"

# --- unreadable ---------------------------------------------------------------

reset
touch "$TMP/claude-fails"
holds "claude agents fails"
ok "claude agents fails: the log says so" "$(grep -c 'cannot list' "$LOG")" 1

for raw in "" "not json" '{"sessions": []}' '["x"]'; do
    reset
    printf '%s' "$raw" > "$TMP/raw"
    holds "claude agents prints '$raw'"
done

reset
sessions host "[$(session "$CHILDLESS" thinking working)]"
holds "a status this script does not know"

reset
sessions host "[$(session "$GONE" idle blocked)]"
shuts_down "a session gone since the listing"

# --- children -----------------------------------------------------------------

reset
sessions host "[$(session "$YOUNG" idle blocked)]"
shuts_down "children younger than 10 s"

# The children started above have to be 10 s old from here on.
while ((SECONDS - STARTED < 12)); do sleep 0.5; done

reset
sessions host "[$(session "$OLD" idle blocked)]"
holds "a live child process"
ok "a live child: named as the reason" \
    "$(swi --status | grep -c "^  one: child process $(cat "$TMP/old-child")\$")" 1

reset
sessions host "[$(session "$ZOMBIE" idle blocked)]"
shuts_down "a child that exited but was never reaped"

# --- docker labs --------------------------------------------------------------

reset
ok "docker absent: status is clean" "$(swi --status 2>&1)" "No shutdown watch is running.
Nothing is working.
No stalled labs."

with_docker() { reset; cp "$TMP/docker" "$TMP/bin/docker"; }

with_docker
sessions box "[$(session "$CHILDLESS" idle blocked boxed)]"
shuts_down "an idle docker lab"

with_docker
sessions box "[$(session "$CHILDLESS" busy working boxed)]"
holds "a busy docker lab"

with_docker
sessions box "[$(session "$OLD" idle blocked boxed)]"
holds "a docker lab with a live child process"

with_docker
touch "$TMP/docker-ps-fails"
holds "docker ps fails"

with_docker
touch "$TMP/docker-exec-fails"
holds "a docker lab's query fails"

with_docker
touch "$TMP/docker-children-fail"
sessions box "[$(session "$CHILDLESS" idle blocked boxed)]"
holds "a docker lab's process query fails"
ok "a docker lab's process query fails: the log says so" "$(grep -c 'cannot list its processes' "$LOG")" 1

with_docker
touch "$TMP/docker-exec-hangs"
swi >/dev/null
until_ok test -e "$TMP/hanging"
swi --cancel >/dev/null
ok "a start after a cancel mid-query starts a watch" "$(swi | grep -c '^Shutdown watch started')" 1

with_docker
touch "$TMP/docker-exec-hangs" "$TMP/short-timeout"
swi >/dev/null
until_ok polled 2
ok "a hanging docker lab: the watch keeps polling" "$(polled 2 && running && echo yes)" yes
ok "a hanging docker lab: counts as working" "$(grep -c 'working: widget-dlab-007-boxed: cannot list' "$LOG")" 1
ok "queries are given 20 s" "$(sort -u "$TMP/timeouts")" 20

# --- controls -----------------------------------------------------------------

reset
sessions host "[$(session "$CHILDLESS" busy working)]"
out=$(PATH=$BOX bash -c '"$1"; echo "$?"' _ "$SCRIPT")
ok "start prints one line and exits 0" "$(wc -l <<<"$out") $(tail -1 <<<"$out")" "2 0"
before=$(polls)
until_ok polled $((before + 3))
ok "the watch outlives its caller" "$(polled $((before + 3)) && echo yes)" yes
pid=$(cat "$XDG_STATE_HOME/shutdown-when-idle/pid")
ok "it leads a session of its own" "$(ps -o sid= -p "$pid" | tr -d ' ')" "$pid"
# --cancel and --status find the watch by its open lock, so that must not move.
for ((i = 0; i < 100; i++)); do
    find "/proc/$pid/fd" -lname "$XDG_STATE_HOME/shutdown-when-idle/lock" -printf '%f\n' 2>/dev/null
    sleep 0.01
done | sort | uniq -c | tr -s ' ' > "$TMP/lock-fds"
ok "the lock stays on one descriptor, at any time" "$(cat "$TMP/lock-fds")" " 100 9"
ok "a second start reports the first" "$(swi | grep -c "already running.*pid $pid")" 1
ok "a second start starts none" "$(cat "$XDG_STATE_HOME/shutdown-when-idle/pid") $(grep -c ' start' "$LOG")" "$pid 1"
ok "status says it is running" "$(swi --status | head -1 | grep -c "running.*pid $pid")" 1
ok "status names the session and the reason" "$(swi --status | grep -c '^  one: busy$')" 1
ok "a dry run asked for over a real watch is told so" "$(swi --dry-run | grep -c 'It is not a dry run')" 1
out=$(swi --cancel); rc=$?
ok "cancel exits 0" "$rc" 0
ok "cancel stops the watch" "$(kill -0 "$pid" 2>/dev/null || echo gone) $(swi --status | head -1)" "gone No shutdown watch is running."
ok "cancel outside the countdown issues nothing" "$(power)" ""
out=$(swi --cancel); rc=$?
ok "cancel without a watch says so" "$rc $out" "0 No shutdown watch is running."

reset
swi >/dev/null
until_ok powered
swi --cancel >/dev/null
ok "cancel in the countdown aborts the shutdown" "$(power)" "shutdown.exe /s /t 60
shutdown.exe /a"
ok "cancel in the countdown stops the watch" "$(running || echo stopped)" stopped

reset
swi >/dev/null
until_ok powered
touch "$TMP/power-fails"
out=$(swi --cancel 2>&1); rc=$?
ok "an abort Windows refuses is reported" "$rc $(grep -c 'Access denied' <<<"$out")" "1 1"

# A reboot leaves the state dir behind, and its pid can belong to anything.
reset
mkdir -p "$XDG_STATE_HOME/shutdown-when-idle"
echo "$CHILDLESS" > "$XDG_STATE_HOME/shutdown-when-idle/pid"
echo pending > "$XDG_STATE_HOME/shutdown-when-idle/phase"
: > "$XDG_STATE_HOME/shutdown-when-idle/lock"
ok "a stale pid is no watch" "$(swi --cancel)" "No shutdown watch is running."
ok "cancel leaves that process alone" "$(kill -0 "$CHILDLESS" && echo alive) $(power)" "alive "
sessions host "[$(session "$CHILDLESS" busy working)]"
swi >/dev/null
ok "a stale pid does not block a start" "$(swi --status | head -1 | grep -c 'watch is running')" 1

reset
swi --dry-run >/dev/null
until_ok logged 'would shut down'
until_ok stopped
ok "a dry run logs its start, the idle change and the end" \
    "$(cut -d' ' -f3- "$LOG" | cut -c1-8)" "start (d
idle
dry run:"
ok "a dry run issues nothing" "$(power)" ""

# What the user is told has to be what the poll intervals add up to.
reset
out=$(swi --dry-run)
until_ok stopped
waited="$(jq -s add "$TMP/sleeps") s"
ok "the start line states how long the idle hold takes" "$(grep -c "after $waited without" <<<"$out")" 1
ok "so does the help" "$(swi --help | grep -c "after $waited of idle")" 1

reset
sessions host "[$(session "$CHILDLESS" busy working)]"
swi --dry-run >/dev/null
ok "a start over a dry run is told nothing will power off" "$(swi | grep -c 'will not power the machine off')" 1
swi --cancel >/dev/null

ok "help" "$(swi --help | grep -c '^Usage: ')" 1
ok "help starts no watch" "$(running || echo none)" none
fails swi --nonsense

# --- stalled labs -------------------------------------------------------------

reset
lab() { mkdir -p "$TMP/repos/widget-hlab-$1"; printf '%s' "$TMP/repos/widget-hlab-$1"; }
job() { mkdir -p "$HOME/.claude/jobs/id-$1"; jq -n --arg d "$2" '{detail: $d}' > "$HOME/.claude/jobs/id-$1/state.json"; }
# turn <name> <state> [epoch seconds] — the last line of its job's timeline.
turn() {
    mkdir -p "$HOME/.claude/jobs/id-$1"
    jq -cn --argjson t "${3:-500}" --arg s "$2" '{at: ($t | todate), state: $s}' > "$HOME/.claude/jobs/id-$1/timeline.jsonl"
}
job died 'local CI running;
lessons learned next'
job unrecorded 'lessons learned next'
job reopened 'lessons learned next'
turn died working
turn nodetail working
turn asked blocked
turn reopened working
turn revived working 1500
turn halted working
turn paused working
# talk <worktree> <session> <entry...> — its conversation.
PROMPT='{"type": "user", "message": {"content": "do it"}, "origin": {"kind": "human"}}'
QUOTE='{"type": "user", "message": {"content": "[Request interrupted by user] is what it says"}, "origin": {"kind": "human"}}'
STOPPED='{"type": "user", "message": {"content": [{"type": "text", "text": "[Request interrupted by user]"}]}, "rowSource": "harness"}'
talk() {
    local dir="$HOME/.claude/projects/${1//[^a-zA-Z0-9]/-}"
    mkdir -p "$dir"
    printf '%s\n' "${@:3}" > "$dir/$2.jsonl"
}
talk "$(lab 001-died)" sid-died "$PROMPT" "$STOPPED" "$PROMPT"
talk "$(lab 002-no-detail)" sid-nodetail "$QUOTE"
talk "$(lab 014-halted)" sid-halted "$PROMPT" "$STOPPED"
talk "$(lab 015-halted-and-reopened)" sid-paused "$PROMPT" "$STOPPED"
lab 009-no-record >/dev/null
sessions host "[
    $(session null "" failed died "$(lab 001-died)"),
    $(session null "" failed nodetail "$(lab 002-no-detail)"),
    $(session null "" working reaped "$(lab 003-reaped)"),
    $(session null "" failed old "$(lab 004-revived)" 1),
    $(session "$CHILDLESS" idle working revived "$(lab 004-revived)" 2000000),
    $(session null "" failed failed1 "$(lab 005-finished-since)" 1),
    $(session null "" "done" done2 "$(lab 005-finished-since)" 2),
    $(session null "" failed dropped "$TMP/repos/widget-hlab-006-dropped"),
    $(session null "" failed main "$(mkdir -p "$TMP/repos/widget"; echo "$TMP/repos/widget")"),
    $(session "$CHILDLESS" idle blocked waiting "$(lab 007-waiting)"),
    $(session null "" stopped stopped "$(lab 008-stopped)"),
    $(session null "" failed asked "$(lab 010-asked)"),
    $(session null "" failed unrecorded "$(lab 011-unrecorded)"),
    $(session "$CHILDLESS" idle working reopened "$(lab 012-reopened)" 2000000),
    $(session null "" failed halted "$(lab 014-halted)"),
    $(session "$CHILDLESS" idle working paused "$(lab 015-halted-and-reopened)" 2000000)]"
report=$(swi --status | sed -n '/^Stalled labs/,$p' | tail -n +2)
ok "died: with its job's detail on one line" \
    "$(grep -c '^  widget-hlab-001-died: died mid-work: local CI running; lessons learned next$' <<<"$report")" 1
ok "died: the name alone without a detail" "$(grep -c '^  widget-hlab-002-no-detail: died mid-work$' <<<"$report")" 1
ok "died: a working session whose process is gone" "$(grep -c '^  widget-hlab-003-reaped: died mid-work$' <<<"$report")" 1
ok "idle mid-work: worded as a guess" \
    "$(grep -c '^  widget-hlab-004-revived: idle mid-work, it may have stopped or be between steps of a loop$' <<<"$report")" 1
ok "died without a record of what it did: says so" \
    "$(grep -c '^  widget-hlab-011-unrecorded: died, cannot tell whether mid-work: lessons learned next$' <<<"$report")" 1
ok "reopened since the boot and idle: says so" \
    "$(grep -c '^  widget-hlab-012-reopened: idle mid-work, reopened and not continued: lessons learned next$' <<<"$report")" 1
ok "no other lab is listed, one waiting for the user or stopped by them included" "$(wc -l <<<"$report")" 6
shuts_down "stalled labs hold nothing back"
ok "the watch logs the report once" "$(grep -c 'stalled: widget-hlab-001-died' "$LOG")" 1

reset
touch "$TMP/all-fails"
swi --dry-run >/dev/null
until_ok logged 'would shut down'
ok "a failed stalled-lab query is logged with its cause" "$(grep -c 'stalled: cannot tell\|roster gone' "$LOG")" 2
ok "a failed stalled-lab query is not reported as no stalled labs" \
    "$(swi --status 2>/dev/null | tail -n 2)" "Stalled labs, which hold nothing back:
  cannot tell: past sessions cannot be listed"

# Docker labs are reported by their own daemon, or by what was last said in one
# that is off. Coder labs are not asked for.
with_docker
printf '#!/usr/bin/env bash\ntouch "$FIXTURE/coder-asked"\nexit 1\n' > "$TMP/bin/coder"
chmod +x "$TMP/bin/coder"
box_lab() { mkdir -p "$TMP/repos/widget-dlab-$1"; printf '%s' "$TMP/repos/widget-dlab-$1"; }
talk "$(box_lab 008-cut)" sid-cut "$PROMPT"
talk "$(box_lab 009-halted)" sid-over "$PROMPT" "$STOPPED"
sessions box "[$(session "$CHILDLESS" idle working boxed "$(box_lab 007-boxed)")]"
ok "docker labs: stalled ones are named like the host's" "$(swi --status 2>&1 | tail -n 3)" \
    "Stalled labs, which hold nothing back:
  widget-dlab-007-boxed: idle mid-work, it may have stopped or be between steps of a loop
  widget-dlab-008-cut: died mid-work"
ok "Coder is not asked" "$([ -e "$TMP/coder-asked" ] || echo silent)" silent
talk "$(box_lab 007-boxed)" sid-boxed "$PROMPT" "$STOPPED"
ok "docker labs: not one the user stopped" "$(swi --status 2>&1 | tail -n 2)" \
    "Stalled labs, which hold nothing back:
  widget-dlab-008-cut: died mid-work"
sessions box "[$(session "$OLD" idle working boxed "$(box_lab 007-boxed)")]"
ok "docker labs: not one that counts as working" "$(swi --status 2>&1 | tail -n 2)" \
    "Stalled labs, which hold nothing back:
  widget-dlab-008-cut: died mid-work"
touch "$TMP/docker-ps-fails"
ok "docker labs: a docker that does not answer is not reported as no stalled labs" \
    "$(swi --status 2>/dev/null | tail -n 1)" "  docker: cannot tell: cannot connect"
rm "$TMP/bin/coder"

# One that counts as working is not also reported as stalled.
reset
sessions host "[$(session "$OLD" idle working waits "$(lab 013-waits)")]"
ok "idle mid-work: not while it has a child process" "$(swi --status | tail -1)" "No stalled labs."

report
