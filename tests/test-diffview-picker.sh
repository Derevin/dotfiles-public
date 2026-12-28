#!/usr/bin/env bash
# Drive target and send prompts against fzf on a scratch tmux server.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Usage: test-diffview-picker.sh [diffview-binary]"
    exit 0
fi

D=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
diffview=${1:-"$D/../../bin/diffview-linux"}
fzf="$D/../../bin/fzf-linux"
[[ -x "$diffview" ]] || diffview=$(command -v diffview)
[[ -x "$fzf" ]] || fzf=$(command -v fzf)
python3 - "$diffview" "$fzf" <<'PYTHON'
import json
import os
from pathlib import Path
import shlex
import subprocess as sp
import sys
import tempfile
import time

binary, fzf = (Path(arg).resolve() for arg in sys.argv[1:])
with tempfile.TemporaryDirectory() as tmp:
    directory = Path(tmp) / "repo"
    directory.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DIFFVIEW_", "FZF_")) and k != "TMUX"}
    env["TERM"] = "xterm-256color"
    env["HOME"] = str(directory.parent)
    tmux = ["tmux", "-S", str(directory / "tmux")]
    sock = directory / "fzf.sock"
    curl = ["curl", "-fsS", "--unix-socket", str(sock), "http://localhost"]
    def run(*cmd):
        return sp.check_output(cmd, cwd=directory, env=env, stderr=sp.PIPE, text=True)
    def state():
        return json.loads(run(*curl))
    def wait_for(ready):
        deadline = time.monotonic() + 4
        last = None
        while time.monotonic() < deadline:
            try:
                last = state()
                if ready(last):
                    return last
            except sp.CalledProcessError:
                pass
            time.sleep(.025)
        screen = run(*tmux, "capture-pane", "-p")
        raise AssertionError((last, screen))
    def key(key):
        run(*tmux, "send-keys", key)
    run("git", "init", "-q", "-b", "main")
    run("git", "config", "user.name", "Test")
    run("git", "config", "user.email", "t@example.com")
    for item in ("apple.txt", "banana.txt"):
        (directory / item).write_text("seed\n")
    run("git", "add", ".")
    run("git", "commit", "-qm", "seed")
    run("git", "commit", "-qm", "latest", "--allow-empty")
    for item in ("apple.txt", "banana.txt"):
        (directory / item).write_text("changed\n")
    (directory.parent / "bin").mkdir()
    (directory.parent / "bin/fzf").symlink_to(fzf)
    env["PATH"] = str(directory.parent / "bin") + ":" + env["PATH"]
    env["FZF_DEFAULT_OPTS"] = f"--listen={sock}"
    env["TMPDIR"] = str(directory.parent)
    run(*tmux, "-f", "/dev/null", "new-session", "-d", "-x", "140", "-y", "35",
        "-c", str(directory), shlex.quote(str(binary)))
    try:
        wait_for(lambda s: s["totalCount"] == 2)
        key("/")
        run(*tmux, "send-keys", "-l", "apple")
        wait_for(lambda s: s["matchCount"] == 1 and s["query"] == "apple")
        key("Escape")
        wait_for(lambda s: "diffview>" in run(*tmux, "capture-pane", "-p"))
        for leave in ("Escape", "Enter", "Escape"):
            key("g")
            # The prompt changes before the target rows replace the file rows.
            wait_for(lambda s: s["matchCount"] > 0 and not s["query"]
                     and ".txt" not in s["current"]["text"]
                     and "target>" in run(*tmux, "capture-pane", "-p"))
            key(leave)
            after = wait_for(lambda s: s["matchCount"] == 1 and s["query"] == "apple")
            assert "apple.txt" in after["current"]["text"], after
            # Search is off here: a typed character changes the query, not the rows.
            run(*tmux, "send-keys", "-l", "=")
            wait_for(lambda s: s["query"] == "apple=")
            time.sleep(.1)
            assert state()["matchCount"] == 1, "search stayed on after the restore"
            key("BSpace")
            wait_for(lambda s: s["query"] == "apple")
            print(f"{leave} restored the filter to {after['matchCount']} of {after['totalCount']} rows")
        key("Enter")
        wait_for(lambda s: s["query"] == "" and s["matchCount"] == 1)
        key("Escape")
        wait_for(lambda s: s["query"] == "apple" and s["matchCount"] == 1)
        print("Send prompt kept the result filtered")
        # The restored search gives way to an edited filter.
        key("/")
        run(*tmux, "send-keys", *["BSpace"] * len("apple"))
        run(*tmux, "send-keys", "-l", "banana")
        wait_for(lambda s: s["query"] == "banana" and s["matchCount"] == 1
                 and "banana.txt" in s["current"]["text"])
    finally:
        sp.run(tmux + ["kill-server"], env=env, stderr=sp.DEVNULL)
PYTHON
