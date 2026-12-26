#!/usr/bin/env bash
# Unit tests for scripts/local-ci, against a fake `uv run prek`.
# Usage: test-local-ci.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the local-ci unit tests."
    echo "Usage: test-local-ci.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CI="$SCRIPT_DIR/../scripts/local-ci"

# tmpfs, since a saturated disk stalls git's object writes past the 10 s waits.
# Not where it is noexec: the fake uv has to run from here.
if ! { TMP=$(mktemp -d -p /dev/shm) && printf '#!/bin/sh\n' > "$TMP/probe" &&
    chmod +x "$TMP/probe" && "$TMP/probe"; } 2>/dev/null; then
    rm -rf "$TMP"
    TMP=$(mktemp -d)
fi
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$TMP"' EXIT

export XDG_STATE_HOME="$TMP/state"
export TMPDIR="$TMP/out" && mkdir -p "$TMPDIR"
unset LOCAL_CI_CALLER LOCAL_CI_SLOTS

# The fake uv records its argv and prints prek's verbose report for FAKE_MODE:
# green (two hooks pass, one skips), red (the second hook fails), dead (prek
# never starts) or workspace (red, nested configs: prek heads each project and
# indents everything under it). prek names no id for a skipped hook and indents
# hook output. `prek list` records its argv apart, answers FAKE_LIST and exits
# with FAKE_LIST_RC. fixer edits a file on its way to green. Hooks named as
# selectors are the only ones reported; red fails the last of them, and one
# whose full id is in FAKE_NO_FILES has no files to check.
# With FAKE_NESTED set, a nested config has just been added: its hook fails and
# FAKE_LIST is its answer, but prek's cached workspace hides both from a call
# without --refresh.
# FAKE_SCOPED is the full id of a post-review run's own caller-scoped hook. The
# report of a call that names no hook ends with it, and a `prek list` with
# --require-group answers with it, or with FAKE_SCOPED_LIST, and exits with
# FAKE_SCOPED_RC. In red-scoped mode it is the one hook that fails.
# park and daemon write local-ci's pid and their own to FAKE_STARTED, wait for
# FAKE_ACK, then go green; daemon leaves a background process behind. park-list
# parks in `prek list` instead, park-scoped in the call that runs FAKE_SCOPED;
# fixer-scoped edits the file there.
# FAKE_ARGS has the last run's argv, FAKE_ARGS.calls a line for each.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/uv" <<'EOF'
#!/usr/bin/env bash
if [ "$FAKE_MODE" = dead ]; then
    seq 60 >&2
    echo "error: Failed to spawn: \`prek\`" >&2
    echo "  Caused by: executable missing" >&2
    exit 2
fi
park() {
    local attempt
    echo "$PPID $$" > "$FAKE_STARTED"
    for ((attempt = 0; attempt < 400; attempt++)); do
        [ ! -e "$FAKE_ACK" ] || return
        sleep .05
    done
}
if [ -n "${FAKE_NESTED:-}" ]; then
    if [[ " $* " = *" --refresh "* ]]; then FAKE_MODE=red; else FAKE_LIST='[]'; fi
fi
if [ "$4" = list ]; then
    [ "$FAKE_MODE" != park-list ] || park
    printf '%s\n' "$@" > "$FAKE_LIST_ARGS"
    if [[ " $* " = *" --require-group "* ]]; then
        scoped_json=${FAKE_SCOPED:+"{\"id\":\"${FAKE_SCOPED#*:}\",\"full_id\":\"$FAKE_SCOPED\"}"}
        echo "${FAKE_SCOPED_LIST-[$scoped_json]}"
        exit "${FAKE_SCOPED_RC:-0}"
    fi
    echo "${FAKE_LIST-[]}"
    exit "${FAKE_LIST_RC:-0}"
fi
printf '%s\n' "$@" > "$FAKE_ARGS"
echo "${*:4}" >> "$FAKE_ARGS.calls"
selected=()
skips=" "
for ((i = 5; i <= $#; i++)); do
    case ${!i} in
        --files) break ;;
        --skip) ((i++)); skips+="${!i} " ;;
        --hook-stage | --files0-from) ((i++)) ;;
        -*) ;;
        *) selected+=("${!i}") ;;
    esac
done
runs_scoped=false
if [ -n "${FAKE_SCOPED:-}" ]; then
    if [ "${#selected[@]}" -gt 0 ]; then
        [[ " ${selected[*]} " != *" $FAKE_SCOPED "* ]] || runs_scoped=true
    else
        [[ $skips = *" $FAKE_SCOPED "* ]] || runs_scoped=true
    fi
fi
if [ "$FAKE_MODE" = tty ]; then
    printf 'hook is still running\n'
    for ((attempt = 0; attempt < 100; attempt++)); do
        if [ -e "$FAKE_ACK" ]; then
            echo 'hook saw acknowledgment'
            exit 1
        fi
        sleep .05
    done
    exit 2
fi
[ "$FAKE_MODE" != park ] || park
[ "$FAKE_MODE" != fixer ] || echo fixed >> edited.txt
if "$runs_scoped"; then
    case $FAKE_MODE in
        park-scoped) park ;;
        fixer-scoped) echo fixed >> edited.txt ;;
    esac
fi
if [ "$FAKE_MODE" = daemon ]; then
    park
    sleep 30 >/dev/null 2>&1 &
    echo $! > "$FAKE_STARTED.daemon"
fi
# report <full id> <verdict>
report() { printf '%s....%s\n- hook id: %s\n- duration: 1.00s\n' "${1#*:}" "$2" "${1#*:}"; }
if [ "${#selected[@]}" -gt 0 ]; then
    [ "$FAKE_MODE" != red-scoped ] || FAKE_MODE=red
    for ((i = 1; i <= ${#selected[@]}; i++)); do
        id=${selected[i - 1]#*:}
        if [[ " ${FAKE_NO_FILES:-} " = *" ${selected[i - 1]} "* ]]; then
            echo "$id....(no files to check)Skipped"
            continue
        fi
        verdict=Passed
        [ "$FAKE_MODE" != red ] || [ "$i" -lt "${#selected[@]}" ] || verdict=Failed
        report "${selected[i - 1]}" "$verdict"
    done
    [ "$FAKE_MODE" != red ]
    exit
fi
if [ "$FAKE_MODE" = workspace ]; then
    cat <<'OUT'
✓ sub
  check yaml.........................................(no files to check)Skipped
  fmt....................................................................Passed
  - hook id: fmt
  - duration: 0.54s
× <workspace>
  cargo test.............................................................Failed
  - hook id: cargo-test
  - duration: 12.30s
  - exit code: 101

    boom
OUT
    exit 1
fi
cat <<'OUT'
check yaml...........................................(no files to check)Skipped
fmt......................................................................Passed
- hook id: fmt
- duration: 0.54s

  test result: ok. 3 passed.....................................Passed
OUT
if [ "$FAKE_MODE" = red ]; then
    cat <<'OUT'
cargo test...............................................................Failed
- hook id: cargo-test
- duration: 12.30s
- exit code: 101

  boom
OUT
    exit 1
fi
cat <<'OUT'
cargo test...............................................................Passed
- hook id: cargo-test
- duration: 12.30s
OUT
if "$runs_scoped"; then
    if [ "$FAKE_MODE" = red-scoped ]; then
        report "$FAKE_SCOPED" Failed
        exit 1
    fi
    report "$FAKE_SCOPED" Passed
elif [ -n "${FAKE_SCOPED:-}" ]; then
    echo "${FAKE_SCOPED#*:}....Skipped"
fi
EOF
chmod +x "$TMP/bin/uv"
export FAKE_ARGS="$TMP/args"
export FAKE_LIST_ARGS="$TMP/list-args"
export PATH="$TMP/bin:$PATH"

git_q() { git "$@" >/dev/null 2>&1; }

# A repo with a main branch and a task branch carrying committed, uncommitted,
# untracked and deleted changes.
REPO="$TMP/proj"
mkdir -p "$REPO"
cd "$REPO" || exit 1
git_q init -b main
git_q config user.email t@t
git_q config user.name t
echo repos: [] > .pre-commit-config.yaml
echo base > untouched.txt
echo base > doomed.txt
echo base > edited.txt
git_q add -A
git_q commit -m base
git_q switch -c task
echo branch > committed.txt
git rm -q doomed.txt
git_q add -A
git_q commit -m work
echo dirty >> edited.txt
echo new > untracked.txt

LOG="$XDG_STATE_HOME/local-ci/proj.jsonl"
last() { tail -n 1 "$LOG" | jq -r "$1"; }

ok "help exits 0" "$("$CI" --help >/dev/null; echo $?)" 0
ok "help names LOCAL_CI_SLOTS" "$("$CI" --help | grep -c '^Usage: .*LOCAL_CI_SLOTS=')" 1

FAKE_MODE=green LOCAL_CI_CALLER=agent "$CI" > "$TMP/stdout" 2>&1
ok "green exits 0" "$?" 0
ok "runs prek through uv, lock untouched" "$(sed -n 1,4p "$FAKE_ARGS" | paste -sd' ')" "run --locked prek run"
ok "runs the manual stage" "$(grep -c -x -- manual "$FAKE_ARGS")" 1
ok "checks the branch's files, deletions out" \
    "$(sed -n '/^--files$/,$p' "$FAKE_ARGS" | tail -n +2 | paste -sd' ')" \
    "committed.txt edited.txt untracked.txt"
ok "green logs one record" "$(wc -l < "$LOG")" 1
ok "green record passes" "$(last .result)" pass
ok "caller from LOCAL_CI_CALLER" "$(last .caller)" agent
ok "branch recorded" "$(last .branch)" task
ok "commit recorded" "$(last .commit)" "$(git rev-parse HEAD)"
ok "a dirty tree is recorded" "$(last .dirty)" true
ok "each hook that ran a step, hook output not" "$(last '[.steps[].step] | join(" ")')" "fmt cargo-test"
ok "step results" "$(last '[.steps[].result] | join(" ")')" "pass pass"
ok "durations in ms" "$(last '.steps[1].ms')" 12300
ok "no wait recorded" "$(last .wait_ms)" 0
ok "green prints one line" "$(wc -l < "$TMP/stdout")" 1
green_output=$(cat "$TMP/stdout")
ok "green leaves no output file" "$(find "$TMPDIR" -type f | wc -l)" 0
ok "asks for caller-scoped hooks outside the caller's group" \
    "$(sed -n '4,$p' "$FAKE_LIST_ARGS" | paste -sd' ')" \
    "list --refresh --hook-stage manual --output-format json --group caller-scoped --no-group agent"
ok "none, none skipped" "$(grep -c -x -- --skip "$FAKE_ARGS")" 0

FAKE_MODE=green FAKE_LIST='[{"id":"slow","full_id":".:slow"},{"id":"slower","full_id":"sub:slower"}]' \
    "$CI" >/dev/null 2>&1
ok "unset caller scopes as manual" "$(tail -n 1 "$FAKE_LIST_ARGS")" manual
ok "skips another caller's hooks" "$(sed -n '/^--skip$/{n;p}' "$FAKE_ARGS" | paste -sd' ')" ".:slow sub:slower"
ok "logs them skipped" "$(last '[.steps[] | "\(.step) \(.result)"] | join(", ")')" \
    "fmt pass, cargo-test pass, slow skip, slower skip"
ok "and by their full ids, unique across nested configs" "$(last '.skips | join(" ")')" ".:slow sub:slower"

for who in agent ''; do
    env ${who:+LOCAL_CI_CALLER=$who} FAKE_MODE=green "$CI" >/dev/null 2>&1
    rm "$FAKE_ARGS"
    env ${who:+LOCAL_CI_CALLER=$who} FAKE_MODE=green "$CI" > "$TMP/stdout" 2>&1
    ok "a ${who:-bare} run repeated on an unchanged green tree runs the hooks again" \
        "$? $(cat "$TMP/stdout") $(sed -n 3,4p "$FAKE_ARGS" | paste -sd' ') $(last '[.steps[].step] | join(" ")')" \
        "0 >> local-ci: green prek run fmt cargo-test"
done

touch -d '169 hours ago' "$TMPDIR/local-ci-stale.abc123.out" "$TMPDIR/other.out"
touch -d '6 days ago' "$TMPDIR/local-ci-recent.abc123.out"
FAKE_MODE=red "$CI" > "$TMP/stdout" 2>"$TMP/stderr"
ok "red exits 1" "$?" 1
ok "prunes only stale local-ci logs" \
    "$(find "$TMPDIR" -maxdepth 1 \( -name 'local-ci-stale.*' -o -name 'local-ci-recent.*' -o -name other.out \) | sed 's@.*/@@' | sort | paste -sd ' ')" \
    'local-ci-recent.abc123.out other.out'
ok "red record fails" "$(last .result)" fail
ok "red step last" "$(last '.steps[-1] | "\(.step) \(.result)"')" "cargo-test fail"
ok "unset caller is manual" "$(last .caller)" manual
red_log=$(sed -n '$s/^>> local-ci: RED log: //p' "$TMP/stderr")
ok "green prints its status, red prints the failed hook and gives the full log on stderr" \
    "$green_output/$(grep -cE '^cargo test.*Failed$|^- exit code: 101$|^  boom$' "$TMP/stdout")/$(grep -cE 'Passed|Skipped|>> local-ci:' "$TMP/stdout")/$(grep -cE 'Passed|Skipped|boom' "$red_log" 2>/dev/null)" \
    '>> local-ci: green/3/0/4'

FAKE_MODE=workspace "$CI" > "$TMP/stdout" 2>&1
ok "workspace red exits 1" "$?" 1
ok "workspace steps" "$(last '[.steps[] | "\(.step) \(.result) \(.ms)"] | join(", ")')" \
    "fmt pass 540, cargo-test fail 12300"
ok "workspace red preserves the indentation of the failed hook alone" \
    "$(grep -cE '^  cargo test.*Failed$|^  - hook id: cargo-test$|^    boom$' "$TMP/stdout")/$(grep -cE 'Passed|Skipped' "$TMP/stdout")" '3/0'

FAKE_MODE=dead "$CI" > "$TMP/stdout" 2>&1
ok "a runner that never starts is red" "$?" 1
ok "red without a hook report prints the last 40 lines" \
    "$(head -n1 "$TMP/stdout")/$(grep -cE 'Failed to spawn|executable missing' "$TMP/stdout")/$(wc -l <"$TMP/stdout")" \
    '23/2/41'
ok "and logs no steps" "$(last '.steps | length')" 0

ln -s "$CI" "$TMP/bin/local-ci"
touch "$TMP/bin/quiet-run.sh"
FAKE_MODE=red "$TMP/bin/local-ci" >"$TMP/stdout" 2>"$TMP/stderr"
rc=$?
fallback_log=$(sed -n '$s/^>> local-ci: RED log: //p' "$TMP/stderr")
ok "installed local-ci with no executable sibling prints and keeps the full report" \
    "$rc/$(cmp -s "$TMP/stdout" "$fallback_log" && echo full)/$(grep -cE 'Passed|Skipped|boom' "$TMP/stdout")" \
    '1/full/4'

tty_result=$(FAKE_MODE=tty FAKE_ACK="$TMP/ack" python3 - "$CI" <<'PY'
import errno
import os
from pathlib import Path
import pty
import re
import subprocess
import sys

master, slave = pty.openpty()
with subprocess.Popen([sys.argv[1]], stdout=slave, stderr=slave) as ci:
    os.close(slave)
    output = b""
    while True:
        try:
            data = os.read(master, 4096)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            break
        if not data:
            break
        output += data
        if b"hook is still running" in output:
            Path(os.environ["FAKE_ACK"]).touch()
    os.close(master)
    footer = re.search(rb">> local-ci: RED log: ([^\r\n]+)", output)
    if ci.wait() == 1 and b"hook saw acknowledgment" in output and footer:
        log = Path(os.fsdecode(footer[1]))
        if log.read_text() == "hook is still running\nhook saw acknowledgment\n":
            print("streamed and kept")
PY
)
ok "terminal red streams while the hook runs and keeps its log" "$tty_result" 'streamed and kept'

# --- slots ---

SLOTS="$XDG_STATE_HOME/local-ci/slots"
declare -A PIDS

# until_ok <cmd...> — retry until it succeeds, 10 s at most.
until_ok() {
    local attempt
    for ((attempt = 0; attempt < 200; attempt++)); do
        if "$@" 2>/dev/null; then return 0; fi
        sleep .05
    done
    return 1
}

# state <lock> — held or free. It takes a free lock for an instant, so don't
# ask while a run is trying for the same one.
state() { if flock -n "$SLOTS/$1" true 2>/dev/null; then echo free; else echo held; fi; }
is() { [ "$(state "$1")" = "$2" ]; }

# hold <lock> <record> [flock option] — lock it until `drop <lock>`.
hold() {
    mkdir -p "$SLOTS"
    printf '%s' "$2" > "$SLOTS/$1"
    (
        exec 9>>"$SLOTS/$1"
        flock ${3:+"$3"} 9
        exec sleep 60
    ) &
    PIDS[$1]=$!
    until_ok is "$1" held
}
drop() {
    kill "${PIDS[$1]}"
    wait "${PIDS[$1]}" 2>/dev/null
}
# record <project> <branch> <caller> <age in seconds>
record() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(($(date +%s) - $4))"; }

# start <run> [VAR=value ...] [-- wrapper...] — local-ci in the background with
# one slot, its output, argv and markers under $TMP/<run>.*
start() {
    local run=$1 vars=()
    shift
    while [ $# -gt 0 ] && [ "$1" != -- ]; do vars+=("$1"); shift; done
    [ $# -eq 0 ] || shift
    rm -f "$TMP/$run".*
    env FAKE_MODE=green FAKE_ARGS="$TMP/$run.args" FAKE_LIST_ARGS="$TMP/$run.list" \
        FAKE_STARTED="$TMP/$run.started" FAKE_ACK="$TMP/$run.ack" LOCAL_CI_SLOTS=1 \
        "${vars[@]}" "$@" "$CI" > "$TMP/$run.stdout" 2> "$TMP/$run.stderr" &
    PIDS[$run]=$!
}
started() { until_ok test -s "$TMP/$1.started"; }
said() { until_ok grep -q "$2" "$TMP/$1.stderr"; }
gone() { ! kill -0 "$1"; }

# finish <run> — leaves its exit status in RC; a run that hangs is killed.
finish() {
    until_ok gone "${PIDS[$1]}" || kill "${PIDS[$1]}"
    wait "${PIDS[$1]}" 2>/dev/null
    RC=$?
}
# messages <run> — its stderr, with N for every count of seconds.
messages() { sed -E 's/[0-9]+s\b/Ns/g' "$TMP/$1.stderr"; }
# now_ms — by the clock local-ci times its waits with, to compare with them.
now_ms() {
    local uptime
    read -r uptime _ < /proc/uptime
    echo $((10#${uptime/./} * 10))
}

trees=0
# new_tree — a tree no run has checked, so that a merge or a post-review run has
# nothing to reuse.
new_tree() { echo "$((++trees))" > tree.txt; }

start holder FAKE_MODE=park LOCAL_CI_CALLER=agent
started holder
ok "a run holds a slot and records who it is" \
    "$(state 1) $(cut -f1-3 "$SLOTS/1" 2>/dev/null)" "held $(printf 'proj\ttask\tagent')"
touch "$TMP/holder.ack"
finish holder
ok "and lets go when it ends" "$RC $([ -e "$SLOTS/1" ] && state 1)" "0 free"

began=$(now_ms)
hold 1 "$(record other fix agent 250)"
start queued LOCAL_CI_CALLER=agent
said queued 'waiting for a slot'
waiting=$(now_ms)
sleep 1
ok "a run with no free slot starts no hook" "$([ -e "$TMP/queued.args" ] || echo queued)" queued
echo late > late.txt
git_q commit --allow-empty -m "While waiting"
released=$(now_ms)
drop 1
finish queued
ended=$(now_ms)
ok "says once what it waits for, once that it got it, and only green on stdout" \
    "$RC $(messages queued)/$(cat "$TMP/queued.stdout")" \
    "0 >> local-ci: waiting for a slot (1/1 busy): other fix agent 4m
>> local-ci: got a slot after Ns/>> local-ci: green"
ok "checks the files as they are after the wait" \
    "$([ -s "$TMP/queued.stderr" ] && grep -c -x late.txt "$TMP/queued.args")" 1
ok "logs the commit as it is after the wait" \
    "$([ -s "$TMP/queued.stderr" ] && last .commit)" "$(git rev-parse HEAD)"
wait_ms=$(last .wait_ms)
ok "logs the wait in ms" \
    "$([[ $wait_ms =~ ^[0-9]+$ ]] && ((wait_ms >= released - waiting && wait_ms <= ended - began)) && echo yes)" yes
ok "and leaves the hooks' own durations alone" \
    "$(last '[.wait_ms > 0, .steps[].ms] | join(" ")')" "true 540 12300"
rm late.txt

# Copies of the script that find the uptime in a file of ours, or nowhere.
timed=""
for uptimes in '100.00 107.50' '100.00 99.45' none; do
    rm -f "$TMP/uptime"
    [ "$uptimes" = none ] || echo "${uptimes% *} 0.00" > "$TMP/uptime"
    sed "s@/proc/uptime@$TMP/uptime@" "$CI" > "$TMP/timed-ci"
    chmod +x "$TMP/timed-ci"
    hold 1 "$(record other fix agent 250)"
    CI="$TMP/timed-ci" start queued LOCAL_CI_CALLER=agent
    said queued 'waiting for a slot'
    [ "$uptimes" = none ] || echo "${uptimes#* } 0.00" > "$TMP/uptime"
    drop 1
    finish queued
    wait_ms=$(last .wait_ms)
    if [ "$uptimes" = none ]; then
        # By the wall clock, which may step either way meanwhile.
        [[ $wait_ms =~ ^[0-9]+$ ]] && ((wait_ms < 60000)) && wait_ms=some
        timed+="$uptimes: $RC $wait_ms"
    else
        timed+="$uptimes: $RC $wait_ms $(sed -n 's/.*got a slot //p' "$TMP/queued.stderr"), "
    fi
done
ok "a wait is timed by the uptime, never below 0, and by the wall clock without one" "$timed" \
    "100.00 107.50: 0 7500 after 7s, 100.00 99.45: 0 0 after 0s, none: 0 some"

cp "$CI" "$TMP/edited-ci"
hold 1 "$(record other fix agent 250)"
CI="$TMP/edited-ci" start queued LOCAL_CI_CALLER=agent
said queued 'waiting for a slot'
echo 'exit 7' > "$TMP/edited-ci"
drop 1
finish queued
ok "an edit to the script doesn't change a run under way" \
    "$RC $(cat "$TMP/queued.stdout") $([ -e "$TMP/queued.args" ] && echo ran)" \
    "0 >> local-ci: green ran"

hold 1 "$(record other fix agent 250)"
hold 2 "$(record proj main merge 15)"
hold 3 "$(record other feat manual 7300)"
start queued -- env -u LOCAL_CI_SLOTS
said queued 'waiting for a slot'
drop 2
finish queued
ok "three slots by default, every holder named, ages in seconds only under a minute" \
    "$RC $(head -n 1 "$TMP/queued.stderr" | sed -E 's/ 1[0-9]s/ 15s/')" \
    "0 >> local-ci: waiting for a slot (3/3 busy): other fix agent 4m, proj main merge 15s, other feat manual 121m"
drop 1
drop 3

hold 1 "$(record other fix agent -60)"
start queued LOCAL_CI_CALLER=agent
said queued 'waiting for a slot'
drop 1
finish queued
ok "a holder whose record is ahead of the clock has held for 0s" "$RC $(head -n 1 "$TMP/queued.stderr")" \
    "0 >> local-ci: waiting for a slot (1/1 busy): other fix agent 0s"

# A shared lock fails the run's attempt but not its probe, as does a holder
# that leaves in between.
hold 1 "$(record other gone agent 250)" -s
hold 2 "$(record other fix agent 250)"
start queued LOCAL_CI_SLOTS=2
said queued 'waiting for a slot'
drop 1
finish queued
drop 2
ok "a holder that left is not counted" "$RC $(head -n 1 "$TMP/queued.stderr")" \
    "0 >> local-ci: waiting for a slot (1/2 busy): other fix agent 4m"

hold 1 ""
hold 2 "half a rec"
start queued LOCAL_CI_SLOTS=2
said queued 'waiting for a slot'
drop 1
finish queued
drop 2
ok "a holder with no readable record is unknown" "$RC $(messages queued)" \
    "0 >> local-ci: waiting for a slot (2/2 busy): unknown, unknown
>> local-ci: got a slot after Ns"

# local-ci on a terminal, drained until its last writer is gone.
cat > "$TMP/on-tty.py" <<'EOF'
import os
import pty
import subprocess
import sys

master, slave = pty.openpty()
with subprocess.Popen(sys.argv[1:], stdout=slave) as ci:
    os.close(slave)
    try:
        while os.read(master, 4096):
            pass
    except OSError:
        pass
sys.exit(ci.returncode)
EOF

# Post-review runs, so the waiting one needs both the lane and the slot back.
for end in killed killed-in-setup killed-on-a-terminal exited; do
    new_tree
    case $end in
        killed) start holder FAKE_MODE=park LOCAL_CI_CALLER=post-review ;;
        killed-in-setup) start holder FAKE_MODE=park-list LOCAL_CI_CALLER=post-review ;;
        killed-on-a-terminal)
            start holder FAKE_MODE=park LOCAL_CI_CALLER=post-review -- python3 "$TMP/on-tty.py" ;;
        exited) start holder FAKE_MODE=daemon LOCAL_CI_CALLER=post-review ;;
    esac
    started holder
    read -r ci_pid survivor < "$TMP/holder.started"
    [ "$end" = killed-on-a-terminal ] || ci_pid=${PIDS[holder]}
    start queued LOCAL_CI_CALLER=post-review
    said queued waiting
    if [ "$end" = exited ]; then
        touch "$TMP/holder.ack"
        until_ok test -s "$TMP/holder.started.daemon"
        survivor=$(cat "$TMP/holder.started.daemon")
    else
        kill "$ci_pid"
    fi
    finish queued
    ok "a holder that $end frees its locks under a live child" \
        "$RC $(grep -c waiting "$TMP/queued.stderr") $(kill -0 "$survivor" && echo alive)" "0 1 alive"
    touch "$TMP/holder.ack"
    [ "$end" != exited ] || kill "$survivor"
    finish holder
done

new_tree
start merge FAKE_MODE=park LOCAL_CI_CALLER=merge
started merge
ok "a merge takes a free slot before its lane" \
    "$(cut -f3 "$SLOTS/1") $([ -e "$SLOTS/merge" ] && echo lane)" "merge "
touch "$TMP/merge.ack"
finish merge

new_tree
hold 1 "$(record other fix agent 250)"
start merge1 FAKE_MODE=park LOCAL_CI_CALLER=merge
started merge1
ok "a merge doesn't wait for a slot" "$(state merge) $(cat "$TMP/merge1.stderr")" "held "
start merge2 FAKE_MODE=park LOCAL_CI_CALLER=merge
said merge2 'waiting for'
touch "$TMP/merge1.ack"
finish merge1
started merge2
ok "a second merge waits for the first" "$RC $(messages merge2)" \
    "0 >> local-ci: waiting for the merge lane: proj task merge Ns
>> local-ci: got a slot after Ns"
new_tree
start merge3 LOCAL_CI_CALLER=merge
said merge3 'waiting for'
drop 1
finish merge3
ok "or for a slot, if one frees first" "$RC $(state merge) $(cut -f3 "$SLOTS/1")" "0 held merge"
touch "$TMP/merge2.ack"
finish merge2

git_q init -b main "$TMP/other"
echo repos: [] > "$TMP/other/.pre-commit-config.yaml"
git_q -C "$TMP/other" add -A
git_q -C "$TMP/other" -c user.email=t@t -c user.name=t commit -m base
new_tree
start first FAKE_MODE=park LOCAL_CI_CALLER=post-review LOCAL_CI_SLOTS=2
started first
start second LOCAL_CI_CALLER=post-review LOCAL_CI_SLOTS=2
said second 'waiting for'
cd "$TMP/other" || exit 1
start third LOCAL_CI_CALLER=post-review LOCAL_CI_SLOTS=2
finish third
cd "$REPO" || exit 1
ok "another project's post-review run gets the slot a waiting one leaves free" \
    "$RC $([ -e "$TMP/second.args" ] || echo queued) $(cut -f1 "$SLOTS/2")$(cat "$TMP/third.stderr")" \
    "0 queued other"
touch "$TMP/first.ack"
finish first
finish second
ok "a project's second post-review run waits for its first" "$RC $(messages second)" \
    "0 >> local-ci: waiting for proj's post-review run: task Ns
>> local-ci: got the post-review lane after Ns"

new_tree
hold post-review-proj "$(record proj task-b post-review 2500)"
hold 1 "$(record other fix agent 250)"
start both LOCAL_CI_CALLER=post-review
said both 'post-review run'
waiting=$(now_ms)
sleep 1
released=$(now_ms)
drop post-review-proj
said both 'waiting for a slot'
drop 1
finish both
ok "a post-review run can wait for its lane, then for a slot" "$RC $(messages both)" \
    "0 >> local-ci: waiting for proj's post-review run: task-b 41m
>> local-ci: waiting for a slot (1/1 busy): other fix agent 4m
>> local-ci: got a slot after Ns"
ok "and logs both waits as one" \
    "$([ "$(last .wait_ms)" -ge $((released - waiting)) ] && echo yes)" yes

for count in 0 -1 x 1.5; do
    start bad LOCAL_CI_SLOTS="$count"
    finish bad
    ok "LOCAL_CI_SLOTS=$count is refused" \
        "$RC $([ -e "$TMP/bad.args" ] && echo ran)$(grep -c LOCAL_CI_SLOTS "$TMP/bad.stderr")" "2 1"
done

mkdir "$TMP/no-flock"
IFS=: read -ra path_dirs <<< "$PATH"
for dir in "${path_dirs[@]}"; do ln -s "$dir"/* "$TMP/no-flock/" 2>/dev/null; done
rm "$TMP/no-flock/flock"
hold 1 "$(record other fix agent 250)"
start uncapped PATH="$TMP/no-flock"
finish uncapped
drop 1
ok "without flock a run goes ahead uncapped and says so" \
    "$RC $(cat "$TMP/uncapped.stdout" "$TMP/uncapped.stderr")" \
    "0 >> local-ci: green
>> local-ci: no flock, running uncapped"

mkdir -p "$TMP/broken/local-ci"
touch "$TMP/broken/local-ci/slots"
start uncapped XDG_STATE_HOME="$TMP/broken"
finish uncapped
ok "so does one that can't make its lock files" "$RC $(cat "$TMP/uncapped.stderr")" \
    "0 >> local-ci: can't lock in $TMP/broken/local-ci/slots, running uncapped"

mkdir -p "$TMP/unopenable/local-ci/slots/1"
start uncapped XDG_STATE_HOME="$TMP/unopenable"
finish uncapped
ok "or can't open one that exists" "$RC $(cat "$TMP/uncapped.stderr")" \
    "0 >> local-ci: can't lock in $TMP/unopenable/local-ci/slots, running uncapped"

new_tree
hold post-review-proj "$(record proj task-b post-review 2500)"
rm -f "$SLOTS/1"
mkdir "$SLOTS/1"
start uncapped LOCAL_CI_CALLER=post-review
said uncapped 'post-review run'
drop post-review-proj
finish uncapped
rmdir "$SLOTS/1"
ok "nor claims a slot it never got after a wait" "$RC $(cat "$TMP/uncapped.stderr")" \
    "0 >> local-ci: waiting for proj's post-review run: task-b 41m
>> local-ci: can't lock in $SLOTS, running uncapped"
ok "but logs the wait" "$(last '.wait_ms > 0')" true

mkdir "$TMP/bad-flock"
printf '#!/bin/sh\nexit 71\n' > "$TMP/bad-flock/flock"
chmod +x "$TMP/bad-flock/flock"
start uncapped PATH="$TMP/bad-flock:$PATH"
finish uncapped
ok "or whose flock fails" "$RC $(cat "$TMP/uncapped.stderr")" \
    "0 >> local-ci: can't lock in $SLOTS, running uncapped"

# --- reuse ---

# run_as <caller> [VAR=value ...] — a run in the foreground, `` for no caller.
run_as() {
    local who=$1
    shift
    rm -f "$FAKE_ARGS" "$FAKE_ARGS.calls"
    env ${who:+LOCAL_CI_CALLER=$who} FAKE_MODE=green "$@" "$CI"
}
# first_run <caller> [VAR=value ...] — the log's only run.
first_run() {
    rm -f "$LOG"
    run_as "$@" >/dev/null 2>&1
}
# merge, post_review [VAR=value ...] — what such a run prints, its exit status
# and whether it called prek for hooks (`ran the hooks`) or for some by name
# (`ran .:slow`), with N for an age in seconds.
merge() { outcome merge "$@"; }
post_review() { outcome post-review "$@"; }
outcome() {
    run_as "$@" 2>&1 | sed -E 's/ [0-9]+s ago/ Ns ago/'
    echo "exit ${PIPESTATUS[0]}$([ ! -e "$FAKE_ARGS" ] || echo ", ran $(selectors "$FAKE_ARGS")")"
}
# selectors <argv file> — the hooks a run named to prek, or `the hooks`.
selectors() {
    local named
    named=$(sed -n '/^--color=never$/,/^--/{/^--/d;p}' "$1" | paste -sd' ')
    echo "${named:-the hooks}"
}
ran=">> local-ci: green
exit 0, ran the hooks"
# reused <caller> [age]
reused() { printf '>> local-ci: green (reused %s run, %s ago)\nexit 0' "$1" "${2:-Ns}"; }
# partial <caller> <ids> <full ids> [age]
partial() {
    printf '>> local-ci: green (ran %s, reused %s run for the rest, %s ago)\nexit 0, ran %s' \
        "$2" "$1" "${4:-Ns}" "$3"
}

# ends_reuse <name> <command...> — a merge reuses a green run, but no longer
# once the command has run.
ends_reuse() {
    local name=$1 before
    shift
    first_run agent
    before=$(merge)
    "$@" >/dev/null 2>&1
    ok "$name" "$before
$(merge)" "$(reused agent)
$ran"
}

# real_tree — the tree a commit of everything here would get.
real_tree() {
    rm -rf "$TMP/copy"
    cp -a . "$TMP/copy"
    (cd "$TMP/copy" && git add -A && git write-tree) 2>/dev/null
}

# edit_log <jq filter> [option...]
edit_log() {
    jq -c "${@:2}" "$1" "$LOG" > "$TMP/edited-log"
    cat "$TMP/edited-log" > "$LOG"
}
# age_log <seconds> — written that long ago, in another time zone.
age_log() { edit_log '.ts = $ts' --arg ts "$(TZ=Asia/Tokyo date -Iseconds -d "@$((EPOCHSECONDS - $1))")"; }

echo ignored.txt >> .git/info/exclude
echo ignored > ignored.txt
echo staged > staged.txt
git_q add staged.txt
echo and edited >> staged.txt
staged=$(git diff --cached)
for mode in green red; do
    first_run agent FAKE_MODE=$mode
    ok "a $mode run logs the tree a commit of everything would get" "$(last .tree)" "$(real_tree)"
    ok "and a digest of the files it checked" "$(last .files | grep -cE '^[0-9a-f]{40,}$')" 1
done
ok "with the index left alone" "$(last 'has("tree")') $(git diff --cached)" "true $staged"

# Same second, same size, not staged: git tells such an edit by the index's own mtime.
git_q config core.trustctime false
echo one > racy.txt
touch -d 2020-01-01 racy.txt
git_q add racy.txt
echo two > racy.txt
touch -d 2020-01-01 racy.txt .git/index
first_run agent
ok "the logged tree has an edit as old as the index" "$(last .tree)" "$(real_tree)"
git_q config --unset core.trustctime

first_run agent
git_q add -A
git_q commit -m "What the run checked"
ok "a dirty run's tree is that of the commit made from it" \
    "$(last '"\(.dirty) \(.tree)"')" "true $(git rev-parse 'HEAD^{tree}')"
outputs=$(find "$TMPDIR" -type f | wc -l)
ok "and a merge of the commit reuses the run" "$(merge)" "$(reused agent)"
ok "leaving no output file" "$(last 'has("reused")') $(find "$TMPDIR" -type f | wc -l)" "true $outputs"

for who in agent post-review merge ''; do
    first_run "$who"
    ok "a merge reuses a green ${who:-bare} run of its tree" "$(merge)" "$(reused "${who:-manual}")"
    ok "and logs which, with no steps and no wait" \
        "$(tail -n 1 "$LOG" | jq -cS 'del(.ts)')" \
        "$(head -n 1 "$LOG" | jq -cS '. + {caller: "merge", reused: .ts, steps: [], wait_ms: 0} | del(.ts)')"
done

first_run agent
age_log 100
source_ts=$(last .ts)
merge >/dev/null
ok "a reused run is no source for the next, nor in its way" \
    "$(merge) $(last .reused)" "$(reused agent 1m) $source_ts"

for age in '870 14m' '12600 3h' '604700 6d'; do
    first_run agent
    age_log "${age% *}"
    ok "a run from ${age% *} s ago is ${age#* } old" "$(merge)" "$(reused agent "${age#* }")"
done
ends_reuse "a run older than 7 days isn't reused" age_log 604810
ends_reuse "nor one from the future" age_log -3600
# 3 s leaves the run as long to print 0s, and room under the 5 s for a step back.
first_run agent
age_log -3
ok "unless a clock stepping back explains it" "$(run_as merge 2>&1)" \
    ">> local-ci: green (reused agent run, 0s ago)"

ends_reuse "a later red run of the same tree blocks reuse" run_as agent FAKE_MODE=red
ok "until a green one follows" "$(merge)" "$(reused merge)"

ends_reuse "an edited file ends reuse" eval 'echo more >> committed.txt'
ends_reuse "an untracked file ends reuse" eval 'echo new > new.txt'
ends_reuse "a deleted file ends reuse" rm new.txt untracked.txt
first_run agent
echo changed > ignored.txt
ok "an ignored file doesn't" "$(merge)" "$(reused agent)"
echo forced.txt >> .git/info/exclude
echo one > forced.txt
git_q add -f forced.txt
git_q commit -m "Track an ignored file"
ends_reuse "unless git tracks it" eval 'echo two >> forced.txt'
git_q worktree add --detach "$TMP/proj-hlab-1"
cd "$TMP/proj-hlab-1"
ends_reuse "in a linked worktree too" eval 'echo two >> forced.txt'
cd "$REPO"
git_q worktree remove --force "$TMP/proj-hlab-1"

first_run agent FAKE_MODE=fixer
ok "a run whose hooks changed the tree logs none" "$(last '"\(.result) \(has("files")) \(has("tree"))"')" "pass true false"
ok "so a merge of what they left runs the hooks, and can be reused itself" "$(merge)
$(merge)" "$ran
$(reused merge)"

base=$(git rev-parse main)
ends_reuse "the same tree on another base ends reuse: other files were checked" git_q branch -f main HEAD
git_q branch -f main "$base"

for var in SKIP PREK_SKIP; do
    first_run agent $var=fmt
    ok "a run with $var logs no tree" "$(last '"\(.result) \(has("files")) \(has("tree"))"')" "pass true false"
    ok "so a merge runs the hooks" "$(merge)
$(merge)" "$ran
$(reused merge)"
    ok "as does a merge with $var" "$(merge $var=fmt)
$(merge)" "$ran
$(reused merge)"
done

slow='{"id":"slow","full_id":".:slow"}'
sub_slow='{"id":"slow","full_id":"sub:slow"}'
first_run agent FAKE_LIST="[$slow]"
ok "a merge reuses a run that skipped only what it skips itself, not one that skipped a hook it runs" \
    "$(merge FAKE_LIST="[$sub_slow,$slow]") $(last '.skips | join(" ")')
$(merge)" "$(reused agent) sub:slow .:slow
$ran"
first_run agent FAKE_LIST="[$sub_slow,$slow]"
ok "even if a nested config has another by the same id" \
    "$(merge FAKE_LIST="[$sub_slow,$slow]")
$(merge FAKE_LIST="[$slow]")" "$(reused agent)
$ran"

first_run agent FAKE_NESTED=1 FAKE_LIST="[$sub_slow]"
ok "a run sees a nested config added since the last one, its hooks and what it skips of them" \
    "$(last '"\(.result) \(.skips | join(" "))"') $(sed -n '/^--skip$/{n;p}' "$FAKE_ARGS")" "fail sub:slow sub:slow"
ok "so a merge has no green run to reuse" \
    "$(merge FAKE_NESTED=1 FAKE_LIST="[$sub_slow]" | tail -n 1)" "exit 1, ran the hooks"

ends_reuse "without a log a merge runs the hooks" rm "$LOG"
ends_reuse "with an unreadable one too" chmod 200 "$LOG"
chmod 600 "$LOG"
ends_reuse "or one whose lines have no tree" edit_log 'del(.tree)'
ends_reuse "or no skips" edit_log 'del(.skips)'
ends_reuse "or with a torn line for its tree" eval 'printf "{\"tree\":\"%s\",\"resu\n" "$(last .tree)" >> "$LOG"'
first_run agent
echo '{"tree":"' >> "$LOG"
ok "a torn line for another doesn't matter" "$(merge)" "$(reused agent)"

for failure in FAKE_LIST_RC=1 FAKE_LIST= FAKE_LIST=garbage; do
    first_run agent
    ok "a merge that can't tell what it skips ($failure) runs the hooks, skipping none" "$(merge)
$(merge $failure) $(last .skips)" "$(reused agent)
$ran []"
done
ends_reuse "so does one that can't hash its tree" chmod 000 edited.txt
ok "which logs none" "$(last '"\(.result) \(has("files")) \(has("tree"))"')" "pass true false"
chmod 644 edited.txt

first_run agent
hold 1 "$(record other fix agent 250)"
hold merge "$(record other fix merge 250)"
start waiter LOCAL_CI_CALLER=merge
finish waiter
ok "a reused run waits for no slot and no lane" \
    "$RC $(messages waiter)$(sed -E 's/[0-9]+s/Ns/' "$TMP/waiter.stdout")" \
    "0 >> local-ci: green (reused agent run, Ns ago)"

new_tree
start waiter LOCAL_CI_CALLER=merge
said waiter 'waiting for'
echo late > late.txt
drop 1
finish waiter
drop merge
ok "a merge that waits checks the files as they are after the wait" \
    "$RC $(grep -c -x late.txt "$TMP/waiter.args") $(last .tree)" "0 1 $(real_tree)"

# --- a log torn by a power-off ---

# nuls <count> — what a power-off can leave at the end of the log.
nuls() { head -c "$1" /dev/zero >> "$LOG"; }
# shape — the log with a record as `<caller> run` and a NUL byte as 0. A blank
# line shows, and so does a last line without its newline: `end` is glued to it.
shape() {
    tr '\0' 0 < "$LOG" | sed -E 's/^\{"ts":.*"caller":"([a-z-]+)".*"steps":\[.*\]\}$/\1 run/'
    echo end
}

for count in 1 1096 100000; do
    first_run agent
    before=$(cat "$LOG")
    nuls "$count"
    ok "a merge reuses a run with $count NUL bytes behind it, and logs itself in their place" "$(merge)
$(shape)" "$(reused agent)
agent run
merge run
end"
    ok "with the line before them untouched" "$(last .result) $(head -n 1 "$LOG")" "pass $before"
done

rm -f "$LOG"
nuls 3
echo >> "$LOG"
run_as agent >/dev/null 2>&1
ok "NUL bytes on an earlier line stay, and hide no run from a merge" "$(merge)
$(shape)" "$(reused agent)
000
agent run
merge run
end"

for count in 0 3; do
    first_run agent
    printf '{"torn' >> "$LOG"
    nuls "$count"
    run_as agent >/dev/null 2>&1
    ok "a torn record with $count NUL bytes behind it stays, the next one on a line of its own" "$(shape)" \
        "agent run
{\"torn$(printf '%.*s' "$count" 000)
agent run
end"
done

rm -f "$LOG"
nuls 3
run_as agent >/dev/null 2>&1
ok "a log of nothing but NUL bytes ends up with just the record" "$(shape)" "agent run
end"
rm -f "$LOG"
for log in missing empty; do
    run_as agent >/dev/null 2>&1
    ok "so does a log that is $log" "$(shape)" "agent run
end"
    : > "$LOG"
done

# keeps_nuls <name> <PATH> <stderr> — a run that can't cut the NUL bytes off logs
# itself on the next line, and prints nothing about it.
keeps_nuls() {
    first_run agent
    nuls 3
    run_as agent PATH="$2" >/dev/null 2> "$TMP/stderr"
    ok "$1" "$(cat "$TMP/stderr")
$(shape)" "$3
agent run
000
agent run
end"
}
mkdir "$TMP/bad-truncate"
printf '#!/bin/sh\necho "truncate: failed" >&2\nexit 1\n' > "$TMP/bad-truncate/truncate"
chmod +x "$TMP/bad-truncate/truncate"
keeps_nuls "without flock NUL bytes stay, on a line of their own" "$TMP/no-flock" \
    ">> local-ci: no flock, running uncapped"
keeps_nuls "or when flock fails" "$TMP/bad-flock:$PATH" ">> local-ci: can't lock in $SLOTS, running uncapped"
keeps_nuls "or when cutting them off does" "$TMP/bad-truncate:$PATH" ""

first_run agent
chmod 200 "$LOG"
run_as agent >/dev/null 2> "$TMP/stderr"
chmod 600 "$LOG"
ok "a log that can't be read gets the record all the same, and no blank line" "$(cat "$TMP/stderr")$(shape)" \
    "agent run
agent run
end"

# waits_for_log — a process is waiting for the lock on the log.
waits_for_log() { grep -qE -- "-> FLOCK .*:$(stat -c %i "$LOG") " /proc/locks; }
first_run agent
nuls 3
(
    exec 9>>"$LOG"
    flock 9
    exec sleep 60
) &
PIDS[log]=$!
until_ok is ../proj.jsonl held
start waiter LOCAL_CI_CALLER=merge FAKE_LIST=garbage
until_ok waits_for_log
during=$(shape)
printf '\n{"another":"run"}\n' >> "$LOG"
drop log
finish waiter
ok "a run waits for the lock on the log, and cuts nothing off that was added meanwhile" "$during
$RC $(shape)" "agent run
000end
0 agent run
000
{\"another\":\"run\"}
merge run
end"

# --- post-review reuse ---

for who in agent post-review merge ''; do
    first_run "$who"
    ok "a post-review run with nothing left to run reuses a green ${who:-bare} run of its tree" \
        "$(post_review)" "$(reused "${who:-manual}")"
    ok "and logs it as a merge does" \
        "$(tail -n 1 "$LOG" | jq -cS 'del(.ts)')" \
        "$(head -n 1 "$LOG" | jq -cS '. + {caller: "post-review", reused: .ts, steps: [], wait_ms: 0} | del(.ts)')"
done
source_ts=$(head -n 1 "$LOG" | jq -r .ts)
again="$(post_review) $(last .reused)"
sed -i 1d "$LOG"
ok "which is not in the way of the next, nor a source for it once alone" "$again
$(post_review)" "$(reused manual) $source_ts
$ran"

first_run agent
hold post-review-proj "$(record proj task-b post-review 2500)"
hold 1 "$(record other fix agent 250)"
start waiter LOCAL_CI_CALLER=post-review
finish waiter
drop 1
drop post-review-proj
ok "it waits for no slot and no lane" \
    "$RC $(messages waiter)$(sed -E 's/[0-9]+s/Ns/' "$TMP/waiter.stdout")" \
    "0 >> local-ci: green (reused agent run, Ns ago)"

merge_only='{"id":"land","full_id":".:land"}'
first_run post-review
all_files=$(sed -n '/^--files$/,$p' "$FAKE_ARGS")
first_run agent FAKE_LIST="[$sub_slow,$merge_only,$slow]"
age_log 870
ok "a post-review run runs only the hooks the green run left out and it runs itself" \
    "$(post_review FAKE_LIST="[$merge_only]")" "$(partial agent "slow, slow" "sub:slow .:slow" 14m)"
ok "on the files of a full run, skipping none by name" \
    "$(sed -n '3,$p' "$FAKE_ARGS")" \
    "$(printf '%s\n' prek run --refresh --hook-stage manual --verbose --color=never sub:slow .:slow "$all_files")"
ok "and logs what a full run would, plus the run it stands on and the hooks it ran" \
    "$(tail -n 1 "$LOG" | jq -cS 'del(.ts)')" \
    "$(head -n 1 "$LOG" | jq -cS '. + {caller: "post-review", reused: .ts, only: ["sub:slow", ".:slow"], skips: [".:land"],
        steps: [{step: "slow", result: "pass", ms: 1000}, {step: "slow", result: "pass", ms: 1000}, {step: "land", result: "skip"}]}
        | del(.ts)')"

# age_source <seconds> — the run a partial one stands on is that old.
age_source() {
    edit_log 'if .reused then .reused = $ts else .ts = $ts end' \
        --arg ts "$(date -Iseconds -d "@$((EPOCHSECONDS - $1))")"
}
age_source 870
ok "a merge that skips what it skipped reuses it, one that doesn't runs every hook" \
    "$(merge FAKE_LIST="[$merge_only]")
$(merge) $(last 'has("reused")')" "$(reused post-review)
$ran false"

# The two share their id, so only prek's report tells which of them ran.
first_run agent FAKE_LIST="[$sub_slow,$slow]"
ok "a partial run names only the hooks that had files to check" \
    "$(post_review FAKE_NO_FILES=sub:slow) $(last '"\(.only | join(" ")), \(.steps | length) step"')" \
    "$(partial agent slow "sub:slow .:slow") sub:slow .:slow, 1 step"
first_run agent FAKE_LIST="[$sub_slow,$slow]"
ok "and claims no run when none had, yet is one to stand on" \
    "$(post_review FAKE_NO_FILES="sub:slow .:slow") $(last '"\(.only | join(" ")), \(.steps | length) steps"')
$(merge)" \
    ">> local-ci: green (no files for slow, slow, reused agent run for the rest, Ns ago)
exit 0, ran sub:slow .:slow sub:slow .:slow, 0 steps
$(reused post-review)"

# partial_run [VAR=value ...] — the log's only runs: an agent run that left out
# a hook, and the post-review run that made up for it.
partial_run() {
    first_run agent FAKE_LIST="[$slow]"
    run_as post-review "$@" >/dev/null 2>&1
}
partial_run
age_source 870
source_ts=$(head -n 1 "$LOG" | jq -r .ts)
for who in merge post-review; do
    ok "a $who run reuses a partial run" "$(outcome "$who") $(last '"\(.reused) \(has("only"))"')" \
        "$(reused post-review) $source_ts false"
done

for who in merge post-review; do
    partial_run
    age_source 604700
    before=$(outcome "$who")
    partial_run
    age_source 604810
    ok "a $who run gives the age of the partial run it reuses, but not once the run under that is over 7 days old" \
        "$before
$(outcome "$who") $(last 'has("reused")')" "$(reused post-review)
$ran false"
done

for who in merge post-review; do
    first_run agent FAKE_LIST="[$slow]"
    run_as post-review FAKE_MODE=red > "$TMP/stdout" 2> "$TMP/stderr"
    ok "a partial run whose hook fails is red like any other" \
        "$? $(grep -c '^slow.*Failed$' "$TMP/stdout") $(sed -E 's/log: .*/log/' "$TMP/stderr") $(selectors "$FAKE_ARGS")" \
        "1 1 >> local-ci: RED log .:slow"
    ok "and logs so, after which a $who run runs every hook" \
        "$(last '"\(.result) \(.only) \(has("reused")) \([.steps[] | .step, .result])"')
$(outcome "$who") $(last 'has("reused")')" \
        "fail [\".:slow\"] true [\"slow\",\"fail\"]
$ran false"
done
partial_run FAKE_MODE=fixer
ok "a partial run whose hook changed the tree logs none" "$(last '"\(.result) \(has("only")) \(has("tree"))"')" "pass true false"

# ends_partial <name> <command...> — a post-review run runs just the hook a
# green run left out, but every hook once the command has run, or with the
# VAR=value in after_vars.
after_vars=()
ends_partial() {
    local name=$1 before after
    shift
    first_run agent FAKE_LIST="[$slow]"
    before=$(post_review)
    first_run agent FAKE_LIST="[$slow]"
    "$@" >/dev/null 2>&1
    after=$(post_review "${after_vars[@]}")
    chmod 600 "$LOG"
    ok "a post-review run has nothing to stand on: $name" "$before
$after $(last '"\(has("reused")) \(has("only"))"')" "$(partial agent slow .:slow)
$ran false false"
}
ends_partial "an edited file" eval 'echo more >> committed.txt'
ends_partial "another file list" git_q branch -f main HEAD
git_q branch -f main "$base"
ends_partial "a red run since" run_as agent FAKE_MODE=red
ends_partial "a run older than 7 days" age_log 604810
ends_partial "a run from the future" age_log -3600
for left_out in '' "$slow"; do
    first_run agent FAKE_LIST="[$left_out]"
    age_log -3
    ok "but it stands on one a few seconds ahead of the clock that left out '$left_out'" \
        "$(run_as post-review 2>&1)" \
        ">> local-ci: green (${left_out:+ran slow, }reused agent run${left_out:+ for the rest}, 0s ago)"
done
ends_partial "no log" rm "$LOG"
ends_partial "a torn line for its tree" eval 'printf "{\"tree\":\"%s\",\"resu\n" "$(last .tree)" >> "$LOG"'
ends_partial "a run that logged no tree" edit_log 'del(.tree)'
ends_partial "a run that logged no skips" edit_log 'del(.skips)'
ends_partial "an unreadable log" chmod 200 "$LOG"
ends_partial "a tree it can't hash" chmod 000 edited.txt
chmod 644 edited.txt
for failure in FAKE_LIST_RC=1 FAKE_LIST=garbage SKIP=fmt PREK_SKIP=fmt; do
    after_vars=("$failure")
    ends_partial "$failure" true
done

# What a run that had to wait for its lane does with the source it finds then.
decided=""
for change in none edited green; do
    first_run agent FAKE_LIST="[$slow]"
    hold post-review-proj "$(record proj task-b post-review 2500)"
    start waiter LOCAL_CI_CALLER=post-review
    said waiter 'waiting for'
    case $change in
        edited) echo late >> late.txt ;;
        green) run_as '' >/dev/null 2>&1 ;;
    esac
    drop post-review-proj
    finish waiter
    decided+="$change: $RC $(sed -E 's/[0-9]+s ago/Ns ago/' "$TMP/waiter.stdout")
  ran $([ -e "$TMP/waiter.args" ] && selectors "$TMP/waiter.args" || echo none), $(last \
        '"waited \(.wait_ms > 0), reused \(has("reused")), only \(.only), \(.steps | length) steps"')
  $(messages waiter | tail -n +2)
"
    [ "$change" != edited ] ||
        decided+="  late.txt checked $(grep -c -x late.txt "$TMP/waiter.args"), tree $(last .tree)
"
done
ok "a post-review run decides on the tree and the log as they are after its wait" "$decided" \
    "none: 0 >> local-ci: green (ran slow, reused agent run for the rest, Ns ago)
  ran .:slow, waited true, reused true, only [\".:slow\"], 1 steps
  >> local-ci: got the post-review lane after Ns
edited: 0 >> local-ci: green
  ran the hooks, waited true, reused false, only null, 2 steps
  >> local-ci: got a slot after Ns
  late.txt checked 1, tree $(real_tree)
green: 0 >> local-ci: green (reused manual run, Ns ago)
  ran none, waited true, reused true, only null, 0 steps
  >> local-ci: got the post-review lane after Ns
"

asked=""
for who in merge post-review; do
    new_tree
    hold 1 "$(record other fix agent 250)"
    hold merge "$(record other fix merge 250)"
    start waiter LOCAL_CI_CALLER="$who"
    said waiter 'waiting for'
    asked+="$who: waiting $([ -e "$TMP/waiter.list" ] && echo yes || echo no), "
    drop 1
    finish waiter
    drop merge
    asked+="after $RC $([ -e "$TMP/waiter.list" ] && echo yes || echo no). "
done
ok "on a new tree neither asks prek what it skips before it has its locks" "$asked" \
    "merge: waiting no, after 0 yes. post-review: waiting no, after 0 yes. "

# --- a post-review run's own caller-scoped hook ---

mutants='{"id":"mutants","full_id":".:mutants"}'
# own_run [VAR=value ...] — a post-review run with nothing to stand on, in a repo
# with such a hook and one it skips: its exit status, what it prints and logs.
own_run() {
    rm -f "$LOG"
    run_as post-review FAKE_SCOPED=.:mutants FAKE_LIST="[$merge_only]" "$@" > "$TMP/stdout" 2> "$TMP/stderr"
    echo "exit $?"
    cat "$TMP/stdout"
    sed "s@$TMPDIR/local-ci-proj\..*@<log>@" "$TMP/stderr"
    jq -r '"\(.result), skips \(.skips | join(" ")), tree \(has("tree")): \([.steps[] | "\(.step) \(.result)"] | join(", "))"' "$LOG"
}
# red_log — the statuses in the log a red own_run named.
red_log() { grep -oE 'Passed$|Failed$' "$(sed -n 's/^>> local-ci: RED log: //p' "$TMP/stderr")" | paste -sd' '; }
# calls [run] — its `prek run` calls, with only what they select or skip.
calls() {
    local file=$FAKE_ARGS.calls
    [ $# -eq 0 ] || file=$TMP/$1.args.calls
    sed -E 's/^run --refresh --hook-stage manual --verbose --color=never ?//; s/ ?--files.*//; s/^$/every hook/' "$file"
}

ok "a post-review run with a hook of its own: green" "$(own_run)" \
    "exit 0
>> local-ci: green
pass, skips .:land, tree true: fmt pass, cargo-test pass, mutants pass, land skip"
logs=$(find "$TMPDIR" -type f | wc -l)
ok "red in another hook, which prek stops at" "$(own_run FAKE_MODE=red)" \
    "exit 1
cargo test...............................................................Failed
- hook id: cargo-test
- duration: 12.30s
- exit code: 101
  boom
>> local-ci: RED log: <log>
fail, skips .:land, tree true: fmt pass, cargo-test fail, land skip"
ok "red in its own, with every hook's output in one log" \
    "$(own_run FAKE_MODE=red-scoped)
$(red_log), $(($(find "$TMPDIR" -type f | wc -l) - logs)) logs of 2 runs" \
    "exit 1
mutants....Failed
- hook id: mutants
- duration: 1.00s
>> local-ci: RED log: <log>
fail, skips .:land, tree true: fmt pass, cargo-test pass, mutants fail, land skip
Passed Passed Passed Failed, 2 logs of 2 runs"
new_tree
start tty FAKE_MODE=red-scoped FAKE_SCOPED=.:mutants LOCAL_CI_CALLER=post-review -- python3 "$TMP/on-tty.py"
finish tty
cp "$TMP/tty.stderr" "$TMP/stderr"
ok "on a terminal too" "$RC $(red_log)" "1 Passed Passed Passed Failed"
for mode in fixer fixer-scoped; do
    ok "a $mode's change leaves the tree out of its log line" "$(own_run FAKE_MODE=$mode | tail -n 1)" \
        "pass, skips .:land, tree false: fmt pass, cargo-test pass, mutants pass, land skip"
done

new_tree
start holder FAKE_MODE=park FAKE_SCOPED=.:mutants LOCAL_CI_CALLER=post-review
started holder
start queued LOCAL_CI_CALLER=agent
said queued 'waiting for'
ok "it holds a slot in the other hooks" "$(state post-review-proj) $(messages queued)" \
    "held >> local-ci: waiting for a slot (1/1 busy): proj task post-review Ns"
touch "$TMP/holder.ack"
finish holder
finish queued

# one_call <caller> [VAR=value ...] — how a run that holds its slot throughout
# goes: the slot while it is in prek, its exit status and its calls.
one_call() {
    local who=$1 held
    shift
    rm -f "$LOG"
    start holder FAKE_MODE=park ${who:+LOCAL_CI_CALLER=$who} "$@"
    started holder
    held=$(state 1)
    touch "$TMP/holder.ack"
    finish holder
    echo "$held $RC $(calls holder)"
}
for who in agent merge ''; do
    ok "${who:-a bare} run holds its slot through its one call of prek" \
        "$(one_call "$who" FAKE_SCOPED=.:mutants FAKE_LIST="[$mutants]")" "held 0 --skip .:mutants"
done
ok "so does a post-review run without a hook of its own" \
    "$(one_call post-review FAKE_LIST="[$merge_only]")" "held 0 --skip .:land"
for failure in FAKE_SCOPED_RC=1 FAKE_SCOPED_LIST= FAKE_SCOPED_LIST=garbage; do
    ok "or one that can't tell whether it has ($failure)" \
        "$(one_call post-review FAKE_SCOPED=.:mutants FAKE_LIST="[$merge_only]" $failure)" "held 0 --skip .:land"
done
ok "or what it skips" \
    "$(one_call post-review FAKE_SCOPED=.:mutants FAKE_LIST=garbage)" "held 0 every hook"

# prek ignores SKIP and PREK_SKIP once it is given a --skip, which the fake
# doesn't model: what they name has to be in the call.
for who in agent merge ''; do
    ok "${who:-a bare} run's call skips what SKIP names beside another caller's hook" \
        "$(one_call "$who" FAKE_SCOPED=.:mutants FAKE_LIST="[$mutants]" SKIP=fmt)" \
        "held 0 --skip .:mutants --skip fmt"
done
ok "or alone, when prek can't list those" \
    "$(one_call agent FAKE_LIST=garbage SKIP=fmt)" "held 0 --skip fmt"
ok "PREK_SKIP wins over SKIP, even empty" \
    "$(one_call agent FAKE_LIST="[$mutants]" SKIP=fmt PREK_SKIP=cargo-test)
$(one_call agent FAKE_LIST="[$mutants]" SKIP=fmt PREK_SKIP=)" \
    "held 0 --skip .:mutants --skip cargo-test
held 0 --skip .:mutants"
ok "a list is split on commas and trimmed, its empty entries dropped" \
    "$(one_call agent FAKE_LIST="[$mutants]" SKIP=" fmt , .:land,,")" \
    "held 0 --skip .:mutants --skip fmt --skip .:land"

own_run > /dev/null
ok "prek runs a post-review run's own hook last, in a call of its own" "$(calls)" \
    "--skip .:land --skip .:mutants
.:mutants"
ok "having told which it is" "$(sed -n '4,$p' "$FAKE_LIST_ARGS" | paste -sd' ')" \
    "list --refresh --hook-stage manual --output-format json --require-group caller-scoped --require-group post-review"
own_run FAKE_MODE=red > /dev/null
ok "but not after a red one" "$(calls)" "--skip .:land --skip .:mutants"
for var in SKIP PREK_SKIP; do
    own_run $var=fmt > /dev/null
    ok "with $var set, the call for the rest skips what that names too" "$(calls)" \
        "--skip .:land --skip .:mutants --skip fmt
.:mutants"
done
# prek's list leaves out what the variables skip.
own_run SKIP=mutants FAKE_SCOPED_LIST='[]' > /dev/null
ok "and has no second call when that is its own hook" "$(calls)" "--skip .:land --skip mutants"

# locks — the state of the slot and the lane.
locks() { echo "slot $(state 1), lane $(state post-review-proj)"; }

new_tree
start holder FAKE_MODE=park-scoped FAKE_SCOPED=.:mutants LOCAL_CI_CALLER=post-review
started holder
during=$(locks)
start other LOCAL_CI_CALLER=agent
finish other
during+=", other $RC $(cat "$TMP/other.stderr")"
touch "$TMP/holder.ack"
finish holder
ok "it runs its own hook holding just the lane, so another caller's run waits for nothing" \
    "$during, $RC $(cat "$TMP/holder.stdout" "$TMP/holder.stderr")" \
    "slot free, lane held, other 0 , 0 >> local-ci: green"

new_tree
start holder FAKE_MODE=park-scoped FAKE_SCOPED=.:mutants SKIP=fmt LOCAL_CI_CALLER=post-review
started holder
during=$(locks)
touch "$TMP/holder.ack"
finish holder
ok "with SKIP set too" "$during, $RC" "slot free, lane held, 0"

new_tree
start holder FAKE_MODE=park-scoped FAKE_SCOPED=.:mutants LOCAL_CI_CALLER=post-review
started holder
read -r _ survivor < "$TMP/holder.started"
during=$(locks)
kill "${PIDS[holder]}"
finish holder
ok "killed there, it frees the lane under a live child" \
    "$during, then $(locks), child $(kill -0 "$survivor" && echo alive)" \
    "slot free, lane held, then slot free, lane free, child alive"
touch "$TMP/holder.ack"

new_tree
first_run agent FAKE_LIST="[$mutants]"
hold 1 "$(record other fix agent 250)"
start holder FAKE_MODE=park LOCAL_CI_CALLER=post-review
started holder
drop 1
ok "a partial run waits for no slot, and holds just the lane" \
    "$(calls holder), $(locks)$(cat "$TMP/holder.stderr")" ".:mutants, slot free, lane held"
touch "$TMP/holder.ack"
finish holder

# wait_past_green [VAR=value ...] — a post-review run, `waiter`, gets a slot after
# waiting while such an agent run of its tree went green.
wait_past_green() {
    new_tree
    hold 1 "$(record other fix agent 250)"
    start waiter FAKE_MODE=park LOCAL_CI_CALLER=post-review
    said waiter 'waiting for'
    run_as agent "$@" > /dev/null 2>&1
    drop 1
}
waited=">> local-ci: waiting for a slot (1/1 busy): other fix agent 4m
>> local-ci: got a slot after Ns"
wait_past_green FAKE_LIST="[$mutants]"
started waiter
during="$(calls waiter), $(locks)"
touch "$TMP/waiter.ack"
finish waiter
ok "a run that turns partial once it has a slot lets that go" "$during, $RC
$(messages waiter)" ".:mutants, slot free, lane held, 0
$waited"
wait_past_green
finish waiter
ok "one that turns reused runs nothing" \
    "$([ -e "$TMP/waiter.args" ] && echo ran) $RC $(sed -E 's/[0-9]+s ago/Ns ago/' "$TMP/waiter.stdout")
$(messages waiter)" " 0 $(reused agent | head -n 1)
$waited"

new_tree
start uncapped PATH="$TMP/no-flock" FAKE_SCOPED=.:mutants LOCAL_CI_CALLER=post-review
finish uncapped
ok "without flock too its own hook comes last" "$RC $(cat "$TMP/uncapped.stderr")
$(calls uncapped)" "0 >> local-ci: no flock, running uncapped
--skip .:mutants
.:mutants"

# On the base branch with a clean tree nothing is changed, yet CI still runs.
git_q stash -u
git_q switch main
FAKE_MODE=green "$CI" >/dev/null 2>&1
ok "base branch, clean: runs" "$?" 0
ok "base branch, clean: no files" "$(sed -n '/^--files$/,$p' "$FAKE_ARGS" | tail -n +2 | wc -l)" 0
ok "base branch, clean: a merge reuses the run" "$(merge)" "$(reused manual)"

# Given no selection at all, prek stashes unstaged changes and checks the tree
# with the deleted file back in place.
git_q switch -c deletion
rm untouched.txt
FAKE_MODE=green "$CI" >/dev/null 2>&1
ok "an unstaged deletion alone: runs on an explicit empty selection" \
    "$? $(grep -A 1 -x -- '--files.*' "$FAKE_ARGS" | paste -sd' ')" "0 --files0-from /dev/null"

# A listing that fails is no empty list.
before=$(wc -l < "$LOG")
out=$(
    git() { [ "$1" != diff ] || return 128; command git "$@"; }
    export -f git
    FAKE_MODE=green "$CI" 2>&1
)
ok "a failed file listing: exits 1, says so" "$? $out" "1 local-ci: can't list the changed files"
ok "a failed file listing: logs nothing" "$(wc -l < "$LOG")" "$before"

UNBORN="$TMP/unborn"
mkdir -p "$UNBORN"
git -C "$UNBORN" init -q
echo repos: [] > "$UNBORN/.pre-commit-config.yaml"
echo new > "$UNBORN/staged.txt"
git -C "$UNBORN" add -A
(cd "$UNBORN" && FAKE_MODE=green "$CI" > "$TMP/stdout" 2> "$TMP/stderr")
ok "no commits yet: green" "$? $(cat "$TMP/stdout")" "0 >> local-ci: green"
ok "no commits yet: checks the staged files" \
    "$(sed -n '/^--files$/,$p' "$FAKE_ARGS" | tail -n +2 | paste -sd' ')" ".pre-commit-config.yaml staged.txt"
unborn_last() { LOG="$XDG_STATE_HOME/local-ci/unborn.jsonl" last "$1"; }
ok "no commits yet: logs the run" \
    "$(unborn_last '"\(.result) \(.caller) \(.branch) \(.dirty) \(.tree)"')" \
    "pass manual $(git -C "$UNBORN" symbolic-ref --short HEAD) true $(git -C "$UNBORN" write-tree)"
ok "no commits yet: logs a digest of the files" "$(unborn_last .files | grep -cE '^[0-9a-f]{40,}$')" 1
ok "no commits yet: logs no commit" "$(unborn_last 'has("commit")')" false
ok "no commits yet: no git error" "$(grep -c '^fatal:' "$TMP/stderr")" 0

# No config, no CI: exit 3, and nothing logged.
NOCFG="$TMP/bare"
mkdir -p "$NOCFG"
git -C "$NOCFG" init -q
before=$(wc -l < "$LOG")
(cd "$NOCFG" && FAKE_MODE=green "$CI" >/dev/null 2>&1)
ok "no config exits 3" "$?" 3
ok "no config logs nothing" "$(wc -l < "$LOG")" "$before"

# run_fresh <dir> — a run there: its output, its exit code, and the locks it
# leaves behind in a fresh state dir.
run_fresh() {
    rm -rf "$TMP/fresh"
    (cd "$1" && FAKE_MODE=green XDG_STATE_HOME="$TMP/fresh" "$CI" 2>&1)
    echo "exit $?"
    ls "$TMP/fresh/local-ci/slots" 2>/dev/null
}
ok "a run with a local CI takes a slot" "$(run_fresh "$REPO")" ">> local-ci: green
exit 0
1"
ok "no config: says only that, takes no slot" "$(run_fresh "$NOCFG")" \
    "local-ci: no .pre-commit-config.yaml, no local CI
exit 3"
mkdir "$TMP/no-repo"
ok "outside a repo: says only that, takes no slot" "$(run_fresh "$TMP/no-repo")" \
    "local-ci: not in a git repo, no local CI
exit 3"

report
