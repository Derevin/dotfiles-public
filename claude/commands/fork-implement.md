---
description: Implement the claimed task in a cold fork from the task file and a handoff — what `/forkwc-implement` dispatches once the conversation is too big to inherit
context: fork
background: false
agent: general-purpose
model: opus  # lab sessions that dispatch it run on Sonnet
---

You start cold: you did not inherit the conversation that agreed the plan. Your brief is the claimed task file, the context store, and a handoff from that conversation, which carries whatever the task file doesn't hold — up to the whole plan. The argument's first line is the task's filename; everything after it is the handoff:

$ARGUMENTS

Where the handoff and the task file disagree, the handoff is newer.

**Find.** Run `task-brief.sh <filename>` first. Use its task text and context directory. Do not reread the task file.

Then invoke `/implement-loop` and follow it.
