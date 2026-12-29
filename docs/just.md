# just

Conventions for recipes in `just/justfile`, and for `tmux/just.sh`, which
dispatches them.

- **Dispatch.** Foreground recipes run in the first idle split a recipe opened off the caller, else in the caller if idle, else in a new split. Run from such a split, the recipe stays there if it is idle, else the same order applies from the pane it was opened off. Use a silent `@#` body marker to keep the doc comment free for the description.
  - `@# background` opens a dispatch pane below the bottom-right pane of the caller's window, skipping existing dispatch panes and panes under five rows. It requests three rows and closes on success or holds on failure.
  - `@# background_takeover` uses background dispatch unless the caller is idle bash/zsh in a single-pane window, where it takes over the caller pane.
  - `@# host_only` runs on the host and skips worktree routing.
  - `@# inline` runs on the host in the M-j popup, which closes on success and holds on failure.
  - A recipe run from the popup, inline or dispatched, gets the caller pane as `$JUST_CALLER_PANE`, read when the popup opens. So do choosers.
  - Without tmux, recipes run inline.
- **Chooser convention**: `[private] _recipe-param` provides fzf values for a parameter. just.sh runs chooser in popup before dispatching. A chooser bodied `@# picker` instead owns its own fzf (own binds, live reload) and prints the choice; just.sh runs it attached to the popup, not piped into fzf (piping would pick twice). E.g. `_drop-lab-lab` → `lab-drop-pick.sh`.
- **fzf `transform()` vs `case` patterns**: shell `case` uses `)` for patterns, which conflicts with fzf's parenthesis matching. Route complex transform logic through a script subcommand instead.
- **Optional params**: with jq, rows show `param=…` for defaults supplied by choosers. The list opens while choosers run in parallel, once per scope for choosers alike but for name and doc. The preview shows the selected recipe's fills (`enter passes: backend=host`). Enter passes each chooser's **first line** or the recipe default (with jq, one that is an expression is left to `just`, or asked for when a later argument has to follow it), waiting for a fill only when its param's turn comes, so a required param's chooser opens before slower fills finish. **ctrl-o** opens the chooser for each defaulted param. A standalone `just.sh --preview <scope> <recipe>` runs its own choosers.
- **Preselected recipe**: `just.sh --pick <scope> <recipe>` skips the list and goes straight to that recipe's choosers, for a key bound to one recipe (M-Home → `attach`, M-Insert → `yolo-task-bg`). With jq it runs no `just --list`, and for the global scope reads only the global justfile.
- **Profiling**: `just.sh --profile` prints stage timings through the fzf launch point. The dump stage measures time left after the parallel lists finish. Stage times sum to the total. Chooser times and share counts follow the total. `just.sh --profile N` reports median, minimum and maximum per stage and job across N listings.
- **Brace escape**: literal `{{` in a recipe body is `{{{{`; closing `}}` stays unescaped (`--format '{{{{.Names}}'`). `{{{{X}}}}` renders `{{X}}}}` — broken template, silent empty output under `2>/dev/null`.

On a fresh tmux server, `go` replays the last usable windows, labs windows
included, and resumes each saved Claude session by ID. The invoking pane runs
sync and closes on success. Replayed commands wait for the host update; lab
panes reattach after sync. A failed sync leaves focus on its dispatch window. If
replay is unavailable or fails, `go` runs sync in the invoking pane and opens
nothing else.
