use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Clone, Debug)]
pub struct Project {
    pub name: String,
    pub checkout: PathBuf,
}

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub enum Lane {
    Turn,
    Working,
    Drop,
    Broken,
}

impl Lane {
    pub fn heading(self) -> &'static str {
        match self {
            Self::Turn => "YOUR TURN",
            Self::Working => "WORKING",
            Self::Drop => "DROP",
            Self::Broken => "BROKEN",
        }
    }
}

/// Where tmux shows a lab.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Shown {
    /// A lab window in a hidden session with panes kept beside Claude.
    Split,
    /// In a window named after it.
    Window,
    /// Its Claude session is attached in a pane of some other window.
    Pane,
    Nowhere,
    /// tmux couldn't be asked.
    Unknown,
}

impl Shown {
    pub fn marker(self) -> char {
        match self {
            Self::Split => 'S',
            Self::Window => 'W',
            Self::Pane => 'P',
            Self::Nowhere => ' ',
            Self::Unknown => '?',
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Pin {
    Unpinned,
    Pinned,
    Unknown,
}

impl Pin {
    pub fn marker(self) -> char {
        match self {
            Self::Unpinned => ' ',
            Self::Pinned => '↑',
            Self::Unknown => '?',
        }
    }
}

pub struct Lab {
    pub lane: Lane,
    pub name: String,
    pub task: String,
    /// The session is blocked on a question.
    pub asks: bool,
    pub dirty: String,
    pub ahead: String,
    pub status: String,
    pub reason: String,
    /// The task's whole slug, which the lab name cuts short. Empty without a task.
    pub slug: String,
    pub shown: Shown,
    pub pin: Pin,
}

impl Lab {
    /// The name as the dashboard shows it: `hlab-126-slug` is `126 slug`, or
    /// `h126 slug` with its backend.
    pub fn label(&self, show_backend: bool) -> String {
        let Some((backend, rest)) = self.name.split_once("lab-") else {
            return self.name.clone();
        };
        if !matches!(backend, "h" | "d" | "c") {
            return self.name.clone();
        }
        let (number, slug) = rest.split_once('-').unwrap_or((rest, ""));
        if !number.bytes().all(|b| b.is_ascii_digit()) {
            return if show_backend {
                format!("{backend} {rest}")
            } else {
                rest.into()
            };
        }
        let backend = if show_backend { backend } else { "" };
        let slug = if self.slug.is_empty() {
            slug
        } else {
            &self.slug
        };
        format!("{backend}{number} {slug}").trim_end().into()
    }

    pub fn parse(line: &str) -> Result<Self, String> {
        let fields: Vec<_> = line.split('\t').collect();
        let [
            lane,
            name,
            _,
            task,
            session,
            dirty,
            ahead,
            status,
            reason,
            slug,
        ] = fields.as_slice()
        else {
            return Err("lab-lanes.sh returned a row without ten fields".into());
        };
        let lane = match *lane {
            "turn" => Lane::Turn,
            "working" => Lane::Working,
            "drop" => Lane::Drop,
            "broken" => Lane::Broken,
            other => return Err(format!("lab-lanes.sh returned an unknown lane: {other}")),
        };
        Ok(Self {
            lane,
            name: (*name).into(),
            task: (*task).into(),
            asks: *session == "waiting",
            dirty: (*dirty).into(),
            ahead: (*ahead).into(),
            status: (*status).into(),
            reason: (*reason).into(),
            slug: (*slug).into(),
            shown: Shown::Nowhere,
            pin: Pin::Unpinned,
        })
    }

    /// Whether a window of this name is the lab's own: its whole name, or its
    /// number with or without the backend before it or slug words after it.
    fn owns_window(&self, window: &str) -> bool {
        if window == self.name {
            return true;
        }
        let Some((backend, rest)) = self.name.split_once("lab-") else {
            return false;
        };
        let Some((number, _)) = rest.split_once('-') else {
            return false;
        };
        window
            .strip_prefix(number)
            .is_some_and(|words| words.is_empty() || words.starts_with('-'))
            || window == format!("{backend}lab-{number}")
    }

    fn shown_in(&self, panes: &str, project: &Path) -> Shown {
        // A container's or workspace's pane runs docker or ssh, whatever runs inside.
        let host = self.name.starts_with("hlab-");
        let mut shown = Shown::Nowhere;
        for line in panes.lines() {
            let (visibility, line) = line.split_once(' ').unwrap_or_default();
            let (hidden, count, is_claude, line) = if visibility == "H" {
                let mut fields = line.splitn(3, ' ');
                (
                    true,
                    fields
                        .next()
                        .and_then(|n| n.parse::<u32>().ok())
                        .unwrap_or_default(),
                    fields.next() == Some("1"),
                    fields.next().unwrap_or_default(),
                )
            } else {
                (false, 0, false, line)
            };
            let mut fields = line.splitn(4, ' ');
            let (Some(lab), Some(claude), Some(window), Some(checkout)) =
                (fields.next(), fields.next(), fields.next(), fields.next())
            else {
                continue;
            };
            if lab != self.name || !checkout_matches(checkout, project) {
                continue;
            }
            if hidden {
                if count > 1 || !is_claude {
                    return Shown::Split;
                }
            } else if self.owns_window(window) {
                shown = Shown::Window;
            } else if shown != Shown::Window && (claude == "1" || !host) {
                shown = Shown::Pane;
            }
        }
        shown
    }

    fn unlanded(&self) -> bool {
        self.dirty == "1" || !matches!(self.ahead.as_str(), "0" | "?")
    }

    pub fn sort_key(&self) -> (Lane, bool, bool, bool) {
        (
            self.lane,
            self.pin != Pin::Pinned,
            !self.asks,
            !self.unlanded(),
        )
    }

    /// The rows that report a failed `docker ps` or `coder list`.
    pub fn is_backend_diagnostic(&self) -> bool {
        matches!(self.name.as_str(), "docker" | "coder")
    }
}

#[derive(Clone)]
pub struct Task {
    pub id: String,
    pub planned: bool,
}

pub struct TaskList {
    pub tasks: Vec<Task>,
    pub error: Option<String>,
}

pub enum Action {
    New,
    Start { task: Task, plan: bool },
    View { lab: String },
    Window { lab: String },
    Drop { lab: String, force: bool },
}

pub enum Finished {
    Message(String),
    Force { lab: String, reason: String },
}

#[derive(Clone)]
pub struct Scripts {
    pub path: Option<OsString>,
    pub pin_root: Option<PathBuf>,
}

impl Default for Scripts {
    fn default() -> Self {
        // lab-rename.sh and lab-destroy.sh use this same directory.
        let state = std::env::var_os("XDG_STATE_HOME")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .or_else(|| {
                std::env::var_os("HOME")
                    .filter(|value| !value.is_empty())
                    .map(|home| PathBuf::from(home).join(".local/state"))
            });
        Self {
            path: None,
            pin_root: state.map(|state| state.join("lab-pins")),
        }
    }
}

fn pin_name(name: &str) -> io::Result<&OsStr> {
    Path::new(name)
        .file_name()
        .filter(|part| *part == OsStr::new(name))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid pin name"))
}

impl Scripts {
    fn command(&self, dir: &Path, program: &str) -> Command {
        let mut cmd = Command::new(program);
        // An inherited override would beat `dir` when a script resolves its project.
        cmd.current_dir(dir)
            .env("PWD", dir)
            .env_remove("LAB_PROJECT_OVERRIDE")
            .stdin(Stdio::null());
        if let Some(path) = &self.path {
            cmd.env("PATH", path);
        }
        cmd
    }

    fn text(&self, cmd: &mut Command) -> Result<String, String> {
        let program = cmd.get_program().to_string_lossy().into_owned();
        let out = cmd.output().map_err(|e| format!("{program}: {e}"))?;
        if out.status.success() {
            Ok(String::from_utf8_lossy(&out.stdout).into_owned())
        } else {
            Err(last_line(&out.stderr).unwrap_or_else(|| format!("{program}: {}", out.status)))
        }
    }

    fn project_at(&self, dir: &Path) -> Result<Project, String> {
        let name = self.text(&mut self.command(dir, "find-project.sh"))?;
        let checkout = self.text(self.command(dir, "lab-lanes.sh").arg("--checkout"))?;
        Ok(Project {
            name: name.trim_end_matches('\n').to_owned(),
            checkout: checkout.trim_end_matches('\n').into(),
        })
    }

    pub fn projects(&self, cwd: &Path, with: Option<&Path>) -> Result<Vec<Project>, String> {
        let first = self.project_at(cwd)?;
        let mut projects = vec![first];
        if let Some(with) = with {
            let path = cwd.join(with);
            let dir = if path.is_dir() || with.as_os_str().as_encoded_bytes().contains(&b'/') {
                path
            } else {
                let checkout = self.text(
                    self.command(cwd, "lab-lanes.sh")
                        .args(["--checkout"])
                        .arg(with),
                )?;
                PathBuf::from(checkout.trim_end_matches('\n'))
            };
            let second = self.project_at(&dir)?;
            if second.name != projects[0].name {
                projects.push(second);
            }
        }
        Ok(projects)
    }

    pub fn list(&self, project: &Project) -> Result<Vec<Lab>, String> {
        let raw = self.text(&mut self.command(&project.checkout, "lab-lanes.sh"))?;
        let mut rows = raw.lines().map(Lab::parse).collect::<Result<Vec<_>, _>>()?;
        // The checkout goes last: it may hold spaces.
        let panes = self.text(self.command(&project.checkout, "tmux").args([
            "list-panes",
            "-a",
            "-F",
            concat!(
                "#{?@lab_hidden,H #{window_panes} #{?@lab_claude,1,0},V} ",
                "#{?@lab_hidden,#{@lab_window},#{@lab}} #{==:#{pane_current_command},claude} ",
                "#{s/ /_/:window_name} #{?@lab_hidden,#{@lab_window_checkout},#{@lab_checkout}}"
            ),
        ]));
        for lab in rows.iter_mut().filter(|lab| !lab.is_backend_diagnostic()) {
            lab.shown = match &panes {
                Ok(panes) => lab.shown_in(panes, &project.checkout),
                Err(_) => Shown::Unknown,
            };
        }
        rows.sort_by_key(Lab::sort_key);
        Ok(rows)
    }

    fn pin_dir(&self, project: &Project) -> io::Result<PathBuf> {
        let root = self
            .pin_root
            .as_ref()
            .ok_or_else(|| io::Error::other("no state directory"))?;
        Ok(root.join(pin_name(&project.name)?))
    }

    fn read_pins(&self, project: &Project) -> io::Result<HashSet<OsString>> {
        match fs::read_dir(self.pin_dir(project)?) {
            Ok(entries) => entries
                .map(|entry| entry.map(|entry| entry.file_name()))
                .collect(),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(HashSet::new()),
            Err(error) => Err(error),
        }
    }

    pub fn load_pins(&self, project: &Project, labs: &mut [Lab]) {
        let pins = self.read_pins(project);
        for lab in labs.iter_mut().filter(|lab| !lab.is_backend_diagnostic()) {
            lab.pin = match &pins {
                Ok(names) if names.contains(OsStr::new(&lab.name)) => Pin::Pinned,
                Ok(_) => Pin::Unpinned,
                Err(_) => Pin::Unknown,
            };
        }
    }

    pub fn toggle_pin(&self, project: &Project, lab: &str) -> Result<Pin, String> {
        let lookup_failed = |error| format!("Could not toggle pin for {lab}: {error}");
        let dir = self.pin_dir(project).map_err(lookup_failed)?;
        let path = dir.join(pin_name(lab).map_err(lookup_failed)?);
        match fs::symlink_metadata(&path) {
            Ok(_) => fs::remove_file(path)
                .map(|()| Pin::Unpinned)
                .map_err(|error| format!("Could not unpin {lab}: {error}")),
            Err(error) if error.kind() == io::ErrorKind::NotFound => fs::create_dir_all(dir)
                .and_then(|()| fs::File::create_new(path))
                .map(|_| Pin::Pinned)
                .map_err(|error| format!("Could not pin {lab}: {error}")),
            Err(error) => Err(lookup_failed(error)),
        }
    }

    pub fn go_to(&self, project: &Project, lab: &str) -> Result<(), String> {
        if self.switch_to_pane(project, lab, false)? {
            Ok(())
        } else {
            Err(format!("No pane shows {lab}"))
        }
    }

    /// Whether a pane shows the lab, switching the client to it if so. A kept
    /// popup's panes don't count. With `defer_to_hidden`, a kept popup makes it
    /// false even when another pane shows the lab, so the caller brings it out.
    fn switch_to_pane(
        &self,
        project: &Project,
        lab: &str,
        defer_to_hidden: bool,
    ) -> Result<bool, String> {
        let tmux = || self.command(&project.checkout, "tmux");
        let panes = self.text(tmux().args([
            "list-panes",
            "-a",
            "-F",
            concat!(
                "#{?@lab_hidden,H,V} #{pane_id} #{?@lab_hidden,#{@lab_window},#{@lab}} ",
                "#{?@lab_hidden,#{@lab_window_checkout},#{@lab_checkout}}"
            ),
        ]))?;
        let mut target = None;
        for line in panes.lines() {
            let mut fields = line.splitn(4, ' ');
            let (Some(kind), Some(pane), Some(name), Some(checkout)) =
                (fields.next(), fields.next(), fields.next(), fields.next())
            else {
                continue;
            };
            if name != lab || !checkout_matches(checkout, &project.checkout) {
                continue;
            }
            if kind == "H" {
                if defer_to_hidden {
                    return Ok(false);
                }
            } else if target.is_none() {
                target = Some(pane);
            }
        }
        let Some(pane) = target else {
            return Ok(false);
        };
        self.text(tmux().args(["switch-client", "-Z", "-t", pane]))?;
        Ok(true)
    }

    /// The project's startable tasks, with what kept any status from being listed.
    pub fn tasks(&self, project: &Project) -> TaskList {
        let mut tasks = Vec::new();
        let mut error = None;
        for status in ["todo", "planned"] {
            match self.text(self.command(&project.checkout, "taskania").args([
                "list",
                "--project",
                &project.name,
                "--status",
                status,
                "--ids",
            ])) {
                Ok(ids) => tasks.extend(ids.lines().map(|id| Task {
                    id: id.into(),
                    planned: status == "planned",
                })),
                Err(reason) => error = Some(reason),
            }
        }
        TaskList { tasks, error }
    }

    pub fn act(&self, project: &Project, action: Action) -> Result<Finished, String> {
        let command = |program| self.command(&project.checkout, program);
        let view = |program, lab| {
            let mut cmd = command(program);
            cmd.env("LAB_PROJECT_OVERRIDE", &project.name).arg(lab);
            let (success, _, line) = action_output(&mut cmd)?;
            if success {
                Ok(Finished::Message(String::new()))
            } else {
                Err(line.unwrap_or_else(|| format!("{program} failed")))
            }
        };
        match action {
            Action::New => {
                let mut cmd = command("lab-new.sh");
                let (success, _, line) = action_output(&mut cmd)?;
                if success {
                    Ok(Finished::Message(format!(
                        "Created {}",
                        line.unwrap_or_else(|| "tmp lab".into())
                    )))
                } else {
                    Err(line.unwrap_or_else(|| "lab-new.sh failed".into()))
                }
            }
            Action::Start { task, plan } => {
                let backend = self.text(command("lab-lanes.sh").arg("--default-backend"))?;
                let backend = backend.trim();
                if backend.is_empty() {
                    return Err(format!("{} declares no default lab backend", project.name));
                }
                let verb = if plan {
                    "/plan-task"
                } else if task.planned {
                    "/implement-task"
                } else {
                    "/yolo-task"
                };
                // No LAB_PROJECT_OVERRIDE: the lab's session would inherit it.
                let mut cmd = command("lab-start.sh");
                cmd.args([
                    "--detach",
                    &task.id,
                    &format!("{verb} {}", task.id),
                    backend,
                ]);
                let mut note = "";
                if plan {
                    let usage = self.text(&mut command("fable-usage.sh")).ok();
                    let usage = usage.and_then(|s| s.trim().parse::<i64>().ok());
                    if usage.is_none() {
                        note = " (Fable usage unknown)";
                    }
                    let model = if usage.is_some_and(|n| n > 95) {
                        "opus"
                    } else {
                        "fable"
                    };
                    cmd.args(["--model", model]);
                } else {
                    // It orchestrates: the implementer and reviewers set their own models.
                    cmd.args(["--model", "sonnet"]);
                }
                cmd.args(["--effort", "medium"]);
                let (success, _, line) = action_output(&mut cmd)?;
                let message = line.unwrap_or_else(|| {
                    if success {
                        format!("Started {}", task.id)
                    } else {
                        format!("Could not start {}", task.id)
                    }
                });
                if success {
                    Ok(Finished::Message(message + note))
                } else {
                    Err(message)
                }
            }
            Action::View { lab } => view("lab-view-popup.sh", lab),
            Action::Window { lab } => {
                if self.switch_to_pane(project, &lab, true)? {
                    Ok(Finished::Message(String::new()))
                } else {
                    view("lab-view-window.sh", lab)
                }
            }
            Action::Drop { lab, force } => {
                let mut cmd = command("lab-drop.sh");
                cmd.env("LAB_PROJECT_OVERRIDE", &project.name);
                if force {
                    cmd.arg("--force");
                }
                cmd.arg(&lab);
                let (success, code, line) = action_output(&mut cmd)?;
                if success {
                    Ok(Finished::Message(format!("Dropped {lab}")))
                } else if let (false, Some(1), Some(reason)) = (force, code, &line) {
                    Ok(Finished::Force {
                        lab,
                        reason: reason.clone(),
                    })
                } else {
                    Err(line.unwrap_or_else(|| {
                        format!(
                            "lab-drop.sh: exit status: {}",
                            code.map_or_else(|| "signal".into(), |n| n.to_string())
                        )
                    }))
                }
            }
        }
    }
}

pub(super) fn checkout_matches(tag: &str, checkout: &Path) -> bool {
    let path = Path::new(tag);
    tag.is_empty()
        || path == checkout
        || path
            .canonicalize()
            .is_ok_and(|pane| checkout.canonicalize().is_ok_and(|project| pane == project))
}

fn last_line(bytes: &[u8]) -> Option<String> {
    String::from_utf8_lossy(bytes)
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(|line| line.replace(char::is_control, " "))
}

// Merge at the child so the last line is correct across both streams.
fn action_output(command: &mut Command) -> Result<(bool, Option<i32>, Option<String>), String> {
    let mut run = || -> io::Result<_> {
        let (mut reader, writer) = io::pipe()?;
        let child = command.stdout(writer.try_clone()?).stderr(writer).spawn();
        // `command` still holds the pipe's writers; the read would never end.
        command.stdout(Stdio::null()).stderr(Stdio::null());
        let mut child = child?;
        let mut data = Vec::new();
        let read = reader.read_to_end(&mut data);
        let status = child.wait()?;
        read?;
        Ok((status.success(), status.code(), last_line(&data)))
    };
    run().map_err(|e| format!("{}: {e}", command.get_program().to_string_lossy()))
}
