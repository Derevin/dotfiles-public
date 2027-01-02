#!/usr/bin/env bash
# Unit test for lab-attach-pick.sh's non-interactive subcommands: init, which
# snapshots the labs, their task states and the panes showing them, and the
# render/header/toggle trio fzf calls back into. The fzf front end is not exercised (no server).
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
REAL_TMUX=$(command -v tmux || true)
export REAL_TMUX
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
[ -z "${STUB_SOCKET:-}" ] || exec "$REAL_TMUX" -S "$STUB_SOCKET" "$@"
case "$*" in
    'list-panes -a -F #{?@lab_hidden,,#{@lab} #{@lab_checkout}}') cat "$STUB_PANES" ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$TMP/bin/lab-list.sh" "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH"
export TMUX=/tmp/popup-socket,1,0
export STUB_LABS="$TMP/labs" STUB_PANES="$TMP/panes"
unset LAB_PROJECT_OVERRIDE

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

# A claimed lab carries its task's status directory; done tasks count too, since
# a lab outlives its task.
export LAB_CONF="$TMP/lab.conf" LAB_TASKS_ROOT="$TMP/tasks"
printf 'LAB_PROJ_CHECKOUT=%s\nLAB_PROJ_CONTAINER_PREFIX=proj-\n' "$TMP/proj" > "$LAB_CONF"
cat > "$TMP/bin/find-project.sh" <<'STUB'
#!/usr/bin/env bash
echo proj
STUB
chmod +x "$TMP/bin/find-project.sh"
mkdir -p "$TMP/proj" "$LAB_TASKS_ROOT/proj"/{planning,active,done}
: > "$LAB_TASKS_ROOT/proj/active/N101-a.md"
: > "$LAB_TASKS_ROOT/proj/planning/H102-b.md"
: > "$LAB_TASKS_ROOT/proj/done/N103-c.md"
: > "$LAB_TASKS_ROOT/proj/active/N105-e.md"
: > "$LAB_TASKS_ROOT/proj/done/N105-e.md"
printf '%s\n' hlab-101-a dlab-102-b clab-103-c hlab-104-d hlab-105-e hlab-tmp1 dwt1 > "$STUB_LABS"
mkdir -p "$TMP"/proj-{hlab-101-a,dlab-102-b,hlab-104-d,hlab-105-e,hlab-tmp1,dwt1}
echo dlab-102-b > "$STUB_PANES"
T="$TMP/t"; mkdir -p "$T"
"$PICK" init "$T"
ok "task state hides attached labs as before" "$(names "$T")" \
    "hlab-101-a hlab-tmp1 dwt1 clab-103-c hlab-104-d hlab-105-e "
ok "an active task shows" "$(note "$T" hlab-101-a)" "(active)"
ok "a coder lab's finished task shows" "$(note "$T" clab-103-c)" "(done)"
ok "a deleted task says so" "$(note "$T" hlab-104-d)" "(task not found)"
ok "an ambiguous task id is not guessed" "$(note "$T" hlab-105-e)" "(ambiguous task)"
ok "an anonymous lab stays bare" "$(note "$T" hlab-tmp1)" ""
ok "a legacy fixture stays bare" "$(note "$T" dwt1)" ""
"$PICK" toggle "$T"
ok "an attached lab shows its state too" "$(note "$T" dlab-102-b)" "(planning, attached)"

# Ids run against the wanted order throughout, so a sort by name fails.
mkdir -p "$LAB_TASKS_ROOT/proj"/{todo,planned,stale,canceled}
: > "$LAB_TASKS_ROOT/proj/stale/H201-a.md"
: > "$LAB_TASKS_ROOT/proj/canceled/H202-b.md"
: > "$LAB_TASKS_ROOT/proj/done/H203-c.md"
: > "$LAB_TASKS_ROOT/proj/todo/H204-d.md"
: > "$LAB_TASKS_ROOT/proj/planning/H205-e.md"
: > "$LAB_TASKS_ROOT/proj/planned/H206-f.md"
: > "$LAB_TASKS_ROOT/proj/active/N207-g.md"
: > "$LAB_TASKS_ROOT/proj/active/H208-h.md"
printf '%s\n' hlab-200-x hlab-201-a hlab-202-b hlab-203-c hlab-204-d hlab-205-e \
    hlab-206-f hlab-207-g hlab-208-h hlab-tmp1 > "$STUB_LABS"
mkdir -p "$TMP"/proj-hlab-{200-x,201-a,202-b,203-c,204-d,205-e,206-f,207-g,208-h}
: > "$STUB_PANES"
O="$TMP/o"; mkdir -p "$O"
"$PICK" init "$O"
ok "labs order by task status then priority, stale last" "$(names "$O")" \
    "hlab-208-h hlab-207-g hlab-206-f hlab-205-e hlab-tmp1 hlab-204-d hlab-203-c hlab-202-b hlab-200-x hlab-201-a "

git init -q "$TMP/proj"
mkdir "$TMP/other"
printf 'hlab-tmp1 %s\n' "$TMP/other" > "$STUB_PANES"
(cd "$TMP/proj" && "$PICK" init "$O")
ok "a namesake shown by another project does not hide this lab" \
    "$(grep -c hlab-tmp1 <<< "$(names "$O")")" 1
"$PICK" toggle "$O"
ok "a namesake shown by another project is not marked attached here" "$(note "$O" hlab-tmp1)" ""
(cd "$TMP/other" && "$PICK" init "$O")
ok "outside a repo a pane hides its lab by name" "$(grep -c hlab-tmp1 <<< "$(names "$O")")" 0
ln -s "$TMP/proj" "$TMP/proj-link"
printf 'hlab-tmp1 %s\n' "$TMP/proj-link" > "$STUB_PANES"
(cd "$TMP/proj" && "$PICK" init "$O")
ok "a checkout tagged through a symlink is this project's" "$(grep -c hlab-tmp1 <<< "$(names "$O")")" 0

if [ -n "$REAL_TMUX" ]; then
    export STUB_SOCKET="$TMP/tmux.sock"
    trap '"$REAL_TMUX" -S "$STUB_SOCKET" kill-server 2>/dev/null; rm -rf "$TMP"' EXIT
    "$REAL_TMUX" -S "$STUB_SOCKET" -f /dev/null new-session -ds kept 'sleep 60'
    "$REAL_TMUX" -S "$STUB_SOCKET" set-option -pt kept: @lab hlab-tmp1
    (cd "$TMP/proj" && "$PICK" init "$O")
    ok "a pane showing the lab counts on a real server" "$(grep -c hlab-tmp1 <<< "$(names "$O")")" 0
    "$REAL_TMUX" -S "$STUB_SOCKET" set-option -t kept @lab_hidden 1
    (cd "$TMP/proj" && "$PICK" init "$O")
    ok "a retained popup leaves its lab available to attach" "$(grep -c hlab-tmp1 <<< "$(names "$O")")" 1
fi

report
