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
path, under any prefix at HEAD stops the whole run. One in the message or the author
or committer of a commit about to be copied stops that prefix. A scan that fails
refuses too. A missing list is reported and skipped. No flag skips the guard: see
docs/publishing.md for fixes.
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

# scan_tree <prefix> — print each `<file>:<line>` holding a keyword and each path
# whose name holds one or is held back. Returns 1 on a hit, 2 when a scan failed.
scan_tree() {
  local prefix=$1 word paths path hold found=0 rc=0 hits
  local -a patterns=()
  for word in "${KEYWORDS[@]}"; do patterns+=(-e "$word"); done
  if ((${#patterns[@]})); then
    # NUL after the file name, so a colon in it can't be read as the separator.
    hits=$(git grep -z -n -I -i -F --no-color --no-column "${patterns[@]}" HEAD -- "$prefix" | tr '\0' '\t') || rc=$?
    case "$rc" in
      0) found=1; sed -E $'s/^HEAD:([^\t]*)\t([0-9]+)\t.*/  \\1:\\2/' <<< "$hits" ;;
      1) ;;
      *) return 2 ;;
    esac
  fi
  paths=$(git ls-tree -r --name-only -z HEAD -- "${prefix%/}/" | tr '\0' '\n') || return 2
  while IFS= read -r path; do
    if has_keyword "$path"; then found=1; echo "  $path"; continue; fi
    for hold in "${HOLDS[@]}"; do
      if [[ "$path" == *"$hold"* ]]; then found=1; echo "  $path"; break; fi
    done
  done <<< "$paths"
  return "$found"
}

# guard_trees <prefix>... — every prefix is scanned before anything is pushed.
guard_trees() {
  local prefix hits refused=0 rc
  for prefix in "$@"; do
    rc=0
    hits=$(scan_tree "$prefix") || rc=$?
    case "$rc" in
      0) ;;
      1)
        ((refused)) || echo "private content at HEAD, nothing pushed:"
        refused=1
        printf '%s\n' "$hits"
        ;;
      *) echo "$prefix: scan failed, nothing pushed"; return 1 ;;
    esac
  done
  ((refused)) || return 0
  echo 'see "Scrubbing a keyword" in docs/publishing.md'
  return 1
}

# guard_commits <list> — refuse when the message or an identity of a listed commit
# (first word of each line) holds a keyword: a copy carries both into the mirror.
guard_commits() {
  local list log record sha title author committer message who refused=0
  # With nothing on stdin git log would read HEAD.
  [[ -n "$1" ]] || return 0
  list=$(sed 's/ .*//' <<< "$1") || { echo "  commit scan failed"; return 1; }
  log=$(git log --no-walk=unsorted --no-show-signature --stdin \
    --format='%x01%h%x02%s%x02%an <%ae>%x02%cn <%ce>%x02%B' <<< "$list") || { echo "  commit scan failed"; return 1; }
  while IFS= read -r -d $'\x01' record; do
    [[ -n "$record" ]] || continue
    IFS=$'\x02' read -r -d '' sha title author committer message <<< "$record" || true
    who=''
    if has_keyword "$author"; then who=$author
    elif has_keyword "$committer"; then who=$committer
    elif ! has_keyword "$message"; then continue
    fi
    ((refused)) || echo "  private keyword in commits to copy, not pushed:"
    refused=1
    echo "  $sha $title${who:+ ($who)}"
  done <<< "$log"$'\x01'
  ((refused)) || return 0
  echo "  rewrite them in the private history, see docs/publishing.md"
  return 1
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
      guard_commits "$list" || return 1
      echo "  remote branch missing; pushing as new branch"
      push_tip "$remote" "$branch" "" "$split"
      return $?
    fi
    # A split already holding the remote tip (a pull merged it in) is a
    # fast-forward as it stands.
    if git merge-base --is-ancestor "$remote_tip" "$split"; then
      list=$(git rev-list "$remote_tip..$split") || { echo "  commit scan failed"; return 1; }
      guard_commits "$list" || return 1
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
  guard_commits "$new" || return 1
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
