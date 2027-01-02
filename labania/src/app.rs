use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::time::{Duration, Instant};

use ratatui::Frame;
use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use ratatui::layout::{Constraint, Layout, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{List, ListItem, ListState, Paragraph, Wrap};

use crate::labs::{Action, Finished, Lab, Lane, Pin, Project, Task, TaskList};

const INFO_FOR: Duration = Duration::from_secs(5);
const ERROR_FOR: Duration = Duration::from_secs(30);

/// How often the labs, and the open start menu's tasks, are listed again.
pub const REFRESH_EVERY: Duration = Duration::from_secs(5);

/// How long the start menu and the lab cursor outlive the last key.
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(60);

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct ActionId(usize);

pub enum Effect {
    Quit,
    /// List every column's tasks.
    ListTasks,
    Run(usize, Action, ActionId),
    GoTo(usize, String),
    TogglePin(usize, String),
}

pub enum Mode {
    Labs,
    Menu(StartMenu),
}

/// The start menu: each project's tasks in its own column.
pub struct StartMenu {
    /// Column and row; row 0 is the new tmp lab, tasks follow.
    pub cursor: (usize, usize),
    columns: Vec<MenuColumn>,
    /// When a listing was last asked for.
    asked: Instant,
}

#[derive(Default)]
struct MenuColumn {
    /// None until listed.
    list: Option<TaskList>,
    /// The tasks come from a listing without an error.
    complete: bool,
    /// Running starts and starts that succeeded with this menu open.
    hidden: HashSet<String>,
    view: ListState,
}

impl MenuColumn {
    fn tasks(&self) -> impl Iterator<Item = &Task> {
        self.list
            .iter()
            .flat_map(|list| &list.tasks)
            .filter(|task| !self.hidden.contains(&task.id))
    }

    /// A failed listing may lack tasks that still exist, so it doesn't replace a
    /// complete one.
    fn set_list(&mut self, new: TaskList) {
        match &mut self.list {
            Some(list) if self.complete && new.error.is_some() => list.error = new.error,
            list => {
                self.complete = new.error.is_none();
                *list = Some(new);
            }
        }
    }
}

impl StartMenu {
    fn move_to(&mut self, column: usize, row: usize) {
        let column = column.min(self.columns.len() - 1);
        let row = match &self.columns[column].list {
            Some(_) => row.min(self.columns[column].tasks().count()),
            // Clamped once listed.
            None if column == self.cursor.0 => self.cursor.1,
            None => row,
        };
        self.cursor = (column, row);
    }

    fn action(&self, plan: bool) -> Option<Action> {
        let (column, row) = self.cursor;
        self.columns[column].list.as_ref()?;
        let Some(index) = row.checked_sub(1) else {
            return (!plan).then_some(Action::New);
        };
        let task = self.columns[column].tasks().nth(index)?.clone();
        (!plan || !task.planned).then_some(Action::Start { task, plan })
    }

    fn show_task(&mut self, column: usize, task: &str, reselect: bool) {
        let list = &mut self.columns[column];
        list.hidden.remove(task);
        if self.cursor.0 == column
            && let Some(index) = list.tasks().position(|row| row.id == task)
        {
            let row = index + 1;
            if reselect {
                self.cursor.1 = row;
            } else if self.cursor.1 >= row {
                self.cursor.1 += 1;
            }
        }
    }
}

pub struct Column {
    pub project: Project,
    listing: Result<Vec<Lab>, String>,
    /// Labs kept out of the rows by a drop.
    hidden: HashMap<String, Hidden>,
    view: ListState,
}

enum Hidden {
    Dropping,
    Dropped,
    /// Dropped, with one listing since.
    Listed,
}

impl Column {
    /// The listed labs, less those being dropped.
    fn labs(&self) -> impl Iterator<Item = &Lab> {
        self.listing
            .iter()
            .flatten()
            .filter(|lab| !self.hidden.contains_key(&lab.name))
    }

    /// The rows on screen, which the cursor indexes: without `show_all`, a lab
    /// whose task is stale is hidden.
    fn rows(&self, show_all: bool) -> Vec<&Lab> {
        let mut rows: Vec<_> = self
            .labs()
            .filter(|lab| show_all || lab.task != "stale")
            .collect();
        // Keep the listing's order for ties when a pin is removed.
        rows.sort_by_key(|lab| lab.sort_key());
        rows
    }

    fn position(&self, show_all: bool, lab: &str) -> Option<usize> {
        let rows = self.rows(show_all);
        rows.iter().position(|row| row.name == lab)
    }

    fn last_row(&self, show_all: bool) -> Option<usize> {
        self.rows(show_all).len().checked_sub(1)
    }

    /// The matching row, else `index` clamped to the last row.
    fn row_of(&self, show_all: bool, index: usize, matches: impl FnMut(&Lab) -> bool) -> usize {
        let rows = self.rows(show_all);
        rows.iter()
            .copied()
            .position(matches)
            .unwrap_or_else(|| index.min(rows.len().saturating_sub(1)))
    }

    fn set_listing(&mut self, listing: Result<Vec<Lab>, String>) {
        if listing.is_ok() {
            // The first listing after a drop may have begun before it ended. The
            // second can't have: a lab in it is there, perhaps a new one reusing
            // a tmp name.
            self.hidden.retain(|_, hidden| match hidden {
                Hidden::Dropping => true,
                Hidden::Dropped => {
                    *hidden = Hidden::Listed;
                    true
                }
                Hidden::Listed => false,
            });
        }
        self.listing = listing;
    }
}

enum Target {
    Tmp,
    Task(String),
    View,
    Window(String),
    Lab(String),
}

struct Running {
    column: usize,
    target: Target,
    progress: String,
}

struct ForcePrompt {
    column: usize,
    lab: String,
    reason: String,
}

#[derive(PartialEq)]
enum MessageKind {
    /// Always the newest running action's.
    Progress,
    Result,
    Failure,
}

struct Message {
    text: String,
    kind: MessageKind,
    lifetime: Duration,
    until: Instant,
}

pub struct App {
    pub columns: Vec<Column>,
    /// Column and row, counting only the rows shown.
    pub cursor: Option<(usize, usize)>,
    show_all: bool,
    pub mode: Mode,
    message: Option<Message>,
    /// Oldest first.
    running: BTreeMap<ActionId, Running>,
    next_action: usize,
    /// The start or drop made by the latest key press; if it fails, the cursor
    /// returns to its task or lab.
    last_run_key: Option<ActionId>,
    prompts: VecDeque<ForcePrompt>,
    /// The cursor's lab and last seen lane while a listing error hides the rows. No
    /// lane after a failed drop: the cursor follows that lab anywhere.
    hidden_lab: Option<(String, Option<Lane>)>,
    last_key: Instant,
}

impl App {
    pub fn new(projects: Vec<Project>) -> Self {
        Self {
            columns: projects
                .into_iter()
                .map(|project| Column {
                    project,
                    listing: Err("Loading labs…".into()),
                    hidden: HashMap::new(),
                    view: ListState::default(),
                })
                .collect(),
            cursor: None,
            show_all: false,
            mode: Mode::Labs,
            message: None,
            running: BTreeMap::new(),
            next_action: 0,
            last_run_key: None,
            prompts: VecDeque::new(),
            hidden_lab: None,
            last_key: Instant::now(),
        }
    }

    pub fn message(&self) -> &str {
        self.message.as_ref().map_or("", |message| &message.text)
    }

    fn show_message(&mut self, kind: MessageKind, text: String, lifetime: Duration) {
        self.message = Some(Message {
            text,
            kind,
            lifetime,
            until: Instant::now() + lifetime,
        });
    }

    pub fn report_failure(&mut self, text: String) {
        self.show_message(MessageKind::Failure, text, ERROR_FOR);
    }

    fn message_is(&self, kind: MessageKind) -> bool {
        self.message
            .as_ref()
            .is_some_and(|message| message.kind == kind)
    }

    fn failure_showing(&self) -> bool {
        self.message_is(MessageKind::Failure)
            && self
                .message
                .as_ref()
                .is_some_and(|message| Instant::now() < message.until)
    }

    /// Keeps a message that a running action or a prompt in front still needs.
    pub fn clear_idle_message(&mut self) {
        if self.running.is_empty() && self.prompts.is_empty() {
            self.message = None;
        }
    }

    /// The progress line of an action that ended without a message gives way to
    /// what still runs.
    fn retire_progress(&mut self) {
        if self.message_is(MessageKind::Progress) {
            let newest = self.running.values().next_back();
            match newest.map(|running| running.progress.clone()) {
                Some(progress) => self.show_message(MessageKind::Progress, progress, INFO_FOR),
                None => self.message = None,
            }
        }
    }

    fn viewing(&self) -> bool {
        self.running
            .values()
            .any(|running| matches!(running.target, Target::View))
    }

    /// The lab's pane isn't tagged until its window is ready, so the check for a
    /// pane already showing it can't see one still opening.
    fn opening_window(&self, column: usize, lab: &str) -> bool {
        self.running.values().any(|running| {
            running.column == column
                && matches!(&running.target, Target::Window(opening) if opening == lab)
        })
    }

    pub fn refreshed(&mut self, column: usize, listing: Result<Vec<Lab>, String>) {
        let mut gone = None;
        // Tmp names are reused: the answer must not reach a lab made since.
        if let Ok(labs) = &listing
            && !labs.iter().any(Lab::is_backend_diagnostic)
        {
            self.prompts.retain(|prompt| {
                if prompt.column == column && !labs.iter().any(|lab| lab.name == prompt.lab) {
                    gone = Some(format!("{} is gone", prompt.lab));
                    false
                } else {
                    true
                }
            });
        }
        let col = &mut self.columns[column];
        if let Some((selected, index)) = self.cursor
            && selected == column
        {
            let shown = col
                .rows(self.show_all)
                .get(index)
                .map(|lab| (lab.name.clone(), Some(lab.lane)));
            let prior = shown.or(self.hidden_lab.take());
            col.set_listing(listing);
            if col.listing.is_ok() {
                // A lab gone to work leaves the cursor for the next one in the queue.
                let row = col.row_of(self.show_all, index, |lab| {
                    prior.as_ref().is_some_and(|(name, lane)| {
                        lab.name == *name
                            && !(*lane == Some(Lane::Turn) && lab.lane == Lane::Working)
                    })
                });
                self.cursor = Some((column, row));
            } else {
                self.hidden_lab = prior;
            }
        } else {
            col.set_listing(listing);
        }
        // A failure still here landed behind the prompt.
        if let Some(message) = gone
            && !self.failure_showing()
        {
            self.show_message(MessageKind::Result, message, ERROR_FOR);
        }
    }

    pub fn set_pin(&mut self, column: usize, name: &str, pin: Pin) {
        if let Ok(labs) = &mut self.columns[column].listing
            && let Some(lab) = labs.iter_mut().find(|lab| lab.name == name)
        {
            lab.pin = pin;
        }
    }

    pub fn tasks_listed(&mut self, column: usize, list: TaskList) {
        let Mode::Menu(menu) = &mut self.mode else {
            return;
        };
        let (selected, row) = menu.cursor;
        let col = &mut menu.columns[column];
        if selected != column {
            col.set_list(list);
            return;
        }
        let task = row
            .checked_sub(1)
            .and_then(|index| col.tasks().nth(index))
            .map(|task| task.id.clone());
        col.set_list(list);
        let index = task.and_then(|id| col.tasks().position(|task| task.id == id));
        menu.move_to(column, index.map_or(row, |index| index + 1));
    }

    /// Whether the open start menu's tasks are to be listed again. A yes starts
    /// the next wait.
    pub fn relist_due(&mut self, now: Instant) -> bool {
        let Mode::Menu(menu) = &mut self.mode else {
            return false;
        };
        let due = now.duration_since(menu.asked) >= REFRESH_EVERY;
        if due {
            menu.asked = now;
        }
        due
    }

    pub fn tick(&mut self, now: Instant) {
        // The popup takes the keys, so the wait starts when it closes.
        if self.viewing() {
            self.last_key = now;
        }
        if now.duration_since(self.last_key) >= IDLE_TIMEOUT {
            self.mode = Mode::Labs;
            self.cursor = None;
        }
        // A prompt or a view's popup covers the message: its time starts once it
        // can be read.
        if !self.prompts.is_empty() || self.viewing() {
            if let Some(message) = &mut self.message {
                message.until = now + message.lifetime;
            }
        } else if self.running.is_empty()
            && self
                .message
                .as_ref()
                .is_some_and(|message| now >= message.until)
        {
            self.message = None;
        }
    }

    pub fn running_count(&self) -> usize {
        self.running.len()
    }

    pub fn finished(&mut self, id: ActionId, result: Result<Finished, String>) -> usize {
        let Running { column, target, .. } = self.running.remove(&id).unwrap();
        if let Target::Lab(lab) = &target {
            if matches!(result, Ok(Finished::Message(_))) {
                self.columns[column]
                    .hidden
                    .insert(lab.clone(), Hidden::Dropped);
            } else {
                self.show_lab(column, lab, self.last_run_key == Some(id));
            }
        }
        match result {
            Ok(Finished::Message(message)) if message.is_empty() => self.retire_progress(),
            Ok(Finished::Message(message)) => {
                if !self.failure_showing() {
                    self.show_message(MessageKind::Result, message, INFO_FOR);
                }
            }
            Err(message) => {
                if let Target::Task(task) = target
                    && let Mode::Menu(menu) = &mut self.mode
                {
                    menu.show_task(column, &task, self.last_run_key == Some(id));
                }
                self.report_failure(message);
            }
            Ok(Finished::Force { lab, reason }) => {
                // The reason shows in the prompt only.
                self.retire_progress();
                self.prompts.push_back(ForcePrompt {
                    column,
                    lab,
                    reason,
                });
            }
        }
        column
    }

    pub fn input(&mut self, key: KeyEvent) -> Option<Effect> {
        use KeyCode::*;
        if key.kind == KeyEventKind::Release {
            return None;
        }
        self.last_key = Instant::now();
        self.last_run_key = None;
        if key.code == Char('c') && key.modifiers == KeyModifiers::CONTROL {
            return Some(Effect::Quit);
        }
        // The terminals send Shift+Enter as "\n", which parses as Ctrl+J.
        let shift_enter = key.code == Char('j') && key.modifiers == KeyModifiers::CONTROL;
        if !key.modifiers.is_empty() && !shift_enter {
            return None;
        }

        if matches!(key.code, Char('y' | 'n') | Esc)
            && let Some(ForcePrompt { column, lab, .. }) = self.prompts.pop_front()
        {
            return (key.code == Char('y'))
                .then(|| self.run(column, Action::Drop { lab, force: true }));
        }

        if let Mode::Menu(menu) = &mut self.mode {
            let (col, row) = menu.cursor;
            match key.code {
                Up => menu.move_to(col, row.saturating_sub(1)),
                Down => menu.move_to(col, row + 1),
                Left => menu.move_to(0, row),
                Right => menu.move_to(1, row),
                Esc | Char('q') => self.mode = Mode::Labs,
                Enter | Char('p') => {
                    let action = menu.action(key.code == Char('p'))?;
                    return Some(self.run(col, action));
                }
                _ => {}
            }
            return None;
        }

        if matches!(key.code, Up | Down | Left | Right | Esc) {
            self.hidden_lab = None;
        }
        match key.code {
            Char('q') => return Some(Effect::Quit),
            Up | Down => self.step(key.code == Down),
            Left | Right => {
                let col = usize::from(key.code == Right).min(self.columns.len() - 1);
                if self.cursor.is_none_or(|(current, _)| current != col) {
                    let column = &self.columns[col];
                    let last = column.last_row(self.show_all);
                    if last.is_some() || column.listing.is_err() {
                        let row = self.cursor.map_or(0, |(_, row)| row);
                        self.cursor = Some((col, row.min(last.unwrap_or(0))));
                    }
                }
            }
            Esc => self.cursor = None,
            Char('a') => self.toggle_show_all(),
            Char('s') => {
                self.clear_idle_message();
                let mut columns: Vec<_> =
                    self.columns.iter().map(|_| MenuColumn::default()).collect();
                for running in self.running.values() {
                    if let Target::Task(task) = &running.target {
                        columns[running.column].hidden.insert(task.clone());
                    }
                }
                self.mode = Mode::Menu(StartMenu {
                    // The first task, once listed.
                    cursor: (self.cursor.map_or(0, |(col, _)| col), 1),
                    columns,
                    asked: self.last_key,
                });
                return Some(Effect::ListTasks);
            }
            Char('d') => {
                let (col, lab) = self.selected_lab()?;
                if !self.prompted(col, &lab) {
                    return Some(self.run(col, Action::Drop { lab, force: false }));
                }
            }
            // One popup fits on a client.
            Enter if !self.viewing() => {
                let (col, lab) = self.selected_lab()?;
                return Some(self.run(col, Action::View { lab }));
            }
            Char('j') if shift_enter => {
                let (col, lab) = self.selected_lab()?;
                if !self.opening_window(col, &lab) {
                    return Some(self.run(col, Action::Window { lab }));
                }
            }
            Char('g') => {
                let (col, lab) = self.selected_lab()?;
                return Some(Effect::GoTo(col, lab));
            }
            Char('p') => {
                let (col, lab) = self.selected_lab()?;
                return Some(Effect::TogglePin(col, lab));
            }
            _ => {}
        }
        None
    }

    fn toggle_show_all(&mut self) {
        let name = self.cursor.and_then(|(col, row)| {
            let rows = self.columns[col].rows(self.show_all);
            rows.get(row).map(|lab| lab.name.clone())
        });
        self.show_all = !self.show_all;
        // On an error the row waits for the next listing.
        if let Some((col, row)) = self.cursor
            && self.columns[col].listing.is_ok()
        {
            let row = self.columns[col].row_of(self.show_all, row, |lab| {
                name.as_deref() == Some(lab.name.as_str())
            });
            self.cursor = Some((col, row));
        }
        // An offset kept from a longer list would leave rows scrolled off above
        // an empty rest.
        for col in &mut self.columns {
            *col.view.offset_mut() = 0;
        }
    }

    fn step(&mut self, down: bool) {
        if let Some((col, row)) = self.cursor {
            let column = &self.columns[col];
            if column.listing.is_err() {
                return;
            }
            if let Some(last) = column.last_row(self.show_all) {
                let next = if down {
                    (row + 1).min(last)
                } else {
                    row.saturating_sub(1)
                };
                self.cursor = Some((col, next));
                return;
            }
        }
        self.cursor = self.columns.iter().enumerate().find_map(|(col, column)| {
            let last = column.last_row(self.show_all)?;
            Some((col, if down { 0 } else { last }))
        });
    }

    /// The column and name of the lab under the cursor.
    fn selected_lab(&self) -> Option<(usize, String)> {
        let (col, row) = self.cursor?;
        let rows = self.columns[col].rows(self.show_all);
        let lab = rows.get(row)?;
        (!lab.is_backend_diagnostic()).then(|| (col, lab.name.clone()))
    }

    fn prompted(&self, column: usize, lab: &str) -> bool {
        self.prompts
            .iter()
            .any(|prompt| prompt.column == column && prompt.lab == lab)
    }

    /// A cursor on the lab gets the next row, or the previous one at the end; any
    /// other keeps its lab.
    fn hide_lab(&mut self, column: usize, lab: &str) {
        let col = &mut self.columns[column];
        let row = col.position(self.show_all, lab);
        col.hidden.insert(lab.into(), Hidden::Dropping);
        if let Some((selected, index)) = &mut self.cursor
            && *selected == column
            && let Some(row) = row
        {
            if row < *index {
                *index -= 1;
            }
            *index = (*index).min(col.last_row(self.show_all).unwrap_or(0));
        }
    }

    fn show_lab(&mut self, column: usize, lab: &str, reselect: bool) {
        let col = &mut self.columns[column];
        let alone = col.rows(self.show_all).is_empty();
        col.hidden.remove(lab);
        let Some((selected, index)) = &mut self.cursor else {
            return;
        };
        if *selected != column {
            return;
        }
        if col.listing.is_err() {
            if reselect {
                self.hidden_lab = Some((lab.into(), None));
            }
        } else if let Some(row) = col.position(self.show_all, lab) {
            if reselect || alone {
                *index = row;
            } else if *index >= row {
                *index += 1;
            }
        }
    }

    fn run(&mut self, column: usize, action: Action) -> Effect {
        let id = ActionId(self.next_action);
        self.next_action += 1;
        let (target, message) = match &action {
            Action::New => (Target::Tmp, "Creating tmp lab…".into()),
            Action::Start { task, .. } => {
                if let Mode::Menu(menu) = &mut self.mode {
                    menu.columns[column].hidden.insert(task.id.clone());
                    menu.move_to(column, menu.cursor.1);
                }
                self.last_run_key = Some(id);
                (
                    Target::Task(task.id.clone()),
                    format!("Starting {}…", task.id),
                )
            }
            Action::View { lab } => (Target::View, format!("Opening view of {lab}…")),
            Action::Window { lab } => (
                Target::Window(lab.clone()),
                format!("Opening window for {lab}…"),
            ),
            Action::Drop { lab, .. } => {
                self.hide_lab(column, lab);
                // After a `y` in the start menu, a failure must not pull the lab
                // cursor to the returning row.
                if matches!(self.mode, Mode::Labs) {
                    self.last_run_key = Some(id);
                }
                (Target::Lab(lab.clone()), format!("Dropping {lab}…"))
            }
        };
        self.show_message(MessageKind::Progress, message.clone(), INFO_FOR);
        self.running.insert(
            id,
            Running {
                column,
                target,
                progress: message,
            },
        );
        Effect::Run(column, action, id)
    }

    pub fn draw(&mut self, frame: &mut Frame) {
        let [body, foot] =
            Layout::vertical([Constraint::Min(0), Constraint::Length(1)]).areas(frame.area());
        frame.render_widget(self.bar(foot.width.into()), foot);

        let areas = Layout::horizontal(vec![Constraint::Fill(1); self.columns.len()])
            .spacing(2)
            .split(body);
        for (index, (area, col)) in areas.iter().zip(&mut self.columns).enumerate() {
            let selected = self
                .cursor
                .filter(|(column, _)| *column == index)
                .map(|(_, row)| row);
            if let Mode::Menu(menu) = &mut self.mode {
                let (column, row) = menu.cursor;
                let cursor = (column == index).then_some(row);
                draw_tasks(frame, *area, &mut menu.columns[index], cursor);
            } else if let Err(error) = &col.listing {
                frame.render_widget(
                    Paragraph::new(error.as_str()).wrap(Wrap { trim: true }),
                    *area,
                );
            } else {
                draw_labs(frame, *area, col, self.show_all, selected);
            }
        }
    }

    /// The project names at the edges, the cursor's in bold, and between them
    /// key hints, the last message or a force prompt. Hints yield to the second
    /// name; the others outrank it.
    fn bar(&self, width: usize) -> Line<'static> {
        let cursor = match &self.mode {
            Mode::Menu(menu) => Some(menu.cursor),
            _ => self.cursor,
        };
        let name = |index: usize| {
            let style = match cursor {
                Some((column, _)) if column == index => Modifier::BOLD.into(),
                _ => Style::new(),
            };
            Span::styled(self.columns[index].project.name.clone(), style)
        };
        let hint = match self.mode {
            Mode::Menu(_) => "(⏎ start, p plan, esc)",
            _ => "(↑↓←→, s start, ⏎ popup, ⇧⏎ window, d drop, g go, p pin, a all, q)",
        };
        let message = self.message();
        let (mid, outranks) = if let Some(prompt) = self.prompts.front() {
            // The prompt goes first: a long reason is clipped at its end.
            (Span::raw(format!(" force? y/n  {}", prompt.reason)), true)
        } else if !message.is_empty() {
            let other = self.running_count() - usize::from(self.message_is(MessageKind::Progress));
            let mut line = format!(" {message}");
            if other > 0 {
                line.push_str(&format!(" · {other} more running"));
            }
            (Span::raw(line), true)
        } else {
            (
                Span::styled(format!(" {hint}"), Style::new().add_modifier(Modifier::DIM)),
                false,
            )
        };
        let left = name(0);
        let mut right = (self.columns.len() > 1).then(|| name(1));
        let needed = left.width() + mid.width();
        let mut spans = vec![left];
        if needed + right.as_ref().map_or(0, |r| r.width() + 1) <= width {
            spans.push(mid);
        } else if outranks {
            spans.push(mid);
            right = None;
        }
        if let Some(right) = right {
            let used: usize = spans.iter().map(Span::width).sum();
            let gap = width.saturating_sub(used + right.width());
            spans.push(Span::raw(" ".repeat(gap)));
            spans.push(right);
        }
        Line::from(spans)
    }
}

fn list<'a>(items: impl IntoIterator<Item = ListItem<'a>>) -> List<'a> {
    List::new(items).highlight_style(Style::new().add_modifier(Modifier::REVERSED))
}

fn draw_tasks(frame: &mut Frame, mut area: Rect, column: &mut MenuColumn, cursor: Option<usize>) {
    let Some(TaskList { error, .. }) = &column.list else {
        frame.render_widget(Paragraph::new("Loading tasks…"), area);
        return;
    };
    // Outside the list, which may be scrolled.
    if let Some(error) = error {
        let [above, last] =
            Layout::vertical([Constraint::Min(0), Constraint::Length(1)]).areas(area);
        frame.render_widget(Line::raw(error.as_str()), last);
        area = above;
    }
    let mut items = vec![ListItem::new("  new tmp lab")];
    let mut selection = cursor.map(|_| 0);
    let mut index = 0;
    let tasks: Vec<_> = column.tasks().collect();
    for group in tasks.chunk_by(|a, b| a.planned == b.planned) {
        let heading = if group[0].planned { "PLANNED" } else { "TODO" };
        items.push(ListItem::new(""));
        items.push(ListItem::new(format!("{heading} ({})", group.len())));
        for task in group {
            index += 1;
            if cursor == Some(index) {
                selection = Some(items.len());
            }
            items.push(ListItem::new(format!(
                "  {}",
                task.id.replacen('-', " ", 1)
            )));
        }
    }
    column.view.select(selection);
    frame.render_stateful_widget(list(items), area, &mut column.view);
}

/// Unlanded work: `*` for a dirty worktree, `+N` for commits ahead, `?` for
/// what git couldn't say.
fn marks(row: &Lab) -> String {
    let dirty = match row.dirty.as_str() {
        "1" => "*",
        "0" => "",
        _ => "?",
    };
    match row.ahead.as_str() {
        "0" | "?" => dirty.into(),
        ahead => format!("{dirty}+{ahead}"),
    }
}

/// What a row adds to its heading: whether it asks, git marks, why it is broken,
/// and the task status where it isn't the usual one.
fn details(row: &Lab) -> String {
    let asks = if row.lane == Lane::Turn && row.asks {
        "ASKS"
    } else {
        ""
    };
    let marks = match row.lane {
        Lane::Working => String::new(),
        _ => marks(row),
    };
    let reason = match row.lane {
        Lane::Broken => row.reason.as_str(),
        _ => "",
    };
    let task = match (row.lane, row.task.as_str()) {
        (_, "-" | "active") | (Lane::Drop, "done") => "",
        (_, task) => task,
    };
    [asks, &marks, reason, &task.to_uppercase(), &row.status]
        .into_iter()
        .filter(|field| !field.is_empty())
        .map(|field| format!("  {field}"))
        .collect()
}

fn draw_labs(
    frame: &mut Frame,
    mut area: Rect,
    col: &mut Column,
    show_all: bool,
    selected: Option<usize>,
) {
    let rows = col.rows(show_all);
    let hidden = col.labs().count() - rows.len();
    if hidden > 0 {
        let [above, last] =
            Layout::vertical([Constraint::Min(0), Constraint::Length(1)]).areas(area);
        let style = Style::new().add_modifier(Modifier::DIM);
        frame.render_widget(Line::styled(format!("+{hidden} hidden"), style), last);
        area = above;
    }
    let width = |text: &str| Span::raw(text).width();
    let mut items = Vec::new();
    // Always there, so the first heading never moves.
    if rows.first().is_none_or(|row| row.lane != Lane::Turn) {
        items.push(ListItem::new(format!("{} (0)", Lane::Turn.heading())));
    }
    let mut selection = None;
    let mut index = 0;
    for group in rows.chunk_by(|a, b| a.lane == b.lane) {
        if !items.is_empty() {
            items.push(ListItem::new(""));
        }
        items.push(ListItem::new(format!(
            "{} ({})",
            group[0].lane.heading(),
            group.len()
        )));
        let longest = group.iter().map(|row| width(&row.label(show_all))).max();
        for row in group {
            if selected == Some(index) {
                selection = Some(items.len());
            }
            index += 1;
            let details = details(row);
            // The name gives way to the details, down to a readable stub.
            let room = usize::from(area.width)
                .saturating_sub(2 + width(&details))
                .max(20);
            let name_width = longest.unwrap_or(0).min(room);
            let name: String = row.label(show_all).chars().take(name_width).collect();
            items.push(ListItem::new(format!(
                "{}{}{name:name_width$}{details}",
                row.shown.marker(),
                row.pin.marker()
            )));
        }
    }
    col.view.select(selection);
    frame.render_stateful_widget(list(items), area, &mut col.view);
}
