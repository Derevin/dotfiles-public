#!/usr/bin/env bash
# Unit tests for exercise-run.sh: each run appends one numbered entry holding the
# command, its stdout and stderr verbatim, and its exit code; the script exits
# with the command's code; captured output can't fake an entry header; usage
# errors append nothing.
#
# Hermetic: every evidence file lives under a temp dir.
# Usage: test-exercise-run.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the exercise-run.sh unit tests."
    echo "Usage: test-exercise-run.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
ER="$SCRIPT_DIR/../scripts/exercise-run.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$TMP" || exit 1

run() { bash "$ER" "$@" >"$TMP/stdout" 2>"$TMP/stderr"; }
entries() { grep -cE '^## Entry [0-9]+$' "$1"; }
has_line() { grep -qxF -- "$2" "$1" && echo yes || echo no; }

# --help: describes itself, exits 0, writes nothing.
mkdir "$TMP/help" && cd "$TMP/help" || exit 1
run --help; rc=$?
ok "help exit" "$rc" 0
ok "help usage line" "$(grep -c '^Usage: exercise-run.sh' "$TMP/stdout")" 1
ok "help description first" "$(head -1 "$TMP/stdout" | grep -c .)" 1
ok "help wrote no file" "$(ls -A)" ""
cd "$TMP" || exit 1

# Usage errors: exit 2, say why on stderr, append nothing.
EV="$TMP/usage/evidence.md"
for args in "" "$EV" "$EV --" "$EV echo hi"; do
    # shellcheck disable=SC2086 # word-split on purpose: each case is an argv
    run $args; rc=$?
    ok "usage [$args] exit" "$rc" 2
    ok "usage [$args] stderr" "$(test -s "$TMP/stderr" && echo yes || echo no)" yes
    ok "usage [$args] no file" "$(test -e "$EV" && echo written || echo none)" none
done

# A single string runs through bash -c: exit code, stdout and stderr captured.
EV="$TMP/new/dir/evidence.md"
run "$EV" -- 'echo out; echo err >&2; exit 3'; rc=$?
ok "first exit is the command's" "$rc" 3
ok "output reaches caller" "$(grep -c '^out$' "$TMP/stdout")" 1
ok "entry number on stderr" "$(grep -c '^exercise-run: entry 1$' "$TMP/stderr")" 1
ok "creates file and dir" "$(test -f "$EV" && echo yes || echo no)" yes
ok "one entry" "$(entries "$EV")" 1
ok "entry 1 header" "$(has_line "$EV" '## Entry 1')" yes
ok "command recorded" "$(has_line "$EV" 'command: echo out; echo err >&2; exit 3')" yes
ok "cwd recorded" "$(has_line "$EV" "cwd: $TMP")" yes
ok "when recorded" "$(grep -cE '^when: [0-9]{4}-' "$EV")" 1
ok "stdout captured" "$(has_line "$EV" '    out')" yes
ok "stderr captured" "$(has_line "$EV" '    err')" yes
ok "exit recorded" "$(has_line "$EV" 'exit: 3')" yes

# A second run appends entry 2 and leaves entry 1 byte for byte.
cp "$EV" "$TMP/after1"
run "$EV" -- 'echo hello | tr a-z A-Z'; rc=$?
ok "second exit" "$rc" 0
ok "two entries" "$(entries "$EV")" 2
ok "entry 2 header" "$(has_line "$EV" '## Entry 2')" yes
ok "entry 1 unchanged" "$(head -c "$(wc -c <"$TMP/after1")" "$EV" | cmp -s - "$TMP/after1" && echo same || echo changed)" same
ok "pipeline ran" "$(has_line "$EV" '    HELLO')" yes
ok "entry 2 on stderr" "$(grep -c '^exercise-run: entry 2$' "$TMP/stderr")" 1

# Several words run as an argv: no word splitting of an argument.
run "$EV" -- printf '%s\n' 'a  b' c; rc=$?
ok "argv exit" "$rc" 0
ok "argv arg kept whole" "$(has_line "$EV" '    a  b')" yes
ok "argv second arg" "$(has_line "$EV" '    c')" yes
ok "argv command quoted" "$(has_line "$EV" 'command: printf %s\\n a\ \ b c')" yes

# Captured output that reads like a header can't shift the count.
run "$EV" -- 'printf "## Entry 7\n"'; rc=$?
ok "fake header indented" "$(has_line "$EV" '    ## Entry 7')" yes
run "$EV" -- 'printf abc'; rc=$?
ok "count ignores fake header" "$(grep -c '^exercise-run: entry 5$' "$TMP/stderr")" 1
ok "five entries" "$(entries "$EV")" 5
# Output with no trailing newline still leaves exit: on its own line.
ok "unterminated output" "$(grep -A1 -xF '    abc' "$EV" | tail -1)" "exit: 0"

# A usage error against an existing file leaves it byte for byte.
cp "$EV" "$TMP/before-usage"
run "$EV" --; rc=$?
ok "usage on existing file exit" "$rc" 2
ok "usage on existing file untouched" "$(cmp -s "$EV" "$TMP/before-usage" && echo same || echo changed)" same

# A missing command is recorded with its exit code, not swallowed.
run "$EV" -- no-such-command-exercise-run; rc=$?
ok "missing command exit" "$rc" 127
ok "missing command recorded" "$(grep "^exit:" "$EV" | tail -1)" "exit: 127"

# A multi-line command can't fake a header through its continuation lines.
EV2="$TMP/multi/evidence.md"
run "$EV2" -- $'true\n## Entry 9'; rc=$?
ok "multi-line exit" "$rc" 0
ok "continuation indented" "$(has_line "$EV2" '    ## Entry 9')" yes
run "$EV2" -- true
ok "multi-line count" "$(grep -c '^exercise-run: entry 2$' "$TMP/stderr")" 1

# A background child holding the output open doesn't keep the run waiting.
EV3="$TMP/bg/evidence.md"
timeout 3 bash "$ER" "$EV3" -- 'sleep 5 & echo started' >"$TMP/stdout" 2>"$TMP/stderr"; rc=$?
ok "background child exit" "$rc" 0
ok "background child recorded" "$(has_line "$EV3" '    started')" yes

# An evidence file that can't be read or appended fails the run, citing no entry.
if [ "$(id -u)" -ne 0 ]; then
    EV4="$TMP/ro/evidence.md"
    run "$EV4" -- true
    chmod a-w "$EV4"
    run "$EV4" -- true; rc=$?
    ok "unwritable exit" "$rc" 125
    ok "unwritable cites no entry" "$(grep -c '^exercise-run: entry' "$TMP/stderr")" 0
    chmod u+w,a-r "$EV4"
    run "$EV4" -- true; rc=$?
    ok "unreadable exit" "$rc" 125
    ok "unreadable cites no entry" "$(grep -c '^exercise-run: entry' "$TMP/stderr")" 0
    chmod u+rw "$EV4"
    ok "failed runs append nothing" "$(entries "$EV4")" 1
fi

report
