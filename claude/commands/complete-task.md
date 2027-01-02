---
allowed-tools: Bash(task-complete.sh *)
description: Mark a task as completed — the argument, else the lab's own. Invoke only as a step of another skill, never standalone
argument-hint: [task]
---

Complete one active task.

1. **Summarize.** Write a brief Resolution summary.
2. **Complete.** Feed the summary on stdin to `task-complete.sh [<task>]`. If this conversation just landed a detached HEAD and knows the branch name, pass `--branch <name>` before the task. Report any failure. If completion succeeded but cleanup failed, continue with the project rules.
3. **Project rules.** Apply the project's instructions for a change to `done`. Report any failure.
4. **Sign off.** In a lab whose task is done, end with a fresh paragraph: "You can drop this lab."
