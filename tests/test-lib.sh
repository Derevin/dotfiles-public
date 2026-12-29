#!/usr/bin/env bash
# Shared test helpers. Source, don't execute.
# A test file counts and reports; `[ "$FAILS" -eq 0 ]` is its exit status.

TESTS=0
FAILS=0

# ok <name> <actual> <expected>
ok() {
    TESTS=$((TESTS + 1))
    if [ "$2" = "$3" ]; then return 0; fi
    FAILS=$((FAILS + 1))
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$3" "$2" >&2
}

# fails <cmd...> — the command must exit non-zero.
fails() {
    TESTS=$((TESTS + 1))
    if ! "$@" >/dev/null 2>&1; then return 0; fi
    FAILS=$((FAILS + 1))
    printf 'FAIL %s: expected non-zero exit\n' "$*" >&2
}

stub_chrt() {
    cat > "$1/chrt" <<'STUB'
#!/usr/bin/env bash
[[ ${1:-} == -p && ${2:-} =~ ^[0-9]+$ ]] || exit 1
printf "pid %s's current scheduling policy: %s\n" "$2" "${TEST_POLICY:-SCHED_OTHER}"
STUB
    chmod +x "$1/chrt"
}

report() {
    printf '%d tests, %d failures\n' "$TESTS" "$FAILS"
    [ "$FAILS" -eq 0 ]
}
