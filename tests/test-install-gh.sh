#!/usr/bin/env bash
# Usage: test-install-gh.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test gh provisioning from GitHub's apt repo without sudo or network."
    echo "Usage: test-install-gh.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
python3 -B - "$SCRIPT_DIR/../dotfiles_install.py" <<'PY'
from contextlib import ExitStack
import hashlib
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("installer", sys.argv[1])
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)

run = subprocess.run
KEY = b"keyring bytes"
SOURCES = ("deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg]"
           " https://cli.github.com/packages stable main\n")
INSTALL = [["apt-get", "update"], ["apt-get", "install", "-y", "gh"]]


class GhTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.keyring = self.root / "etc/apt/keyrings/githubcli-archive-keyring.gpg"
        self.sources = self.root / "etc/apt/sources.list.d/github-cli.list"
        self.installed = True
        self.fail_install = False
        self.served = KEY
        self.changes = []
        stack.enter_context(patch.object(installer, "Path", side_effect=lambda path: self.root / path.lstrip("/")))
        stack.enter_context(patch.object(installer, "GH_KEYRING_SHA", hashlib.sha256(KEY).hexdigest()))
        stack.enter_context(patch.object(
            installer.urllib.request, "urlopen", side_effect=lambda *args, **kwargs: io.BytesIO(self.served)))
        stack.enter_context(patch.object(installer, "action"))
        stack.enter_context(patch.object(installer.subprocess, "run", side_effect=self.run_command))

    def run_command(self, command, **kwargs):
        if command[0] == "dpkg":
            return subprocess.CompletedProcess(command, 0, "amd64\n")
        if command[0] == "dpkg-query":
            return subprocess.CompletedProcess(
                command, 0 if self.installed else 1, b"install ok installed" if self.installed else b"")
        self.assertEqual(command[0], "sudo")
        self.changes.append(command[1:])
        if command[1] == "apt-get":
            if self.fail_install and command[2] == "install":
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 0)
        self.assertIn(command[1], ("mkdir", "tee", "rm"))
        return run(command[1:], **kwargs)

    def configure(self):
        installer._ensure_gh(dry_run=False, verbose=False)
        self.changes.clear()
        installer.action.reset_mock()

    def test_add_repo_and_install(self):
        self.installed = False
        installer._ensure_gh(dry_run=False, verbose=False)
        self.assertEqual(self.keyring.read_bytes(), KEY)
        self.assertEqual(self.sources.read_text(), SOURCES)
        self.assertEqual(self.changes[-2:], INSTALL)

    def test_replace_distro_gh(self):
        installer._ensure_gh(dry_run=False, verbose=False)
        self.assertEqual(self.sources.read_text(), SOURCES)
        self.assertEqual(self.changes[-2:], INSTALL)

    def test_skip_when_configured(self):
        self.configure()
        installer._ensure_gh(dry_run=False, verbose=False)
        self.assertEqual(self.changes, [])
        installer.action.assert_not_called()

    def test_install_when_missing(self):
        self.configure()
        self.installed = False
        installer._ensure_gh(dry_run=False, verbose=False)
        self.assertEqual(self.changes, INSTALL)

    def test_rewrite_rotated_key(self):
        self.configure()
        self.keyring.write_bytes(b"old key")
        installer._ensure_gh(dry_run=False, verbose=False)
        self.assertEqual(self.keyring.read_bytes(), KEY)
        self.assertEqual(self.changes[-2:], INSTALL)

    def test_reject_key_mismatch(self):
        self.served = b"tampered"
        with self.assertRaisesRegex(OSError, hashlib.sha256(b"tampered").hexdigest()):
            installer._ensure_gh(dry_run=False, verbose=False)
        self.assertFalse(self.keyring.exists())
        self.assertFalse(self.sources.exists())
        self.assertEqual(self.changes, [])

    def test_provision_warns_on_key_mismatch(self):
        self.served = b"tampered"
        others = ("_ensure_apt_packages", "_ensure_sysstat", "_ensure_earlyoom", "_ensure_node",
                  "_ensure_claude_code", "_ensure_codex", "_check_cli_logins")
        with patch.multiple(installer, IS_WINDOWS=False, **{name: lambda *args: None for name in others}), \
                patch.object(installer.shutil, "which", return_value="/usr/bin/apt-get"):
            installer.provision(dry_run=False, verbose=False)
        printed = "\n".join(call.args[0] for call in installer.action.call_args_list)
        self.assertRegex(printed, f"warn: _ensure_gh failed: .*{hashlib.sha256(b'tampered').hexdigest()}")
        self.assertFalse(self.keyring.exists())
        self.assertEqual(self.changes, [])

    def test_retry_after_install_failure(self):
        for stale_key, stale_sources in ((True, True), (True, False), (False, True)):
            with self.subTest(stale_key=stale_key, stale_sources=stale_sources):
                self.configure()
                if stale_key:
                    self.keyring.write_bytes(b"old key")
                if stale_sources:
                    self.sources.write_text("old source")
                self.fail_install = True
                with self.assertRaises(subprocess.CalledProcessError):
                    installer._ensure_gh(dry_run=False, verbose=False)
                self.assertEqual(self.keyring.exists(), not stale_key)
                self.assertEqual(self.sources.exists(), not stale_sources)
                self.fail_install = False
                self.changes.clear()
                installer._ensure_gh(dry_run=False, verbose=False)
                self.assertEqual(self.changes[-2:], INSTALL)
                self.assertEqual(self.keyring.read_bytes(), KEY)
                self.assertEqual(self.sources.read_text(), SOURCES)

    def test_dry_run_changes_nothing(self):
        self.installed = False
        installer._ensure_gh(dry_run=True, verbose=False)
        installer.action.assert_called()
        self.assertEqual(self.changes, [])
        self.assertFalse(self.keyring.exists())
        self.assertFalse(self.sources.exists())


unittest.main(argv=["test-install-gh.sh"], verbosity=2)
PY
