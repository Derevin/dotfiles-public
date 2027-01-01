---
description: Review a light task's branch in a fork, by one Opus reviewer with no fan-out
context: fork
background: false
agent: general-purpose
model: opus  # the one reviewer, where /fork-review orchestrates on Sonnet
effort: medium
argument-hint: [task-filename]
---

Run the deep review in isolation, as one reviewer: read `~/.claude/commands/fork-review.md` and follow it with these arguments: `$ARGUMENTS --light`
