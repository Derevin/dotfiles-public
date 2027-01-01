#!/usr/bin/env bash
# Push every subtree listed in .subtrees to its mirror.
# Format: <prefix> <remote> <branch> [flags], one per line. Comments with #.
# Flags steer sync's pull direction only; every listed prefix is pushed.
#
# The remote tip is nearly always an earlier state of the prefix, so this finds
# the local commit whose prefix tree matches it and copies only the newer commits
# onto the tip: a fast-forward push, remote SHAs preserved. `git subtree split`
# rebuilds the prefix's whole history on each run, so it is only the fallback,
# for a tip holding commits made in the mirror or a merge among the new commits.
#
# A guard refuses a publish that holds a private keyword or a held-back path.
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Publish every subtree listed in .subtrees to its public mirror.
Usage: subtrees-push.sh

Run from the superproject root with the work already committed and pushed: the
copies are made from HEAD, so nothing uncommitted reaches a mirror. Each prefix is
matched to the remote tip by tree and the newer commits copied on top —
fast-forward push, remote SHAs preserved. When no commit matches, the prefix's
history is split out first, which is slow. Exits non-zero if a push fails, a
prefix needs a manual push or the guard refuses.

The guard refuses private content, by two lists in the current directory:
  repos.conf          the name of each `extra` repo is a keyword
  publish-guard.conf  `keyword <word>` adds one, `hold <path-fragment>` holds back
                      every path containing it
Keywords match in any case. One in a text file or any file's name, or a held-back
path, under any prefix at HEAD stops the whole run. The same hits in a commit's
tree about to be copied stop that prefix, as does a keyword in its message,
author or committer. A scan that fails refuses too. A missing list is reported
and skipped. No flag skips the guard: see docs/publishing.md for fixes.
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

KEYWORDS=()
HOLDS=()

# load_lists — fill KEYWORDS and HOLDS. A line it can't read fails: skipped, it
# would leave a name unguarded.
load_lists() {
  local file text line kind value rest
  for file in repos.conf publish-guard.conf; do
    if [[ ! -e "$file" ]]; then
      echo "no $file here; the guard runs without it"
      continue
    fi
    text=$(cat "$file") || { echo "can't read $file"; return 1; }
    while IFS= read -r line; do
      read -r kind value rest <<< "${line%$'\r'}"
      [[ -n "$kind" && "$kind" != '#'* ]] || continue
      if [[ "$file" == repos.conf ]]; then
        case "$value" in
          extra) KEYWORDS+=("$kind") ;;
          core) ;;
          *) echo "$file: can't read line: $line"; return 1 ;;
        esac
        continue
      fi
      if [[ -z "$value" || -n "$rest" && "$rest" != '#'* ]]; then
        echo "$file: can't read line: $line"
        return 1
      fi
      case "$kind" in
        keyword) KEYWORDS+=("$value") ;;
        hold) HOLDS+=("$value") ;;
        *) echo "$file: can't read line: $line"; return 1 ;;
      esac
    done <<< "$text"
  done
}

has_keyword() {
  local word
  for word in "${KEYWORDS[@]}"; do
    [[ "${1,,}" != *"${word,,}"* ]] || return 0
  done
  return 1
}

# scan_tree <tree-ish> <pathspec> [path-prefix] — print hits as paths from the
# superproject root, with line numbers for content. Returns 1 on a hit, 2 on failure.
scan_tree() {
  local tree=$1 pathspec=$2 path_prefix=${3:-} word path line found=0 rc=0
  local -a patterns=()
  for word in "${KEYWORDS[@]}"; do patterns+=(-e "$word"); done
  if ((${#patterns[@]})); then
    # git grep separates <tree>:<path> and the line number with NULs.
    git grep -z -n -I -i -F --no-color --no-column "${patterns[@]}" "$tree" -- ${pathspec:+"$pathspec"} |
      while IFS= read -r -d '' path && IFS= read -r -d '' line && IFS= read -r _; do
        printf '%s%s:%s\n' "$path_prefix" "${path#*:}" "$line"
      done || rc=$?
    case "$rc" in
      0) found=1 ;;
      1) ;;
      *) return 2 ;;
    esac
  fi
  rc=0
  git ls-tree -r --name-only -z "$tree" -- ${pathspec:+"${pathspec%/}/"} | scan_paths "$path_prefix" || rc=$?
  case "$rc" in
    0) ;;
    1) found=1 ;;
    *) return 2 ;;
  esac
  return "$found"
}

# scan_paths <path-prefix> — print the NUL-terminated paths on stdin that hold a
# keyword or are held back. Returns 1 on a hit.
scan_paths() {
  local path hold found=0
  while IFS= read -r -d '' path; do
    path="$1$path"
    if has_keyword "$path"; then found=1; printf '%s\n' "$path"; continue; fi
    for hold in "${HOLDS[@]}"; do
      if [[ "$path" == *"$hold"* ]]; then found=1; printf '%s\n' "$path"; break; fi
    done
  done
  return "$found"
}

# guard_trees <prefix>... — every prefix is scanned before anything is pushed.
guard_trees() {
  local prefix hits refused=0 rc
  for prefix in "$@"; do
    rc=0
    hits=$(scan_tree HEAD "$prefix") || rc=$?
    case "$rc" in
      0) ;;
      1)
        ((refused)) || echo "private content at HEAD, nothing pushed:"
        refused=1
        sed 's/^/  /' <<< "$hits"
        ;;
      *) echo "$prefix: scan failed, nothing pushed"; return 1 ;;
    esac
  done
  ((refused)) || return 0
  echo 'see "Scrubbing a keyword" in docs/publishing.md'
  return 1
}

# guard_commits <prefix> <list> — scan the metadata and the tree that would
# reach the mirror. A <commit> <tree> line supplies the tree for a copy.
guard_commits() {
  local prefix=$1 list commit tree rc=0
  local -A copy_trees=()
  # With nothing on stdin git log would read HEAD.
  [[ -n "$2" ]] || return 0
  while read -r commit tree; do
    [[ -z "$tree" ]] || copy_trees[$commit]=$tree
  done <<< "$2"
  list=$(sed 's/ .*//' <<< "$2") || { echo "  commit scan failed"; return 1; }
  # NUL-separated: a commit message can hold any other byte.
  git log --no-walk=unsorted --no-show-signature --stdin -z \
    --format='%H%x00%T%x00%h%x00%s%x00%an <%ae>%x00%cn <%ce>%x00%B' <<< "$list" | check_commits "$prefix" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) echo "  rewrite them in the private history, see docs/publishing.md" ;;
    *) echo "  commit scan failed" ;;
  esac
  return 1
}

# check_commits <prefix> — guard_commits' records on stdin, its copy_trees in
# scope. Prints each refused commit. Returns 1 on a refusal, 2 on a failed scan.
check_commits() {
  local prefix=$1 commit tree sha title author committer message who hits rc refused=0
  while IFS= read -r -d '' commit && IFS= read -r -d '' tree && IFS= read -r -d '' sha &&
    IFS= read -r -d '' title && IFS= read -r -d '' author && IFS= read -r -d '' committer &&
    IFS= read -r -d '' message; do
    rc=0
    hits=$(scan_tree "${copy_trees[$commit]:-$tree}" '' "${prefix%/}/") || rc=$?
    ((rc <= 1)) || return 2
    who=''
    if has_keyword "$author"; then who=$author
    elif has_keyword "$committer"; then who=$committer
    elif ((rc == 0)) && ! has_keyword "$message"; then continue
    fi
    ((refused)) || echo "  private content in commits to copy, not pushed:"
    refused=1
    echo "  $sha $title${who:+ ($who)}"
    if [[ -n "$hits" ]]; then sed 's/^/    /' <<< "$hits"; fi
  done
  return "$refused"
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

# commits_since <tree> <suffix> <rev-list args> — print `<commit> <tree>`, oldest
# first, for the commits newer than the newest one whose tree is <tree>. The
# suffix picks the tree out of a commit: `:<prefix>` or `^{tree}`. Returns 1 when
# no commit matches, 2 when a merge is among the newer ones: a copy has one
# parent, so the commits the merge brought in would be lost.
commits_since() {
  local tree=$1 suffix=$2 list merges i
  local -a commits trees
  shift 2
  list=$(git rev-list --first-parent "$@") || return 1
  [[ -n "$list" ]] || return 1
  mapfile -t commits <<< "$list"
  mapfile -t trees < <(sed "s|\$|$suffix|" <<< "$list" | git cat-file --batch-check='%(objectname)')
  for i in "${!trees[@]}"; do
    [[ "${trees[i]}" != "$tree" ]] || break
  done
  [[ "${trees[i]:-}" == "$tree" ]] || return 1
  merges=$(git rev-list --first-parent --merges "^${commits[i]}" "$@") || return 1
  [[ -z "$merges" ]] || return 2
  while ((i-- > 0)); do
    printf '%s %s\n' "${commits[i]}" "${trees[i]}"
  done
}

# copy_onto <parent> — copy each `<commit> <tree>` line read onto <parent>, in
# order, and print the last copy. Both identities and dates are kept, as git
# subtree keeps them, so a copy has the SHA a split would give it.
copy_onto() {
  local tip=$1 commit tree
  while read -r commit tree; do
    tip=$(
      git log -1 --no-show-signature --pretty=format:'%an%n%ae%n%aD%n%cn%n%ce%n%cD%n%B' "$commit" | {
        IFS= read -r GIT_AUTHOR_NAME
        IFS= read -r GIT_AUTHOR_EMAIL
        IFS= read -r GIT_AUTHOR_DATE
        IFS= read -r GIT_COMMITTER_NAME
        IFS= read -r GIT_COMMITTER_EMAIL
        IFS= read -r GIT_COMMITTER_DATE
        export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE
        export GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE
        git commit-tree "$tree" -p "$tip"
      }
    ) || return 1
  done
  printf '%s\n' "$tip"
}

push_one() {
  local prefix=$1 remote=$2 branch=$3
  local tip_ref="refs/subtrees-push/$$/${prefix//\//-}"
  local remote_tip remote_tree split new tip list rc=0

  remote_tip=$(remote_branch_tip "$remote" "$branch") || { echo "  remote unreachable"; return 1; }
  # A tip this machine published is already here. Other fetches can overwrite
  # FETCH_HEAD, and refs are shared across linked worktrees, so read a fetched
  # tip from a ref only this run writes.
  if [[ -n "$remote_tip" ]] && ! git cat-file -e "$remote_tip^{commit}" 2>/dev/null; then
    git fetch --quiet "$remote" "+$branch:$tip_ref" || { echo "  fetch failed"; return 1; }
    remote_tip=$(git rev-parse --verify "$tip_ref") || remote_tip=""
    git update-ref -d "$tip_ref" || { echo "  temp ref removal failed"; return 1; }
    [[ -n "$remote_tip" ]] || { echo "  remote tip lookup failed"; return 1; }
  fi

  if [[ -n "$remote_tip" ]]; then
    remote_tree=$(git rev-parse --verify "$remote_tip^{tree}") || { echo "  remote tree lookup failed"; return 1; }
  fi

  if [[ -z "$remote_tip" ]] || ! new=$(commits_since "$remote_tree" ":$prefix" HEAD -- "$prefix"); then
    echo "  splitting the whole history"
    if ! split=$(git subtree split --prefix="$prefix" HEAD 2>/dev/null) || [[ -z "$split" ]]; then
      echo "  split failed"
      return 1
    fi
    if [[ -z "$remote_tip" ]]; then
      list=$(git rev-list "$split") || { echo "  commit scan failed"; return 1; }
      guard_commits "$prefix" "$list" || return 1
      echo "  remote branch missing; pushing as new branch"
      push_tip "$remote" "$branch" "" "$split"
      return $?
    fi
    # A split already holding the remote tip (a pull merged it in) is a
    # fast-forward as it stands.
    if git merge-base --is-ancestor "$remote_tip" "$split"; then
      list=$(git rev-list "$remote_tip..$split") || { echo "  commit scan failed"; return 1; }
      guard_commits "$prefix" "$list" || return 1
      push_tip "$remote" "$branch" "$remote_tip" "$split" --quiet
      return $?
    elif [[ $? -ne 1 ]]; then
      echo "  ancestry check failed"
      return 1
    fi
    new=$(commits_since "$remote_tree" '^{tree}' "$split") || rc=$?
    case "$rc" in
      0) ;;
      2) echo "  merge among the unpublished commits; push manually"; return 1 ;;
      *) echo "  no tree-equivalent commit on local split; push manually"; return 1 ;;
    esac
  fi

  if [[ -z "$new" ]]; then
    echo "  up to date"
    return 0
  fi
  guard_commits "$prefix" "$new" || return 1
  tip=$(copy_onto "$remote_tip" <<< "$new") || { echo "  commit copy failed"; return 1; }
  push_tip "$remote" "$branch" "$remote_tip" "$tip" --quiet
}

mapfile -t rows < .subtrees
prefixes=()
for row in "${rows[@]}"; do
  read -r prefix _ <<< "$row"
  case "$prefix" in '#'*|'') ;; *) prefixes+=("$prefix") ;; esac
done

load_lists || { echo "nothing pushed"; exit 1; }
guard_trees "${prefixes[@]}" || exit 1

failed=0
for row in "${rows[@]}"; do
  read -r prefix remote branch _ <<< "$row"
  case "$prefix" in '#'*|'') continue ;; esac
  printf "=== subtree: %s ===\n" "$prefix"
  push_one "$prefix" "$remote" "$branch" || failed=1
done

exit "$failed"
