#!/usr/bin/env python3
"""Dotfiles installer. Symlinks repo files to their home locations (a few are
copied instead — see WINDOWS_COPY)."""

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile
from collections import namedtuple
from pathlib import Path

DOTFILES = Path(__file__).resolve().parent
HOME = Path.home()
IS_WINDOWS = sys.platform == "win32"

# (source relative to DOTFILES, target relative to HOME)
COMMON = [
    ("bash/.bashrc", ".bashrc"),
    ("bash/.bash_profile", ".bash_profile"),
    ("bash/.inputrc", ".inputrc"),
    ("git/.gitconfig", ".gitconfig"),
    ("git/ignore", ".config/git/ignore"),
    # cargo config needs sccache on PATH — a public clone installs it itself.
    ("config/cargo/config.toml", ".cargo/config.toml"),
    ("claude/CLAUDE.md", ".claude/CLAUDE.md"),
    # Codex reads AGENTS.md, not CLAUDE.md: the same global rules reach it.
    ("claude/CLAUDE.md", ".codex/AGENTS.md"),
    ("claude/keybindings.json", ".claude/keybindings.json"),
    ("claude/idle-run.sh", ".local/bin/idle-run.sh"),
    ("claude/settings.json", ".claude/settings.json"),
    ("claude/statusline.sh", ".claude/statusline.sh"),
    ("claude/skills/grill-me-with-docs", ".claude/skills/grill-me-with-docs"),
    ("claude/skills/write-a-skill", ".claude/skills/write-a-skill"),
    ("claude/skills/retro", ".claude/skills/retro"),
    ("claude/skills/diagnosing-bugs", ".claude/skills/diagnosing-bugs"),
    ("claude/skills/pr-body", ".claude/skills/pr-body"),
    ("claude/skills/prototype-round", ".claude/skills/prototype-round"),
    ("claude/skills/qa-context", ".claude/skills/qa-context"),
    ("claude/skills/quality-sweep", ".claude/skills/quality-sweep"),
    ("claude/skills/test-bloat-sweep", ".claude/skills/test-bloat-sweep"),
    ("claude/skills/test-echo-sweep", ".claude/skills/test-echo-sweep"),
    ("claude/skills/build-cost-sweep", ".claude/skills/build-cost-sweep"),
    ("claude/skills/implicit-state-sweep", ".claude/skills/implicit-state-sweep"),
    ("claude/skills/claude-md-sweep", ".claude/skills/claude-md-sweep"),
    ("claude/skills/scout", ".claude/skills/scout"),
    ("claude/agents", ".claude/agents"),
    ("claude/commands", ".claude/commands"),
    ("claude/prompts", ".claude/prompts"),
    ("tmux/.tmux.conf", ".tmux.conf"),
    ("tmux/.tmux-base.conf", ".tmux-base.conf"),
    ("tmux/.tmux-popup.conf", ".tmux-popup.conf"),
    ("tmux/close-window.sh", ".local/bin/close-window.sh"),
    ("tmux/just.sh", ".local/bin/just.sh"),
    ("tmux/close-pane.sh", ".local/bin/close-pane.sh"),
    ("tmux/save-editor.sh", ".local/bin/save-editor.sh"),
    ("tmux/lab-cleanup.sh", ".local/bin/lab-cleanup.sh"),
    ("tmux/select-pane.sh", ".local/bin/select-pane.sh"),
    ("tmux/zoom-dir.sh", ".local/bin/zoom-dir.sh"),
    ("tmux/window-center.sh", ".local/bin/window-center.sh"),
    ("tmux/ai-usage.sh", ".local/bin/ai-usage.sh"),
    ("tmux/pane-split.sh", ".local/bin/pane-split.sh"),
    ("just/justfile", ".justfile"),
    ("scripts/find-project.sh", ".local/bin/find-project.sh"),
    ("scripts/lab-lib.sh", ".local/bin/lab-lib.sh"),
    ("tmux/lab-view-lib.sh", ".local/bin/lab-view-lib.sh"),
    ("scripts/pane-lib.sh", ".local/bin/pane-lib.sh"),
    ("scripts/context-commit.sh", ".local/bin/context-commit.sh"),
    ("scripts/context-sync.sh", ".local/bin/context-sync.sh"),
    ("scripts/context-stop.sh", ".local/bin/context-stop.sh"),
    ("scripts/gate-guard.sh", ".local/bin/gate-guard.sh"),
    ("scripts/to-main-land.sh", ".local/bin/to-main-land.sh"),
    ("scripts/task-brief.sh", ".local/bin/task-brief.sh"),
    ("scripts/task-complete.sh", ".local/bin/task-complete.sh"),
    ("scripts/handoff-gather.sh", ".local/bin/handoff-gather.sh"),
    ("scripts/recipe-gaps.sh", ".local/bin/recipe-gaps.sh"),
    ("scripts/gate-scan.sh", ".local/bin/gate-scan.sh"),
    ("scripts/task-cleanup-branch.sh", ".local/bin/task-cleanup-branch.sh"),
    ("scripts/sync.sh", ".local/bin/sync.sh"),
    ("scripts/sweep.sh", ".local/bin/sweep.sh"),
    ("scripts/claude-update.sh", ".local/bin/claude-update.sh"),
    ("scripts/subtrees-push.sh", ".local/bin/subtrees-push.sh"),
    ("scripts/review-diff.sh", ".local/bin/review-diff.sh"),
    ("scripts/codex-run.sh", ".local/bin/codex-run.sh"),
    ("scripts/codex-claims.sh", ".local/bin/codex-claims.sh"),
    ("scripts/codex-review.sh", ".local/bin/codex-review.sh"),
    ("scripts/codex-usage.sh", ".local/bin/codex-usage.sh"),
    ("scripts/fable-usage.sh", ".local/bin/fable-usage.sh"),
    ("scripts/fork-registry.sh", ".local/bin/fork-registry.sh"),
    ("scripts/fork-recover.sh", ".local/bin/fork-recover.sh"),
    ("scripts/fork-collect.sh", ".local/bin/fork-collect.sh"),
    ("scripts/exercise-run.sh", ".local/bin/exercise-run.sh"),
    ("scripts/quiet-run.sh", ".local/bin/quiet-run.sh"),
    ("scripts/session-tokens.sh", ".local/bin/session-tokens.sh"),
    ("scripts/local-ci", ".local/bin/local-ci"),
    ("scripts/install_fetcher.sh", ".local/bin/install_fetcher.sh"),
    ("tmux/workspace-dotfiles.sh", ".local/bin/workspace-dotfiles.sh"),
    ("tmux/workspace-solo.sh", ".local/bin/workspace-solo.sh"),
    ("tmux/workspace-dual.sh", ".local/bin/workspace-dual.sh"),
    ("tmux/morning-wait.sh", ".local/bin/morning-wait.sh"),
    ("tmux/tmux-state.sh", ".local/bin/tmux-state.sh"),
]

WINDOWS_ONLY = [
    ("windows/.minttyrc", ".minttyrc"),
    ("alacritty/alacritty.toml", "AppData/Roaming/alacritty/alacritty.toml"),
    ("alacritty/platform-windows.toml", "AppData/Roaming/alacritty/platform.toml"),
    ("windows-terminal/settings.json", "AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json"),
]

# Copied, not symlinked. WSL's config hardening rejects a .wslconfig reached
# through a reparse point as an untrusted mount point and silently falls back to
# defaults, so a symlink leaves the file unread. It only honours a real file.
WINDOWS_COPY = [
    ("wsl/.wslconfig", ".wslconfig"),
]

# Archives downloaded at install instead of tracked in git, for tools too big to
# vendor (>50MB). The extracted tree should be gitignored. Supports .zip and
# .tar.* archives. (url, extract dir, strip count, sha256)
LINUX_URL_ARTIFACTS = []

LINUX_ONLY = [
    ("alacritty/alacritty.toml", ".config/alacritty/alacritty.toml"),
    ("alacritty/platform-linux.toml", ".config/alacritty/platform.toml"),
    ("micro/settings.json", ".config/micro/settings.json"),
    ("micro/bindings.json", ".config/micro/bindings.json"),
    ("micro/init.lua", ".config/micro/init.lua"),
    ("micro/colorschemes/solarized-vp.micro", ".config/micro/colorschemes/solarized-vp.micro"),
    ("diffview/config", ".config/diffview/config"),
    ("tmux/micro-session.sh", ".local/bin/micro-session.sh"),
    ("scripts/micro-fzf.sh", ".local/bin/micro-fzf.sh"),
    ("scripts/micro-yazi.sh", ".local/bin/micro-yazi.sh"),
    ("scripts/micro-lastfile.sh", ".local/bin/micro-lastfile.sh"),
    ("tmux/lab-shell", ".local/bin/lab-shell"),
    ("tmux/lab-run", ".local/bin/lab-run"),
    ("tmux/lab-popup", ".local/bin/lab-popup"),
    ("tmux/lab-attach.sh", ".local/bin/lab-attach.sh"),
    ("tmux/lab-view-popup.sh", ".local/bin/lab-view-popup.sh"),
    ("tmux/lab-view-window.sh", ".local/bin/lab-view-window.sh"),
    ("tmux/lab-attach-pick.sh", ".local/bin/lab-attach-pick.sh"),
    ("tmux/lab-release.sh", ".local/bin/lab-release.sh"),
    ("tmux/lab-inflight.sh", ".local/bin/lab-inflight.sh"),
    ("tmux/lab-start.sh", ".local/bin/lab-start.sh"),
    ("tmux/lab-stalled.sh", ".local/bin/lab-stalled.sh"),
    ("tmux/lab-reconstruct.sh", ".local/bin/lab-reconstruct.sh"),
    ("tmux/lab-claim.sh", ".local/bin/lab-claim.sh"),
    ("tmux/lab-drop.sh", ".local/bin/lab-drop.sh"),
    ("tmux/lab-backends.sh", ".local/bin/lab-backends.sh"),
    ("tmux/lab-status.sh", ".local/bin/lab-status.sh"),
    ("tmux/launchpad.sh", ".local/bin/launchpad.sh"),
    ("tmux/go.sh", ".local/bin/go.sh"),
    ("scripts/lab-new.sh", ".local/bin/lab-new.sh"),
    ("scripts/lab-rename.sh", ".local/bin/lab-rename.sh"),
    ("scripts/lab-destroy.sh", ".local/bin/lab-destroy.sh"),
    ("scripts/lab-for-task.sh", ".local/bin/lab-for-task.sh"),
    ("scripts/lab-rebuild.sh", ".local/bin/lab-rebuild.sh"),
    ("scripts/lab-drop-pick.sh", ".local/bin/lab-drop-pick.sh"),
    ("scripts/lab-list.sh", ".local/bin/lab-list.sh"),
    ("scripts/lab-lanes.sh", ".local/bin/lab-lanes.sh"),
    ("scripts/lab-current.sh", ".local/bin/lab-current.sh"),
    ("tmux/park-host-worktrees.sh", ".local/bin/park-host-worktrees.sh"),
    ("scripts/cpu-usage.sh", ".local/bin/cpu-usage.sh"),
    ("scripts/shutdown-when-idle.sh", ".local/bin/shutdown-when-idle.sh"),
    ("claude/skills/shutdown-when-idle", ".claude/skills/shutdown-when-idle"),
    ("claude/skills/continue-labs", ".claude/skills/continue-labs"),
    ("scripts/apply-gnome-keybindings.sh", ".local/bin/apply-gnome-keybindings.sh"),
    # cargo wrapper: heavy builds run in a low-priority systemd scope.
    ("scripts/cargo", ".local/bin/cargo"),
]

# Symlinks a previous version of this installer created, under names nothing
# maps to any more. It links by name, so a renamed script leaves its old link
# behind, still resolving and still first on PATH for anything that kept calling
# it. Only removed when the link still points into the dotfiles tree.
REMOVED = [
    ".local/bin/wt-shell",
    ".local/bin/wt-run",
    ".local/bin/wt-popup",
    ".local/bin/wt-split.sh",
    ".local/bin/wt-cleanup.sh",
    ".local/bin/lab-split.sh",
    ".local/bin/nav.sh",
    ".local/bin/overview.sh",
    ".local/bin/task-watch.sh",
    ".local/bin/task-cancel.sh",
    ".local/bin/task-stale.sh",
    ".local/bin/task-lib.sh",
    ".local/bin/task-list.sh",
    ".local/bin/task-claim.sh",
    ".local/bin/task-planned.sh",
    ".local/bin/task-unclaim.sh",
    ".local/bin/task-done.sh",
    ".local/bin/task-move.sh",
    ".local/bin/task-reprioritize.sh",
    ".local/bin/task-create.sh",
    ".local/bin/task-next-id.sh",
    ".local/bin/task-commit.sh",
    ".local/bin/task-restamp.sh",
    ".local/bin/lab-restore.sh",
    ".local/bin/zoom.sh",
]

# Sibling repos under ~/repos are declared in each layer's repos.conf (shared
# with sync.sh).


class Layer:
    """One source root contributing mappings, URL artifacts, and a repos.conf. The
    installer merges the mappings of an ordered list of layers, a later layer
    winning on a dst collision, then links the result. A standalone install starts
    from one layer (this file's own dir); the private superproject adds its own via
    main(extra_layers)."""

    def __init__(self, root, common=(), windows_only=(), linux_only=(), url_artifacts=(), removed=()):
        self.root = Path(root)
        self.common = list(common)
        self.windows_only = list(windows_only)
        self.linux_only = list(linux_only)
        self.url_artifacts = list(url_artifacts)
        self.removed = list(removed)

    def mappings(self):
        return self.common + (self.windows_only if IS_WINDOWS else self.linux_only)

    @property
    def repos_conf(self):
        return self.root / "repos.conf"


def own_layer():
    """The layer rooted at this installer's own directory."""
    return Layer(DOTFILES, COMMON, WINDOWS_ONLY, LINUX_ONLY, LINUX_URL_ARTIFACTS, REMOVED)


def merge_mappings(layers):
    """Flatten the layers' mappings into (root, src_rel, dst_rel), collapsing dst
    collisions so a later layer wins (e.g. the private layer repoints ~/.justfile
    from the public justfile to the private one). Without this both mappings link
    in turn and the second relinks the first's dst on every run — never idempotent.
    A reassigned dst keeps its original position, so any ordering dependencies
    between nested mappings still hold."""
    merged = {}  # dst_rel -> (root, src_rel), insertion-ordered
    for layer in layers:
        for src_rel, dst_rel in layer.mappings():
            merged[dst_rel] = (layer.root, src_rel)
    return [(root, src_rel, dst_rel) for dst_rel, (root, src_rel) in merged.items()]


def _is_native_symlink(path: Path) -> bool:
    """Check if a symlink is a native Windows symlink (vs MSYS-style)."""
    try:
        subprocess.run(
            ["cmd", "/c", f"if exist {str(path)} (exit 0) else (exit 1)"],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        return True
    except subprocess.CalledProcessError:
        return False


_actions_taken = 0


def action(msg: str):
    global _actions_taken
    _actions_taken += 1
    print(msg)


def verify_dotfiles_location(install_root):
    if IS_WINDOWS:
        return
    expected = HOME / "repos" / "dotfiles"
    if expected.resolve() == install_root.resolve():
        return
    print(f"error: dotfiles must be at {expected}, found at {install_root}", file=sys.stderr)
    sys.exit(1)


# links: the repo's link table, relative to its root, or None (see repo_link_layers).
Repo = namedtuple("Repo", "tier remote links")


def load_repos(layers):
    """Parse every layer's repos.conf into name -> Repo. Tier core is always
    cloned, extra is opt-in via --extra; an optional `links=<path>` flag names the
    link table. On a name collision a later layer's line replaces the whole entry.
    sync.sh reads the same files."""
    repos = {}
    for layer in layers:
        manifest = layer.repos_conf
        if not manifest.exists():
            continue
        for line in manifest.read_text().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            name, tier, remote, *flags = line.split()
            if tier not in ("core", "extra"):
                sys.exit(f"repos.conf: bad tier {tier!r} for {name!r} (want core|extra)")
            links = None
            for flag in flags:
                key, sep, val = flag.partition("=")
                if key == "links" and sep and val:
                    links = val
                else:
                    sys.exit(f"repos.conf: bad flag {flag!r} for {name!r} (want links=<path>)")
            repos[name] = Repo(tier, remote, links)
    return repos


def clone_repo(name: str, remote: str, dry_run: bool, verbose: bool = False):
    """Clone a missing repo into ~/repos. False when the clone failed; the caller
    carries on, so one unreachable remote doesn't cost the links."""
    if IS_WINDOWS:
        return True
    dest = HOME / "repos" / name
    if dest.exists():
        if verbose:
            print(f"  skip ({name} already cloned) {dest}")
        return True
    action(f"  clone {remote} -> {dest}")
    if not dry_run:
        try:
            dest.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["git", "clone", remote, str(dest)], check=True)
        except (subprocess.CalledProcessError, OSError) as e:
            action(f"  warn: clone failed {remote}: {e}")
            return False
    return True


def parse_link_table(path: Path):
    """Parse a repo's link table into (src_rel, dst_rel) pairs — two
    whitespace-separated columns, '#' comments and blank lines ignored. src is
    relative to the repo, dst relative to HOME: the same shape a layer's Python
    mappings carry, contributed as data by a repo the installer can't import."""
    mappings = []
    for n, line in enumerate(path.read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) != 2:
            sys.exit(f"{path}:{n}: want 'src dst', got {line!r}")
        mappings.append((parts[0], parts[1]))
    return mappings


def repo_link_layers(repos, verbose=False):
    """A Layer per cloned repo that declares a `links=` table, so a repo too
    private or separate to live in this tree still installs its symlinks through
    the one link pipeline. Presence-gated: a repo not on disk (an --extra never
    opted into) contributes nothing, so a plain re-run relinks exactly what is
    present. A declared-but-missing table warns rather than aborts, like the
    installer's other best-effort steps."""
    layers = []
    for name, repo in repos.items():
        if repo.links is None:
            continue
        repo_root = HOME / "repos" / name
        if not repo_root.exists():
            if verbose:
                print(f"  skip (repo {name} not cloned) {repo_root}")
            continue
        table = repo_root / repo.links
        if not table.exists():
            action(f"  warn: links table not found {table}")
            continue
        layers.append(Layer(repo_root, common=parse_link_table(table)))
    return layers


def _extract_stripped(archive: Path, extract_dir: Path, strip: int):
    """Extract a .zip or .tar.* archive into extract_dir, dropping `strip` leading
    path components. Preserves unix permissions, including zip exec bits (taken
    from external_attr, which tarfile carries natively but zipfile does not)."""
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as zf:
            for info in zf.infolist():
                parts = Path(info.filename).parts
                if len(parts) <= strip:
                    continue
                target = extract_dir / Path(*parts[strip:])
                if info.is_dir():
                    target.mkdir(parents=True, exist_ok=True)
                    continue
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info) as src, open(target, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                mode = (info.external_attr >> 16) & 0o7777
                if mode:
                    target.chmod(mode)
    else:
        with tarfile.open(archive, "r:*") as tf:
            members = []
            for m in tf.getmembers():
                parts = Path(m.name).parts
                if len(parts) <= strip:
                    continue
                m.name = str(Path(*parts[strip:]))
                members.append(m)
            tf.extractall(extract_dir, members=members)


DOWNLOAD_TIMEOUT = 60  # seconds without data from the server


class Sha256Mismatch(OSError):
    def __init__(self, url, digest):
        super().__init__(f"sha256 mismatch for {url} (got {digest})")
        self.digest = digest


def download_verified(url, sha256, dest):
    """Download url to the file dest and verify its sha256. Raises OSError on a
    failed or stalled connection, an empty sha256 or a mismatch; a mismatch also
    deletes dest. A malformed response, such as a chunked body cut short, raises
    http.client.HTTPException, which is not an OSError."""
    if not sha256:
        raise OSError(f"no sha256 given for {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "dotfiles-installer"})
    h = hashlib.sha256()
    with urllib.request.urlopen(req, timeout=DOWNLOAD_TIMEOUT) as resp, open(dest, "wb") as out:
        for chunk in iter(lambda: resp.read(1 << 20), b""):
            h.update(chunk)
            out.write(chunk)
    if h.hexdigest() != sha256:
        os.unlink(dest)
        raise Sha256Mismatch(url, h.hexdigest())


def fetch_url_artifact(url, extract_dir: Path, strip: int, sha256: str, dry_run: bool, verbose: bool = False):
    """Download an archive from URL and extract it into extract_dir — for tools too
    big to vendor in git (>50MB). Idempotent via a marker recording (url, sha256):
    re-runs skip when unchanged, so the download only happens on first install or a
    version bump. sha256 is verified before extraction; on a network error or hash
    mismatch we warn and leave any prior install intact, rather than aborting the
    whole installer."""
    marker = extract_dir / ".installed-from-url"
    want = f"{url}\n{sha256}"
    if marker.exists() and marker.read_text() == want:
        if verbose:
            print(f"  skip (already fetched) {extract_dir}")
        return

    action(f"  fetch {url} -> {extract_dir}")
    if dry_run:
        return

    fd, tmp_name = tempfile.mkstemp(prefix="dotfiles-artifact-")
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        download_verified(url, sha256, tmp_path)
        if extract_dir.exists():
            shutil.rmtree(extract_dir)
        extract_dir.mkdir(parents=True)
        _extract_stripped(tmp_path, extract_dir, strip)
        marker.write_text(want)
    except Sha256Mismatch as e:
        action(f"  warn: sha256 mismatch for {url} — skipping (got {e.digest})")
    except OSError as e:
        action(f"  warn: failed to fetch {url}: {e}")
    finally:
        tmp_path.unlink(missing_ok=True)


def _back_up(dst: Path, dry_run: bool) -> bool:
    """Rename dst to the first free name among dst.bak, dst.bak.1, dst.bak.2, …
    False when it can't be renamed, so must not be replaced."""
    backup = dst.with_name(dst.name + ".bak")
    n = 0
    while os.path.lexists(backup):
        n += 1
        backup = dst.with_name(f"{dst.name}.bak.{n}")
    if not dry_run:
        try:
            dst.rename(backup)
        except OSError as e:
            # Read-only bind-mounted file (e.g. ~/.gitconfig in a container) —
            # renaming a mountpoint fails with EBUSY. os.path.ismount can't predict
            # it when the bind source shares the parent's device, so catch the
            # failure instead. Leave it; the mount is the intended content.
            action(f"  skip (cannot replace: {e.strerror}) {dst}")
            return False
    action(f"  backup {dst} -> {backup}")
    return True


def link(src: Path, dst: Path, dry_run: bool, verbose: bool = False):
    if dst.is_symlink():
        is_correct_target = dst.resolve() == src.resolve()
        needs_native = IS_WINDOWS and not _is_native_symlink(dst)
        if is_correct_target and not needs_native:
            if verbose:
                print(f"  skip (already linked) {dst}")
            return
        if needs_native:
            action(f"  replacing MSYS symlink with native: {dst}")
        else:
            action(f"  replace link {dst} (was -> {os.readlink(dst)})")
        if not dry_run:
            try:
                dst.unlink()
            except OSError as e:
                action(f"  skip (cannot replace: {e.strerror}) {dst}")
                return
    elif dst.exists():
        if not _back_up(dst, dry_run):
            return

    action(f"  link {dst} -> {src}")
    if not dry_run:
        if IS_WINDOWS:
            subprocess.run(
                ["cmd", "/c", "mkdir", str(dst.parent)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        else:
            dst.parent.mkdir(parents=True, exist_ok=True)
        if IS_WINDOWS:
            # Use mklink for native Windows symlinks — Python's symlink_to
            # under Git Bash creates MSYS-style symlinks invisible to native apps
            args = ["cmd", "/c", "mklink"]
            if src.is_dir():
                args.append("/D")
            args += [str(dst), str(src)]
            subprocess.run(args, check=True, stdout=subprocess.DEVNULL)
        else:
            dst.symlink_to(src)


def copy_file(src: Path, dst: Path, dry_run: bool, verbose: bool = False):
    """Materialize a real copy, replacing any symlink a prior install left — for
    targets a symlink-following reader rejects (see WINDOWS_COPY). A record of the
    last copy's sha256 tells the installer's own older copy, overwritten, from a
    file someone else wrote, backed up first."""
    record = HOME / ".local/state/dotfiles/copied" / dst.relative_to(HOME)
    data = src.read_bytes()
    digest = hashlib.sha256(data).hexdigest()

    def write_record():
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(digest + "\n")

    if dst.is_symlink():
        if not dry_run:
            dst.unlink()
    elif dst.exists():
        current = hashlib.sha256(dst.read_bytes()).hexdigest() if dst.is_file() else None
        recorded = record.read_text().strip() if record.exists() else None
        if current == digest:
            # Adopt a copy that has no current record, or the next change to src
            # would back it up as someone else's.
            if recorded != digest and not dry_run:
                write_record()
            if verbose:
                print(f"  skip (copy up to date) {dst}")
            return
        if (current is None or current != recorded) and not _back_up(dst, dry_run):
            return
    action(f"  copy {dst} <- {src}")
    if not dry_run:
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(data)
        write_record()


def prune(root: Path, dst_rels, dry_run: bool, verbose: bool = False):
    """Remove symlinks a previous version of this layer created. Only links that
    still point inside the layer's own root — anything else is the user's file,
    or another layer's, and is left alone. A dangling link still resolves to the
    path it names, so a removed source is pruned too."""
    # Both sides resolved, or a dotfiles tree reached through a symlink never
    # matches and every stale link survives a run that reports success.
    root = Path(root).resolve()
    for rel in dst_rels:
        dst = HOME / rel
        if not dst.is_symlink():
            continue
        try:
            target = dst.resolve()
        except OSError:
            continue
        if root not in target.parents:
            continue
        action(f"  remove stale link {dst}")
        if not dry_run:
            dst.unlink(missing_ok=True)


def apply_gnome_keybindings(dry_run: bool, verbose: bool = False):
    """Apply GNOME keybinding policy via gsettings. GNOME settings live in a
    binary dconf DB and can't be symlinked, so the repo declares them in an
    idempotent script run here. The script no-ops without GNOME (WSL, Windows)."""
    if IS_WINDOWS:
        return
    script = DOTFILES / "scripts" / "apply-gnome-keybindings.sh"
    if not script.exists():
        return
    if dry_run:
        action(f"  apply gnome keybindings ({script})")
        return
    if verbose:
        print(f"  apply gnome keybindings ({script})")
    if subprocess.run([str(script)]).returncode != 0:
        action(f"  warn: gnome keybindings apply failed ({script})")


def restart_idle_tmux_popup(dry_run: bool, verbose: bool = False):
    popup = ["tmux", "-L", "popup"]
    probe = subprocess.run(
        [*popup, "display-message", "-p", "#{server_sessions}"],
        capture_output=True, text=True,
    )
    if probe.returncode != 0 or probe.stdout.strip() != "0":
        return
    if dry_run:
        action("  restart idle tmux popup server")
        return
    if verbose:
        print("  restart idle tmux popup server")
    # Check again inside tmux in case a popup opened after the probe.
    stop = subprocess.run(
        [*popup, "if-shell", "-F", "#{==:#{server_sessions},0}", "kill-server"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    if stop.returncode != 0:
        action("  warn: tmux popup server restart failed")


def reload_tmux_conf(dry_run: bool, verbose: bool = False):
    """Refresh idle popups and re-source ~/.tmux.conf. A server holds its
    bindings in memory, so a pull that rewrites the conf — or renames a script
    the conf calls — leaves every key firing the old command until the server
    dies. The symlink is already correct in that case, so no other step here
    notices; the reload is unconditional whenever a server is up."""
    if shutil.which("tmux") is None:
        return
    restart_idle_tmux_popup(dry_run, verbose)
    conf = HOME / ".tmux.conf"
    if not conf.exists():
        return
    tmux = ["tmux"]
    if Path(os.environ.get("TMUX", "").rsplit(",", 2)[0]).name == "popup":
        tmux.extend(["-L", "default"])
    # source-file would spawn a server if none is running; only reload a live one.
    probe = subprocess.run(
        [*tmux, "list-sessions"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    if probe.returncode != 0:
        return
    if dry_run:
        action(f"  reload tmux conf ({conf})")
        return
    if verbose:
        print(f"  reload tmux conf ({conf})")
    if subprocess.run([*tmux, "source-file", str(conf)]).returncode != 0:
        action(f"  warn: tmux conf reload failed ({conf})")


# --- System provisioning (Debian/Ubuntu) ------------------------------------

def is_container():
    """Docker/Podman container or Coder workspace."""
    if Path("/.dockerenv").exists() or Path("/run/.containerenv").exists():
        return True
    if os.environ.get("container"):
        return True
    return any(k.startswith("CODER_") for k in os.environ)


# python3 can't self-install (it runs the installer); sync.sh checks for it first.
LINUX_APT_PACKAGES = [
    "build-essential",
    "curl",
    "jq",
    "xclip",
    "git-lfs",
    "bash-completion",
    "python3",
    "python-is-python3",
    "sysstat",
]

NODE_SETUP_URL = "https://deb.nodesource.com/setup_22.x"  # Node 22 LTS (nodesource)


def _missing_apt_packages(packages):
    missing = []
    for pkg in packages:
        r = subprocess.run(
            ["dpkg-query", "-W", "-f=${Status}", pkg],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        if r.returncode != 0 or b"install ok installed" not in r.stdout:
            missing.append(pkg)
    return missing


def _apt_install(packages):
    subprocess.run(["sudo", "apt-get", "update"], check=True)
    subprocess.run(["sudo", "apt-get", "install", "-y", *packages], check=True)


def _ensure_apt_packages(dry_run, verbose):
    missing = _missing_apt_packages(LINUX_APT_PACKAGES)
    if not missing:
        if verbose:
            print("  skip (apt packages present)")
        return
    action("  apt install: " + " ".join(missing))
    if dry_run:
        return
    _apt_install(missing)


def _systemctl_reports(expected, *args):
    result = subprocess.run(["systemctl", *args], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return result.returncode == 0 and result.stdout.strip() == expected


def _unit_settled(service, active_unit):
    """Enabled, running, and no drop-in awaiting a daemon-reload — a failed reload
    can leave a drop-in on disk while the old config stays active."""
    return (_systemctl_reports("enabled", "is-enabled", service)
            and _systemctl_reports("active", "is-active", active_unit)
            and _systemctl_reports("no", "show", "--property=NeedDaemonReload", "--value", active_unit))


def _write_root_file(path, data):
    if isinstance(data, str):
        data = data.encode()
    subprocess.run(["sudo", "mkdir", "-p", str(path.parent)], check=True)
    subprocess.run(["sudo", "tee", str(path)], input=data,
                   stdout=subprocess.DEVNULL, check=True)


def _ensure_sysstat(dry_run, verbose):
    if not Path("/run/systemd/system").is_dir():
        return

    timer = "sysstat-collect.timer"
    config = Path("/etc/sysstat/sysstat")
    drop_in = Path(f"/etc/systemd/system/{timer}.d/interval.conf")
    drop_in_text = "[Timer]\nOnCalendar=\nOnCalendar=*:*:00\n"
    config_text = config.read_text() if config.exists() else ""
    settings = dict(line.lstrip().split("=", 1) for line in config_text.splitlines() if "=" in line)
    desired = {"HISTORY": "28", "COMPRESSAFTER": "29"}
    updates = {key: value for key, value in desired.items() if settings.get(key) != value}
    update_drop_in = not drop_in.exists() or drop_in.read_text() != drop_in_text

    if not updates and not update_drop_in and _unit_settled("sysstat", timer):
        if verbose:
            print("  skip (sysstat configured)")
        return

    if updates:
        action("  configure sysstat: " + " ".join(f"{key}={value}" for key, value in updates.items()))
    if update_drop_in:
        action("  set sysstat collection interval to one minute")
    action(f"  enable sysstat and restart {timer}")
    if dry_run:
        return

    edits = []
    missing = []
    for key, value in updates.items():
        if key in settings:
            edits.extend(["-e", f"s/^[[:blank:]]*{key}=.*/{key}={value}/"])
        else:
            missing.append(f"{key}={value}\n")
    if edits:
        subprocess.run(["sudo", "sed", "-i", *edits, str(config)], check=True)
    if missing:
        separator = "\n" if config_text and not config_text.endswith("\n") else ""
        subprocess.run(["sudo", "tee", "-a", str(config)], input=separator + "".join(missing),
                       text=True, stdout=subprocess.DEVNULL, check=True)
    if update_drop_in:
        _write_root_file(drop_in, drop_in_text)
    subprocess.run(["sudo", "systemctl", "daemon-reload"], check=True)
    subprocess.run(["sudo", "systemctl", "enable", "--now", "sysstat"], check=True)
    subprocess.run(["sudo", "systemctl", "restart", timer], check=True)


# earlyoom matches these against the process name and shifts its oom_score by
# ±300. Under ExecStart, systemd reads `$$` as a literal `$`.
EARLYOOM_DROP_IN_TEXT = (
    "[Service]\n"
    "ExecStart=\n"
    "ExecStart=/usr/bin/earlyoom -r 3600"
    " --prefer ^(cc1|cc1plus|ld|ld[.]lld|ld[.]gold|mold|rustc)$$"
    " --avoid ^(gnome-shell|gnome-session-b|Xwayland|alacritty|tmux.*|sshd|claude)$$\n"
)
# Ubuntu's default has systemd-oomd kill the entire user session under memory
# pressure; this hands that job to earlyoom, which kills one process instead.
OOMD_USER_DROP_IN_TEXT = "[Service]\nManagedOOMMemoryPressure=auto\n"


def _ensure_earlyoom(dry_run, verbose):
    """Containers are skipped: their host owns OOM handling."""
    if not Path("/run/systemd/system").is_dir() or is_container():
        return

    missing = _missing_apt_packages(["earlyoom"])
    drop_ins = {
        Path("/etc/systemd/system/earlyoom.service.d/dotfiles.conf"): EARLYOOM_DROP_IN_TEXT,
        Path("/etc/systemd/system/user@.service.d/90-dotfiles-earlyoom.conf"): OOMD_USER_DROP_IN_TEXT,
    }
    stale = {path: text for path, text in drop_ins.items()
             if not path.exists() or path.read_text() != text}
    if not missing and not stale and _unit_settled("earlyoom", "earlyoom"):
        if verbose:
            print("  skip (earlyoom configured)")
        return

    if missing:
        action("  apt install: earlyoom")
    for path in stale:
        action(f"  write {path}")
    action("  enable and restart earlyoom")
    if dry_run:
        return

    if missing:
        _apt_install(missing)
    for path, text in stale.items():
        _write_root_file(path, text)
    subprocess.run(["sudo", "systemctl", "daemon-reload"], check=True)
    subprocess.run(["sudo", "systemctl", "enable", "--now", "earlyoom"], check=True)
    subprocess.run(["sudo", "systemctl", "restart", "earlyoom"], check=True)


# gh from GitHub's apt repo: Ubuntu's package lags upstream by years, while with
# the repo in place a plain `apt upgrade` keeps gh current. The pinned keyring
# carries both GitHub CLI signing keys; bump the sha when GitHub rotates.
GH_KEYRING = "/etc/apt/keyrings/githubcli-archive-keyring.gpg"
GH_KEYRING_URL = "https://cli.github.com/packages/githubcli-archive-keyring.gpg"
GH_KEYRING_SHA = "6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b"
GH_SOURCES = "/etc/apt/sources.list.d/github-cli.list"


def _ensure_gh(dry_run, verbose):
    keyring = Path(GH_KEYRING)
    sources = Path(GH_SOURCES)
    arch = subprocess.run(["dpkg", "--print-architecture"], text=True,
                          stdout=subprocess.PIPE, check=True).stdout.strip()
    sources_text = (f"deb [arch={arch} signed-by={GH_KEYRING}]"
                    " https://cli.github.com/packages stable main\n")
    stale_key = (not keyring.exists()
                 or hashlib.sha256(keyring.read_bytes()).hexdigest() != GH_KEYRING_SHA)
    stale_sources = not sources.exists() or sources.read_text() != sources_text
    # Ubuntu's gh counts as installed; a stale repo still triggers the install,
    # which upgrades it to GitHub's build.
    missing = _missing_apt_packages(["gh"])
    if not (stale_key or stale_sources or missing):
        if verbose:
            print("  skip (gh from GitHub's apt repo)")
        return

    if stale_key:
        action(f"  write {keyring}")
    if stale_sources:
        action(f"  write {sources}")
    action("  apt install: gh")
    if dry_run:
        return

    if stale_key:
        with tempfile.TemporaryDirectory(prefix="dotfiles-gh-") as tmp:
            download = os.path.join(tmp, "keyring.gpg")
            download_verified(GH_KEYRING_URL, GH_KEYRING_SHA, download)
            with open(download, "rb") as f:
                _write_root_file(keyring, f.read())
    if stale_sources:
        _write_root_file(sources, sources_text)
    try:
        _apt_install(["gh"])
    except (OSError, subprocess.CalledProcessError):
        # With both files current, Ubuntu's gh would pass for done on the next run.
        written = [str(path) for path, stale in ((keyring, stale_key), (sources, stale_sources)) if stale]
        if written:
            subprocess.run(["sudo", "rm", "-f", "--", *written], check=False)
        raise


def _ensure_node(dry_run, verbose):
    if shutil.which("node"):
        if verbose:
            print("  skip (node present)")
        return
    action("  install Node.js (nodesource setup_22.x)")
    if dry_run:
        return
    # nodesource's documented install: setup script adds the apt repo, then nodejs.
    # -E keeps the invoking env for the piped root shell.
    setup = subprocess.run(["curl", "-fsSL", NODE_SETUP_URL],
                           stdout=subprocess.PIPE, check=True)
    subprocess.run(["sudo", "-E", "bash", "-"], input=setup.stdout, check=True)
    subprocess.run(["sudo", "apt-get", "install", "-y", "nodejs"], check=True)


def _ensure_npm_cli(command, package, dry_run, verbose):
    if shutil.which(command):
        if verbose:
            print(f"  skip ({command} present)")
        return
    action(f"  npm install -g {package}")
    if dry_run:
        return
    subprocess.run(["sudo", "npm", "install", "-g", package], check=True)


def _ensure_claude_code(dry_run, verbose):
    _ensure_npm_cli("claude", "@anthropic-ai/claude-code", dry_run, verbose)


def _ensure_codex(dry_run, verbose):
    _ensure_npm_cli("codex", "@openai/codex", dry_run, verbose)


# Each CLI's own login check: local, works offline, exits 0 when logged in.
CLI_LOGIN_CHECKS = [
    ("claude", ["auth", "status"], "claude auth login"),
    ("codex", ["login", "status"], "codex login"),
]


def _check_cli_logins(verbose):
    """Warn about an installed agent CLI that isn't logged in: its headless runs
    (`claude -p`, `codex exec`) fail until someone logs in interactively."""
    for command, args, fix in CLI_LOGIN_CHECKS:
        path = shutil.which(command)
        if not path:
            continue
        try:
            r = subprocess.run([path, *args], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=30)
        except (subprocess.TimeoutExpired, OSError) as e:
            action(f"  warn: {command} login check failed: {e}")
            continue
        if r.returncode != 0:
            action(f"  warn: {command} not logged in, run `{fix}`")
        elif verbose:
            print(f"  skip ({command} logged in)")


def provision(dry_run, verbose):
    """Ensure Debian/Ubuntu prerequisites that can't be symlinked, then warn about
    agent CLIs needing a login. No-op elsewhere bar the login check; idempotent;
    a failing step warns rather than aborts."""
    if not IS_WINDOWS and shutil.which("apt-get"):
        for step in (_ensure_apt_packages, _ensure_sysstat, _ensure_earlyoom, _ensure_gh,
                     _ensure_node, _ensure_claude_code, _ensure_codex):
            try:
                step(dry_run, verbose)
            except (subprocess.CalledProcessError, OSError) as e:
                action(f"  warn: {step.__name__} failed: {e}")
    _check_cli_logins(verbose)


def main(extra_layers=(), install_root=None, provision=None, prepare=None):
    layers = [own_layer(), *extra_layers]
    if install_root is None:
        install_root = DOTFILES
    repos = load_repos(layers)
    core_repos = [name for name, repo in repos.items() if repo.tier == "core"]
    extra_repos = [name for name, repo in repos.items() if repo.tier == "extra"]

    parser = argparse.ArgumentParser(description="Install dotfiles symlinks")
    parser.add_argument("--dry-run", action="store_true", help="Preview without making changes")
    parser.add_argument("-v", "--verbose", action="store_true", help="Show already-linked skips")
    parser.add_argument("--no-provision", action="store_true",
                        help="Skip the provision() prerequisites step (apt, runtimes)")
    parser.add_argument(
        "--extra", nargs="+", choices=sorted(extra_repos), default=[], metavar="REPO",
        help="Also clone optional repos into ~/repos (choices: %(choices)s)",
    )
    args = parser.parse_args()
    if IS_WINDOWS and args.extra:
        parser.error("--extra: repos are not cloned on Windows")

    if args.dry_run:
        print("DRY RUN — no changes will be made\n")

    if args.verbose:
        platform = "Windows"
        if not IS_WINDOWS:
            platform = "Linux"
            try:
                with open("/proc/version") as f:
                    if "microsoft" in f.read().lower():
                        platform = "Linux (WSL)"
            except FileNotFoundError:
                pass
        print(f"Platform: {platform}")
        print(f"Dotfiles: {install_root}")
        print(f"Home:     {HOME}\n")

    verify_dotfiles_location(install_root)

    # A layer's install-time work that decides its own mappings: runs before they
    # merge, and regardless of --no-provision.
    if prepare is not None:
        prepare(args.dry_run)

    # System-level prerequisites that can't be symlinked (apt packages, runtimes).
    # --no-provision skips them for environments that supply their own (e.g. a
    # container reusing only the symlinks).
    if provision is not None and not args.no_provision:
        provision(args.dry_run, args.verbose)

    clone_failed = False
    for name in [*core_repos, *args.extra]:
        if not clone_repo(name, repos[name].remote, args.dry_run, args.verbose):
            clone_failed = True

    # Repos that ship a links= table join as layers, after cloning so a just-cloned
    # --extra links in the same run. Presence-gated, so a bare re-run relinks only
    # repos on disk; the existing merge/link/prune pipeline does the rest.
    layers = layers + repo_link_layers(repos, args.verbose)

    if not IS_WINDOWS:
        for layer in layers:
            for url, dir_rel, strip, sha in layer.url_artifacts:
                fetch_url_artifact(url, layer.root / dir_rel, strip, sha, args.dry_run, args.verbose)

    for root, src_rel, dst_rel in merge_mappings(layers):
        src = root / src_rel
        dst = HOME / dst_rel
        if not src.exists():
            action(f"  warn: source not found {src}")
            continue
        link(src, dst, args.dry_run, args.verbose)

    if IS_WINDOWS:
        for src_rel, dst_rel in WINDOWS_COPY:
            src = DOTFILES / src_rel
            if not src.exists():
                action(f"  warn: source not found {src}")
                continue
            copy_file(src, HOME / dst_rel, args.dry_run, args.verbose)

    for layer in layers:
        prune(layer.root, layer.removed, args.dry_run, args.verbose)

    apply_gnome_keybindings(args.dry_run, args.verbose)
    reload_tmux_conf(args.dry_run, args.verbose)

    if _actions_taken == 0:
        print("install: ✓")
    if clone_failed:
        sys.exit(1)


if __name__ == "__main__":
    main(provision=provision)
