---
name: test-bloat-sweep
description: Inventory one area's tests on the project's default branch and file a task to rebuild them smaller
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Read everything yourself, without
subagents. If context refresh fails, or the context directory or the
`.testsweep` marker is missing, file nothing, leave the ledger untouched and end
with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch.
   Run code searches from there. Require `.testsweep` tracked at the repo root
   (`git ls-files --error-unmatch .testsweep`) and read it. Its text is the
   project's **proof method**. If it is empty or only whitespace, use the by-hand
   method in step 5.

2. **Areas.** Use `git ls-files` to find tracked files that hold tests,
   excluding vendored and generated files, and everything under a directory
   that holds a tracked `.nosweep`. Group them into areas:

   - Test files in one directory that share their first name segment are one
     area. Take the file name without its extension and without a generic
     `test-`, `test_`, `_test` or `-test` affix. The segment runs to the first
     `-` or `_`. For example, `test-lab-lib.sh` and `test-lab-tmux.sh` are one
     area. A file that shares its segment with no other is an area too.
   - Source files with tests written inside them are one area per directory.

   Name a test-file area by its directory and the file name up to the end of the
   segment, then `*`, even for a single file (`public/tests/test-lab*`). The
   segment decides membership, not the glob. Name an area of source files by its
   directory. Never split or merge an area by size: a name must stay the same as
   tests come and go. Use the name verbatim in the ledger and the task title.
   An area's size is the total line count of its files (`wc -l`).

3. **Rank.** Read the `test-bloat` lines in `SWEEPS.md`. An area's recorded size
   is the one on the latest line that names it, under `area:` or `shrunk:`. Pass
   over:

   - an area under about 300 lines
   - an area with an open task titled `Rebuild tests: <area>`, in `todo/`,
     `planning/`, `planned/`, `active/` or `stale/` under
     `${TASKS_ROOT:-$HOME/repos/tasks}/<project>`
   - an area on record that is under 120% of its recorded size, whether its
     earlier task was done, canceled or never filed

   Rank areas with no record first, largest first. Rank the rest by lines grown
   since their record, most first. Break ties by name. Separately, list the
   **shrunk** areas: every area on record now smaller than its recorded size.
   With no eligible area, skip to step 6.

4. **Inventory.** Take the top-ranked area. Read every test in it, file by file
   however large it is, and the source those tests exercise. Note the commit
   hash you read. Write down:

   - each behaviour the tests pin, one line each, with the tests that pin it
   - each overlap: tests that pin the same behaviour with no distinct input
     class between them
   - setup, helpers and fixtures defined more than once, with every location
   - tests that pin a past bug, which must survive a rebuild as named cases

   An area with no overlap and no duplicated setup has little to gain. Go on to
   the next-ranked area, up to three areas in one run. Stop at the first with
   something to gain.

5. **File.** If an area has something to gain, file one task with
   `taskania create --project <project> --body-file - "Rebuild tests: <area>"`
   and record the ID Taskania returns. Otherwise file nothing. The body holds,
   in this order:

   - the area's name, test files, source files, size in lines and commit hash
   - the inventory
   - the proof method, copied verbatim from `.testsweep`. For an empty marker,
     write: "For each listed behaviour, make one small change to the source that
     breaks it, run the current suite, note whether it fails, and restore the
     source. After the rebuild, replay the same changes against the new suite.
     It must catch every break the old suite caught."
   - these steps for the implementer:
     1. Record what the current tests catch, by the proof method.
     2. Write a new suite from the behaviour list, with shared setup and
        table-driven cases. Do not trim the old one.
     3. Delete the old suite, measure again and compare. Nothing caught before
        may be missed after.
     4. Hand over the old-to-new mapping, with anything dropped on purpose and
        why.

6. **Record.** Append a line to the project's `SWEEPS.md` using the local date.
   Use `- YYYY-MM-DD test-bloat — area: <name> (<n> lines) — filed: <ID or none>`.
   Name every area inventoried in this run, comma-separated, each with its size,
   even when nothing was filed: later runs measure growth against it. Write
   `area: none` if no area was eligible. If step 3 listed shrunk areas, add a
   `shrunk:` field between `area:` and `filed:`, set off by the same dashes,
   naming each with its current size in the same form. Publish with
   `context-commit.sh --project <project> "<project>: sweep — test-bloat"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If filing or committing
   fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line.
