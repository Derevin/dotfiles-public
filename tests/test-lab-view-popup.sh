#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test Labania's tmux popup view with stubbed clients and backends."
    echo "Usage: test-lab-view-popup.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
source "$SCRIPT_DIR/../scripts/lab-lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export FIXTURE=$TMP CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh"
export HOME="$TMP/home" XDG_RUNTIME_DIR="$TMP/run" TMUX_TMPDIR="$TMP/tmux"
export CLAUDE_STUB_DIR="$HOME" LAB_CONF="$TMP/lab.conf" LAB_TASKS_ROOT="$TMP/tasks"
export LAB_SESSION_WAIT=1
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR" "$TMP"/{bin,Alpha,Beta,workspace}
stub_chrt "$TMP/bin"
mkdir -p "$TMP"/{Alpha-hlab-tmp1,Alpha-hlab-tmp2,alpha-dlab-tmp1,beta-dlab-tmp1,coder}
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:/usr/bin:/bin"
cat > "$LAB_CONF" <<CONF
LAB_ALPHA_CHECKOUT=$TMP/Alpha
LAB_ALPHA_CONTAINER_PREFIX=alpha-
LAB_BETA_CHECKOUT=$TMP/Beta
LAB_BETA_CONTAINER_PREFIX=beta-
CONF

cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
set -eu
case "$1" in
    display-message)
        [ "$TMUX" = main ] && [ "$2|$3" = '-pt|%8' ] || exit 2
        if [ "$4" = '#{?#{==:#{session_name},#{client_session}},#{client_name},}' ]; then
            [ -n "${OTHER_SESSION:-}" ] || echo '/dev/pts/42'
        else
            echo '/dev/pts/99'
        fi
        ;;
    display-popup)
        [ "$TMUX|$2|$3|$4|$6|$7|$8|$9|${10}|$#" = 'main|-c|/dev/pts/42|-d|-w|100%|-h|99%|-E|11' ] || exit 2
        printf 'popup|%s\n' "$5" >> "$FIXTURE/events"
        [ -z "${POPUP_FAIL:-}" ] || { echo 'popup client detached' >&2; exit 2; }
        # A client told to close the popup exits 0 with the command unfinished.
        [ -z "${CLOSED_EARLY:-}" ] || exit 0
        cd "$5" && bash -c "${11}"
        rc=$?
        printf 'closed\n' >> "$FIXTURE/events"
        exit "$rc"
        ;;
    -L)
        [ "$2|$3|$4|$5|$#" = "popup|-f|$FIXTURE/home/.tmux-popup.conf|new-session|6" ] || exit 2
        # The real client exits 0 whatever the pane's command returned.
        TMUX=popup TMUX_PANE=%8 bash -c "$6" </dev/null || true
        ;;
    set-option) [ "$TMUX" = popup ] ;;
    *) exit 2 ;;
esac
STUB

cat > "$TMP/bin/stty" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    size) [ "$TMUX" = popup ] && echo '27 114' ;;
    'rows 27 cols 114') printf 'size|%s\n' "$*" >> "$FIXTURE/events" ;;
    *) exit 2 ;;
esac
STUB

cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
# Starting a session is the slow part, so it waits for the popup to be up.
await_popup() {
    for _ in {1..150}; do
        if grep -q '^popup|' "$FIXTURE/events"; then return; fi
        /bin/sleep 0.02
    done
}
case "$1" in
    attach)
        printf 'attach|%s|%s|%s\n' "$2" "$PWD" "${LAB_PANE_ID:-}" >> "$FIXTURE/events"
        [ -z "${LAB_PROJECT_OVERRIDE:-}" ] || printf 'attach override|%s\n' "$LAB_PROJECT_OVERRIDE" >> "$FIXTURE/events"
        [ -z "${ATTACH_FAIL:-}" ] || { echo 'attach refused' >&2; exit 7; }
        ;;
    respawn) await_popup; printf 'respawn|%s\n' "$2" >> "$FIXTURE/events" ;;
    agents) ;;
    *) await_popup; printf 'launch|%s\n' "${LAB_PROJECT_OVERRIDE-unset}" >> "$FIXTURE/events" ;;
esac
exec "$CLAUDE_STUB" "$@"
STUB

cat > "$TMP/bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
[ -z "${LEGACY:-}" ]
STUB

cat > "$TMP/bin/sleep" <<'STUB'
#!/usr/bin/env bash
# Keep Docker's retry path fast.
if [ "$*" != 1 ] || [ -z "${DOCKER_DOWN:-}" ]; then exec /bin/sleep "$@"; fi
STUB

cat > "$TMP/bin/backend" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    coder) dir=workspace ;;
    *) dir=$1 ;;
esac
export CLAUDE_STUB_DIR="$FIXTURE/$1"
cd "$FIXTURE/$dir" || exit 1
shift
exec "$@"
STUB

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    container) [ "$2" = inspect ] && [ -d "$FIXTURE/$3" ] ;;
    start)
        [ -z "${DOCKER_DOWN:-}" ] || { echo 'docker: backend unavailable' >&2; exit 1; }
        [ -d "$FIXTURE/$2" ]
        ;;
    exec)
        shift
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -i|-t|-it) shift ;;
                -e) export "$2"; shift 2 ;;
                -w) shift 2 ;;
                *) break ;;
            esac
        done
        container=$1
        shift
        exec backend "$container" "$@"
        ;;
    *) exit 2 ;;
esac
STUB

cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != -O ] || exit 0
[ -z "${CODER_DOWN:-}" ] || { echo 'coder: backend unavailable' >&2; exit 1; }
cmd=${*: -1}
exec backend coder bash -c "${cmd/cd \/workspace/cd \"$FIXTURE\/workspace\"}"
STUB

cat > "$TMP/bin/coder" <<'STUB'
#!/usr/bin/env bash
[ "$1|$2|$3" = 'ssh|beta-clab-tmp1|--' ] || exit 2
exec backend coder bash -c "${4/cd \/workspace/cd \"$FIXTURE\/workspace\"}"
STUB

cat > "$TMP/bin/lab-cleanup.sh" <<'STUB'
#!/usr/bin/env bash
printf 'discarded cleanup output\n'
printf 'cleanup|%s|%s|%s\n' "$LAB_PROJECT_OVERRIDE" "$1" "$2" >> "$FIXTURE/events"
exit 19
STUB
chmod +x "$TMP/bin/"*

run_view() {
    : > "$TMP/events"
    rc=0
    lab-view-popup.sh "$1" > "$TMP/out" 2> "$TMP/err" || rc=$?
}
view() { TMUX=main TMUX_PANE=%8 run_view "$1"; }
events() { cat "$TMP/events"; }
opening() { printf 'Opening %s…\r\033[K' "$1"; }
# failed_view <rc> <lab> <popup cwd> <error>
failed_view() {
    printf '%s|%s|%s%s\n[press Enter to close]|popup|%s\nclosed' "$1" "$4" "$(opening "$2")" "$4" "$3"
}
session() { jq -r 'last.id' "$1/roster.json" 2>/dev/null; }

cd "$TMP/Alpha" || exit 1
run_view hlab-tmp1
ok "outside tmux refuses before touching the session" "$rc|$(cat "$TMP/err")|$(events)" \
    '1|lab-view-popup: must run inside tmux|'
view ""
ok "an empty lab name reports usage" "$rc|$(cat "$TMP/err")|$(events)" \
    '2|usage: lab-view-popup.sh <lab>|'
view bad-name
ok "resolution error reaches the caller" "$rc|$(cat "$TMP/err")|$(events)" \
    "1|lab: unknown backend for 'bad-name'|"
LAB_PROJECT_OVERRIDE=alpha view hlab-tmp3
ok "a missing host worktree is reported in the popup and to the caller" \
    "$rc|$(cat "$TMP/err")|$(cat "$TMP/out")|$(events)" \
    "$(failed_view 1 hlab-tmp3 "$TMP/Alpha" "lab: no worktree at $TMP/Alpha-hlab-tmp3")"

LAB_PROJECT_OVERRIDE=alpha view hlab-tmp1
id=$(session "$HOME")
popup="popup|$TMP/Alpha-hlab-tmp1"
attached=$(printf 'attach|%s|%s|\nclosed' "$id" "$TMP/Alpha-hlab-tmp1")
ok "the popup opens before a fresh lab starts, without a project override in Claude" "$rc|$(events)" \
    "$(printf '0|%s\nlaunch|unset\n%s' "$popup" "$attached")"
pid=$(jq -r 'last.pid' "$HOME/roster.json")
view hlab-tmp1
ok "a running session is attached and survives close" "$rc|$(events)|$(jq -r 'last.pid' "$HOME/roster.json")" \
    "$(printf '0|%s\n%s|%s' "$popup" "$attached" "$pid")"
ok "a view that ends normally closes without a prompt" "$(cat "$TMP/out")" "$(opening hlab-tmp1)"
ATTACH_FAIL=1 view hlab-tmp1
ok "a failure inside the popup holds it open under the error" "$(cat "$TMP/err")|$(cat "$TMP/out")" \
    "attach refused|$(opening hlab-tmp1)[press Enter to close]"

claude stop "$id" >/dev/null
history=$(lab_claude_project_dir "$TMP/Alpha-hlab-tmp1")
mkdir -p "$history"
touch "$history/$(jq -r 'last.sessionId' "$HOME/roster.json").jsonl"
view hlab-tmp1
ok "a stopped conversation reopens under the popup, then attaches the same id" "$rc|$(events)" \
    "$(printf '0|%s\nrespawn|%s\n%s' "$popup" "$id" "$attached")"

OTHER_SESSION=1 view hlab-tmp2
ok "a client in a different session does not get the popup" "$rc|$(cat "$TMP/err")|$(events)" \
    "1|lab-view-popup: no attached client for Labania's session|"
CLOSED_EARLY=1 view hlab-tmp2
ok "closing the popup early still finishes starting the session" "$rc|$(cat "$TMP/err")|$(events)" \
    "$(printf '0||popup|%s\nlaunch|unset' "$TMP/Alpha-hlab-tmp2")"

check_failed_view() {
    ok "$1" "$rc|$(cat "$TMP/err")|$(cat "$TMP/out")|$(events)" "$(failed_view "$2" "$3" "$TMP/Beta" "$4")"
}
LAB_PROJECT_OVERRIDE=beta DOCKER_DOWN=1 view dlab-tmp1
check_failed_view "a Docker start failure is reported in the popup and to Labania" 1 dlab-tmp1 \
    $'docker: backend unavailable\nlab: cannot start container beta-dlab-tmp1'
LAB_PROJECT_OVERRIDE=beta LEGACY=1 view dlab-tmp1
check_failed_view "a shared Docker roster requires a hand attach" 3 dlab-tmp1 \
    'lab: its container has no private session mounts, so its Claude needs a pane: attach to it by hand'
LAB_PROJECT_OVERRIDE=beta CODER_DOWN=1 view clab-tmp1
check_failed_view "an unreachable Coder backend is reported in the popup and to Labania" 1 clab-tmp1 \
    'coder: backend unavailable'

wait_for_cleanup() {
    for _ in {1..100}; do
        if grep -q '^cleanup|' "$TMP/events"; then return; fi
        sleep 0.02
    done
    return 1
}
check_remote_view() {
    local backend=$1 lab=$2 cwd=$3 tag ready id
    wait_for_cleanup
    id=$(session "$TMP/$backend")
    tag=$(awk -F'|' '/^attach\|/ {print $4}' "$TMP/events")
    case "$tag" in ''|%*) ready=no ;; *) ready=yes ;; esac
    ok "$backend sizes its terminal and reaps only the popup's tag, after close" \
        "$rc|$ready|$(grep -v '^launch|' "$TMP/events")|$(cat "$TMP/out")" \
        "$(printf '0|yes|popup|%s\nsize|rows 27 cols 114\nattach|%s|%s|%s\nclosed\ncleanup|BETA|%s|%s|%s' "$cwd" "$id" "$4" "$tag" "$lab" "$tag" "$(opening "$lab")")"
}

# Both projects own dlab-tmp1 and neither has a host worktree.
cd "$TMP/Beta" || exit 1
LAB_PROJECT_OVERRIDE=beta view dlab-tmp1
check_remote_view beta-dlab-tmp1 dlab-tmp1 "$TMP/Beta" "$TMP/beta-dlab-tmp1"
first_tag=$(awk -F'|' '/^attach\|/ {print $4}' "$TMP/events")
ok "the namesake in Alpha has no session" \
    "$rc|$(test -e "$TMP/alpha-dlab-tmp1/roster.json" && echo started)" "0|"
LAB_PROJECT_OVERRIDE=beta view dlab-tmp1
check_remote_view beta-dlab-tmp1 dlab-tmp1 "$TMP/Beta" "$TMP/beta-dlab-tmp1"
ok "a second popup gets its own cleanup tag" \
    "$rc|$(grep -F -c "|$first_tag" "$TMP/events")" "0|0"

LAB_PROJECT_OVERRIDE=beta view clab-tmp1
check_remote_view coder clab-tmp1 "$TMP/Beta" "$TMP/workspace"

LAB_PROJECT_OVERRIDE=beta POPUP_FAIL=1 view dlab-tmp1
wait_for_cleanup
ok "a failed popup still schedules cleanup and returns its error" \
    "$rc|$(cat "$TMP/err")|$(cut -d'|' -f1-3 "$TMP/events")" \
    "$(printf '2|popup client detached|popup|%s\ncleanup|BETA|dlab-tmp1' "$TMP/Beta")"

cd "$TMP/Alpha" || exit 1
rmdir "$TMP/Beta"
LAB_PROJECT_OVERRIDE=beta view dlab-tmp1
check_remote_view beta-dlab-tmp1 dlab-tmp1 "$HOME" "$TMP/beta-dlab-tmp1"

report
