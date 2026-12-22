#!/usr/bin/env bash
# Push every subtree listed in .subtrees to its mirror.
# Format: <prefix> <remote> <branch> [flags], one per line. Comments with #.
# Flags steer sync's pull direction only; every listed prefix is pushed.
#
# Instead of `git subtree push` (which re-bloats remote history with
# every dotfiles commit walked by the split), this splits the subtree
# locally, finds the commit whose tree matches the current remote tip,
# and cherry-picks only the new commits onto remote tip. Result:
# fast-forward pushes, remote SHAs preserved across pushes. A split that
# already contains the remote tip is pushed as is.
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Publish every subtree listed in .subtrees to its public mirror.
Usage: subtrees-push.sh

Run from the superproject root with the work already committed and pushed: the
split walks HEAD, so nothing uncommitted reaches a mirror. Each prefix is split
locally, matched to the remote tip by tree, and the new commits cherry-picked on
top — fast-forward push, remote SHAs preserved. A split that already contains the
remote tip is pushed as is. Exits non-zero if a push fails or a prefix needs a
manual push.

Publishing is deliberate. Run the leak scan from CLAUDE.md first and confirm it
comes back empty; nothing here checks it.
USAGE
    exit 0
fi

if [[ ! -f .subtrees ]]; then
  echo "no .subtrees file, nothing to push"
  exit 0
fi

remote_branch_tip() {
  local listing
  listing=$(git ls-remote "$1" "refs/heads/$2") || return 1
  printf '%s\n' "${listing%%$'\t'*}"
}

push_tip() {
  local remote=$1 branch=$2 base=$3 commit=$4 tip
  shift 4
  if git push "$@" "$remote" "$commit:refs/heads/$branch"; then
    echo "  pushed"
    return 0
  fi
  if tip=$(remote_branch_tip "$remote" "$branch") && [[ "$tip" != "$base" ]]; then
    echo "  push failed: remote moved, rerun"
  else
    echo "  push failed"
  fi
  return 1
}

push_one() {
  local prefix=$1 remote=$2 branch=$3
  local tip_ref="refs/subtrees-push/$$/${prefix//\//-}"
  local split advertised_tip remote_tip remote_tree boundary history sha tree commits wt status=0
  local -a picks

  advertised_tip=$(remote_branch_tip "$remote" "$branch") || { echo "  remote unreachable"; return 1; }
  # The split needs the mirror commits named in merge markers. Other fetches
  # can overwrite FETCH_HEAD, and refs are shared across linked worktrees, so
  # read the tip from a ref only this run writes.
  if [[ -n "$advertised_tip" ]]; then
    git fetch --quiet "$remote" "+$branch:$tip_ref" || { echo "  fetch failed"; return 1; }
    remote_tip=$(git rev-parse --verify "$tip_ref") || remote_tip=""
    git update-ref -d "$tip_ref" || { echo "  temp ref removal failed"; return 1; }
    [[ -n "$remote_tip" ]] || { echo "  remote tip lookup failed"; return 1; }
  fi
  if ! split=$(git subtree split --prefix="$prefix" HEAD 2>/dev/null) || [[ -z "$split" ]]; then
    echo "  split failed"
    return 1
  fi

  if [[ -z "$advertised_tip" ]]; then
    echo "  remote branch missing; pushing as new branch"
    push_tip "$remote" "$branch" "" "$split"
    return $?
  fi

  # A split already holding the remote tip (the mirror only ever received this
  # split, or a pull merged its tip in) is a fast-forward as it stands.
  if git merge-base --is-ancestor "$remote_tip" "$split"; then
    if [[ "$remote_tip" == "$split" ]]; then
      echo "  up to date"
      return 0
    fi
    push_tip "$remote" "$branch" "$remote_tip" "$split" --quiet
    return $?
  elif [[ $? -ne 1 ]]; then
    echo "  ancestry check failed"
    return 1
  fi

  remote_tree=$(git rev-parse --verify "$remote_tip^{tree}") || { echo "  remote tree lookup failed"; return 1; }
  history=$(git rev-list "$split") || { echo "  split history lookup failed"; return 1; }

  boundary=""
  while IFS= read -r sha; do
    tree=$(git rev-parse --verify "$sha^{tree}") || { echo "  split tree lookup failed"; return 1; }
    if [[ "$tree" == "$remote_tree" ]]; then
      boundary=$sha
      break
    fi
  done <<< "$history"

  if [[ -z "$boundary" ]]; then
    echo "  no tree-equivalent commit on local split; push manually"
    return 1
  fi

  if [[ "$boundary" == "$split" ]]; then
    echo "  up to date"
    return 0
  fi

  commits=$(git rev-list --reverse "$boundary..$split") || { echo "  cherry-pick history lookup failed"; return 1; }
  mapfile -t picks <<< "$commits"
  wt=$(mktemp -d -t "subtree-push.XXXXXX") || { echo "  worktree temp directory creation failed"; return 1; }
  if ! git worktree add --quiet --detach "$wt" "$remote_tip"; then
    if ! git worktree remove --force "$wt" 2>/dev/null && [[ -d "$wt" ]]; then
      rmdir "$wt"
    fi
    echo "  worktree add failed"
    return 1
  fi
  (
    cd "$wt" || { echo "  worktree cd failed"; exit 1; }
    git cherry-pick --quiet "${picks[@]}" || { echo "  cherry-pick failed; push manually"; exit 1; }
    push_tip "$remote" "$branch" "$remote_tip" HEAD --quiet
  ) || status=1
  git worktree remove --force "$wt" || { echo "  worktree remove failed"; return 1; }
  return "$status"
}

failed=0
while read -r prefix remote branch _; do
  case "$prefix" in '#'*|'') continue ;; esac
  printf "=== subtree: %s ===\n" "$prefix"
  push_one "$prefix" "$remote" "$branch" || failed=1
done < .subtrees

exit "$failed"
