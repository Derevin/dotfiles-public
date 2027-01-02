#!/usr/bin/env bash
# Keep a rolling record per tmux server in ${XDG_STATE_HOME:-$HOME/.local/state}/tmux-state.
# It holds the socket path, window layouts and names, the active window, pane
# tags and cwd, and Claude session IDs. Each pane's shell logs its commands under
# history/<server>/ there (see .bashrc). Replay skips dispatch panes. It types
# Claude resumes, @restore commands and lab attaches into shells in their saved
# dirs.
set -euo pipefail

if [[ ${1:-} == --help ]]; then
    echo "Record tmux windows and replay the latest usable record from another server."
    echo "Usage: tmux-state.sh snapshot | show | restore [--dry-run] [--after-update EPOCH]"
    exit 0
fi

action=${1:-}
[[ $# -gt 0 ]] && shift
epoch=
dry_run=0
while [[ $action == restore && $# -gt 0 ]]; do
    case $1 in
        --dry-run) dry_run=1; shift ;;
        --after-update)
            [[ ${2:-} =~ ^[0-9]+$ ]] || break
            epoch=$2; shift 2 ;;
        *) break ;;
    esac
done
if [[ $# -ne 0 || ! $action =~ ^(snapshot|show|restore|claude-start|claude-end)$ ]]; then
    echo "Usage: tmux-state.sh snapshot | show | restore [--dry-run] [--after-update EPOCH]" >&2
    exit 2
fi
if [[ -z ${TMUX:-} || ${TMUX%%,*} == */popup || ! -d /proc/self ]] ||
    ! command -v jq >/dev/null || ! command -v flock >/dev/null; then
    case $action in
        snapshot|claude-*) exit 0 ;;
        *) exit 3 ;;
    esac
fi

proc_stat() {
    local stat
    read -r stat < "/proc/$1/stat" || return 1
    read -ra proc_fields <<< "${stat##*) }"
}

uses_pane_tty() {
    local pid=$1 tty=$2 arg
    [[ -n $tty && $(readlink "/proc/$pid/fd/0") == "$tty" ]] || return 1
    while IFS= read -rd '' arg; do
        [[ $arg != -- ]] || break
        [[ $arg != -p && $arg != --print ]] || return 1
    done < "/proc/$pid/cmdline"
}

# Claude can run SessionStart before its registry file exists. A print-mode
# child also inherits TMUX_PANE, so verify stdin against the pane's tty.
hook_claude() {
    local pid=$PPID name tty kind
    tty=$(tmux display-message -p -t "$TMUX_PANE" '#{pane_tty}') || return 1
    [[ -n $tty ]] || return 1
    while (( pid > 1 )); do
        proc_stat "$pid" || return 1
        read -r name < "/proc/$pid/comm" || return 1
        if [[ $name == claude ]]; then
            uses_pane_tty "$pid" "$tty" || return 1
            kind=$(jq -r --arg start "${proc_fields[19]}" \
                'select((.procStart|tostring) == $start) | .kind // empty' \
                "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions/$pid.json" 2>/dev/null) || kind=
            [[ -z $kind || $kind == interactive ]] || return 1
            claude_pid=$pid
            claude_start=${proc_fields[19]}
            return 0
        fi
        pid=${proc_fields[1]}
    done
    return 1
}

case $action in
    claude-*)
        [[ -n ${TMUX_PANE:-} ]] && hook_claude || exit 0
        event=$(jq -ce 'select(.session_id | type == "string" and length > 0) |
            {id: .session_id, cwd}') || exit 0 ;;
esac

server_info=$(tmux display-message -p '#{pid} #{socket_path}') || exit 3
server_pid=${server_info%% *}
socket_path=${server_info#* }
caller_server=${TMUX%,*}
[[ ${caller_server##*,} == "$server_pid" ]] || exit 3
[[ $server_pid =~ ^[0-9]+$ ]] && proc_stat "$server_pid" || exit 3
server="$server_pid-${proc_fields[19]}"
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-state"
record="$state_dir/$server.json"

registry_sessions() {
    local file pid entry pane tty var socket label
    for file in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions/"*.json; do
        pid=${file##*/}
        pid=${pid%.json}
        [[ $pid =~ ^[0-9]+$ && -r /proc/$pid/stat ]] || continue
        proc_stat "$pid" 2>/dev/null || continue
        entry=$(jq -ce --arg pid "$pid" --arg start "${proc_fields[19]}" '
            select(.kind == "interactive" and (.pid | tostring) == $pid and (.procStart | tostring) == $start) |
            select((.sessionId | type) == "string" and (.cwd | type) == "string") |
            (.tmux | capture(":@[0-9]+\\.(?<pane>%[0-9]+)$").pane) as $pane |
            {key: $pane, value: {id: .sessionId, cwd, pid, start: $start}}
        ' "$file" 2>/dev/null) || continue
        pane=$(jq -r '.key' <<< "$entry")
        tty=$(tmux display-message -p -t "$pane" '#{pane_tty}' 2>/dev/null) || continue
        uses_pane_tty "$pid" "$tty" || continue
        socket=
        label=
        while IFS= read -rd '' var; do
            case $var in
                TMUX=*) socket=${var#TMUX=} ;;
                CLAUDE_LABEL=*) label=${var#CLAUDE_LABEL=} ;;
            esac
        done < "/proc/$pid/environ" 2>/dev/null
        [[ ${socket%,*} == "$caller_server" ]] || continue
        jq -c --arg label "$label" '.value.label = $label' <<< "$entry"
    done | jq -sc 'from_entries'
}

read_sessions() {
    if [[ -f $record ]]; then
        sessions=$(jq -c '
            [.windows[].panes[] | select(.claude) | {key: .id, value: .claude}] | from_entries
        ' "$record")
    else
        # A server can already have live Claudes when its hooks are installed.
        sessions=$(registry_sessions)
    fi
}

pane_tags() {
    local pane=$1 options key value
    options=$(tmux show-options -p -t "$pane") || return 1
    while read -r key _; do
        [[ $key == @* ]] || continue
        value=$(tmux show-options -pv -t "$pane" "$key") || return 1
        jq -cn --arg key "$key" --arg value "$value" '{$key: $value}'
    done <<< "$options" | jq -sc 'add // {}'
}

snapshot() {
    local table row w_id fixed focus layout name p_id remain cwd tags tmp panes_json
    local hidden lab checkout
    local -A panes_by_window=() seen_panes=()
    local windows_json=()

    # The focus rank is the session's last use, then a digit: 2 for its active
    # window, 1 for the one before. The active window can be missing from the
    # record, as go's sync window is.
    table=$(tmux list-windows -a -F 'w #{?@lab_hidden,1,0} #{window_id} #{automatic-rename} #{session_activity}#{?window_active,2,#{window_last_flag}} #{window_layout} #{?@lab_window,#{@lab_window},-} #{window_name}' \
        \; list-panes -a -F 'p #{window_id} #{pane_id} #{remain-on-exit} #{pane_current_path}') || return 1
    [[ $table == 'w 0 '* || $table == *$'\nw 0 '* ]] || return 0
    while IFS= read -r row; do
        [[ $row == p\ * ]] || continue
        read -r _ w_id p_id remain _ <<< "$row"
        [[ -z ${seen_panes[$p_id]:-} ]] || continue
        seen_panes[$p_id]=1
        cwd=${row#*" $p_id $remain "}
        tags=$(pane_tags "$p_id") || return 1
        panes_by_window[$w_id]+=$(jq -cn --arg id "$p_id" --arg cwd "$cwd" \
            --arg remain "$remain" --argjson tags "$tags" --argjson sessions "$sessions" '
            ($remain == "failed") as $skip |
            (($tags["@lab"] // "") != "") as $lab |
            {id: $id, cwd: $cwd, $skip, tags: $tags,
                claude: (if $skip or $lab then null else $sessions[$id] end)}
        ') || return 1
    done <<< "$table"

    while IFS= read -r row; do
        [[ $row == w\ * ]] || continue
        read -r _ hidden w_id fixed focus layout lab name <<< "$row"
        name=${row#*" $layout $lab "}
        panes_json=${panes_by_window[$w_id]:-}
        [[ -n $panes_json ]] || continue
        unset 'panes_by_window[$w_id]'
        checkout=
        if [[ $lab != - ]]; then
            checkout=$(tmux show-options -wqvt "$w_id" @lab_window_checkout) || return 1
        fi
        if [[ $hidden == 1 ]]; then focus=0; fi
        # select-layout assigns the new panes to the old layout's leaves in
        # traversal order. list-panes can differ after a split-before or swap.
        windows_json+=("$(jq -sc --arg name "$name" --arg fixed "$fixed" --argjson focus "$focus" --arg layout "$layout" \
            --arg hidden "$hidden" --arg lab "$lab" --arg checkout "$checkout" '
            INDEX(.id) as $panes |
            [$layout | scan("[0-9]+x[0-9]+,[0-9]+,[0-9]+,([0-9]+)")[0] | $panes["%" + .]] as $ordered |
            select(($ordered | length) == length and all($ordered[]; . != null)) |
            select(any($ordered[]; .skip | not)) |
            {name: $name, fixed: ($fixed == "0"), $focus, $layout, panes: $ordered, hidden: ($hidden == "1")} |
            if $lab == "-" then . else . + {$lab, $checkout} end
        ' <<< "$panes_json")") || return 1
    done <<< "$table"

    tmp=$(mktemp "$state_dir/.record.XXXXXX") || return 1
    if ! printf '%s\n' "${windows_json[@]}" | jq -sc --arg server "$server" --arg socket_path "$socket_path" \
        '(map(.focus | select(. % 10 > 0)) | max) as $top |
        {$server, $socket_path, windows: map(.active = (.focus == $top) | del(.focus))}' > "$tmp" || ! mv -f -- "$tmp" "$record"; then
        rm -f -- "$tmp"
        return 1
    fi

    ls -t -- "$state_dir/"*.json | tail -n +31 | while IFS= read -r old; do
        rm -f -- "$old"
        old=${old##*/}
        rm -rf -- "$state_dir/history/${old%.json}"
    done
}

previous() {
    local old
    [[ -d $state_dir ]] || return 3
    while IFS= read -r old; do
        [[ $old != "$record" ]] || continue
        if plan=$(jq -ce --arg server "$server" --arg socket_path "$socket_path" \
            'select(.server != $server and .socket_path == $socket_path and (.windows | length > 0))' "$old" 2>/dev/null); then
            return 0
        fi
    done < <(ls -t -- "$state_dir/"*.json 2>/dev/null)
    return 3
}

show_plan() {
    jq -r '.windows[] |
        select((.hidden and .lab != null and
            all(.panes[]; .skip or .tags["@lab_claude"] == "1")) | not) |
        (if .fixed then .name else "\(.name) (auto name)" end),
        (.panes[] | select(.skip | not) |
            if (.tags["@lab"] // "") != "" then "  \(.cwd)  lab \(.tags["@lab"])"
            elif .claude then "  \(.claude.cwd)  claude --resume \(.claude.id)"
            elif .tags["@restore"] then "  \(.cwd)  \(.tags["@restore"])"
            else "  \(.cwd)" end)' <<< "$plan"
}

restore() {
    local window pane path result w_id p_id old_id tag value cmd row lab gate current active=
    local hidden lab_window checkout layout name session claude
    local args=() pending=() panes=() skipped=()
    local -A pane_map=() launches=()
    local target script_dir history
    history="$state_dir/history/$(jq -r '.server' <<< "$plan")" || return 1
    target=$(tmux display-message -t "${TMUX_PANE:-}" -p '#{session_id}') || return 1
    [[ -n $target ]] || return 1
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    source "$script_dir/lab-view-lib.sh" || return 1

    while IFS= read -r window; do
        hidden=$(jq -r '.hidden // false' <<< "$window")
        lab_window=$(jq -r '.lab // empty' <<< "$window")
        checkout=$(jq -r '.checkout // empty' <<< "$window")
        layout=$(jq -r '.layout' <<< "$window")
        # An untagged one was opened from inside a popup, and closing the popup
        # would have made it ordinary.
        [[ -n $lab_window ]] || hidden=false
        if [[ $hidden == true ]]; then
            jq -e 'any(.panes[]; (.skip or (.tags["@lab_claude"] == "1")) | not)' <<< "$window" >/dev/null || continue
        fi
        mapfile -t panes < <(jq -c '.panes[]' <<< "$window")
        skipped=()
        p_id=
        for pane in "${panes[@]}"; do
            path=$(jq -r 'if .skip then "" else (.claude.cwd // .cwd) end' <<< "$pane")
            if [[ ! -d $path ]]; then
                if [[ -n $path ]]; then
                    printf 'tmux-state: missing directory %s; opening a shell in %s\n' "$path" "$HOME" >&2
                fi
                path=$HOME
                pane=$(jq -c 'del(.claude, .tags["@restore"])' <<< "$pane")
            fi
            old_id=$(jq -r '.id' <<< "$pane")
            if [[ -z $p_id ]]; then
                name=$(jq -r '.name' <<< "$window")
                if [[ $hidden == true ]]; then
                    session=$(lab_hidden_session "$path" -n "${name/%;/\\;}" \
                        -e "TMUX_PANE_HISTORY=$history/$old_id") || return 1
                    hidden_created+=("$session")
                    result=$(tmux display-message -pt "$session:" '#{window_id} #{pane_id}') || return 1
                else
                    args=(new-window -d -t "$target:" -c "${path//#/##}" -e "TMUX_PANE_HISTORY=$history/$old_id" -P -F '#{window_id} #{pane_id}')
                    if [[ $(jq -r '.fixed' <<< "$window") == true ]]; then
                        args+=(-n "${name/%;/\\;}")
                    fi
                    result=$(tmux "${args[@]}") || return 1
                fi
                read -r w_id p_id <<< "$result"
                if [[ $hidden != true ]]; then
                    created+=("$w_id")
                    [[ $(jq -r '.active' <<< "$window") != true ]] || active=$w_id
                fi
                if [[ -n $lab_window ]]; then
                    lab_tag_window "$w_id" "$lab_window" "$checkout" || return 1
                fi
                if [[ $(jq -r '.fixed' <<< "$window") == true ]]; then
                    tmux set-option -w -t "$w_id" automatic-rename off || return 1
                else
                    tmux set-option -w -t "$w_id" automatic-rename on || return 1
                fi
            else
                args=(-d -t "$p_id" -c "${path//#/##}" -e "TMUX_PANE_HISTORY=$history/$old_id" -P -F '#{pane_id}')
                if ! result=$(tmux split-window "${args[@]}" 2>/dev/null); then
                    tmux select-layout -t "$w_id" tiled || return 1
                    result=$(tmux split-window "${args[@]}" 2>/dev/null) ||
                        result=$(tmux split-window -h "${args[@]}") || return 1
                fi
                p_id=$result
            fi
            if [[ $(jq -r '.skip' <<< "$pane") == true ]]; then
                skipped+=("$p_id")
            else
                pane_map[$old_id]=$p_id
                pending+=("$(jq -c --arg new "$p_id" --arg lab_window "$lab_window" --argjson hidden "$hidden" \
                    '. + {$new, $lab_window, $hidden}' <<< "$pane")")
            fi
        done
        if (( ${#panes[@]} > 1 )); then
            tmux select-layout -t "$w_id" "$layout" || return 1
        fi
        # Let tmux redistribute the space left by the omitted layout slots.
        for p_id in "${skipped[@]}"; do
            tmux kill-pane -t "$p_id" || return 1
        done
    done < <(jq -c '.windows[]' <<< "$plan")

    # Go's sync window closes itself, and tmux then shows the last window, or the
    # highest-numbered one if there is none. Visit the active window so it is last.
    if [[ -n $active ]]; then
        current=$(tmux display-message -t "$target:" -p '#{window_id}') || return 1
        tmux select-window -t "$active" \; select-window -t "$current" || return 1
    fi

    for pane in "${pending[@]}"; do
        p_id=$(jq -r '.new' <<< "$pane")
        claude=$(jq -r '.tags["@lab_claude"] == "1"' <<< "$pane")
        if [[ $claude == true && $(jq -r '.hidden' <<< "$pane") == true ]]; then
            lab=$(jq -r '.tags["@lab"]' <<< "$pane")
            checkout=$(jq -r '.tags["@lab_checkout"]' <<< "$pane")
            value=$(jq -r '.tags["@backend"]' <<< "$pane")
            lab_tag_claude_pane "$p_id" "$lab" "$checkout" "$value" || return 1
            path=$(tmux display-message -pt "$p_id" '#{pane_start_path}') || return 1
            tmux respawn-pane -k -t "$p_id" -c "${path//#/##}" 'exec sleep infinity' || return 1
        fi
        while IFS= read -r row; do
            tag=$(jq -r '.key' <<< "$row")
            value=$(jq -r '.value' <<< "$row")
            # A failed attach must not leave a plain shell claiming the lab.
            [[ $tag != @lab && $tag != @lab_checkout && $tag != @backend ]] || continue
            if [[ $tag == @just_caller ]]; then
                value=${pane_map[${value:-missing}]:-}
                [[ -n $value ]] || continue
            fi
            tmux set-option -pt "$p_id" "$tag" "${value/%;/\\;}" || return 1
        done < <(jq -c '.tags | to_entries[]' <<< "$pane")
        if [[ $claude == true && $(jq -r '.hidden' <<< "$pane") == true ]]; then
            continue
        fi
        gate="claude-update.sh --wait-host $epoch &&"
        if lab=$(jq -er '.tags["@lab"] // empty' <<< "$pane"); then
            # Sync updates Claude inside the labs too, so wait for all of it,
            # whatever its outcome.
            gate="sync.sh --wait $epoch;"
            if [[ $claude == false && -n $(jq -r '.lab_window' <<< "$pane") ]]; then
                cmd="lab-shell $(lab_sq "$lab")"
                if [[ $(lab_backend "$lab") == host ]]; then
                    path=$(tmux display-message -pt "$p_id" '#{pane_start_path}') || return 1
                    cmd+=" $(lab_sq "cd -- $(lab_sq "$path") && exec bash -l")"
                fi
            else
                cmd="lab-attach.sh --pane $p_id $(printf %q "$lab") --continue"
            fi
            if value=$(jq -er '.tags["@lab_checkout"] // empty' <<< "$pane"); then
                if [[ $cmd == lab-shell\ * ]]; then
                    cmd="project=\$(cd -- $(printf %q "$value") && find-project.sh) && LAB_PROJECT_OVERRIDE=\$project $cmd"
                else
                    cmd="cd -- $(printf %q "$value") && project=\$(find-project.sh) && LAB_PROJECT_OVERRIDE=\$project $cmd"
                fi
            fi
        elif value=$(jq -ce '.claude | select(.) | del(.pid, .start)' <<< "$pane"); then
            sessions=$(jq -c --arg pane "$p_id" --argjson claude "$value" '.[$pane] = $claude' <<< "$sessions") || return 1
            cmd=$(lab_claude_cmd --recorded-effort "$(jq -r '.label' <<< "$value")" --resume "$(jq -r '.id' <<< "$value")") || return 1
        else
            cmd=$(jq -r '.tags["@restore"] // empty' <<< "$pane")
        fi
        [[ -z $cmd ]] || launches[$p_id]=${epoch:+$gate }$cmd
    done

    snapshot || return 1
    for p_id in "${!launches[@]}"; do
        cmd=${launches[$p_id]}
        tmux send-keys -t "$p_id" -l -- "${cmd/%;/\\;}" \; send-keys -t "$p_id" Enter
    done
    return 0
}

if [[ $action == show || ( $action == restore && $dry_run == 1 ) ]]; then
    previous || exit $?
    show_plan
    exit 0
fi

umask 077
mkdir -p "$state_dir"
pending_snapshot=
if [[ $action == snapshot && ${TMUX_STATE_COALESCE:-} == 1 ]]; then
    # Reserve one waiter per server using its proc directory. Release the slot
    # once the writer lock is ours so a change during capture can queue again.
    exec {pending_snapshot}<"/proc/$server_pid"
    flock -n "$pending_snapshot" || exit 0
fi
exec 9>"$state_dir/.lock"
flock 9
if [[ -n $pending_snapshot ]]; then
    exec {pending_snapshot}<&-
fi
read_sessions
case $action in
    restore)
        previous || exit $?
        created=()
        hidden_created=()
        if ! restore; then
            for session_id in "${hidden_created[@]}"; do
                tmux kill-session -t "$session_id" 2>/dev/null || true
            done
            for window_id in "${created[@]}"; do
                tmux kill-window -t "$window_id" 2>/dev/null || true
            done
            exit 1
        fi ;;
    claude-start|claude-end)
        sessions=$(jq -c --arg pane "$TMUX_PANE" --arg label "${CLAUDE_LABEL:-}" \
            --argjson event "$event" --argjson pid "$claude_pid" --arg start "$claude_start" \
            --arg action "$action" '
            if $action == "claude-start" then
                .[$pane] = ($event + {$label, $pid, $start})
            elif .[$pane].id == $event.id and .[$pane].pid == $pid and .[$pane].start == $start then
                del(.[$pane])
            else . end
        ' <<< "$sessions")
        snapshot ;;
    snapshot) snapshot ;;
esac
