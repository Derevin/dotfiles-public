#!/usr/bin/env bash
# Usage: test-install-earlyoom.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test earlyoom provisioning without sudo or a live systemd."
    echo "Usage: test-install-earlyoom.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
python3 -B - "$SCRIPT_DIR/../dotfiles_install.py" <<'PY'
from contextlib import ExitStack
import importlib.util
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
restart = [
    ["systemctl", "daemon-reload"],
    ["systemctl", "enable", "--now", "earlyoom"],
    ["systemctl", "restart", "earlyoom"],
]


class EarlyoomTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.systemd = self.root / "run/systemd/system"
        self.systemd.mkdir(parents=True)
        self.earlyoom = self.root / "etc/systemd/system/earlyoom.service.d/dotfiles.conf"
        self.oomd = self.root / "etc/systemd/system/user@.service.d/90-dotfiles-earlyoom.conf"
        self.installed = True
        self.status = {"is-enabled": "enabled", "is-active": "active", "show": "no"}
        self.changes = []
        stack.enter_context(patch.object(installer, "Path", side_effect=lambda path: self.root / path.lstrip("/")))
        stack.enter_context(patch.object(installer, "action"))
        self.container = stack.enter_context(patch.object(installer, "is_container", return_value=False))
        self.commands = stack.enter_context(patch.object(installer.subprocess, "run", side_effect=self.run_command))

    def run_command(self, command, **kwargs):
        if command[0] == "dpkg-query":
            return subprocess.CompletedProcess(
                command, 0 if self.installed else 1, b"install ok installed" if self.installed else b"")
        if command[0] == "systemctl":
            state = self.status[command[1]]
            return subprocess.CompletedProcess(command, int(state in ("disabled", "inactive")), state + "\n")
        self.assertEqual(command[0], "sudo")
        self.changes.append(command[1:])
        if command[1] in ("systemctl", "apt-get"):
            return subprocess.CompletedProcess(command, 0)
        self.assertIn(command[1], ("mkdir", "tee"))
        return run(command[1:], **kwargs)

    def configure_files(self):
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.changes.clear()

    def test_skip_without_systemd(self):
        self.systemd.rmdir()
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.commands.assert_not_called()
        installer.action.assert_not_called()

    def test_skip_in_container(self):
        self.container.return_value = True
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.commands.assert_not_called()
        installer.action.assert_not_called()

    def test_skip_when_configured(self):
        self.configure_files()
        installer.action.reset_mock()
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertEqual(self.changes, [])
        installer.action.assert_not_called()

    def test_dry_run_changes_nothing(self):
        self.installed = False
        self.status.update({"is-enabled": "disabled", "is-active": "inactive"})
        installer._ensure_earlyoom(dry_run=True, verbose=False)
        installer.action.assert_called()
        self.assertEqual(self.changes, [])
        self.assertFalse(self.earlyoom.exists())
        self.assertFalse(self.oomd.exists())

    def test_install_and_configure(self):
        self.installed = False
        self.status.update({"is-enabled": "disabled", "is-active": "inactive"})
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertEqual(self.changes[:2], [["apt-get", "update"], ["apt-get", "install", "-y", "earlyoom"]])
        self.assertEqual(self.changes[-3:], restart)
        self.assertIn("ExecStart=\n", self.earlyoom.read_text())
        self.assertIn("--prefer ^(cc1|cc1plus|", self.earlyoom.read_text())
        self.assertEqual(self.oomd.read_text(), "[Service]\nManagedOOMMemoryPressure=auto\n")

    def test_skip_apt_when_installed(self):
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertFalse([c for c in self.changes if c[0] == "apt-get"])
        self.assertTrue(self.earlyoom.exists())

    def test_rewrite_stale_drop_in(self):
        self.configure_files()
        self.oomd.write_text("[Service]\nManagedOOMMemoryPressure=kill\n")
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertEqual(self.oomd.read_text(), "[Service]\nManagedOOMMemoryPressure=auto\n")
        self.assertEqual(self.changes[-3:], restart)

    def test_restart_when_needs_reload(self):
        self.configure_files()
        self.status["show"] = "yes"
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertEqual(self.changes, restart)

    def test_restart_when_inactive(self):
        self.configure_files()
        self.status["is-active"] = "inactive"
        installer._ensure_earlyoom(dry_run=False, verbose=False)
        self.assertEqual(self.changes, restart)


unittest.main(argv=["test-install-earlyoom.sh"], verbosity=2)
PY
