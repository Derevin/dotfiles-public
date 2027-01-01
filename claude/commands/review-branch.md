---
allowed-tools: Bash(review-diff.sh*),Bash(fork-collect.sh*),Read
description: Review current branch changes
effort: medium
argument-hint: [task-file] [--core]
---

Review the current branch's diff against its merge base. Works offline — no PR needed. The optional path argument is the task file the diff is meant to satisfy. `--core` is the cheaper line-up: no verifier subagent, and of the optional reviewers only security and codex, when triggered.

## Steps

1. **Gather changes.** Run `review-diff.sh > <scratchpad>/diff.txt` (no arguments, no fallbacks) and Read that file whole: it holds the commit log and the full diff, with each changed Rust, C++ and Python function shown in full. The script handles merge-base discovery internally.

1a. **Read project domain docs.** Once step 2 has dispatched, while the reviewers run: what you read before then, each fork carries. Resolve `<project>` via `find-project.sh`. If `~/repos/context/<project>/GLOSSARY.md` (or `GLOSSARY-MAP.md` + per-context files) exists, read it and note any terms the diff renames, repurposes, or contradicts. If `adr/` exists, skim for decisions the diff might violate. Hold these findings for step 3. Skip silently if the context store doesn't exist.

2. **Dispatch subagent reviewers.** Launch every always-run reviewer and each optional one you pick, in parallel, as **How to dispatch** below says:

   Always run:

   - **code-reviewer** — readability, naming, dead code, code smells
   - **test-reviewer** — changed behaviour that could regress with no test failing: missing, weak, and stale tests, flaky patterns; plus added tests that only echo the source
   - **silent-failure-reviewer** — swallowed errors, broad catches, unjustified fallbacks. Skip it when `review-diff.sh` prints `Error handling touched: no`, and name it with the optional ones you left out; its report is `reports/silent-failure.md`
   - **comment-reviewer** — added comments and prose: private-ADR references, narration, bloat, history-relative phrasing, claims the code contradicts; plus existing comments and docs the change made false

   Optional (with `--core`, only **security-reviewer** and **codex-reviewer**), each skipped unless you can name the hunk that meets its trigger. Judge from the diff you just read, without exploring further; in doubt, skip:

   - **security-reviewer** — injection, secrets, validation at entry, unsafe file and process handling. Run it when input someone else controls (network, downloaded files, another user) reaches changed code, or the diff touches secrets, permissions or privilege
   - **architecture-reviewer** — where responsibility sits, mixed layers, module coupling, seam contracts. Run it when the diff adds a module or public interface, moves responsibility between modules, or reworks several modules at once
   - **perf-reviewer** — algorithmic complexity, repeated work, blocking calls, resource cleanup. Run it when changed code runs per frame, per request, or over input with no small bound
   - **codex-reviewer** — correctness, read by Codex (GPT) instead of Claude: a second vendor's opinion. Run it when a wrong result is costly to undo, such as a data migration, or correctness hangs on concurrency or a state machine. Its report may say Codex was unavailable; that's no findings, not a failure

   Hand each reviewer these rules — except **codex-reviewer**, whose prompt in `codex-review.sh` carries its own copy:

   - Report only noteworthy findings, no praise.
   - Not findings: pre-existing code the branch neither introduced nor made worse; anything a linter, formatter, compiler, or type checker catches; nitpicks a senior engineer wouldn't raise; code that looks wrong but is correct once its callers are read; an issue the code explicitly silences, such as a lint-ignore with a reason.
   - Trace before claiming. A dangerous-looking pattern is not a finding until followed from where the value enters to where it is used. Similar code being wrong elsewhere proves nothing here. Don't grade severity up to make a finding land.
   - Label each finding's evidence: `SOURCE` with the `file:line` that shows it, or `REASONED` with what you could not confirm.

   With a task file argument, add **conformance-reviewer** to the same batch. Give it the task file path and `reports/conformance.md` as its report path. Skip the reviewer rules for it: it reports every acceptance criterion.

   Give the **code-reviewer** `~/.claude/prompts/smell-baseline.md` with the diff.

   **How to dispatch.** Reviewers that share a model share one reading of the diff where they can, since each separate one pays for it in full:

   - **test-, comment- and conformance-reviewer**, when you run on Sonnet: as forks of yourself, all in one message, right after you have read the diff and before you read anything else. `subagent_type: "fork"`, `description` the reviewer's name, and the prompt: *You are now the `<name>`, not the orchestrator. Read `~/.claude/agents/<name>.md` and follow it on the diff you already hold; don't open the diff again. `<the reviewer rules apply | the task file's path>`. Edit nothing but your report, `<report path>`, dispatch nobody, and return that path alone.* If a fork is refused, or you run on another model, dispatch the named agent with the path of `diff.txt`.
   - **code-reviewer**: the named agent, with the path of `diff.txt`. Unless silent-failure is skipped, also give it `reports/silent-failure.md` as the silent-failure report path: it forks that reviewer itself. Collect both files under its id. If `silent-failure.md` is missing or opens with `NOT RUN:`, dispatch the named **silent-failure-reviewer** and collect it before step 2a.
   - **codex-reviewer**: only its report path; it fetches the diff itself.
   - Every other reviewer: the named agent, with the path of `diff.txt`.

   Tell each: the changed functions are in the diff whole, so open a file only for what lies outside them, such as callers, callees and types.

   Dispatch the whole batch before collecting any, so they run concurrently. Hand each a report path — `reports/<perspective>.md` under your scratchpad — and require its final output be that path alone. A child's return lands in the top-level session, never in a dispatching fork: a returned body is both lost to the fork and dumped into the context it was forked to keep clean. A dispatching fork is not reliably notified when a child finishes and has no `TaskOutput`, so collect with `fork-collect.sh <reports-dir> <agentId>:code.md <agentId>:test.md ...`, pairing each id the Agent tool returned with the file you gave that reviewer. It waits for every entry to close, prints each report, and names any reviewer it gave up on or that closed without writing one. Sleeping or polling instead hangs until the user kills you.

2a. **Verify.** With `--core`, be the verifier yourself: once the reports are in, follow `~/.claude/agents/finding-verifier.md` on every finding outside `conformance.md` and write `reports/verified.md` as it describes. Otherwise dispatch one **finding-verifier** to try to refute every finding. Hand it the path of `diff.txt`, the path of every collected report except `conformance.md`, and `reports/verified.md` as its report path, then collect it the same way: `fork-collect.sh <reports-dir> <agentId>:verified.md`. Skip this step when no report but `conformance.md` holds a finding. It runs once: dispatch no second verifier and no reviewer again.

3. **Synthesize.** With a task file, place the whole conformance report under its own heading ahead of the findings. Keep the verdict and every criterion line. If collection gave up on that reviewer or it left no report, use `VERDICT: indeterminate` and `Reviewer returned no report.` under that heading and continue without a retry.

   Build the findings from `verified.md`, its entries, groups and verdicts; go back to the raw reports and the diff only for context to quote. Post each confirmed or unsettled finding with its verdict, evidence label, and any `pre-existing` or `tooling` note, plus what would settle an unsettled one; post only those you also deem noteworthy. Group by file, quote relevant diff context. Post a root-cause group once, under the file of its primary location, naming its other member locations. A raw-report finding that `verified.md` gives no verdict is posted from its report, marked `unverified`. Close the findings with one block of the refuted ones, a line each: `perspective — file:line — claim — evidence label: what refutes it`.

   If collection gave up on the verifier or it left no report, synthesize from the raw reports, mark every finding `unverified`, and add the line `Verifier returned no report.` Don't retry.

   Include any domain-term drift or ADR violations from step 1a. End with a short summary, suggested next steps, and the optional reviewers you left out: `Skipped: <name> — <why>; …`, or `Skipped: none`.
