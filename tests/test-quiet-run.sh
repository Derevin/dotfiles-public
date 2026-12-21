#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test quiet-run's command capture and log filtering."
    echo "Usage: test-quiet-run.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
QUIET="$SCRIPT_DIR/../scripts/quiet-run.sh"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/tmp space"
mkdir "$TMPDIR"

run() {
    "$QUIET" "$@" >"$scratch/stdout" 2>"$scratch/stderr"
    rc=$?
    footer=$(tail -n1 "$scratch/stdout")
    log=${footer##* log: }
}

run --help
ok "help describes usage and creates no log" \
    "$rc/$(wc -l <"$scratch/stdout")/$(head -n1 "$scratch/stdout" | grep -c .)/$(grep -c '^Usage: quiet-run.sh' "$scratch/stdout")/$(ls -A "$TMPDIR")" \
    '0/2/1/1/'

for misuse in no-separator no-command; do
    if [ "$misuse" = no-separator ]; then
        run touch "$scratch/must-not-run"
    else
        run --
    fi
    ok "$misuse exits 2, shows usage and writes nothing" \
        "$rc/$(grep -c '^Usage: quiet-run.sh' "$scratch/stderr")/$(ls -A "$TMPDIR")/$(test ! -e "$scratch/must-not-run" && echo clean)" \
        '2/1//clean'
done

run -- 'printf "green\n" | tr a-z A-Z; printf "err" >&2'
ok "green prints one timed line, names the default log and captures both streams" \
    "$rc/$(sed -E 's/\([0-9]+s\)/(<seconds>s)/; s/([.])[A-Za-z0-9]{6}[.]log$/\1XXXXXX.log/' "$scratch/stdout" | sed -E 's/printf-[0-9T_-]+[.]/printf-<timestamp>./')/$(cat "$log" 2>/dev/null)" \
    "0/>> quiet-run: ok (<seconds>s) log: $TMPDIR/quiet-run/printf-<timestamp>.XXXXXX.log/"$'GREEN\nerr'

run -l 'argv/ report' -- printf '%s\n' 'literal | two  spaces'
ok "argv stays literal and a custom label is sanitized" \
    "$rc/$(basename -- "$log" | sed -E 's/-[0-9T_-]+[.][A-Za-z0-9]{6}[.]log$/-<stamp>.log/')/$(cat "$log" 2>/dev/null)" \
    '0/argv__report-<stamp>.log/literal | two  spaces'

mkdir -p "$TMPDIR/quiet-run"
touch -d '169 hours ago' "$TMPDIR/quiet-run/old.log" "$TMPDIR/quiet-run/old.txt"
touch -d '6 days ago' "$TMPDIR/quiet-run/new.log"
run -- true
ok "prunes only stale logs" \
    "$rc/$(find "$TMPDIR/quiet-run" -maxdepth 1 -name 'old.*' -o -name new.log | sed 's@.*/@@' | sort | paste -sd ' ')" \
    '0/new.log old.txt'

seq 80 >"$scratch/unknown"
printf '\033[33munknown output\033[0m\n' >>"$scratch/unknown"
run -- bash -c 'cat "$1"; exit 19' fixture "$scratch/unknown"
ok "unknown failure keeps the byte-identical log and prints the last 40 lines" \
    "$rc/$(cmp -s "$log" "$scratch/unknown" && echo full)/$(sed '$d' "$scratch/stdout" | cmp -s - <(tail -n40 "$scratch/unknown") && echo tail)/$(printf '%s\n' "$footer" | grep -cE '^>> quiet-run: FAILED exit 19 \([0-9]+s\) log: ')" \
    '19/full/tail/1'

check_fixture() {
    local name=$1 status=$2 summary=$3
    run -- bash -c 'cat "$1"; exit "$2"' fixture "$scratch/fixture" "$status"
    ok "$name" \
        "$rc/$(cmp -s "$log" "$scratch/fixture" && echo full)/$(sed '$d' "$scratch/stdout" | cmp -s - "$scratch/expected" && echo excerpt)/$(printf '%s\n' "${footer% (*}" | sed -E 's/^>> quiet-run: (FAILED exit [0-9]+|ok) — //')" \
        "$status/full/excerpt/$summary"
    cmp -s "$scratch/expected" <(sed '$d' "$scratch/stdout") ||
        diff -u "$scratch/expected" <(sed '$d' "$scratch/stdout")
}

cat >"$scratch/fixture" <<'OUT'
   Compiling tools v0.1.0
     Running unittests src/lib.rs
running 4 tests
test add ... ok
test divide ... FAILED
test binary_a ... ok
test held ... ignored

failures:

---- divide stdout ----
divide panicked at src/lib.rs:5

failures:
    divide

test result: FAILED. 2 passed; 1 failed; 1 ignored; 0 measured; 0 filtered out; finished in 0.01s

     Running unittests src/main.rs
running 2 tests
test binary_b ... FAILED
test main ... ok

failures:

---- binary_b stdout ----
binary_b panicked at src/main.rs:5

failures:
    binary_b

test result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s
error: test failed, to rerun pass `--bin tools`
OUT
cat >"$scratch/expected" <<'OUT'
failures:
---- divide stdout ----
divide panicked at src/lib.rs:5
failures:
    divide
test result: FAILED. 2 passed; 1 failed; 1 ignored; 0 measured; 0 filtered out; finished in 0.01s
failures:
---- binary_b stdout ----
binary_b panicked at src/main.rs:5
failures:
    binary_b
test result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s
OUT
check_fixture "libtest keeps both failures and totals across binaries" 101 '3 passed; 2 failed; 1 ignored'

for targets in '1 target' '2 targets'; do
    cat >"$scratch/fixture" <<OUT
     Running unittests src/lib.rs
running 1 test
test bad ... FAILED

failures:

---- bad stdout ----
bad panicked at src/lib.rs:2

failures:
    bad

test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s

error: test failed, to rerun pass \`--lib\`
   Doc-tests tools

running 0 tests

test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s

error: $targets failed:
    \`--lib\`
    \`--test integ\`
OUT
    cat >"$scratch/expected" <<'OUT'
failures:
---- bad stdout ----
bad panicked at src/lib.rs:2
failures:
    bad
test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s
OUT
    check_fixture "no-fail-fast '$targets failed' trailer is neither counted nor excerpted" 101 '0 passed; 1 failed; 0 ignored'
done

run -- printf '%s\n' 'test result: ok. 4 passed; 0 failed; 1 ignored; 0 measured'
ok "green with a recognized format prints one summary line" \
    "$rc/$(wc -l <"$scratch/stdout")/${footer% (*}" \
    '0/1/>> quiet-run: ok — 4 passed; 0 failed; 1 ignored'

cat >"$scratch/fixture" <<'OUT'
 Downloading crates ...
    Checking tools v0.1.0
warning: unused variable
 --> src/lib.rs:1:2
  |
1 | let n = 1;
  |     ^ help: prefix it with an underscore

error[E0308]: mismatched types
 --> src/lib.rs:2:2
  |
2 |     n
  |     ^ expected `bool`, found integer

warning: `tools` (lib) generated 2 warnings (1 duplicate)
warning: build failed, waiting for other jobs to finish...
warning: 1 warning emitted
error: aborting due to 1 previous error
error: could not compile `tools` (lib) due to 1 previous error
OUT
sed -n '3,14p' "$scratch/fixture" >"$scratch/expected"
check_fixture "compiler keeps diagnostic blocks and omits trailers" 101 '1 error; 1 warning'

cat >"$scratch/fixture" <<'OUT'
   Compiling tools v0.1.0
    Finished test profile
        PASS [   0.001s] tools tests::good
    output ─
        passing output
        FAIL [   0.002s] tools tests::bad
    stdout ───
        broken
    stderr ───
        unexpected state

     TIMEOUT [  30.000s] tools tests::hung
────────────
     Summary [  30.003s] 3 tests run: 1 passed, 1 failed, 1 timed out, 0 skipped
        FAIL [   0.002s] tools tests::bad
error: test run failed
OUT
sed -n '6,10p;12p;15p' "$scratch/fixture" >"$scratch/expected"
check_fixture "nextest preserves failures with and without captured output" 100 \
    'Summary [  30.003s] 3 tests run: 1 passed, 1 failed, 1 timed out, 0 skipped'

cat >"$scratch/fixture" <<'OUT'
Test project /tmp/build
    Start 1: works
1/3 Test #1: works ............................   Passed    0.01 sec
    Start 2: breaks
2/3 Test #2: breaks ...........................***Failed    0.02 sec
assertion went wrong

second paragraph
    Start 3: aborts
3/3 Test #3: aborts ...........................***Exception: SegFault  0.01 sec
    Start 4: held
4/4 Test #4: held .............................***Skipped   0.00 sec
held back by a fixture

33% tests passed, 2 tests failed out of 3

Total Test time (real) =   0.04 sec

The following tests FAILED:
          2 - breaks (Failed)
          3 - aborts (SEGFAULT)
Errors while running CTest
OUT
sed -n '5,8p;10p;19,21p' "$scratch/fixture" >"$scratch/expected"
check_fixture "ctest keeps failing lines, captured output and failed names, not skipped ones" 8 '33% tests passed, 2 tests failed out of 3'

cat >"$scratch/fixture" <<'OUT'
running 4 tests
test result: ok. 4 passed; 0 failed; 0 ignored; 0 measured

something broke badly
OUT
cp "$scratch/fixture" "$scratch/expected"
check_fixture "a failure no parsed row explains prints the tail" 1 '4 passed; 0 failed; 0 ignored'

cat >"$scratch/fixture" <<'OUT'
thread 'main' has overflowed its stack
fatal runtime error: stack overflow
error: test failed, to rerun pass `--lib`
OUT
cp "$scratch/fixture" "$scratch/expected"
check_fixture "a log of only cargo trailers prints the tail" 101 '>> quiet-run: FAILED exit 101'

cat >"$scratch/fixture" <<'OUT'
test...........................................................Failed
- hook id: test
- duration: 0.2s
- exit code: 1

  test result: ok. 4 passed; 0 failed; 0 ignored; 0 measured

  check.sh: lint broke here
OUT
sed '5d' "$scratch/fixture" >"$scratch/expected"
check_fixture "a failed hook whose parsed rows are empty keeps its raw output" 1 '4 passed; 0 failed; 0 ignored'

cat >"$scratch/fixture" <<'OUT'
fmt............................................................Passed
- hook id: fmt
- duration: 0.1s
lint...........................................(no files to check)Skipped
error: Failed to restore stash: conflict
OUT
run --excerpt --prek "$scratch/fixture"
ok "prek mode with no failed hook prints the tail" \
    "$rc/$(cmp -s "$scratch/stdout" "$scratch/fixture" && echo tail)" '0/tail'

cat >"$scratch/fixture" <<'OUT'
lint...........................................................Passed
- hook id: lint
- duration: 0.1s

  warning: unused import
   --> src/lib.rs:1:1

  test result: ok. 10 passed; 0 failed; 0 ignored; 0 measured

test...........................................................Failed
- hook id: test
- duration: 0.2s
- exit code: 101

  Compiling tools v0.1.0
  test green ... ok
  failures:

  ---- broken stdout ----
  assertion failed

  failures:
      broken

  test result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured
format.........................................................Failed
- hook id: format
- files were modified by this hook

  formatted example.txt
OUT
cat >"$scratch/expected" <<'OUT'
test...........................................................Failed
- hook id: test
- duration: 0.2s
- exit code: 101
  failures:
  ---- broken stdout ----
  assertion failed
  failures:
      broken
  test result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured
format.........................................................Failed
- hook id: format
- files were modified by this hook
  formatted example.txt
OUT
check_fixture "prek hides passed hooks, filters failures and counts mixed formats across hooks" 1 \
    '0 errors; 1 warning; 11 passed; 1 failed; 0 ignored'

cp "$scratch/fixture" "$scratch/flat"
{ printf '✓ nested\n'; sed -n '1,9{s/^/  /;p;}' "$scratch/flat"; printf '× <workspace>\n'; sed -n '10,$s/^/  /p' "$scratch/flat"; } >"$scratch/fixture"
sed -i 's/^/  /' "$scratch/expected"
check_fixture "prek workspace indents failed hooks under project heads" 1 \
    '0 errors; 1 warning; 11 passed; 1 failed; 0 ignored'

before=$(find "$TMPDIR/quiet-run" -type f | wc -l)
run --excerpt "$scratch/fixture"
ok "excerpt mode only reads the existing log" \
    "$rc/$(cmp -s "$scratch/stdout" "$scratch/expected" && echo excerpt)/$(find "$TMPDIR/quiet-run" -type f | wc -l)" \
    "0/excerpt/$before"

awk 'BEGIN { for (i=1; i<=60; i++) print "{\"reason\":\"compiler-message\",\"message\":{\"level\":\"error\",\"rendered\":\"error: JSON-" i "\"}}" }' >"$scratch/fixture"
run -- bash -c 'cat "$1"; exit 22' fixture "$scratch/fixture"
ok "JSON diagnostics use the plain tail and have no summary" \
    "$rc/$(sed '$d' "$scratch/stdout" | cmp -s - <(tail -n40 "$scratch/fixture") && echo tail)/${footer%% (*}" \
    '22/tail/>> quiet-run: FAILED exit 22'

{
    for i in {1..5}; do
        printf 'hook %s.........................................................Failed\n- hook id: hook-%s\n\n' "$i" "$i"
        for n in {1..61}; do printf '  noisy hook %s, line %s\n' "$i" "$n"; done
    done
    cat <<'OUT'
tests..........................................................Failed
- hook id: tests

  failures:

  ---- late_libtest stdout ----
  too late for the body

  failures:
      late_libtest

  test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured

        FAIL [   0.002s] tools late_nextest

     Summary [  0.002s] 1 test run: 0 passed, 1 failed, 0 skipped

  1/1 Test #1: late_ctest .......................***Failed    0.02 sec

  0% tests passed, 1 tests failed out of 1

  The following tests FAILED:
            1 - late_ctest (Failed)
OUT
} >"$scratch/fixture"
run --excerpt "$scratch/fixture"
ok "caps mark omitted lines and protect failure names across every format" \
    "$rc/$(grep -cx '… 11 more lines' "$scratch/stdout")/$(sed -n '201p' "$scratch/stdout" | grep -cx '… 89 more lines, see log')/$(grep -cE '^hook [1-5]\.|^tests\.|^      late_libtest$|late_nextest$|late_ctest \(Failed\)$' "$scratch/stdout")/$(grep -c 'too late for the body' "$scratch/stdout")" \
    '0/3/1/9/0'

installer_target=$(python3 -B - "$SCRIPT_DIR/../dotfiles_install.py" "$scratch/install" <<'PY'
import importlib.util
from pathlib import Path
import sys

spec = importlib.util.spec_from_file_location("installer", sys.argv[1])
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)
for root, src, dst in installer.merge_mappings([installer.own_layer()]):
    if dst == ".local/bin/quiet-run.sh":
        target = Path(sys.argv[2]) / dst
        installer.link(root / src, target, dry_run=False)
        if target.is_symlink() and target.is_file():
            print(target.resolve())
PY
)
ok "built-in installer table links the script" "$(printf '%s\n' "$installer_target" | tail -n1)" \
    "$(realpath "$QUIET")"

report
