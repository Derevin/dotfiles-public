# dotfiles

Cross-platform (Linux · WSL · Windows) personal dotfiles. This is the **public subset** of a larger
private setup, so a few things ship as templates rather than as my actual config.

## Install

Clone to `~/repos/dotfiles` (the installer expects that path), then run it:

```sh
git clone https://github.com/Derevin/dotfiles-public.git ~/repos/dotfiles
cd ~/repos/dotfiles
./dotfiles_install.py --dry-run   # preview
./dotfiles_install.py             # symlink everything into place
```

It symlinks each config to its home location and applies GNOME keybindings
where applicable (a no-op elsewhere). It's idempotent — re-run any time.

On Debian/Ubuntu it also provisions prerequisites through `sudo`: a few apt
packages, sysstat collection, earlyoom, gh (from GitHub's apt repo), Node.js, and
the Claude Code and Codex CLIs. `--no-provision` skips that and only links.

The CLI tools the configs expect (`fzf`, `ripgrep`, `just`, `delta`,
`tmux`, `micro`) aren't bundled — install them with your package manager.
Nor is micro's `lsp` plugin (`micro -plugin install lsp`), which the c++
config leans on for diagnostics in place of the built-in linter — that needs
`clangd` on PATH too.

## What's inside

- `bash/` — shell config, prompt, a direnv hook
- `tmux/` — tmux config and an Alt-driven pane/window workflow (worktree dispatch)
- `alacritty/`, `windows-terminal/` — terminal config per platform
- `micro/` — the micro editor
- `claude/` — global Claude Code config: `CLAUDE.md`, skills, commands
- `scripts/` — workflow tooling (sync, project resolution, a context store)
- `labania/` — terminal dashboard for labs, built with Cargo
- `just/justfile` — global `just` recipes
- `docs/` — gotchas worth reading first

## Task queue & context store

Some shipped scripts and commands (`context-*.sh`, `/plan-task`)
drive two personal, file-based systems kept in **separate** repos (not included
here):

- **Tasks** — a markdown task queue under `~/repos/tasks/<project>/`, driven by
  [taskania](https://github.com/Derevin/taskania), installed separately.
- **Context** — per-project glossaries and decision records under `~/repos/context/<project>/`.

Point them at your own repos in `repos.conf`. Without those repos the tooling
simply has nothing to act on.

## Config templates

`repos.conf` and `projects.conf` ship as commented templates — add your own
sibling repos and project-name mappings.
