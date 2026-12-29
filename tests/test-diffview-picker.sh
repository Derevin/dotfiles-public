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
delta="$D/../../bin/delta-linux"
[[ -x "$diffview" ]] || diffview=$(command -v diffview)
[[ -x "$fzf" ]] || fzf=$(command -v fzf)
[[ -x "$delta" ]] || delta=$(command -v delta)
python3 - "$diffview" "$fzf" "$delta" <<'PYTHON'
import json
import os
from pathlib import Path
import shlex
import subprocess as sp
import sys
import tempfile
import time

binary, fzf, delta = (Path(arg).resolve() for arg in sys.argv[1:])
with tempfile.TemporaryDirectory() as tmp:
    directory = Path(tmp) / "repo"
    directory.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DIFFVIEW_", "FZF_"))
           and k != "TMUX" and not k.startswith("POPUP_CALLER_")}
    env["TERM"] = "xterm-256color"
    env["HOME"] = str(directory.parent)
    env["XDG_CONFIG_HOME"] = str(directory.parent / "config")
    env["VISUAL"] = "true"
    env["TMUX_TMPDIR"] = str(directory.parent)
    tmux = ["tmux", "-S", str(directory / "tmux")]
    caller_socket = directory / "caller"
    caller = ["tmux", "-S", str(caller_socket)]
    received = directory.parent / "received"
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
        raise AssertionError((last, screen()))
    def key(key):
        run(*tmux, "send-keys", key)
    def type_text(text):
        run(*tmux, "send-keys", "-l", "--", text)
    def screen():
        return run(*tmux, "capture-pane", "-p")
    def prompt(name):
        return screen().startswith(f"{name}>")
    def send_error():
        display = screen()
        return "send: caller pane" in display and "unreachable from here" in display
    def preview_row(file):
        marker = f"{file} preview 001"
        return next((row for row, line in enumerate(screen().splitlines()) if marker in line), None)
    def move_selection(bind, position, file, row):
        key(bind)
        wait_for(lambda s: not s["reading"] and s["position"] == position and preview_row(file) == row)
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
        selected = state()["current"]["text"].split("\x1f", 1)[1]
        key("Enter")
        wait_for(lambda s: not s["query"] and prompt("send") and files_in(s) == expected)
        if message:
            type_text(message)
            wait_for(lambda s: s["query"] == message)
            reload("C-Up", message, expected)
        key(leave)
        wait_for(lambda s: s["query"] == query and prompt("diffview") and files_in(s) == expected)
        reload("w", query, expected)
        return selected
    def start_caller():
        return run(*caller, "-f", "/dev/null", "new-session", "-d", "-P", "-F", "#{pane_id}",
                   f"cat >> {shlex.quote(str(received))}").strip()
    def commit_target(subject):
        (directory / "history.txt").write_text(f"{subject}\n")
        run("git", "add", "history.txt")
        run("git", "commit", "-qm", subject)
    def target_subject(row):
        return row["text"].split("\x1f", 1)[0].split(" (", 1)[0]
    def target_subjects(state):
        return {target_subject(row) for row in state["matches"]}
    def open_targets():
        key("g")
        wait_for(lambda s: not s["reading"] and s["matchCount"] == s["totalCount"] and not s["query"]
                 and s["current"] is not None
                 and s["current"]["text"].endswith("\x1fHEAD") and prompt("target"))
    def leave_targets(bind):
        key(bind)
        after = wait_for(lambda s: s["query"] == "apple" and s["totalCount"] == len(files)
                         and files_in(s) == apples and prompt("diffview"))
        # Typing outside the filter prompt leaves the saved filter intact.
        type_text("=")
        wait_for(lambda s: s["query"] == "apple=")
        reload("s", "apple=", apples)
        key("BSpace")
        wait_for(lambda s: s["query"] == "apple")
        print(f"{bind} restored the filter to {after['matchCount']} of {after['totalCount']} rows")
    def wait_for_targets(query, expected, total=None):
        return wait_for(lambda s: not s["reading"] and (total is None or s["totalCount"] == total)
                        and s["query"] == query and s["matchCount"] == len(expected)
                        and target_subjects(s) == expected and s["current"] is not None
                        and target_subject(s["current"]) in expected)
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
    for n in range(22):
        subject = {10: "seed older", 21: "seed latest"}.get(n, f"history {n}")
        commit_target(subject)
    for item in files:
        (directory / item).write_text("changed\n")
    for item in apples:
        (directory / item).write_text("".join(f"{item} preview {n:03}\n" for n in range(1, 81)))
    (directory.parent / "bin").mkdir()
    (directory.parent / "bin/fzf").symlink_to(fzf)
    (directory.parent / "bin/delta").symlink_to(delta)
    env["PATH"] = str(directory.parent / "bin") + ":" + env["PATH"]
    env["FZF_DEFAULT_OPTS"] = f"--listen={sock}"
    env["TMPDIR"] = str(directory.parent)
    env["POPUP_CALLER_SOCKET"] = str(caller_socket)
    try:
        env["POPUP_CALLER_SOCKET_PANE"] = start_caller()
        run(*tmux, "-f", "/dev/null", "new-session", "-d", "-x", "140", "-y", "35",
            "-c", str(directory), shlex.quote(str(binary)))
        wait_for(lambda s: s["totalCount"] == len(files) and not s["reading"]
                 and preview_row("apple.txt") is not None)
        row = preview_row("apple.txt")
        move_selection("Down", 1, "apple2.txt", row)
        move_selection("Up", 0, "apple.txt", row)

        open_targets()
        wait_for(lambda s: preview_row("apple.txt") is not None)
        row = preview_row("apple.txt")
        move_selection("Down", 1, "apple.txt", row)
        move_selection("Up", 0, "apple.txt", row)
        key("Escape")
        wait_for(lambda s: prompt("diffview"))
        print("Up and Down moved the file and target selections by one row")

        edit_filter("", "apple", apples)
        reload("Down", "apple", apples)
        wait_for(lambda s: prompt("filter") and s["current"]["text"].endswith("\x1fapple2.txt"))
        reload("Up", "apple", apples)
        wait_for(lambda s: prompt("filter") and s["current"]["text"].endswith("\x1fapple.txt"))
        leave_filter()
        for bind in ("w", "s", "C-Up", "C-Down", "o", "x", "c"):
            reload(bind, "apple", apples)
        reload("Down", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple2.txt"))
        reload("Up", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple.txt"))
        reload("Tab", "apple", apples)
        wait_for(lambda s: s["current"]["text"].endswith("\x1fapple2.txt")
                 and s["matches"][0]["text"].startswith("✓"))

        for leave, message in (("Escape", "banana"), ("Enter", "")):
            send_round_trip(leave, message, "apple", apples)
        selected = send_round_trip("Enter", "banana", "apple", apples)
        wait_for(lambda s: received.read_text() == f"In {selected}: banana\n")

        run(*caller, "kill-server")
        key("Enter")
        wait_for(lambda s: prompt("send") and not s["query"])
        type_text("unreachable")
        key("Enter")
        wait_for(lambda s: prompt("diffview") and s["query"] == "apple"
                 and files_in(s) == apples and send_error())

        assert start_caller() == env["POPUP_CALLER_SOCKET_PANE"]
        selected = state()["current"]["text"].split("\x1f", 1)[1]
        key("Enter")
        wait_for(lambda s: prompt("send") and not s["query"])
        type_text("reachable")
        key("Enter")
        wait_for(lambda s: prompt("diffview") and not send_error()
                 and received.read_text().splitlines()[-1] == f"In {selected}: reachable")

        open_targets()
        target_query = "^seed | 'more"
        load_more = "* Load 10 more"
        targets = {"seed latest", load_more}
        key("/")
        wait_for(lambda s: prompt("filter"))
        type_text(target_query)
        # fzf can keep reporting "reading" after typing, until the next reload.
        wait_for(lambda s: s["query"] == target_query and target_subjects(s) == targets)
        key("Escape")
        wait_for(lambda s: prompt("target"))
        for bind in ("Down", "C-Up", "C-Down"):
            # A new commit distinguishes a reload from the filtered list already on screen.
            subject = f"seed {bind}"
            commit_target(subject)
            targets.add(subject)
            key(bind)
            after = wait_for_targets(target_query, targets)
            print(f"{bind} kept the target filter after reload")
        run(*tmux, "send-keys", *["Down"] * len(targets))
        wait_for(lambda s: s["current"] is not None and target_subject(s["current"]) == load_more)
        key("Enter")
        targets.add("seed older")
        wait_for_targets(target_query, targets, after["totalCount"] + 10)
        print("Load 10 more kept the target filter after reload")
        leave_targets("Escape")

        open_targets()
        commit_target("reopened target")
        key("C-Up")
        wait_for(lambda s: not s["reading"] and s["matchCount"] == s["totalCount"] and not s["query"]
                 and "reopened target" in target_subjects(s))
        leave_targets("Enter")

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
        sp.run(caller + ["kill-server"], env=env, stderr=sp.DEVNULL)
PYTHON
