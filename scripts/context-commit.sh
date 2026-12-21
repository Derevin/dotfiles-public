#!/usr/bin/env bash
set -euo pipefail

usage() { echo 'Usage: context-commit.sh [--project NAME | --tiers | --scouting] "<message>"'; }

if [[ "${1:-}" == "--help" ]]; then
    echo "Commit every pending edit in the project's directory (fine if that includes another session's edits or an earlier commit already took yours) or a root record (TIERS.md, SCOUTING.md), and publish pending commits."
    usage
    exit 0
fi

if [[ ${1:-} == --tiers || ${1:-} == --scouting ]]; then
    [[ $# == 2 ]] || { usage >&2; exit 1; }
    [[ $1 == --tiers ]] && path=TIERS.md || path=SCOUTING.md
    shift
else
    if [[ ${1:-} == --project ]]; then
        [[ $# == 3 ]] || { usage >&2; exit 1; }
        project=$2
        shift 2
    else
        [[ $# == 1 ]] || { usage >&2; exit 1; }
        project=$(find-project.sh)
    fi

    case "$project" in
        ''|.|..|.[gG][iI][tT]|*/*|*\\*)
            echo "context-commit: project must name a single directory in the context store." >&2
            exit 1
            ;;
    esac
    path=$project/
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/context-sync.sh"
context_open

tracked=$(git --literal-pathspecs ls-files -- "$path")
if [[ $path == */ && ! -d $path && -z $tracked ]]; then
    echo "context-commit: project '${path%/}' has no directory in the context store." >&2
    exit 1
fi
if [[ $path != */ && ( -d $path || ( -n $tracked && $tracked != "$path" ) ) ]]; then
    echo "context-commit: $path must be a file in the context store." >&2
    exit 1
fi

changes=$(git --literal-pathspecs status --porcelain --untracked-files=all -- "$path")
staged=
if [[ -n "$changes" ]]; then
    if [[ -e $path || -L $path || -n $tracked ]]; then
        git --literal-pathspecs add -A -- "$path"
    fi
    staged=$(git --literal-pathspecs diff --cached --name-only -- "$path")
fi
if [[ -n "$staged" ]]; then
    git --literal-pathspecs commit --only -m "$1" -- "$path"
elif [[ $path == */ ]]; then
    printf 'context-commit: nothing pending in %s — fine if an earlier commit already took your edits.\n' "$path"
fi

if ! context_sync; then
    echo "context-commit: pending commits are local. Rerun context-commit.sh to retry." >&2
    exit 1
fi
