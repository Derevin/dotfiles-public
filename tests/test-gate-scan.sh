#!/usr/bin/env bash
# Tests for scripts/gate-scan.sh against a throwaway repo whose branch weakens
# the gate in every way the scan knows, committed, uncommitted and untracked.
# Usage: test-gate-scan.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the gate-scan.sh tests."
    echo "Usage: test-gate-scan.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
GS="$SCRIPT_DIR/../scripts/gate-scan.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${@:2}" > "$1"; }

ok "help exits 0" "$("$GS" --help >/dev/null; echo $?)" 0
ok "help has a Usage line" "$("$GS" --help | grep -c '^Usage:')" 1

mkdir "$TMP/nogit"
ok "outside a git repo: silent, exit 0" "$(cd "$TMP/nogit" && "$GS" 2>&1; echo "rc=$?")" rc=0

git init -q -b dev "$TMP/nobase"
git -C "$TMP/nobase" commit -q --allow-empty -m x
ok "no base branch: says so on stdout, exit 0" \
    "$(cd "$TMP/nobase" && "$GS" 2>/dev/null; echo "rc=$?")" \
    "$(printf '%s\n' 'gate-scan.sh: no base branch to diff against, nothing scanned' rc=0)"

R="$TMP/repo"
git init -q -b main "$R"
cd "$R" || exit 1

put src/keep.rs 'pub fn keep() {}'
put src/lib.rs \
    'pub fn add(a: i32, b: i32) -> i32 { a + b }' \
    '' \
    '#[cfg(test)]' \
    'mod tests {' \
    '    use super::*;' \
    '' \
    '    #[test]' \
    '    fn adds() { assert_eq!(add(1, 2), 3); }' \
    '' \
    '    #[test]' \
    '    fn adds_zero() { assert_eq!(add(0, 0), 0); }' \
    '}'
put src/moved.rs '#[test]' 'fn a() {}' 'fn helper() {}'
put src/x.cpp 'int f() { return 0; }'
put tests/it.rs '#[test]' 'fn it() {}'
put src/old_test.py 'def test_x(): pass'
put web/a.test.js 'test("x", () => {});'
put scripts/test-foo.sh 'true'
put .pre-commit-config.yaml 'repos: []'
put clippy.toml 'msrv = "1.70"'
put .clang-tidy "Checks: '*'"
put .cargo/mutants.toml 'timeout = 60'
put .clippy.toml 'a = 1' '' 'b = 2'
put .rustfmt.toml 'max_width = 100'
put Cargo.toml \
    '[package]' \
    'name = "x"' \
    '' \
    '[dependencies]' \
    'serde = "1"' \
    '' \
    '[lints.clippy]' \
    'pedantic = "warn"' \
    'unwrap_used = "deny"'
put ws/Cargo.toml \
    '[workspace]' \
    'members = []' \
    '' \
    '[workspace.lints.rust]' \
    'unsafe_code = "forbid"' \
    'missing_docs = "warn"'
put deps/Cargo.toml '[package]' 'name = "d"' '' '[dependencies]' 'serde = "1"'
put lt/Cargo.toml '[package]' 'name = "l"' '' '[lints.rust]' 'unsafe_code = "forbid"' '' '[lints.clippy]' 'pedantic = "warn"'
git add -A && git commit -qm base

ok "a clean branch: silent" "$("$GS" 2>&1)" ""

git switch -qc feat

# Committed.
put src/keep.rs \
    '#![allow(unused)]' \
    '#[allow(dead_code)]' \
    'pub fn keep() {}' \
    '#[expect(clippy::needless_return)]' \
    'fn a() {}' \
    '#[cfg_attr(test, allow(unused))]' \
    'fn b() {}'
git rm -q tests/it.rs src/old_test.py web/a.test.js scripts/test-foo.sh .cargo/mutants.toml
put clippy.toml 'msrv = "1.70"' 'too-many-arguments-threshold = 12'
put src/moved.rs 'fn helper() {}' '#[test]' 'fn a() {}'
git mv .rustfmt.toml .rustfmt.toml.off
git add -A && git commit -qm weaken

# Uncommitted.
printf '%s\n' '#[test]' '#[ignore]' 'fn slow() { todo!() }' 'fn c() { unimplemented!("later") }' >> src/keep.rs
put src/x.cpp 'int f() { return 0; }' 'int g() { return 1; } // NOLINT(readability-*)'
put .pre-commit-config.yaml 'repos: [] # skip'
put .clang-tidy "Checks:  '*'"
sed -i '10,11d' src/lib.rs
sed -i 's/unwrap_used = "deny"/unwrap_used = "allow"/' Cargo.toml
sed -i '/missing_docs/d' ws/Cargo.toml
sed -i 's/serde = "1"/serde = "2"/' deps/Cargo.toml
sed -i '2d' .clippy.toml
sed -i '7,8d' lt/Cargo.toml

# Untracked.
put rustfmt.toml 'max_width = 200'
put src/x.h '// NOLINTNEXTLINE(bugprone-x)' 'int h();'
put newcrate/Cargo.toml '[package]' 'name = "n"' '' '[lints.rust]' 'unsafe_code = "allow"'
put notes.md '#[allow(dead_code)] and NOLINT and todo!() are flagged in code only'
put tool.sh "grep -n '#\[allow(' src  # NOLINT"

out=$("$GS" 2>"$TMP/err")
rc=$?
ok "exit 0 with hits" "$rc" 0
ok "no stderr" "$(cat "$TMP/err")" ""

expected=(
    "src/keep.rs:1 — allow — #![allow(unused)]"
    "src/keep.rs:2 — allow — #[allow(dead_code)]"
    "src/keep.rs:4 — allow — #[expect(clippy::needless_return)]"
    "src/keep.rs:6 — allow — #[cfg_attr(test, allow(unused))]"
    "src/keep.rs:9 — ignore — #[ignore]"
    "src/keep.rs:10 — todo — fn slow() { todo!() }"
    "src/keep.rs:11 — todo — fn c() { unimplemented!(\"later\") }"
    "src/x.cpp:2 — nolint — int g() { return 1; } // NOLINT(readability-*)"
    "src/x.h:1 — nolint — // NOLINTNEXTLINE(bugprone-x)"
    "tests/it.rs:0 — deleted-test — file deleted"
    "src/old_test.py:0 — deleted-test — file deleted"
    "web/a.test.js:0 — deleted-test — file deleted"
    "scripts/test-foo.sh:0 — deleted-test — file deleted"
    "src/lib.rs:10 — deleted-test — 1 #[test] removed, 0 added"
    ".pre-commit-config.yaml:1 — gate-file — repos: [] # skip"
    "clippy.toml:2 — gate-file — too-many-arguments-threshold = 12"
    ".clang-tidy:1 — gate-file — Checks:  '*'"
    ".cargo/mutants.toml:0 — gate-file — file deleted"
    "rustfmt.toml:1 — gate-file — max_width = 200"
    ".clippy.toml:2 — gate-file — -"
    ".rustfmt.toml.off:0 — gate-file — changed without a content diff"
    "Cargo.toml:9 — lints — unwrap_used = \"allow\""
    "ws/Cargo.toml:4 — lints — -missing_docs = \"warn\""
    "lt/Cargo.toml:0 — lints — -[lints.clippy]"
)
for line in "${expected[@]}"; do
    ok "hit: $line" "$(grep -cxF -- "$line" <<< "$out")" 1
done
ok "nothing else" "$(grep -c . <<< "$out")" "${#expected[@]}"

cp "$GS" "$TMP/lone-scan.sh"
ok "no gate-file list: says so on stdout" \
    "$("$TMP/lone-scan.sh" 2>/dev/null | grep -cxF 'gate-scan.sh: no gate-file list from gate-guard.sh, gate-file hits skipped')" 1

report
