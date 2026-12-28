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
run_and_check "an overdue weekly pair runs before a fortnightly pair due today" \
    $'0:/qa-context alpha\n/test-bloat-sweep alpha'

reset_runs
printf 'beta\nalpha\n' > "$CONF"
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$SEVEN_DAYS" quality alpha
add_ledger_line "$FOURTEEN_DAYS" test-bloat alpha
add_ledger_line "$SEVEN_DAYS" qa-context beta
add_ledger_line "$TODAY" quality beta
run_and_check "equal due dates across intervals break ties by project then kind" \
    $'0:/quality-sweep alpha\n/test-bloat-sweep alpha\n/qa-context beta'

opt_out .testsweep || exit 1

reset_runs
printf 'alpha\nbeta\n' > "$CONF"
add_ledger_line 2000-02-30 quality alpha
add_ledger_line 2000-02-01 quality beta
run_and_check "an invalid last-run date ranks with never-run pairs and the launch continues" \
    $'0:/qa-context alpha\n/quality-sweep alpha\n/qa-context beta\n/quality-sweep beta'
ok "the runner logs the invalid date and its pair once per launch" \
    "$(grep -Fc 'invalid last-run date for quality alpha: 2000-02-30' "$STATE/runner.log")" 1

for spec in 'claude-md .claudesweep 7' 'test-bloat .testsweep 14' 'build-cost .buildsweep 28' \
    'implicit-state .statesweep 28'; do
    read -r kind marker interval <<< "$spec"
    due_day=$(date -d "$interval days ago" +%F)
    early_day=$(date -d "$((interval - 1)) days ago" +%F)
    only_this_kind_due() {
        reset_runs
        add_ledger_line "$TODAY" qa-context alpha
        add_ledger_line "$TODAY" quality alpha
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
    "0:1:Usage: sweep.sh [project build-cost|claude-md|implicit-state|qa-context|quality|test-bloat]:empty"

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

doc=$(awk '/^## Sweeps$/ { in_sweeps = 1; next } /^## / { in_sweeps = 0 } in_sweeps' "$PUBLIC_DIR/docs/claude.md")
terms=0
for term in sync.sh sweeps.conf SWEEPS.md '~/.local/state/sweeps/' 'just sweep <project> <kind>' .nosweep; do
    [[ $doc != *"$term"* ]] || terms=$((terms + 1))
done
ok "Sweeps docs name trigger, config, ledger, logs, force recipe and opt-out marker" "$terms" 6
schedule=$(awk 'NF { print; started = 1 } started && !NF { exit }' <<< "$doc")
logs=$(awk '/^.*SWEEPS\.md.*records/ { on = 1 } on && !NF { exit } on' <<< "$doc")
ok "the schedule paragraph covers the loop, kind intervals and task cap, and the log paragraph names stats" \
    "$(grep -c 'every due sweep' <<< "$schedule"):$(grep -c 'each kind' <<< "$schedule"):$(grep -c 'two or more' <<< "$schedule"):$(grep -c 'runs\.log' <<< "$logs"):$(grep -c 'per day' <<< "$doc")" \
    "1:1:1:1:0"
opt_in_terms() {
    local doc_paragraph term
    doc_paragraph=$(awk -v RS= -v kind="$1" -v marker="$2" '$0 ~ ("^An? `" kind "` sweep") && index($0, marker)' <<< "$doc" | tr '\n' ' ')
    shift 2
    for term; do
        [[ $doc_paragraph == *"$term"* ]] || echo "missing: $term"
    done
}
ok "one Sweeps paragraph covers test-bloat's opt-in, interval, proof method and limits" \
    "$(opt_in_terms test-bloat .testsweep 'tracked `.testsweep`' '14 days' 'proof method' \
        'clean default branch' 'at most one' 'never rewrites')" ""
ok "one Sweeps paragraph covers build-cost's opt-in, interval, scratch dir, tools and limits" \
    "$(opt_in_terms build-cost .buildsweep 'tracked `.buildsweep`' 'one per line' '28 days' 'Rust only' \
        'clean default branch' '`~/.cache/sweep-build-cost/<project>`' 'installs' 'at most three' 'never edits')" ""
ok "one Sweeps paragraph covers implicit-state's opt-in, interval, agents and task covering" \
    "$(opt_in_terms implicit-state .statesweep '28 days' 'tracked `.statesweep` at the repo root' \
        'clean default branch' 'one finder over the whole project' 'one verifier' \
        'at most one open "Judge and fix implicit state findings" task' 'adds new findings to it' \
        'already covers' 'canceled tasks' '"not worth it"' 'glossary or an ADR records as intended' 'recorded as fixed' \
        'is new unless another task covers it' 'never edits code')" ""
ok "one Sweeps paragraph covers claude-md's opt-in, interval, files, slice, findings and two open tasks" \
    "$(opt_in_terms claude-md .claudesweep 'tracked `.claudesweep`' 'seven days' 'clean default branch' \
        'every tracked `CLAUDE.md`' '`@`-import' \
        'one repo-relative path per line' 'With no path lines the run reads only the `CLAUDE.md` files and their imports' \
        'about 600 lines' 'never-read files first, then the least recently read' \
        'outdated' 'duplicated' 'enforced' \
        'enforceable by one' 'narrow' 'vague' \
        'names at most three rules per run, in files named `CLAUDE.md` only, that no trial has measured' \
        'whoever works the "Prune agent instructions" task runs them through a with/without trial' \
        'at most one open "Prune agent instructions" task' \
        'one open "Enforce agent instructions" task' 'adds new findings to it' 'With both open, the sweep waits' \
        'never edits what it reads, adds a check or runs a trial itself')" ""
ok "the ledger paragraph says claude-md takes its file rotation from it" \
    "$(grep -Fc '`claude-md` file rotation' <<< "$(tr '\n' ' ' <<< "$logs")")" "1"
force=$(awk -v RS= '/^Use `just sweep <project> <kind>`/' <<< "$doc")
ok "the force paragraph names every opt-in kind and marker, and .nosweep covers every kind" \
    "$(for term in '`claude-md`' '`test-bloat`' '`build-cost`' '`implicit-state`' \
        '`.claudesweep`' '`.testsweep`' '`.buildsweep`' '`.statesweep`'; do
        [[ $force == *"$term"* ]] || echo "missing: $term"
    done):$(awk -v RS= '/`\.nosweep`/' <<< "$doc" | grep -c 'every kind')" \
    ":1"

skill_step() {
    awk -v head="$2" '/^[0-9]+\. / { on = index($0, head) == 1 } on' "$PUBLIC_DIR/claude/skills/$1/SKILL.md"
}
ok "every sweep kind skips directories marked .nosweep" \
    "$(skill_step quality-sweep '2. **Pick' | grep -Fc '`.nosweep`'):$(skill_step qa-context '6. **Code contradictions' | grep -Fc '`.nosweep`'):$(skill_step test-bloat-sweep '2. **Areas' | grep -Fc '`.nosweep`'):$(skill_step build-cost-sweep '4. **Rank' | grep -Fc '`.nosweep`'):$(skill_step claude-md-sweep '2. **Files' | grep -Fc '`.nosweep`'):$(skill_step implicit-state-sweep '2. **Find' | grep -Fc '`.nosweep`')" \
    "1:1:1:1:1:1"

# The bullet that opens with <head>, as one line.
skill_bullet() {
    skill_step "$1" "$2" | awk -v head="- $3" '/^   - / { on = index($0, head) } !NF { on = 0 } on' | tr -s ' \n' ' '
}
# The paragraph that opens with <head>, as one line.
skill_paragraph() {
    skill_step "$1" "$2" | awk -v RS= -v head="$3" '{ sub(/^ +/, "") } index($0, head) == 1' | tr -s ' \n' ' '
}
lacks() {
    local text=$1 term
    shift
    for term; do
        [[ $text == *"$term"* ]] || echo "lacks: $term"
    done
}
# Reads `<step head>|<term>` lines.
missing_step_terms() {
    local head term
    while IFS='|' read -r head term; do
        [[ $(skill_step "$1" "$head" | tr -s ' \n' ' ') == *"$term"* ]] || echo "$head lacks: $term"
    done
}
missing=$(missing_step_terms build-cost-sweep <<'EOF'
1. **Resolve|no target lines means `--lib`
1. **Resolve|`Cargo.toml`
2. **Tools|CARGO_TARGET_DIR="$scratch" CARGO_BUILD_BUILD_DIR="$scratch"
2. **Tools|cargo install --locked cargo-llvm-lines --version 0.4.48
2. **Tools|cargo install --locked cargo-expand --version 1.0.130
3. **Measure|`cargo llvm-lines --locked <T>`
3. **Measure|`cargo expand --locked <T>`
3. **Measure|`cargo test --locked --no-run --timings`
4. **Rank|at least 1%
4. **Rank|~/.claude/skills/build-cost-sweep/scripts/own-functions.py
4. **Rank|estimated 5%
4. **Rank|under 120%
4. **Rank|up to three
5. **File|"Trim build cost: <name>"
EOF
)
ok "the build-cost skill states its marker, pins, scratch dir, bars and limits where each applies" "$missing" ""

missing=$(missing_step_terms implicit-state-sweep <<'EOF'
1. **Resolve|`git ls-files --error-unmatch .statesweep`
1. **Resolve|clean checkout on its default branch
1. **Resolve|commit hash
2. **Find|temporary report directory outside the checkout
2. **Find|tracked file list
2. **Find|vendored code
2. **Find|generated files
2. **Find|directory that holds a tracked `.nosweep`
2. **Find|one **implicit-state-finder** over the whole project
2. **Find|`fork-collect.sh <report-dir> <agent-id>:<file>`
2. **Find|Stop if collection fails
2. **Find|explicitly says it found none
2. **Find|empty or cut-off report
2. **Find|With no findings, skip to step 5 with zero new and zero covered
3. **Verify|the finder report and a report path to one **finding-verifier**
3. **Verify|no diff or commit log
3. **Verify|verdict for each finding
3. **Verify|Stop if collection fails or any verdict is missing
3. **Verify|Drop refuted findings
3. **Verify|Keep unsettled findings with what would settle them
3. **Verify|share a root cause
3. **Verify|primary location under **Where**
3. **Verify|each member's location and path
3. **Verify|one finding for IDs and counts
4. **File|`taskania next-id --project <project>`
4. **File|git fetch && git merge-base --is-ancestor '@{upstream}' HEAD
4. **File|If either fails, stop with `Sweep failed: <why>` before filing
4. **File|`todo/`, `planning/`, `planned/`, `active/`, `stale/`, `done/` and `canceled/`
4. **File|same file or symbol and the same defect
4. **File|Ignore shifted line numbers
4. **File|Treat doubtful matches as covered
4. **File|**Open or canceled** tasks cover matches
4. **File|**Done** tasks cover matches except findings recorded as fixed
4. **File|Name the earlier task in the entry for a returned defect
4. **File|with no verdict in a `while active` section
4. **File|One covering task is enough
4. **File|glossary or an ADR records the behaviour as intended
4. **File|"Judge and fix implicit state findings"
4. **File|its ID appears after `filed:` on an `implicit-state` line in `SWEEPS.md`
4. **File|Compare IDs by number
4. **File|highest number
4. **File|`taskania create --project <project> --body-file - "Judge and fix implicit state findings"`
4. **File|Look up its path again right before editing
4. **File|`## Added by the sweep YYYY-MM-DD while active`
4. **File|`taskania commit "Sweep: <task slug>"`
4. **File|section committed locally counts
4. **File|If filing fails, end with `Sweep failed: <why>` before adding a ledger line
4. **File|Both the new body and an added section open with the commit hash
4. **File|a failing test that walks its Path
4. **File|`- <id>: fixed` or `- <id>: not worth it: <reason>`
4. **File|`### F<n> — <one-line title>`
4. **File|**Where** (`file:line`), **State** (the state variables), **Problem**, **Path**
4. **File|**Evidence** (the verifier's label and lines)
4. **File|continue after the task's highest ID
5. **Record|using the local date
5. **Record|`- YYYY-MM-DD implicit-state — findings: <n> new, <n> covered — filed: <ID or none>`
5. **Record|`new` counts findings filed this run
5. **Record|`covered` counts confirmed or unsettled findings already covered
5. **Record|`context-commit.sh --project <project> "<project>: sweep — implicit-state"`
5. **Record|a line committed locally counts
5. **Record|If committing fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line
EOF
)
ok "implicit-state instructions pin the dispatch, filing decisions and ledger at their steps" "$missing" ""
skill_intro=$(awk 'NR > 1 && /^---$/ { body = 1; next } /^1\. / { exit } body' \
    "$PUBLIC_DIR/claude/skills/implicit-state-sweep/SKILL.md" | tr -s ' \n' ' ')
ok "implicit-state stops before filing or recording on missing prerequisites or reports" \
    "$(lacks "$skill_intro" 'without editing it' 'reports outside the checkout' 'context refresh fails' \
        'context directory' '`.statesweep` marker is missing' 'finder or verifier leaves no usable report' \
        'file nothing, leave the ledger untouched' '`Sweep failed: <why>`')" ""

finder="$PUBLIC_DIR/claude/agents/implicit-state-finder.md"
frontmatter=$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && /^---$/ { exit } NR > 1' "$finder")
ok "the finder runs at xhigh with the trial's tools plus report writing" \
    "$(lacks "$frontmatter" 'name: implicit-state-finder' 'model: opus' 'effort: xhigh' 'tools: Read, Grep, Glob, Write')" ""
prompt="Find the implicit state machines in this codebase: state spread over flags, enums, optionals or strings, where no single type or function enforces which combinations and transitions are legal. Report only those where you can show a reachable illegal state, a missed transition, or fields that must change together and at some site don't. For each give file:line, the state variables, and the path that reaches the problem."
ok "the finder keeps the trialled prompt verbatim" "$(grep -Fxc -- "$prompt" "$finder")" 1

missing=
filing=$(skill_step qa-context '7. **File' | tr -s ' \n' ' ')
for term in 'one priority-N task for all remaining contradictions' 'numbered item' '"Settle context contradictions"' \
    'every item'; do
    [[ $filing == *"$term"* ]] || missing+="lacks: $term"$'\n'
done
ok "the qa-context skill files one task that lists every contradiction" "$missing" ""

missing=$(missing_step_terms claude-md-sweep <<'EOF'
1. **Resolve|clean checkout on its default branch
1. **Resolve|`git ls-files --error-unmatch .claudesweep`
2. **Files|every tracked file named `CLAUDE.md`
2. **Files|`@<path>`
3. **Judge|**outdated**
3. **Judge|**duplicate**
3. **Judge|**enforced**
3. **Judge|**narrow**
3. **Judge|**vague**
3. **Judge|When in doubt, no finding
3. **Judge|**unmeasured**
3. **Judge|A rule gets one class, the first that holds in this order: outdated, duplicate, enforced, enforceable, narrow, vague, unmeasured.
4. **File|whatever its status
4. **File|at most one open task per group
4. **File|**enforceable** findings go to `Enforce agent instructions`
4. **File|every other class goes to `Prune agent instructions`
4. **File|whose ID a `claude-md` line in `SWEEPS.md` names after `filed:` and whose findings are of the group's classes
4. **File|A group with no finding left files nothing and touches no task
4. **File|`taskania create --project <project> --body-file - "Prune agent instructions"`
4. **File|`taskania create --project <project> --body-file - "Enforce agent instructions"`
4. **File|In a new `Enforce agent instructions` body
4. **File|each check is proven to fail on a seeded violation before the rule's text is deleted or shortened
4. **File|If filing for either group fails, end with `Sweep failed: <why>` and write no ledger line
4. **File|`taskania commit
4. **File|while active
4. **File|every place by the `file:line` of its first hit
4. **File|each place's route to the destination
4. **File|the destination's copy by `file:line` if it already states the rule
4. **File|each link the moved rule needs: what it leans on, by `file:line`, and where that text ends up
4. **File|Where that text belongs to a finding dropped as covered, the link names where it is now, and is added if step 3 proposed none and the destination doesn't load that place
4. **File|where a remaining finding that is not **enforceable** proposes deleting it, the evidence names it instead
4. **File|For an enforceable rule it is where you looked for an existing check and found none, and each current violation by `file:line`, or that there are none, or that they can't be told without running the check
5. **Record|`files: none`
5. **Record|filed: <IDs or none>
5. **Record|every task this run created or added to
5. **Record|any open task with a group's title or older title that no `claude-md` line names yet
5. **Record|Name every file judged with its size, always-loaded and on-demand alike
5. **Record|Leave out a file only consulted
EOF
)
ok "the claude-md skill states its marker, files, finding classes, coverage rule and two tasks where each applies" "$missing" ""

ok "the claude-md skill reads every always-loaded file on every run" \
    "$(lacks "$(skill_paragraph claude-md-sweep '2. **Files' '**Always-loaded**')" \
        'every tracked file named `CLAUDE.md`' '`@<path>`' 'Read all of them on every run')" ""
ok "the claude-md skill takes its on-demand files from the marker's path lines and fails on one that matches nothing" \
    "$(lacks "$(skill_paragraph claude-md-sweep '2. **Files' '**On-demand**')" \
        '`.claudesweep` lists them, one repo-relative path per line' \
        'Ignore blank lines and `#` comments' \
        'a tracked `.md` file, or a directory, meaning every tracked `.md` file below it' \
        'Leave out a file that is already always-loaded' \
        'With no path lines there are none, and the run reads only the always-loaded files' \
        'A path line that matches no tracked `.md` file outside the excluded directories' \
        'file nothing, leave the ledger untouched and end with `Sweep failed: <why>`')" ""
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
ok "the claude-md skill rotates through the on-demand files by the ledger, a slice per run" \
    "$(lacks "$(skill_paragraph claude-md-sweep '2. **Files' '**Slice**')" \
        'the latest `claude-md` line in `SWEEPS.md` whose `files:` list names its path' \
        'Rank never-read files first, in the order of the marker line that brought them in, then by path' \
        'Then the least recently read, ties by path' \
        'Take whole files in that order while the slice stays within about 600 lines' \
        'Always take the first, however long' \
        "Stop at the first that doesn't fit")" ""
ok "the claude-md skill judges an on-demand body without narrow, and for duplicates only against what loads with it" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' 'The **body**')" \
        '**outdated**, **enforced**, **enforceable** and **vague** apply unchanged' \
        '**narrow** never holds' \
        '**unmeasured** never holds: a trial loads and cuts only files named `CLAUDE.md`' \
        '**duplicate** holds only against text loaded whenever this file is: an always-loaded file that is loaded wherever this one is used, or a file this one `@`-imports' \
        'Against an always-loaded file, propose deleting the on-demand copy, unless the other copy is a **narrow** finding whose destination is this file' \
        "keep the import's copy when any other tracked file imports it or points at it, otherwise the importing file's" \
        'A file points at it when it sends a reader there by a plain path' \
        "search the tree for the import's file name" \
        "A finding against an import outside the run is still filed under the import's path" \
        'loads with the root `CLAUDE.md`' \
        'only with the global `CLAUDE.md`, and only where the project tracks it' \
        'An import by a home path (`@~/<path>`) counts where it resolves to a tracked file' \
        'where neither imports the other never duplicate each other')" ""
ok "the claude-md skill's duplicate class yields to a narrow finding headed for the same copy" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' '**duplicate**')" \
        'unless the wider copy is a **narrow** finding whose destination is the other')" ""
ok "the claude-md skill judges a description for outdated, and for vague only when the model loads it" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' 'The frontmatter **description**')" \
        'judged for two classes only' \
        '**outdated**, for every description' \
        '**vague**, only for a description the model loads' \
        'without `disable-model-invocation: true`' \
        "Don't judge the other frontmatter keys")" ""
ok "the claude-md skill still finds an open task by its older title or its ledger ID, without renaming it" \
    "$(lacks "$(skill_paragraph claude-md-sweep '4. **File' 'A project has at most one open task per group')" \
        "that has the group's title, its older title (\`Enforce CLAUDE.md rules\` for **enforceable** findings, \`Prune CLAUDE.md\` for the rest)" \
        'or whose ID a `claude-md` line in `SWEEPS.md` names after `filed:`' \
        'Leave its title as it is')" ""

ok "the claude-md skill lists its classes in the order they apply" \
    "$(skill_step claude-md-sweep '3. **Judge' | sed -nE 's/^   - \*\*([a-z]+)\*\*:.*/\1/p' | paste -sd ' ')" \
    "outdated duplicate enforced enforceable narrow vague unmeasured"

ok "the claude-md skill's enforceable class sets its bar, its search-only evidence and what the proposal names" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' '**enforceable**')" \
        'no check holds it, and a deterministic one could' \
        'before it lands' \
        'tooling the repo already runs' \
        'needs a new tool, dependency or lint setup is still a finding, but the proposal says so' \
        'by reading and searching only' \
        'Run nothing from the repo' \
        'Propose the check, where it goes, what it would miss and the rule text left once it lands' \
        'A judgement call is not enforceable' \
        'decided to keep as prose after weighing a check for it: judge that rule for the classes after this one' \
        'Search the task bodies for the rule before giving it this class')" ""
ok "the claude-md skill's enforced class counts a guard in a script as a check" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' '**enforced**')" \
        'a test, lint rule, hook, permission rule or guard in a script')" ""
ok "the claude-md skill's coverage exception for enforceable findings works both ways" \
    "$(lacks "$(skill_bullet claude-md-sweep '4. **File' 'An **enforceable**')" \
        'is covered only by a task that holds an enforceable finding for that rule, or plans a check for it' \
        'for another reason does not cover it, not even as a doubtful match' \
        "A task's enforceable finding covers only enforceable findings")" ""

ok "the claude-md skill's unmeasured class takes only rules a trial can measure, and never a rare but costly one" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' '**unmeasured**')" \
        'which command to run, or what something it writes holds or looks like' \
        'one prompt could trigger it without naming it' \
        'Only in a file named `CLAUDE.md`, not in one it imports' \
        'Never a rule against a mistake that is rare and costly (publishing, pushing, deleting, leaking a secret)' \
        'Never a rule about wording in comments or chat' \
        'Propose a trial, with one line naming the situation a prompt would set up')" ""
ok "the claude-md skill's coverage exception for unmeasured findings works both ways" \
    "$(lacks "$(skill_bullet claude-md-sweep '4. **File' 'An **unmeasured**')" \
        'is covered only by a task that holds an unmeasured finding for that rule or records a with/without trial of it' \
        'quotes the rule for another reason does not cover it, not even as a doubtful match' \
        "A task's unmeasured finding covers only unmeasured findings")" ""
ok "the claude-md skill caps unmeasured findings after dropping the covered ones" \
    "$(lacks "$(skill_paragraph claude-md-sweep '4. **File' 'Of the **unmeasured** findings')" \
        'Of the **unmeasured** findings no task covers, keep at most 3' \
        'rules about which command to run first, then in file order' \
        'a later run finds the rest again')" ""
ok "the claude-md skill's task tells its worker to run the trials and delete nothing on the result" \
    "$(lacks "$(skill_paragraph claude-md-sweep '4. **File' 'The body or section holds')" \
        'In a new `Prune agent instructions` body or an added section that holds an **unmeasured** finding' \
        '`~/repos/dotfiles/evals/claude-md-trial/README.md`' \
        "from this project's checkout" \
        'record the passes per arm and the verdict' \
        'delete or reword nothing on the result' \
        'list each `no difference` rule at hand-off for the user to decide'):$(lacks \
        "$(skill_paragraph claude-md-sweep '4. **File' 'The evidence is')" \
        'For an unmeasured rule it is which of the two kinds it is, and that no task records a trial of it')" ":"
ok "the claude-md skill's description says it names rules to trial" \
    "$(sed -n 's/^description: //p' "$PUBLIC_DIR/claude/skills/claude-md-sweep/SKILL.md" | grep -c 'name rules to trial')" 1

ok "the claude-md skill's narrow class finds every place a rule applies, routes each one and links what a moved rule relies on" \
    "$(lacks "$(skill_bullet claude-md-sweep '3. **Judge' '**narrow**')" \
        '`git grep` the tracked tree with no pathspec' \
        'every language and subtree' \
        'A place is a file where that work is done, not a line that only states, quotes or points at the rule' \
        'Skip places under a directory that holds a tracked `.nosweep`' \
        'If the search finds no place, or the places share no one directory, tool or kind of task, the rule stays' \
        'Work in every place needs a route to the destination: the destination is loaded there' \
        'or a file that work already loads or is sent to has a "read before" pointer to it that names that work' \
        'For a place with no route, the finding also proposes a pointer' \
        'If no such file exists, the rule stays' \
        'once every finding of the run has its proposal' \
        'read each moved rule as someone with only its destination open' \
        'uses a term, table or command explained only in text that is not loaded there' \
        'the finding also proposes a one-line link at the destination to where that text ends up' \
        'If the destination already states the rule, propose deleting this copy' \
        "naming the destination's \`file:line\`; that copy is then no **duplicate**" \
        'Text in a file loaded wherever the destination is read needs no link' \
        'neither does text another finding proposes deleting, unless that finding is **enforceable**')" ""

# Cap cases prove nothing on a line shape no sweep writes.
ledger_shape() { sed -E 's/^- [^ ]+ //; s/: [^—]*/:/g'; }
for pair in 'quality quality-sweep' 'qa-context qa-context' 'test-bloat test-bloat-sweep' \
    'build-cost build-cost-sweep' 'claude-md claude-md-sweep' 'implicit-state implicit-state-sweep'; do
    read -r kind skill <<< "$pair"
    : > "$STORE/ghost/SWEEPS.md"
    add_ledger_line "$TODAY" "$kind" ghost U108
    ok "the $kind ledger fixture has the line shape $skill writes" \
        "$(ledger_shape < "$STORE/ghost/SWEEPS.md")" \
        "$(grep -oE -- "- YYYY-MM-DD $kind [^\`]+" "$PUBLIC_DIR/claude/skills/$skill/SKILL.md" | ledger_shape)"
done

report
