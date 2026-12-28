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

export HOME="$TMP/home" TMUX_TMPDIR="$TMP/socket"
unset TMUX
mkdir -p "$HOME/.local/bin" "$TMUX_TMPDIR" "$TMP/first" "$TMP/second"
ln -s "$SCRIPT_DIR/../tmux/.tmux-base.conf" "$HOME/.tmux-base.conf"
cat > "$HOME/.local/bin/save-editor.sh" <<'STUB'
#!/bin/sh
tmux display-message -p '#{socket_path}' > "$HOME/saved"
STUB
chmod +x "$HOME/.local/bin/save-editor.sh"

python3 - "$TMP" "$SCRIPT_DIR/../tmux/.tmux-popup.conf" "$SCRIPT_DIR/../bash/.bashrc" <<'PY'
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import threading
import time

tmp = Path(sys.argv[1])
command = ["tmux", "-L", "popup"]
clients = []


def tmux(*args):
    return subprocess.run(command + list(args), capture_output=True, text=True)


def read(name):
    file = Path.home() / name
    return file.read_text().rstrip("\n") if file.exists() else ""


def query(fmt):
    return tmux("display-message", "-p", fmt).stdout.strip()


def wait_for(condition, message):
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        if condition():
            return
        time.sleep(0.02)
    raise AssertionError(message)


def open_popup(name):
    env = dict(os.environ, PATH=f"{tmp}/{name}/bin:{os.environ['PATH']}",
               EDITOR=name, XDG_CACHE_HOME=f"{tmp}/{name}/cache", POPUP_FIXTURE=name)
    client = subprocess.Popen(
        command + ["-C", "-f", sys.argv[2], "new-session",
                   'pwd > "$HOME/cwd"; printf "%s\\n" "$PATH" "$EDITOR" "$XDG_CACHE_HOME" '
                   '"$POPUP_FIXTURE" > "$HOME/client-env"; exec sleep 15'],
        cwd=tmp / name, env=env, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True,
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


def close_tab():
    # Model the outer attach returning after its main-server session closes.
    # Popup commands still reach the scratch popup server.
    real_tmux = shutil.which("tmux")
    shim = Path.home() / ".local/bin/tmux"
    shim.write_text('#!/bin/sh\ncase "$1" in\n'
                    '  -L) "$REAL_TMUX" "$@"; rc=$?\n'
                    '      [ "$3" != display-message ] || touch "$HOME/cleanup-queried"\n'
                    '      exit "$rc" ;;\n'
                    '  has-session) exit 1 ;;\n'
                    'esac\n')
    shim.chmod(0o755)
    env = dict(os.environ, TERM="xterm-256color", REAL_TMUX=real_tmux)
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

    second, env = open_popup("second")
    assert query("#{pid} #{server_sessions}") == f"{server_pid} 1", "second popup started a different server"
    expected_env = "\n".join((env["PATH"], env["EDITOR"], env["XDG_CACHE_HOME"], "first"))
    wait_for(lambda: read("client-env") == expected_env, "warm popup used stale launch settings")

    send(second, "send-keys -K M-v")
    wait_for(lambda: query("#{pane_in_mode}") == "1", "M-v did not enter copy mode")
    assert tmux("send-keys", "-X", "cancel").returncode == 0
    socket = query("#{socket_path}")
    send(second, "send-keys -K M-w")
    assert second.wait(timeout=3) == 0, "M-w did not close the popup"
    assert socket and read("saved") == socket, "M-w did not save on the popup server"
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
    print("Popup server reuse, cwd, environment and bindings passed")
finally:
    tmux("kill-server")
    for client in clients:
        client.stdin.close()
        client.wait(timeout=3)
PY
