---
allowed-tools: Bash(taskania *),Read(~/repos/tasks/**),Edit(~/repos/tasks/**)
description: Pick the next todo task, grill it to an agreed plan, and park it in planned/
disable-model-invocation: true
---

Groom the next task: pick it, grill it to an agreed plan, snapshot that plan, and park it in `planned/` — stopping at the agreed plan, not implementing. An implementer picks it up later via `/implement-task`, possibly in another pane with no access to this conversation — so the snapshot must stand on its own.

1. **List.** Run `taskania list --status todo` to see available tasks. Skip when an id was given.

2. **Pick.** An id in the arguments (`039`, `039-some-slug`, or the filename `N039-some-slug`) names the task: resolve it to the filename in `todo/` and go straight to step 3. Otherwise take the first one (highest priority). If it has `Depends:`, check if those IDs exist in done/ (use `taskania list --status done` or read the file).

3. **Claim.** Run `taskania claim <filename>` — syncs, moves to planning/, commits, and outputs task content.

4. **Frame.** Read the task file. The body is the framing: go straight to step 5, no recap. A **reminder-only task** (just `# Title`, no real body) is the one stop: you have zero context, so don't explore the codebase, propose a plan, or guess intent — ask the user what it's about and wait. Their answer is the framing.

5. **Recon.** Dispatch one `recon` subagent, seeded with the step-4 framing: which files and modules the change would touch, how that area behaves today, whether existing tests exercise that behaviour and which test harness the area has, existing patterns or prior art for this kind of change, anything in the code that contradicts the task's premise. A compact brief, not file dumps. Grilling mandates looking facts up rather than asking the user for them; front-loading that keeps the interview from stalling on greps and keeps the dumps out of a conversation that has to stay coherent for many turns. Targeted lookups mid-grill still happen inline — recon doesn't replace them. Skip only when you already know exactly which files change and why. Narrate nothing at the user here: recon is a tool call, not a preamble.

6. **Grill.** Invoke `/grill-me-with-docs`, handing it the step-4 framing and the recon brief. It interviews the user about scope and design until you reach a shared plan. Don't proceed until the user is satisfied.

7. **Wait for go.** Don't snapshot a half-agreed plan. Grilling's closing checkpoint puts the plan and the doc writes in one message — a clear yes on the plan half unlocks step 8, anything less reopens the grill. Don't re-ask after the docs commit.

8. **Snapshot.** Invoke `/forkwc-update-task`. It inherits the grill, records the agreed plan and acceptance criteria as a self-sufficient brief, then returns one line. The git reads, the file re-reads, and the commit die in the fork.

9. **Cold-read.** Invoke `/fork-cold-read`, passing the task filename as its argument: forked, it puts a context-free reader on the brief and returns the gaps and plan findings that survive triage. The reader's report and the triage stay in the fork. Answer each returned gap into the task file yourself — the fork returns questions rather than filling them because you hold the grill and it doesn't. Leave those edits uncommitted; `taskania planned` sweeps them into the park commit. A gap you can't answer means the plan wasn't final after all: take it to the user, then run the cold read again. Close each plan finding by its kind:

   - `coverage` or `vague`: when the grill settled the answer, fix the task file yourself — add the missing criterion or step, or swap the vague word for the agreed measure. Otherwise it is a gap you can't answer.
   - `ADR conflict`: change the plan until it fits the record. Never edit the record to fit the plan, and don't park with the conflict open. When the change undoes something the user agreed, or they may want the record superseded, take it to them.
   - `risk`: a decision gap. Put it to the user as a grill round, decision tiers applying, fold the answer into the plan, then run the cold read again.

   Codex does the read by default; with `--claude` in this command's arguments, pass the flag on, `/fork-cold-read <filename> --claude`, for a Claude reader. If it returns a Codex failure instead of gaps and plan findings, stop and report it to the user; don't park.

   If an answer changes the plan, refresh `## Acceptance` under the snapshot rules in `~/.claude/commands/update-task.md`.

10. **Park.** Run `taskania planned <filename>` to move the task into `planned/`. Stop there: do NOT implement, do NOT run `/complete-task`. Tell the user it's parked in `planned/`, ready for `/implement-task`.
