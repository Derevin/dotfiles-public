#!/usr/bin/env bash
# Tests the installer's main(): cloning the repos of repos.conf, then linking.
#
# Hermetic: a throwaway HOME, no network, no touching the user's tree.
#
# Usage: test-install-main.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test main() in dotfiles_install.py: clones, links and exit status."
    echo "Usage: test-install-main.sh"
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
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from contextlib import ExitStack
from unittest.mock import patch

import dotfiles_install as d

own_layer = d.own_layer


class MainTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.home = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.remote = self.home / "remote.git"
        subprocess.run(["git", "init", "-q", "--bare", str(self.remote)], check=True)
        self.layer = self.make_layer("own", [("app.conf", ".config/app.conf")])
        for name, value in {
            "HOME": self.home,
            "own_layer": lambda: self.layer,
            "verify_dotfiles_location": lambda root: None,
            "apply_gnome_keybindings": lambda *args: None,
            "reload_tmux_conf": lambda *args: None,
            "_actions_taken": 0,
        }.items():
            stack.enter_context(patch.object(d, name, value))

    def make_layer(self, name, common=()):
        root = self.home / name
        root.mkdir()
        for src, _ in common:
            (root / src).write_text("conf\n")
        return d.Layer(root, common=common)

    def main(self, *args, extra_layers=()):
        """The installer's (exit status, output)."""
        out = io.StringIO()
        status = 0
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out), \
                patch.object(sys, "argv", ["dotfiles_install.py", *args]):
            try:
                d.main(extra_layers=extra_layers)
            except SystemExit as e:
                status = e.code
        return status, out.getvalue()

    def linked(self):
        return (self.home / ".config/app.conf").is_symlink()

    def test_core_repo_is_cloned_and_mappings_linked(self):
        self.layer.repos_conf.write_text(f"tasks core {self.remote}\nopt extra {self.remote}\n")
        self.assertIn(self.main()[0], (0, None))
        self.assertTrue((self.home / "repos/tasks/.git").is_dir())
        self.assertFalse((self.home / "repos/opt").exists())
        self.assertTrue(self.linked())

    def test_task_workflow_commands_are_on_path(self):
        names = ("task-brief.sh", "task-complete.sh", "handoff-gather.sh", "recipe-gaps.sh")
        with patch.object(d, "own_layer", own_layer), patch.object(d, "load_repos", return_value={}):
            self.assertEqual(self.main("--no-provision")[0], 0)
        for name in names:
            with self.subTest(name=name):
                subprocess.run([name, "--help"], check=True,
                               env={"PATH": f"{self.home}/.local/bin:/usr/bin:/bin"},
                               stdout=subprocess.DEVNULL)

    def test_rerun_with_the_repo_cloned_succeeds(self):
        self.layer.repos_conf.write_text(f"tasks core {self.remote}\n")
        for _ in range(2):
            self.assertIn(self.main()[0], (0, None))

    def test_skipped_core_clone_on_windows_is_no_failure(self):
        with patch.object(d, "IS_WINDOWS", True):
            self.assertTrue(d.clone_repo("tasks", str(self.remote), False))
        self.assertFalse((self.home / "repos/tasks").exists())

    def test_failed_clone_still_links_then_exits_1(self):
        gone = self.home / "gone.git"
        self.layer.repos_conf.write_text(
            f"bad core {gone}\ntasks core {self.remote}\nopt extra {gone}\nfine extra {self.remote}\n")
        for args in ((), ("--extra", "opt", "fine")):
            with self.subTest(args=args):
                (self.home / ".config/app.conf").unlink(missing_ok=True)
                status, out = self.main(*args)
                self.assertEqual(status, 1)
                self.assertEqual(out.count(f"  warn: clone failed {gone}: "), 1 + bool(args))
                self.assertTrue((self.home / "repos/tasks").is_dir())
                self.assertTrue(self.linked())
        self.assertTrue((self.home / "repos/fine").is_dir())

    def test_failed_extra_alone_exits_1(self):
        self.layer.repos_conf.write_text(f"opt extra {self.home / 'gone.git'}\n")
        self.assertEqual(self.main("--extra", "opt")[0], 1)
        self.assertTrue(self.linked())

    def test_missing_git_counts_as_a_failed_clone(self):
        self.layer.repos_conf.write_text(f"tasks core {self.remote}\n")
        with patch.object(d.subprocess, "run", side_effect=FileNotFoundError("git")):
            status, out = self.main()
        self.assertEqual(status, 1)
        self.assertIn("warn: clone failed", out)
        self.assertTrue(self.linked())

    def test_later_layer_replaces_the_whole_repo_entry(self):
        later = self.make_layer("later")
        self.layer.repos_conf.write_text(f"pak core {self.remote} links=pak.links\n")
        later.repos_conf.write_text(f"pak extra {self.remote}\n")
        self.assertIn(self.main(extra_layers=[later])[0], (0, None))
        self.assertFalse((self.home / "repos/pak").exists())
        self.assertIn(self.main("--extra", "pak", extra_layers=[later])[0], (0, None))
        self.assertTrue((self.home / "repos/pak").is_dir())
        (self.home / "repos/pak/pak.links").write_text("pak.conf .config/pak.conf\n")
        self.assertEqual(len(d.repo_link_layers(d.load_repos([self.layer]))), 1)
        self.assertEqual(d.repo_link_layers(d.load_repos([self.layer, later])), [])

    def test_unknown_tier_is_refused(self):
        self.layer.repos_conf.write_text(f"tasks cor {self.remote}\n")
        self.assertEqual(self.main()[0], "repos.conf: bad tier 'cor' for 'tasks' (want core|extra)")
        self.assertFalse(self.linked())

    def test_extra_is_refused_on_windows(self):
        self.layer.repos_conf.write_text(f"opt extra {self.remote}\n")
        with patch.object(d, "IS_WINDOWS", True):
            status, out = self.main("--extra", "opt")
        self.assertNotIn(status, (0, None))
        self.assertIn("repos are not cloned on Windows", out)
        self.assertNotIn("install: ✓", out)
        self.assertFalse(self.linked())


unittest.main(argv=["test-install-main.sh"], verbosity=2)
PY
