#!/usr/bin/env bash
context_rebase_in_progress() {
    [[ -d "$context_git_dir/rebase-merge" || -d "$context_git_dir/rebase-apply" ]]
}

# A lock whose holder died without its EXIT trap: a power-off, a SIGKILL. With no
# holder recorded, it died before writing one, unless the lock is young enough
# that it may be about to. A pid from another host, as in a container sharing the
# store, says nothing here.
context_lock_stale() {
    local pid host made
    if { read -r pid host; } 2>/dev/null < "$1/holder"; then
        [[ $host == "$HOSTNAME" ]] && ! kill -0 "$pid" 2>/dev/null
    else
        made=$(stat -c %Y -- "$1" 2>/dev/null) && (( $(date +%s) - made > 60 ))
    fi
}

# Renaming is atomic, so of two commands clearing one stale lock only one gets
# it. A slower one may catch the winner's new lock instead, hence the second look.
context_clear_stale_lock() {
    local aside
    context_lock_stale "$context_lock_dir" || return 0
    aside=$(mktemp -u -- "$context_lock_dir.XXXXXX") || return 0
    mv -T -- "$context_lock_dir" "$aside" 2>/dev/null || return 0
    if context_lock_stale "$aside"; then
        rm -f -- "$aside/holder"
        rmdir -- "$aside"
    else
        mv -nT -- "$aside" "$context_lock_dir"
    fi
}

context_open() {
    if [[ ! -e "$HOME/repos/context/.git" ]]; then
        echo "context store: missing Git checkout at ~/repos/context." >&2
        return 1
    fi
    cd "$HOME/repos/context" || return 1
    context_git_dir=$(git rev-parse --absolute-git-dir) || return 1

    # Both entry points share an index and rebase state across sessions.
    context_lock_dir="$context_git_dir/context-sync.lock"
    context_clear_stale_lock
    if ! mkdir -- "$context_lock_dir"; then
        echo "context store: cannot lock $context_lock_dir; retry when the other context command finishes, or remove it if none is running." >&2
        return 1
    fi
    trap 'rm -f -- "$context_lock_dir/holder"; rmdir -- "$context_lock_dir"' EXIT
    trap 'exit 1' HUP INT TERM
    echo "$$ $HOSTNAME" > "$context_lock_dir/holder" || return 1

    local unmerged
    unmerged=$(git ls-files --unmerged) || return 1
    if context_rebase_in_progress || [[ -n "$unmerged" || -e "$context_git_dir/MERGE_HEAD" \
        || -e "$context_git_dir/CHERRY_PICK_HEAD" || -e "$context_git_dir/REVERT_HEAD" ]]; then
        echo "context store: finish the in-progress Git operation or resolve the conflicts before retrying." >&2
        return 1
    fi
}

context_sync() {
    local upstream stash_before head rebase_failed=0

    if ! git fetch; then
        echo "context-sync: cannot reach remote." >&2
        return 1
    fi
    if ! upstream=$(git rev-parse --verify '@{upstream}'); then
        echo "context-sync: no upstream branch configured." >&2
        return 1
    fi

    # Avoid autostashing other projects' edits when there is nothing to replay onto.
    if ! git merge-base --is-ancestor "$upstream" HEAD; then
        stash_before=$(git rev-parse --verify -q refs/stash || true)
        if ! git rebase --autostash "$upstream"; then
            rebase_failed=1
            if context_rebase_in_progress && ! git rebase --abort; then
                echo "context-sync: could not abort the rebase." >&2
            fi
            echo "context-sync: rebase failed." >&2
        fi
        # A failed autostash apply can leave a stash entry even when rebase exits 0.
        if [[ $(git rev-parse --verify -q refs/stash || true) != "$stash_before" ]]; then
            echo "context-sync: local edits left in stash. See git stash list." >&2
            return 1
        fi
        [[ "$rebase_failed" == 0 ]] || return 1
    fi

    head=$(git rev-parse HEAD) || return 1
    if [[ "$head" != "$upstream" ]] && ! git push; then
        echo "context-sync: push failed. Commits remain local." >&2
        return 1
    fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -euo pipefail
    if [[ ${1:-} == --help ]]; then
        echo "Fetch, rebase, and push the context store. No-op if missing."
        echo "Usage: context-sync.sh"
        exit 0
    fi

    [[ -e "$HOME/repos/context/.git" ]] || exit 0
    context_open
    context_sync
fi
