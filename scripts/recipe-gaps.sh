#!/usr/bin/env bash
set -euo pipefail

usage() { echo 'Usage: recipe-gaps.sh < gaps (one per line)'; }
case ${1:-} in
    --help|-h)
        echo 'Add exercise recipe gaps and publish them to the context store.'
        usage
        exit 0 ;;
esac
[[ $# == 0 ]] || { usage >&2; exit 2; }
project=$(find-project.sh) || { echo 'recipe-gaps.sh: find-project.sh failed' >&2; exit 1; }
case $project in
    ''|.|..|.[gG][iI][tT]|*/*|*\\*)
        echo 'recipe-gaps.sh: project must name a single context directory' >&2
        exit 1 ;;
esac
context="$HOME/repos/context/$project"
[[ -d $context ]] || { printf 'recipe-gaps.sh: no context directory at %s\n' "$context" >&2; exit 1; }

python3 - "$context/EXERCISE.md" "$project" 3<&0 <<'PY'
import os
from pathlib import Path
import subprocess
import sys

recipe = Path(sys.argv[1])
project = sys.argv[2]
heading = f"# Exercise recipe — {project}\n\n".encode()

def publish():
    try:
        run = subprocess.run(
            ["context-commit.sh", f"{project}: exercise — recipe gaps"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
            stdin=subprocess.DEVNULL,
        )
    except OSError as error:
        return str(error)
    if run.returncode:
        return run.stdout.strip() or f"exit {run.returncode}"
    return None

def undo(original, written, added):
    try:
        current = recipe.read_bytes()
    except FileNotFoundError:
        return
    if current == written:
        if original is None:
            recipe.unlink()
        else:
            recipe.write_bytes(original)
        return

    # A publish may have brought in other edits. Remove one copy of each
    # appended line, keeping the rest of the file as it stands.
    lines = current.split(b"\n")
    for pos in range(len(lines) - 1, -1, -1):
        if lines[pos] in added:
            added.remove(lines.pop(pos))
    recipe.write_bytes(b"\n".join(lines))

def main():
    try:
        original = recipe.read_bytes()
    except FileNotFoundError:
        original = None
    content = original if original is not None else heading
    seen = set(content.split(b"\n"))
    added = []
    with os.fdopen(3, "rb") as gaps:
        for line in gaps:
            gap = line.rstrip(b"\r\n")
            bullet = b"- " + gap
            if gap.strip() and bullet not in seen:
                seen.add(bullet)
                added.append(bullet)
    if not added:
        print("Recipe gaps added: 0")
        return 0

    separator = b"\n" if content and not content.endswith(b"\n") else b""
    appendix = b"\n".join(added) + b"\n"
    if original is None:
        with recipe.open("xb") as file:
            file.write(heading + appendix)
    else:
        with recipe.open("ab") as file:
            file.write(separator + appendix)

    error = publish()
    if error is None:
        print(f"Recipe gaps added: {len(added)}")
        return 0
    print(f"recipe-gaps.sh: context-commit.sh failed: {error}", file=sys.stderr)
    undo(original, content + separator + appendix, set(added))
    error = publish()
    if error is not None:
        print(f"recipe-gaps.sh: rollback publish failed: {error}", file=sys.stderr)
        print("The context store may still hold them unpublished, or hold their undo unpublished.", file=sys.stderr)
    return 1

try:
    sys.exit(main())
except OSError as error:
    sys.exit(f"recipe-gaps.sh: {error}")
PY
