---
allowed-tools: Bash(taskania *),Read(~/repos/tasks/**),Edit(~/repos/tasks/**)
description: Take a todo task through to the handoff — planned in a subagent that relays its always-ask questions, or straight to implementation when it's light
disable-model-invocation: true
---

Take a task from `todo/` to an `/implement-task` handoff. The planner uses the shared decision tiers. The user answers always-ask questions here and can set tier overrides for future rounds.

1. **Pick.** An id in the arguments (`039`, `039-some-slug`, or the filename `N039-some-slug`) names the task: resolve it to the filename in `todo/`. Otherwise run `taskania list --status todo` and take the first. If it has `Depends:` and any of those IDs is missing from `done/`, stop and report which.

2. **Claim.** Run `taskania claim <filename>` — moves it to `planning/`, commits, outputs the task content.

3. **Frame.** The body is the spec: go straight to step 4, no recap. A **reminder-only task** (just `# Title`, no real body) is the one stop: ask the user what it's about and wait. Their answer is the framing.

4. **Size.** Decide from the task's text and at most a few greps which tier the task runs in. `--full` in this command's arguments settles it as full.

   **Full** gets every step. It meets any line below:

   - A mistake is hard to undo: data migration, publishing, permissions or secrets.
   - Correctness hangs on concurrency or a state machine.

   **Light** skips the planner and most of the checks after implementation. It is not full and meets every line below:

   - About 300 changed lines or fewer, tests included, in one area.
   - The body says what should change. For a bug, its cause is known.
   - No open choice that `~/.claude/prompts/grill-round.md` would tier always ask.

   **Medium** is everything else, and the answer when in doubt between light and medium. It skips the cold read, the optional reviewers, the verifier and the lessons learned step.

   For a bug, grep for the same fault elsewhere before you decide. Each place that has it joins the change and counts toward the size, unless an open task (`taskania list`) already covers it.

   For a light task, write into the task file a short `## Plan` (the files, the change, the test that proves it) and one to three criteria under `## Acceptance`, per the rules in `~/.claude/commands/update-task.md`. Run `taskania planned <filename>`, skip step 5 and pass `--light` in step 6.

5. **Plan.** Spawn one `general-purpose` subagent with `effort: "medium"` and `model: "opus"`, or for a full task `model: "fable"` unless `fable-usage.sh` prints more than 95. Prompt it: *Invoke `/yolo-plan` and follow it.*, then the task filename, `--full` for a full task, `--claude` if this command's arguments carry it, and the user's step-3 framing if there was one. Keep its agent ID.

   - On `Ask:`, use the question text after `Ask:` verbatim as your whole reply, up to any `Drafted:` line, keeping the headlines, bodies, and formatting. What follows `Drafted:` is for you: the plan is already written on the recommendations. Wait for the user. Apply the tier reply rule in `~/.claude/prompts/grill-round.md` here, including writing and publishing any overrides. Reask any Q still open. When there was a `Drafted:` line and every answer takes its recommendation, don't wake the planner, which would reload its whole context: run `taskania planned <filename>` and go on as for `Parked:`, with the lines below `Drafted:`. Otherwise, once every Q has an answer or agreement to take its recommendation, send those answers by Q number to the same agent via `SendMessage` to its ID. Wait for its completion notification, then handle its next return the same way.
   - On `Bail:`, show the reason and stop. The task stays in `planning/`.
   - On `Parked:`, carry the S headlines and docs into the handoff.

6. **Implement.** Invoke `/implement-task <filename>`, with `--light` for a light task or `--full` for a full one, passing on `--claude` if this command's arguments carry it, and follow it through. At its **Hand off**, when a planner ran, put its S headlines with their `S<n>` labels first under **Decided for you**. Put the docs on the `Docs written:` pointer line by name only — the glossary term or the ADR file — for the user to veto. In **Revise**, revert a vetoed doc via `context-commit.sh`.
