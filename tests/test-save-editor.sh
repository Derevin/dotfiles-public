#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test saving foreground micro before a tmux pane closes."
    echo "Usage: test-save-editor.sh"
    exit 0
fi

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }
[[ "$(uname -s)" == Linux ]] || { echo "Linux ps required — skipping"; exit 0; }
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
TMP=$(mktemp -d)
export TMUX_TMPDIR="$TMP/socket"
unset TMUX
mkdir -p "$TMUX_TMPDIR" "$TMP/bin" "$TMP/no-ps"
trap 'tmux kill-server 2>/dev/null || true; rm -rf "$TMP"' EXIT
export PATH="$TMP/bin:$PATH"
ln -s "$SCRIPT_DIR/../tmux/save-editor.sh" "$TMP/bin/save-editor.sh"

ln -s "$(command -v bash)" "$TMP/bin/micro"
ln -s micro "$TMP/bin/micro helper"
cat > "$TMP/read-keys" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    background|suspended)
        printf '%s\n' "$$" > micro.pid.tmp
        mv micro.pid.tmp micro.pid
        if [[ "$1" == suspended ]]; then kill -STOP "$$"; fi
        read -r -t 10 <> idle
        exit
        ;;
esac
stty raw -echo
touch ready
IFS= read -r -d '~' keys
printf '%s' "$keys" > keys.tmp
mv keys.tmp keys
read -r -t 10 <> idle
STUB

cat > "$TMP/pane" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    nested) bash -c '"$1" "$2"; :' bash "$2" "$3" ;;
    background|suspended)
        if [[ "$1" == background ]]; then set -m; fi
        micro "$2" "$1" &
        micro_pid=$!
        trap 'kill -KILL "$micro_pid" 2>/dev/null || true' EXIT
        trap 'exit' HUP
        bash "$2"
        ;;
esac
:
STUB

cat > "$TMP/no-ps/ps" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'S+ micro'
exit 1
STUB
chmod +x "$TMP/no-ps/ps"

wait_for_file() {
    local file=$1 attempt
    for ((attempt = 0; attempt < 150; attempt++)); do
        [[ -f "$file" ]] && return
        sleep 0.02
    done
    printf 'Timed out waiting for %s\n' "$file" >&2
    return 1
}

open_pane() {
    local scenario=$1
    shift
    case_dir="$TMP/$scenario"
    mkdir "$case_dir"
    mkfifo "$case_dir/idle"
    tmux new-window -t scratch -n "$scenario" -c "$case_dir" -- "$@"
    wait_for_file "$case_dir/ready"
}

check_keys() {
    local expected=$1
    tmux send-keys -l 'x~'
    wait_for_file "$case_dir/keys"
    ok "$2" "$(cat "$case_dir/keys")" "$expected"
}

tmux -f /dev/null new-session -d -s scratch sleep 30
f9=$'\e[20'

open_pane direct micro "$TMP/read-keys"
ok "tmux identifies direct micro" "$(tmux display-message -p '#{pane_current_command}')" micro
PATH="$TMP/no-ps:$PATH" save-editor.sh
check_keys "$f9" "direct micro receives F9 even without ps"

open_pane nested bash "$TMP/pane" nested micro "$TMP/read-keys"
ok "tmux identifies the ancestor of nested micro" "$(tmux display-message -p '#{pane_current_command}')" bash
"$SCRIPT_DIR/../tmux/close-pane.sh"
fails tmux list-panes -t scratch:nested
ok "close-pane sends F9 to nested micro before closing" "$(cat "$case_dir/keys" 2>/dev/null || true)" "$f9"

open_pane no-editor bash "$TMP/pane" nested "micro helper" "$TMP/read-keys"
save-editor.sh
check_keys x "pane without micro receives no key"

open_pane failed-ps bash "$TMP/read-keys"
PATH="$TMP/no-ps:$PATH" save-editor.sh
check_keys x "failed ps leaves the pane alone"

open_pane background bash "$TMP/pane" background "$TMP/read-keys"
wait_for_file "$case_dir/micro.pid"
save-editor.sh
check_keys x "background micro leaves the foreground reader alone"

open_pane suspended bash "$TMP/pane" suspended "$TMP/read-keys"
wait_for_file "$case_dir/micro.pid"
for ((attempt = 0; attempt < 150; attempt++)); do
    state=$(ps -o stat= -p "$(cat "$case_dir/micro.pid")")
    [[ "$state" == T*+* ]] && break
    sleep 0.02
done
[[ "$state" == T*+* ]] || { echo "Expected a stopped foreground micro, got $state" >&2; exit 1; }
save-editor.sh
check_keys x "suspended micro leaves the foreground reader alone"

for scenario in targeted-direct targeted-nested; do
    if [[ "$scenario" == targeted-direct ]]; then
        open_pane "$scenario" micro "$TMP/read-keys"
        editor_path="$TMP/no-ps:$PATH"
    else
        open_pane "$scenario" bash "$TMP/pane" nested micro "$TMP/read-keys"
        editor_path="$PATH"
    fi
    target=$(tmux display-message -p '#{pane_id}')
    target_dir=$case_dir
    open_pane "$scenario-other" bash "$TMP/read-keys"
    PATH="$editor_path" save-editor.sh "$target"
    tmux send-keys -t "$target" -l 'x~'
    wait_for_file "$target_dir/keys"
    ok "$scenario receives F9" "$(cat "$target_dir/keys")" "$f9"
    check_keys x "the current pane receives no F9 for $scenario"
done

report
