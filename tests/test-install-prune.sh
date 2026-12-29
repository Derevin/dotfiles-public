#!/usr/bin/env bash
# Tests that an install over an older one removes the links it no longer maps:
# every name in REMOVED, linked into the dotfiles tree at a source that is gone.
# A link pointing elsewhere and a regular file under such a name stay.
#
# Hermetic: runs the installer's main() against a throwaway HOME, with the steps
# that reach past it (clones, downloads, GNOME, tmux) stubbed out.
#
# Usage: test-install-prune.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test that dotfiles_install.py prunes the stale links named in REMOVED."
    echo "Usage: test-install-prune.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# cd off the repo root so PYTHONPATH (not cwd) resolves the public module: the
# root can hold a same-named private composer that would shadow it.
cd "$TMP"

# install <home> [installer args...]
install() {
    local home=$1
    shift
    HOME="$home" PYTHONPATH="$PUBLIC_DIR" python3 -B - "$@" <<'PY'
import dotfiles_install as d

d.LINUX_TARBALLS = []
d.LINUX_URL_ARTIFACTS = []
d.load_repos = lambda layers: ({}, {}, {})
d.verify_dotfiles_location = lambda root: None
d.apply_gnome_keybindings = lambda *args: None
d.reload_tmux_conf = lambda *args: None
d.main()
PY
}

removed=$(PYTHONPATH="$PUBLIC_DIR" python3 -B -c \
    'import dotfiles_install as d; print("\n".join(d.REMOVED))')
mapfile -t names <<< "$removed"
ok "REMOVED lists names" "$([[ -n "$removed" && ${#names[@]} -gt 2 ]] && echo yes)" "yes"

# seed <home>: an old install's links, each to a source that no longer exists.
seed() {
    local name
    for name in "${names[@]}"; do
        mkdir -p "$1/$(dirname "$name")"
        ln -s "$PUBLIC_DIR/gone/$(basename "$name")" "$1/$name"
    done
}

# left <home>: how many of the names are still links.
left() {
    local name n=0
    for name in "${names[@]}"; do
        [[ -L "$1/$name" ]] && n=$((n + 1))
    done
    echo "$n"
}

seed "$TMP/old"
install "$TMP/old" --dry-run > "$TMP/dry.log" 2>&1
ok "dry run exits 0" "$?" "0"
ok "dry run keeps every link" "$(left "$TMP/old")" "${#names[@]}"

install "$TMP/old" > "$TMP/install.log" 2>&1
ok "install exits 0" "$?" "0"
ok "install removes every stale link" "$(left "$TMP/old")" "0"

seed "$TMP/own"
ln -sfn "$TMP/elsewhere" "$TMP/own/${names[0]}"
rm "$TMP/own/${names[1]}"
echo mine > "$TMP/own/${names[1]}"
install "$TMP/own" > "$TMP/own.log" 2>&1
ok "a link pointing elsewhere stays" "$(readlink "$TMP/own/${names[0]}")" "$TMP/elsewhere"
ok "a regular file stays" "$(cat "$TMP/own/${names[1]}")" "mine"
ok "only the foreign link is left" "$(left "$TMP/own")" "1"

report
