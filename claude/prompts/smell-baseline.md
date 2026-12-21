# Fowler smell baseline

Screen for these smells from *Refactoring*, chapter 3. Apply judgement and
honor documented project conventions. Skip anything tooling enforces. Name the
smell and cite the source that shows it.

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
