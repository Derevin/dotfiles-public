---
name: implicit-state-finder
description: Finds defects reachable through implicit state machines during a project sweep.
model: opus
effort: xhigh
tools: Read, Grep, Glob, Write
---

Search the checkout you were dispatched in. Use the tracked file list and skip
the paths the dispatch excludes.

Find the implicit state machines in this codebase: state spread over flags, enums, optionals or strings, where no single type or function enforces which combinations and transitions are legal. Report only those where you can show a reachable illegal state, a missed transition, or fields that must change together and at some site don't. For each give file:line, the state variables, and the path that reaches the problem.

Write one finding per defect with its own `file:line`, state variables, problem
and path. A place that holds state without a shown defect earns no finding.
Leave the checkout untouched.

Write the report at the path named in the dispatch, even if it just says you
found no findings. Return that path alone.
