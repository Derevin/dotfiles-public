---
allowed-tools: Bash(review-diff.sh*),Bash(fork-collect.sh*),Read
description: Review current branch changes
effort: medium
argument-hint: [task-file]
---

Review the current branch's diff against its merge base. Works offline — no PR needed. The optional argument is the path of the task file the diff is meant to satisfy.

## Steps

1. **Gather changes.** Run exactly `review-diff.sh` (no arguments, no fallbacks, no shell wrappers) to get the commit log and full diff. The script handles merge-base discovery internally.

1a. **Read project domain docs.** Resolve `<project>` via `find-project.sh`. If `~/repos/context/<project>/GLOSSARY.md` (or `GLOSSARY-MAP.md` + per-context files) exists, read it and note any terms the diff renames, repurposes, or contradicts. If `adr/` exists, skim for decisions the diff might violate. Hold these findings for step 3. Skip silently if the context store doesn't exist.

2. **Dispatch subagent reviewers.** Launch these reviewers in parallel, passing each the full `review-diff.sh` output — except **codex-reviewer**, which fetches the diff itself and takes only its report path:

   - **code-reviewer** — readability, naming, dead code, code smells
   - **architecture-reviewer** — where responsibility sits, mixed layers, module coupling, seam contracts
   - **perf-reviewer** — algorithmic complexity, repeated work, blocking calls, resource cleanup
   - **test-reviewer** — changed behaviour that could regress with no test failing: missing, weak, and stale tests, flaky patterns
   - **silent-failure-reviewer** — swallowed errors, broad catches, unjustified fallbacks; its report is `reports/silent-failure.md`
   - **security-reviewer** — injection, secrets, validation at entry, unsafe file and process handling
   - **comment-reviewer** — added comments and prose: private-ADR references, narration, bloat, history-relative phrasing
   - **codex-reviewer** — correctness, read by Codex (GPT) instead of Claude: a second vendor's opinion. Its report may say Codex was unavailable; that's no findings, not a failure

   Hand each reviewer these rules — except **codex-reviewer**, whose prompt in `codex-review.sh` carries its own copy:

   - Report only noteworthy findings, no praise.
   - Not findings: pre-existing code the branch neither introduced nor made worse; anything a linter, formatter, compiler, or type checker catches; nitpicks a senior engineer wouldn't raise; code that looks wrong but is correct once its callers are read; an issue the code explicitly silences, such as a lint-ignore with a reason.
   - Trace before claiming. A dangerous-looking pattern is not a finding until followed from where the value enters to where it is used. Similar code being wrong elsewhere proves nothing here. Don't grade severity up to make a finding land.
   - Label each finding's evidence: `SOURCE` with the `file:line` that shows it, or `REASONED` with what you could not confirm.

   With a task file argument, add **conformance-reviewer** to the same batch. Give it the full `review-diff.sh` output, the task file path, and `reports/conformance.md` as its report path. Skip the reviewer rules for it: it reports every acceptance criterion.

   Additionally, hand the **code-reviewer** this smell baseline to screen the diff against (Fowler, *Refactoring* ch.3) — beyond its generic brief. Each is a judgement call, not a hard rule: a documented repo or GLOSSARY.md convention overrides it, and skip anything tooling already enforces. Name the smell and quote the hunk.

   - **Mysterious Name** — a function/variable/type whose name doesn't reveal what it does or holds.
   - **Duplicated Code** — the same logic shape in more than one hunk or file.
   - **Feature Envy** — a method reaching into another object's data more than its own.
   - **Data Clumps** — the same few fields/params repeatedly travelling together.
   - **Primitive Obsession** — a primitive or string standing in for a domain concept that deserves a type.
   - **Repeated Switches** — the same switch/if-cascade on the same type recurring across the change.
   - **Shotgun Surgery** — one logical change forcing scattered edits across many files.
   - **Divergent Change** — one module edited for several unrelated reasons.
   - **Speculative Generality** — abstraction, params, or hooks added for needs the change doesn't have.
   - **Message Chains** — long `a.b().c().d()` navigation the caller shouldn't depend on.
   - **Middle Man** — a unit that mostly just delegates onward.
   - **Refused Bequest** — a subclass/implementer ignoring or overriding most of what it inherits.

   Dispatch the whole batch before collecting any, so they run concurrently. Hand each a report path — `reports/<perspective>.md` under your scratchpad — and require its final output be that path alone. A child's return lands in the top-level session, never in a dispatching fork: a returned body is both lost to the fork and dumped into the context it was forked to keep clean. A dispatching fork is not reliably notified when a child finishes and has no `TaskOutput`, so collect with `fork-collect.sh <reports-dir> <agentId>:code.md <agentId>:architecture.md ...`, pairing each id the Agent tool returned with the file you gave that reviewer. It waits for every entry to close, prints each report, and names any reviewer it gave up on or that closed without writing one. Sleeping or polling instead hangs until the user kills you.

2a. **Verify.** Dispatch one **finding-verifier** to try to refute every finding. Hand it the full `review-diff.sh` output, the path of every collected report except `conformance.md`, and `reports/verified.md` as its report path, then collect it the same way: `fork-collect.sh <reports-dir> <agentId>:verified.md`. Skip this step when no report but `conformance.md` holds a finding. It runs once: dispatch no second verifier and no reviewer again.

3. **Synthesize.** With a task file, place the whole conformance report under its own heading ahead of the findings. Keep the verdict and every criterion line. If collection gave up on that reviewer or it left no report, use `VERDICT: indeterminate` and `Reviewer returned no report.` under that heading and continue without a retry.

   Build the findings from `verified.md`, its entries, groups and verdicts; go back to the raw reports and the diff only for context to quote. Post each confirmed or unsettled finding with its verdict, evidence label, and any `pre-existing` or `tooling` note, plus what would settle an unsettled one; post only those you also deem noteworthy. Group by file, quote relevant diff context. Post a root-cause group once, under the file of its primary location, naming its other member locations. A raw-report finding that `verified.md` gives no verdict is posted from its report, marked `unverified`. Close the findings with one block of the refuted ones, a line each: `perspective — file:line — claim — evidence label: what refutes it`.

   If collection gave up on the verifier or it left no report, synthesize from the raw reports, mark every finding `unverified`, and add the line `Verifier returned no report.` Don't retry.

   Include any domain-term drift or ADR violations from step 1a. End with a short summary and suggested next steps.
