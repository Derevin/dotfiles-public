#!/usr/bin/env bash
# Tests what the installer's link() does with whatever already sits at the target.
#
# Hermetic: a throwaway HOME, no network, no touching the user's tree.
#
# Usage: test-install-link.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test link() in dotfiles_install.py: skip, backup and relink."
    echo "Usage: test-install-link.sh"
    exit 0
fi

PUBLIC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# cd off the repo root so PYTHONPATH (not cwd) resolves the public module: the
# root can hold a same-named private composer that would shadow it.
cd "$TMP"

HOME="$TMP" PYTHONPATH="$PUBLIC_DIR" python3 -B - <<'PY'
import contextlib
import errno
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import dotfiles_install as d


class LinkTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.src = self.root / "src.conf"
        self.src.write_text("repo\n")
        self.dst = self.root / "home/app.conf"
        self.dst.parent.mkdir()

    def link(self, dry_run=False):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            d.link(self.src, self.dst, dry_run)
        return out.getvalue().splitlines()

    def names(self):
        return sorted(p.name for p in self.dst.parent.iterdir())

    def test_correct_symlink_is_skipped(self):
        self.dst.symlink_to(self.src)
        inode = self.dst.lstat().st_ino
        self.assertEqual(self.link(), [])
        self.assertEqual(self.dst.lstat().st_ino, inode)

    def test_regular_file_is_backed_up(self):
        self.dst.write_text("mine\n")
        self.link()
        self.assertEqual(self.dst.resolve(), self.src.resolve())
        self.assertEqual((self.dst.parent / "app.conf.bak").read_text(), "mine\n")

    def test_wrong_target_is_relinked(self):
        old = self.root / "old.conf"
        old.write_text("old\n")
        self.dst.symlink_to(old)
        self.link()
        self.assertEqual(self.dst.resolve(), self.src.resolve())
        self.assertEqual(old.read_text(), "old\n")
        self.assertEqual(self.names(), ["app.conf"])

    def test_earlier_backups_are_kept(self):
        first = self.dst.with_name("app.conf.bak")
        first.write_text("first\n")
        # A dangling symlink holds its name too.
        second = self.dst.with_name("app.conf.bak.1")
        for free in (second, self.dst.with_name("app.conf.bak.2")):
            with self.subTest(free=free.name):
                self.dst.unlink(missing_ok=True)
                self.dst.write_text("mine\n")
                expected = [f"  backup {self.dst} -> {free}", f"  link {self.dst} -> {self.src}"]
                before = self.names()
                self.assertEqual(self.link(dry_run=True), expected)
                self.assertEqual(self.names(), before)
                self.assertEqual(self.link(), expected)
                self.assertEqual(free.read_text(), "mine\n")
                self.assertEqual(first.read_text(), "first\n")
            if free == second:
                second.unlink()
                second.symlink_to("gone")

    def test_unrenamable_file_is_left_alone(self):
        self.dst.write_text("mounted\n")
        with patch.object(Path, "rename", side_effect=OSError(errno.EBUSY, "busy")):
            self.assertEqual(self.link(), [f"  skip (cannot replace: busy) {self.dst}"])
        self.assertEqual(self.dst.read_text(), "mounted\n")

    def test_dry_run_matches_the_real_relink(self):
        old = self.root / "old.conf"
        for exists in (True, False):
            with self.subTest(old_target_exists=exists):
                if exists:
                    old.write_text("old\n")
                else:
                    old.unlink()
                self.dst.unlink(missing_ok=True)
                self.dst.symlink_to(old)
                expected = [f"  replace link {self.dst} (was -> {old})", f"  link {self.dst} -> {self.src}"]
                self.assertEqual(self.link(dry_run=True), expected)
                self.assertEqual(self.dst.readlink(), old)
                self.assertEqual(self.link(), expected)
                self.assertEqual(self.dst.resolve(), self.src.resolve())


unittest.main(argv=["test-install-link.sh"], verbosity=2)
PY
