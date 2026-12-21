---
allowed-tools: Bash(taskania *),Read(~/repos/tasks/**)
description: Pick the next groomed task from planned/ and implement it
---

Pick a groomed task from `planned/` and implement it from its snapshotted plan. The task file plus the context store is your entire brief.

Codex implements by default. With `--claude` in the arguments, Claude does: pass the flag on to every `/forkwc-implement` call below.

1. **List.** Run `taskania list --status planned` to see groomed tasks (highest priority first). Skip when an id was given.

2. **Pick.** An id in the arguments (`039`, `039-some-slug`, or the filename `N039-some-slug`) names the task: resolve it to the filename in `planned/` and go straight to step 3. Otherwise take the first one, or the one the user names.

3. **Claim.** Run `taskania claim <filename>` — syncs, moves planned/ → active/, commits, outputs task content.

4. **Orient.** Read the task file — the recorded plan and status sections are your brief. Read the referenced GLOSSARY.md / ADRs. If the brief has a genuine gap that blocks implementation, surface it to the user before writing code rather than guessing — a well-groomed task shouldn't have one, so a gap is a signal worth raising.

5. **Implement.** Invoke `/forkwc-implement`. The fork it dispatches takes the plan, the orientation above, and any steer the user has given from this conversation, implements the plan, proves the tests red-green, and returns the decisions the diff can't show. The reading and build output stay behind in the fork, so the review and handoff below run on a context that carries no implementation baggage. If it returns a question instead of an implementation, the plan had a gap — take it to the user, then dispatch again. If it returns local CI red, take that to the user too instead of starting review.

6. **Deep review.** Invoke `/fork-review` with just the task filename: reviewing the diff on its own terms is what makes it an independent check. It reviews the diff cold and returns conformance gaps and the judgment calls that survived Apply/Drop/Ask.

   If the return opens with `Conformance: rejected`, invoke `/forkwc-implement` once with the rejected criteria as the fix round's input. Handle a question or local CI red in its return as in step 5. Then run `/fork-review` again in full with the task filename. Carry the second review's Ask list and conformance lines to handoff, and sum the fixed counts; if its conformance reviewer returned no report, carry the first review's rejected items too, marked unverified. A second rejection goes to handoff, not a second lap. An indeterminate verdict goes straight to the remaining steps.

   The verdict is for the tree the reviewers read. Fixes applied by that review fork or by step 7 change no plan item, so they don't reopen it.

7. **Local CI.** After review, run `LOCAL_CI_CALLER=post-review local-ci` with Bash's `run_in_background: true` and wait for its completion notification. Slow local CI can exceed the foreground timeout. Exit 3 means the project has no local CI, so skip this step. Green prints one line. On red, invoke `/forkwc-implement` with prek's output as the plan (a fix that changes no behaviour owes no new test), then rerun in the background. Never fix inline. If still red after two rounds, hand off anyway.

8. **Hand off.** Filter the review's judgment calls before showing any. It came in cold, so drop what this conversation already settled — you hold the steers it never saw — and drop what you can now answer yourself. Often nothing survives; that's a clean handoff, not a thin one. Open with one line of counts carried up from the deep review — items fixed — e.g. `Deep review: 2 items fixed.`

   Immediately after the counts, if the final verdict is rejected or indeterminate, carry the `Conformance:` line and its items, rejected first, then indeterminate. Leave indeterminate items for the user to check by hand. If local CI is still red, add one line naming the red hook; green adds nothing — no pass lines, test counts or snapshot output.

   Then whatever survived the filter, since the handoff is where the user enters the loop: a numbered list (so the user can refer to one by number), each as `file:line — one-line description — proposed fix — strongest case against`. Then summarize the implementation as a whole — the net of everything since you began implementing, folding the review's fixes into a single picture rather than reporting only the step that finished last. Nothing more — do NOT run `/complete-task` or suggest it, and do NOT announce that you're leaving the task in `active/` or that you're not completing it — leaving it there is the silent default; narrating the non-action is noise. What follows is the user's feedback, handled by step 9, then possibly PR creation, review cycles, and merge. Task stays in `active/` until the user explicitly says it's done (typically after the branch is merged into main/master) and runs `/complete-task` themselves.

9. **Revise.** Follow @~/.claude/prompts/revise-step.md
