# Windows, WSL and Git Bash gotchas

Applies only when the active platform is Windows Terminal, WSL, or MSYS2/Git Bash.
Inert on native Linux.

**Windows reads a separate clone.** Native Windows apps (Windows Terminal) read
symlinks created by a second clone under `/mnt/c/Users/<user>/repos/dotfiles`, not
the WSL one. Editing `windows-terminal/settings.json` in the WSL repo does not
reach WT: commit and push from WSL, `git pull` in the Windows clone, then restart
WT — a write over the `/mnt/c` 9P mount may not trip its file watcher.

**WSL `vmIdleTimeout`.** `wsl/.wslconfig` shuts the VM down 5 minutes after the
last distro exits. Repos live inside WSL (`~/repos/`) for native I/O speed. The
installer **copies** `.wslconfig`, not symlinks it — WSL won't read it through a
reparse point ("untrusted mount point", file silently ignored). So editing it
needs a re-install to re-copy, then `wsl --shutdown`.

**WSL disk cap: keep `/balloon`.** WSL has no setting that keeps space free on `C:`,
so the virtual disk's maximum size is capped with `wsl --manage <distro> --resize`.
That won't go below 500 GB here; `/balloon`, a `fallocate`d file, lowers the cap
further. Its blocks are never written, so it takes no space on `C:`. Deleting it
raises the cap; `sudo fallocate -l <bigger size> /balloon` lowers it. Remove it
before `wsl --export`, which would write it out as zeros. Space freed inside WSL
returns to `C:` only after `wsl --shutdown` and `wsl --manage <distro> --compact`.

**MSYS2 git + pipe groups.** `{ git ...; git ...; } | pager` corrupts the terminal
for `less`. Capture into a variable first, then pipe. The same applies to
`function | fzf`, where fzf's TUI breaks entirely.

**Windows Terminal Ctrl+Backspace.** [microsoft/terminal#16889](https://github.com/microsoft/terminal/issues/16889)
mangles ESC+DEL in `sendInput`.
