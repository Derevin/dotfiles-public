---
name: diagnosing-bugs
description: >-
  Debug bugs, crashes, panics, flaky or failing tests, wrong output, and performance regressions. Invoke as soon as asked to fix or investigate any of these, even a small bug, or when your own change hits an unexplained failure. Skip only when the error itself identifies the defect to change, as with a named typo, a lint violation, or an expected red test.
---

# Diagnosing Bugs

Follow the phases in order. An out-of-bounds panic gives you a symptom and a location. Diagnose why the index got that value.

## 1. Build a feedback loop

Read the project's `CLAUDE.md` first. Prefer its repro tooling (harnesses, seed replay, repro skills) over building a loop. If `find-project.sh` resolves a project, run `context-sync.sh` and consult the relevant glossary and decisions in `~/repos/context/<p>/`.

Try these in roughly this order:

1. **Failing test.** Use the narrowest unit, integration, or end-to-end seam that reaches the symptom.
2. **Seeded replay.** For a failure from a seeded soak, fuzz, or property-test run, replay the recorded seed on the recorded commit.
3. **Scripted request or CLI run.** Assert on the HTTP response or diff CLI output against a known-good fixture.
4. **Headless browser.** Drive the UI and assert on the relevant DOM, console, or network result.
5. **Trace replay.** Feed a captured request, payload, or event log through the same path.
6. **Throwaway harness.** Isolate the service or function with the dependencies it needs.
7. **Property or fuzz loop.** Search generated inputs for the failure and record a failing seed.
8. **Bisection.** Automate setup and the check at each state, for example with `git bisect run`.
9. **Differential run.** Feed the same input to two versions or configurations and compare outputs.
10. **Human-in-the-loop (HITL).** If only the user can perform an action, write a script from [the template](scripts/hitl-loop.template.sh). Ask them to run it in their own shell and paste back the redacted `--- Captured ---` block. Skip this option when you cannot reach the user, including in forks and subagents.

Tighten the loop. Skip unrelated setup, assert the exact symptom, and pin the seed, clock, filesystem, or network as needed. For flakes, measure the reproduction rate and raise it with repeated runs, stress, or controlled timing.

**Done when** you can show one already-run command and its output going red on this exact bug, before stating any hypothesis. Aim for seconds per run, unattended where possible, with repeatable results or a high reproduction rate for flakes. Keep credentials in environment variables. Show only evidence relevant to the failure and replace secrets with `<REDACTED>`.

If you cannot get a red loop, stop. List what you tried and ask for the missing environment, a redacted capture, or permission to instrument production, whichever would unblock you. If the user is unreachable, include the attempts and missing evidence in your return. Any hypothesis or proposed fix requires a command that has already gone red.

## 2. Reproduce and minimise

Confirm the loop reproduces the reported symptom on repeat runs. Record the exact error, wrong output, or timing. Remove inputs, callers, config, or steps one at a time and rerun after each cut.

**Done when** the reduced scenario still reproduces the same symptom and removing any remaining element loses it.

## 3. Rank hypotheses

Write 3–5 falsifiable hypotheses in likelihood order before testing any. Give each a prediction that distinguishes it from the others.

**Done when** you have written the ranked list before running the first probe. Share it with the user and proceed without waiting for a reply. If the user is unreachable, include the list in your return.

## 4. Instrument

Use a debugger or REPL first, then targeted logs tagged with a unique prefix such as `[DEBUG-a4f2]`. Tie each probe to a prediction and change one variable at a time. For performance regressions, measure a baseline with a timing harness, profiler, or query plan before bisecting.

**Done when** the observed results distinguish the cause from competing hypotheses.

## 5. Write the regression test and fix

Turn the reduced repro into a regression test at a seam that exercises the real call pattern.

1. Run the regression test and watch it fail on the unpatched code. If you forced red by mutating code or a fixture, verify the mutation landed before trusting the result.
2. With red observed, edit the implementation.
3. Rerun the regression test and the original repro.

**Done when** the test and original repro are green. If no test seam reaches the real call pattern, record the missing seam and use the original repro to verify the fix.

## 6. Clean up

Search for the debug tag and remove temporary instrumentation. Delete throwaway prototypes or move reusable ones to a designated debug location. Rerun the original repro and regression test after cleanup. Record the confirmed cause in the change description or return.

**Done when** the original repro and regression test are green (or the missing test seam is recorded), temporary probes are gone, and the change records the confirmed cause.
