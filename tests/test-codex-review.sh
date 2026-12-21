#!/usr/bin/env bash
# Unit tests for codex-review.sh: what it hands codex (the review-diff.sh output on
# stdin, a read-only sandbox, the model, the schema) and that it never fails
# the review — a missing, failing or silent codex still leaves a report saying why.
#
# Self-contained: `codex` and `review-diff.sh` are faked on a prepended PATH. The fake
# codex logs its argv and stdin, then writes a final message or fails.
# Usage: test-codex-review.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the codex-review.sh unit tests."
    echo "Usage: test-codex-review.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CR="$SCRIPT_DIR/../scripts/codex-review.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BIN="$TMP/bin"
mkdir -p "$BIN"
export CR_LOG="$TMP/log"
export FORK_REGISTRY_ROOT="$TMP/forks"
export CODEX_HOME="$TMP/codex"
export CLAUDE_CONFIG_DIR="$TMP/claude"
mkdir -p "$CLAUDE_CONFIG_DIR/prompts"
SCHEMA="$CLAUDE_CONFIG_DIR/prompts/codex-review.schema.json"
echo '{}' > "$SCHEMA"

cat > "$BIN/review-diff.sh" <<'EOF'
#!/usr/bin/env bash
echo "=== DIFF ==="
echo "+fake hunk"
EOF

cat > "$BIN/codex" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CR_LOG.argv"
cat > "$CR_LOG.stdin"
out=
while [ $# -gt 0 ]; do
    [ "$1" = -o ] && { out=$2; shift; }
    shift
done
case "${FAKE_CODEX:-ok}" in
    ok) cat > "$out" <<'JSON'
{"findings":[
  {"file":"src/a.c","line":3,"severity":"high","problem":"Reads past the last entry.","fix":"Stop at the end.","evidence":"REPRODUCED","evidence_detail":"One entry exited 1."},
  {"file":"src/b.c","line":9,"severity":"low","problem":"Skips the final row.","fix":"Include the final row.","evidence":"SOURCE","evidence_detail":"Check src/b.c:7."}
]}
JSON
        ;;
    empty) echo '{"findings":[]}' > "$out" ;;
    no-findings) echo '{}' > "$out" ;;
    fail) echo "error: not logged in" >&2; exit 1 ;;
    partial) echo "src/a.c:3 off-by" > "$out"; echo "error: usage limit reached" >&2; exit 1 ;;
    silent) : ;;
esac
EOF
chmod +x "$BIN/review-diff.sh" "$BIN/codex"

SYS_PATH=/usr/local/bin:/usr/bin:/bin

run() { PATH="$BIN:$SYS_PATH" bash "$CR" "$@"; }

# --help: describes itself, exits 0, touches nothing.
out=$(run --help); rc=$?
ok "help exit" "$rc" 0
ok "help usage line" "$(grep -c '^Usage: codex-review.sh' <<<"$out")" 1
ok "help ran no codex" "$(test -e "$CR_LOG.argv" && echo ran || echo none)" none

# No report path: a usage error, not a silent run.
fails run

# Success: each finding renders in report order.
REPORT="$TMP/reports/codex.md"
FAKE_CODEX=ok run "$REPORT"; rc=$?
ok "ok exit" "$rc" 0
expected=$(cat <<'EOF'
### `src/a.c:3` (high)

Reads past the last entry.

Fix: Stop at the end.

REPRODUCED: One entry exited 1.

### `src/b.c:9` (low)

Skips the final row.

Fix: Include the final row.

SOURCE: Check src/b.c:7.
EOF
)
ok "rendered findings" "$(cat "$REPORT")" "$expected"
ok "diff on stdin" "$(grep -c '^+fake hunk$' "$CR_LOG.stdin")" 1
ok "prompt on stdin" "$(grep -c '^You are one reviewer' "$CR_LOG.stdin")" 1
ok "diff inside stdin block" "$(sed -n '/^<stdin>$/,/^<\/stdin>$/p' "$CR_LOG.stdin" | grep -c '^+fake hunk$')" 1
# Codex gets the shared reviewer rules too.
prompt_has() { sed '/^<stdin>$/q' "$CR_LOG.stdin" | grep -q -- "$1" && echo yes || echo no; }
ok "prompt rules out linter catches" "$(prompt_has linter)" yes
ok "prompt rules out silenced issues" "$(prompt_has silences)" yes
for label in REPRODUCED SOURCE REASONED; do
    ok "prompt offers $label label" "$(prompt_has "$label")" yes
done
ok "exec subcommand" "$(head -1 "$CR_LOG.argv")" exec
ok "read-only sandbox" "$(grep -A1 -x -- -s "$CR_LOG.argv" | tail -1)" read-only
ok "model" "$(grep -A1 -x -- -m "$CR_LOG.argv" | tail -1)" gpt-6.2-sol
ok "schema passed" "$(grep -A1 -x -- --output-schema "$CR_LOG.argv" | tail -1)" "$SCHEMA"
json_output=$(grep -A1 -x -- -o "$CR_LOG.argv" | tail -1)
ok "Codex writes to a separate file" "$([ -n "$json_output" ] && [ "$json_output" != "$REPORT" ] && echo yes)" yes
# The run registers like any Codex run, under the review label.
review_meta() { jq -r "select(.label == \"review\") | .$1" "$FORK_REGISTRY_ROOT"/*/meta.json 2>/dev/null; }
ok "review registered" "$(review_meta status)" closed

REPORT="$TMP/empty.md"
FAKE_CODEX=empty run "$REPORT"; rc=$?
ok "empty findings exit" "$rc" 0
ok "empty findings report" "$(cat "$REPORT")" "The change is correct."

REPORT="$TMP/no-findings.md"
FAKE_CODEX=no-findings run "$REPORT"; rc=$?
ok "missing findings exit" "$rc" 0
ok "missing findings unavailable" "$(grep -c '^Codex review unavailable: .*findings' "$REPORT")" 1

# Failure: exit 0, the report names the failure and carries codex's stderr.
REPORT="$TMP/fail.md"
FAKE_CODEX=fail run "$REPORT"; rc=$?
ok "fail exit" "$rc" 0
ok "fail report headline" "$(grep -c '^Codex review unavailable' "$REPORT")" 1
ok "fail report first line" "$(head -1 "$REPORT")" "Codex review unavailable: codex exited 1"
ok "fail report stderr" "$(grep -c 'not logged in' "$REPORT")" 1

# Cut off mid-run, e.g. by the usage limit: whatever codex wrote is scrapped.
REPORT="$TMP/partial.md"
FAKE_CODEX=partial run "$REPORT"
ok "partial report scrapped" "$(head -1 "$REPORT")" "Codex review unavailable: codex exited 1"

# Silent: codex exits 0 without a final message.
REPORT="$TMP/silent.md"
FAKE_CODEX=silent run "$REPORT"; rc=$?
ok "silent exit" "$rc" 0
ok "silent report" "$(cat "$REPORT")" "Codex review unavailable: codex returned no final message"

# No codex installed: the report says so instead of the review failing. The
# system dirs may hold a real codex, so the PATH is every tool the script reaches
# before the check, alone.
nocodex="$TMP/nocodex"
mkdir -p "$nocodex"
for t in bash dirname mkdir; do
    ln -s "$(command -v "$t")" "$nocodex/$t"
done
rm -f "$CR_LOG.argv"
REPORT="$TMP/missing.md"
PATH="$nocodex" bash "$CR" "$REPORT"; rc=$?
ok "missing exit" "$rc" 0
ok "missing report" "$(cat "$REPORT")" "Codex review unavailable: codex not installed"
rm "$SCHEMA"
REPORT="$TMP/missing-schema.md"
run "$REPORT"; rc=$?
ok "missing schema exit" "$rc" 0
ok "missing schema unavailable" "$(grep -c '^Codex review unavailable: .*schema' "$REPORT")" 1
ok "missing schema ran no codex" "$(test -e "$CR_LOG.argv" && echo ran || echo none)" none
ok "only runs that reached codex registered" "$(find "$FORK_REGISTRY_ROOT" -name meta.json | wc -l)" 6
echo '{}' > "$SCHEMA"

# Usage gate: a review spends little, so it runs up to 97% of the 5-hour window
# and until the week is spent, past codex-run.sh's defaults.
snap="$CODEX_HOME/sessions/2026/11/20/rollout-snap.jsonl"
mkdir -p "$(dirname "$snap")"
snapshot() { # <5h%> <wk%>
    local later=$(( $(date +%s) + 3600 ))
    printf '{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":%s,"resets_at":%s},"secondary":{"used_percent":%s,"resets_at":%s}}}}\n' \
        "$1" "$later" "$2" "$later" > "$snap"
}
REPORT="$TMP/gate.md"
snapshot 96 99
FAKE_CODEX=ok run "$REPORT"
ok "under raised limits runs" "$(cat "$REPORT")" "$expected"
snapshot 97 10
FAKE_CODEX=ok run "$REPORT"; rc=$?
ok "5h limit exit" "$rc" 0
ok "5h limit report" "$(cat "$REPORT")" "Codex review unavailable: codex near its usage limit (5h 97%, week 10%)"
snapshot 10 100
FAKE_CODEX=ok run "$REPORT"
ok "weekly limit report" "$(cat "$REPORT")" "Codex review unavailable: codex near its usage limit (5h 10%, week 100%)"

# The real schema names exactly the fields the renderer reads.
real_schema="$SCRIPT_DIR/../claude/prompts/codex-review.schema.json"
ok "schema finding fields match renderer" \
    "$(jq -r '.properties.findings.items.required | sort | join(",")' "$real_schema")" \
    "evidence,evidence_detail,file,fix,line,problem,severity"

report
