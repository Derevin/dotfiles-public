mod app;
mod labs;
#[cfg(test)]
mod tests;

use std::ffi::OsString;
use std::io::{self, IsTerminal};
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::mpsc::{self, Receiver, Sender, SyncSender};
use std::thread;
use std::time::{Duration, Instant};

use ratatui::DefaultTerminal;
use ratatui::crossterm::event::{self, Event};

use app::{ActionId, App, Effect, REFRESH_EVERY};
use labs::{Action, Finished, Lab, Project, Scripts, TaskList};

const HELP: &str = "Show live lab lanes and start, view or drop labs.\n\nUsage: labania --watch [--with <project-or-checkout>]\n";

#[derive(Debug, PartialEq)]
enum Cli {
    Help,
    Watch(Option<PathBuf>),
}

fn parse(args: &[OsString]) -> Option<Cli> {
    match args {
        [help] | [_, help]
            if (args.len() == 1 || args[0] == "--watch") && (help == "--help" || help == "-h") =>
        {
            Some(Cli::Help)
        }
        [watch] if watch == "--watch" => Some(Cli::Watch(None)),
        [watch, flag, second] if watch == "--watch" && flag == "--with" => {
            Some(Cli::Watch(Some(second.into())))
        }
        _ => None,
    }
}

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let with = match parse(&args) {
        Some(Cli::Help) => {
            print!("{HELP}");
            return ExitCode::SUCCESS;
        }
        Some(Cli::Watch(with)) => with,
        None => {
            eprint!("{HELP}");
            return ExitCode::from(2);
        }
    };

    match dashboard(with) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("labania: {e}");
            ExitCode::FAILURE
        }
    }
}

fn dashboard(with: Option<PathBuf>) -> Result<(), String> {
    let cwd = std::env::current_dir().map_err(|err| err.to_string())?;
    let logical = std::env::var_os("PWD")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute() && path.canonicalize().is_ok_and(|real| real == cwd));
    let scripts = Scripts::default();
    let projects = scripts.projects(logical.as_deref().unwrap_or(&cwd), with.as_deref())?;
    if !io::stdout().is_terminal() {
        return Err("stdout is not a terminal".into());
    }
    let mut terminal = ratatui::try_init().map_err(|err| {
        ratatui::restore();
        err.to_string()
    })?;
    let result = live(&mut terminal, scripts, projects);
    ratatui::restore();
    let (app, updates) = result.map_err(|err| err.to_string())?;
    finish(&app, &updates, |line| println!("{line}"));
    Ok(())
}

/// Wait for the running actions: exiting closes the pipes their scripts write to
/// and kills them halfway.
fn finish(app: &App, updates: &Receiver<Update>, mut print: impl FnMut(&str)) {
    let count = app.running_count();
    if count == 0 {
        return;
    }
    print(&format!("{} (finishing before exit)", app.message()));
    for message in updates
        .iter()
        .filter_map(|update| match update {
            Update::Action(
                _,
                Ok(
                    Finished::Message(message)
                    | Finished::Force {
                        reason: message, ..
                    },
                )
                | Err(message),
            ) => Some(message),
            _ => None,
        })
        .take(count)
    {
        // A closed view has nothing to say.
        if !message.is_empty() {
            print(&message);
        }
    }
}

enum Update {
    Listing(usize, Result<Vec<Lab>, String>),
    Tasks(usize, TaskList),
    Action(ActionId, Result<Finished, String>),
}

fn refresh_worker(
    scripts: Scripts,
    project: Project,
    column: usize,
    interval: Duration,
    back: Sender<Update>,
) -> SyncSender<()> {
    let (wake, requests) = mpsc::sync_channel(1);
    thread::spawn(move || {
        loop {
            let result = scripts.list(&project);
            if back.send(Update::Listing(column, result)).is_err()
                || requests.recv_timeout(interval) == Err(mpsc::RecvTimeoutError::Disconnected)
            {
                break;
            }
        }
    });
    wake
}

fn start_action(
    scripts: Scripts,
    project: Project,
    id: ActionId,
    action: Action,
    back: Sender<Update>,
) {
    thread::spawn(move || {
        let result = scripts.act(&project, action);
        let _ = back.send(Update::Action(id, result));
    });
}

/// Lists the column's tasks on request. One thread takes every request, so
/// an older listing never lands after a newer one.
fn task_worker(
    scripts: Scripts,
    project: Project,
    column: usize,
    back: Sender<Update>,
) -> SyncSender<()> {
    // Room for one: a request made during a listing gets a fresh one after it.
    let (wake, requests) = mpsc::sync_channel(1);
    thread::spawn(move || {
        for () in requests {
            let list = scripts.tasks(&project);
            if back.send(Update::Tasks(column, list)).is_err() {
                break;
            }
        }
    });
    wake
}

fn wake_all(workers: &[SyncSender<()>]) {
    for worker in workers {
        let _ = worker.try_send(());
    }
}

fn relist_if_due(app: &mut App, now: Instant, workers: &[SyncSender<()>]) {
    if app.relist_due(now) {
        wake_all(workers);
    }
}

fn go_to_lab(scripts: &Scripts, app: &mut App, column: usize, lab: &str) {
    match scripts.go_to(&app.columns[column].project, lab) {
        Err(message) => app.report_failure(message),
        Ok(()) => app.clear_idle_message(),
    }
}

fn toggle_pin(scripts: &Scripts, app: &mut App, column: usize, lab: &str) {
    match scripts.toggle_pin(&app.columns[column].project, lab) {
        Ok(pin) => app.set_pin(column, lab, pin),
        Err(message) => app.report_failure(message),
    }
}

fn live(
    terminal: &mut DefaultTerminal,
    scripts: Scripts,
    projects: Vec<Project>,
) -> io::Result<(App, Receiver<Update>)> {
    let (back, updates) = mpsc::channel();
    let refresh: Vec<_> = projects
        .iter()
        .enumerate()
        .map(|(index, project)| {
            refresh_worker(
                scripts.clone(),
                project.clone(),
                index,
                REFRESH_EVERY,
                back.clone(),
            )
        })
        .collect();
    let relist: Vec<_> = projects
        .iter()
        .enumerate()
        .map(|(index, project)| task_worker(scripts.clone(), project.clone(), index, back.clone()))
        .collect();
    let mut app = App::new(projects);
    loop {
        apply_updates(&scripts, &mut app, &updates, &refresh);
        let now = Instant::now();
        app.tick(now);
        relist_if_due(&mut app, now, &relist);
        terminal.draw(|frame| app.draw(frame))?;
        if event::poll(Duration::from_millis(100))?
            && let Event::Key(key) = event::read()?
        {
            match app.input(key) {
                Some(Effect::Quit) => {
                    return Ok((app, updates));
                }
                Some(Effect::Run(col, action, id)) => {
                    let project = app.columns[col].project.clone();
                    start_action(scripts.clone(), project, id, action, back.clone());
                }
                Some(Effect::ListTasks) => wake_all(&relist),
                Some(Effect::GoTo(col, lab)) => go_to_lab(&scripts, &mut app, col, &lab),
                Some(Effect::TogglePin(col, lab)) => toggle_pin(&scripts, &mut app, col, &lab),
                None => {}
            }
        }
    }
}

fn apply_updates(
    scripts: &Scripts,
    app: &mut App,
    updates: &Receiver<Update>,
    refresh: &[SyncSender<()>],
) {
    for update in updates.try_iter() {
        match update {
            Update::Listing(col, mut listing) => {
                // A worker's listing may predate a pin change.
                if let Ok(labs) = &mut listing {
                    scripts.load_pins(&app.columns[col].project, labs);
                }
                app.refreshed(col, listing);
            }
            Update::Tasks(col, list) => app.tasks_listed(col, list),
            Update::Action(id, result) => {
                let col = app.finished(id, result);
                let _ = refresh[col].try_send(());
            }
        }
    }
}
