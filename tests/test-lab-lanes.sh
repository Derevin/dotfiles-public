#!/usr/bin/env bash
# The dashboard's input, using real worktrees and stubbed backend daemons.
set -uo pipefail

# The docker stub drains stdin, which hangs on an inherited one that never closes.
exec </dev/null

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export FIXTURE=$TMP HOME="$TMP/home" LAB_CONF="$TMP/lab.conf" TASKS_ROOT="$TMP/tasks"
export LAB_BOOT_SECS=0 LAB_QUERY_SECS=2
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"
unset LAB_PROJECT_OVERRIDE LAB_TASKS_ROOT CLAUDE_CONFIG_DIR XDG_STATE_HOME
mkdir -p "$HOME" "$TMP/bin" "$TASKS_ROOT/widget/"{todo,done,canceled}
cat > "$LAB_CONF" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/Widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
LAB_WIDGET_PROVISIONER=$TMP/bin/provision
CONF
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
if [ -e "$FIXTURE/host-slow" ] && [ -z "${BOX:-}" ]; then sleep 10; fi
cat "${BOX:-$FIXTURE}/roster"
STUB
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
case "$1" in
    ps)
        [ ! -e "$FIXTURE/docker-down" ] || { echo "docker offline" >&2; exit 1; }
        case "$*" in *State*) cat "$FIXTURE/docker-names";; *) cut -d' ' -f1 "$FIXTURE/docker-names";; esac ;;
    container) echo '2026-01-01T10:00:00Z' ;;
    exec)
        shift
        while [[ $1 == -* ]]; do
            case "$1" in -e) shift 2 ;; -w) workdir=$2; shift 2 ;; *) shift ;; esac
        done
        export BOX="$FIXTURE/$1" HOME="$FIXTURE/$1/home"
        shift
        cd "$workdir" && exec "$@" ;;
    *) echo docker >>"$FIXTURE/started"; exit 1 ;;
esac
STUB
cat > "$TMP/bin/coder" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
[ "$*" = "list --output json" ] || { echo coder >>"$FIXTURE/started"; exit 1; }
[ ! -e "$FIXTURE/coder-down" ] || { echo "coder offline" >&2; exit 1; }
cat "$FIXTURE/workspaces"
STUB
cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
[ "$1" != -O ] || exit 0
while [[ $1 == -* ]]; do case "$1" in -o) shift 2 ;; *) shift ;; esac; done
export BOX="$FIXTURE/${1%.coder}" HOME="$FIXTURE/${1%.coder}/home"
[ -d "$BOX" ] || { echo ssh >>"$FIXTURE/started"; exit 1; }
cmd=${*: -1}
exec bash -c "${cmd/cd \/workspace/cd \"$BOX\/workspace\"}"
STUB
printf '#!/usr/bin/env bash\necho unexpected >>"$FIXTURE/started"\nexit 1\n' >"$TMP/bin/provision"
cp "$TMP/bin/provision" "$TMP/bin/tmux"
chmod +x "$TMP/bin/"*

git init -q -b main "$TMP/Widget"
cd "$TMP/Widget" || exit 1
git config user.name T
git config user.email t@t
git commit -q --allow-empty -m init
git update-ref refs/remotes/origin/main HEAD
lab() { git worktree add -q -b "$1" "$TMP/Widget-$1" main; }
for name in hlab-001-answer hlab-002-work hlab-003-stall hlab-004-dirty hlab-005-ahead \
    hlab-006-done hlab-007-canceled hlab-008-open hlab-009-missing hlab-010-dupe \
    hlab-011-unrecognized hlab-tmp1 dlab-tmp1 dlab-tmp2 dlab-tmp3 dlab-tmp4 hwt1 dwt1 hlab-012-unlanded \
    hlab-013-died; do
    lab "$name"
done
touch "$TMP/Widget-hlab-001-answer/file" "$TMP/Widget-hlab-002-work/file" \
    "$TMP/Widget-hlab-003-stall/file" "$TMP/Widget-hlab-004-dirty/file" "$TMP/Widget-hlab-012-unlanded/file" \
    "$TMP/Widget-hlab-013-died/file"
(cd "$TMP/Widget-hlab-005-ahead" && git commit -q --allow-empty -m ahead)
touch "$TASKS_ROOT/widget/done/N006-done.md" "$TASKS_ROOT/widget/done/N012-unlanded.md" "$TASKS_ROOT/widget/canceled/N007-canceled.md" \
      "$TASKS_ROOT/widget/todo/N008-open-for-longer.md" "$TASKS_ROOT/widget/todo/N010-dupe.md" "$TASKS_ROOT/widget/done/N010-dupe.md"
source "$SCRIPT_DIR/../scripts/lab-lib.sh"
mkdir -p "$HOME/.local/state/lab-status" "$TMP/widget-dlab-tmp3/home/.local/state/lab-status" "$TMP/widget-dlab-tmp4" \
    "$TMP/widget-clab-tmp2/home/.local/state/lab-status"
for data in "Widget-hlab-001-answer|$HOME|check" "Widget-dlab-tmp3|$TMP/widget-dlab-tmp3/home|docker"; do
    IFS='|' read -r dir home status <<< "$data"
    path="$TMP/$dir"
    printf '%s\000\t\rnext\nignored\n' "$status" > "$home/.local/state/lab-status/${path//[^a-zA-Z0-9]/-}"
done
conversation=$(lab_claude_project_dir "$TMP/Widget-dlab-tmp1")
mkdir -p "$conversation"
echo '{"type":"user","message":{"content":"go"}}' >"$conversation/sid.jsonl"
docker_worktree="$TMP/Widget-dlab-tmp2"
echo 'host-only status' >"$HOME/.local/state/lab-status/${docker_worktree//[^a-zA-Z0-9]/-}"

row() {
    jq -cn --arg cwd "$TMP/Widget-$1" --arg s "$2" --arg status "$3" --argjson pid "$4" --argjson at "$5" \
        --arg kind "${6:-background}" \
        '{cwd:$cwd, state:$s, status:$status, pid:$pid, startedAt:$at, kind:$kind, id:"id", sessionId:"sid"}'
}
{
    row hlab-001-answer blocked idle 1 1
    row hlab-001-answer done idle null 2
    row hlab-002-work working busy 1 2
    row hlab-002-work blocked waiting 1 1
    row hlab-002-work blocked waiting 1 3 foreground
    row hlab-003-stall working idle 1 1
    row hlab-004-dirty done idle 1 1
    row hlab-006-done blocked idle null 1
    row hlab-006-done failed idle null 2
    row hlab-007-canceled stopped idle null 1
    row hlab-010-dupe blocked waiting 1 1
    row hlab-011-unrecognized mystery idle 1 1
    row hwt1 working waiting 1 1
    row hlab-013-died working idle null 1
} | jq -s . >"$TMP/roster"
mkdir -p "$HOME/.claude/jobs/id"
echo '{"state":"done"}' >"$HOME/.claude/jobs/id/timeline.jsonl"
printf '%s\n' 'widget-dlab-tmp2 exited' 'widget-dlab-tmp3 running' 'widget-dlab-tmp4 running' 'widget-dwt1 exited' >"$TMP/docker-names"
row dlab-tmp3 working busy 1 1 | jq -s . >"$TMP/widget-dlab-tmp3/roster"
echo '{}' >"$TMP/widget-dlab-tmp4/roster"
git clone -q . "$TMP/widget-clab-tmp2/workspace"
coder_worktree="$TMP/widget-clab-tmp2/workspace"
printf 'workspace status\n' >"$TMP/widget-clab-tmp2/home/.local/state/lab-status/${coder_worktree//[^a-zA-Z0-9]/-}"
jq -nc --arg cwd "$coder_worktree" '[{kind:"background", cwd:$cwd, state:"blocked",pid:null,startedAt:1}]' >"$TMP/widget-clab-tmp2/roster"
cat > "$TMP/workspaces" <<'JSON'
[
  {"name":"widget-clab-tmp1","latest_build":{"status":"stopped"}},
  {"name":"widget-clab-tmp2","latest_build":{"status":"running","created_at":"2026-01-01T10:00:00Z"}},
  {"name":"elsewhere-clab-tmp1","latest_build":{"status":"running"}}
]
JSON

lane_output() {
    local rc=0
    rows=$(lab-lanes.sh 2>"$TMP/errors") || rc=$?
    ok "$1 exit" "$rc" "${2:-0}"
}
expect() {
    local label=$1 name=$2 lane=$3
    shift 3
    local expected
    expected=$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$lane" "$name" "$@")
    ok "$label" "$(awk -F '\t' -v name="$name" '$2 == name' <<< "$rows" | cut -f1-9)" "$expected"
}

lane_output 'mixed project'
ok 'rows have ten fields' "$(awk -F '\t' '{ if (NF != 10) exit; print "valid" }' <<<"$rows" | wc -l)" 22
ok 'slug comes whole from the task file, empty without one' \
    "$(awk -F '\t' '$2 ~ /008|009|010|dlab-tmp1/ {print $2, $10}' <<<"$rows" | sort)" \
    $'dlab-tmp1 \nhlab-008-open open-for-longer\nhlab-009-missing \nhlab-010-dupe '
ok 'same lab names as --here' "$(cut -f2 <<<"$rows" | sort)" "$(lab-list.sh --here)"
expect 'blocked beats dirty and newer dead row' hlab-001-answer turn host missing waiting 1 0 'check next' ''
expect 'newest live background row decides' hlab-002-work working host missing working 1 0 '' ''
expect 'idle mid-work waits for a look' hlab-003-stall turn host missing idle 1 0 '' ''
expect 'a session that died mid-work is broken' hlab-013-died broken host missing stalled 1 0 '' 'session died mid-work'
expect 'uncommitted work waits for a look' hlab-004-dirty turn host missing over 1 0 '' ''
expect 'committed work waits for a look' hlab-005-ahead turn host missing none 0 1 '' ''
expect 'done task drops' hlab-006-done drop host done over 0 0 '' ''
expect 'uncommitted work of a done task is not a drop' hlab-012-unlanded turn host done none 1 0 '' ''
expect 'canceled task drops' hlab-007-canceled drop host canceled over 0 0 '' ''
expect 'open task waits for a look' hlab-008-open turn host todo none 0 0 '' ''
expect 'missing task waits for a look' hlab-009-missing turn host missing none 0 0 '' ''
expect 'ambiguous task is broken' hlab-010-dupe broken host '?' waiting 0 0 '' 'task id 010 is ambiguous'
expect 'unrecognized session is broken' hlab-011-unrecognized broken host missing unknown 0 0 '' 'unrecognized session state: mystery'
expect 'anonymous lab waits for a look' hlab-tmp1 turn host - none 0 0 '' ''
expect 'legacy host fixture knows live waiting' hwt1 turn host - waiting 0 0 '' ''
expect 'gone container uses its conversation' dlab-tmp1 broken docker - stalled 0 0 '' 'session died mid-work'
expect 'stopped container with no conversation has no session' dlab-tmp2 turn docker - none 0 0 '' ''
expect 'live container knows its roster and status' dlab-tmp3 working docker - working 0 0 'docker next' ''
ok 'container roster failure identifies the lab' "$(awk -F '\t' '$2 == "dlab-tmp4" {print $1, $5, ($9 != "")}' <<< "$rows")" 'broken unknown 1'
expect 'legacy docker fixture keeps its row' dwt1 turn docker - none 0 0 '' ''
expect 'stopped workspace is broken' clab-tmp1 broken coder - unknown '?' '?' '' 'workspace is stopped'
expect 'running workspace is read in its backend' clab-tmp2 turn coder - waiting 0 0 'workspace status' ''
ok 'listing calls no start, provisioner, or tmux' \
    "$(awk -F '\t' '$2 == "clab-tmp2" {print $1}' <<<"$rows")|$(cat "$TMP/started" 2>/dev/null || true)" 'turn|'
ok 'declared project checkout comes from lab.conf' "$(lab-lanes.sh --checkout widget)" "$TMP/Widget"
ok 'unset default with a provisioner refuses' "$(lab-lanes.sh --default-backend 2>&1; echo "$?")" \
    "lab-lanes: widget declares no default backend (see $LAB_CONF)"$'\n1'
printf 'LAB_WIDGET_BACKEND=docker\n' >>"$LAB_CONF"
ok 'explicit project default comes from lab.conf' "$(lab-lanes.sh --default-backend)" docker

touch "$TMP/host-slow"
lane_output 'backend timeout'
ok 'timeout affects host rows while Docker answers' \
    "$(awk -F '\t' '$2=="hlab-001-answer" {print $1, ($9 ~ /no answer within/)} $2=="dlab-tmp3" {print $1}' <<<"$rows")" \
    $'working\nbroken 1'
rm "$TMP/host-slow"

row dlab-tmp3 working idle 1 1 | jq -s . >"$TMP/widget-dlab-tmp3/roster"
rows=$(TASKS_ROOT="$TMP/absent" lab-lanes.sh)
expect 'idle mid-work in a live container waits for a look' dlab-tmp3 turn docker - idle 0 0 'docker next' ''
expect 'an absent tasks root is not a missing task' hlab-006-done broken host '?' over 0 0 '' "cannot read tasks in $TMP/absent"
row dlab-tmp3 working busy 1 1 | jq -s . >"$TMP/widget-dlab-tmp3/roster"

cp "$TMP/roster" "$TMP/full-roster"
row hlab-003-stall working idle 1 3000000 | jq -s . >"$TMP/roster"
echo '{"state":"working","at":"1970-01-01T00:16:40Z"}' >"$HOME/.claude/jobs/id/timeline.jsonl"
rows=$(LAB_BOOT_SECS=2000 lab-lanes.sh)
expect 'a session cut off by a restart is broken' hlab-003-stall broken host missing stalled 1 0 '' 'cut off by a restart'
row hlab-003-stall failed idle null 1 | jq -s . >"$TMP/roster"
rm "$HOME/.claude/jobs/id/timeline.jsonl"
rows=$(lab-lanes.sh)
expect 'a dead session with no record is broken' hlab-003-stall broken host missing stalled 1 0 '' 'session died with no record of its work'
echo '{"state":"done"}' >"$HOME/.claude/jobs/id/timeline.jsonl"
mv "$TMP/full-roster" "$TMP/roster"

cp "$LAB_CONF" "$TMP/with-provisioner.conf"
(cd "$coder_worktree" && git -c user.name=T -c user.email=t@t commit -q --allow-empty -m ahead &&
    git update-ref refs/remotes/origin/main HEAD && git update-ref refs/remotes/origin/release HEAD~1)
jq -c '.[0].state = "done"' "$TMP/widget-clab-tmp2/roster" >"$TMP/done" && mv "$TMP/done" "$TMP/widget-clab-tmp2/roster"
printf 'LAB_WIDGET_BASE=release\n' >>"$LAB_CONF"
lane_output 'declared base'
expect 'a workspace counts ahead of the declared base' clab-tmp2 turn coder - over 0 1 'workspace status' ''
cp "$TMP/with-provisioner.conf" "$LAB_CONF"

printf 'LAB_WIDGET_PROVISIONER=\n' >>"$LAB_CONF"
lane_output 'known Docker worktree without a local provisioner'
expect 'local Docker worktree has a queried roster' dlab-tmp3 working docker - working 0 0 'docker next' ''
ok 'a project without a provisioner omits remote-only labs' \
    "$(awk -F '\t' '$2 == "dlab-tmp3" || $2 == "clab-tmp2" {print $2}' <<<"$rows")" dlab-tmp3
sed -i '/^LAB_WIDGET_BACKEND=/d' "$LAB_CONF"
ok 'project without a provisioner defaults to host' "$(lab-lanes.sh --default-backend)" host
cp "$TMP/with-provisioner.conf" "$LAB_CONF"

echo '{}' >"$TMP/roster"
touch "$TMP/docker-down" "$TMP/coder-down"
lane_output 'unreachable backends'
expect 'docker enumeration failure has a row' docker broken docker - unknown '?' '?' '' 'docker offline'
expect 'Coder enumeration failure has a row' coder broken coder - unknown '?' '?' '' 'coder offline'
ok 'host roster failure keeps worktree rows' "$(awk -F '\t' '$2 == "hlab-001-answer" {print $1, $5, ($9 != "")}' <<< "$rows")" 'broken unknown 1'
ok 'docker roster is unknown after enumeration failure' "$(awk -F '\t' '$2 == "dlab-tmp1" {print $1, $5}' <<< "$rows")" 'broken unknown'
rm "$TMP/docker-down" "$TMP/coder-down"
row hlab-001-answer blocked idle null 2 | jq -s . >"$TMP/roster"
echo '{}' >"$TMP/workspaces"
printf 'LAB_WIDGET_BASE=unavailable\n' >>"$LAB_CONF"
lane_output 'unavailable git ref and malformed Coder inventory'
expect 'git query failure clears both fields' hlab-001-answer broken host missing waiting '?' '?' 'check next' 'cannot read git worktree or base ref'
ok 'malformed Coder listing has a row' "$(awk -F '\t' '$2 == "coder" {print $1, ($9 != "")}' <<< "$rows")" 'broken 1'

printf '#!/bin/sh\nexit 1\n' >"$TMP/bin/sort"
chmod +x "$TMP/bin/sort"
lane_output 'lab list failure' 2
ok 'broken list emits no rows and explains failure' "$rows|$(head -n 1 "$TMP/errors")" '|lab-lanes: cannot list labs'
rm "$TMP/bin/sort"

git clone -q "$TMP/Widget" "$TMP/Loose"
cd "$TMP/Loose" || exit 1
git worktree add -q -b hlab-tmp1 "$TMP/Loose-hlab-tmp1"
cd "$TMP/Loose-hlab-tmp1" || exit 1
ok 'a linked worktree resolves the main checkout' "$(lab-lanes.sh --checkout)" "$TMP/Loose"
echo '[]' >"$TMP/roster"
lane_output 'undeclared project from a linked worktree'
ok 'undeclared project lists its host lab' "$rows" "$(printf 'turn\thlab-tmp1\thost\t-\tnone\t0\t0\t\t\t')"

cd "$TMP" || exit 1
lane_output 'outside a project' 2
ok 'outside a project emits no rows and explains failure' "$rows|$(head -n 1 "$TMP/errors")" '|lab-lanes: not in a project checkout'
report
