---
allowed-tools: Bash(taskania *),Read(~/repos/tasks/**)
description: Plan a todo task in a subagent, relay its always-ask questions, then implement it through to the handoff
disable-model-invocation: true
---

Take a task from `todo/` to an `/implement-task` handoff. The planner uses the shared decision tiers. The user answers always-ask questions here and can set tier overrides for future rounds.

1. **Pick.** An id in the arguments (`039`, `039-some-slug`, or the filename `N039-some-slug`) names the task: resolve it to the filename in `todo/`. Otherwise run `taskania list --status todo` and take the first. If it has `Depends:` and any of those IDs is missing from `done/`, stop and report which.

2. **Claim.** Run `taskania claim <filename>` — moves it to `planning/`, commits, outputs the task content.

3. **Frame.** The body is the spec: go straight to step 4, no recap. A **reminder-only task** (just `# Title`, no real body) is the one stop: ask the user what it's about and wait. Their answer is the framing.

4. **Plan.** Spawn one `general-purpose` subagent with `model: "fable"` and `effort: "medium"`, `/plan-task`'s lab settings — `model: "opus"` instead when `fable-usage.sh` prints more than 95. Prompt it: *Invoke `/yolo-plan` and follow it.*, then the task filename, `--claude` if this command's arguments carry it, and the user's step-3 framing if there was one. Keep its agent ID.

   - On `Ask:`, use the question text after `Ask:` verbatim as your whole reply, keeping the headlines, bodies, and formatting. Wait for the user. Apply the tier reply rule in `~/.claude/prompts/grill-round.md` here, including writing and publishing any overrides. Reask any Q still open. Once every Q has an answer or agreement to take its recommendation, send those answers by Q number to the same agent via `SendMessage` to its ID. Wait for its completion notification, then handle its next return the same way.
   - On `Bail:`, show the reason and stop. The task stays in `planning/`.
   - On `Parked:`, carry the S headlines and docs into the handoff.

5. **Implement.** Invoke `/implement-task <filename>`, passing on `--claude` if this command's arguments carry it, and follow it through. At its **Hand off**, after **Verified behaviour** and before **Rulings** and the numbered list, put the planner's S headlines with their `S<n>` labels under **Decided for you**. Omit the heading when there are no S headlines. List the docs under **Docs written**, one line each, for the user to veto. In **Revise**, revert a vetoed doc via `context-commit.sh`.
