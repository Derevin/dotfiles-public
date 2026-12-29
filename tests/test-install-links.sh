#!/usr/bin/env bash
# Tests the installer's external-repo link tables: the repos.conf `links=<file>`
# marker, the two-column table parser, and that a present repo's declared symlinks
# are created through the normal link pipeline. A missing table warns; a repo that
# isn't on disk contributes nothing.
#
# Hermetic: a throwaway HOME with a fake extra repo under it; no network, no real
# repos.conf, no touching the user's tree.
#
# Usage: test-install-links.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test external-repo link tables in dotfiles_install.py (links= marker, table parse, linking)."
    echo "Usage: test-install-links.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# A fake extra repo with a directory and a regular file to link.
mkdir -p "$TMP/repos/skillpak/.claude/skills/myskill"
echo "stub skill" > "$TMP/repos/skillpak/.claude/skills/myskill/SKILL.md"
file_src="$TMP/repos/skillpak/settings.conf"
file_dst="$TMP/.config/skillpak/settings.conf"
printf 'stub settings\n' > "$file_src"
cat > "$TMP/repos/skillpak/dotfiles.links" <<'EOF'
# src (rel to repo)              dst (rel to $HOME)
.claude/skills/myskill           .claude/skills/myskill
settings.conf                   .config/skillpak/settings.conf
EOF

# A repos.conf: one repo marked with links=, one without.
mkdir -p "$TMP/layer"
cat > "$TMP/layer/repos.conf" <<'EOF'
skillpak  extra  git@example.com:me/skillpak.git  links=dotfiles.links
plain     extra  git@example.com:me/plain.git
EOF

# Run python from the temp dir, not the repo root: the root dir holds the private
# composer (also dotfiles_install.py), and cwd leads sys.path — from here only
# PYTHONPATH resolves the import, so it lands on the public module under test.
cd "$TMP"

HOME="$TMP" PYTHONPATH="$PUBLIC_DIR" python3 -B - "$TMP" > "$TMP/install.log" 2>"$TMP/err" <<'PY'
import atexit
import sys
from pathlib import Path
import dotfiles_install as d

tmp = Path(sys.argv[1])
results = {}


# atexit, so a raise mid-block still reports the results gathered before it.
@atexit.register
def write_results():
    with (tmp / "results.sh").open("w", newline="\n") as out:
        for key, value in results.items():
            print(f"{key}={value}", file=out)


repos = d.load_repos([d.Layer(tmp / "layer")])
results["links_skillpak"] = repos["skillpak"].links
results["links_plain"] = repos["plain"].links
results["extra_both"] = int(all(repos[name].tier == "extra" for name in ("skillpak", "plain")))

pairs = d.parse_link_table(tmp / "repos/skillpak/dotfiles.links")
results["npairs"] = len(pairs)
results["pair0_src"], results["pair0_dst"] = pairs[0]

layers = d.repo_link_layers(repos)
results["nlayers"] = len(layers)
results["root_ok"] = int(layers[0].root == tmp / "repos/skillpak")

for root, src, dst in d.merge_mappings(layers):
    d.link(root / src, d.HOME / dst, dry_run=False)
link = tmp / ".claude/skills/myskill"
results["is_symlink"] = int(link.is_symlink())
results["resolves_ok"] = int(link.resolve() == (tmp / "repos/skillpak/.claude/skills/myskill").resolve())
PY

invalid_results=$(LC_ALL=C grep -cEv '^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./-]*$' "$TMP/results.sh")
ok "results contain only assignments" "$invalid_results" "0"
if [[ "$invalid_results" == 0 ]]; then
    source "$TMP/results.sh"
fi

ok "links= parsed"                 "${links_skillpak:-}" "dotfiles.links"
ok "unmarked repo has no table"     "${links_plain:-}"    "None"
ok "both repos are extra"          "${extra_both:-}"     "1"
ok "table parsed two pairs"        "${npairs:-}"         "2"
ok "pair src"                      "${pair0_src:-}"      ".claude/skills/myskill"
ok "pair dst"                      "${pair0_dst:-}"      ".claude/skills/myskill"
ok "one layer built"              "${nlayers:-}"        "1"
ok "layer rooted at repo"          "${root_ok:-}"        "1"
ok "skill symlinked"               "${is_symlink:-}"     "1"
ok "symlink resolves to repo"      "${resolves_ok:-}"    "1"

file_state="unchanged"
if [[ ! -L "$file_dst" || ! "$file_dst" -ef "$file_src" ]]; then
    file_state="missing or incorrect symlink"
elif ! cmp -s "$file_src" <(printf 'stub settings\n'); then
    file_state="source content changed"
fi
ok "file link preserves source" "$file_state" "unchanged"

printf 'only_one_column\n' > "$TMP/bad.links"
if bad_links_error=$(HOME="$TMP" PYTHONPATH="$PUBLIC_DIR" python3 -B -c \
    'import pathlib, sys, dotfiles_install as d; d.parse_link_table(pathlib.Path(sys.argv[1]))' \
    "$TMP/bad.links" 2>&1 >/dev/null); then
    bad_links_error="command exited successfully"
fi
ok "malformed table rejected" "$bad_links_error" \
    "$TMP/bad.links:1: want 'src dst', got 'only_one_column'"

# A repo marked with links= but not on disk contributes no layer (and no error).
absent=$(HOME="$TMP" PYTHONPATH="$PUBLIC_DIR" python3 -B -c \
  "import dotfiles_install as d; print(len(d.repo_link_layers({'ghost': d.Repo('extra', 'remote', 'dotfiles.links')})))" 2>/dev/null)
ok "absent repo contributes nothing" "${absent:-}" "0"

report
