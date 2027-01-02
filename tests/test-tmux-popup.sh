#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test popup server reuse, client cwd, environment and bindings."
    echo "Usage: test-tmux-popup.sh"
    exit 0
fi

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export REAL_TMUX=$(command -v tmux)
export HOME="$TMP/home" TMUX_TMPDIR="$TMP/socket"
unset TMUX TMUX_PANE
mkdir -p "$HOME/.local/bin" "$TMUX_TMPDIR" "$TMP/first" "$TMP/second/lab's cwd" "$TMP/bin"
ln -s "$SCRIPT_DIR/../tmux/.tmux-base.conf" "$HOME/.tmux-base.conf"
cat > "$HOME/.local/bin/save-editor.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$(tmux display-message -p '#{socket_path}')" "${1:-}" > "$HOME/saved"
if [ -f "$HOME/select-on-save" ]; then
    tmux select-window -t "$(cat "$HOME/select-on-save")"
fi
[ ! -f "$HOME/refuse-save" ]
STUB
chmod +x "$HOME/.local/bin/save-editor.sh"
export PATH="$TMP/bin:$PATH"

python3 - "$TMP" "$SCRIPT_DIR/../tmux/.tmux-popup.conf" "$SCRIPT_DIR/../bash/.bashrc" <<'PY'
import os
from pathlib import Path
import platform
import re
import shlex
import subprocess
import sys
import threading
import time

tmp = Path(sys.argv[1])
real_tmux = os.environ["REAL_TMUX"]
command = [real_tmux, "-S", str(tmp / "popup")]
main = [real_tmux, "-S", str(tmp / "main")]
clients = []


def tmux(*args):
    return subprocess.run(command + list(args), capture_output=True, text=True)


def read(name):
    file = Path.home() / name
    return file.read_text().rstrip("\n") if file.exists() else ""


def query(fmt, *target):
    return tmux("display-message", "-p", *target, fmt).stdout.strip()


def wait_for(condition, message):
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        if condition():
            return
        time.sleep(0.02)
    raise AssertionError(message)


def open_popup(name, program="exec sleep 15"):
    (Path.home() / "cwd").unlink(missing_ok=True)
    env = dict(os.environ, PATH=f"{tmp}/{name}/bin:{os.environ['PATH']}",
               EDITOR=name, XDG_CACHE_HOME=f"{tmp}/{name}/cache", POPUP_FIXTURE=name)
    client = subprocess.Popen(
        command + ["-C", "-f", sys.argv[2], "new-session",
                   'pwd > "$HOME/cwd"; printf "%s\\n" "$PATH" "$EDITOR" "$XDG_CACHE_HOME" '
                   '"$POPUP_FIXTURE" > "$HOME/client-env"; ' + program],
        cwd=tmp / name, env=env, stdin=subprocess.PIPE,
        stdout=(Path.home() / "client-out").open("a"), text=True,
    )
    clients.append(client)
    wait_for(lambda: read("cwd") == str(tmp / name), f"{name} popup did not start in its client's cwd")
    return client, env


def slice_ns(pid):
    found = re.search(r"^se\.slice\s*:\s*(\d+)", Path(f"/proc/{pid}/sched").read_text(), re.M)
    return int(found[1]) if found else None


# Per-task slices need Linux 6.12, and .tmux-popup.conf sets one on x86_64 only.
def has_slices():
    return (platform.system(), platform.machine()) == ("Linux", "x86_64") and \
        tuple(map(int, re.findall(r"\d+", platform.release())[:2])) >= (6, 12) and \
        slice_ns("self") is not None


def send(client, command):
    client.stdin.write(command + "\n")
    client.stdin.flush()


def detach_popup(client):
    if client.poll() is None:
        send(client, "detach-client")


def detach_during_cleanup(client):
    wait_for((Path.home() / "cleanup-queried").exists, "tab cleanup did not query the popup server")
    detach_popup(client)


def close_tab(already_gone=False):
    # Model the outer attach returning after its main-server session closes.
    # Popup commands still reach the scratch popup server.
    shim = Path.home() / ".local/bin/tmux"
    shim.write_text('#!/bin/sh\ncase "$1" in\n'
                    '  -L) shift 2; "$REAL_TMUX" -S "$POPUP_SOCKET" "$@"; rc=$?\n'
                    '      [ "$1" != display-message ] || touch "$HOME/cleanup-queried"\n'
                    '      exit "$rc" ;;\n'
                    '  attach-session)\n'
                    '      [ "$TAB_ALREADY_GONE" = 0 ] || "$REAL_TMUX" -S "$MAIN_SOCKET" kill-session -t "$3"\n'
                    '      exit 0 ;;\n'
                    '  has-session) exit 1 ;;\n'
                    '  *) exec "$REAL_TMUX" -S "$MAIN_SOCKET" "$@" ;;\n'
                    'esac\n')
    shim.chmod(0o755)
    env = dict(os.environ, TERM="xterm-256color", POPUP_SOCKET=command[-1],
               MAIN_SOCKET=main[-1], TAB_ALREADY_GONE=str(int(already_gone)))
    for key in ("IN_CONTAINER", "VSCODE_RESOLVING_ENVIRONMENT", "CODER_AGENT_TOKEN"):
        env.pop(key, None)
    subprocess.run(["bash", "--noprofile", "--rcfile", sys.argv[3], "-i"],
                   env=env, input="", text=True, capture_output=True, check=True, timeout=5)


try:
    expected_nice = None
    if has_slices():
        launch_nice = os.getpriority(os.PRIO_PROCESS, 0)
        expected_nice = os.nice(max(1, 1 - launch_nice))
    first, _ = open_popup("first")
    server_pid = query("#{pid}")
    assert server_pid
    if expected_nice is not None:
        assert slice_ns(query("#{pane_pid}")) == 100000, "the first popup did not get the short time slice"
        assert os.getpriority(os.PRIO_PROCESS, int(server_pid)) == expected_nice, "popup server niceness changed"
    send(first, "detach-client")
    assert first.wait(timeout=3) == 0
    wait_for(lambda: query("#{pid} #{server_sessions}") == f"{server_pid} 0",
             "popup server exited after its last client detached")

    read_keys = """import os, time, tty
from pathlib import Path
os.chdir("lab's cwd")
tty.setraw(0)
Path.home().joinpath("ready").touch()
with Path.home().joinpath("keys").open("wb", buffering=0) as keys:
    for _ in range(8):
        keys.write(os.read(0, 1))
time.sleep(15)
"""
    second, env = open_popup("second", "exec python3 -c " + shlex.quote(read_keys))
    assert query("#{pid} #{server_sessions}") == f"{server_pid} 1", "second popup started a different server"
    expected_env = "\n".join((env["PATH"], env["EDITOR"], env["XDG_CACHE_HOME"], "first"))
    wait_for(lambda: read("client-env") == expected_env, "warm popup used stale launch settings")
    wait_for((Path.home() / "ready").exists, "popup key reader did not start")
    view = query("#{pane_id}")
    view_target = ("-t", query("#{session_name}:"))
    assert tmux("set-option", "-pt", view, "@lab", "hlab-tmp1").returncode == 0
    for key in ("M-b", "M-f", "M-g", "M-e"):
        send(second, f"send-keys -K {key}")
    wait_for(lambda: read("keys") == "\x1bb\x1bf\x1bg\x1be", "popup shortcuts did not reach the program")
    assert query("#{session_windows}") == "1", "popup opened a tool window"

    send(second, "send-keys -K M-v")
    wait_for(lambda: query("#{pane_in_mode}") == "1", "M-v did not enter copy mode")
    assert tmux("send-keys", "-X", "cancel").returncode == 0
    socket = query("#{socket_path}")
    (Path.home() / "saved").unlink(missing_ok=True)
    (Path.home() / "refuse-save").touch()
    send(second, "send-keys -K M-w")
    wait_for(lambda: read("saved"), "M-w did not try to save")
    # The client runs this once the M-w binding has ended.
    send(second, "set-option -g @after-refusal 1")
    wait_for(lambda: query("#{@after-refusal}") == "1", "the refused M-w did not end")
    assert query("#{pane_id}", *view_target) == view, "M-w closed a pane whose save was refused"
    # A failing run-shell prints to the client, which on a terminal lands in the pane.
    assert "returned" not in read("client-out"), "the refused M-w printed its exit status"
    (Path.home() / "refuse-save").unlink()
    (Path.home() / "saved").unlink()
    send(second, "send-keys -K M-w")
    assert second.wait(timeout=3) == 0, "M-w did not close the popup"
    assert socket and read("saved") == f"{socket}\n{view}", "M-w did not save the pane on the popup server"
    assert query("#{pid} #{server_sessions}") == f"{server_pid} 0", "M-w stopped the popup server"
    close_tab()
    assert not query("#{pid}"), "closing the only tab left the idle popup server running"

    third, _ = open_popup("first")
    close_tab()
    assert third.poll() is None and query("#{server_sessions}") == "1", \
        "closing a tab killed another tab's popup"
    (Path.home() / "cleanup-queried").unlink()
    detach = threading.Thread(target=detach_during_cleanup, args=(third,))
    detach.start()
    try:
        close_tab()
    finally:
        detach.join()
    assert third.wait(timeout=3) == 0
    assert not query("#{pid}"), "closing the last tab left its popup server running"
    failed, _ = open_popup("first", "exit 127")
    assert failed.wait(timeout=3) == 0, "a failed popup command held its session"
    for already_gone in (False, True):
        subprocess.run(main + ["-f", "/dev/null", "new-session", "-ds", "kept", "sleep 30"], check=True)
        subprocess.run(main + ["set-option", "-t", "kept", "@lab_hidden", "1"], check=True)
        subprocess.run(main + ["new-session", "-ds", "other", "sleep 30"], check=True)
        close_tab(already_gone)
        sessions = subprocess.check_output(main + ["list-sessions", "-F", "#{session_name}"], text=True)
        assert sessions.splitlines() == ["kept", "other"], "closing a tab lost another session or kept its own"
        subprocess.run(main + ["kill-session", "-t", "other"], check=True)
        close_tab(already_gone)
        assert subprocess.run(main + ["list-sessions"], capture_output=True).returncode != 0, \
            "closing the last tab left its hidden sessions running"
    print("Popup server reuse, cwd, environment and bindings passed")
finally:
    subprocess.run(main + ["kill-server"], capture_output=True)
    tmux("kill-server")
    for client in clients:
        client.stdin.close()
        client.wait(timeout=3)
PY
