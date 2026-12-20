#!/usr/bin/env bash
# Unit tests for tmux/lab-status.sh, and its round trip through the statusline
# that reads the status back.
#
# fzf and lab-run are stubbed; HOME points into the temp dir, and TMUX_TMPDIR at
# a socket dir inside it with TMUX unset, so the caller pane is on the test's own
# tmux server.
# Usage: test-lab-status.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the lab-status.sh unit tests."
    echo "Usage: test-lab-status.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
LST="$SCRIPT_DIR/../tmux/lab-status.sh"
SL="$SCRIPT_DIR/../claude/statusline.sh"

TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT
export HOME="$TMP" TMUX_TMPDIR="$TMP/tmux"
mkdir -p "$TMUX_TMPDIR"
unset TMUX XDG_STATE_HOME CLAUDE_LABEL JUST_CALLER_PANE

ok "--help exits 0" "$(bash "$LST" --help >/dev/null; echo $?)" 0

status() { cat "${2:-$TMP}/.local/state/lab-status/${1//[^a-zA-Z0-9]/-}" 2>/dev/null; }

git init -q -b main "$TMP/repo" && mkdir -p "$TMP/repo/sub" "$TMP/plain"
(cd "$TMP/repo/sub" && bash "$LST" blocked on review)
ok "keys on the repo root, joining the words" "$(status "$TMP/repo")" "blocked on review"
(cd "$TMP/repo" && bash "$LST" '󰔟 PR')
(cd "$TMP/plain" && bash "$LST" 'on hold')
ok "outside a repo, keys on the folder" "$(status "$TMP/plain")" "on hold"
E=${TMP//[^a-zA-Z0-9]/-}
ok "no temp file left beside the status" "$(ls -A "$TMP/.local/state/lab-status" | tr '\n' ' ')" "$E-plain $E-repo "

render() {
    printf '{"model":{"display_name":"Opus 5.5"},"workspace":{"project_dir":"%s","current_dir":"%s"}}' "$1" "$1" | "$SL"
}
ok "the statusline shows what was set" "$(render "$TMP/repo")" \
    $'\e[33m󰔟 PR\e[0m · repo · Opus 5.5 · main'

(cd "$TMP/repo" && bash "$LST" clear)
ok "clear removes the status" "$(status "$TMP/repo")" ""
ok "the statusline drops it" "$(render "$TMP/repo")" "repo · Opus 5.5 · main"
(cd "$TMP/repo" && bash "$LST" clear)
ok "clearing with no status is fine" "$?" 0

# --- the caller's lab --------------------------------------------------------
# From M-j the status goes to the caller pane's lab, written in its backend,
# where its Claude reads it. The lab-run stub plays a backend: its own worktree
# and home, and an env with nothing from the host's PATH — the container has no
# lab-status.sh, so what is shipped has to stand alone.
mkdir -p "$TMP/bin" "$TMP/backend/home" "$TMP/backend/wt"
git init -q -b main "$TMP/backend/wt"
cat >"$TMP/bin/lab-run" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$LABRUN_LOG"
shift; [ "$1" = -- ] && shift
cd "$BACKEND/wt" && exec env -i HOME="$BACKEND/home" PATH=/usr/bin:/bin "$@"
STUB
chmod +x "$TMP/bin/lab-run"
tmux -f /dev/null new-session -d -s labs
LABPANE=$(tmux display-message -p -t labs '#{pane_id}')
tmux set-option -pt "$LABPANE" @lab dlab-001-thing
PLAINPANE=$(tmux split-window -d -t labs -P -F '#{pane_id}')

from() {
    local pane=$1; shift
    (cd "$TMP/plain" && PATH="$TMP/bin:$PATH" LABRUN_LOG="$TMP/labrun" BACKEND="$TMP/backend" \
        JUST_CALLER_PANE="$pane" bash "$LST" "$@")
}
from "$LABPANE" '󰔟 PR'
ok "a lab caller's status is written in its backend" \
    "$(status "$TMP/backend/wt" "$TMP/backend/home")" "󰔟 PR"
ok "through lab-run, for the caller's lab" "$(cat "$TMP/labrun")" dlab-001-thing
ok "and not on the host" "$(status "$TMP/plain")" "on hold"
from "$LABPANE" clear
ok "clear reaches the backend too" "$(status "$TMP/backend/wt" "$TMP/backend/home")" ""

from "$PLAINPANE" 'no lab here'
ok "a caller with no lab writes locally" "$(status "$TMP/plain")" "no lab here"

# --- picker ------------------------------------------------------------------
# The stub picks FZF_MENU from the menu and answers the custom prompt with
# FZF_TYPED, exiting as fzf does: 1 when an Enter-ed query matches nothing,
# 130 on Esc.
mkdir -p "$TMP/bin"
cat >"$TMP/bin/fzf" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *--print-query*)
        [ "${FZF_TYPED_RC:-1}" = 130 ] && exit 130
        printf '%s\n' "$FZF_TYPED"; exit 1 ;;
    *)
        cat >"$FZF_SEEN"
        [ -n "$FZF_MENU" ] || exit 130
        printf '%s\n' "$FZF_MENU" ;;
esac
STUB
chmod +x "$TMP/bin/fzf"
pick() { PATH="$TMP/bin:$PATH" FZF_SEEN="$TMP/seen" FZF_MENU="$1" FZF_TYPED="${2:-}" FZF_TYPED_RC="${3:-1}" bash "$LST" --pick; }

ok "a preset passes through" "$(pick '󰔟 PR')" "󰔟 PR"
ok "the menu offers clear, the preset, custom" "$(tr '\n' '|' <"$TMP/seen")" "clear|󰔟 PR|custom|"
ok "clear passes through" "$(pick clear)" clear
ok "custom asks for the text" "$(pick custom 'blocked on review')" "blocked on review"
ok "an empty custom text prints nothing" "$(pick custom '')" ""
ok "Esc at the custom prompt prints nothing" "$(pick custom 'typed' 130)" ""
ok "Esc at the menu prints nothing" "$(pick '')" ""

report
