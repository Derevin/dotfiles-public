#!/usr/bin/env bash
# Unit test for just.sh's parameter handling: which params it asks about.
#
# A param the recipe gives a default is filled without asking — from the
# chooser's first line where there is one, else the default itself — and ctrl-o
# on the recipe picker is what asks. Expression defaults differ; they are
# test-just-defaults.sh's. A param with no default is asked either
# way. The preview names the value that will be passed, so the choice is
# visible before it is made.
#
# Self-contained: stub `just` and `fzf`, so no real recipe is ever listed or
# run. TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is unset,
# so the JUST_CALLER lookup reaches no server — without that, a dispatch would
# land in whatever pane the real one last stashed.
#
# Usage: test-just-params.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the just.sh parameter-handling test (defaults filled, ctrl-o asks)."
    echo "Usage: test-just-params.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT

export TMUX_TMPDIR="$TMP/tmux"
mkdir -p "$TMUX_TMPDIR"
unset TMUX

# Two global recipes: one with a required param and a chooser behind its
# defaulted one — the shape every lab recipe has — and one whose default has no
# chooser at all.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/just" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${JUST_LOG:-/dev/null}"
GLOBAL=0
for a in "$@"; do [ "$a" = -g ] && GLOBAL=1; done
case "$*" in
    *--dump*)
        [ "$GLOBAL" = 1 ] &&
            echo '{"source":"g","recipes":{
                "lab":{"body":[],"parameters":[{"name":"id","default":null},{"name":"backend","default":""}]},
                "_lab-backend":{"name":"_lab-backend","body":[["@lab-backends.sh"]]},
                "other":{"body":[],"parameters":[{"name":"backend","default":""}]},
                "_other-backend":{"name":"_other-backend","body":[["@lab-backends.sh"]]},
                "nocd":{"body":[],"parameters":[{"name":"label","default":"leave backend=x"},{"name":"backend","default":"hello world"}]},
                "_nocd-backend":{"name":"_nocd-backend","attributes":["no-cd"],"body":[["@lab-backends.sh"]]},
                "solo":{"body":[],"parameters":[{"name":"model","default":"haiku"}]},
                "drop":{"body":[],"parameters":[{"name":"thing","default":null}]},
                "_drop-thing":{"body":[["@# picker"]]},
                "imp":{"body":[],"parameters":[{"name":"id","default":null}]},
                "_imp-id":{"body":[]},
                "bg":{"body":[],"parameters":[{"name":"ids","default":null},{"name":"backend","default":""}]},
                "_bg-ids":{"body":[["@# picker"]]},
                "_bg-backend":{"body":[["@slow-backends.sh"]]},
                "gone":{"body":[["@# requires-repo no-such-repo-here"]],"parameters":[]},
                "note":{"body":[["@# inline"]],"parameters":[]},
                "notefail":{"body":[["@# inline"]],"parameters":[]}}}' ||
            echo '{"source":"p","recipes":{}}'
        exit 0 ;;
    *--list*)
        # just renders each recipe's params into the row, and pads to align the
        # descriptions.
        nocd_default='"hello world"'
        [ "${EXPRESSION_ROW:-}" != 1 ] || nocd_default='env_var_or_default("HOST", env_var("FALLBACK"))'
        [ "$GLOBAL" = 1 ] && printf '%s\n' \
            "lab id backend=''  # A lab recipe" \
            "other backend=''   # Another lab recipe" \
            "nocd label='leave backend=x' backend=$nocd_default # A lab recipe run from the justfile dir" \
            "solo model='haiku' # A solo recipe" \
            "drop thing         # A drop recipe" \
            "imp id             # An implement recipe" \
            "note               # An inline recipe" \
            "notefail           # An inline recipe that fails"
        [ "$GLOBAL" = 1 ] && [ -n "${BG_DIR:-}" ] && printf '%s\n' \
            "bg ids backend=''  # A recipe whose default is slower than its picker" \
            "gone               # A recipe for a repo that is not checked out"
        exit 0 ;;
    *--show*)
        if [ -n "${SLOW_DIR:-}" ] && [ "${SLOW_CASE:-}" != escape ]; then
            (sleep 0.1; : > "$SLOW_DIR/release") </dev/null >/dev/null 2>&1 &
        fi
        case "${*: -1}" in
            lab) printf "lab id backend='':\n    @# host_only\n" ;;
            other) printf "other backend='':\n    @# host_only\n" ;;
            solo) printf "solo model='haiku':\n    @# host_only\n" ;;
            drop) printf "drop thing:\n" ;;
            imp) printf "imp id:\n" ;;
            bg) printf "bg ids backend='':\n    @# host_only\n" ;;
            note) printf 'note:\n    @# %s\n' "${NOTE_DISPATCH:-inline}" ;;
            notefail) printf "notefail:\n    @# inline\n" ;;
        esac
        exit 0 ;;
esac
case "${*: -1}" in
    _lab-backend|_other-backend)
        printf '%s\n' "${*: -1}" >> "${CHOOSER_LOG:-/dev/null}"
        if [ -n "${SLOW_DIR:-}" ]; then
            if [ "${*: -1}" = _other-backend ] && [ ! -e "$SLOW_DIR/done" ]; then
                : > "$SLOW_DIR/reran-early"
            fi
            if [ "${SLOW_CASE:-}" = escape ]; then
                sleep 1 &
                printf '%s\n' "$$" "$!" > "$SLOW_DIR/pids"
                wait "$!"
            else
                for ((i = 0; i < 100; i++)); do
                    [ ! -e "$SLOW_DIR/release" ] || break
                    sleep 0.01
                done
            fi
            : > "$SLOW_DIR/done"
        fi
        printf '%s\n' host docker coder
        exit 0 ;;
    # Same body as the two above, but no-cd: it runs elsewhere, so it answers apart.
    _nocd-backend)
        printf '%s\n' "${*: -1}" >> "${CHOOSER_LOG:-/dev/null}"
        if [ -n "${UNRELATED_DIR:-}" ]; then
            : > "$UNRELATED_DIR/started"
            sleep 1
            : > "$UNRELATED_DIR/done"
        fi
        printf '%s\n' docker host
        exit 0 ;;
esac
# _bg-backend answers only once the ids picker has opened, or after a second.
case "${*: -1}" in
    _bg-ids)
        [ -e "$BG_DIR/filled" ] && echo late > "$BG_DIR/opened" || echo early > "$BG_DIR/opened"
        : > "$BG_DIR/release"
        printf '7 9\n'
        exit 0 ;;
    _bg-backend)
        for ((i = 0; i < 100; i++)); do
            [ ! -e "$BG_DIR/release" ] || break
            sleep 0.01
        done
        : > "$BG_DIR/filled"
        printf '%s\n' docker host
        exit 0 ;;
esac
# The picker chooser: prints the chosen value the way lab-drop-pick.sh does.
[ "${*: -1}" = _drop-thing ] && { printf 'chosen-lab\n'; exit 0; }
# An eligible-list chooser that happens to be empty (e.g. nothing in the status
# it filters on) — present, but prints nothing.
[ "${*: -1}" = _imp-id ] && { echo "${JUST_CALLER_PANE:-}" > "${CHOOSER_CALLER:-/dev/null}"; exit 0; }
# Any other private recipe is absent, and absent is what just says loudly.
case "${*: -1}" in _*) echo "error: unknown recipe" >&2; exit 1 ;; esac
[ "${*: -1}" = notefail ] && { echo "notefail broke"; exit 1; }
[ "${*: -1}" = note ] && echo "CALLER=${JUST_CALLER_PANE:-}"
if [[ "${*: -1}" == note && -n "${NOTE_LOG:-}" ]]; then
    source "$LAB_VIEW_LIB"
    printf '%s|%s|%s\n' "${JUST_CALLER_PANE:-}" "$(lab_caller_pane "${TMUX%%,*}")" \
        "$(tmux display-message -t "$TMUX_PANE" -p '#{session_name}')" > "$NOTE_LOG"
fi
# The run. Each argument bracketed: an empty one has to be visible.
printf 'RUN'; printf ' [%s]' "$@"; printf '\n'
STUB
cat > "$TMP/bin/fzf" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FZF_LOG:-/dev/null}"
# The recipe picker is the call carrying --expect, where fzf prints the
# accepting key on a line of its own before the selection. Anything else is a
# chooser, which takes the top entry.
case "$*" in
    *--expect=*)
        cat > "$FZF_LIST"
        if [[ -n "${CALLER_DURING_PICK:-}" ]]; then
            TMUX= tmux set-environment -g JUST_CALLER "$CALLER_DURING_PICK"
        fi
        if [ -n "${SLOW_DIR:-}" ]; then
            if [ -e "$SLOW_DIR/done" ]; then
                echo ready > "$SLOW_DIR/paint"
            else
                echo pending > "$SLOW_DIR/paint"
            fi
            if [ "${SLOW_CASE:-}" = escape ]; then
                printf '%s\n' "${JUST_FILL_INDEX%/*}" > "$SLOW_DIR/cache"
                for ((i = 0; i < 100; i++)); do
                    [ ! -s "$SLOW_DIR/pids" ] || break
                    sleep 0.01
                done
                exit 130
            fi
        fi
        if [ -n "${UNRELATED_DIR:-}" ]; then
            for ((i = 0; i < 100; i++)); do
                [ ! -e "$UNRELATED_DIR/started" ] || break
                sleep 0.01
            done
        fi
        if [ -n "${FZF_PREVIEW_SCRIPT:-}" ]; then
            bash "$FZF_PREVIEW_SCRIPT" --preview global other > "$FZF_PREVIEW_OUT"
        fi
        printf '%s\n' "${FZF_KEY:-}"
        grep -m1 -- "$FZF_PICK" "$FZF_LIST" ;;
    *) head -1 ;;
esac
STUB
chmod +x "$TMP/bin/just" "$TMP/bin/fzf"

# No caller pane and no server to name one, so just.sh runs the recipe inline
# and the run reaches stdout. The id has no default, so it is typed.
run() {
    PATH="$TMP/bin:$PATH" FZF_KEY="${1:-}" FZF_PICK="${2:-lab}" FZF_LIST="$TMP/listing" \
        bash "$SCRIPT_DIR/../tmux/just.sh" <<< 238
}

: > "$TMP/profile-fzf"
profile() {
    PATH="$TMP/bin:$PATH" FZF_LOG="$TMP/profile-fzf" FZF_LIST="$TMP/listing" FZF_PICK=lab \
        bash "$SCRIPT_DIR/../tmux/just.sh" --profile "$@" </dev/null
}
profile_labels=$'startup\nlists\ndumps\njq\nfilter\nprepare\nmerge\ntotal\nchooser global _lab-backend (2)\nchooser global _nocd-backend (1)'
out=$(profile)
ok "profile reports contiguous stages and chooser jobs without opening fzf" \
    "$(sed -E 's/: [0-9]+ ms$//' <<< "$out")|$(wc -l < "$TMP/profile-fzf")" "$profile_labels|0"
ok "profile stages sum exactly to total" \
    "$(awk '/^total:/{print sum == $2 ? "yes" : "no"} !/^(chooser |total:)/{sum += $2}' <<< "$out")|$(grep -c '^startup:' <<< "$out")" "yes|1"

: > "$TMP/profile-choosers"
out=$(CHOOSER_LOG="$TMP/profile-choosers" profile 3)
ok "profile N runs each listing and summarizes each stage and job" \
    "$(sed -E 's/: median [0-9]+(\.[05])? ms, min [0-9]+ ms, max [0-9]+ ms$//' <<< "$out")|$(wc -l < "$TMP/profile-choosers")|$(wc -l < "$TMP/profile-fzf")" \
    "$profile_labels|6|0"

: > "$TMP/choosers"
CHOOSER_LOG="$TMP/choosers" profile >/dev/null
ok "identical choosers share a job and different attributes keep a separate job" \
    "$(sort "$TMP/choosers" | paste -sd' ')" "_lab-backend _nocd-backend"

: > "$TMP/choosers"
CHOOSER_LOG="$TMP/choosers" FZF_PREVIEW_SCRIPT="$SCRIPT_DIR/../tmux/just.sh" \
    FZF_PREVIEW_OUT="$TMP/preview" run '' other >/dev/null
ok "fzf preview reuses the listing fill for the highlighted recipe" \
    "$(grep -c '^_other-backend$' "$TMP/choosers")|$(grep -c 'enter passes: backend=host' "$TMP/preview")" "0|1"

backend_prompts() { grep -c '^--prompt backend> ' "$1"; }

out=$(FZF_LOG="$TMP/lab-enter-fzf" run)
ok "a param with no default is asked" "$(grep -c '^id: ' <<< "$out")" 1
# A chooser leads with the answer it would pick, so taking its first line is
# what keeps the previewed value and the passed one the same value.
ok "a defaulted param takes the chooser's first line" "$(grep -o 'RUN.*' <<< "$out")" \
    "RUN [-g] [lab] [238] [host]"
ok "Enter skips the optional backend prompt" "$(backend_prompts "$TMP/lab-enter-fzf")" 0

out=$(FZF_LOG="$TMP/lab-optional-fzf" run ctrl-o)
ok "ctrl-o passes the chosen backend" "$(grep -o 'RUN.*' <<< "$out")" "RUN [-g] [lab] [238] [host]"
ok "ctrl-o opens the optional backend prompt once" "$(backend_prompts "$TMP/lab-optional-fzf")" 1

out=$(run '' solo)
ok "a default with no chooser is passed as written" "$(grep -o 'RUN.*' <<< "$out")" \
    "RUN [-g] [solo] [haiku]"

ok "rows mark chooser defaults with an ellipsis" \
    "$(grep -Ec '^(global +lab id|global +other) backend=…' "$TMP/listing")" 2
ok "a quoted chooser default is replaced without altering another default" \
    "$(grep -c "^global *nocd label='leave backend=x' backend=… " "$TMP/listing")" 1
ok "a default with no chooser is left alone" \
    "$(grep -c "solo model='haiku'" "$TMP/listing")" 1
# Substituting a value of another width would leave the descriptions ragged.
ok "the descriptions stay in one column" \
    "$(awk '{gsub(/…/, "."); print index($0, "#")}' "$TMP/listing" | sort -u | wc -l)" 1
EXPRESSION_ROW=1 run '' solo >/dev/null
ok "a nested default expression is replaced as one argument" \
    "$(grep -c "^global *nocd label='leave backend=x' backend=… *# " "$TMP/listing")" 1

mkdir "$TMP/slow-preview" "$TMP/slow-enter" "$TMP/slow-optional" "$TMP/slow-escape" "$TMP/unrelated"
SLOW_DIR="$TMP/slow-preview" FZF_PREVIEW_SCRIPT="$SCRIPT_DIR/../tmux/just.sh" \
    FZF_PREVIEW_OUT="$TMP/slow-preview/text" run '' other >/dev/null
ok "the preview waits for a fill still pending when the list opened" \
    "$(cat "$TMP/slow-preview/paint")|$(grep -o 'enter passes: backend=host' "$TMP/slow-preview/text")" \
    "pending|enter passes: backend=host"

out=$(SLOW_DIR="$TMP/slow-enter" FZF_LOG="$TMP/slow-enter-fzf" run '' other)
ok "Enter before the chooser finishes passes its first line" \
    "$(cat "$TMP/slow-enter/paint")|$(grep -o 'RUN.*' <<< "$out")" "pending|RUN [-g] [other] [host]"
ok "Enter during a pending fill skips the optional backend prompt" "$(backend_prompts "$TMP/slow-enter-fzf")" 0

out=$(SLOW_DIR="$TMP/slow-optional" FZF_LOG="$TMP/slow-optional-fzf" run ctrl-o other)
ok "ctrl-o waits for the selected fill before opening its chooser" \
    "$(cat "$TMP/slow-optional/paint")|$([ -e "$TMP/slow-optional/reran-early" ] && echo early)|$(grep -o 'RUN.*' <<< "$out")" \
    "pending||RUN [-g] [other] [host]"
ok "ctrl-o during a pending fill opens the optional backend prompt once" "$(backend_prompts "$TMP/slow-optional-fzf")" 1

out=$(UNRELATED_DIR="$TMP/unrelated" run '' other)
ok "Enter does not wait for an unrelated chooser" \
    "$([ -e "$TMP/unrelated/started" ] && echo started)|$([ -e "$TMP/unrelated/done" ] && echo finished)|$(grep -o 'RUN.*' <<< "$out")" \
    "started||RUN [-g] [other] [host]"

out=$(SLOW_DIR="$TMP/slow-escape" SLOW_CASE=escape run '' other)
active=0
while IFS= read -r pid; do
    state=$(ps -p "$pid" -o stat=)
    [[ -z "$state" || "$state" == Z* ]] || active=$((active + 1))
done < "$TMP/slow-escape/pids"
fill_cache=$(< "$TMP/slow-escape/cache")
ok "Esc exits with pending fills, stops the chooser group and removes the cache" \
    "$(cat "$TMP/slow-escape/paint")|$([ -e "$TMP/slow-escape/done" ] && echo finished)|$(wc -l < "$TMP/slow-escape/pids")|$active|$([ -n "$fill_cache" ] && [ ! -e "$fill_cache" ] && echo removed)|$out" \
    "pending||2|0|removed|"

# And again in the preview, for the recipe under the cursor.
out=$(PATH="$TMP/bin:$PATH" bash "$SCRIPT_DIR/../tmux/just.sh" --preview global lab)
ok "the preview names what enter passes" "$(grep -o 'enter passes:.*' <<< "$out")" \
    "enter passes: backend=host   (ctrl-o to choose)"
ok "the preview still shows the recipe" "$(grep -c "^lab id backend=''" <<< "$out")" 1

# A chooser marked `@# picker` runs its own UI; piping its stdout into fzf
# would make the user pick twice. One with no params must still be recognised: its
# dump row has an empty defaults field, and a tab-IFS read merges adjacent tabs.
: > "$TMP/fzflog"
out=$(PATH="$TMP/bin:$PATH" FZF_KEY="" FZF_PICK="drop" FZF_LIST="$TMP/listing" FZF_LOG="$TMP/fzflog" \
    bash "$SCRIPT_DIR/../tmux/just.sh" <<< "")
ok "a picker chooser passes its own output" "$(grep -o 'RUN.*' <<< "$out")" "RUN [-g] [drop] [chosen-lab]"
ok "a picker chooser is not piped into a second fzf" "$(awk 'END{print NR}' "$TMP/fzflog")" 1

# A chooser that exists but comes back empty means nothing is eligible — say so
# and stop, rather than dropping to a raw typed prompt that reads as a bug.
out=$(run '' imp)
ok "an empty chooser is announced" "$(grep -c 'nothing to pick' <<< "$out")" 1
ok "an empty chooser does not run the recipe" "$(grep -c 'RUN \[-g\] \[imp\]' <<< "$out")" 0

# --pick goes straight to the named recipe's own params, as if it had been
# selected in the list.
pick() {
    PATH="$TMP/bin:$PATH" FZF_LIST="$TMP/listing" FZF_LOG="$TMP/pick-fzf" CHOOSER_LOG="$TMP/pick-choosers" \
        bash "$SCRIPT_DIR/../tmux/just.sh" --pick "$@" <<< 238
}
: > "$TMP/pick-fzf"; : > "$TMP/pick-choosers"
out=$(pick global drop)
ok "--pick runs the recipe through its chooser without the recipe list" \
    "$(grep -o 'RUN.*' <<< "$out")|$(wc -l < "$TMP/pick-fzf")" "RUN [-g] [drop] [chosen-lab]|0"
ok "--pick starts no other recipe's choosers" "$(wc -l < "$TMP/pick-choosers")" 0
ok "--pick fills defaulted params" "$(pick global lab | grep -o 'RUN.*')" "RUN [-g] [lab] [238] [host]"
out=$(pick global dro)
ok "--pick names a recipe it cannot find and runs nothing" \
    "$(grep -c 'No global recipe dro' <<< "$out")|$(grep -c RUN <<< "$out")" "1|0"
pick global >/dev/null 2>&1
ok "--pick without a recipe is a usage error" "$?" 2
: > "$TMP/pick-just"
JUST_LOG="$TMP/pick-just" pick global drop >/dev/null
ok "--pick global lists nothing and reads only the global justfile" \
    "$(grep -c -- --list "$TMP/pick-just")|$(grep -vc '^-g ' "$TMP/pick-just")" "0|0"
mkdir "$TMP/bg"
out=$(BG_DIR="$TMP/bg" pick global bg)
ok "--pick opens the first chooser before a slow default, then passes that default" \
    "$(cat "$TMP/bg/opened")|$(grep -o 'RUN.*' <<< "$out")" "early|RUN [-g] [bg] [7 9] [docker]"
ok "--pick refuses a recipe whose repo is not checked out" \
    "$(BG_DIR="$TMP/bg" pick global gone | grep -c 'No global recipe gone')" 1

# `@# inline` runs in the popup itself even with a caller pane to dispatch to: a
# split for a one-shot would only flash open and shut over the caller. A caller
# on the test's own server, which a dispatch would type into instead.
tmux -f /dev/null new-session -d -s caller
sed -nE '/^bind -n M-([gfbej]|Home|Insert) /p' "$SCRIPT_DIR/../tmux/.tmux.conf" > "$TMP/popup.conf"
tmux source-file "$TMP/popup.conf"
for pair in M-g:DIFFVIEW_CALLER M-f:DIFFVIEW_CALLER M-b:DIFFVIEW_CALLER M-e:MICRO_CALLER M-j:JUST_CALLER M-Home:JUST_CALLER M-Insert:JUST_CALLER; do
    key=${pair%:*} name=${pair#*:}
    binding=$(tmux list-keys -T root "$key")
    read -r _ _ _ _ command flags variable format _ <<< "$binding"
    actual=
    if [[ "$command" = set-environment && "$variable" = "$name" && "$binding" = *'display-popup '* ]]; then
        tmux "$command" "$flags" "$variable" "${format//\"/}"
        actual=$(tmux show-environment -g "$name")
    fi
    ok "$key records the caller with a native command before opening the popup" \
        "$actual" "$name=$(tmux display-message -p -t caller '#{pane_id}')"
done
ok "M-Home opens the popup on the attach recipe" \
    "$(tmux list-keys -T root M-Home | grep -c 'just\.sh --pick global attach')" 1
ok "M-Insert opens the popup on the yolo-task-bg recipe" \
    "$(tmux list-keys -T root M-Insert | grep -c 'just\.sh --pick global yolo-task-bg')" 1
tmux set-environment -g JUST_CALLER "$(tmux display-message -p -t caller '#{pane_id}')"
out=$(run '' note)
ok "an inline recipe runs in the popup despite a caller" "$(grep -o 'RUN.*' <<< "$out")" "RUN [-g] [note]"
ok "a passing inline recipe closes without a keypress" "$(grep -c 'press any key' <<< "$out")" 0
# The pane is passed for this run only; the tmux global outlives M-j and would
# point a hand-run at whatever pane was last picked from.
ok "an inline recipe is told its caller pane" "$(grep -o 'CALLER=.*' <<< "$out")" \
    "CALLER=$(tmux display-message -p -t caller '#{pane_id}')"
out=$(run '' notefail)
ok "a failing inline recipe shows its output" "$(grep -c 'notefail broke' <<< "$out")" 1
ok "a failing inline recipe holds the popup" "$(grep -c 'press any key' <<< "$out")" 1

first=$(tmux display-message -p -t caller '#{pane_id}')
second=$(tmux -S "$TMUX_TMPDIR/tmux-$(id -u)/default" new-session -d -P -F '#{pane_id}' -s other)
out=$(CALLER_DURING_PICK="$second" run '' note)
ok "a picker keeps its caller when another tab opens a picker" "$(grep -o 'CALLER=.*' <<< "$out")" "CALLER=$first"
tmux set-environment -g JUST_CALLER "$first"
CHOOSER_CALLER="$TMP/chooser-caller" CALLER_DURING_PICK="$second" run '' imp >/dev/null
ok "a chooser opened after the list keeps the captured caller" "$(cat "$TMP/chooser-caller")" "$first"

tmux set-environment -g PATH "$TMP/bin:$PATH"
tmux set-environment -g NOTE_LOG "$TMP/dispatched-caller"
tmux set-environment -g LAB_VIEW_LIB "$SCRIPT_DIR/../tmux/lab-view-lib.sh"
tmux set-environment -g JUST_CALLER "$first"
NOTE_DISPATCH=background CALLER_DURING_PICK="$second" run '' note >/dev/null
for _ in {1..100}; do
    [ ! -s "$TMP/dispatched-caller" ] || break
    sleep 0.02
done
ok "dispatch split and takeover helper use the captured caller" \
    "$(cat "$TMP/dispatched-caller" 2>/dev/null)" "$first|$first|caller"
socket=$(tmux display-message -t "$second" -p '#{socket_path}')
resolved=$(TMUX_PANE="$second" JUST_CALLER_PANE="$first" bash -c \
    'source "$1"; lab_caller_pane "$2"' _ "$SCRIPT_DIR/../tmux/lab-view-lib.sh" "$socket")
ok "an explicit recipe caller takes priority over an active pane" "$resolved" "$first"

report
