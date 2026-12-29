#!/usr/bin/env bash
# Tests the installer's URL artifacts: download, hash check, extraction, marker.
#
# Hermetic: a throwaway HOME, no network, no touching the user's tree.
#
# Usage: test-install-fetch.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test fetch_url_artifact in dotfiles_install.py against local archives."
    echo "Usage: test-install-fetch.sh"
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
import hashlib
import io
from pathlib import Path
import socket
import tarfile
import tempfile
import threading
import unittest
from unittest.mock import patch

import dotfiles_install as d


class FetchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.archive = self.root / "tool.tar.gz"
        with tarfile.open(self.archive, "w:gz") as tf:
            info = tarfile.TarInfo("tool-1.0/bin/tool")
            info.size = 5
            tf.addfile(info, io.BytesIO(b"tool\n"))
        self.url = self.archive.as_uri()
        self.sha = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        self.dir = self.root / "bin/tool-linux"
        self.marker = self.dir / ".installed-from-url"

    def fetch(self, sha, url=None):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            d.fetch_url_artifact(url or self.url, self.dir, 1, sha, False)
        return out.getvalue()

    def seed_prior(self):
        self.dir.mkdir(parents=True)
        (self.dir / "prior").write_text("prior\n")

    def assert_prior_intact(self):
        self.assertEqual([p.name for p in self.dir.iterdir()], ["prior"])

    def test_extracts_and_writes_marker(self):
        self.fetch(self.sha)
        self.assertEqual((self.dir / "bin/tool").read_text(), "tool\n")
        self.assertEqual(self.marker.read_text(), f"{self.url}\n{self.sha}")

    def test_matching_marker_skips_the_download(self):
        self.fetch(self.sha)
        with patch.object(d.urllib.request, "urlopen", side_effect=AssertionError("network used")):
            self.assertEqual(self.fetch(self.sha), "")

    def test_mismatch_keeps_the_prior_install(self):
        self.seed_prior()
        out = self.fetch("0" * 64)
        self.assertIn(f"warn: sha256 mismatch for {self.url} — skipping (got {self.sha})", out)
        self.assert_prior_intact()

    def test_empty_sha256_is_refused(self):
        self.seed_prior()
        self.assertIn(f"warn: failed to fetch {self.url}: no sha256", self.fetch(""))
        self.assert_prior_intact()

    def test_stalled_server_times_out(self):
        self.seed_prior()
        server = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(server.close)
        url = f"http://127.0.0.1:{server.getsockname()[1]}/tool.tar.gz"
        out = []
        with patch.object(d, "DOWNLOAD_TIMEOUT", 0.2, create=True), \
                patch.dict("os.environ", {"no_proxy": "127.0.0.1"}):
            # Without a timeout the fetch never returns, so a daemon thread runs it.
            thread = threading.Thread(target=lambda: out.append(self.fetch(self.sha, url)), daemon=True)
            thread.start()
            thread.join(10)
            self.assertFalse(thread.is_alive(), "the fetch hangs")
        self.assertIn(f"warn: failed to fetch {url}: ", out[0])
        self.assert_prior_intact()

    def test_mismatch_leaves_no_download(self):
        dest = self.root / "download"
        with self.assertRaisesRegex(OSError, self.sha):
            d.download_verified(self.url, "0" * 64, dest)
        self.assertFalse(dest.exists())


unittest.main(argv=["test-install-fetch.sh"], verbosity=2)
PY
