---
name: quality-sweep
description: Review up to two modules on the project's default branch and file verified maintainability findings
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Write reports outside the checkout.
If context refresh fails, the context directory is missing, or a reviewer or
verifier leaves no usable report, file nothing, leave the ledger untouched and
end with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch.
   Run code searches from there.

2. **Pick up to two modules.** Use `git ls-files` to discover tracked source,
   excluding vendored and generated files, and everything under a directory
   that holds a tracked `.nosweep`. Group by directory. Start with the
   top-level directories and the source files at the root. When a group exceeds
   about 1500 lines and has subdirectories, split into those subdirectories and
   the files directly in the parent. Repeat as needed. Split flat script
   directories into families by shared filename prefix (`lab-*.sh`, for example).
   Keep scripts without a family in their directory module. Give each module
   its repo-relative directory path or prefix glob. Use that name verbatim in
   the ledger.

   Read the last date for each module from quality lines in `SWEEPS.md`.
   Ignore `modules: none`.
   Rank never-swept modules first, then least recently swept. Break ties by
   descending count of commits in the past 90 days (`git log --since='90 days ago' --oneline -- <member paths>`),
   then by module name alphabetically. Take up to two never-swept modules if
   any exist, or up to two least recently swept modules otherwise. With no
   source modules, skip to step 6.

3. **Review.** Make a temporary report directory outside the checkout. Read the
   project's `CLAUDE.md`, glossary (including any glossaries in
   `GLOSSARY-MAP.md`) and ADRs. Dispatch one **code-reviewer** per selected
   module in the same batch. Pass the file list as the review scope and the
   project principles and `~/.claude/prompts/smell-baseline.md`. Every line in
   the module is in scope.
   Ask for each finding's `file:line`, symbol,
   smell or project principle, evidence and suggested fix. Give each reviewer
   a report path and require a report even if it found nothing. Collect the
   batch with `fork-collect.sh <report-dir> <agent-id>:<file>...` as in
   `/review-branch`. Stop on any failed collection.

4. **Verify.** Send all reports to one **finding-verifier** with the module
   files as the change under review. Require a verdict for every finding and a
   report even if there are none. Collect with `fork-collect.sh`. Stop if it
   cannot collect the report. Drop refuted and tooling findings.

5. **File.** Read titles and bodies in every status directory under
   `${TASKS_ROOT:-$HOME/repos/tasks}/<project>` (`todo/`, `planning/`, `planned/`,
   `active/`, `stale/`, `done/` and `canceled/`). A task covers a finding if
   it names the same file or symbol and defect. Ignore shifted line numbers.
   Treat doubtful matches as covered. Group the remaining findings by module.
   Use `taskania create -p U --project <project> --body-file - "<title>"` once
   for each module with findings, naming the module in the title. Include each
   finding's `file:line`, symbol, smell or principle and fix. Keep any unsettled
   verdict and its uncertainty with the finding. Record the IDs Taskania returns.

6. **Record.** Append a line to the project's `SWEEPS.md` using the local date.
   Use `- YYYY-MM-DD quality — modules: <comma-separated names> — filed: <IDs or none>`.
   Record the selected modules even when nothing was filed. Use `modules: none`
   for an empty selection. Publish with
   `context-commit.sh --project <project> "<project>: sweep — quality"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If filing or committing
   fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line.
