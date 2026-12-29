#!/usr/bin/env bash
# Drive filters, reloads and prompt switches on a scratch tmux server.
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
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DIFFVIEW_", "FZF_"))
           and k not in ("TMUX", "POPUP_CALLER_PANE")}
    env["TERM"] = "xterm-256color"
    env["HOME"] = str(directory.parent)
    env["XDG_CONFIG_HOME"] = str(directory.parent / "config")
    env["VISUAL"] = "true"
    env["TMUX_TMPDIR"] = str(directory.parent)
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
    def type_text(text):
        run(*tmux, "send-keys", "-l", "--", text)
    def prompt(name):
        return f"{name}>" in run(*tmux, "capture-pane", "-p")
    def files_in(state):
        return {row["text"].split("\x1f", 1)[1] for row in state["matches"]}
    def edit_filter(old, new, expected):
        key("/")
        wait_for(lambda s: prompt("filter"))
        if old:
            run(*tmux, "send-keys", *["BSpace"] * len(old))
        if new:
            type_text(new)
        wait_for(lambda s: s["query"] == new and files_in(s) == expected)
    def leave_filter():
        key("Escape")
        wait_for(lambda s: prompt("diffview"))
    def reload(bind, query, expected=None):
        # A new row proves that the assertion sees the reloaded list.
        total = len(files) + 1
        name = f"new-{total}.txt"
        (directory / name).write_text("new\n")
        files.add(name)
        key(bind)
        if expected is None:
            expected = files
        after = wait_for(lambda s: not s["reading"] and s["totalCount"] == total
                         and s["query"] == query and s["matchCount"] == len(expected)
                         and files_in(s) == expected)
        print(f"{bind}: query {query!r}, {after['matchCount']} of {total} rows")
    def send_round_trip(leave, message, query, expected):
        key("Enter")
        wait_for(lambda s: not s["query"] and prompt("send") and files_in(s) == expected)
        if message:
            type_text(message)
            wait_for(lambda s: s["query"] == message)
            reload("C-Up", message, expected)
        key(leave)
        wait_for(lambda s: s["query"] == query and prompt("diffview") and files_in(s) == expected)
        reload("w", query, expected)
    run("git", "init", "-q", "-b", "main")
    run("git", "config", "user.name", "Test")
    run("git", "config", "user.email", "t@example.com")
    apples = {"apple.txt", "apple2.txt"}
    berry = "berry)+up.txt"
    help_file = "tool--help.txt"
    files = apples | {"banana.txt", berry, help_file}
    for item in files:
        (directory / item).write_text("seed\n")
    run("git", "add", ".")
    run("git", "commit", "-qm", "seed")
    run("git", "commit", "-qm", "latest", "--allow-empty")
    for item in files:
        (directory / item).write_text("changed\n")
    (directory.parent / "bin").mkdir()
    (directory.parent / "bin/fzf").symlink_to(fzf)
    env["PATH"] = str(directory.parent / "bin") + ":" + env["PATH"]
    env["FZF_DEFAULT_OPTS"] = f"--listen={sock}"
    env["TMPDIR"] = str(directory.parent)
    run(*tmux, "-f", "/dev/null", "new-session", "-d", "-x", "140", "-y", "35",
        "-c", str(directory), shlex.quote(str(binary)))
    try:
        wait_for(lambda s: s["totalCount"] == len(files))
        edit_filter("", "apple", apples)
        leave_filter()
        for bind in ("w", "s", "C-Up", "C-Down", "o", "x", "c"):
            reload(bind, "apple", apples)
        reload("Right", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple2.txt"))
        reload("Left", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple.txt"))
        reload("Tab", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple2.txt")
                 and s["matches"][0]["text"].startswith("✓"))

        for leave, message in (("Escape", "banana"), ("Enter", ""), ("Enter", "banana")):
            send_round_trip(leave, message, "apple", apples)

        for leave in ("Escape", "Enter", "Escape"):
            key("g")
            wait_for(lambda s: s["matchCount"] == s["totalCount"] and not s["query"]
                     and s["current"] is not None
                     and s["current"]["text"].endswith("\x1fHEAD") and prompt("target"))
            if leave == "Escape":
                key("/")
                wait_for(lambda s: prompt("filter"))
                type_text("^seed")
                wait_for(lambda s: s["query"] == "^seed" and s["matchCount"] == 1
                         and s["current"]["text"].startswith("seed "))
                key("Escape")
                wait_for(lambda s: prompt("target"))
            key(leave)
            after = wait_for(lambda s: s["query"] == "apple" and s["totalCount"] == len(files)
                             and files_in(s) == apples and prompt("diffview"))
            # Typing outside the filter prompt leaves the saved filter intact.
            type_text("=")
            wait_for(lambda s: s["query"] == "apple=")
            reload("s", "apple=", apples)
            key("BSpace")
            wait_for(lambda s: s["query"] == "apple")
            print(f"{leave} restored the filter to {after['matchCount']} of {after['totalCount']} rows")

        query = "berry)+up"
        edit_filter("apple", query, {berry})
        reload("C-Up", query, {berry})
        leave_filter()
        reload("s", query, {berry})
        send_round_trip("Escape", "apple", query, {berry})
        edit_filter(query, "--help", {help_file})
        leave_filter()
        reload("s", "--help", {help_file})
        edit_filter("--help", "", files)
        leave_filter()
        reload("s", "")
    finally:
        sp.run(tmux + ["kill-server"], env=env, stderr=sp.DEVNULL)
PYTHON
