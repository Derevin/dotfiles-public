---
name: build-cost-sweep
description: Measure where a Rust project's own code makes its build slow and file tasks to trim it
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Do everything yourself, without
subagents. If context refresh fails, the context directory, the `.buildsweep`
marker or a `Cargo.toml` with a `[package]` at the repo root is missing, a tool
can't be installed, or a measuring command fails, file nothing, leave the ledger
untouched and end with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch,
   with a `Cargo.toml` at its root that has a `[package]`. Require
   `.buildsweep` tracked at the repo root
   (`git ls-files --error-unmatch .buildsweep`) and read it. Each line is a
   **target line**: cargo's flags for one target, passed on as written, such as
   `--lib`, `--test all` or `--lib --profile test`. Skip blank lines and lines
   that start with `#`; no target lines means `--lib`. Note the commit hash.

2. **Tools.** Run every cargo call of this skill, this step's too, from the
   checkout, so its toolchain and build settings apply, and in this form:

   ```bash
   scratch=~/.cache/sweep-build-cost/<project>
   CARGO_TARGET_DIR="$scratch" CARGO_BUILD_BUILD_DIR="$scratch" cargo …
   ```

   Set both variables in each Bash call. Without them even a version check
   writes to the project's own build directory, which other checkouts may share.
   Keep the scratch directory: a first run compiles every dependency into it,
   and later runs reuse them. A cargo call can outlast one Bash call, so start
   it in the background with its output in a file, and wait until it exits.

   If `cargo llvm-lines --version` fails, run
   `cargo install --locked cargo-llvm-lines --version 0.4.48`. If
   `cargo expand --version` fails, run
   `cargo install --locked cargo-expand --version 1.0.130`. Use an installed
   tool as it is, whatever its version.

3. **Measure.** Write every output to a temporary directory outside the
   checkout. Add no profile flag of your own. For each target line `<T>`:

   - `cargo llvm-lines --locked <T>` lists each function's LLVM IR lines and
     copies. The `(TOTAL)` row is the target line's IR lines.
   - `cargo expand --locked <T>` prints the code after macro expansion. Its size
     in KiB is the target line's expanded size.

   Then time one build, once per run: `cargo clean --locked -p <root package>`,
   so that nothing of it is reused, and `cargo test --locked --no-run --timings`.
   The build time is the summed duration of the root package's own units (lib,
   lib tests, binaries, each test target), in seconds:

   ```bash
   sed -n '/^const UNIT_DATA = /,/^\];$/p' "$scratch/cargo-timings/cargo-timing.html" |
       sed '1s/^[^=]*= //; $s/;$//' |
       jq -en --arg package <root package> '[inputs[] | select(.name == $package) | .duration] | add'
   ```

   No output, `null` or a non-zero exit means measuring failed.

4. **Rank.** A **build hotspot** is one function or macro of the project's own
   that is defined outside every directory holding a tracked `.nosweep`, is
   fixable and is big enough. List each target line's functions with

   ```bash
   ~/.claude/skills/build-cost-sweep/scripts/own-functions.py <crates> < <llvm-lines output>
   ```

   where `<crates>` are the names of the project's targets from
   `cargo metadata --locked --no-deps --format-version 1`, with `-` as `_`. It
   adds up a function's instantiations and closures, leaves out other crates'
   functions, and prints lines, share, copies and name. If it exits non-zero,
   measuring failed.

   - **Name**, used verbatim in the ledger and the task title. A function's is
     the one the script prints. A macro's is its defining module path and its
     name with `!` (`crate::path::name!`); an attribute or derive macro's is its
     path alone.
   - **Number**: a function's lines, or a macro's estimated total expanded bytes,
     in the target line where it has the most.
   - **Fixable**, judged from its source, is one of: a generic function whose
     body could move into a non-generic inner function; closures typed per call
     site; a macro that pastes large code into every use. What a framework
     generates per use is not.
   - **Big enough** is at least 1% of a target line's IR lines for a function,
     or an estimated 5% of a target line's expanded size for a macro. Look at
     macros only where the expanded size is several times the size of the
     target's source. To estimate one, run
     `cargo expand --locked <T> <module path>` on a module that uses it, read
     off the bytes one use expands to, and multiply by its uses in the tracked
     files that target compiles (`git grep -c`).

   A name's recorded number is the one on the latest `build-cost` line in
   `SWEEPS.md` that names it, under `hotspots:` or `shrunk:`. Pass over:

   - a hotspot with an open task titled `Trim build cost: <name>`, in `todo/`,
     `planning/`, `planned/`, `active/` or `stale/` under
     `${TASKS_ROOT:-$HOME/repos/tasks}/<project>`
   - a hotspot on record that is under 120% of its recorded number, whether its
     earlier task was done, canceled or never filed

   Take up to three of the rest, largest share of a target line first.
   Separately, measure every name on record again and list the **shrunk** ones,
   those now below their recorded number. A name that is gone counts as 1.

5. **File.** For each hotspot taken, file one task with
   `taskania create --project <project> --body-file - "Trim build cost: <name>"`
   and record the ID Taskania returns. The body holds, in this order:

   - the name and its `file:line`
   - its numbers: lines, copies and share of which target line, or for a macro
     the size of one use and the total, marked as an estimate
   - the commit hash measured
   - the fix shape
   - the measuring commands verbatim, scratch directory variables included
   - the run's totals, with their change since the previous `build-cost` line if
     there is one
   - these steps for the implementer:
     1. Measure the numbers and the timed build with those commands.
     2. Apply the fix.
     3. Measure both again and hand over before and after.

6. **Record.** Append a line to the project's `SWEEPS.md` using the local date,
   whether or not anything was filed. Use
   `- YYYY-MM-DD build-cost — totals: <T> <n> IR lines, <n> KiB expanded; …; build <n> s — hotspots: <name> <n>, … — filed: <IDs or none>`.
   Give every target line its totals. Under `hotspots:` name each hotspot taken
   with its number, or write `none`: later runs measure growth against it. If
   step 4 listed shrunk names, add a `shrunk:` field between `hotspots:` and
   `filed:`, set off by the same dashes, naming each with its current number in
   the same form. Publish with
   `context-commit.sh --project <project> "<project>: sweep — build-cost"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If filing or committing
   fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line.
