#!/usr/bin/env bash
set -uo pipefail

if [[ ${1:-} == --help ]]; then
    echo "Test sweep scheduling, forced runs, and the sync trigger."
    echo "Usage: test-sweep.sh"
    exit 0
fi

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$TEST_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$TEST_DIR/.." && pwd)
SWEEP="$PUBLIC_DIR/scripts/sweep.sh"
SYNC="$PUBLIC_DIR/scripts/sync.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export SWEEP_TEST_DIR=$TMP HOME="$TMP/home" TASKS_ROOT="$TMP/tasks"
export XDG_RUNTIME_DIR="$TMP/run" XDG_CONFIG_HOME="$HOME/.config"
export CLAUDE_STUB_DIR="$TMP" CLAUDE_STUB_SCRIPT="$TEST_DIR/claude-stub.sh"
export SWEEP_TEST_SCRIPT="$SWEEP" SYNC_SSH_BASE=ssh
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export PATH="$TMP/bin:$PATH"
unset LAB_CONF LAB_PROJECTS LAB_ALPHA_CHECKOUT LAB_BETA_CHECKOUT LAB_GHOST_CHECKOUT
unset CLAUDE_CONFIG_DIR CLAUDE_STUB_LOG

CONF="$HOME/.config/dotfiles/sweeps.conf"
USAGE="$HOME/.cache/claude-usage.json"
STATE="$HOME/.local/state/sweeps"
STORE="$HOME/repos/context"
DOTFILES="$HOME/repos/dotfiles"
TODAY=$(date +%F)
SIX_DAYS=$(date -d '6 days ago' +%F)
SEVEN_DAYS=$(date -d '7 days ago' +%F)
NINE_DAYS=$(date -d '9 days ago' +%F)

mkdir -p "$TMP/bin" "$TASKS_ROOT" "$XDG_RUNTIME_DIR" "$HOME/.cache" "$(dirname "$CONF")" \
    "$STORE"/{alpha,beta,ghost} "$HOME/repos/alpha" "$TMP/beta checkout" "$DOTFILES"

init_checkout() (
    cd "$1" || exit 1
    git init -q -b main && printf 'base\n' > tracked && git add tracked && git commit -qm Base
)
for checkout in "$HOME/repos/alpha" "$TMP/beta checkout" "$DOTFILES"; do
    init_checkout "$checkout" || exit 1
done
printf 'LAB_BETA_CHECKOUT=%q\n' "$TMP/beta checkout" > "$(dirname "$CONF")/lab.conf"
cat > "$TMP/bin/sweep.sh" <<'EOF'
#!/usr/bin/env bash
if [[ -z ${SWEEP_TEST_DONE:-} ]]; then
    exec "$SWEEP_TEST_SCRIPT" "$@"
fi
rc=0
"$SWEEP_TEST_SCRIPT" "$@" || rc=$?
printf '%s\n' "$rc" > "$SWEEP_TEST_DONE"
exit "$rc"
EOF

cat > "$TMP/bin/context-sync.sh" <<'EOF'
#!/usr/bin/env bash
touch "$SWEEP_TEST_DIR/context-synced"
for fd in /proc/$$/fd/*; do readlink "$fd"; done | grep -c sweep.lock >> "$SWEEP_TEST_DIR/sync-lock-fds"
[[ ${SWEEP_SYNC_FAIL:-0} != 1 ]] || exit 1
if [[ $(wc -l < "$SWEEP_TEST_DIR/sync-lock-fds") == 2 ]]; then
    case ${SWEEP_SYNC_CHANGE:-} in
        ledger)
            printf -- '- %s quality — modules: src — filed: none\n' "$(date +%F)" \
                >> "$HOME/repos/context/beta/SWEEPS.md"
            ;;
        clean) rm "$HOME/repos/alpha/dirty" ;;
    esac
fi
EOF
cat > "$TMP/bin/taskania" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $1 == list && $2 == --project && $4 == --ids && $5 == --no-header && $6 == --status ]]
project=$3
shift 6
[[ $* == 'todo planning planned active stale' ]]
if readlink /proc/$$/fd/* | grep -q sweep.lock; then exit 2; fi
printf '%s\n' "$project" >> "$SWEEP_TEST_DIR/task-list"
[[ ${SWEEP_LIST_FAIL:-0} != 1 ]]
shopt -s nullglob
for status; do
    for file in "$TASKS_ROOT/$project/$status/"*.md; do
        name=${file##*/}
        printf '%s\n' "${name%.md}"
    done
done
EOF
cat > "$TMP/bin/fable-usage.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $* == --refresh ]]
if readlink /proc/$$/fd/* | grep -q sweep.lock; then exit 2; fi
runs=$(wc -l < "$CLAUDE_STUB_DIR/claude.log")
printf '%s\n' "$runs" >> "$SWEEP_TEST_DIR/usage-refresh"
case ${SWEEP_REFRESH:-} in
    fail) exit 1 ;;
    raise)
        percent=65
        [[ $runs == 0 ]] || percent=80.5
        printf '{"limits":[{"kind":"weekly_all","percent":%s,"resets_at":null}]}\n' "$percent" \
            > "$HOME/.cache/claude-usage.json"
        ;;
esac
EOF
cat > "$DOTFILES/dotfiles_install.py" <<'EOF'
#!/usr/bin/env bash
echo "installed fixture"
EOF
cat > "$TMP/bin/claude-update.sh" <<'EOF'
#!/usr/bin/env bash
echo "updated fixture"
exit "${SWEEP_SYNC_EXIT:-0}"
EOF
cat > "$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$TMP/bin/claude" <<'EOF'
#!/usr/bin/env bash
set -eu
"$CLAUDE_STUB_SCRIPT" "$@"
[[ $1 == -p ]]
printf '%s\n' "${CLAUDE_CODE_EFFORT_LEVEL-unset}" > "$SWEEP_TEST_DIR/claude-effort"
read -r skill project flag _ <<< "$2"
kind=${skill#/}
[[ $kind != *-sweep ]] || kind=${kind%-sweep}
sweep_dir=$SWEEP_TEST_DIR
mode=${SWEEP_TEST_MODE:-}
[[ -z ${SWEEP_TEST_KIND:-} || $kind == "$SWEEP_TEST_KIND" ]] || mode=
case $mode in
    block)
        printf '%s\n' "$PWD" "$(ps -o sid= -p "$$" | tr -d ' ')" \
            "$(readlink /proc/$$/fd/0)" "${TMUX-unset}/${TMUX_PANE-unset}/${LAB_PANE_ID-unset}/${JUST_CALLER_PANE-unset}/${CLAUDECODE-unset}" \
            "$(cat "$XDG_RUNTIME_DIR/dotfiles-sync.done" 2>/dev/null || true)" \
            "$(for fd in /proc/$$/fd/*; do readlink "$fd"; done | grep -c sweep.lock)" \
            "$GIT_SSH_COMMAND" > "$sweep_dir/started"
        for ((i=0; i<100; i++)); do
            [[ ! -e "$sweep_dir/release" ]] || break
            sleep .05
        done
        ;;
    change-head) git commit --allow-empty -qm 'Changed by sweep fixture' ;;
    change-file) printf 'changed\n' > tracked ;;
    change-untracked) printf 'changed\n' > untracked ;;
    close-task) rm "$TASKS_ROOT/alpha/todo/N108-first.md" ;;
    rollover) printf '2010-01-08\n' > "$SWEEP_TEST_CLOCK" ;;
    transcript)
        session=${!#}
        [[ ${@: -2:1} == --session-id && $session =~ ^[[:xdigit:]-]{36}$ ]]
        dir="$CLAUDE_CONFIG_DIR/projects/project path"
        mkdir -p "$dir/$session/subagents"
        cat > "$dir/$session.jsonl" <<'JSONL'
{"type":"assistant","message":{"id":"a","usage":{"input_tokens":2,"output_tokens":3,"cache_creation_input_tokens":5,"cache_read_input_tokens":7}}}
{"type":"assistant","message":{"id":"a","usage":{"input_tokens":2,"output_tokens":3,"cache_creation_input_tokens":5,"cache_read_input_tokens":7}}}
{"type":"user","message":{"id":"b","usage":{"input_tokens":999}}}
{"type":"assistant","message":{"id":"b","usage":{"input_tokens":11,"output_tokens":13,"cache_creation_input_tokens":17,"cache_read_input_tokens":19}}}
JSONL
        printf '{"type":"assistant","message":' >> "$dir/$session.jsonl"
        cat > "$dir/$session/subagents/one.jsonl" <<'JSONL'
{"type":"assistant","message":{"id":"a","usage":{"input_tokens":23,"output_tokens":29,"cache_creation_input_tokens":31,"cache_read_input_tokens":37}}}
{"type":"assistant","message":{"id":"a","usage":{"input_tokens":23,"output_tokens":29,"cache_creation_input_tokens":31,"cache_read_input_tokens":37}}}
JSONL
        cat > "$dir/$session/subagents/two.jsonl" <<'JSONL'
{"type":"assistant","message":{"id":"a","usage":{"output_tokens":41}}}
JSONL
        sleep 1
        ;;
esac
echo "fixture output for $project $kind"
if [[ $mode == report-failure ]]; then
    echo "Sweep failed: reviewer left no report"
elif [[ $mode != fail && ( $kind != qa-context || $flag == --file ) ]]; then
    printf -- '- %s %s — filed: none\n' "$(date +%F)" "$kind" >> "$HOME/repos/context/$project/SWEEPS.md"
fi
exit "${SWEEP_CLAUDE_EXIT:-0}"
EOF
chmod +x "$TMP/bin/"{sweep.sh,context-sync.sh,taskania,fable-usage.sh,claude-update.sh,ssh,claude} "$DOTFILES/dotfiles_install.py"

add_ledger_line() {
    local day=$1 kind=$2 project=$3 detail
    case $kind in
        quality) detail='modules: src, tests' ;;
        qa-context) detail='commits: glossary rules (4), superseded ADRs (1)' ;;
        test-bloat) detail='area: src (1200 lines)' ;;
        test-echo) detail='files: tests/parse.rs (310 lines), src/lib.rs (95 lines)' ;;
        claude-md) detail='files: CLAUDE.md (94 lines), src/CLAUDE.md (12 lines)' ;;
        build-cost) detail='totals: --lib 90000 IR lines, 800 KiB expanded; build 41 s — hotspots: crate::run 1200' ;;
        implicit-state) detail='findings: 3 new, 1 covered' ;;
    esac
    printf -- '- %s %s — %s — filed: %s\n' "$day" "$kind" "$detail" "${4:-none}" >> "$STORE/$project/SWEEPS.md"
}

add_task() {
    local status=$1 name=$2
    mkdir -p "$TASKS_ROOT/alpha/$status"
    touch "$TASKS_ROOT/alpha/$status/$name.md"
}

reset_runs() {
    printf 'alpha\n' > "$CONF"
    : > "$CLAUDE_STUB_DIR/claude.log"
    for project in alpha beta ghost; do
        : > "$STORE/$project/SWEEPS.md"
    done
    mkdir -p "$STATE"
    rm -f "$USAGE" "$STATE/runner.log" "$STATE/runs.log" \
        "$TMP/sync-lock-fds" "$TMP/usage-refresh" "$TMP/task-list" "$TMP/claude-effort"
    rm -rf "$TASKS_ROOT/alpha"
}

runs() {
    if [[ -f "$CLAUDE_STUB_DIR/claude.log" ]]; then
        sed -E 's/^\|\-p (\/[^ ]+ [^ ]+)( --file)? --model opus --effort medium --permission-prompts none( --session-id [[:xdigit:]-]{36})?$/\1/' \
            "$CLAUDE_STUB_DIR/claude.log"
    fi
}

run_and_check() {
    local label=$1 expected=$2 rc=0
    shift 2
    "$SWEEP" "$@" > "$TMP/runner.out" 2>&1 || rc=$?
    ok "$label" "$rc:$(runs)" "$expected"
}

reset_runs
printf '  # projects\n alpha # main\n beta\n' > "$CONF"
add_ledger_line "$NINE_DAYS" qa-context alpha
add_ledger_line "$NINE_DAYS" quality alpha
add_ledger_line "$NINE_DAYS" qa-context beta
run_and_check "never-run pair ranks ahead of every dated pair" \
    $'0:/quality-sweep beta\n/qa-context alpha\n/quality-sweep alpha\n/qa-context beta'

reset_runs
printf 'alpha\nbeta\n' > "$CONF"
add_ledger_line "$SEVEN_DAYS" qa-context alpha
add_ledger_line "$SEVEN_DAYS" quality alpha
add_ledger_line "$NINE_DAYS" quality beta
add_ledger_line "$SIX_DAYS" qa-context beta
run_and_check "due pairs run oldest first across projects" \
    $'0:/quality-sweep beta\n/qa-context alpha\n/quality-sweep alpha'

reset_runs
add_ledger_line "$SEVEN_DAYS" qa-context alpha
printf 'dirty\n' > "$HOME/repos/alpha/dirty"
rc=0
SWEEP_SYNC_CHANGE=clean "$SWEEP" || rc=$?
ok "dirty quality stays skipped after cleanup and is logged once" \
    "$rc:$(runs):$(grep -c 'skip quality alpha' "$STATE/runner.log"):$([[ ! -e $HOME/repos/alpha/dirty ]] && echo clean)" \
    "0:/qa-context alpha:1:clean"
: > "$CLAUDE_STUB_DIR/claude.log"
printf 'dirty\n' > "$HOME/repos/alpha/dirty"
run_and_check "forced quality refuses a dirty checkout" "1:" alpha quality
rm "$HOME/repos/alpha/dirty"

reset_runs
add_ledger_line "$SEVEN_DAYS" qa-context alpha
(cd "$HOME/repos/alpha" && git switch -qc topic)
run_and_check "off-default checkout skips quality and tries next" "0:/qa-context alpha"
(cd "$HOME/repos/alpha" && git switch -q main)

reset_runs
printf 'alpha\nbeta\nghost\n' > "$CONF"
add_ledger_line "$TODAY" quality alpha
add_ledger_line "$SIX_DAYS" qa-context beta
add_ledger_line "$TODAY" quality ghost
rc=0
SWEEP_SYNC_CHANGE=ledger "$SWEEP" || rc=$?
ok "a same-day ledger permits other runs and a later sync can remove a candidate" \
    "$rc:$(runs):$(tail -1 "$STORE/beta/SWEEPS.md")" \
    "0:/qa-context alpha:- $TODAY quality — modules: src — filed: none"

reset_runs
add_ledger_line "$SIX_DAYS" qa-context alpha
add_ledger_line "$SIX_DAYS" quality alpha
run_and_check "both pairs younger than seven days are skipped" "0:"
mkdir "$TMP/interval"
ln -s "$PUBLIC_DIR/scripts/lab-lib.sh" "$TMP/interval/lab-lib.sh"
sed 's/\[quality\]=7/[quality]=6/' "$SWEEP" > "$TMP/interval/sweep.sh"
rc=0
bash "$TMP/interval/sweep.sh" || rc=$?
ok "changing the quality interval moves only its own due date" "$rc:$(runs)" "0:/quality-sweep alpha"

reset_runs
mkdir "$TMP/rollover"
cat > "$TMP/rollover/date" <<'EOF'
#!/usr/bin/env bash
if [[ $* == +%F ]]; then
    cat "$SWEEP_TEST_CLOCK"
else
    exec "$SWEEP_REAL_DATE" "$@"
fi
EOF
chmod +x "$TMP/rollover/date"
printf '2010-01-07\n' > "$TMP/clock"
add_ledger_line 2010-01-01 quality alpha
rc=0
SWEEP_REAL_DATE=$(type -P date) PATH="$TMP/rollover:$PATH" SWEEP_TEST_CLOCK="$TMP/clock" \
    SWEEP_TEST_MODE=rollover SWEEP_TEST_KIND=qa-context "$SWEEP" || rc=$?
ok "after midnight, the next pair can become due and each run logs its start date" \
    "$rc:$(runs):$(awk '{ print $1, $3 }' "$STATE/runs.log" 2>/dev/null)" \
    $'0:/qa-context alpha\n/quality-sweep alpha:2010-01-07 qa-context\n2010-01-08 quality'

reset_runs
add_ledger_line "$SEVEN_DAYS" qa-context alpha
add_ledger_line "$SIX_DAYS" quality alpha
run_and_check "seven days old is due" "0:/qa-context alpha"

reset_runs
printf 'ghost\n' > "$CONF"
run_and_check "no checkout means no scheduled run" "0:"
run_and_check "forced run without a checkout fails" "1:" ghost qa-context

reset_runs
SWEEP_SYNC_FAIL=1 run_and_check "failed context refresh starts nothing" "1:"
ok "failed context refresh is logged" "$(grep -c "context-sync failed" "$STATE/runner.log" 2>/dev/null)" 1

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":80.5,"resets_at":null}]}\n' > "$USAGE"
run_and_check "weekly usage above 80 blocks scheduled runs" "0:"
printf '{"limits":[{"kind":"weekly_all","percent":85,"resets_at":"%s"}]}\n' \
    "$(date -u -d '+2 days' +%Y-%m-%dT%H:%M:%S.62+00:00)" > "$USAGE"
run_and_check "weekly usage above 80 with a future reset blocks" "0:"

reset_runs
rc=0
SWEEP_REFRESH=raise "$SWEEP" || rc=$?
ok "usage refresh precedes the first run and can stop the launch between runs" \
    "$rc:$(runs):$(cat "$TMP/usage-refresh" 2>/dev/null):$(grep -c 'usage refresh failed' "$STATE/runner.log")" \
    $'0:/qa-context alpha:0\n1:0'

reset_runs
rc=0
SWEEP_TEST_MODE=fail SWEEP_REFRESH=raise "$SWEEP" || rc=$?
ok "the usage gate refreshes after a failed run and preserves its status" \
    "$rc:$(runs):$(cat "$TMP/usage-refresh" 2>/dev/null)" $'1:/qa-context alpha:0\n1'

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":88,"resets_at":null}]}\n' > "$USAGE"
rc=0
SWEEP_REFRESH=fail "$SWEEP" || rc=$?
ok "a failed refresh is logged and still gates on high cached usage" \
    "$rc:$(runs):$(grep -c 'usage refresh failed' "$STATE/runner.log" 2>/dev/null)" "0::1"
printf '{"limits":[{"kind":"weekly_all","percent":55,"resets_at":null}]}\n' > "$USAGE"
SWEEP_REFRESH=fail run_and_check "a failed refresh permits runs with low cached usage" \
    $'0:/qa-context alpha\n/quality-sweep alpha'

for status in todo planning planned active stale; do
    reset_runs
    add_ledger_line "$NINE_DAYS" quality alpha U108
    add_ledger_line "$SEVEN_DAYS" quality alpha N109
    add_task todo N108-first
    add_task "$status" U109-second
    rc=0
    "$SWEEP" || rc=$?
    ok "tasks in $status count across ledger lines and priority changes, with one cap log" \
        "$rc:$(runs):$(grep -c 'skip quality alpha: 2 filed tasks open' "$STATE/runner.log")" "0:/qa-context alpha:1"
done

for status in done canceled; do
    reset_runs
    add_ledger_line "$TODAY" qa-context alpha U112
    add_ledger_line "$NINE_DAYS" quality alpha 'U108, N109'
    add_ledger_line "$SEVEN_DAYS" quality alpha N108
    add_task todo U112-other-kind
    add_task todo N108-first
    add_task todo N1090-id-prefix
    add_task "$status" U109-second
    run_and_check "one distinct open task and one $status task leave the pair due" "0:/quality-sweep alpha"
done

reset_runs
add_ledger_line "$NINE_DAYS" quality alpha 'N108, U109'
add_task todo N108-first
add_task stale U109-second
SWEEP_TEST_MODE=close-task SWEEP_TEST_KIND=qa-context run_and_check "a cap can lift between runs in one launch" \
    $'0:/qa-context alpha\n/quality-sweep alpha'

reset_runs
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$NINE_DAYS" quality alpha 'N108, U109'
add_task todo N108-first
add_task stale U109-second
rc=0
SWEEP_LIST_FAIL=1 "$SWEEP" || rc=$?
ok "a failed task listing is logged and leaves the due pair uncapped" \
    "$rc:$(runs):$(grep -c 'taskania list failed.*quality alpha' "$STATE/runner.log")" "0:/quality-sweep alpha:1"

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":85,"resets_at":null}]}\n' > "$USAGE"
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$TODAY" quality alpha 'N108, U109'
add_task todo N108-first
add_task stale U109-second
rc=0
"$SWEEP" alpha quality || rc=$?
ok "force runs a recent, capped pair over the usage gate and records the run" \
    "$rc:$(runs):$(cat "$TMP/sync-lock-fds"):$([[ ! -e $TMP/task-list && ! -e $TMP/usage-refresh ]] && echo no-gates):$(awk 'END { print NR }' "$STATE/runs.log" 2>/dev/null)" \
    "0:/quality-sweep alpha:0:no-gates:1"

: > "$CLAUDE_STUB_DIR/claude.log"
if command -v just >/dev/null; then
    rc=0
    just --justfile "$PUBLIC_DIR/just/justfile" sweep alpha qa-context > "$TMP/just.out" 2>&1 || rc=$?
    ok "just sweep forces the requested pair" "$rc:$(runs)" "0:/qa-context alpha"
fi

opt_in() (
    cd "$HOME/repos/alpha" && : > "$1" && git add "$1" && git commit -qm 'Opt in'
)
opt_out() (
    cd "$HOME/repos/alpha" && git rm -q "$1" && git commit -qm 'Opt out'
)

FOURTEEN_DAYS=$(date -d '14 days ago' +%F)
opt_in .testsweep || exit 1

reset_runs
add_ledger_line "$NINE_DAYS" qa-context alpha
add_ledger_line "$TODAY" quality alpha
add_ledger_line "$FOURTEEN_DAYS" test-bloat alpha
add_ledger_line "$TODAY" test-echo alpha
run_and_check "an overdue weekly pair runs before a fortnightly pair due today" \
    $'0:/qa-context alpha\n/test-bloat-sweep alpha'

reset_runs
printf 'beta\nalpha\n' > "$CONF"
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$SEVEN_DAYS" quality alpha
add_ledger_line "$FOURTEEN_DAYS" test-bloat alpha
add_ledger_line "$TODAY" test-echo alpha
add_ledger_line "$SEVEN_DAYS" qa-context beta
add_ledger_line "$TODAY" quality beta
run_and_check "equal due dates across intervals break ties by project then kind" \
    $'0:/quality-sweep alpha\n/test-bloat-sweep alpha\n/qa-context beta'

reset_runs
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$TODAY" quality alpha
run_and_check "one tracked .testsweep opts in to both kinds that share it" \
    $'0:/test-bloat-sweep alpha\n/test-echo-sweep alpha'

opt_out .testsweep || exit 1

reset_runs
printf 'alpha\nbeta\n' > "$CONF"
add_ledger_line 2000-02-30 quality alpha
add_ledger_line 2000-02-01 quality beta
run_and_check "an invalid last-run date ranks with never-run pairs and the launch continues" \
    $'0:/qa-context alpha\n/quality-sweep alpha\n/qa-context beta\n/quality-sweep beta'
ok "the runner logs the invalid date and its pair once per launch" \
    "$(grep -Fc 'invalid last-run date for quality alpha: 2000-02-30' "$STATE/runner.log")" 1

for spec in 'claude-md .claudesweep 7' 'test-bloat .testsweep 14' 'test-echo .testsweep 7' 'build-cost .buildsweep 28' \
    'implicit-state .statesweep 28'; do
    read -r kind marker interval <<< "$spec"
    due_day=$(date -d "$interval days ago" +%F)
    early_day=$(date -d "$((interval - 1)) days ago" +%F)
    # test-bloat and test-echo share a marker: tracking it makes the other one due too.
    settle_marker_twin() {
        case $kind in
            test-bloat) add_ledger_line "$TODAY" test-echo alpha ;;
            test-echo) add_ledger_line "$TODAY" test-bloat alpha ;;
        esac
    }
    only_this_kind_due() {
        reset_runs
        add_ledger_line "$TODAY" qa-context alpha
        add_ledger_line "$TODAY" quality alpha
        settle_marker_twin
    }

    only_this_kind_due
    add_ledger_line "$due_day" "$kind" alpha 'N108, U109'
    add_task todo N108-first
    add_task stale U109-second
    result=
    for state in absent untracked tracked; do
        case $state in
            untracked) : > "$HOME/repos/alpha/$marker" ;;
            tracked) opt_in "$marker" ;;
        esac
        rm -f "$STATE/runner.log" "$TMP/task-list"
        rc=0
        "$SWEEP" || rc=$?
        result+="$state $rc:$(runs):$([[ -e $TMP/task-list ]] && echo listed):$(sed 's/.* sweep: //' "$STATE/runner.log")"$'\n'
    done
    ok "a due, capped $kind pair is silently absent until $marker is tracked" "$result" \
        $'absent 0:::\nuntracked 0:::\ntracked 0::listed:skip '"$kind"$' alpha: 2 filed tasks open\n'

    result=
    for day in "$early_day" "$due_day"; do
        only_this_kind_due
        add_ledger_line "$day" "$kind" alpha
        rc=0
        "$SWEEP" || rc=$?
        result+="$rc:$(runs);"
    done
    ok "$kind is due at $interval days, not $((interval - 1))" "$result" "0:;0:/$kind-sweep alpha;"

    reset_runs
    settle_marker_twin
    run_and_check "an empty tracked $marker adds the never-run $kind pair" \
        "0:$(printf '%s alpha\n' /qa-context /quality-sweep "/$kind-sweep" | LC_ALL=C sort)"

    for state in dirty off-default; do
        if [[ $state == dirty ]]; then
            printf 'dirty\n' > "$HOME/repos/alpha/dirty"
        else
            (cd "$HOME/repos/alpha" && git switch -qc sweep-topic)
        fi
        reset_runs
        add_ledger_line "$SEVEN_DAYS" qa-context alpha
        add_ledger_line "$TODAY" quality alpha
        settle_marker_twin
        rc=0
        "$SWEEP" || rc=$?
        ok "$kind skips a checkout that is $state with a note and the launch goes on" \
            "$rc:$(runs):$(sed 's/.* sweep: //' "$STATE/runner.log")" \
            "0:/qa-context alpha:skip $kind alpha: $HOME/repos/alpha is not a clean default branch"
        : > "$CLAUDE_STUB_DIR/claude.log"
        run_and_check "forced $kind refuses a checkout that is $state" "1:" alpha "$kind"
        ok "the forced refusal names $kind when the checkout is $state" "$(cat "$TMP/runner.out")" \
            "sweep: $kind requires a clean default branch at $HOME/repos/alpha"
        if [[ $state == dirty ]]; then
            rm "$HOME/repos/alpha/dirty"
        else
            (cd "$HOME/repos/alpha" && git switch -q main && git branch -q -D sweep-topic)
        fi
    done

    only_this_kind_due
    cp "$HOME/repos/alpha/.git/index" "$TMP/alpha-index"
    printf 'broken' > "$HOME/repos/alpha/.git/index"
    "$SWEEP"
    "$SWEEP" alpha "$kind" 2> "$TMP/runner.out"
    ok "a checkout Git can't read is reported, not taken for one without $marker" \
        "$(runs):$(grep -c "skip $kind alpha: .* is not a clean default branch" "$STATE/runner.log"):$(grep -c 'requires a clean default branch' "$TMP/runner.out")" \
        ":1:1"
    cp "$TMP/alpha-index" "$HOME/repos/alpha/.git/index"

    reset_runs
    printf '{"limits":[{"kind":"weekly_all","percent":85,"resets_at":null}]}\n' > "$USAGE"
    add_ledger_line "$TODAY" "$kind" alpha 'N108, U109'
    add_task todo N108-first
    add_task stale U109-second
    run_and_check "force runs a recent, capped $kind pair over the usage gate" "0:/$kind-sweep alpha" alpha "$kind"
    opt_out "$marker"

    for state in absent untracked; do
        [[ $state == absent ]] || : > "$HOME/repos/alpha/$marker"
        reset_runs
        rm -f "$TMP/context-synced"
        run_and_check "forced $kind refuses an $state marker" "1:" alpha "$kind"
        ok "the refusal of an $state $marker says what is missing, before the context refresh" \
            "$(cat "$TMP/runner.out"):$([[ -e $TMP/context-synced ]] && echo refreshed)" \
            "sweep: $kind requires a tracked $marker at $HOME/repos/alpha:"
    done
    rm "$HOME/repos/alpha/$marker"
done

reset_runs
rc=0
CLAUDE_CODE_EFFORT_LEVEL=low "$SWEEP" alpha quality > "$TMP/runner.out" 2>&1 || rc=$?
ok "the sweep's Claude process does not inherit the effort override" \
    "$rc:$(runs):$(cat "$TMP/claude-effort")" "0:/quality-sweep alpha:unset"

reset_runs
unmarked=
for kind in $("$SWEEP" --help | sed -n 's/^Usage: sweep\.sh \[project \(.*\)\]$/\1/p' | tr '|' ' '); do
    refusal=$("$SWEEP" alpha "$kind" 2>&1)
    [[ $refusal == *"requires a tracked"* ]] || unmarked+="$kind "
done
ok "only qa-context and quality run without a marker; give a new kind an opt_in_marker entry, or ask the user before exempting it here" \
    "$unmarked" "qa-context quality "

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":99,"resets_at":"2000-01-01T00:00:00Z"}]}\n' > "$USAGE"
run_and_check "expired weekly window is treated as reset" $'0:/qa-context alpha\n/quality-sweep alpha'

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":80,"resets_at":null}]}\n' > "$USAGE"
run_and_check "exactly 80 percent allows scheduled runs" $'0:/qa-context alpha\n/quality-sweep alpha'

reset_runs
printf '{"limits":[{"kind":"session","percent":100,"resets_at":null}]}\n' > "$USAGE"
run_and_check "unknown weekly usage does not block" $'0:/qa-context alpha\n/quality-sweep alpha'

reset_runs
add_ledger_line "$TODAY" qa-context alpha
log="$STATE/alpha-qa-context-$TODAY.log"
: > "$log"
rc=0
SWEEP_TEST_MODE=fail "$SWEEP" alpha qa-context > "$TMP/runner.out" 2>&1 || rc=$?
ok "a pre-existing same-day ledger line cannot count as success" \
    "$rc:$(grep -c "^\- $TODAY qa-context " "$STORE/alpha/SWEEPS.md"):$(runs)" \
    "1:1:/qa-context alpha"

reset_runs
: > "$log"
rc=0
SWEEP_TEST_MODE=fail SWEEP_TEST_KIND=qa-context "$SWEEP" > "$TMP/runner.out" 2>&1 || rc=$?
ok "failed run leaves no ledger entry, runs the next pair and is not retried" \
    "$rc:$(grep -c 'fixture output for alpha qa-context' "$log" 2>/dev/null):$(cat "$STORE/alpha/SWEEPS.md"):$(runs)" \
    "$(printf '1:1:- %s quality — filed: none:/qa-context alpha\n/quality-sweep alpha' "$TODAY")"
ok "scheduled runs record one stats line each without a transcript" \
    "$(sed -E 's/ [0-9]+s / <seconds> /' "$STATE/runs.log" 2>/dev/null)" \
    "$(printf '%s alpha qa-context failed <seconds> tokens=unknown\n%s alpha quality ok <seconds> tokens=unknown' "$TODAY" "$TODAY")"
SWEEP_CLAUDE_EXIT=42 run_and_check "next sync retries, accepting a new line despite Claude's exit" \
    $'0:/qa-context alpha\n/quality-sweep alpha\n/qa-context alpha'

reset_runs
printf 'ghost\nbeta\n' > "$CONF"
git init -q -b main "$HOME/repos/ghost" || exit 1
add_ledger_line "$NINE_DAYS" qa-context beta
add_ledger_line "$SIX_DAYS" quality beta
run_and_check "a failed checkout preflight starts no Claude process for that pair and the launch continues" "1:/qa-context beta"
ok "a failed scheduled run is named in the runner log" \
    "$(grep -c 'qa-context ghost failed' "$STATE/runner.log"):$(grep -c 'beta failed' "$STATE/runner.log")" "1:0"
rm -rf "$HOME/repos/ghost"

reset_runs
rc=0
SWEEP_TEST_MODE=report-failure "$SWEEP" alpha quality > "$TMP/runner.out" 2>&1 || rc=$?
ok "skill failure remains the last line in the failed run log" \
    "$rc:$(tail -1 "$STATE/alpha-quality-$TODAY.log" 2>/dev/null):$(runs)" \
    "1:Sweep failed: reviewer left no report:/quality-sweep alpha"
ok "failed forced runs record their verdict without a transcript" \
    "$(sed -E 's/ [0-9]+s / <seconds> /' "$STATE/runs.log" 2>/dev/null)" \
    "$TODAY alpha quality failed <seconds> tokens=unknown"

reset_runs
rc=0
CLAUDE_CONFIG_DIR="$TMP/custom Claude config" SWEEP_TEST_MODE=transcript "$SWEEP" alpha quality || rc=$?
ok "stats sum each message once per file, including subagents and lines before truncation" \
    "$rc:$(sed -E 's/ [1-9][0-9]*s / <positive seconds> /' "$STATE/runs.log" 2>/dev/null)" \
    "0:$TODAY alpha quality ok <positive seconds> in=36 out=86 cache_write=53 cache_read=63"

for mode in change-head change-file change-untracked; do
    reset_runs
    [[ $mode != change-untracked ]] || printf 'original\n' > "$HOME/repos/alpha/untracked"
    rc=0
    SWEEP_TEST_MODE=$mode "$SWEEP" alpha qa-context > "$TMP/runner.out" 2>&1 || rc=$?
    ok "changed checkout is logged ($mode)" \
        "$rc:$(tail -1 "$log" 2>/dev/null):$(runs)" \
        "1:sweep: CHECKOUT CHANGED $HOME/repos/alpha:/qa-context alpha"
    ok "changed checkout records a failed run ($mode)" \
        "$(sed -E 's/ [0-9]+s / <seconds> /' "$STATE/runs.log" 2>/dev/null)" \
        "$TODAY alpha qa-context failed <seconds> tokens=unknown"
done

reset_runs
printf 'base\n' > "$HOME/repos/alpha/tracked"
rm "$HOME/repos/alpha/untracked"
ln -s missing-target "$HOME/repos/alpha/dangling"
run_and_check "an untracked dangling symlink does not block a run" "0:/qa-context alpha" alpha qa-context
rm "$HOME/repos/alpha/dangling"

reset_runs
sync_result() {
    local rc=0 output
    output=$(SWEEP_SYNC_EXIT=1 "$SYNC" 2>&1) || rc=$?
    printf '%s:%s\n' "$rc" "$output"
}

# Verify the completed sync's output and status with a runner that fails as a
# missing one would, then with the real one and no configured projects. The
# failing one shadows an installed sweep.sh, from a PATH entry of its own: sync
# starts it detached, so it may be looked up only after sync returns.
mkdir "$TMP/no-runner"
printf '#!/usr/bin/env bash\nexit 127\n' > "$TMP/no-runner/sweep.sh"
chmod +x "$TMP/no-runner/sweep.sh"
sync_without_runner=$(PATH="$TMP/no-runner:$PATH" sync_result)
(cd "$DOTFILES" && git remote add origin "$TMP/missing.git")
unreachable=$(PATH="$TMP/no-runner:$PATH" sync_result)
(cd "$DOTFILES" && git remote remove origin)
ok "sync reports a failed fetch of dotfiles itself" \
    "${unreachable%%:*}:$(grep -c '^dotfiles: fetch failed$' <<< "${unreachable#*:}")" 1:1
for config in absent empty; do
    rm -f "$CONF" "$TMP/context-synced"
    [[ $config != empty ]] || printf ' # nothing configured\n' > "$CONF"
    done_file="$TMP/$config.done"
    sync_with_runner=$(SWEEP_TEST_DONE="$done_file" sync_result)
    for ((i=0; i<100; i++)); do
        [[ ! -s $done_file ]] || break
        sleep .02
    done
    rc=$(cat "$done_file" 2>/dev/null || true)
    ok "sync is unchanged with $config config" \
        "$sync_with_runner:$rc:$(runs):$([[ -e $TMP/context-synced ]] && echo refreshed)" \
        "$sync_without_runner:0::"
done

reset_runs
parent_sid=$(ps -o sid= -p "$$" | tr -d ' ')
done_file="$TMP/detached.done"
sync_with_runner=$(TMUX=fixture TMUX_PANE=fixture LAB_PANE_ID=fixture JUST_CALLER_PANE=fixture CLAUDE_LABEL=fixture \
    CLAUDECODE=1 SWEEP_TEST_MODE=block SWEEP_TEST_KIND=qa-context SWEEP_TEST_DONE="$done_file" sync_result)
for ((i=0; i<100; i++)); do
    [[ ! -s "$TMP/started" ]] || break
    sleep .02
done
if [[ -s "$TMP/started" ]]; then
    mapfile -t started < "$TMP/started"
else
    started=("" "$parent_sid" "" "" "" "" "")
fi
ok "sync detaches one sweep after writing its marker and does not wait" \
    "$sync_with_runner:${started[0]}:$([[ ${started[1]} != "$parent_sid" ]] && echo detached):${started[2]}:${started[3]}:${started[4]}:${started[5]}:${started[6]}:$(runs):$(wc -l < "$STORE/alpha/SWEEPS.md")" \
    "$sync_without_runner:$HOME/repos/alpha:detached:/dev/null:unset/unset/unset/unset/unset:1:0:ssh:/qa-context alpha:0"
run_and_check "a concurrent forced invocation exits quietly without a run" "0:/qa-context alpha" alpha quality
ok "lock contention prints nothing" "$(cat "$TMP/runner.out")" ""
touch "$TMP/release"
for ((i=0; i<100; i++)); do
    [[ ! -s "$done_file" ]] || break
    sleep .02
done
ok "detached launch completes both sweeps after its caller" \
    "$(cat "$done_file" 2>/dev/null):$(wc -l < "$STORE/alpha/SWEEPS.md"):$(runs)" \
    $'0:2:/qa-context alpha\n/quality-sweep alpha'
ok "context refresh never inherits the sweep lock" "$(sort -u "$TMP/sync-lock-fds")" 0

rc=0
help=$(HOME="$TMP/help-home" "$SWEEP" --help 2>/dev/null) || rc=$?
ok "help describes all due sweeps and lists every kind without creating state" \
    "$rc:$(head -1 <<< "$help" | grep -c 'every due'):$(grep '^Usage:' <<< "$help"):$([[ ! -e $TMP/help-home ]] && echo empty)" \
    "0:1:Usage: sweep.sh [project build-cost|claude-md|implicit-state|qa-context|quality|test-bloat|test-echo]:empty"
for bad_args in alpha 'alpha unknown-kind'; do
    rc=0
    read -ra args <<< "$bad_args"
    HOME="$TMP/usage-home" "$SWEEP" "${args[@]}" > "$TMP/usage.out" 2> "$TMP/usage.err" || rc=$?
    ok "bad arguments ($bad_args) exit 2 with only the usage line on stderr, creating no state" \
        "$rc:$(cat "$TMP/usage.out"):$(cat "$TMP/usage.err"):$([[ ! -e $TMP/usage-home ]] && echo empty)" \
        "2::Usage: sweep.sh [project build-cost|claude-md|implicit-state|qa-context|quality|test-bloat|test-echo]:empty"
done

if [[ -f $PUBLIC_DIR/../dotfiles_install.py ]]; then
    rc=0
    python3 - "$PUBLIC_DIR/.." > "$TMP/install.out" 2>&1 <<'PY' || rc=$?
import runpy
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
private = runpy.run_path(str(root / "dotfiles_install.py"))
pub = private["pub"]
public_layer = pub.own_layer()
private_layer = pub.Layer(root, linux_only=private["PRIVATE_LINUX_ONLY"])
expected = {
    ".config/dotfiles/sweeps.conf": root / "config/dotfiles/sweeps.conf",
    ".local/bin/sweep.sh": root / "public/scripts/sweep.sh",
    ".claude/skills/quality-sweep": root / "public/claude/skills/quality-sweep",
    ".claude/skills/test-bloat-sweep": root / "public/claude/skills/test-bloat-sweep",
    ".claude/skills/test-echo-sweep": root / "public/claude/skills/test-echo-sweep",
    ".claude/skills/build-cost-sweep": root / "public/claude/skills/build-cost-sweep",
    ".claude/skills/implicit-state-sweep": root / "public/claude/skills/implicit-state-sweep",
    ".claude/skills/claude-md-sweep": root / "public/claude/skills/claude-md-sweep",
}
assert all(dst != ".config/dotfiles/sweeps.conf" for _, dst in public_layer.mappings())
for base, src, dst in pub.merge_mappings([public_layer, private_layer]):
    if dst in expected:
        pub.link(base / src, pub.HOME / dst, dry_run=False)
for dst, src in expected.items():
    link = pub.HOME / dst
    assert link.is_symlink() and link.resolve(strict=True) == src, dst
PY
    ok "private Linux installer links all sweep entries" "$rc" 0
fi

if [[ -f $PUBLIC_DIR/../dotfiles_install.py ]]; then
    # Lines of the superproject's marker that would fail its sweep.
    unmatched_marker_lines() (
        cd "$PUBLIC_DIR/.." || { echo "no superproject"; exit; }
        markers=$(git ls-files -- .nosweep '*/.nosweep') || { echo "git ls-files failed"; exit; }
        excluded=()
        while IFS= read -r marker; do
            [[ -z $marker ]] || excluded+=(":(exclude,literal)$(dirname "$marker")")
        done <<< "$markers"
        while IFS= read -r line || [[ -n $line ]]; do
            [[ -n $line && $line != '#'* ]] || continue
            files=$(git ls-files -- ":(literal)$line" "${excluded[@]}") || { echo "git ls-files failed"; exit; }
            grep -q '\.md$' <<< "$files" || echo "no match: $line"
        done < .claudesweep || echo "unreadable .claudesweep"
    )
    ok "every path line of this repo's .claudesweep matches a tracked .md file" "$(unmatched_marker_lines)" ""
fi

lacks() {
    local text=$1 term
    shift
    for term; do
        [[ $text == *"$term"* ]] || echo "lacks: $term"
    done
}
# A trial measured this model, effort and prompt; a change to any needs a new trial.
finder="$PUBLIC_DIR/claude/agents/implicit-state-finder.md"
frontmatter=$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && /^---$/ { exit } NR > 1' "$finder")
ok "the finder runs at xhigh with the trial's tools plus report writing" \
    "$(lacks "$frontmatter" 'name: implicit-state-finder' 'model: opus' 'effort: xhigh' 'tools: Read, Grep, Glob, Write')" ""
prompt="Find the implicit state machines in this codebase: state spread over flags, enums, optionals or strings, where no single type or function enforces which combinations and transitions are legal. Report only those where you can show a reachable illegal state, a missed transition, or fields that must change together and at some site don't. For each give file:line, the state variables, and the path that reaches the problem."
ok "the finder keeps the trialled prompt verbatim" "$(grep -Fxc -- "$prompt" "$finder")" 1

# Cap cases prove nothing on a line shape no sweep writes.
ledger_shape() { sed -E 's/^- [^ ]+ //; s/: [^—]*/:/g'; }
for pair in 'quality quality-sweep' 'qa-context qa-context' 'test-bloat test-bloat-sweep' \
    'test-echo test-echo-sweep' 'build-cost build-cost-sweep' 'claude-md claude-md-sweep' \
    'implicit-state implicit-state-sweep'; do
    read -r kind skill <<< "$pair"
    : > "$STORE/ghost/SWEEPS.md"
    add_ledger_line "$TODAY" "$kind" ghost U108
    ok "the $kind ledger fixture has the line shape $skill writes" \
        "$(ledger_shape < "$STORE/ghost/SWEEPS.md")" \
        "$(grep -oE -- "- YYYY-MM-DD $kind [^\`]+" "$PUBLIC_DIR/claude/skills/$skill/SKILL.md" | ledger_shape)"
    # Skill prose wraps, so its lines are joined before matching.
    text=$(tr -s '[:space:]' ' ' < "$PUBLIC_DIR/claude/skills/$skill/SKILL.md")
    ok "$skill reports every failure in the form the runner reads" \
        "$(grep -oE '([Ee]nd|[Ss]top) with `[^`]*`' <<< "$text" | grep -o '`.*' | sort -u)" '`Sweep failed: <why>`'
    marker=$(sed -nE "s/^declare -A opt_in_marker=.*\\[$kind\\]=([^ )]+).*/\\1/p" "$PUBLIC_DIR/scripts/sweep.sh")
    ok "$skill requires the marker the runner opts $kind in by" \
        "$(grep -oP -- '--error-unmatch \K[^`]+' <<< "$text")" "$marker"
done

# echo_step <n> — the title of that step of the test-echo-sweep skill.
echo_step() { sed -nE "s/^$1\\. \\*\\*([^*]+)\\.\\*\\*.*/\\1/p" "$PUBLIC_DIR/claude/skills/test-echo-sweep/SKILL.md"; }
bloat=$(tr -s '[:space:]' ' ' < "$PUBLIC_DIR/claude/skills/test-bloat-sweep/SKILL.md")
ok "test-bloat-sweep takes the echo-test definition from the step that judges" \
    "$(echo_step "$(grep -oP '`/test-echo-sweep` step \K[0-9]+' <<< "$bloat")")" Judge
ok "test-bloat-sweep takes the covering check from the step that files" \
    "$(echo_step "$(grep -oP "covers by that skill's step \K[0-9]+" <<< "$bloat")")" File

report
