#!/usr/bin/env bash
# Tests the installer's copy table: files that must be materialized as real files
# instead of symlinked. WSL refuses to read .wslconfig through a reparse point, so
# it is copied, not linked. Covers symlink replacement, refresh-on-change, dry-run,
# and backing up a file the installer didn't write.
#
# Hermetic: a throwaway HOME with a fake source file; no touching the user's tree.
#
# Usage: test-install-copy.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test the installer's copy table (copy-not-symlink) in dotfiles_install.py."
    echo "Usage: test-install-copy.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# cd off the repo root so PYTHONPATH (not cwd) resolves the public module — the
# root holds a same-named private composer that would otherwise shadow it.
cd "$TMP"

HOME="$TMP" PYTHONPATH="$PUBLIC_DIR" python3 - "$TMP" > "$TMP/out.sh" 2>"$TMP/err" <<'PY'
import contextlib
import errno
import io
import shutil
import sys
from pathlib import Path
from unittest.mock import patch
import dotfiles_install as d

tmp = Path(sys.argv[1])
src = tmp / "repo/.wslconfig"
src.parent.mkdir(parents=True, exist_ok=True)
src.write_text("[wsl2]\nmemory=11GB\n")
dst = tmp / ".wslconfig"

# The old install left a symlink here; copy_file must replace it with a real file.
dst.symlink_to(src)
d.copy_file(src, dst, dry_run=False)
print("after_is_symlink=%d" % int(dst.is_symlink()))
print("content_ok=%d" % int(dst.read_text() == src.read_text()))

# A changed source refreshes the copy.
src.write_text("[wsl2]\nmemory=12GB\n")
d.copy_file(src, dst, dry_run=False)
print("refreshed=%d" % int(dst.read_text() == src.read_text()))

# dry-run touches nothing.
src.write_text("[wsl2]\nmemory=13GB\n")
d.copy_file(src, dst, dry_run=True)
print("dryrun_noop=%d" % int(dst.read_text() != src.read_text()))

# The refreshes above overwrote the installer's own copies.
backups = lambda: sorted(p.name for p in tmp.glob(".wslconfig.bak*"))
print("own_copy_backups=%d" % len(backups()))


def copy(dry_run=False):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        d.copy_file(src, dst, dry_run)
    return out.getvalue().splitlines()


# A hand edit since the last copy is someone else's content.
dst.write_text("mine\n")
wanted = [f"  backup {dst} -> {dst}.bak", f"  copy {dst} <- {src}"]
print("edit_dry_ok=%d" % int(copy(dry_run=True) == wanted and dst.read_text() == "mine\n" and not backups()))
print("edit_ok=%d" % int(copy() == wanted and dst.read_text() == src.read_text()))
print("edit_backup=%s" % (tmp / ".wslconfig.bak").read_text().strip())

# No record at all: a user's file is saved, under the next free name.
state = tmp / ".local/state/dotfiles/copied"
shutil.rmtree(state)
dst.write_text("theirs\n")
copy()
print("unrecorded_backup=%s" % (tmp / ".wslconfig.bak.1").read_text().strip())

# An up-to-date copy without a record is adopted silently, but not by a dry run.
shutil.rmtree(state)
adopt_out = copy(dry_run=True)
print("adopt_dry_writes=%d" % int(state.exists()))
adopt_out += copy()
src.write_text("[wsl2]\nmemory=14GB\n")
copy()
print("adopt_ok=%d" % int(adopt_out == [] and dst.read_text() == src.read_text() and len(backups()) == 2))

# Same with a stale record: here the user made the source's change by hand first.
src.write_text("[wsl2]\nmemory=15GB\n")
dst.write_text(src.read_text())
copy()
src.write_text("[wsl2]\nmemory=16GB\n")
copy()
print("stale_record_ok=%d" % int(dst.read_text() == src.read_text() and len(backups()) == 2))

# A file that can't be renamed (a mountpoint) is left alone.
dst.write_text("mounted\n")
with patch.object(Path, "rename", side_effect=OSError(errno.EBUSY, "busy")):
    busy = copy()
print("busy_ok=%d" % int(busy == [f"  skip (cannot replace: busy) {dst}"] and dst.read_text() == "mounted\n"))

# A directory in the way is backed up whole.
dst.unlink()
dst.mkdir()
copy()
print("dir_ok=%d" % int((tmp / ".wslconfig.bak.2").is_dir() and dst.read_text() == src.read_text()))

# .wslconfig is in the copy table, not the symlink table.
print("in_copy=%d" % int(".wslconfig" in [dst for _, dst in d.WINDOWS_COPY]))
print("not_linked=%d" % int(".wslconfig" not in [dst for _, dst in d.WINDOWS_ONLY]))
PY
source "$TMP/out.sh" 2>/dev/null || true

ok "symlink replaced by real file" "${after_is_symlink:-}" "0"
ok "copied content matches source" "${content_ok:-}"      "1"
ok "changed source refreshes copy" "${refreshed:-}"       "1"
ok "dry-run makes no change"        "${dryrun_noop:-}"      "1"
ok "own older copy gets no backup"  "${own_copy_backups:-}" "0"
ok "dry-run shows an edit's backup" "${edit_dry_ok:-}"      "1"
ok "edited copy is replaced"        "${edit_ok:-}"          "1"
ok "edited copy is backed up"       "${edit_backup:-}"      "mine"
ok "unrecorded file is backed up"   "${unrecorded_backup:-}" "theirs"
ok "dry-run adopts nothing"         "${adopt_dry_writes:-}" "0"
ok "current copy is adopted"        "${adopt_ok:-}"         "1"
ok "stale record is brought current" "${stale_record_ok:-}" "1"
ok "unrenamable file is left alone" "${busy_ok:-}"          "1"
ok "directory is backed up"         "${dir_ok:-}"           "1"
ok ".wslconfig is in copy table"    "${in_copy:-}"          "1"
ok ".wslconfig not in link table"   "${not_linked:-}"       "1"

report
