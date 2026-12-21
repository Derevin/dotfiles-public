#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the codex-claims.sh unit tests."
    echo "Usage: test-codex-claims.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAIMS="$SCRIPT_DIR/../scripts/codex-claims.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export FORK_REGISTRY_ROOT="$TMP/forks"
entry="$FORK_REGISTRY_ROOT/codex-fixture"
output="$TMP/custom output.json"
events="$entry/scratch/events.jsonl"
mkdir -p "$entry/scratch"
jq -n --arg out "$output" '{output: $out}' > "$entry/meta.json"
run() { bash "$CLAIMS" codex-fixture; }

out=$(bash "$CLAIMS" --help); rc=$?
ok "help exit" "$rc" 0
ok "help description and usage" "$(wc -l <<<"$out")" 2
ok "help usage line" "$(grep -c '^Usage: codex-claims.sh' <<<"$out")" 1

cat > "$events" <<'EOF'
{"type":"item.completed","item":{"type":"command_execution","command":"/bin/bash -lc 'bash test-run.sh'","exit_code":1}}
{"type":"item.completed","item":{"type":"command_execution","command":"/bin/bash -lc 'bash test-run.sh'","exit_code":0}}
{"type":"item.started","item":{"type":"command_execution","command":"bash test-run.sh","exit_code":9}}
{"type":"item.completed","item":{"type":"command_execution","command":"LOCAL_CI_CALLER=agent local-ci","exit_code":3}}
{"type":"item.completed","item":{"type":"agent_message","text":"I ran cargo test"}}
{"type":"item.completed","item":{"type":"command_execution","command":"printf 'check this [literally]'","exit_code":0}}
EOF
cat > "$output" <<'EOF'
{"tests_run":[
  {"command":"bash test-run.sh","exit_code":0},
  {"command":"LOCAL_CI_CALLER=agent local-ci","exit_code":1},
  {"command":"cargo test","exit_code":0},
  {"command":"check this [literally]","exit_code":0}
]}
EOF
expected=$(cat <<'EOF'
confirmed: bash test-run.sh (exit 0)
exit differs: LOCAL_CI_CALLER=agent local-ci (claimed 1, log 3)
not in log: cargo test
confirmed: check this [literally] (exit 0)
EOF
)
out=$(run); rc=$?
ok "claims exit zero with discrepancies" "$rc" 0
ok "matches literal substrings in completed commands, last match wins" "$out" "$expected"

echo '{"tests_run":[{"command":"","exit_code":1}]}' > "$output"
ok "empty claim matches nothing" "$(run)" "not in log: "

# The real schema names the fields this script reads.
schema="$SCRIPT_DIR/../claude/prompts/codex-implement.schema.json"
ok "schema requires tests_run" "$(jq '.required | index("tests_run") != null' "$schema")" true
ok "schema tests_run fields" "$(jq -c '.properties.tests_run.items.required | sort' "$schema")" '["command","exit_code"]'

echo '{"tests_run":[]}' > "$output"
out=$(run); rc=$?
ok "no claims exit zero" "$rc" 0
ok "no claims message" "$out" "no test runs claimed"

err=$(bash "$CLAIMS" codex-unknown 2>&1 >"$TMP/stdout"); rc=$?
ok "unknown id fails" "$([ "$rc" -ne 0 ] && echo yes)" yes
ok "unknown id reason on stderr" "$(grep -c 'unknown run.*codex-unknown' <<<"$err")" 1
ok "unknown id stdout empty" "$(cat "$TMP/stdout")" ""

rm "$events"
err=$(run 2>&1 >"$TMP/stdout"); rc=$?
ok "missing log fails" "$([ "$rc" -ne 0 ] && echo yes)" yes
ok "missing log reason on stderr" "$(grep -c 'event log' <<<"$err")" 1

: > "$events"
for invalid in 'not JSON' '{}{}'; do
    echo "$invalid" > "$output"
    err=$(run 2>&1 >"$TMP/stdout"); rc=$?
    ok "$invalid final fails" "$([ "$rc" -ne 0 ] && echo yes)" yes
    ok "$invalid final reason on stderr" "$(grep -c 'final message.*JSON' <<<"$err")" 1
done

report
