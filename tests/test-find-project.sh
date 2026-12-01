#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test project name lookup from checkouts, symlinks and overrides."
    echo "Usage: test-find-project.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
finder="$SCRIPT_DIR/../scripts/find-project.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
repo="$TMP/physical/Actual"
mkdir -p "$HOME/repos/dotfiles" "$repo/child" "$TMP/logical" "$TMP/outside"
git init -q "$repo"
printf '%s\n' '# Fleet = ignored' 'Fleetish = ignored' 'Fleet = mapped' 'Fleet=second' \
    > "$HOME/repos/dotfiles/projects.conf"

project_from() (cd "$1" && PWD="$PWD${2:-}" bash "$finder")

for suffix in -hwt12 -dwtlegacy -cwt7 -hlab-tmp1 -dlab-123-slug -clab-tmp2; do
    checkout="$TMP/logical/Fleet$suffix"
    ln -s "$repo" "$checkout"
    ok "logical checkout strips $suffix before looking up the first mapping" \
        "$(project_from "$checkout/child")" mapped
done
ok "an inherited PWD with trailing slashes keeps its checkout name" \
    "$(project_from "$checkout" ///)" mapped

ok "physical checkout root uses its lowercase basename" "$(project_from "$repo")" actual
ok "unmapped checkout uses its lowercase basename" "$(project_from "$repo/child")" actual
ln -s "$repo" "$TMP/logical/Fleet-hwt-dev"
ok "host worktree suffix requires a digit" "$(project_from "$TMP/logical/Fleet-hwt-dev")" fleet-hwt-dev

printf '%s\n' 'parent' > "$TMP/logical/.find-project.conf"
ok "override walk includes logical ancestors outside the checkout" \
    "$(project_from "$checkout/child")" parent

printf '\n  # ignored\n   bare-name  \n\tproject\t=\tfirst-name  \nproject=second-name\n' \
    > "$repo/.find-project.conf"
ok "nearest override prefers the first project assignment over a bare name" \
    "$(project_from "$checkout/child")" first-name

printf '\t # ignored\n \n  child-name  ' > "$repo/child/.find-project.conf"
ok "bare override works without a trailing newline" "$(project_from "$checkout/child")" child-name

printf '\n  # ignored\n' > "$repo/child/.find-project.conf"
ok "empty override falls through to the checkout name" "$(project_from "$checkout/child")" mapped

ln -s "$repo" "$TMP/Build.V2"
printf 'BuildXV2 = regexp-match\nBuild.V2 = literal-match\n' > "$HOME/repos/dotfiles/projects.conf"
printf '\n' > "$repo/.find-project.conf"
ok "projects.conf keeps the first basename pattern match" "$(project_from "$TMP/Build.V2")" regexp-match

printf 'unused\n' > "$TMP/outside/.find-project.conf"
outside=$(project_from "$TMP/outside" 2>&1)
ok "outside git fails even with an override" "$?|$outside" '1|error: not in a git repo'
help=$(cd "$TMP/outside" && bash "$finder" --help)
ok "help works outside git" "$?|$(grep -c '^Usage:' <<< "$help")" '0|1'

report
