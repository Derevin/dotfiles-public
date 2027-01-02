#!/usr/bin/env bash
set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$TEST_DIR/test-lib.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" PATH="$TMP/bin:/usr/bin:/bin"
export recipe="$HOME/repos/context/proj/EXERCISE.md" calls="$TMP/calls"
mkdir -p "$TMP/bin" "${recipe%/*}"
printf '#!/usr/bin/env bash\necho "${PROJECT:-proj}"\n' > "$TMP/bin/find-project.sh"
cat > "$TMP/bin/context-commit.sh" <<'STUB'
#!/usr/bin/env bash
[[ "$*" == 'proj: exercise — recipe gaps' ]] || exit 2
if [[ ! -s "$calls" ]]; then
    cat "$recipe" > "$calls.first"
    echo publish >> "$calls"
    if [[ ${OTHER_EDIT:-} ]]; then printf '%s\n' '- Another session edit.' >> "$recipe"; fi
    if [[ ${FAIL_FIRST:-} ]]; then echo 'cannot reach remote' >&2; exit 1; fi
else
    if [[ -e "$recipe" ]]; then cat "$recipe" > "$calls.retry"; fi
    echo retry >> "$calls"
    if [[ ${FAIL_RETRY:-} ]]; then echo 'still offline' >&2; exit 1; fi
fi
STUB
chmod +x "$TMP/bin/"*

gaps() {
    rc=0
    out=$(printf '%s' "$1" | bash "$TEST_DIR/../scripts/recipe-gaps.sh" 2>&1) || rc=$?
}

before=$'# Existing recipe\n\n- Known gap.\n- Longer than new.\n'
printf '%s' "$before" > "$recipe"
gaps $'Known gap.\n\nLonger than\nLonger than\n '
ok "publish adds one literal bullet and skips repeats" "$rc:$out:$(cat "$calls.first" 2>/dev/null):$(cat "$calls")" "0:Recipe gaps added: 1:${before}- Longer than:publish"
: > "$calls"
gaps $'Known gap.\nLonger than\n'
ok "duplicates alone leave the recipe unpublished" "$rc:$out:$(cat "$calls")" '0:Recipe gaps added: 0:'

rm "$recipe"
gaps 'First gap.'
ok "missing recipe is created with its heading" "$rc:$(cat "$calls.first" 2>/dev/null)" '0:# Exercise recipe — proj

- First gap.'

for before in '' '# No final newline' $'# Existing\n\n- Keep this.\n'; do
    : > "$calls"
    printf '%s' "$before" > "$recipe"
    cp "$recipe" "$TMP/before"
    FAIL_FIRST=1 gaps $'New gap.\nSecond gap.\n'
    want=${before:+${before%$'\n'}$'\n'}
    [[ -n $before ]] || want=
    ok "published bytes start each bullet on its own line" "$(cat "$calls.first")" "${want}- New gap.
- Second gap."
    ok "failed publish restores exact bytes and retries" "$rc:$(grep -c 'cannot reach remote' <<<"$out"):$(cat "$calls"):$(cmp -s "$TMP/before" "$recipe"; echo "$?"):$(cmp -s "$TMP/before" "$calls.retry"; echo "$?")" "1:1:publish
retry:0:0"
done

: > "$calls"
OTHER_EDIT=1 FAIL_FIRST=1 FAIL_RETRY=1 gaps $'Remove this.\n'
ok "rollback preserves unrelated additions and reports both errors" "$rc:$(grep -c 'cannot reach remote' <<<"$out"):$(grep -c 'still offline' <<<"$out"):$(grep -c 'may still hold them unpublished' <<<"$out"):$(cat "$calls.retry" 2>/dev/null):$(cat "$recipe")" "1:1:1:1:${before}- Another session edit.:${before}- Another session edit."

rm "$recipe"
: > "$calls"
FAIL_FIRST=1 gaps $'New recipe gap.\n'
ok "failed publish of a new recipe removes the file before retry" "$rc:$(cat "$calls"):$(test -e "$recipe"; echo "$?")" "1:publish
retry:1"

: > "$calls"
PROJECT=.. gaps $'Escaping gap.\n'
ok "a project outside the context store is refused" "$rc:$(grep -c 'single context directory' <<<"$out"):$(test -e "$HOME/repos/EXERCISE.md"; echo "$?"):$(cat "$calls")" "1:1:1:"

rm -r "${recipe%/*}"
: > "$calls"
gaps $'Gap without a context directory.\n'
ok "no context directory prevents writing and publishing" "$rc:$(grep -c 'no context directory' <<<"$out"):$(test -e "${recipe%/*}"; echo "$?"):$(cat "$calls")" "1:1:1:"

report
