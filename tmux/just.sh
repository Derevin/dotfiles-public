#!/bin/bash
# Fuzzy recipe picker: merges project + global justfile recipes, runs selection

usage() { echo "Usage: just.sh [--profile [N] | --pick project|global <recipe>]"; }

if [[ "${1:-}" == "--help" ]]; then
    echo "Fuzzy just-recipe picker merging project and global justfiles."
    usage
    exit 0
fi

# Read once: another tab can overwrite the global while this picker is open.
# Exported for the choosers and inline recipes, which run in this popup.
CALLER_PANE_ID=$(TMUX= tmux show-environment -g JUST_CALLER 2>/dev/null | sed -n 's/^JUST_CALLER=//p')
export JUST_CALLER_PANE=$CALLER_PANE_ID

PROFILE=0
if [ "${1:-}" = --profile ]; then
    profile_clock() {
        local stamp=${EPOCHREALTIME:-}
        [ -n "$stamp" ] || stamp=$(date +%s.%6N)
        # The separator follows LC_NUMERIC: a comma under cs_CZ.
        printf -v "$1" '%s' "${stamp//[.,]/}"
    }

    profile_clock profile_start
    if [ "$#" -gt 1 ]; then
        if [[ "$#" -ne 2 || ! "$2" =~ ^[1-9][0-9]*$ ]] || ! [ "$2" -gt 0 ] 2>/dev/null; then
            usage >&2
            exit 2
        fi
        samples=$(
            for ((i = 0; i < $2; i++)); do
                "$BASH" "${BASH_SOURCE[0]}" --profile || exit $?
            done
        ) || exit $?
        LC_ALL=C awk -F ': ' '
            {
                label = $1
                value = $2 + 0
                if (!(label in count)) labels[++n] = label
                for (i = ++count[label]; i > 1 && sample[label,i-1] > value; i--)
                    sample[label,i] = sample[label,i-1]
                sample[label,i] = value
            }
            END {
                for (j = 1; j <= n; j++) {
                    label = labels[j]
                    c = count[label]
                    mid = (sample[label,int((c+1)/2)] + sample[label,int(c/2)+1]) / 2
                    printf "%s: median %g ms, min %d ms, max %d ms\n", label, mid, sample[label,1], sample[label,c]
                }
            }' <<< "$samples"
        exit $?
    fi

    PROFILE=1
    profile_mark=0
    declare -a profile_shares=() profile_stages=()
    profile_stage() {
        local now elapsed
        profile_clock now
        # Round elapsed time once so the integer stage durations add to total.
        elapsed=$(((now - profile_start) / 1000))
        profile_stages+=("$1: $((elapsed - profile_mark)) ms")
        profile_mark=$elapsed
    }
fi

# `just.sh --pick <scope> <recipe>` — as if that recipe had been selected in the
# listing: straight to its choosers.
PICK_SCOPE="" PICK_RECIPE=""
if [ "${1:-}" = --pick ]; then
    if [[ "$#" -ne 3 || ! "$2" =~ ^(project|global)$ || -z "$3" ]]; then
        usage >&2
        exit 2
    fi
    PICK_SCOPE=$2 PICK_RECIPE=$3
fi

# Check dependencies
if ! command -v just >/dev/null 2>&1; then
    echo "just not found — install from https://github.com/casey/just/releases"
    read -n1
    exit 1
fi
if [ "$PROFILE" -eq 0 ] && ! command -v fzf >/dev/null 2>&1; then
    echo "fzf not found — install from https://github.com/junegunn/fzf/releases"
    read -n1
    exit 1
fi

run_just() {
    local scope=$1; shift
    if [ "$scope" = global ]; then just -g "$@"; else just "$@"; fi
}

# Per-recipe metadata comes from one jq-parsed `just --dump` per scope;
# per-recipe `just --show` spawns make the listing visibly slow. Without jq, fall
# back to per-recipe shows.
HAVE_JQ=0
command -v jq >/dev/null 2>&1 && HAVE_JQ=1
dump_recipes() { run_just "$1" --dump --dump-format json 2>/dev/null; }

# load_params <recipe> <dump> <show> — the params the picker has to fill, in
# order: param_names, param_defaults, and param_kinds:
#   required    no default
#   literal     the default is its value
#   expression  only just can evaluate it; the default is empty
# Variadics are left out. Without jq or a dump, they come from the header
# `just --show` renders as `name p1 p2='default':`; split on spaces, so a default
# holding one is misread, every default counts as literal, and exported params
# ($name) are left out too.
load_params() {
    local recipe=$1 dump=$2 show=$3 fields param i
    param_names=() param_kinds=() param_defaults=()
    if [ "$HAVE_JQ" -eq 1 ] && [ -n "$dump" ] && fields=$(jq -rj --arg name "$recipe" '
            .recipes[$name] // .recipes[.aliases[$name].target // ""]
            | [.parameters[]? | select((.kind // "singular") == "singular")
                | .name,
                  (.default | if . == null then "required"
                              elif type == "string" then "literal"
                              else "expression" end),
                  (.default | if type == "string" then . else "" end)]
            | @sh' <<< "$dump" 2>/dev/null); then
        # @sh quotes every field, so this only splits them.
        eval "fields=($fields)"
        for ((i = 0; i < ${#fields[@]}; i += 3)); do
            param_names+=("${fields[i]}")
            param_kinds+=("${fields[i + 1]}")
            param_defaults+=("${fields[i + 2]}")
        done
        return
    fi
    while IFS= read -r param; do
        [[ "$param" == [\*+\$]* ]] && continue
        param_names+=("${param%%=*}")
        if [[ "$param" == *"="* ]]; then
            param=${param#*=}
            param_kinds+=(literal)
            param_defaults+=("${param//\'/}")
        else
            param_kinds+=(required)
            param_defaults+=("")
        fi
    done < <(printf '%s\n' "$show" | grep -m1 "^${recipe}\b" |
        sed -n 's/^[^ ]* \(.*\):$/\1/p' | tr ' ' '\n' | grep -v '^[[:space:]]*$')
}

wait_for_fill() {
    local file=$1
    while [[ ! -f "$file.done" ]]; do
        if [[ -n "${preview_deadline:-}" ]]; then
            (( SECONDS < preview_deadline )) && [[ -d "${file%/*}" ]] || return 1
        elif ! kill -0 '%?run_fills' 2>/dev/null; then
            [[ -f "$file.done" ]]
            return
        fi
        sleep 0.01
    done
}

# Set $fill to the chooser's first line, else to the default and return 1.
declare -A fill_file
param_fill() {
    local chooser="_${2}-${3}" file
    local key="$1|$chooser"
    fill=""
    if [ -n "${fill_file[$key]+x}" ]; then
        file=${fill_file[$key]}
        if [ -n "$file" ] && wait_for_fill "$file"; then
            IFS= read -r fill 2>/dev/null < "$file"
        fi
    else
        fill=$(run_just "$1" "$chooser" 2>/dev/null | head -1)
    fi
    [ -n "$fill" ] && return 0
    fill=$4
    return 1
}

# `just.sh --preview <scope> <recipe>` — the pane beside the listing: the recipe
# as just renders it, then what Enter would pass for the params it defaults.
# A header reading `backend=''` says nothing about where a lab would land; the
# chooser, which is what knows, says host.
if [ "${1:-}" = --preview ]; then
    preview_deadline=$((SECONDS + 2))
    show=$(run_just "${2:-}" --show "${3:-}" 2>/dev/null) || exit 0
    printf '%s\n' "$show"
    if [ -r "${JUST_FILL_INDEX:-}" ]; then
        while IFS=$'\t' read -r key job; do
            fill_file[$key]=${job:+"${JUST_FILL_INDEX%/*}/$job"}
        done < "$JUST_FILL_INDEX"
    fi
    # The list's own dump, while it is there.
    dump=""
    if [ "$HAVE_JQ" -eq 1 ]; then
        [ -z "${JUST_FILL_INDEX:-}" ] || dump=$(cat "${JUST_FILL_INDEX%/*}/$2.json" 2>/dev/null)
        [ -n "$dump" ] || dump=$(dump_recipes "$2")
    fi
    load_params "${3:-}" "$dump" "$show"
    fills=""
    for i in "${!param_names[@]}"; do
        [ "${param_kinds[i]}" != required ] || continue
        name=${param_names[i]}
        # Only a chooser's answer is worth a line: the header already shows the
        # default.
        param_fill "$2" "$3" "$name" "" && fills+=" ${name}=${fill}"
    done
    [ -n "$fills" ] && printf '\nenter passes:%s   (ctrl-o to choose)\n' "$fills"
    exit 0
fi
unset JUST_FILL_INDEX preview_deadline

SCRIPT_DIR=${BASH_SOURCE[0]}
[[ "$SCRIPT_DIR" == /* || ( $OSTYPE == msys* && "$SCRIPT_DIR" == [A-Za-z]:/* ) ]] || SCRIPT_DIR=$PWD/$SCRIPT_DIR
SCRIPT_DIR=${SCRIPT_DIR%/*}
SCRIPT_DIR=${SCRIPT_DIR:-/}
# lab-lib.sh sits beside this script once installed; in the repo the tmux and
# script helpers are kept apart.
for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts"; do
    if [ -f "$d/lab-lib.sh" ]; then
        source "$d/lab-lib.sh"
        source "$d/pane-lib.sh" || exit 1
        break
    fi
done
# A miss is otherwise silent: every lab_* call expands to nothing and the caller
# degrades instead of stopping — a pane with no Claude, a recipe on the host.
declare -F lab_resolve >/dev/null || { echo "just.sh: cannot find lab-lib.sh" >&2; exit 1; }

# Foreground splits open minimal — 1 row — so a long-running recipe doesn't eat
# the window; zoom/resize the pane when the output matters.
SPLIT_SIZE=1

# Build one POSIX-quoted command line from argv. `coder ssh -- argv...`
# space-joins the remote argv WITHOUT re-quoting and lets the workspace shell
# re-tokenize, so a bare `bash -c "pipeline"` gets mangled (bash -c grabs only
# the first word). Single-quoting each token makes the space-join idempotent:
# the workspace shell parses it straight back into the original words.
_coder_cmdline() {
    local a out=""
    for a in "$@"; do out+=" '${a//\'/\'\\\'\'}'"; done
    printf '%s' "$out"
}

# Run a command inside a lab's backend. Only the containerized ones route here:
# a host lab runs in the caller pane, on the host, against its worktree.
lab_exec() {
    case "$LAB_BACKEND" in
        docker) docker exec "$LAB_CONTAINER" "$@" ;;
        coder) coder ssh "$LAB_CONTAINER" -- "$(_coder_cmdline "$@")" ;;
        *) return 1 ;;
    esac
}

# The lab's path as seen from inside its backend. Docker bind-mounts the host
# path 1:1; coder workspaces use /workspace directly (no host-shape symlink).
lab_backend_dir() {
    case "$LAB_BACKEND" in
        coder) echo "/workspace" ;;
        *) echo "$LAB_WORKTREE" ;;
    esac
}

# Is a lab pane busy? Count in-backend processes whose LAB_PANE_ID env
# matches the pane. lab-shell sets this on the leader bash; any child command
# inherits it. count == 1 means only leader (idle); >1 means something
# running. count == 0 means no process tagged with this pane — either a
# legacy pane (pre-LAB_PANE_ID lab-shell) or a torn-down pane. Treat as
# busy in that case so we split a fresh pane rather than blindly send-keys
# into something that might be running.
lab_pane_busy() {
    local pane_id="$1" count
    # -z anchors the match on the value end so %1 doesn't also count %12/%13
    # (environ entries are NUL-separated, so the trailing $ binds to the value).
    count=$(lab_exec bash -c "grep -alz 'LAB_PANE_ID=$pane_id$' /proc/*/environ 2>/dev/null | wc -l" 2>/dev/null)
    # coder ssh returns CRLF, so $() leaves a trailing \r — strip every
    # non-digit before the integer test (a bare `[ 0$'\r' -ne 1 ]` errors).
    count=${count//[!0-9]/}
    # Indeterminate (empty / non-numeric / exec failed) → treat as BUSY so we
    # split a fresh pane rather than send-keys into something that may be live.
    [ -n "$count" ] || return 0
    [ "$count" -ne 1 ]
}

lab_pane_idle() { ! lab_pane_busy "$1"; }

# Is a host pane busy? pane_current_command names the foreground process, and
# that name is "bash" both for an idle shell and for a bash script running in
# it, where send-keys would be swallowed by the running program. The tty's
# foreground process group separates the two: an idle shell owns it, a
# foreground child does not. tpgid is the 6th field past the comm, stripped
# first because a comm can itself hold spaces and parens.
# Where procfs can't answer (Git Bash), report idle so the command-name check
# stands as the only signal.
pane_busy() {
    local pane_id="$1" pid tpgid
    pid=$(tmux display-message -t "$pane_id" -p '#{pane_pid}' 2>/dev/null)
    [ -n "$pid" ] || return 1
    tpgid=$(sed 's/^[^)]*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $6}')
    [ -n "$tpgid" ] || return 1
    [ "$tpgid" != "$pid" ]
}

# A preselected recipe needs no rows: with jq, the dump answers for it.
PICK_DIRECT=0
[ -n "$PICK_SCOPE" ] && [ "$HAVE_JQ" -eq 1 ] && PICK_DIRECT=1
declare -A recipe_req recipe_body recipe_json recipe_pick recipe_defaults recipe_source recipe_alias

# The listing passes skip empty lines. Split on newlines with globbing disabled.
split_listing() {
    local IFS=$'\n' flags=$-
    set -f
    rows=($1)
    [[ "$flags" == *f* ]] || set +f
}

# Hide per-repo recipes whose backing repo isn't checked out. A recipe opts in
# with a `# requires-repo <name>` body marker (the `@#` form is a silent no-op);
# we drop it from the listing when ~/repos/<name> is absent — so e.g. recipes
# for a given repo only appear where that repo exists. Fails open: any parse
# miss leaves the recipe visible.
drop_missing_repos() {
    local scope="$1" line name show repo kept=""
    local -a rows
    split_listing "${!scope}"
    for line in "${rows[@]}"; do
        name=${line%%[[:space:]]*}
        if [ "$HAVE_JQ" -eq 1 ]; then
            repo=${recipe_req[$scope|$name]:-}
            [ "$repo" = "-" ] && repo=""
        else
            show=$(run_just "$scope" --show "$name" 2>/dev/null)
            repo=$(printf '%s\n' "$show" | sed -nE 's/^[[:space:]]*@?#[[:space:]]*requires-repo[[:space:]]+([^[:space:]]+).*/\1/p' | head -1)
        fi
        if [ -n "$repo" ] && [ ! -d "$HOME/repos/$repo" ]; then
            continue
        fi
        kept+="$line"$'\n'
    done
    printf -v "$scope" '%s' "${kept%$'\n'}"
}

declare -A fill_job
declare -a fill_scope=() fill_chooser=()
FILL_DIR=""
fill_pid=""

stop_fills() {
    [ -n "$fill_pid" ] || return 0
    # Use Bash's job table so a completed job's PID cannot target another group.
    kill -KILL '%?run_fills' 2>/dev/null || true
    wait "$fill_pid" 2>/dev/null || true
    fill_pid=""
}

cleanup_fills() {
    stop_fills
    rm -rf "$FILL_DIR"
}

make_fill_dir() {
    [ -z "$FILL_DIR" ] || return 0
    FILL_DIR=$(mktemp -d) || return 1
    trap cleanup_fills EXIT
}

# A rendered default can contain a function call or a grouped expression.
mark_expression_fill() {
    local param=$2 tail=${line#"$1"} prefix=$1 arg="" token depth=0
    local token_re="^('[^']*'|\"([^\"\\\\]|\\\\.)*\"|[^[:space:]\"'()]+|[()]|[[:space:]]+)"
    while [[ "$tail" =~ $token_re ]]; do
        token=${BASH_REMATCH[0]}
        tail=${tail#"$token"}
        if (( depth == 0 )) && [[ "$token" == [[:space:]]* ]]; then
            if [[ "$arg" == "$param="* ]]; then
                line="$prefix$param=…$token$tail"
                return
            fi
            prefix+="$arg$token"
            arg=""
        elif [[ -z "$arg" && "$token" == \#* ]]; then
            return
        else
            case "$token" in
                '(') depth=$((depth + 1)) ;;
                ')') depth=$((depth - 1)) ;;
            esac
            arg+="$token"
        fi
    done
    if [[ -z "$tail" && "$arg" == "$param="* ]]; then
        line="$prefix$param=…"
    fi
}

# Choosers alike but for name and doc share a fill within their scope.
prepare_fills() {
    local scope="$1" line name pars p chooser body key body_key job re matched kept=""
    local value_re="('[^']*'|\"([^\"\\\\]|\\\\.)*\"|[^[:space:]\"'()]*)"
    local -a rows
    split_listing "${!scope}"
    for line in "${rows[@]}"; do
        name=${line%%[[:space:]]*}
        pars=${recipe_defaults[$scope|$name]:-}
        for p in ${pars//,/ }; do
            chooser="_${name}-${p}"
            key="$scope|$chooser"
            body=${recipe_body[$key]:-}
            if [ -z "$body" ] && [ -z "${recipe_alias[$key]:-}" ]; then
                fill_file[$key]=""
                continue
            fi
            if [ -n "$FILL_DIR" ]; then
                body_key="$scope|${body:-$chooser}"
                if [ -z "${fill_job[$body_key]+x}" ]; then
                    job=${#fill_job[@]}
                    fill_job[$body_key]=$job
                    fill_scope[job]=$scope
                    fill_chooser[job]=$chooser
                fi
                job=${fill_job[$body_key]}
                fill_file[$key]="$FILL_DIR/$job"
                if [ "$PROFILE" -eq 1 ]; then
                    profile_shares[job]=$((${profile_shares[job]:-0} + 1))
                fi
            fi
            re="^([^[:space:]]+[[:space:]]+([^[:space:]#=]+(=$value_re)?[[:space:]]+)*)${p}=$value_re([[:space:]]|$)"
            if [[ "$line" =~ $re ]]; then
                matched=${BASH_REMATCH[0]}
                line="${BASH_REMATCH[1]}${p}=…${matched##*[![:space:]]}${line#"$matched"}"
            else
                mark_expression_fill "$name" "$p"
            fi
        done
        kept+="$line"$'\n'
    done
    printf -v "$scope" '%s' "${kept%$'\n'}"
}

run_fills() {
    local job file job_start job_end
    # Keep every chooser and its children in the supervisor's process group.
    set +m
    for job in "${!fill_chooser[@]}"; do
        file="$FILL_DIR/$job"
        (
            [ "$PROFILE" -eq 0 ] || profile_clock job_start
            run_just "${fill_scope[job]}" "${fill_chooser[job]}" | head -1 > "$file"
            if [ "$PROFILE" -eq 1 ]; then
                profile_clock job_end
                printf '%d\n' "$(((job_end - job_start) / 1000))" > "$file.ms"
            fi
            : > "$file.done"
        ) &
    done
    wait
}

start_fills() {
    local flags=$-
    [ "${#fill_chooser[@]}" -ne 0 ] || return 0
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    set -m
    run_fills </dev/null >/dev/null 2>&1 & fill_pid=$!
    [[ "$flags" == *m* ]] || set +m
}

# Collect recipes: "source recipe  # description"
recipes=""

# Strip dispatch directives from the listing. just renders the recipe's doc
# comment as its description (`myrecipe  # background_takeover`); feeding that to
# fzf makes the directive searchable (typing "background" hits every bg recipe)
# and clutters the display. We re-parse the directive from `just --show` after
# selection, so dropping it here loses nothing. Real descriptions are kept.
strip_directives='s/[[:space:]]+#[[:space:]]*(background_takeover|background|host_only|inline)$//'
list_recipes() {
    run_just "$1" --list --list-heading '' --list-prefix '' 2>/dev/null | sed -E "$strip_directives"
}

[ "$PROFILE" -eq 0 ] || profile_stage startup
project="" global="" show_pid=""
if [ "$PICK_DIRECT" -eq 1 ]; then
    if make_fill_dir 2>/dev/null; then
        run_just "$PICK_SCOPE" --show "$PICK_RECIPE" > "$FILL_DIR/show" 2>/dev/null & show_pid=$!
    fi
    # The project scope needs both: it can turn out to be ~/.justfile itself.
    pdump=""
    [ "$PICK_SCOPE" = global ] || pdump=$(dump_recipes project)
    gdump=$(dump_recipes global)
elif make_fill_dir 2>/dev/null; then
    list_recipes project > "$FILL_DIR/project.list" & project_list_pid=$!
    list_recipes global > "$FILL_DIR/global.list" & global_list_pid=$!
    if [ "$HAVE_JQ" -eq 1 ]; then
        dump_recipes project > "$FILL_DIR/project.json" & project_dump_pid=$!
        dump_recipes global > "$FILL_DIR/global.json" & global_dump_pid=$!
    fi
    wait "$project_list_pid" "$global_list_pid"
    project=$(< "$FILL_DIR/project.list")
    global=$(< "$FILL_DIR/global.list")
else
    project=$(list_recipes project)
    global=$(list_recipes global)
fi
[ "$PROFILE" -eq 0 ] || profile_stage lists

if [ "$HAVE_JQ" -eq 1 ] && [ "$PICK_DIRECT" -eq 0 ]; then
    if [ -n "$FILL_DIR" ]; then
        wait "$project_dump_pid" "$global_dump_pid"
        pdump=$(< "$FILL_DIR/project.json")
        gdump=$(< "$FILL_DIR/global.json")
    else
        pdump=$(dump_recipes project)
        gdump=$(dump_recipes global)
    fi
fi
[ "$PROFILE" -eq 0 ] || profile_stage dumps

if [ "$HAVE_JQ" -eq 1 ]; then
    dump_meta='def meta($scope):
        (.aliases // {} | keys[] | [$scope, "alias", .] | @tsv),
        (.recipes // {} | to_entries[]
            | select($pick == "" or .key == $pick or (.key | startswith("_\($pick)-")))
            | [$scope, "recipe", .key,
            ([.value.body[][]? | strings
              | capture("^\\s*@?#\\s*requires-repo\\s+(?<r>\\S+)").r] | first // "-"),
            (.value | del(.name, .namepath, .doc) | tojson),
            (.value | tojson),
            ([.value.body[][]? | strings | test("^\\s*@?#\\s*picker\\b")] | any),
            ([.value.parameters[]? | select(.default != null) | .name] | join(","))] | @tsv);
        split("\u0000") |
            (.[0] | fromjson? // {}) as $project |
            (.[1] | fromjson? // {}) as $global |
            (["project", "source", $project.source] | @tsv),
            (["global", "source", $global.source] | @tsv),
            (if ($project.source // "") == "" or $project.source != $global.source
             then $project | meta("project") else empty end),
            ($global | meta("global"))'
    dump_metadata() { printf '%s\0%s' "$pdump" "$gdump" | jq -Rsr --arg pick "$PICK_RECIPE" "$dump_meta" 2>/dev/null; }
    # Bash reads pipes byte by byte. A regular file lets it buffer each line.
    if make_fill_dir 2>/dev/null && dump_metadata > "$FILL_DIR/metadata.tsv"; then
        exec {metadata_fd}< "$FILL_DIR/metadata.tsv"
    else
        exec {metadata_fd}< <(dump_metadata)
    fi
    # tojson keeps tabs/newlines out of fields. IFS=tab merges adjacent tabs, so
    # the one empty-able field (defaults) stays last.
    while IFS=$'\t' read -r scope kind name req body json pick defaults; do
        if [ "$kind" = source ]; then
            recipe_source[$scope]=$name
            continue
        fi
        key="$scope|$name"
        if [ "$kind" = alias ]; then
            recipe_alias[$key]=1
            continue
        fi
        recipe_req[$key]=$req
        recipe_body[$key]=$body
        recipe_json[$key]=$json
        recipe_pick[$key]=$pick
        recipe_defaults[$key]=$defaults
    done <&"$metadata_fd"
    exec {metadata_fd}<&-
    if [ "$PICK_DIRECT" -eq 1 ] && [ -n "${recipe_req[$PICK_SCOPE|$PICK_RECIPE]:-}" ]; then
        printf -v "$PICK_SCOPE" '%s' "$PICK_RECIPE"
    fi

    # A dir without its own justfile resolves the project scope to ~/.justfile
    # itself — drop the whole project side up front rather than discovering
    # per-recipe that everything is a duplicate.
    psrc=${recipe_source[project]:-}
    [ -n "$psrc" ] && [ "$psrc" = "${recipe_source[global]:-}" ] && project=""
fi
[ "$PROFILE" -eq 0 ] || profile_stage jq

# Drop recipes that require an absent ~/repos/<name> (see drop_missing_repos).
drop_missing_repos project
drop_missing_repos global
[ "$PROFILE" -eq 0 ] || profile_stage filter

# Narrowed before the fills, so no other recipe's choosers start.
if [ -n "$PICK_SCOPE" ]; then
    picked=""
    split_listing "${!PICK_SCOPE}"
    for line in "${rows[@]}"; do
        [ "${line%%[[:space:]]*}" != "$PICK_RECIPE" ] || picked=$line
    done
    if [ -z "$picked" ]; then
        echo "No $PICK_SCOPE recipe $PICK_RECIPE"
        read -n1
        exit 1
    fi
    project="" global=""
    printf -v "$PICK_SCOPE" '%s' "$picked"
fi

prepare_fills project
prepare_fills global
start_fills
[ "$PROFILE" -eq 0 ] || profile_stage prepare

# A recipe identical in both scopes is listed once under global.
if [ -n "$global" ] && [ -n "$project" ]; then
    dupes=$(comm -12 \
        <(echo "$project" | awk '{print $1}' | sort) \
        <(echo "$global"  | awk '{print $1}' | sort))
    for name in $dupes; do
        if [ "$HAVE_JQ" -eq 1 ]; then
            [ -n "${recipe_json[project|$name]:-}" ] &&
                [ "${recipe_json[project|$name]}" = "${recipe_json[global|$name]:-}" ] || continue
        else
            [ "$(run_just project --show "$name" 2>/dev/null)" = "$(run_just global --show "$name" 2>/dev/null)" ] || continue
        fi
        project=$(echo "$project" | awk -v r="$name" '$1 != r')
    done
fi

if [ -n "$project" ]; then
    recipes="project  ${project//$'\n'/$'\n'project  }"
fi
if [ -n "$global" ]; then
    if [ -n "$recipes" ]; then
        recipes="$recipes"$'\n'
    fi
    recipes+="global   ${global//$'\n'/$'\n'global   }"
fi

if [ -z "$recipes" ] && [ "$PROFILE" -eq 0 ]; then
    echo "No recipes found (no justfile in current dir, no ~/.justfile)"
    read -n1
    exit 0
fi

# Align descriptions across scopes, counting ellipses as one column even in
# byte-oriented awk.
[ -n "$PICK_SCOPE" ] || recipes=$(printf '%s\n' "$recipes" | awk '
    { head = $0; desc[NR] = ""
      if (match(head, / +# /)) {
          desc[NR] = substr(head, RSTART + RLENGTH)
          head = substr(head, 1, RSTART - 1)
      }
      col[NR] = head
      gsub(/…/, ".", head)
      width[NR] = length(head)
      if (width[NR] > w) w = width[NR] }
    END { for (i = 1; i <= NR; i++)
              if (desc[i] != "") printf "%s%*s # %s\n", col[i], w - width[i], "", desc[i]
              else print col[i] }')

if [ -z "$PICK_SCOPE" ] && [ "${#fill_file[@]}" -ne 0 ] && make_fill_dir; then
    JUST_FILL_INDEX="$FILL_DIR/preview.tsv"
    for key in "${!fill_file[@]}"; do
        file=${fill_file[$key]}
        printf '%s\t%s\n' "$key" "${file##*/}"
    done > "$JUST_FILL_INDEX"
    export JUST_FILL_INDEX
fi

if [ "$PROFILE" -eq 1 ]; then
    profile_stage merge
    printf '%s\n' "${profile_stages[@]}"
    printf 'total: %d ms\n' "$profile_mark"
    if [ -n "$fill_pid" ]; then
        wait "$fill_pid"
        fill_pid=""
    fi
    for job in "${!fill_chooser[@]}"; do
        printf 'chooser %s %s (%d): %s ms\n' "${fill_scope[job]}" "${fill_chooser[job]}" \
            "${profile_shares[job]}" "$(< "$FILL_DIR/$job.ms")"
    done
    exit 0
fi

# fzf picker with preview. Ties break on match position, then on input order
# (alphabetical), never on line length: names are padded to one width, so length
# only compares doc comments, which would rank `target-mock` above `mock` for
# "mock" or flip `x`/`x-codex` from one pair to the next.
ASK_OPTIONAL=0
if [ -n "$PICK_SCOPE" ]; then
    source=$PICK_SCOPE recipe=$PICK_RECIPE
else
    selection=$(echo "$recipes" | fzf \
        --prompt "recipe> " \
        --header 'enter: run    ctrl-o: fill in optional args' \
        --expect=ctrl-o \
        --tiebreak=begin,index \
        --preview "\"$SCRIPT_DIR/just.sh\" --preview {1} {2}" \
        --preview-window=right:50%:wrap)

    # --expect puts the accepting key on a line of its own above the selection,
    # empty for a plain Enter.
    [ "$(head -1 <<< "$selection")" = ctrl-o ] && ASK_OPTIONAL=1
    selection=$(sed -n 2p <<< "$selection")
    [ -z "$selection" ] && exit 0

    source=$(echo "$selection" | awk '{print $1}')
    recipe=$(echo "$selection" | awk '{print $2}')
fi

if [ -n "$show_pid" ]; then
    wait "$show_pid"
    show=$(< "$FILL_DIR/show")
else
    show=$(run_just "$source" --show "$recipe" 2>/dev/null)
fi

if [ "$source" = global ]; then dump=${gdump:-}; else dump=${pdump:-}; fi
load_params "$recipe" "$dump" "$show"

# Ctrl-o runs this recipe's choosers again, so its fills finish first. Otherwise
# param_fill waits for each default as it is passed, and a chooser ahead of it
# opens meanwhile.
if [ "$ASK_OPTIONAL" -eq 1 ]; then
    defaults=${recipe_defaults[$source|$recipe]:-}
    for name in ${defaults//,/ }; do
        file=${fill_file[$source|_${recipe}-${name}]:-}
        [ -z "$file" ] || wait_for_fill "$file"
    done
    stop_fills
fi

ask_expression() {
    printf '%s [expression default]: ' "$1"
    read -r val
}

# omitted[i] marks an expression default nothing filled: just applies it, if the
# argument can be left out.
args=() omitted=()
for i in "${!param_names[@]}"; do
    name=${param_names[i]}
    kind=${param_kinds[i]}
    default=${param_defaults[i]}

    # A param the recipe gives a default is filled, not asked: the default
    # is the answer nearly every time, and a chooser for it is a popup with
    # one likely outcome. ctrl-o on the recipe is where the other answers
    # live — for an empty default, the recipe's own fallback decides. An
    # expression default nothing filled may still be asked for below.
    if [ "$kind" != required ] && [ "$ASK_OPTIONAL" -eq 0 ]; then
        param_fill "$source" "$recipe" "$name" "$default" || [ "$kind" = literal ] || omitted[i]=1
        args+=("$fill")
        continue
    fi

    # Check for chooser recipe: _recipe-param (provides fzf values). With
    # the dump maps, existence is a map lookup and the chooser's output
    # streams straight into fzf — the picker opens before slow probes
    # (docker/coder) finish. An empty-output chooser falls through to the
    # typed prompt: --exit-0 auto-closes the empty fzf, and the tee'd file
    # distinguishes "chooser produced nothing" from "user cancelled".
    chooser="_${recipe}-${name}"
    chooser_empty=0

    # A chooser marked `@# picker` owns its own interactive UI and prints the
    # chosen value; run it attached to the popup and take its stdout. Piping
    # it into fzf like a value list would make the user pick twice.
    if [ "$HAVE_JQ" -eq 1 ]; then
        is_pick=${recipe_pick[$source|$chooser]:-}
    else
        run_just "$source" --show "$chooser" 2>/dev/null | grep -qE '^\s*@?#\s*picker\b' && is_pick=true || is_pick=false
    fi
    if [ "$is_pick" = true ]; then
        val=$(run_just "$source" "$chooser" 2>/dev/null)
        [ -z "$val" ] && echo "aborted" && exit 0
        args+=("$val")
        continue
    fi

    if [ "$HAVE_JQ" -eq 1 ]; then
        chooser_def=${recipe_body[$source|$chooser]:-}
        if [ -n "$chooser_def" ]; then
            ctmp=$(mktemp)
            val=$(run_just "$source" "$chooser" 2>/dev/null | tee "$ctmp" | fzf --prompt "$name> " --exit-0)
            if [ -s "$ctmp" ]; then
                rm -f "$ctmp"
                [ -z "$val" ] && echo "aborted" && exit 0
                args+=("$val")
                continue
            fi
            rm -f "$ctmp"
            chooser_empty=1
        fi
    else
        chooser_output=$(run_just "$source" "$chooser" 2>/dev/null)
        if [ -n "$chooser_output" ]; then
            val=$(echo "$chooser_output" | fzf --prompt "$name> ")
            [ -z "$val" ] && echo "aborted" && exit 0
            args+=("$val")
            continue
        fi
        # Tell a present-but-empty chooser apart from no chooser at all:
        # only the former means "nothing eligible", the latter is free text.
        run_just "$source" --show "$chooser" >/dev/null 2>&1 && chooser_empty=1
    fi

    # A chooser lists what is eligible; empty means nothing is. Say so and
    # stop rather than dropping to the typed prompt below, which with no
    # candidate to offer just reads as the picker having broken.
    if [ "$chooser_empty" -eq 1 ]; then
        echo "$recipe: nothing to pick for '$name' — the list is empty"
        read -n1 -s -r
        exit 0
    fi

    # Prompt for value
    if [ "$kind" = expression ]; then
        ask_expression "$name"
        [ -n "$val" ] || omitted[i]=1
    elif [ -n "$default" ]; then
        printf "%s [%s]: " "$name" "$default"
        read -r val
        [ -z "$val" ] && val="$default"
    else
        printf "%s: " "$name"
        read -r val
        [ -z "$val" ] && echo "aborted" && exit 0
    fi
    args+=("$val")
done

# just fills defaults only from the end, so an argument can be left out when
# every later one ends at its own default, or is an expression left out too (both
# empty here). Any other is asked for.
omittable() {
    local j
    for ((j = $1 + 1; j < ${#args[@]}; j++)); do
        [ "${args[j]}" = "${param_defaults[j]}" ] || return 1
    done
}
for i in "${!args[@]}"; do
    [ -n "${omitted[i]:-}" ] || continue
    if omittable "$i"; then
        args=("${args[@]:0:i}")
        break
    fi
    ask_expression "${param_names[i]}"
    [ -z "$val" ] && echo "aborted" && exit 0
    args[i]=$val
    unset "omitted[$i]"
done
stop_fills

# Build the command string
cmd="just "
[ "$source" != global ] || cmd="just -g "
cmd+=$(lab_sq "$recipe")
for arg in "${args[@]}"; do
    cmd+=" $(lab_sq "$arg")"
done

# Check dispatch directives. Recognized as a `@#` body marker (silent no-op,
# leaving the doc-comment slot free for descriptions) or a legacy doc comment
# above the recipe — the `^[[:space:]]*@?#` anchor matches both forms. `\b`
# after `background` keeps it from matching `background_takeover`.
BACKGROUND=0
BACKGROUND_TAKEOVER=0
HOST_ONLY=0
if echo "$show" | grep -qE '^[[:space:]]*@?#[[:space:]]*background_takeover\b'; then
    BACKGROUND_TAKEOVER=1
elif echo "$show" | grep -qE '^[[:space:]]*@?#[[:space:]]*background\b'; then
    BACKGROUND=1
fi
# host_only: skip lab routing even if the caller pane is bound to a lab.
# For recipes whose body only makes sense on the laptop (e.g. opening a VNC
# window, port-forwarding, anything talking to the local Coder server).
if echo "$show" | grep -qE '^[[:space:]]*@?#[[:space:]]*host_only\b'; then
    HOST_ONLY=1
fi

# Clear TMUX so bare tmux commands reach the main (default) server,
# not the popup server we're running inside.
TMUX=

# inline: run right here in the popup, on the host, and close it. For a one-shot
# that only writes something, a dispatch split would just flash open and shut
# over the caller. A failure holds the popup so its output can be read. An
# inline recipe reads JUST_CALLER_PANE, not the tmux global, which outlives M-j
# and may name a stale pane.
if echo "$show" | grep -qE '^[[:space:]]*@?#[[:space:]]*inline\b'; then
    run_just "$source" "$recipe" "${args[@]}" && exit 0
    echo "[press any key to close]"
    read -n1
    exit 1
fi

# The direnv hook rides on PROMPT_COMMAND, which the non-interactive `$SHELL -c`
# behind a command-carrying pane never runs, so a backgrounded recipe
# would build with none of the worktree's .envrc (ccache base_dir, max_size).
# The send-keys paths need no such load: they type into an interactive pane that
# already sits in the target dir. Backend dispatch is lab-shell's own business.
DIRENV_LOAD='command -v direnv >/dev/null && eval "$(direnv export bash)"; '

host_pane_idle() {
    local cmd
    # The popup's FIFO wrapper can report bash even while Claude is attached.
    cmd=$(tmux display-message -t "$1" -p '#{?#{&&:#{@lab_hidden},#{@lab_claude}},,#{pane_current_command}}')
    [[ "$cmd" =~ ^(bash|zsh)$ ]] && ! pane_busy "$1"
}

# foreground_target <main> — print the idle pane a foreground recipe runs in: the
# caller if it is a child of main, else main's first idle child, else main.
# Prints nothing when all are busy.
foreground_target() {
    local main=$1 idle=host_pane_idle panes pid
    # On the host a lab pane's command is always docker or coder.
    [ -z "$LAB" ] || idle=lab_pane_idle
    if [ "$CALLER_PANE_ID" != "$main" ] && $idle "$CALLER_PANE_ID"; then
        printf '%s' "$CALLER_PANE_ID"
        return
    fi
    panes=$(tmux list-panes -t "$main" -F '#{pane_id}') || return
    for pid in $panes; do
        [ "$(tmux show-options -pvt "$pid" @just_caller 2>/dev/null)" = "$main" ] || continue
        if $idle "$pid"; then
            printf '%s' "$pid"
            return
        fi
    done
    ! $idle "$main" || printf '%s' "$main"
}

# Run $cmd in an interactive pane: an idle one of the caller's, else a new child.
foreground_dispatch() {
    local main target dir=$PWD
    # Docker sees the host path through its bind mount; coder uses /workspace.
    [ -z "$LAB" ] || dir=$(lab_backend_dir)
    # Children stay anchored to the pane they were first opened from. The tag
    # outlives that pane; once it is closed, the child is its own main pane.
    main=$(tmux show-options -pvt "$CALLER_PANE_ID" @just_caller 2>/dev/null)
    [ -n "$main" ] \
        && [ "$(tmux display-message -t "$main" -p '#{pane_id}' 2>/dev/null)" = "$main" ] \
        || main=$CALLER_PANE_ID

    target=$(foreground_target "$main")
    if [ -z "$target" ]; then
        local args=(-v -d -l "$SPLIT_SIZE" --caller "$main")
        if [ -n "$LAB" ]; then
            args+=(--lab "$LAB" --checkout "$LAB_CHECKOUT" --backend "$LAB_BACKEND"
                "$main" "lab-shell --interactive-after $LAB $(lab_sq "$cmd")")
        else
            args+=(-c "$PWD" "$main")
        fi
        # An empty -t would type into whichever pane is active.
        if ! target=$(pane_split "${args[@]}"); then
            tmux display-message -t "$CALLER_PANE_ID" "just: no room for a pane to run '$recipe' in"
            return 1
        fi
        [ -z "$LAB" ] || return 0
    fi
    tmux send-keys -t "$target" "cd $(lab_sq "$dir") && $cmd" Enter
}

# Dispatch to target pane if running inside tmux popup with caller context
if [ -n "$CALLER_PANE_ID" ]; then
    cmd="JUST_CALLER_PANE=$(lab_sq "$CALLER_PANE_ID") $cmd"
    # If the caller pane is bound to a containerized lab, route dispatch through
    # lab-shell so commands run inside the right container at the right cwd.
    # Global recipes always run on the host — by definition they're not project-local.
    # Recipes with `# host_only` also stay on the host regardless of caller binding.
    #
    # The gate is the BACKEND, not @lab being set: a host lab sets @lab too, and
    # its recipes belong in the caller pane, on the host, against its worktree —
    # which is where the popup's $PWD already points.
    LAB=""
    if [ "$source" != "global" ] && [ "$HOST_ONLY" -eq 0 ]; then
        LAB=$(tmux show-options -pvt "$CALLER_PANE_ID" @lab 2>/dev/null)
    fi
    if [ -n "$LAB" ]; then
        # "cannot resolve" and "host lab" are not the same answer. Falling back
        # to the host for both would run a build on the laptop, against the
        # popup's $PWD, with nothing to say it never entered the container — the
        # case a lab dropped from another pane leaves behind.
        if ! lab_resolve "$LAB" 2>/dev/null; then
            tmux display-message -t "$CALLER_PANE_ID" "just: pane is bound to '$LAB', which does not resolve — not dispatching"
            exit 1
        fi
        [ "${LAB_BACKEND:-}" = host ] && LAB=""
    fi

    if [[ $BACKGROUND -eq 1 || $BACKGROUND_TAKEOVER -eq 1 ]]; then
        DISPATCH_ANCHOR=$(pane_dispatch_anchor "$CALLER_PANE_ID")
    fi
    if [[ $BACKGROUND -eq 1 || $BACKGROUND_TAKEOVER -eq 1 ]] && [ -n "$LAB" ]; then
        # One arm for both markers: what separates them is takeover's willingness
        # to type into an idle caller, and a caller bound to a backend has no
        # host shell to type into.
        pane_dispatch "$DISPATCH_ANCHOR" "lab-shell $LAB $(lab_sq "$cmd")"
    elif [[ $BACKGROUND_TAKEOVER -eq 1 ]]; then
        # Background-takeover: send to caller pane if idle bash in single-pane window; else dispatch pane
        c_win_panes=$(tmux display-message -t "$CALLER_PANE_ID" -p '#{window_panes}')
        if [[ $c_win_panes -eq 1 ]] && host_pane_idle "$CALLER_PANE_ID"; then
            tmux send-keys -t "$CALLER_PANE_ID" "cd $(lab_sq "$PWD") && $cmd" Enter
        else
            pane_dispatch "$DISPATCH_ANCHOR" "cd $(lab_sq "$PWD") && $DIRENV_LOAD$cmd" "" "" "$PWD"
        fi
    elif [[ $BACKGROUND -eq 1 ]]; then
        pane_dispatch "$DISPATCH_ANCHOR" "cd $(lab_sq "$PWD") && $DIRENV_LOAD$cmd" "" "" "$PWD"
    else
        foreground_dispatch
    fi
else
    # No caller context (manual run): execute inline
    echo "--- just $recipe ${args[*]} ---"
    run_just "$source" "$recipe" "${args[@]}"
    echo ""
    echo "[press any key to close]"
    read -n1
fi
