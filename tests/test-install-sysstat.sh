#!/usr/bin/env bash
# Usage: test-install-sysstat.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test sysstat provisioning without sudo or a live systemd."
    echo "Usage: test-install-sysstat.sh"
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
schedule = "[Timer]\nOnCalendar=\nOnCalendar=*:*:00\n"


class SysstatTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.systemd = self.root / "run/systemd/system"
        self.systemd.mkdir(parents=True)
        self.config = self.root / "etc/sysstat/sysstat"
        self.config.parent.mkdir(parents=True)
        self.drop_in = self.root / "etc/systemd/system/sysstat-collect.timer.d/interval.conf"
        self.status = {"is-enabled": "enabled", "is-active": "active", "show": "no"}
        self.changes = []
        stack.enter_context(patch.object(installer, "Path", side_effect=lambda path: self.root / path.lstrip("/")))
        stack.enter_context(patch.object(installer, "action"))
        self.commands = stack.enter_context(patch.object(installer.subprocess, "run", side_effect=self.run_command))

    def run_command(self, command, **kwargs):
        if command[0] == "systemctl":
            state = self.status[command[1]]
            return subprocess.CompletedProcess(command, int(state in ("disabled", "inactive")), state + "\n")
        self.assertEqual(command[0], "sudo")
        self.changes.append(command[1:])
        if command[1] == "systemctl":
            return subprocess.CompletedProcess(command, 0)
        self.assertIn(command[1], ("mkdir", "sed", "tee"))
        return run(command[1:], **kwargs)

    def configure_files(self):
        self.config.write_text("HISTORY=28\nCOMPRESSAFTER=29\n")
        self.drop_in.parent.mkdir(parents=True)
        self.drop_in.write_text(schedule)

    def test_skip_without_systemd(self):
        self.systemd.rmdir()
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.commands.assert_not_called()
        installer.action.assert_not_called()

    def test_skip_when_configured(self):
        self.configure_files()
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assertEqual(self.changes, [])
        installer.action.assert_not_called()

    def test_dry_run_before_apt_installs_sysstat(self):
        self.status.update({"is-enabled": "disabled", "is-active": "inactive"})
        installer._ensure_sysstat(dry_run=True, verbose=False)
        installer.action.assert_called()
        self.assertEqual(self.changes, [])
        self.assertFalse(self.config.exists())
        self.assertFalse(self.drop_in.exists())

    def test_configure_and_start_collector(self):
        self.config.write_text('HISTORY=7\n#COMPRESSAFTER=10\nSADC_OPTIONS="-S DISK"\n')
        self.status.update({"is-enabled": "disabled", "is-active": "inactive"})
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assertEqual(
            self.config.read_text(),
            'HISTORY=28\n#COMPRESSAFTER=10\nSADC_OPTIONS="-S DISK"\nCOMPRESSAFTER=29\n',
        )
        self.assertEqual(self.drop_in.read_text(), schedule)
        self.assertEqual(self.changes[-3:], [
            ["systemctl", "daemon-reload"],
            ["systemctl", "enable", "--now", "sysstat"],
            ["systemctl", "restart", "sysstat-collect.timer"],
        ])

    def assert_only_restarted(self):
        self.assertEqual(self.changes, [
            ["systemctl", "daemon-reload"],
            ["systemctl", "enable", "--now", "sysstat"],
            ["systemctl", "restart", "sysstat-collect.timer"],
        ])

    def test_recover_when_drop_in_needs_reload(self):
        self.configure_files()
        self.status["show"] = "yes"
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assert_only_restarted()

    def test_start_disabled_collector_with_files_configured(self):
        self.configure_files()
        self.status["is-enabled"] = "disabled"
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assert_only_restarted()

    def test_start_inactive_timer_with_files_configured(self):
        self.configure_files()
        self.status["is-active"] = "inactive"
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assert_only_restarted()

    def test_rewrite_stale_drop_in(self):
        self.configure_files()
        self.drop_in.write_text("[Timer]\nOnCalendar=*:00/10\n")
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assertEqual(self.drop_in.read_text(), schedule)
        self.assertFalse([c for c in self.changes if c[0] == "sed" or c[:2] == ["tee", "-a"]])

    def test_append_after_config_without_trailing_newline(self):
        self.config.write_text("HISTORY=7")
        installer._ensure_sysstat(dry_run=False, verbose=False)
        self.assertEqual(self.config.read_text(), "HISTORY=28\nCOMPRESSAFTER=29\n")


unittest.main(argv=["test-install-sysstat.sh"], verbosity=2)
PY
