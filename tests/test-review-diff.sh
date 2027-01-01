#!/usr/bin/env bash
# Tests for scripts/review-diff.sh's error-handling screen and whole-function diffs, in
# a throwaway repo.
# Usage: test-review-diff.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the review-diff.sh tests."
    echo "Usage: test-review-diff.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
RD="$SCRIPT_DIR/../scripts/review-diff.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

mkdir "$TMP/repo" && cd "$TMP/repo" || exit 1
git init -q -b main .
mkdir src
printf 'fn f() {\n    let a = read().unwrap_or(0);\n    let b = 1;\n}\n' > src/a.rs
git add -A && git commit -qm base
git checkout -q -b work

# screen <file> <line>... — the verdict with <file> holding those lines, untracked or edited.
screen() {
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "${@:2}" > "$1"
    "$RD" | sed -n 's/^Error handling touched: //p'
    git clean -qfd && git checkout -q -- .
}
verdict() { screen "$@" | cut -d' ' -f1; }

ok "plain code is clear" "$(verdict src/b.rs 'fn g() -> u8 { 2 }')" no
ok "an error path beside the change doesn't count" \
    "$(verdict src/a.rs 'fn f() {' '    let a = read().unwrap_or(0);' '    let b = 2;' '}')" no
ok "a removed error path counts" "$(verdict src/a.rs 'fn f() {' '    let b = 1;' '}')" yes
while IFS='|' read -r name file line; do
    ok "$name counts" "$(verdict "$file" "$line")" yes
done <<'CASES'
unwrap_or|src/b.rs|let a = read().unwrap_or(0);
dropped Result|src/b.rs|let _ = write();
if let Ok|src/b.rs|if let Ok(a) = read() { use_it(a) }
catch|src/b.cpp|} catch (...) {
except|src/b.py|except OSError:
a tab-indented operator|src/b.rs|	let a = read()?;
CASES
ok "prose is clear" "$(verdict docs/a.md 'Some words.')" no
ok "a prompt counts" "$(verdict claude/commands/a.md 'Some words.')" yes
ok "a project CLAUDE.md counts" "$(verdict CLAUDE.md 'Some words.')" yes
ok "a shell script counts" "$(verdict tools/a.sh 'echo hi')" yes
ok "a file of unknown type counts" "$(verdict .testsweep 'x')" yes
ok "the file that decided it is named" "$(screen .testsweep x)" "yes (.testsweep)"
ok "an empty diff is clear" "$("$RD" | sed -n 's/^Error handling touched: //p')" no
ok "the diff follows its marker" "$("$RD" | tail -n 1)" "=== DIFF ==="

# body <file> <indent> — 40 numbered lines, so the first lies outside -U7 of a late edit.
body() { for i in $(seq 40); do printf '%slet v%d = %d;\n' "$1" "$i" "$i"; done; }
{ echo 'fn other() {'; echo '    let far = 1;'; echo '}'; echo; echo 'impl T {'; echo '    fn big(&self) {'; body '        '; echo '    }'; echo '}'; } > src/big.rs
{ echo '# Head'; echo; seq -f 'word %g' 40; } > notes.md
git add -A && git commit -qm big && git branch -qf main
sed -i 's/let v38 = 38/let v38 = 0/' src/big.rs
sed -i 's/^word 38$/word x/' notes.md
out=$("$RD")
has() { grep -cF -- "$1" <<< "$out"; }
ok "a changed Rust method is shown from its first line" "$(has '    fn big(&self) {')" 1
ok "the function beside it is not" "$(has 'let far = 1')" 0
ok "prose keeps plain context" "$(grep -cx ' word 1' <<< "$out")" 0
ok "each changed file appears once" "$(grep -c '^diff --git' <<< "$out")" 2
git checkout -q -- .

report
