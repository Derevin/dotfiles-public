#!/usr/bin/env bash
# Claude Code PreToolUse hook holding the Bash rules a settings deny rule can't
# express: no Local CI bypass, no recursive rm outside /tmp, no malformed commit
# title, no task file moved by hand. Also guards edits of gate files.
#
# Bash: denies a command that skips git or prek hooks (`--no-verify`,
# `git commit -n`, a core.hooksPath override, SKIP=/PREK_SKIP=). A flag inside
# quotes or a heredoc body (commit message, grep pattern) passes.
# Also denies a recursive rm of an absolute, ~ or $HOME path unless it names
# something inside /tmp. A settings deny rule can't make that exception. Other
# variables can't be resolved here, so `rm -rf "$D"` passes.
# Also denies a `git commit -m` whose title is over 50 characters or starts with a
# lowercase letter, and an `mv` or `git mv` into or out of a task status directory.
# A title it can't know in full (a variable, `-F`, an editor) passes.
# Edit/Write: asks the user before an existing gate file changes; creating one
# (bootstrapping Local CI) passes.
#
# Cheap insurance, not a security boundary: anything it can't read (no jq, bad
# payload, a command it can't tokenise) is allowed. `gate-scan.sh` covers what
# it can't see: Bash-side and Codex edits.
set -uo pipefail

# Gate files, matched on the path's tail in any directory. gate-scan.sh reads
# this list through --gate-files.
GATE_FILES=(
    .pre-commit-config.yaml
    clippy.toml
    .clippy.toml
    rustfmt.toml
    .rustfmt.toml
    .cargo/mutants.toml
    .clang-tidy
)

case ${1:-} in
    --help | -h)
        echo "PreToolUse hook: deny Bash that skips git/prek hooks or recursively removes outside /tmp, breaks the commit title format or moves task files by hand; ask before editing a gate file."
        echo "Usage: gate-guard.sh < hook-input.json | gate-guard.sh --gate-files"
        exit 0
        ;;
    --gate-files)
        printf '%s\n' "${GATE_FILES[@]}"
        exit 0
        ;;
esac

command -v jq >/dev/null || exit 0
# Byte-wise indexing keeps the tokeniser linear per character; jq still sees UTF-8.
LC_ALL=C
payload=$(cat) || exit 0
tool=$(jq -r '.tool_name // empty' <<< "$payload" 2>/dev/null) || exit 0

FIX='fix the code instead; if the gate itself is wrong, say so in your return.'

decide() {
    jq -nc --arg d "$1" --arg r "$2" \
        '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $d, permissionDecisionReason: $r}}'
}

is_gate_file() {
    local entry
    for entry in "${GATE_FILES[@]}"; do
        [[ $1 == "$entry" || $1 == */"$entry" ]] && return 0
    done
    return 1
}

guard_edit() {
    local path cwd
    path=$(jq -r '.tool_input.file_path // empty' <<< "$payload") || return 0
    [[ -n $path ]] || return 0
    if [[ $OSTYPE == msys* ]] && command -v cygpath >/dev/null; then
        path=$(cygpath -u -- "$path")
    fi
    if [[ $path != /* ]]; then
        cwd=$(jq -r '.cwd // empty' <<< "$payload")
        [[ -n $cwd ]] || return 0
        path="$cwd/$path"
    fi
    is_gate_file "$path" || return 0
    [[ -e $path ]] || return 0
    decide ask "\`$path\` is a gate file. Approve only when the task is to change the gate; otherwise reject — the fix belongs in the code."
}

# --- Bash: a small shell tokeniser -------------------------------------------
#
# parse <text> <start> <closer> splits text into simple commands and hands each
# to check_command as three arrays: WORDS (values, quotes removed), QUOTED
# (index in the value where quoting began, -1 for a fully unquoted word) and DOCS
# ("x" plus the heredoc's first line where the word's first `$(…)` is a lone `cat`
# of a heredoc, the last if it has several, else empty).
# Command substitutions are parsed recursively; closer is the character that
# ends one (")" or "`"), empty at the top. Sets POS past the closer. Returns 1
# on anything it can't tokenise: an unbalanced quote or substitution, an
# unterminated heredoc.

REASONS=()
RM_OUTSIDE=()
# Whole messages, for rules the "fix the code" advice doesn't fit.
MESSAGES=()
POS=0
CLOSE=-1
SUB_DOC=''
# Runs of characters with no meaning to the tokeniser, unquoted and inside "…".
PLAIN_RUN='^[^ '$'\t\n'\''"\$`;&|()<>]+'
DQ_RUN='^[^"\$`]+'
shopt -s extglob

add_reason() {
    local r
    for r in "${REASONS[@]}"; do [[ $r == "$1" ]] && return; done
    REASONS+=("$1")
}

add_message() {
    local m
    for m in "${MESSAGES[@]}"; do [[ $m == "$1" ]] && return; done
    MESSAGES+=("$1")
}

# find_close <text> <i> <open> <close>: sets CLOSE to the index of the close
# matching the open just before i, counting nesting, else -1. A global, not
# stdout: a $(…) fork per expansion adds up on every Bash call.
find_close() {
    local s=$1 i=$2 depth=1 c
    while (( i < ${#s} )); do
        c=${s:i:1}
        if [[ $c == "$3" ]]; then
            ((depth++))
        elif [[ $c == "$4" ]]; then
            ((--depth)) || { CLOSE=$i; return; }
        fi
        ((i++))
    done
    CLOSE=-1
}

# ansi_decode <text>: sets DECODED to the inside of a $'…' string. A numeric escape
# becomes a `$`, the sign of a value not known here.
DECODED=''
ansi_decode() {
    DECODED=$1
    [[ $1 == *'\'* ]] || return 0
    DECODED=${DECODED//'\\'/$'\x01'}
    DECODED=${DECODED//"\\'"/"'"}
    DECODED=${DECODED//'\"'/'"'}
    DECODED=${DECODED//'\n'/$'\n'}
    DECODED=${DECODED//'\t'/$'\t'}
    DECODED=${DECODED//\\[uUxc0-7]/'$'}
    DECODED=${DECODED//$'\x01'/'\'}
}

parse() {
    local s=$1 i=$2 closer=$3 n=${#1}
    local -a words=() quoted=() heredocs=()
    local -a docs=()
    local word='' first_q=-1 inword=0 redir=0 heredoc_next=0 c d k depth=0 head tail
    local word_doc='' body='' bodies=0 cmds=0 lone_cat=1

    end_word() {
        if (( inword )); then
            if (( heredoc_next )); then
                # An unquoted delimiter leaves expansions in the body live.
                (( first_q >= 0 )) || ((heredoc_next += 2))
                heredocs+=("$heredoc_next:$word")
                heredoc_next=0
            elif (( redir )); then
                redir=0
            else
                words+=("$word")
                quoted+=("$first_q")
                docs+=("$word_doc")
            fi
        fi
        word='' first_q=-1 inword=0 word_doc=''
    }
    end_cmd() {
        end_word
        if (( ${#words[@]} )); then
            local -a WORDS=("${words[@]}") QUOTED=("${quoted[@]}") DOCS=("${docs[@]}")
            ((cmds++))
            [[ ${#words[@]} == 1 && ${words[0]} == cat ]] || lone_cat=0
            check_command
        fi
        words=() quoted=() docs=()
    }
    mark_quoted() { (( first_q >= 0 )) || first_q=${#word}; inword=1; }
    # Dollar forms at i ($(, $((, ${, $'): consume, append to word. Returns 1 on error.
    dollar() {
        local next=${s:i+1:1} end
        case $next in
            '(')
                if [[ ${s:i+2:1} == '(' ]]; then
                    find_close "$s" $((i + 2)) '(' ')'; end=$CLOSE
                    (( end >= 0 )) || return 1
                    word+=${s:i:end-i+1}; i=$((end + 1))
                else
                    parse "$s" $((i + 2)) ')' || return 1
                    [[ $word == *'$(…)'* ]] || word_doc=$SUB_DOC
                    word+='$(…)'; i=$POS
                fi
                ;;
            '{')
                find_close "$s" $((i + 2)) '{' '}'; end=$CLOSE
                (( end >= 0 )) || return 1
                word+=${s:i:end-i+1}; i=$((end + 1))
                ;;
            *) word+='$'; ((i++)) ;;
        esac
        inword=1
    }

    # Sets body to the first non-blank line of the heredoc body in head. Kinds 2
    # and 4 are `<<-`; 3 and 4 have an unquoted delimiter.
    first_body_line() {
        body=$head
        [[ $body =~ ^[[:space:]]+ ]] && body=${body:${#BASH_REMATCH[0]}}
        body=${body%%$'\n'*}
        if (( $1 > 2 )); then
            body=${body//\\[\$\`\\]/_}
            [[ $body != *'`'* ]] || body='`…`'
        fi
    }

    while (( i < n )); do
        c=${s:i:1}
        case $c in
            ' ' | $'\t')
                end_word; ((i++)) ;;
            $'\n')
                end_cmd; ((i++))
                # Heredoc bodies start on the next line; skip each to its delimiter line.
                # Whole-string searches, not a per-character walk: a body can be large.
                for d in "${heredocs[@]}"; do
                    tail=$'\n'${s:i}$'\n'
                    if (( ${d%%:*} % 2 == 0 )); then
                        head=${tail%%$'\n'*($'\t')"${d#*:}"$'\n'*}
                    else
                        head=${tail%%$'\n'"${d#*:}"$'\n'*}
                    fi
                    (( ${#head} < ${#tail} )) || return 1
                    ((bodies++))
                    first_body_line "${d%%:*}"
                    tail=${tail:${#head}+1}
                    tail=${tail%%$'\n'*}
                    i=$((i + ${#head} + ${#tail} + 1))
                done
                heredocs=()
                ;;
            "'")
                tail=${s:i+1}
                head=${tail%%"'"*}
                (( ${#head} < ${#tail} )) || return 1
                mark_quoted; word+=$head; i=$((i + ${#head} + 2))
                ;;
            '"')
                mark_quoted; ((i++))
                while :; do
                    (( i < n )) || return 1
                    c=${s:i:1}
                    case $c in
                        '"') ((i++)); break ;;
                        '\') word+=${s:i+1:1}; i=$((i + 2)) ;;
                        '$') dollar || return 1 ;;
                        '`') parse "$s" $((i + 1)) '`' || return 1; word+='`…`'; i=$POS ;;
                        *)
                            [[ ${s:i:256} =~ $DQ_RUN ]]
                            word+=${BASH_REMATCH[0]}; i=$((i + ${#BASH_REMATCH[0]}))
                            ;;
                    esac
                done
                ;;
            '\')
                if [[ ${s:i+1:1} == $'\n' ]]; then
                    i=$((i + 2))
                else
                    mark_quoted; word+=${s:i+1:1}; i=$((i + 2))
                fi
                ;;
            '$')
                if [[ ${s:i+1:1} == "'" ]]; then
                    k=$((i + 2))
                    while (( k < n )) && [[ ${s:k:1} != "'" ]]; do
                        [[ ${s:k:1} == '\' ]] && ((k++))
                        ((k++))
                    done
                    (( k < n )) || return 1
                    mark_quoted
                    ansi_decode "${s:i+2:k-i-2}"
                    word+=$DECODED; i=$((k + 1))
                else
                    dollar || return 1
                fi
                ;;
            '`')
                if [[ $closer == '`' ]]; then
                    end_cmd; POS=$((i + 1)); return 0
                fi
                parse "$s" $((i + 1)) '`' || return 1
                word+='`…`'; inword=1; i=$POS
                ;;
            '#')
                if (( inword )); then
                    word+=$c; ((i++))
                else
                    tail=${s:i}
                    head=${tail%%$'\n'*}
                    i=$((i + ${#head}))
                fi
                ;;
            ';' | '&' | '|')
                if [[ $c == '&' && ${s:i+1:1} == '>' ]]; then
                    end_word; redir=1 lone_cat=0; i=$((i + 2))
                    [[ ${s:i:1} == '>' ]] && ((i++))
                else
                    end_cmd; ((i++))
                    [[ ${s:i:1} == [\;\&\|] ]] && ((i++))
                fi
                ;;
            '(')
                end_cmd; ((depth++)); ((i++)) ;;
            ')')
                if (( depth )); then
                    end_cmd; ((depth--)); ((i++))
                elif [[ $closer == ')' ]]; then
                    end_cmd; POS=$((i + 1)); SUB_DOC=''
                    (( lone_cat && cmds == 1 && bodies )) && SUB_DOC="x$body"
                    return 0
                else
                    end_cmd; ((i++))
                fi
                ;;
            '<' | '>')
                # A digits-only word right before the operator is its fd.
                [[ $word =~ ^[0-9]+$ && $first_q == -1 ]] && word='' inword=0
                end_word
                [[ ${s:i:2} == '<<' && ${s:i:3} != '<<<' ]] || lone_cat=0
                if [[ ${s:i+1:1} == '(' ]]; then
                    parse "$s" $((i + 2)) ')' || return 1
                    i=$POS
                    redir=0
                elif [[ ${s:i:3} == '<<<' ]]; then
                    redir=1; i=$((i + 3))
                elif [[ ${s:i:2} == '<<' ]]; then
                    if [[ ${s:i+2:1} == '-' ]]; then heredoc_next=2; i=$((i + 3)); else heredoc_next=1; i=$((i + 2)); fi
                else
                    redir=1; ((i++))
                    [[ ${s:i:1} == [\<\>\&\|] ]] && ((i++))
                fi
                ;;
            *)
                if [[ ${s:i:256} =~ $PLAIN_RUN ]]; then
                    word+=${BASH_REMATCH[0]}; i=$((i + ${#BASH_REMATCH[0]}))
                else
                    word+=$c; ((i++))
                fi
                inword=1
                ;;
        esac
    done
    [[ -z $closer ]] || return 1
    end_cmd
    (( heredoc_next == 0 && ${#heredocs[@]} == 0 ))
}

# parse_nested <text>: a string a command runs as shell code (bash -c, eval).
# Untokenisable is allowed, like the top level.
parse_nested() {
    local -a saved=("${REASONS[@]}") saved_rm=("${RM_OUTSIDE[@]}") saved_messages=("${MESSAGES[@]}")
    parse "$1" 0 '' \
        || { REASONS=("${saved[@]}"); RM_OUTSIDE=("${saved_rm[@]}"); MESSAGES=("${saved_messages[@]}"); }
}

unquoted() { [[ ${QUOTED[$1]} == -1 ]]; }

is_skip_assignment() {
    [[ $1 =~ ^(PREK_)?SKIP= ]] && { [[ $2 == -1 ]] || (( $2 >= ${#BASH_REMATCH[0]} )); }
}

check_hooks_path_key() {
    local key=${1%%=*}
    [[ ${key,,} == core.hookspath ]] && add_reason 'overriding core.hooksPath redirects the repo'"'"'s git hooks'
}

check_command() {
    local i=0 n=${#WORDS[@]} v k
    while (( i < n )); do
        v=${WORDS[i]}
        if is_skip_assignment "$v" "${QUOTED[i]}"; then
            add_reason "\`${v%%=*}=\` makes prek skip hooks"
            ((i++)); continue
        fi
        if [[ $v =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            ((i++)); continue
        fi
        # Before the quoting check: `\rm` skips an alias, not the removal.
        if [[ $v == rm || $v == */rm ]]; then
            check_rm $((i + 1))
            return 0
        fi
        if [[ $v == mv || $v == */mv ]]; then
            check_move $((i + 1)) ''
            return 0
        fi
        unquoted "$i" || return 0
        case $v in
            cd | pushd | popd) CD_SEEN=1; return 0 ;;
            '{' | '!' | if | then | else | elif | do | while | until | command | exec | nohup | builtin)
                ((i++)) ;;
            time)
                ((i++))
                [[ ${WORDS[i]:-} == -p ]] && ((i++))
                ;;
            env)
                ((i++))
                while (( i < n )) && [[ ${WORDS[i]} == -* ]]; do
                    [[ ${WORDS[i]} == -[uCS] ]] && ((i++))
                    ((i++))
                done
                ;;
            timeout | nice | stdbuf)
                ((i++))
                while (( i < n )) && [[ ${WORDS[i]} == -* ]]; do
                    [[ ${WORDS[i]} == -[ksnioe] ]] && ((i++))
                    ((i++))
                done
                [[ $v == timeout ]] && ((i++))
                ;;
            sudo | */sudo)
                ((i++))
                while (( i < n )); do
                    v=${WORDS[i]}
                    case $v in
                        --) ((i++)); break ;;
                        --edit | --help | --list | --remove-timestamp | --validate | --version)
                            return 0 ;;
                        --auth-type | --close-from | --login-class | --chdir | --group | --host \
                            | --prompt | --chroot | --role | --type | --command-timeout | --user | --other-user)
                            ((i++)) ;;
                        --?*) ;;
                        -?*)
                            for ((k = 1; k < ${#v}; k++)); do
                                case ${v:k:1} in
                                    [eKlvV]) return 0 ;;
                                    [aCcDghpRrtTUu])
                                        # A value consumes the rest of the cluster or the next word.
                                        (( k == ${#v} - 1 )) && ((i++))
                                        break ;;
                                esac
                            done
                            ;;
                        *) break ;;
                    esac
                    ((i++))
                done
                ;;
            export | declare | typeset | local | readonly)
                for ((i++; i < n; i++)); do
                    is_skip_assignment "${WORDS[i]}" "${QUOTED[i]}" \
                        && add_reason "\`${WORDS[i]%%=*}=\` makes prek skip hooks"
                done
                return 0
                ;;
            eval)
                parse_nested "${WORDS[*]:i+1}"
                return 0
                ;;
            bash | sh | dash | zsh | */bash | */sh | */dash | */zsh)
                for ((i++; i < n; i++)); do
                    if [[ ${WORDS[i]} == -*c* && ${WORDS[i]} != --* ]]; then
                        (( i + 1 < n )) && parse_nested "${WORDS[i+1]}"
                        return 0
                    fi
                    [[ ${WORDS[i]} == -* ]] || return 0
                done
                return 0
                ;;
            git | */git)
                check_git $((i + 1))
                return 0
                ;;
            *) return 0 ;;
        esac
    done
}

# in_tmp <path>: names something inside /tmp. The first component must start with
# a literal name, since `/tmp/*` or an empty `/tmp/$X` is all of /tmp.
in_tmp() {
    local p=$1
    while [[ $p == *//* ]]; do p=${p//\/\//\/}; done
    while [[ $p == */./* ]]; do p=${p//\/.\//\/}; done
    [[ $p =~ ^/tmp/\.?[A-Za-z0-9_] && ! $p =~ (^|/)\.\.(/|$) ]]
}

# rm takes options after operands too, so collect targets until the end.
check_rm() {
    local i=$1 n=${#WORDS[@]} v recursive=0 options=1
    local -a outside=()
    for ((; i < n; i++)); do
        v=${WORDS[i]}
        if (( options )) && [[ $v == -?* ]]; then
            case $v in
                --) options=0 ;;
                --r*) recursive=1 ;;
                --*) ;;
                *[rR]*) recursive=1 ;;
            esac
        elif [[ $v == /* ]]; then
            in_tmp "$v" || outside+=("$v")
        elif [[ $v == '~'* && ${QUOTED[i]} != 0 ]] \
            || [[ $v =~ ^\$(HOME([^A-Za-z0-9_]|$)|\{HOME[^A-Za-z0-9_]) ]]; then
            outside+=("$v")
        fi
    done
    (( recursive )) && RM_OUTSIDE+=("${outside[@]}")
}

# normalise <absolute path>: sets NORMAL to it without `.`, `..` and repeated slashes.
NORMAL=''
normalise() {
    local part
    local -a parts
    NORMAL=''
    IFS=/ read -r -d '' -a parts <<< "$1/"
    for part in "${parts[@]}"; do
        case $part in
            '' | . | $'\n') ;;
            ..) NORMAL=${NORMAL%/*} ;;
            *) NORMAL+=/$part ;;
        esac
    done
}

# Set by a `cd` in the command: a relative path after it is anyone's guess.
CD_SEEN=0

# The payload's cwd, looked up by the first move that names a relative path.
CWD=''
payload_cwd() {
    [[ -z $CWD ]] || return 0
    CWD=$(jq -r '.cwd // empty' <<< "$payload")
    if [[ $OSTYPE == msys* ]] && command -v cygpath >/dev/null; then
        CWD=$(cygpath -u -- "$CWD")
    fi
}

# expand_home <word> <quoted index>: sets EXPANDED, a leading ~ or $HOME replaced.
EXPANDED=''
expand_home() {
    EXPANDED=$1
    if [[ $1 == '~' || $1 == '~/'* ]] && [[ $2 != 0 ]]; then
        EXPANDED=${HOME:-}${1:1}
    elif [[ $1 == '$HOME' || $1 == '$HOME/'* ]]; then
        EXPANDED=${HOME:-}${1:5}
    elif [[ $1 == '${HOME}'* ]]; then
        EXPANDED=${HOME:-}${1:7}
    fi
}

# check_move <first operand index> <dir>: dir is what relative operands resolve
# against, itself relative to the payload's cwd; empty is the cwd.
check_move() {
    local i=$1 dir=$2 n=${#WORDS[@]} v root rest status options=1
    normalise "${TASKS_ROOT:-${HOME:-}/repos/tasks}"
    root=$NORMAL
    for ((; i < n; i++)); do
        v=${WORDS[i]}
        if (( options )) && [[ $v == -?* ]]; then
            case $v in
                --) options=0; continue ;;
                --target-directory=*) v=${v#*=} ;;
                -t?*) v=${v:2} ;;
                *) continue ;;
            esac
        fi
        expand_home "$v" "${QUOTED[i]}"
        v=$EXPANDED
        # A path starting with a variable or substitution is unknown, not relative.
        [[ $v != [\$\`]* ]] || continue
        if [[ $v != /* && -n $dir ]]; then
            [[ $dir != [\$\`]* ]] || continue
            v=$dir/$v
        fi
        if [[ $v != /* ]]; then
            (( ! CD_SEEN )) || continue
            payload_cwd
            [[ -n $CWD ]] || continue
            v=$CWD/$v
        fi
        normalise "$v"
        [[ $NORMAL == "$root"/*/* ]] || continue
        rest=${NORMAL#"$root"/*/}
        # A brace list or glob as the status: `{todo,done}` matches as `@(|todo|done|)`.
        rest=${rest%%/*}
        rest=${rest//[\{\},]/|}
        for status in todo planning planned active stale done canceled; do
            # shellcheck disable=SC2053
            if [[ $status == @($rest) ]]; then
                add_message "Blocked: moving a task file by hand — use a \`taskania\` verb (see \`taskania --help\`); the verbs commit and push."
                return 0
            fi
        done
    done
}

# check_title <message> <doc>: doc is the message word's DOCS entry.
check_title() {
    local text=$1 title chars mark='$(…)'
    [[ -z $2 ]] || text="${text%%"$mark"*}${2:1}"$'\n'"${text#*"$mark"}"
    # git drops leading blank lines and trailing blanks.
    [[ $text =~ ^[[:space:]]+ ]] && text=${text:${#BASH_REMATCH[0]}}
    title=${text%%$'\n'*}
    title=${title%"${title##*[![:space:]]}"}
    case $title in
        *'$'* | *'`…`'* | 'fixup! '* | 'squash! '* | 'amend! '*) return 0 ;;
    esac
    # Characters, not bytes: drop UTF-8 continuation bytes.
    chars=${title//[$'\x80'-$'\xbf']/}
    if (( ${#chars} > 50 )) || [[ $title == [a-z]* ]]; then
        add_message "Blocked: the commit title (${#chars} characters) — a title has at most 50 characters and starts with a capital letter; reword it."
    fi
}

check_git() {
    local i=$1 n=${#WORDS[@]} v q sub skip=0 cluster k ch dir=''
    local has_title=0 title='' title_doc='' git_titles=0
    # Global options before the subcommand.
    while (( i < n )); do
        v=${WORDS[i]}
        case $v in
            -c | --config-env) check_hooks_path_key "${WORDS[i+1]:-}"; i=$((i + 2)) ;;
            --config-env=*) check_hooks_path_key "${v#--config-env=}"; ((i++)) ;;
            -C)
                expand_home "${WORDS[i+1]:-}" "${QUOTED[i+1]:--1}"
                if [[ $EXPANDED == /* || -z $dir ]]; then dir=$EXPANDED; else dir+=/$EXPANDED; fi
                i=$((i + 2))
                ;;
            --git-dir | --work-tree | --namespace | --super-prefix) i=$((i + 2)) ;;
            -*) ((i++)) ;;
            *) break ;;
        esac
    done
    (( i < n )) || return 0
    sub=${WORDS[i]}
    ((i++))

    if [[ $sub == config ]]; then
        check_git_config "$i"
        return 0
    fi
    if [[ $sub == mv ]]; then
        check_move "$i" "$dir"
        return 0
    fi

    for ((; i < n; i++)); do
        v=${WORDS[i]}
        if (( skip )); then skip=0; continue; fi
        q=${QUOTED[i]}
        if (( q >= 0 )); then
            # Of a partly quoted word only the option before the quote is read.
            [[ $sub == commit && $q != 0 && $v == -* ]] || continue
        else
            [[ $v == -- ]] && break
            # git accepts any unambiguous prefix of a long option.
            if [[ $v =~ ^--no-veri(fy?)?$ ]]; then
                add_reason "\`git $sub --no-verify\` skips the repo's git hooks"
                continue
            fi
            [[ $sub == commit ]] || continue
            q=${#v}
        fi
        case $v in
            --message=*) take_title "${v#*=}" "${DOCS[i]}" ;;
            --message) skip=1; take_title "${WORDS[i+1]:-}" "${DOCS[i+1]:-}" ;;
            --fixup | --squash) skip=1 git_titles=1 ;;
            --fixup=* | --squash=*) git_titles=1 ;;
            --file | --reuse-message | --reedit-message | --template | --author \
                | --date | --trailer | --cleanup | --pathspec-from-file)
                skip=1 ;;
            --*) ;;
            -?*)
                cluster=${v:1}
                for ((k = 0; k < q - 1; k++)); do
                    ch=${cluster:k:1}
                    if [[ $ch == n ]]; then
                        add_reason "\`git commit -n\` (--no-verify) skips the repo's git hooks"
                        continue
                    fi
                    # The rest of the cluster, else the next word, is this option's value.
                    if [[ $ch == [mFCct] ]]; then
                        (( k == ${#cluster} - 1 )) && skip=1
                        if [[ $ch == m ]] && (( skip )); then
                            take_title "${WORDS[i+1]:-}" "${DOCS[i+1]:-}"
                        elif [[ $ch == m ]]; then
                            take_title "${cluster:k+1}" "${DOCS[i]}"
                        fi
                        break
                    fi
                    [[ $ch == [Su] ]] && break
                done
                ;;
        esac
    done
    if (( has_title && ! git_titles )); then check_title "$title" "$title_doc"; fi
}

# take_title <value> <doc>: the first message is the one that holds check_git's title.
take_title() {
    (( has_title )) || { has_title=1 title=$1 title_doc=$2; }
}

check_git_config() {
    local i=$1 n=${#WORDS[@]} key_at=-1 writes=0 v
    for ((; i < n; i++)); do
        v=${WORDS[i]}
        if [[ ${v,,} == core.hookspath ]]; then
            key_at=$i
        elif (( key_at >= 0 )) && [[ $v != -* ]]; then
            writes=1
        fi
        case $v in
            set | unset | --unset | --unset-all | --add | --replace-all) writes=1 ;;
            get | --get | --get-all | --get-regexp) writes=0; break ;;
        esac
    done
    (( key_at >= 0 && writes )) && add_reason 'setting core.hooksPath redirects the repo'"'"'s git hooks'
}

guard_bash() {
    local cmd joined message=''
    cmd=$(jq -r '.tool_input.command // empty' <<< "$payload") || return 0
    [[ -n $cmd ]] || return 0
    parse "$cmd" 0 '' || return 0
    if (( ${#REASONS[@]} )); then
        printf -v joined '%s; ' "${REASONS[@]}"
        message="Blocked: ${joined%; } — $FIX"
    fi
    if (( ${#RM_OUTSIDE[@]} )); then
        printf -v joined '`%s`, ' "${RM_OUTSIDE[@]}"
        message+="${message:+ }Blocked: recursive rm of ${joined}not a named path inside /tmp — leave it and tell the user what you wanted deleted."
    fi
    if (( ${#MESSAGES[@]} )); then
        printf -v joined '%s ' "${MESSAGES[@]}"
        message+="${message:+ }${joined% }"
    fi
    [[ -z $message ]] || decide deny "$message"
}

case $tool in
    Bash) guard_bash ;;
    Edit | Write) guard_edit ;;
esac
exit 0
