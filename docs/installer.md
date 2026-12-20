# Installer mechanics

How `dotfiles_install.py` composes its layers and provisions what it can't
symlink. Read before adding a config, a vendored tool, or a system prereq.

## Layering

`dotfiles_install.py` is the canonical installer and stands alone in a plain
clone. A private superproject that carries this repo as a subtree runs its own
composer instead: it imports this installer, appends a layer of mappings rooted
at the superproject (later layers win on a `dst` collision), and passes
`provision` and `prepare` callbacks to `main()`. `sync.sh` runs
`~/repos/dotfiles/dotfiles_install.py` — the composer in a superproject, this
installer in a plain clone.

Add a mapping to the layer that matches its visibility — shareable configs here,
private ones to the composer.

**Confs.** `repos.conf`/`projects.conf` here are inert templates; a superproject
keeps its actuals at its own root. Readers (`find-project.sh`, the installer)
read `~/repos/dotfiles/<conf>` — the actual in a superproject, the template in a
plain clone.

**Windows.** The installer uses `mklink` — Python's `symlink_to` under Git Bash
creates MSYS-style symlinks invisible to native Windows apps.

**Renaming a mapped script.** The installer links by name, so the old link
survives the rename, still resolves, and stays ahead of the new one on `PATH`.
Put the old target in the layer's `REMOVED` list (each layer has its own):
`prune()` unlinks it, but only while it still points inside that layer's own
root, so a file of the user's own is never touched.

**Layered just recipes.** A composer can map `~/.justfile` to its own justfile,
overriding this layer's mapping, and `import?` `just/justfile` from it. A plain
clone links `just/justfile` directly.

## External repo link tables

A sibling repo can contribute symlink mappings without any of its files living
here. Mark it in `repos.conf` with `links=<path>`; the repo ships a two-column
table at that path (`src` relative to the repo, `dst` relative to `$HOME`, `#`
comments). When the repo is present under `~/repos/`, the installer parses the
table into a `Layer` rooted there and links it through the same merge/link/prune
pipeline as a built-in layer — so a config that belongs to a private or separate
repo installs itself, in one place, with no second installer.

Presence-gated: a repo never `--extra`-cloned contributes nothing, so a bare
re-run links exactly the repos on disk, and a just-cloned `--extra` links in the
same run. A declared table that's missing warns rather than aborts. The table is
data, not Python, because the installer can't import a separate repo's module.

## Vendored tools

Third-party binaries and plugins aren't redistributed here, so a plain clone
installs the tools the configs expect itself (see the README). A composer layer
can vendor them instead. Keep the upstream LICENSE and a version marker to
re-verify against; an upgrade replaces the tree from that release tag, so the
bump reads as a diff.

A layer's `prepare(dry_run)` runs before the mappings merge, even with
`--no-provision`, for install-time work that decides its own mappings — such as
unpacking a vendored binary and linking the result, falling back to the original
when the unpacked copy fails a smoke test.

## URL artifacts

Anything over the 50MB vendoring cap is fetched from its upstream release at
install time instead of being tracked in git. Declare it as
`(url, extract-dir, strip, sha256)` in the layer's `LINUX_URL_ARTIFACTS`,
paralleling `LINUX_TARBALLS`, with a mapping symlinking the extracted binary. The
installer downloads, verifies the sha256, and extracts into a gitignored dir,
staying idempotent via a local marker so re-runs need no network. A bump changes
url and sha256 together.

## System provisioning

Prereqs that can't be symlinked — apt packages (`LINUX_APT_PACKAGES`), sysstat
collection, earlyoom, gh, Node.js, the Claude Code and Codex CLIs — are ensured
by `provision()`, which `__main__` hands to `main()`. A composer passes its own
callback, which adds its per-platform extras and then calls this one. Debian and
Ubuntu only, idempotent and guarded, so a steady-state sync touches neither sudo
nor the network; a failing step warns rather than aborting. `--no-provision`
skips it.

On systemd hosts, sysstat records CPU activity every minute and keeps 28 days
of uncompressed history for `cpu-usage.sh`.

On systemd hosts outside containers (native Linux, WSL with systemd), earlyoom
handles low memory by killing a single process, preferring compilers and linkers
and avoiding the desktop, terminal, tmux and Claude. A `user@.service` drop-in
sets `ManagedOOMMemoryPressure=auto`, overriding Ubuntu's default where
systemd-oomd kills the whole user session under memory pressure. Containers are
skipped because the host handles OOM for them.

gh comes from GitHub's apt repo rather than Ubuntu's, whose package lags upstream
by years. The installer writes the repo's sha256-pinned keyring and source list,
then installs gh; afterwards `apt upgrade` keeps it current. When GitHub rotates
its signing key, bump `GH_KEYRING_SHA`.

Then, on every platform, it warns about an installed `claude` or `codex` that isn't
logged in — each CLI's own offline status check — since their headless runs
(`claude -p`, `codex exec`) fail until someone logs in interactively.

The CLI tools the configs expect are deliberately absent from the apt list, so a
composer layer can supply its own builds. python3 is the one prereq it can't
self-install, since it runs the installer — `sync.sh` hard-errors with an install
hint when it's missing.

## Post-link steps

After the symlinks land, `apply-gnome-keybindings.sh` declares the GNOME
keybindings that can't be symlinked (binary dconf DB), and `reload_tmux_conf`
re-sources `~/.tmux.conf` into a running tmux server, which otherwise keeps the
bindings it started with until it dies — a renamed script stays broken in every
open session. Both no-op when their target is absent (no GNOME, no server) and
warn rather than abort.
