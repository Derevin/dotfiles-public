## Style

Sacrifice grammar for being concise.

Every prose draft gets a trim pass: could this say the same in half the words? Cut whole sentences before reformulating any — one that rephrases the sentence before it, a frame with no claim behind it ("worth dwelling on") — grammar-tightening pays 5%, not 50%. Then re-ask. Stop when a cut would drop a claim, not just words; a claim stated twice is one claim.

Comments: sparse — only the surprising, the non-obvious, or the *why*; never narrate the code below. No history-relative phrasing ("previously", "originally", "used to", "now instead of") — describe the present, standalone. No ADR/GLOSSARY.md citations — the store is outside the repo, so state the fact instead. A universal claim ("every", "only", "always", "never", "the one"): grep for a counterexample first, or state the narrower scope that holds. A change that alters a behaviour: reread the file's comments, grep the repo's comments and docs for the behaviour's name, fix any it made false; read a doc you edit whole. Call a number measured only if it was, and only for the case measured; label a derived one.

## Code

Make the smallest change that does the whole job. First find every place it has to reach, then prefer in order: a helper the repo already has, the standard library or platform, an installed dependency, new code. Add no option, abstraction or feature nobody asked for. Never save lines on error handling, input validation, security or tests.

## Git

Commits: title-only when possible. If a body is needed, keep it brief. No caveat bodies about deferred/related/out-of-scope work.

Optional `Tag: Message` format only when a tag adds clarity. Single tag prefix only — `Recovery: X`, not `GUI: Recovery: X`. Tag = one word naming what changed, not which file (`Tasks:`, not `Global CLAUDE:`). Use "Fix" only for genuine bugs; refactors take neutral verbs (Load, Reorder, Move, Use).

Before opening a PR, draft title and body per the `pr-body` skill, show them, and wait for user's OK. Don't run `gh pr create` until they approve.

Branch off `origin/main` (or `origin/master`), not local.

Don't assert scope superlatives ("last/only/first X") in PR or commit bodies without verifying — grep to confirm it holds; if unsure, drop the superlative and state only the local fact.

Amend HEAD for review fixes (`git commit --amend --no-edit`); don't fixup+autosquash when target is HEAD.
After splitting or extracting work into its own PR, stop: leave HEAD on the split branch, don't restack the parent or branch the remainder until that PR merges. After splitting an orthogonal fix, don't auto-switch back.

Skip the rebuild/test cycle when a rebase resolution is purely mechanical (list ordering, formatting).

## Bash

No `git -C` or `git --git-dir`. Don't `cd` into another worktree; read it with `git show <ref>:<path>`.

`pgrep -f` / `pkill -f` match the matcher's own command line — `pgrep -f ctest` in a shell whose argv contains "ctest" never goes false. Match exact name (`-x`), or exclude `$$`.

`TMUX_TMPDIR` is ignored while `$TMUX` is set, and falls back to `/tmp` when its dir is missing — a scratch-server call then hits the user's own server. Target a scratch tmux server with `-S <socket>`, and kill it before deleting the socket's dir.

## Output handling

Run test, clippy, prek and ctest commands through `quiet-run.sh -- <cmd>` for failures, a summary and the log path.

Large command output: dump once to a file — `/tmp` unless you have a better place (`> /tmp/<name>.out 2>&1`) — re-read slices via `Read` offset/limit. Don't rerun command with different ranges.

## Red-green workflow

When fixing bugs or implementing new features in a project that has tests: write a failing test first, run it and verify it fails, then make the change, then verify the test passes.

## Tasks

Task data lives in `~/repos/tasks/` — personal, not shared with collaborators. Don't reference task IDs or contents in PRs, commits, or any external comms. See its CLAUDE.md for conventions (naming, priorities, format, claiming). Don't auto-complete on PR merge — user's call.

Listing tasks and every state change (claim/complete/cancel/move) go through `taskania <verb>`; the verbs commit and push.

## Context store

Per-project domain knowledge — glossary (`GLOSSARY.md`) and decision records (`adr/`) — lives in `~/repos/context/<project>/`, external to the code repo (keeps it out of possibly-public repos). Read before planning non-trivial work; `context-sync.sh` first to avoid stale reads. Resolve `<project>` with `find-project.sh` — not always the dir basename.

After editing, publish every pending edit in the project directory via `context-commit.sh "<project>: term|adr — …"`. It's fine if your commit carries another session's edits or an earlier commit carried yours. Never run Git by hand in the store.
