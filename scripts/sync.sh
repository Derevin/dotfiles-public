#!/usr/bin/env bash
# Sync dotfiles first, run install, then sync remaining repos and subtrees.
# If the dotfiles pull brings in new code, re-exec so the new script wins.
#
# Speed: nearly all the wall-clock is `git fetch` SSH handshakes (~1.5s each).
# Two things attack that:
#   - One shared SSH connection (ControlMaster), so repeated fetches — notably
#     the re-exec's second pass — skip the handshake.
#   - A single parallel PREFETCH burst up front. It is read-only (only
#     remote-tracking refs move), so it sits ahead of the re-exec/install gates
#     without touching them: nothing is *applied* until dotfiles has merged,
#     re-exec'd, and install has run. Apply then fast-forwards from the
#     already-fetched refs, fetching skipped repos if they have become clean.
#
# Ordering still holds: dotfiles applies and re-execs first (so new code wins),
# then install clones any newly-declared siblings (a fresh clone is already
# current, so it needs no prefetch), then siblings apply in parallel, then a
# links= repo that moved triggers one more install so its symlinks track the pull.
set -euo pipefail
SYNC_ISSUES=0

if [[ "${1:-}" == "--help" ]]; then
    echo "Sync dotfiles, run install, sync remaining repos, ingest subtrees."
    echo "Exits non-zero if anything is dirty, diverged, or fails to sync."
    echo "With --wait <epoch>: block until a sync finishes (marker >= epoch), then exit with its status; non-zero if none did in time."
    echo "Usage: sync.sh [--wait <epoch>]"
    exit 0
fi

# Done-marker, touched at the end of every completed run (clean or dirty) and
# read by --wait. Lab attaches replayed by `go` wait on it, so the labs land in a
# fleet whose Claude sync has finished. Path mirrors claude-update.sh's host
# marker.
SYNC_DONE_MARKER="${XDG_RUNTIME_DIR:-/tmp}/dotfiles-sync.done"

# --wait <epoch>: block until the done-marker is at least as fresh as <epoch>,
# then exit with the sync's recorded status — 0 clean, non-zero had issues — which
# the `go` bootstrap reads to decide where to land. A stale, absent, or
# never-touched marker falls through the timeout and exits non-zero: a stalled
# sync must never wedge the bootstrap, and no clean sync observed counts as a
# failure. Mirrors claude-update.sh --wait-host; the timeout is longer because a
# full sync (docker and coder Claude updates included) runs minutes on a stale day.
if [[ "${1:-}" == "--wait" ]]; then
    want="${2:-0}"
    timeout="${DOTFILES_SYNC_WAIT_TIMEOUT:-600}"
    deadline=$(( $(date +%s) + timeout ))
    while :; do
        if [[ -f "$SYNC_DONE_MARKER" ]]; then
            mtime=$(stat -c %Y "$SYNC_DONE_MARKER" 2>/dev/null || echo 0)
            if [[ "$mtime" -ge "$want" ]]; then
                status=0
                read -r status < "$SYNC_DONE_MARKER" 2>/dev/null || status=0
                exit "${status:-0}"
            fi
        fi
        [[ "$(date +%s)" -ge "$deadline" ]] && exit 1
        sleep 1
    done
fi

# Route every git network op over one reused SSH connection. ControlMaster=auto
# opens a master on first use and shares it after; ControlPersist keeps it alive
# across the re-exec (the master is a separate process and the exported env —
# hence this socket path — survives `exec`). A private ControlPath isolates this
# from the user's own ssh, and ControlMaster=auto degrades to a normal
# connection if the socket can't be created, so it is safe everywhere.
SYNC_SSH_SOCK=/tmp/dotfiles-sync-%C
# Compose onto whatever SSH command the environment already mandates rather than
# hardcoding `ssh`: a Coder workspace presets GIT_SSH_COMMAND to a `coder gitssh`
# wrapper that injects its managed git key, and replacing it with bare `ssh`
# loses the key (every fetch → "Permission denied (publickey)"). The wrapper
# forwards our -o options straight through to ssh, so multiplexing still applies.
# Stash the original base in an exported var so the re-exec recomposes from it
# instead of doubling the options onto an already-composed command.
: "${SYNC_SSH_BASE:=${GIT_SSH_COMMAND:-ssh}}"
export SYNC_SSH_BASE
# LogLevel=QUIET hushes the "ControlSocket already exists, disabling
# multiplexing" notice that a cold parallel burst emits as the fetches race to
# open the master; git still prints transport errors, so failures stay visible.
export GIT_SSH_COMMAND="$SYNC_SSH_BASE -o ControlMaster=auto -o ControlPath=$SYNC_SSH_SOCK -o ControlPersist=30 -o LogLevel=QUIET"

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"; $SYNC_SSH_BASE -O exit -o ControlPath="$SYNC_SSH_SOCK" git@github.com 2>/dev/null || true' EXIT

# Functions report trouble by returning non-zero, not by setting a shared
# variable: the parallel jobs run in background subshells, where a variable
# write would never reach the parent. Each caller folds the return into
# SYNC_ISSUES. Note that calling a function in a `|| ...` context disables
# `set -e` for its whole body, so the git commands below guard their own
# failures explicitly rather than leaning on `set -e`.

# --- Prefetch (read-only): refresh remote-tracking refs in parallel ----------
# A dirty skip (2) leaves the fetch to apply if the repo is clean by then.
prefetch_repo() {
  local repo=$1
  [[ -d "$repo/.git" ]] || return 0
  cd "$repo" || return 1
  if ! git diff --quiet || ! git diff --cached --quiet; then
    return 2
  fi
  git remote | grep -q . || return 0
  git fetch --quiet || return 1
  return 0
}

# Fetch each subtree's remote tip into a private ref (refs/sync/<prefix>) so the
# apply pass can compare trees without a fetch. A failure or dirty skip removes
# the ref, so apply fetches it itself instead of comparing against the tip an
# earlier sync left there. A dedicated ref (not FETCH_HEAD) makes this safe to
# run concurrently with the repo's own prefetch in the same working copy.
prefetch_subtrees() {
  local repo=$1
  local subtrees_file="$repo/.subtrees"
  [[ -f "$subtrees_file" ]] || return 0
  cd "$repo" || return 0
  local prefix remote branch ref _ dirty=no
  if ! git diff --quiet || ! git diff --cached --quiet; then
    dirty=yes
  fi
  while read -r prefix remote branch _; do
    case "$prefix" in '#'*|'') continue ;; esac
    ref="refs/sync/${prefix//\//-}"
    if [[ "$dirty" == yes ]] || ! git fetch --quiet "$remote" "+$branch:$ref" 2>/dev/null; then
      git update-ref -d "$ref" || true
    fi
  done < "$subtrees_file"
  return 0
}

# One prefetch job per repo. The repo's own fetch and its subtree fetches share
# a working copy, so run them in sequence — concurrent fetches in one repo race
# on FETCH_HEAD and can leave the subtree ref unwritten. Across repos the jobs
# still run in parallel. Only the repo fetch's result is recorded (apply depends
# on it); subtree prefetch is best-effort and apply re-fetches if it is missing.
prefetch_one() {
  local repo=$1 rc=0
  prefetch_repo "$repo" || rc=$?
  prefetch_subtrees "$repo" || true
  printf '%s\n' "$rc" >"$tmpdir/pf.$(basename "$repo").rc"
}

# --- Apply (mutating): fast-forward / push from the already-fetched refs ------
apply_repo() {
  local repo=$1
  local prefetch_status=${2:-0}
  local name
  name=$(basename "$repo")

  if [[ "$prefetch_status" == 1 ]]; then
    echo "$name: fetch failed"
    return 1
  fi
  if [[ ! -d "$repo/.git" ]]; then
    echo "$name: skipped (not a git repo)"
    return 1
  fi
  cd "$repo" || { echo "$name: cd failed"; return 1; }

  if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "$name: dirty, skipping"
    return 1
  fi
  if [[ "$prefetch_status" == 2 ]] && ! git fetch --quiet; then
    echo "$name: fetch failed"
    return 1
  fi

  follow_upstream_rename "$name"

  local local_ref remote_ref base
  local_ref=$(git rev-parse HEAD)
  remote_ref=$(git rev-parse -q --verify @{u} 2>/dev/null || echo "")
  base=$(git merge-base HEAD @{u} 2>/dev/null || echo "")

  if [[ -z "$remote_ref" ]]; then
    echo "$name: no upstream, skipping"
    return 0
  fi

  if [[ "$local_ref" != "$remote_ref" && "$local_ref" == "$base" ]]; then
    # Fast-forward to the prefetched upstream — no network (cf. `pull --ff-only`,
    # which re-fetches). The base check guarantees this is a clean ff.
    if git merge --ff-only --quiet @{u}; then
      echo "$name: pulled"
    else
      echo "$name: pull failed"
      return 1
    fi
  elif [[ "$local_ref" != "$remote_ref" && "$remote_ref" == "$base" ]]; then
    if ! git push --quiet; then
      echo "$name: push failed"
      return 1
    fi
    # Push may go to a different branch than @{u} (push.default=current vs
    # upstream tracking a different branch) — in that case @{u} doesn't move
    # and we'd loop forever reporting "pushed". Verify @{u} actually advanced.
    if [[ "$(git rev-parse @{u})" == "$local_ref" ]]; then
      echo "$name: pushed"
    else
      echo "$name: push did not update @{u} — check upstream vs push.default"
      return 1
    fi
  elif [[ "$local_ref" != "$remote_ref" ]]; then
    echo "$name: diverged, skipping (resolve manually)"
    return 1
  else
    echo "$name: ✓"
  fi
}

# follow_upstream_rename <name> — when origin renamed its default branch (e.g.
# master → main), rename the local branch to match and track the new one. The
# signal: the upstream is gone (pruned by fetch) and <remote>/HEAD still points
# at it. A feature branch whose upstream was deleted fails the HEAD check.
follow_upstream_rename() {
  local name=$1 branch remote old new
  git rev-parse -q --verify @{u} >/dev/null 2>&1 && return 0
  branch=$(git symbolic-ref -q --short HEAD) || return 0
  remote=$(git config "branch.$branch.remote") || return 0
  old=$(git config "branch.$branch.merge") || return 0
  old=${old#refs/heads/}
  [[ "$branch" == "$old" ]] || return 0
  [[ "$(git symbolic-ref -q "refs/remotes/$remote/HEAD")" == "refs/remotes/$remote/$old" ]] || return 0
  git remote set-head "$remote" -a >/dev/null 2>&1 || return 0
  new=$(git symbolic-ref -q --short "refs/remotes/$remote/HEAD") || return 0
  new=${new#"$remote"/}
  [[ "$new" != "$old" ]] || return 0
  if git branch -m "$old" "$new" && git branch -q -u "$remote/$new"; then
    echo "$name: followed rename $old → $new"
  fi
}

apply_subtrees() {
  local repo=$1
  local subtrees_file="$repo/.subtrees"
  local name rc=0
  name=$(basename "$repo")

  [[ -f "$subtrees_file" ]] || return 0
  cd "$repo" || { echo "$name subtrees: cd failed"; return 1; }
  if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "$name subtrees: dirty, skipping"
    return 1
  fi

  local prefix remote branch flags ref tip_tree
  while read -r prefix remote branch flags; do
    case "$prefix" in '#'*|'') continue ;; esac
    ref="refs/sync/${prefix//\//-}"

    # Compare the local prefix tree against the remote tip's tree. Prefer the
    # prefetched ref; if it is absent (prefetch raced, failed or skipped a dirty
    # repo), fetch it now: the merge below takes the tip from this ref, so it
    # must be current.
    if ! tip_tree=$(git rev-parse --verify --quiet "$ref^{tree}"); then
      if git fetch --quiet "$remote" "+$branch:$ref" 2>/dev/null; then
        tip_tree=$(git rev-parse "$ref^{tree}")
      else
        echo "$name/$prefix: fetch failed"
        rc=1
        continue
      fi
    fi

    if [[ "$tip_tree" == "$(git rev-parse "HEAD:$prefix")" ]]; then
      echo "$name/$prefix: ✓"
      continue
    fi

    # A push-only prefix is a mirror we publish to and never author in, so a
    # tree difference means local is ahead, not that there is something to
    # ingest. Pulling is impossible there anyway: `public` was never `git
    # subtree add`ed, so a squash merge aborts with "was never added".
    # Publishing is deliberate (gated on a leak scan), so report and carry on
    # rather than failing the sync on a perfectly normal steady state.
    if [[ " $flags " == *" push-only "* ]]; then
      echo "$name/$prefix: unpublished (publish via subtrees-push.sh)"
      continue
    fi

    case "$(subtree_ingest "$prefix" "$ref")" in
      unpublished) echo "$name/$prefix: unpublished (publish via subtrees-push.sh)" ;;
      ingested) echo "$name/$prefix: ingested" ;;
      conflict)
        echo "$name/$prefix: conflicts with local changes; merge by hand: git subtree merge --prefix=$prefix --squash $ref"
        rc=1
        ;;
      *) echo "$name/$prefix: failed"; rc=1 ;;
    esac
  done < "$subtrees_file"
  return $rc
}

# subtree_ingest <prefix> <ref> — merge the mirror tip at <ref> into <prefix>.
# A publish copies local commits into the mirror, so a tip whose tree the prefix
# has had before holds nothing new. Anything else merges against the newest
# mirror commit local history already holds. git subtree merges against its own
# marker instead, and only a pull moves that, never a publish; when it lags, a
# join records the newer base first. Prints unpublished, ingested, conflict or
# failed; a conflicted merge is aborted, so nothing is left half merged.
subtree_ingest() {
  local prefix=$1 ref=$2 known base base_tree sub c held squash msg join
  known=$(mktemp)
  # Every tree the prefix has had in local history, and each mirror state a
  # squash brought in.
  {
    git rev-list HEAD | sed "s|\$|:$prefix|" | git cat-file --batch-check='%(objectname)'
    git log --format=%T --grep="^git-subtree-dir: $prefix/*\$" HEAD
  } | grep -v ' missing$' | sort -u >"$known"
  if grep -qxF "$(git rev-parse "$ref^{tree}")" "$known"; then
    rm -f "$known"
    echo unpublished
    return 0
  fi
  base=$(git log --topo-order --format='%H %T' "$ref" |
    awk 'NR == FNR { k[$1]; next } $2 in k { print $1; exit }' "$known" -)
  rm -f "$known"

  # The mirror commit git subtree's newest marker names, read the way it reads it.
  sub=
  for c in $(git log --format=%H --grep="^git-subtree-dir: $prefix/*\$" HEAD); do
    sub=$(git log -1 --format=%B "$c" | sed -n 's/^git-subtree-split: //p')
    [[ -n "$sub" ]] && break
  done

  if [[ -n "$base" && "$base" != "$sub" ]]; then
    base_tree=$(git rev-parse "$base^{tree}")
    squash=$(printf "Squashed '%s/' content from commit %s\n\ngit-subtree-dir: %s\ngit-subtree-split: %s\n" \
      "$prefix" "$(git rev-parse --short "$base")" "$prefix" "$base" | git commit-tree "$base_tree") || return 1
    # Name the last local commit holding that tree as its mainline, so a later
    # split builds on the mirror's commit and a publish never replays it.
    held=$(git rev-list --topo-order HEAD | awk -v p="$prefix" '{ print $1 ":" p, $1 }' |
      git cat-file --batch-check='%(objectname) %(rest)' | awk -v t="$base_tree" '$1 == t { print $2; exit }')
    msg="${prefix^}: Join mirror at $(git rev-parse --short "$base")"
    [[ -n "$held" ]] && msg+=$'\n\n'"git-subtree-dir: $prefix"$'\n'"git-subtree-mainline: $held"$'\n'"git-subtree-split: $base"
    join=$(printf '%s\n' "$msg" | git commit-tree "HEAD^{tree}" -p HEAD -p "$squash") || return 1
    git merge --ff-only --quiet "$join" || return 1
  fi

  if git subtree merge --prefix="$prefix" --squash -m "${prefix^}: Merge remote changes" "$ref" >/dev/null 2>&1; then
    echo ingested
    return 0
  fi
  if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    git merge --abort >/dev/null 2>&1
    echo conflict
  else
    echo failed
  fi
  return 1
}

# Apply needs to distinguish a fetched ref from a failed fetch or a dirty skip.
prefetch_rc() {
  local f="$tmpdir/pf.$(basename "$1").rc" rc=0
  [[ -f "$f" ]] && read -r rc <"$f"
  printf '%s' "$rc"
}

# A repo and its subtrees touch the same working tree, so apply them in order;
# different repos don't, so the jobs that call this run concurrently.
apply_repo_and_subtrees() {
  local repo=$1 rc=0 prefetch_status
  prefetch_status=$(prefetch_rc "$repo")
  apply_repo "$repo" "$prefetch_status" || rc=1
  [[ "$prefetch_status" == 1 ]] && return 1
  apply_subtrees "$repo" || rc=1
  return $rc
}

# Declared sibling repo names across all installer layers' repos.conf (root
# actual + public template), deduped — mirrors dotfiles_install.py's load_repos
# so sync and install agree on the repo set. The public conf is absent in a
# public-only clone (its content is the root conf there); skipped when missing.
declared_repos() {
  local -A seen
  local conf name _
  for conf in ~/repos/dotfiles/repos.conf ~/repos/dotfiles/public/repos.conf; do
    [[ -f "$conf" ]] || continue
    while read -r name _; do
      case "$name" in '#'*|'') continue ;; esac
      [[ -n "${seen[$name]:-}" ]] && continue
      seen[$name]=1
      printf '%s\n' "$name"
    done < "$conf"
  done
}

# Sibling repos whose repos.conf line carries a links= table — install creates
# their symlinks from their own content (dotfiles_install.py's repo_link_layers),
# so a pull that moves one means install must relink. Deduped across both confs,
# like declared_repos. A root line without links= drops the public line's table at
# install but still lists the repo here, at worst a redundant relink. Optional
# conf args override the defaults (for tests).
link_repos() {
  local -A seen
  local conf name _ rest
  local confs=("$@")
  [[ ${#confs[@]} -gt 0 ]] || confs=(~/repos/dotfiles/repos.conf ~/repos/dotfiles/public/repos.conf)
  for conf in "${confs[@]}"; do
    [[ -f "$conf" ]] || continue
    while read -r name _ _ rest; do
      case "$name" in '#'*|'') continue ;; esac
      case " $rest " in *" links="*) : ;; *) continue ;; esac
      [[ -n "${seen[$name]:-}" ]] && continue
      seen[$name]=1
      printf '%s\n' "$name"
    done < "$conf"
  done
}

# --- 1. Prefetch every existing repo + subtree, in parallel (read-only) -------
# New siblings (declared by a not-yet-pulled dotfiles change) aren't on disk
# yet; install clones them after the gate, and a fresh clone needs no sync.
all_repos=(~/repos/dotfiles)
while read -r rname; do
  [[ -d ~/repos/$rname ]] && all_repos+=(~/repos/$rname)
done < <(declared_repos)

for repo in "${all_repos[@]}"; do
  ( rc=0; prefetch_repo "$repo" || rc=$?; printf '%s\n' "$rc" >"$tmpdir/pf.$(basename "$repo").rc" ) &
  prefetch_subtrees "$repo" &
done
wait

# --- 2. Dotfiles apply (gate). Re-exec on pull so the rest runs under the new
#        script. SYNC_RERAN guards against infinite re-exec — one level only. ---
cd ~/repos/dotfiles
before=$(git rev-parse HEAD)
apply_repo ~/repos/dotfiles "$(prefetch_rc ~/repos/dotfiles)" || SYNC_ISSUES=1
after=$(git rev-parse HEAD)
if [[ "$before" != "$after" ]]; then
  if [[ -n "${SYNC_RERAN:-}" ]]; then
    echo "dotfiles changed again after rerun — bailing to avoid loop" >&2
    exit 1
  fi
  echo "dotfiles updated — re-running sync"
  rm -rf "$tmpdir"            # exec won't fire the EXIT trap; clean up now, but keep the ssh master warm for the rerun
  SYNC_RERAN=1 exec "$0" "$@"
fi

# --- 3. Install — links new files, clones any newly-required sibling repos. ----
# The installer is Python and can't install Python (chicken-and-egg). It's the one
# prerequisite sync can't provide for itself, so error out with a hint rather than
# guess a package manager; everything else the installer provisions.
if ! command -v python3 >/dev/null 2>&1; then
  echo "error: python3 not found — required to run the installer." >&2
  echo "Install it with your package manager (e.g. sudo apt-get install -y python3), then re-run." >&2
  exit 1
fi
~/repos/dotfiles/dotfiles_install.py

# Re-collect siblings: install may have just cloned new ones (already current).
other_repos=()
while read -r rname; do
  [[ -d ~/repos/$rname ]] && other_repos+=(~/repos/$rname)
done < <(declared_repos)

# Snapshot each links= repo's HEAD before the apply below mutates it. install
# linked these from their pre-apply content above; one that moves needs relinking
# once the apply has brought it current — done after the apply, below.
link_heads_before=()
while read -r rname; do
  [[ -d ~/repos/$rname/.git ]] || continue
  link_heads_before+=("$rname:$(cd ~/repos/$rname && git rev-parse HEAD 2>/dev/null || echo none)")
done < <(link_repos)

# --- 4. Apply siblings (ff/push + subtrees) and dotfiles' own subtrees in
#        parallel. Each job buffers output (concurrent writes to one stream
#        would interleave) and records its exit code; we replay in submission
#        order and fold the codes into SYNC_ISSUES. ---
outs=()
n=0

run_job() {
  local out=$1; shift
  local rc=0
  "$@" >"$out" 2>&1 || rc=$?
  printf '%s\n' "$rc" >"$out.rc"
}

submit() {
  local out="$tmpdir/job$n"
  outs+=("$out")
  n=$((n + 1))
  run_job "$out" "$@" &
}

# Refresh Claude ahead of the panes (host first, then every running lab). It sits
# after the re-exec gate, so a dotfiles pull can't double-run it and race the
# shared docker volume, and after install, so the workspace's Taskania pane can
# take the host marker as its new binary having landed. Its rc folds into
# SYNC_ISSUES like any other job — a failed update holds the strip — and the lab
# updates keep the strip open until the fleet is current.
submit claude-update.sh
for repo in "${other_repos[@]}"; do
  submit apply_repo_and_subtrees "$repo"
done
submit apply_subtrees ~/repos/dotfiles
wait

for out in "${outs[@]}"; do
  cat "$out"
  job_rc=0
  read -r job_rc <"$out.rc" || true
  [[ "$job_rc" == 0 ]] || SYNC_ISSUES=1
done

# A links= repo that moved was linked from stale content above; relink now that
# every sibling is current. Conditional + idempotent: ordinary syncs (only
# tasks/context moving) don't re-run install, and the re-run only does real work
# where content changed. --no-provision: prereqs were already ensured above.
relink=0
if [[ ${#link_heads_before[@]} -gt 0 ]]; then
  for entry in "${link_heads_before[@]}"; do
    rname=${entry%%:*}
    after_head=$(cd ~/repos/$rname && git rev-parse HEAD 2>/dev/null || echo none)
    [[ "${entry#*:}" != "$after_head" ]] && relink=1
  done
fi
if [[ "$relink" == 1 ]]; then
  echo "links repo updated — re-running install"
  ~/repos/dotfiles/dotfiles_install.py --no-provision || SYNC_ISSUES=1
fi

# A run reached the end (clean or dirty) — record its status in the done-marker so
# a `go` bootstrap waiting on it reattaches labs either way and learns the
# outcome. Writing (not touch) both freshens the mtime --wait keys on and carries
# the status. Runs that abort earlier (no python, re-exec loop) leave it untouched
# on purpose: the waiter times out.
echo "$SYNC_ISSUES" > "$SYNC_DONE_MARKER"
# The sweep outlives the multiplexed SSH master the EXIT trap closes.
GIT_SSH_COMMAND=$SYNC_SSH_BASE setsid sweep.sh </dev/null >/dev/null 2>&1 &
exit $SYNC_ISSUES
