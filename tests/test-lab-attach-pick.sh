#!/usr/bin/env bash
# Unit test for lab-attach-pick.sh's non-interactive subcommands: init, which
# snapshots the labs and the panes showing them, and the render/header/toggle
# trio fzf calls back into. The fzf front end is not exercised (no server).
#
# Usage: test-lab-attach-pick.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test lab-attach-pick.sh init/render/header/toggle (no fzf)."
    echo "Usage: test-lab-attach-pick.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

PICK="$SCRIPT_DIR/../tmux/lab-attach-pick.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin"
cat > "$TMP/bin/lab-list.sh" <<'STUB'
#!/usr/bin/env bash
[ "$*" = --here ] || exit 2
cat "$STUB_LABS"
STUB
# Answers only with TMUX cleared: the M-j popup is a tmux server of its own, and
# the panes showing labs live on the main one.
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_TMUX_FAIL:-}" ] || exit 1
[ -z "${TMUX:-}" ] || exit 0
[ "$*" = "list-panes -a -F #{@lab}" ] || exit 2
cat "$STUB_PANES"
STUB
chmod +x "$TMP/bin/lab-list.sh" "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH"
export TMUX=/tmp/popup-socket,1,0
export STUB_LABS="$TMP/labs" STUB_PANES="$TMP/panes"

printf 'hlab-1-a\ndlab-2-b\nclab-3-c\n' > "$STUB_LABS"
printf '\ndlab-2-b\n\ndlab-2-b\n' > "$STUB_PANES"

names() { "$PICK" render "$1" | cut -f1 | tr '\n' ' '; }
note() { "$PICK" render "$1" | awk -F'\t' -v n="$2" '$1 == n { print $2 }'; }

S="$TMP/s"; mkdir -p "$S"
"$PICK" init "$S"
ok "unattached hides a lab some pane shows" "$(names "$S")" "hlab-1-a clab-3-c "
ok "unattached header counts the hidden" \
    "$("$PICK" header "$S")" "ctrl-a: show all   |   1 attached hidden"

"$PICK" toggle "$S"
ok "all lists every lab" "$(names "$S")" "hlab-1-a dlab-2-b clab-3-c "
ok "all marks an attached lab" "$(note "$S" dlab-2-b)" "(attached)"
ok "all leaves an unattached lab bare" "$(note "$S" hlab-1-a)" ""
ok "all header offers the way back" "$("$PICK" header "$S")" "ctrl-a: unattached only"

"$PICK" toggle "$S"
ok "toggle returns to unattached" "$(names "$S")" "hlab-1-a clab-3-c "

# An empty list would only read as broken; every lab attached opens on all.
printf 'dlab-2-b\nhlab-1-a\nclab-3-c\n' > "$STUB_PANES"
F="$TMP/f"; mkdir -p "$F"
"$PICK" init "$F"
ok "every lab attached opens on all" "$(names "$F")" "hlab-1-a dlab-2-b clab-3-c "

# No main server to ask: nothing is known attached, so nothing is hidden.
N="$TMP/n"; mkdir -p "$N"
STUB_TMUX_FAIL=1 "$PICK" init "$N"
ok "no tmux server hides nothing" "$(names "$N")" "hlab-1-a dlab-2-b clab-3-c "

report
