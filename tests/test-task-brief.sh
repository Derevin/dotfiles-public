#!/usr/bin/env bash
set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$TEST_DIR/test-lib.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" TASKS_ROOT="$TMP/tasks" PATH="$TMP/bin:/usr/bin:/bin"
unset LAB_TASKS_ROOT
queue="$TASKS_ROOT/queue"
ctx="$HOME/repos/context/work"
mkdir -p "$TMP/bin" "$queue"/{todo,planned,planning,active,done,canceled} "$ctx/adr"
printf 'private glossary text\n' > "$ctx/GLOSSARY.md"
printf 'private ADR text\n' > "$ctx/adr/001-choice.md"
printf '# Write it\n\nDepends: 005, 006\n\nThe full brief.\n' > "$queue/todo/N010-write.md"
touch "$queue/done/N005-prereq.md" "$queue/done/N006-prereq.md"
printf '# Ready\n\nExample task header:\n\n```\nDepends: 099\n```\n' > "$queue/planned/N011-ready.md"
printf '# Blocked\n\nDepends: 009, 008\n' > "$queue/todo/N012-blocked.md"
touch "$queue/canceled/N009-old.md"
cat > "$TMP/bin/taskania" <<'STUB'
#!/usr/bin/env bash
set -eu
queue="$TASKS_ROOT/queue"
case "$*" in
    project) echo queue ;;
    'claim N010-write.md'|'claim N012-blocked.md')
        mv "$queue/todo/$2" "$queue/planning/$2"; echo "--- Claimed: queue/$2 ---"; cat "$queue/planning/$2" ;;
    'claim N011-ready.md')
        mv "$queue/planned/$2" "$queue/active/$2"; echo "--- Claimed: queue/$2 ---"; cat "$queue/active/$2" ;;
    *) echo "unexpected taskania call: $*" >&2; exit 2 ;;
esac
STUB
cat > "$TMP/bin/context-sync.sh" <<'STUB'
#!/usr/bin/env bash
if [[ ${SYNC_FAIL:-} ]]; then echo 'could not reach context remote' >&2; exit 1; fi
STUB
printf '#!/usr/bin/env bash\necho "${PROJECT:-work}"\n' > "$TMP/bin/find-project.sh"
chmod +x "$TMP/bin/"*

brief() {
    rc=0
    out=$(bash "$TEST_DIR/../scripts/task-brief.sh" "$@" 2>&1) || rc=$?
}

brief 010
ok "plain brief has the metadata and exact body" "$rc:$out" "0:Project: queue
Task file: $queue/todo/N010-write.md
Status: todo
Context: $ctx
  GLOSSARY.md
  adr/001-choice.md
Task text:
$(cat "$queue/todo/N010-write.md")"
ok "plain brief leaves the task in todo" "$rc:$(test -f "$queue/todo/N010-write.md"; echo "$?")" "0:0"

brief --claim planned 010
ok "wrong status refuses with the actual status" "$rc:$(grep -c 'todo/' <<<"$out"):$(test -f "$queue/todo/N010-write.md"; echo "$?")" "1:1:0"

brief --claim todo N010-write.md
ok "claim a todo with done dependencies" "$rc:$(grep -c "^Task file: $queue/planning/N010-write.md$" <<<"$out"):$(test -f "$queue/planning/N010-write.md"; echo "$?")" "0:1:0"

brief --claim planned 011-ready
ok "claim a planned task with a Depends example in the body" "$rc:$(grep -c "^Task file: $queue/active/N011-ready.md$" <<<"$out"):$(test -f "$queue/active/N011-ready.md"; echo "$?")" "0:1:0"

brief --claim todo 012
ok "missing and canceled dependencies both refuse the claim" "$rc:$(grep -c '009.*008' <<<"$out"):$(test -f "$queue/todo/N012-blocked.md"; echo "$?")" "1:1:0"

brief --claim todo --ignore-depends 012
ok "explicit waiver moves the blocked task" "$rc:$(grep -c '^Status: planning$' <<<"$out"):$(test -f "$queue/planning/N012-blocked.md"; echo "$?")" "0:1:0"

SYNC_FAIL=1 brief 011
ok "sync failure warns and leaves the brief available" "$rc:$(grep -c 'context store may be stale.*could not reach context remote' <<<"$out"):$(grep -c '^# Ready$' <<<"$out")" "0:1:1"

PROJECT=../.. brief 011
ok "a project outside the context store is refused" "$rc:$(grep -c 'single context directory' <<<"$out"):$(grep -c '^Task text:$' <<<"$out")" "1:1:0"

printf '# Bad id\n\nDepends: 5\n' > "$queue/todo/N013-bad.md"
brief --claim todo 013
ok "an unreadable dependency refuses the claim" "$rc:$(grep -c 'invalid Depends: id 5' <<<"$out"):$(test -f "$queue/todo/N013-bad.md"; echo "$?")" "1:1:0"

printf '# Twice\n\nDepends: 007\n' > "$queue/todo/N014-twice.md"
touch "$queue/done/N007-one.md" "$queue/done/H007-two.md"
brief --claim todo 014
ok "an ambiguous dependency refuses the claim" "$rc:$(grep -c 'cannot check dependency 007' <<<"$out"):$(test -f "$queue/todo/N014-twice.md"; echo "$?")" "1:1:0"

printf '# Trailer\n\nOne line of pitch.\n\n````\n```\nDepends: 098\n```\n````\n\n```\n```sh\nDepends: 097\n```\n\nDepends: 005, 009\n\n## Scope\n\nDepends: 008\n' > "$queue/todo/N015-trailer.md"
brief --claim todo 015
ok "dependencies below body text and a fenced example refuse the claim" "$rc:$(grep -c 'missing from done/: 009 008$' <<<"$out"):$(test -f "$queue/todo/N015-trailer.md"; echo "$?")" "1:1:0"

report
