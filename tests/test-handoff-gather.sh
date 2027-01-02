#!/usr/bin/env bash
set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$TEST_DIR/test-lib.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" PATH="$TMP/bin:/usr/bin:/bin"
export TASKS_ROOT="$TMP/tasks"
unset LAB_TASKS_ROOT
export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com
ctx="$HOME/repos/context/proj"
mkdir -p "$TMP/bin" "$TMP/repo" "$ctx"
cd "$TMP/repo" || exit 1
git init -qb main
git commit -qm Base --allow-empty
git switch -qc task
printf '#!/usr/bin/env bash\necho proj\n' > "$TMP/bin/find-project.sh"
printf '#!/usr/bin/env bash\n[[ $* == project ]] || exit 2\necho proj\n' > "$TMP/bin/taskania"
printf '#!/usr/bin/env bash\necho hlab-012-work\n' > "$TMP/bin/lab-current.sh"
cat > "$TMP/bin/gate-scan.sh" <<'STUB'
#!/usr/bin/env bash
if [[ ${SCAN_FAIL:-} ]]; then echo 'scan broke' >&2; exit 1; fi
if [[ ${SCAN_HIT:-} ]]; then echo 'src.rs:42 — ignore — #[ignore]'; fi
STUB
chmod +x "$TMP/bin/"*
task="$TMP/N012-work.md"
printf '# Work\n' > "$task"

gather() {
    rc=0
    out=$(bash "$TEST_DIR/../scripts/handoff-gather.sh" "$@" 2>&1) || rc=$?
}

gather "$task"
ok "empty sections and missing recipe are labelled" "$rc:$out" '0:Gate:
none
Status:
none
Branch:
task
./merge-to-main.sh executable: no
Commits:
none
What'"'"'s left:
none
Exercise:
no EXERCISE.md'

git commit -qm 'Implement work' --allow-empty
git checkout -q --detach HEAD
printf '#!/usr/bin/env bash\nexit 0\n' > merge-to-main.sh
chmod +x merge-to-main.sh
printf '\n## What'"'"'s left\n\n- Ship the rest.\n' >> "$task"
printf '# Exercise recipe\n' > "$ctx/EXERCISE.md"
sha=$(git rev-parse --short HEAD)
SCAN_HIT=1 gather "$task"
ok "populated sections inspect the tree without editing it" "$rc:$out" "0:Gate:
src.rs:42 — ignore — #[ignore]
Status:
?? merge-to-main.sh
Branch:
detached
./merge-to-main.sh executable: yes
Commits:
$sha Implement work
What's left:
present
Exercise:
$ctx/EXERCISE.md"
ok "gather preserves Git and the task" "$rc:$(git status --short):$(git rev-parse --short HEAD):$(tail -1 "$task")" "0:?? merge-to-main.sh:$sha:- Ship the rest."

mkdir -p "$TASKS_ROOT/proj/active"
cp "$task" "$TASKS_ROOT/proj/active/"
gather
ok "gather without a path resolves the active lab task" "$rc:$(grep -cFx present <<<"$out")" "0:1"

git update-ref refs/remotes/origin/main HEAD
gather "$task"
ok "commits already in origin/main are outside the handoff" "$rc:$(sed -n '/^Commits:/{n;p;}' <<<"$out")" "0:none"
git update-ref -d refs/remotes/origin/main
git update-ref refs/remotes/origin/master HEAD
gather "$task"
ok "origin/master takes precedence over a local main" "$rc:$(sed -n '/^Commits:/{n;p;}' <<<"$out")" "0:none"
git update-ref -d refs/remotes/origin/master
git branch -m main master
gather "$task"
ok "local master supplies the base without an origin or main" "$rc:$(sed -n '/^Commits:/{n;p;}' <<<"$out")" "0:$sha Implement work"

git branch -m master elsewhere
gather "$task"
ok "no base branch is an error, not an empty commit list" "$rc:$(grep -c '^unavailable: cannot find a base branch$' <<<"$out")" "1:1"

rm -r "$ctx"
SCAN_FAIL=1 gather "$TMP/missing.md"
ok "unreadable sections report errors and gathering still finishes" "$rc:$(grep -c '^unavailable: scan broke' <<<"$out"):$(grep -c '^unavailable: .*missing.md' <<<"$out"):$(grep -c '^no context directory$' <<<"$out")" "1:1:1:1"

report
