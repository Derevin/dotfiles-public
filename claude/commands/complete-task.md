---
allowed-tools: Bash(taskania *),Bash(task-cleanup-branch.sh),Bash(lab-current.sh),Bash(git *),Bash(gh *),Read(~/repos/tasks/**),Edit(~/repos/tasks/**)
description: Mark a task as completed — the argument, else the lab's own. Invoke only as a step of another skill, never standalone
argument-hint: [task]
---

Complete one active task.

1. **Find.** The task id comes from the argument (`055`, `055-some-slug`, `N055-some-slug`), else from the lab name `lab-current.sh` prints (`hlab-055-…` → `055`). Its filename is the matching line of `taskania list --status active --ids`. No match: ask the user which.

2. **Branch.** Run `git branch --show-current`. Empty means detached HEAD: a local merge already landed the work and deleted the branch. Its name is the one the merge's output named, when this conversation ran the merge. Otherwise take it from the newest line of `git reflog --format=%gs` that reads `checkout: moving from <branch> to HEAD`; later lines may come from another worktree's merge fast-forwarding this one.

3. **PR check.** Detached HEAD: skip — a local merge has no PR. Otherwise run `gh pr view --json state -q .state`. If a PR exists and its state is not `MERGED`, stop and tell the user. If no PR exists, continue.

4. **Resolve.** Read the task file at `~/repos/tasks/<project>/active/<filename>` (`<project>` from `taskania project`). Append a `## Resolution` section: brief summary, branch name (step 2), PR link if any.

5. **Done.** Run `taskania done <filename>` — moves to done, commits, pushes.

6. **Project rules.** If the project instructions say what to do when a task changes status, do it for `done` now. A failure doesn't stop the remaining steps; report it.

7. **Cleanup.** Detached HEAD: skip — the merge already deleted the branch. Otherwise run `task-cleanup-branch.sh` — detaches to `origin/<base>` and deletes the task branch. Refuses if PR isn't merged.

8. **Offer the drop.** Run `lab-current.sh`. If it prints a name, print `lab-drop.sh <name>` for the user to paste — do NOT run it. Dropping is irreversible and always theirs to trigger.
