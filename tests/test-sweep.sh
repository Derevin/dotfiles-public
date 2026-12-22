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
if [[ ${SWEEP_SYNC_LEDGER:-0} == 1 ]]; then
    printf -- '- %s quality — modules: src — filed: none\n' "$(date +%F)" \
        >> "$HOME/repos/context/ghost/SWEEPS.md"
fi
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
read -r skill project flag _ <<< "$2"
kind=${skill#/}
[[ $kind != quality-sweep ]] || kind=quality
sweep_dir=$SWEEP_TEST_DIR
case ${SWEEP_TEST_MODE:-} in
    block)
        printf '%s\n' "$PWD" "$(ps -o sid= -p "$$" | tr -d ' ')" \
            "$(readlink /proc/$$/fd/0)" "${TMUX-unset}/${TMUX_PANE-unset}/${LAB_PANE_ID-unset}/${CLAUDECODE-unset}" \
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
esac
echo "fixture output for $project $kind"
if [[ ${SWEEP_TEST_MODE:-} == report-failure ]]; then
    echo "Sweep failed: reviewer left no report"
elif [[ ${SWEEP_TEST_MODE:-} != fail && ( $kind != qa-context || $flag == --file ) ]]; then
    printf -- '- %s %s — filed: none\n' "$(date +%F)" "$kind" >> "$HOME/repos/context/$project/SWEEPS.md"
fi
exit "${SWEEP_CLAUDE_EXIT:-0}"
EOF
chmod +x "$TMP/bin/"{sweep.sh,context-sync.sh,claude-update.sh,ssh,claude} "$DOTFILES/dotfiles_install.py"

add_ledger_line() {
    local day=$1 kind=$2 project=$3
    printf -- '- %s %s — filed: none\n' "$day" "$kind" >> "$STORE/$project/SWEEPS.md"
}

reset_runs() {
    printf 'alpha\n' > "$CONF"
    : > "$CLAUDE_STUB_DIR/claude.log"
    for project in alpha beta ghost; do
        : > "$STORE/$project/SWEEPS.md"
    done
    rm -f "$USAGE"
}

runs() {
    if [[ -f "$CLAUDE_STUB_DIR/claude.log" ]]; then
        sed -E 's/^\|\-p (\/[^ ]+ [^ ]+)( --file)? --model opus --effort medium --permission-prompts none$/\1/' \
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
run_and_check "never-run pair ranks ahead of dated pairs" "0:/quality-sweep beta"

reset_runs
printf 'alpha\nbeta\n' > "$CONF"
add_ledger_line "$SEVEN_DAYS" qa-context alpha
add_ledger_line "$SEVEN_DAYS" quality alpha
add_ledger_line "$NINE_DAYS" quality beta
add_ledger_line "$SIX_DAYS" qa-context beta
run_and_check "oldest eligible pair wins across projects" "0:/quality-sweep beta"

reset_runs
add_ledger_line "$SEVEN_DAYS" qa-context alpha
printf 'dirty\n' > "$HOME/repos/alpha/dirty"
run_and_check "dirty checkout skips quality and tries next" "0:/qa-context alpha"
ok "skipped quality pair is logged" "$(grep -c "skip quality alpha" "$STATE/runner.log" 2>/dev/null)" 1
: > "$CLAUDE_STUB_DIR/claude.log"
run_and_check "forced quality refuses a dirty checkout" "1:" alpha quality
rm "$HOME/repos/alpha/dirty"

reset_runs
add_ledger_line "$SEVEN_DAYS" qa-context alpha
(cd "$HOME/repos/alpha" && git switch -qc topic)
run_and_check "off-default checkout skips quality and tries next" "0:/qa-context alpha"
(cd "$HOME/repos/alpha" && git switch -q main)

reset_runs
printf 'alpha\nghost\n' > "$CONF"
SWEEP_SYNC_LEDGER=1 run_and_check "today's synced ledger counts even for a missing checkout" "0:"

reset_runs
add_ledger_line "$SIX_DAYS" qa-context alpha
add_ledger_line "$SIX_DAYS" quality alpha
run_and_check "both pairs younger than seven days are skipped" "0:"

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
add_ledger_line "$TODAY" qa-context alpha
add_ledger_line "$TODAY" quality alpha
run_and_check "force bypasses usage, recency and the daily limit" "0:/quality-sweep alpha" alpha quality

: > "$CLAUDE_STUB_DIR/claude.log"
if command -v just >/dev/null; then
    rc=0
    just --justfile "$PUBLIC_DIR/just/justfile" sweep alpha qa-context > "$TMP/just.out" 2>&1 || rc=$?
    ok "just sweep forces the requested pair" "$rc:$(runs)" "0:/qa-context alpha"
fi

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":99,"resets_at":"2000-01-01T00:00:00Z"}]}\n' > "$USAGE"
run_and_check "expired weekly window is treated as reset" "0:/qa-context alpha"

reset_runs
printf '{"limits":[{"kind":"weekly_all","percent":80,"resets_at":null}]}\n' > "$USAGE"
run_and_check "exactly 80 percent allows a scheduled run" "0:/qa-context alpha"

reset_runs
printf '{"limits":[{"kind":"session","percent":100,"resets_at":null}]}\n' > "$USAGE"
run_and_check "unknown weekly usage does not block" "0:/qa-context alpha"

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
SWEEP_TEST_MODE=fail "$SWEEP" > "$TMP/runner.out" 2>&1 || rc=$?
ok "failed run leaves output and no ledger entry" \
    "$rc:$(grep -c 'fixture output for alpha qa-context' "$log" 2>/dev/null):$(wc -l < "$STORE/alpha/SWEEPS.md"):$(runs)" \
    "1:1:0:/qa-context alpha"
SWEEP_CLAUDE_EXIT=42 run_and_check "next sync retries, accepting a new line despite Claude's exit" \
    $'0:/qa-context alpha\n/qa-context alpha'

reset_runs
rc=0
SWEEP_TEST_MODE=report-failure "$SWEEP" alpha quality > "$TMP/runner.out" 2>&1 || rc=$?
ok "skill failure remains the last line in the failed run log" \
    "$rc:$(tail -1 "$STATE/alpha-quality-$TODAY.log" 2>/dev/null):$(runs)" \
    "1:Sweep failed: reviewer left no report:/quality-sweep alpha"

for mode in change-head change-file change-untracked; do
    reset_runs
    [[ $mode != change-untracked ]] || printf 'original\n' > "$HOME/repos/alpha/untracked"
    rc=0
    SWEEP_TEST_MODE=$mode "$SWEEP" alpha qa-context > "$TMP/runner.out" 2>&1 || rc=$?
    ok "changed checkout is logged ($mode)" \
        "$rc:$(tail -1 "$log" 2>/dev/null):$(runs)" \
        "1:sweep: CHECKOUT CHANGED $HOME/repos/alpha:/qa-context alpha"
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

# Verify the completed sync's output and status with no runner on PATH, then
# with the runner installed and no configured projects.
mv "$TMP/bin/sweep.sh" "$TMP/disabled-sweep"
sync_without_runner=$(sync_result)
mv "$TMP/disabled-sweep" "$TMP/bin/sweep.sh"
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
sync_with_runner=$(TMUX=fixture TMUX_PANE=fixture LAB_PANE_ID=fixture CLAUDE_LABEL=fixture \
    CLAUDECODE=1 SWEEP_TEST_MODE=block sync_result)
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
    "$sync_without_runner:$HOME/repos/alpha:detached:/dev/null:unset/unset/unset/unset:1:0:ssh:/qa-context alpha:0"
run_and_check "a concurrent forced invocation exits quietly without a run" "0:/qa-context alpha" alpha quality
ok "lock contention prints nothing" "$(cat "$TMP/runner.out")" ""
touch "$TMP/release"
for ((i=0; i<100; i++)); do
    [[ ! -s "$STORE/alpha/SWEEPS.md" ]] || break
    sleep .02
done
ok "detached sweep completes after its caller" "$(wc -l < "$STORE/alpha/SWEEPS.md")" 1
ok "context refresh never inherits the sweep lock" "$(sort -u "$TMP/sync-lock-fds")" 0

rc=0
help=$("$SWEEP" --help 2>/dev/null) || rc=$?
ok "help describes the command and usage" "$rc:$(head -1 <<< "$help" | grep -c '[[:alpha:]]'):$(grep -c '^Usage:' <<< "$help")" "0:1:1"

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

skill_step() {
    awk -v head="$2" '/^[0-9]+\. / { on = index($0, head) == 1 } on' "$PUBLIC_DIR/claude/skills/$1/SKILL.md"
}
ok "both sweep kinds skip directories marked .nosweep" \
    "$(skill_step quality-sweep '2. **Pick' | grep -Fc '`.nosweep`'):$(skill_step qa-context '6. **Code contradictions' | grep -Fc '`.nosweep`')" \
    "1:1"

baseline=0
for brief in commands/review-branch.md skills/quality-sweep/SKILL.md agents/code-reviewer.md; do
    if grep -Fq '~/.claude/prompts/smell-baseline.md' "$PUBLIC_DIR/claude/$brief"; then
        baseline=$((baseline + 1))
    fi
done
smells=$(grep -c '^- \*\*' "$PUBLIC_DIR/claude/prompts/smell-baseline.md" 2>/dev/null || true)
ok "both review workflows use the shared baseline with all twelve smells" "$baseline:$smells" "3:12"

report
