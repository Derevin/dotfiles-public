use std::ffi::OsString;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use KeyCode::*;
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use ratatui::crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::style::Modifier;

use crate::app::{ActionId, App, Effect, IDLE_TIMEOUT, Mode, REFRESH_EVERY};
use crate::labs::{
    Action, Finished, Lab, Lane, Project, Scripts, Task, TaskList, checkout_matches,
};
use crate::{
    Cli, Update, apply_updates, finish, go_to_lab, parse, refresh_worker, relist_if_due,
    start_action, task_worker, toggle_pin,
};

struct Fixture {
    root: PathBuf,
    scripts: Scripts,
}

impl Fixture {
    fn new() -> Self {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!(
            "labania-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let bin = root.join("bin");
        fs::create_dir_all(&bin).unwrap();
        let scripts = Scripts {
            path: Some(
                std::env::join_paths([bin, PathBuf::from("/usr/bin"), PathBuf::from("/bin")])
                    .unwrap(),
            ),
            pin_root: Some(root.join("lab-pins")),
        };
        let fixture = Self { root, scripts };
        fixture.script("find-project.sh", r#"basename "$PWD""#);
        fixture.script(
            "lab-lanes.sh",
            r#"
case "$*" in
    --checkout) pwd ;;
    '--checkout right') printf '%s\n' "$PWD/../right" ;;
    '--checkout left') pwd ;;
    --default-backend) cat backend ;;
    '')
        if [ -f slow ]; then touch querying; sleep 10; fi
        if [ -f unavailable ]; then printf 'first line\nsource unavailable\n' >&2; exit 2; fi
        cat rows ;;
esac
"#,
        );
        // No panes. A test must not read the tmux server it runs under.
        fixture.script("tmux", "");
        fixture
    }

    /// Written by a child process: a test thread forking while this one held the
    /// script open for writing would make running it fail with "Text file busy".
    fn script(&self, name: &str, body: &str) {
        let mut writer = Command::new("sh")
            .args(["-c", r#"cat >"$1" && chmod +x "$1""#, "sh"])
            .arg(self.root.join("bin").join(name))
            .stdin(Stdio::piped())
            .spawn()
            .unwrap();
        let mut stdin = writer.stdin.take().unwrap();
        writeln!(stdin, "#!/bin/sh\n{body}").unwrap();
        drop(stdin);
        assert!(writer.wait().unwrap().success());
    }

    fn project(&self, name: &str) -> Project {
        let checkout = self.root.join(name);
        fs::create_dir_all(&checkout).unwrap();
        Project {
            name: name.into(),
            checkout,
        }
    }

    fn rows(&self, project: &Project, rows: &str) {
        fs::write(project.checkout.join("rows"), rows).unwrap();
    }

    fn pins(&self, project: &Project) -> PathBuf {
        self.root.join("lab-pins").join(&project.name)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn press(app: &mut App, code: KeyCode) -> Option<Effect> {
    app.input(KeyEvent::new(code, KeyModifiers::NONE))
}

/// What Shift+Enter arrives as: the terminals send it as "\n", Ctrl+J's byte.
fn press_shift_enter(app: &mut App) -> Option<Effect> {
    app.input(KeyEvent::new(Char('j'), KeyModifiers::CONTROL))
}

fn draw(app: &mut App) -> String {
    let mut term = Terminal::new(TestBackend::new(100, 26)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    term.backend()
        .buffer()
        .content()
        .chunks(100)
        .map(|line| line.iter().map(|cell| cell.symbol()).collect::<String>())
        .collect::<Vec<_>>()
        .join("\n")
}

fn assert_bar(app: &mut App, text: &str) {
    let view = draw(app);
    let bar = view.lines().last().unwrap();
    assert!(bar.contains(text), "{bar:?} should show {text:?}");
}

fn assert_message_expires(app: &mut App, before: Instant, seconds: u64, message: &str, hint: &str) {
    let lifetime = Duration::from_secs(seconds);
    let after = Instant::now();
    app.tick(before + lifetime - Duration::from_nanos(1));
    assert_bar(app, message);
    app.tick(after + lifetime);
    assert_bar(app, hint);
}

fn row(lane: &str, name: &str) -> String {
    format!("{lane}\t{name}\thost\tactive\tworking\t0\t0\t\t\t\n")
}

#[test]
fn projects_resolve_main_checkouts_and_render_lanes_in_order() {
    let f = Fixture::new();
    let left = f.project("left");
    let right = f.project("right");
    let mut rows = String::new();
    for lane in ["broken", "drop", "working", "turn"] {
        rows.push_str(&row(lane, &format!("lab-{lane}")));
    }
    f.rows(&left, &rows);
    f.rows(&right, &row("turn", "from-right"));
    let projects = f
        .scripts
        .projects(&left.checkout, Some(Path::new("right")))
        .unwrap();
    assert_eq!(
        projects.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(),
        ["left", "right"]
    );
    let mut app = App::new(projects);
    for column in 0..2 {
        app.refreshed(column, f.scripts.list(&app.columns[column].project));
    }
    let rendered = draw(&mut app);
    let mut offset = 0;
    for heading in ["YOUR TURN", "WORKING", "DROP", "BROKEN"] {
        let needle = format!("{heading} (1)");
        let next = rendered[offset..].find(&needle).unwrap();
        offset += next + needle.len();
        if heading != "YOUR TURN" {
            assert_eq!(rendered.matches(&needle).count(), 1);
        }
    }
    assert!(
        rendered
            .lines()
            .any(|line| line.find("from-right").is_some_and(|x| x >= 50))
    );
    assert_eq!(
        f.scripts
            .projects(&left.checkout, Some(&left.checkout))
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        f.scripts
            .projects(&left.checkout, Some(Path::new("left")))
            .unwrap()
            .len(),
        1
    );

    let undeclared = f.project("other checkout");
    f.rows(&undeclared, &row("drop", "from-undeclared"));
    let second = f
        .scripts
        .projects(&left.checkout, Some(&undeclared.checkout))
        .unwrap()
        .remove(1);
    assert_eq!(f.scripts.list(&second).unwrap()[0].name, "from-undeclared");
}

#[test]
fn rows_show_fields_and_a_failed_column_replaces_its_rows() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(
        &project,
        "broken\thlab-001\thost\tdone\twaiting\t1\t12\tReady\tgit refused\t\n",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, f.scripts.list(&project));
    let before = draw(&mut app);
    for value in ["  001", "DONE", "*", "+12", "Ready", "git refused"] {
        assert!(before.contains(value), "{value}: {before}");
    }
    fs::write(project.checkout.join("unavailable"), "").unwrap();
    app.refreshed(0, f.scripts.list(&project));
    let after = draw(&mut app);
    assert!(after.contains("source unavailable"));
    assert!(!after.contains("001"));
    assert!(!before.contains("waiting"), "the heading says it: {before}");
}

#[test]
fn parser_keeps_empty_fields_and_rejects_bad_rows() {
    let lab = Lab::parse("turn\thlab-tmp1\thost\t-\tnone\t0\t0\t\t\t").unwrap();
    assert_eq!(lab.lane, Lane::Turn);
    assert!(lab.status.is_empty() && lab.reason.is_empty());
    assert!(Lab::parse("drop\thlab-tmp1\thost\t-\tnone\t0\t0\t").is_err());
    assert!(Lab::parse("other\thlab-tmp1\thost\t-\tnone\t0\t0\t\t\t").is_err());
}

#[test]
fn periodic_refresh_moves_a_row_without_a_keypress() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(&project, &row("working", "lab"));
    let (tx, rx) = mpsc::channel();
    let _wake = refresh_worker(
        f.scripts.clone(),
        project.clone(),
        0,
        Duration::from_millis(100),
        tx,
    );
    let mut app = App::new(vec![project.clone()]);
    let Update::Listing(col, listing) = rx.recv_timeout(Duration::from_secs(2)).unwrap() else {
        panic!()
    };
    app.refreshed(col, listing);
    assert!(draw(&mut app).contains("WORKING (1)"));
    f.rows(&project, &row("turn", "lab"));
    // A pass already running may still report the old lane.
    let deadline = Instant::now() + Duration::from_secs(5);
    while !draw(&mut app).contains("YOUR TURN (1)") {
        let left = deadline.saturating_duration_since(Instant::now());
        let Update::Listing(col, listing) = rx.recv_timeout(left).unwrap() else {
            panic!()
        };
        app.refreshed(col, listing);
    }
}

#[test]
fn a_ten_second_backend_query_does_not_hold_the_cursor() {
    let f = Fixture::new();
    let project = f.project("left");
    let rows = row("turn", "a") + &row("turn", "b");
    f.rows(&project, &rows);
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, f.scripts.list(&project));
    press(&mut app, Down);
    assert_eq!(app.cursor, Some((0, 0)));
    fs::write(project.checkout.join("slow"), "").unwrap();
    let (tx, rx) = mpsc::channel();
    let start = Instant::now();
    let _wake = refresh_worker(
        f.scripts.clone(),
        project.clone(),
        0,
        Duration::from_secs(5),
        tx,
    );
    assert!(start.elapsed() < Duration::from_secs(1));
    while !project.checkout.join("querying").exists() {
        assert!(start.elapsed() < Duration::from_secs(2));
        std::thread::sleep(Duration::from_millis(10));
    }
    let start = Instant::now();
    press(&mut app, Down);
    assert_eq!(app.cursor, Some((0, 1)));
    assert!(start.elapsed() < Duration::from_secs(1));
    assert!(rx.try_recv().is_err());
    assert!(matches!(
        rx.recv_timeout(Duration::from_secs(12)).unwrap(),
        Update::Listing(0, Ok(_))
    ));
}

#[test]
fn an_action_requests_an_immediate_refresh_of_its_column() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(&project, &row("working", "lab"));
    let mut app = App::new(vec![project.clone()]);
    let (tx, rx) = mpsc::channel();
    let (worker_tx, worker_rx) = mpsc::channel();
    let wake = refresh_worker(
        f.scripts.clone(),
        project.clone(),
        0,
        Duration::from_secs(30),
        worker_tx,
    );
    worker_rx.recv_timeout(Duration::from_secs(2)).unwrap();
    f.rows(&project, &row("turn", "lab"));
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&[]));
    let id = action(&mut app, Enter).2;
    tx.send(Update::Action(id, Ok(Finished::Message("Started".into()))))
        .unwrap();
    apply_updates(&f.scripts, &mut app, &rx, &[wake]);
    let Update::Listing(_, Ok(rows)) = worker_rx.recv_timeout(Duration::from_secs(2)).unwrap()
    else {
        panic!()
    };
    assert_eq!(rows[0].lane, Lane::Turn);
}

#[test]
fn a_finished_action_wakes_only_its_own_column() {
    let f = Fixture::new();
    let mut app = loaded(&[&[("drop", "a")], &[("drop", "b")]]);
    press(&mut app, Right);
    let id = action(&mut app, Char('d')).2;
    let (tx, rx) = mpsc::channel();
    tx.send(Update::Action(
        id,
        Ok(Finished::Message("Dropped b".into())),
    ))
    .unwrap();
    let (left, left_rx) = mpsc::sync_channel(1);
    let (right, right_rx) = mpsc::sync_channel(1);
    apply_updates(&f.scripts, &mut app, &rx, &[left, right]);
    assert!(right_rx.try_recv().is_ok());
    assert!(left_rx.try_recv().is_err());
}

fn action(app: &mut App, key: KeyCode) -> (usize, Action, ActionId) {
    match press(app, key).unwrap() {
        Effect::Run(column, action, id) => (column, action, id),
        _ => panic!("not an action"),
    }
}

fn complete(f: &Fixture, app: &mut App, (column, action, id): (usize, Action, ActionId)) {
    let result = f.scripts.act(&app.columns[column].project, action);
    app.finished(id, result);
}

fn open_menu(app: &mut App) {
    assert!(matches!(press(app, Char('s')), Some(Effect::ListTasks)));
}

fn open_loaded_menu(f: &Fixture, app: &mut App) {
    open_menu(app);
    for column in 0..app.columns.len() {
        let list = f.scripts.tasks(&app.columns[column].project);
        app.tasks_listed(column, list);
    }
}

fn menu_cursor(app: &App) -> Option<(usize, usize)> {
    match &app.mode {
        Mode::Menu(menu) => Some(menu.cursor),
        _ => None,
    }
}

fn task_list(ids: &[&str]) -> TaskList {
    let tasks = ids.iter().map(|id| Task {
        id: (*id).into(),
        planned: false,
    });
    TaskList {
        tasks: tasks.collect(),
        error: None,
    }
}

#[test]
fn task_menu_uses_the_cursor_project_and_starts_the_recipe_commands() {
    let f = Fixture::new();
    let left = f.project("left");
    let right = f.project("right");
    f.rows(&right, &row("working", "b"));
    f.script(
        "taskania",
        r#"
[ "$1 $2 $4 $6" = 'list --project --status --ids' ] || exit 99
[ "$3" = right ] || exit 0
case "$5" in todo) echo N001-todo;; planned) echo N002-planned;; esac
"#,
    );
    f.script(
        "lab-start.sh",
        r#"printf '%s\n' "$PWD" "$LAB_PROJECT_OVERRIDE" "$@" >started; echo started"#,
    );
    f.script(
        "lab-new.sh",
        r#"printf 'turn\thlab-tmp1\thost\t-\tnone\t0\t0\t\t\t\n' >rows; echo hlab-tmp1"#,
    );
    f.script("fable-usage.sh", "cat usage");
    fs::write(right.checkout.join("backend"), "docker\n").unwrap();
    fs::write(right.checkout.join("usage"), "96").unwrap();

    let mut app = App::new(vec![left.clone(), right.clone()]);
    app.refreshed(1, f.scripts.list(&right));
    open_loaded_menu(&f, &mut app);
    assert_eq!(menu_cursor(&app), Some((0, 0)));
    assert!(press(&mut app, Esc).is_none());
    assert!(matches!(app.mode, Mode::Labs));
    assert!(!left.checkout.join("started").exists());

    press(&mut app, Right);
    assert!(matches!(
        press(&mut app, Char('p')),
        Some(Effect::TogglePin(1, _))
    ));
    for (key, down, prompt, id, model) in [
        (Enter, false, "/yolo-task", "N001-todo", "--model\nsonnet\n"),
        (
            Char('p'),
            false,
            "/plan-task",
            "N001-todo",
            "--model\nopus\n",
        ),
        (
            Enter,
            true,
            "/implement-task",
            "N002-planned",
            "--model\nsonnet\n",
        ),
    ] {
        open_loaded_menu(&f, &mut app);
        assert_eq!(menu_cursor(&app), Some((1, 1)));
        let view = draw(&mut app);
        let positions = [
            "new tmp lab",
            "TODO (1)",
            "N001 todo",
            "PLANNED (1)",
            "N002 planned",
        ]
        .map(|s| view.find(s).unwrap());
        assert!(positions.windows(2).all(|pair| pair[0] < pair[1]));
        if down {
            press(&mut app, Down);
            assert!(press(&mut app, Char('p')).is_none());
        }
        let effect = action(&mut app, key);
        assert_eq!(effect.0, 1);
        complete(&f, &mut app, effect);
        press(&mut app, Esc);
        assert_eq!(
            fs::read_to_string(right.checkout.join("started")).unwrap(),
            format!(
                "{}\n\n--detach\n{id}\n{prompt} {id}\ndocker\n{model}--effort\nmedium\n",
                right.checkout.display()
            )
        );
    }

    fs::write(right.checkout.join("usage"), "95").unwrap();
    open_loaded_menu(&f, &mut app);
    let effect = action(&mut app, Char('p'));
    complete(&f, &mut app, effect);
    press(&mut app, Esc);
    assert!(
        fs::read_to_string(right.checkout.join("started"))
            .unwrap()
            .contains("--model\nfable\n")
    );
    assert_eq!(app.message(), "started");

    fs::remove_file(right.checkout.join("usage")).unwrap();
    open_loaded_menu(&f, &mut app);
    let effect = action(&mut app, Char('p'));
    complete(&f, &mut app, effect);
    press(&mut app, Esc);
    assert_eq!(app.message(), "started (Fable usage unknown)");

    open_loaded_menu(&f, &mut app);
    press(&mut app, Up);
    let effect = action(&mut app, Enter);
    complete(&f, &mut app, effect);
    assert_eq!(
        fs::read_to_string(right.checkout.join("started"))
            .unwrap()
            .matches("--detach")
            .count(),
        1
    );
    assert_eq!(f.scripts.list(&right).unwrap()[0].lane, Lane::Turn);
    assert!(app.message().contains("hlab-tmp1"));
}

#[test]
fn start_failure_shows_the_last_line_and_an_unset_backend_never_starts() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script("taskania", "echo N001-todo");
    f.script(
        "lab-start.sh",
        "touch started; echo first >&2; echo last; exit 2",
    );
    let mut app = App::new(vec![project.clone()]);
    open_loaded_menu(&f, &mut app);
    let effect = action(&mut app, Enter);
    complete(&f, &mut app, effect);
    assert!(!project.checkout.join("started").exists());
    assert!(app.message().contains("backend"));
    fs::write(project.checkout.join("backend"), "").unwrap();
    let effect = action(&mut app, Enter);
    complete(&f, &mut app, effect);
    assert!(!project.checkout.join("started").exists());
    assert!(app.message().contains("default lab backend"));
    fs::write(project.checkout.join("backend"), "host").unwrap();
    let effect = action(&mut app, Enter);
    assert!(app.message().contains("Starting"));
    complete(&f, &mut app, effect);
    assert_eq!(app.message(), "last");
    assert!(draw(&mut app).contains("N001 todo"), "still there to retry");
}

#[test]
fn task_lookup_failure_still_allows_a_tmp_lab() {
    let f = Fixture::new();
    let left = f.project("left");
    let project = f.project("right");
    f.script("taskania", "echo 'tasks dir not found' >&2; exit 1");
    f.script("lab-new.sh", "touch created; echo hlab-tmp1");
    f.rows(&project, "");
    let mut app = App::new(vec![left, project.clone()]);
    app.refreshed(1, f.scripts.list(&project));
    press(&mut app, Right);
    open_loaded_menu(&f, &mut app);
    assert_eq!(menu_cursor(&app), Some((0, 0)));
    press(&mut app, Right);
    let view = draw(&mut app);
    assert_eq!(view.matches("tasks dir not found").count(), 2, "{view}");
    assert_eq!(menu_cursor(&app), Some((1, 0)));
    let effect = action(&mut app, Enter);
    complete(&f, &mut app, effect);
    assert!(project.checkout.join("created").is_file());
}

#[test]
fn drop_only_offers_force_on_exit_one_with_a_reason() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(&project, &row("drop", "hlab-001"));
    f.script(
        "lab-drop.sh",
        r#"
[ "$LAB_PROJECT_OVERRIDE" = left ] || exit 99
printf '%s\n' "$*" >>drops
result=$(cat drop-result)
if [ "$1" = --force ]; then
    if [ "$result" = 'guard-again' ]; then echo 'still refused' >&2; exit 1; fi
    exit 0
fi
case "$result" in
  ok) exit 0 ;;
  guard*) echo 'has uncommitted changes' >&2; exit 1 ;;
  silent) exit 1 ;;
  down) echo 'backend offline' >&2; exit 3 ;;
esac
"#,
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, f.scripts.list(&project));
    press(&mut app, Down);
    for (scenario, message, reply) in [
        ("ok", "Dropped hlab-001", None),
        ("silent", "exit status: 1", None),
        ("down", "backend offline", None),
        ("guard", "has uncommitted changes", Some('n')),
        ("guard-again", "has uncommitted changes", Some('y')),
        ("guard", "has uncommitted changes", Some('y')),
    ] {
        fs::write(project.checkout.join("drop-result"), scenario).unwrap();
        // Dropped labs return at the second listing.
        app.refreshed(0, f.scripts.list(&project));
        app.refreshed(0, f.scripts.list(&project));
        let effect = action(&mut app, Char('d'));
        complete(&f, &mut app, effect);
        assert!(draw(&mut app).contains(message));
        assert_eq!(shown(&mut app, 0).is_empty(), scenario == "ok");
        assert_eq!(bar(&mut app).contains("force? y/n"), reply.is_some());
        if let Some(reply) = reply {
            assert!(draw(&mut app).contains("force? y/n"));
            if reply == 'n' {
                assert!(press(&mut app, Char(reply)).is_none());
                assert!(matches!(app.mode, Mode::Labs));
            } else {
                let effect = action(&mut app, Char(reply));
                complete(&f, &mut app, effect);
                assert!(matches!(app.mode, Mode::Labs));
                assert_eq!(
                    app.message(),
                    if scenario == "guard-again" {
                        "still refused"
                    } else {
                        "Dropped hlab-001"
                    }
                );
            }
        }
    }
    assert!(
        fs::read_to_string(project.checkout.join("drops"))
            .unwrap()
            .ends_with("hlab-001\n--force hlab-001\n")
    );
}

#[test]
fn view_runs_in_the_selected_project_and_refreshes_when_the_popup_closes() {
    let f = Fixture::new();
    let left = f.project("left");
    let right = f.project("right");
    let lab = "dlab-tmp1";
    f.rows(&left, &row("working", lab));
    f.rows(&right, &row("working", lab));
    f.script(
        "lab-view-popup.sh",
        r#"
printf '%s|%s|%s|%s\n' "$PWD" "$LAB_PROJECT_OVERRIDE" "$#" "$1" > viewed
printf 'turn\tdlab-tmp1\tdocker\tactive\tidle\t0\t0\t\t\t\n' > rows
echo 'popup output'
"#,
    );
    let mut app = App::new(vec![left.clone(), right.clone()]);
    let (tx, rx) = mpsc::channel();
    let wakes: Vec<_> = [left.clone(), right.clone()]
        .into_iter()
        .enumerate()
        .map(|(col, project)| {
            refresh_worker(
                f.scripts.clone(),
                project,
                col,
                Duration::from_secs(30),
                tx.clone(),
            )
        })
        .collect();
    for _ in 0..2 {
        let Update::Listing(col, listing) = rx.recv_timeout(Duration::from_secs(2)).unwrap() else {
            panic!("expected initial listing");
        };
        app.refreshed(col, listing);
    }

    press(&mut app, Right);
    let (col, view, id) = action(&mut app, Enter);
    assert_eq!(col, 1);
    assert!(has_pending_actions(&app));
    assert_eq!(app.message(), format!("Opening view of {lab}…"));
    start_action(f.scripts.clone(), right.clone(), id, view, tx.clone());
    let done = rx.recv_timeout(Duration::from_secs(2)).unwrap();
    assert!(matches!(done, Update::Action(..)));
    tx.send(done).unwrap();
    apply_updates(&f.scripts, &mut app, &rx, &wakes);
    assert!(app.message().is_empty(), "{}", app.message());
    assert!(!has_pending_actions(&app));
    assert_eq!(
        fs::read_to_string(right.checkout.join("viewed")).unwrap(),
        format!("{}|right|1|{lab}\n", right.checkout.display())
    );
    assert!(!left.checkout.join("viewed").exists());
    let Update::Listing(1, Ok(rows)) = rx.recv_timeout(Duration::from_secs(2)).unwrap() else {
        panic!("expected a refresh of the viewed lab's column");
    };
    assert_eq!(rows[0].lane, Lane::Turn);
}

/// Reruns the tests whose stubs read the override, in a child that inherits one.
#[test]
fn an_inherited_project_override_reaches_no_script() {
    let out = Command::new(std::env::current_exe().unwrap())
        .args([
            "--exact",
            "tests::task_menu_uses_the_cursor_project_and_starts_the_recipe_commands",
            "tests::drop_only_offers_force_on_exit_one_with_a_reason",
            "tests::view_runs_in_the_selected_project_and_refreshes_when_the_popup_closes",
        ])
        .env("LAB_PROJECT_OVERRIDE", "inherited")
        .output()
        .unwrap();
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(
        out.status.success() && stdout.contains("3 passed"),
        "{stdout}"
    );
}

#[test]
fn view_shows_the_last_line_of_a_failure() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "lab-view-popup.sh",
        "echo 'opening lab'; echo 'lab-view-popup: no attached client' >&2; exit 1",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-tmp1")]));
    press(&mut app, Down);
    let view = action(&mut app, Enter);
    complete(&f, &mut app, view);
    let rendered = draw(&mut app);
    assert!(
        rendered
            .lines()
            .last()
            .unwrap()
            .contains("lab-view-popup: no attached client")
    );
    f.script("lab-view-popup.sh", "exit 1");
    let view = action(&mut app, Enter);
    complete(&f, &mut app, view);
    assert_eq!(app.message(), "lab-view-popup.sh failed");
}

fn open_window(app: &mut App) -> (usize, Action, ActionId) {
    let Some(Effect::Run(column, action, id)) = press_shift_enter(app) else {
        panic!("expected a window open");
    };
    (column, action, id)
}

#[test]
fn shift_enter_opens_a_window_in_the_selected_project() {
    let f = tmux_fixture();
    let left = f.project("left");
    let right = f.project("right");
    f.script(
        "lab-view-window.sh",
        r#"printf '%s|%s|%s|%s\n' "$PWD" "$LAB_PROJECT_OVERRIDE" "$#" "$1" >> opened"#,
    );
    // The namesake in the other project has a pane, this one has none.
    fs::write(
        right.checkout.join("panes"),
        format!("%1 dlab-tmp1 {}\n", left.checkout.display()),
    )
    .unwrap();
    let mut app = App::new(vec![left.clone(), right.clone()]);
    app.refreshed(0, listing(&[("turn", "dlab-tmp1")]));
    app.refreshed(1, listing(&[("turn", "dlab-tmp1")]));
    assert!(press_shift_enter(&mut app).is_none(), "no lab selected");
    press(&mut app, Right);
    let window = open_window(&mut app);
    assert_eq!(window.0, 1);
    assert_eq!(app.message(), "Opening window for dlab-tmp1…");
    complete(&f, &mut app, window);
    assert!(app.message().is_empty(), "{}", app.message());
    assert!(!has_pending_actions(&app));
    assert_eq!(
        fs::read_to_string(right.checkout.join("opened")).unwrap(),
        format!("{}|right|1|dlab-tmp1\n", right.checkout.display())
    );
    assert!(!right.checkout.join("switched").exists());
    assert!(press(&mut app, Char('j')).is_none(), "a bare j is no key");
}

#[test]
fn shift_enter_jumps_to_a_pane_already_showing_the_lab() {
    let f = tmux_fixture();
    let project = f.project("left");
    f.script("lab-view-window.sh", "touch opened");
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-001")]));
    press(&mut app, Down);
    fs::write(
        project.checkout.join("panes"),
        format!("%7 hlab-001 {}\n", project.checkout.display()),
    )
    .unwrap();
    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert!(app.message().is_empty(), "{}", app.message());
    assert_eq!(
        fs::read_to_string(project.checkout.join("switched")).unwrap(),
        "%7\n"
    );

    fs::write(project.checkout.join("switch-fails"), "").unwrap();
    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert_eq!(app.message(), "no current client");
    assert!(!project.checkout.join("opened").exists());
}

#[test]
fn shift_enter_brings_out_kept_panes_over_jumping_to_another_view() {
    let f = tmux_fixture();
    let project = f.project("left");
    f.script("lab-view-window.sh", "touch opened");
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-001")]));
    press(&mut app, Down);
    let checkout = project.checkout.display();
    fs::write(
        project.checkout.join("panes"),
        format!("%7 hlab-001 {checkout}\nH %8 hlab-001 {checkout}\n"),
    )
    .unwrap();
    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert!(project.checkout.join("opened").exists());
    assert!(!project.checkout.join("switched").exists());
}

#[test]
fn shift_enter_shows_why_no_window_opened() {
    let f = tmux_fixture();
    let project = f.project("left");
    f.script(
        "lab-view-window.sh",
        "touch opened; echo 'opening'; echo 'lab: no worktree' >&2; exit 1",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-001")]));
    press(&mut app, Down);
    fs::write(project.checkout.join("panes"), "").unwrap();

    // A failed listing isn't "no pane shows it".
    fs::write(project.checkout.join("query-fails"), "").unwrap();
    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert_bar(&mut app, "no server running");
    assert!(!project.checkout.join("opened").exists());
    fs::remove_file(project.checkout.join("query-fails")).unwrap();

    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert_bar(&mut app, "lab: no worktree");
    f.script("lab-view-window.sh", "exit 1");
    let window = open_window(&mut app);
    complete(&f, &mut app, window);
    assert_eq!(app.message(), "lab-view-window.sh failed");
}

#[test]
fn a_window_open_overlaps_a_popup_view_but_not_itself() {
    let mut app = loaded(&[&[("turn", "a"), ("turn", "b")], &[("turn", "a")]]);
    press(&mut app, Down);
    action(&mut app, Enter);
    let first = open_window(&mut app).2;
    assert!(press_shift_enter(&mut app).is_none(), "already opening");
    press(&mut app, Down);
    open_window(&mut app);
    press(&mut app, Right);
    assert_eq!(open_window(&mut app).0, 1, "a namesake is another lab");
    press(&mut app, Left);
    app.finished(first, Ok(Finished::Message(String::new())));
    press(&mut app, Up);
    open_window(&mut app);

    let mut app = loaded(&[&[("turn", "a")]]);
    press(&mut app, Down);
    open_window(&mut app);
    assert!(matches!(action(&mut app, Enter).1, Action::View { .. }));
}

#[test]
fn shift_enter_waits_for_the_start_menu_to_close() {
    let mut app = loaded(&[&[("turn", "a")]]);
    press(&mut app, Down);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["123"]));
    assert!(press_shift_enter(&mut app).is_none());
    assert!(menu_cursor(&app).is_some());
    assert!(!has_pending_actions(&app));
    press(&mut app, Esc);
    open_window(&mut app);
}

#[test]
fn a_running_window_open_holds_neither_the_cursor_nor_a_message() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
    press(&mut app, Down);
    let failing = action(&mut app, Char('d')).2;
    let window = open_window(&mut app).2;
    let before = Instant::now();
    app.finished(failing, Err("a failed".into()));
    let failed = Instant::now();
    app.tick(before + IDLE_TIMEOUT - Duration::from_secs(1));
    assert!(app.cursor.is_some());
    app.tick(failed + IDLE_TIMEOUT);
    assert_eq!(app.cursor, None);
    // The failure's time ran out behind the open, so it goes when that ends.
    app.finished(window, Ok(Finished::Message(String::new())));
    app.tick(failed + IDLE_TIMEOUT);
    assert_bar(&mut app, "s start");
}

#[test]
fn view_requires_a_selected_lab() {
    let mut app = loaded(&[&[("turn", "hlab-tmp1")], &[]]);
    press(&mut app, Right);
    assert_eq!(app.cursor, None);
    assert!(press(&mut app, Enter).is_none());
    press(&mut app, Left);
    app.refreshed(0, Ok(vec![]));
    assert!(press(&mut app, Enter).is_none());
    for backend in ["docker", "coder"] {
        let rows = format!("broken\t{backend}\t{backend}\t-\tunknown\t?\t?\t\toffline\t\n");
        app.refreshed(0, Lab::parse(&rows).map(|lab| vec![lab]));
        press(&mut app, Down);
        assert_eq!(app.cursor, Some((0, 0)));
        assert!(press(&mut app, Enter).is_none(), "{backend}");
        assert!(!has_pending_actions(&app));
    }
    app.refreshed(0, listing(&[("turn", "hlab-tmp1")]));
    press(&mut app, Down);
    assert!(press(&mut app, Char('v')).is_none());
    assert!(matches!(press(&mut app, Enter), Some(Effect::Run(0, ..))));
}

#[test]
fn view_overlaps_other_actions_but_not_another_view() {
    let mut app = loaded(&[&[("turn", "a"), ("turn", "b")]]);
    press(&mut app, Down);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["123"]));
    let start = action(&mut app, Enter).2;
    press(&mut app, Esc);
    let drop = action(&mut app, Char('d')).2;

    let view = action(&mut app, Enter).2;
    assert_eq!(bar(&mut app), "widget Opening view of b… · 2 more running");
    assert!(press(&mut app, Enter).is_none(), "one popup at a time");
    app.finished(view, Ok(Finished::Message(String::new())));
    assert_eq!(bar(&mut app), "widget Dropping a… · 1 more running");

    refuse(&mut app, drop, "a", "a is dirty");
    press(&mut app, Up);
    let view = action(&mut app, Enter).2;
    press(&mut app, Char('n'));
    app.finished(start, Ok(Finished::Message("Started 123".into())));
    app.finished(view, Ok(Finished::Message(String::new())));
    assert_eq!(bar(&mut app), "widget Started 123");
}

#[test]
fn a_failure_behind_a_view_or_a_prompt_gets_its_full_time_once_visible() {
    for viewed in [true, false] {
        let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
        press(&mut app, Down);
        let failing = action(&mut app, Char('d')).2;
        press(&mut app, Down);
        let cover = action(&mut app, if viewed { Enter } else { Char('d') }).2;
        if !viewed {
            refuse(&mut app, cover, "b", "b is dirty");
        }
        app.finished(failing, Err("a failed".into()));
        let later = Instant::now() + Duration::from_secs(600);
        app.tick(later);
        if viewed {
            app.finished(cover, Ok(Finished::Message(String::new())));
        } else {
            press(&mut app, Char('n'));
        }
        app.tick(later + Duration::from_secs(29));
        assert_eq!(bar(&mut app), "widget a failed");
        app.tick(later + Duration::from_secs(30));
        assert_bar(&mut app, "s start");
    }
}

#[test]
fn only_bare_keys_act_and_does_not_drop_backend_diagnostics() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(
        &project,
        "broken\tcoder\tcoder\t-\tunknown\t?\t?\t\toffline\t\n",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, f.scripts.list(&project));
    for modifiers in [
        KeyModifiers::CONTROL,
        KeyModifiers::ALT,
        KeyModifiers::SHIFT,
    ] {
        for code in [Char('q'), Char('s'), Char('d'), Enter, Down] {
            assert!(app.input(KeyEvent::new(code, modifiers)).is_none());
            assert!(app.cursor.is_none());
        }
        let mut app = loaded(&[&[]]);
        app.refreshed(0, with_stale());
        app.input(KeyEvent::new(Char('a'), modifiers));
        assert!(has_hidden_line(&mut app), "{modifiers:?}");
    }
    press(&mut app, Down);
    assert_eq!(app.cursor, Some((0, 0)));
    assert!(press(&mut app, Enter).is_none());
    assert!(press(&mut app, Char('d')).is_none());
    assert!(matches!(press(&mut app, Char('q')), Some(Effect::Quit)));
    assert!(matches!(
        app.input(KeyEvent::new(Char('c'), KeyModifiers::CONTROL)),
        Some(Effect::Quit)
    ));
}

fn go(f: &Fixture, app: &mut App) {
    let Some(Effect::GoTo(col, lab)) = press(app, Char('g')) else {
        panic!("expected go effect");
    };
    go_to_lab(&f.scripts, app, col, &lab);
}

fn tmux_fixture() -> Fixture {
    let f = Fixture::new();
    f.script(
        "tmux",
        r#"
set -eu
case "$*" in
    'list-panes -a -F #{?@lab_hidden,H,V} #{pane_id} #{?@lab_hidden,#{@lab_window},#{@lab}} #{?@lab_hidden,#{@lab_window_checkout},#{@lab_checkout}}')
        sed '/^H /!s/^/V /' panes
        if [ -f query-fails ]; then
            printf 'first line\nno server running\n' >&2
            exit 1
        fi ;;
    'switch-client -Z -t '%*)
        printf '%s\n' "$4" >> switched
        if [ -f switch-fails ]; then
            printf 'first line\nno current client\n' >&2
            exit 1
        fi ;;
    *) printf 'unexpected tmux args: %s\n' "$*" >&2; exit 2 ;;
esac
"#,
    );
    f
}

/// Each row's first column and lab name, after listing `labs` with tmux
/// reporting `panes`.
fn markers(labs: &[&str], panes: &str) -> Vec<String> {
    let f = Fixture::new();
    let project = f.project("left checkout");
    fs::create_dir_all(f.root.join("right")).unwrap();
    f.rows(
        &project,
        &labs.iter().map(|lab| row("turn", lab)).collect::<String>(),
    );
    let root = f.root.to_str().unwrap();
    fs::write(project.checkout.join("views"), panes.replace("ROOT", root)).unwrap();
    f.script(
        "tmux",
        r##"
[ "$*" = 'list-panes -a -F #{?@lab_hidden,H #{window_panes} #{?@lab_claude,1,0},V} #{?@lab_hidden,#{@lab_window},#{@lab}} #{==:#{pane_current_command},claude} #{s/ /_/:window_name} #{?@lab_hidden,#{@lab_window_checkout},#{@lab_checkout}}' ] || exit 2
sed '/^H /!s/^/V /' views
! grep -q FAIL views"##,
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, f.scripts.list(&project));
    let view = draw(&mut app);
    let start = view.lines().position(|line| line.contains("YOUR TURN"));
    view.lines()
        .skip(start.unwrap() + 1)
        .take(labs.len())
        .map(|line| line.trim_end().to_owned())
        .collect()
}

#[test]
fn a_lab_in_a_window_of_its_own_is_marked_w() {
    for window in [
        "hlab-276-redesign-th",
        "hlab-276",
        "276",
        "276-redesign-the",
    ] {
        // Neither a second pane nor an exited Claude makes the window less its own.
        let panes = format!(" 0 {window} \nhlab-276-redesign-th 0 {window} ROOT/left checkout\n");
        assert_eq!(
            markers(&["hlab-276-redesign-th"], &panes),
            ["W 276 redesign-th"],
            "{window}"
        );
    }
    assert_eq!(
        markers(
            &["hlab-276-a"],
            "hlab-276-a 1 dotspell ROOT/left checkout\nhlab-276-a 1 276-a ROOT/left checkout\nhlab-276-a 1 dotspell ROOT/left checkout\n"
        ),
        ["W 276 a"],
        "its own window outranks other panes"
    );
    assert_eq!(
        markers(&["hlab-tmp1"], "hlab-tmp1 1 hlab-tmp1 ROOT/left checkout\n"),
        ["W tmp1"]
    );
}

#[test]
fn a_lab_attached_in_another_window_is_marked_p() {
    for window in ["dotspell", "2765", "2765-more", "dlab-276", "a_276-a", ""] {
        assert_eq!(
            markers(
                &["hlab-276-a"],
                &format!("hlab-276-a 1 {window} ROOT/left checkout\n")
            ),
            ["P 276 a"],
            "{window}"
        );
    }
    assert_eq!(
        markers(&["hlab-tmp1"], "hlab-tmp1 1 tmp1 ROOT/left checkout\n"),
        ["P tmp1"]
    );
    assert_eq!(
        markers(
            &["dlab-001-a", "clab-002-b"],
            "dlab-001-a 0 dotspell ROOT/left checkout\nclab-002-b 0 dotspell ROOT/left checkout\n"
        ),
        ["P 001 a", "P 002 b"],
        "a remote Claude isn't the pane's command"
    );
}

#[test]
fn kept_popup_panes_outrank_other_views() {
    let split = "H 2 1 hlab-tmp1 0 hlab-tmp1 ROOT/left checkout\n";
    for ordinary in [
        "",
        "hlab-tmp1 1 hlab-tmp1 ROOT/left checkout\n",
        "hlab-tmp1 1 workspace ROOT/left checkout\n",
    ] {
        for panes in [format!("{ordinary}{split}"), format!("{split}{ordinary}")] {
            assert_eq!(markers(&["hlab-tmp1"], &panes), ["S tmp1"], "{panes}");
        }
    }
}

#[test]
fn a_popup_with_only_claude_has_no_marker() {
    assert_eq!(
        markers(
            &["hlab-tmp1"],
            "H 1 1 hlab-tmp1 1 hlab-tmp1 ROOT/left checkout\n"
        ),
        ["  tmp1"]
    );
}

#[test]
fn a_lab_no_pane_shows_has_no_marker() {
    assert_eq!(
        markers(
            &["hlab-001-a", "hlab-002-b", "hlab-003-c", "hlab-004-d"],
            "hlab-001-a 0 inflight ROOT/left checkout\n\
             hlab-002-b 1 dotspell ROOT/right\nhlab-002-b 1 002-b ROOT/right\n 1 003-c \n\
             hlab-004-d 1 dotspell ROOT/left checkout\n"
        ),
        ["  001 a", "  002 b", "  003 c", "P 004 d"],
        "a shell, a namesake's panes, an untagged pane"
    );
}

#[test]
fn a_failed_pane_query_marks_labs_unknown_and_still_lists_them() {
    assert_eq!(
        markers(
            &["hlab-001-a", "docker"],
            "hlab-001-a 1 001-a ROOT/left checkout\nFAIL\n"
        ),
        ["? 001 a", "  docker"]
    );
}

#[test]
fn go_uses_the_selected_checkout_and_picks_the_first_matching_pane() {
    let f = tmux_fixture();
    let left = f.project("left");
    let right = f.project("right checkout");
    let mut app = App::new(vec![left.clone(), right.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-001")]));
    app.refreshed(1, listing(&[("turn", "hlab-001")]));
    press(&mut app, Right);
    let alias = f.root.join("alias");
    std::os::unix::fs::symlink(&right.checkout, &alias).unwrap();
    let right_path = right.checkout.display();
    let left_path = left.checkout.display();

    fs::write(
        right.checkout.join("panes"),
        format!("%1 hlab-001 {left_path}\n%2 hlab-002 {right_path}\n%3 hlab-001 {right_path}\n%4 hlab-001 {right_path}\n"),
    )
    .unwrap();
    app.report_failure("an old message".into());
    go(&f, &mut app);
    assert!(app.message().is_empty(), "{}", app.message());
    assert!(!has_pending_actions(&app));

    for (pane, tag) in [("%5", alias.to_str().unwrap()), ("%6", "")] {
        fs::write(
            right.checkout.join("panes"),
            format!("%1 hlab-001 {left_path}\n{pane} hlab-001 {tag}\n"),
        )
        .unwrap();
        go(&f, &mut app);
        assert!(app.message().is_empty(), "{}", app.message());
    }

    assert_eq!(
        fs::read_to_string(right.checkout.join("switched")).unwrap(),
        "%3\n%5\n%6\n"
    );
}

#[test]
fn go_distinguishes_literal_checkout_matches_from_unresolved_aliases() {
    let f = Fixture::new();
    let checkout = f.root.join("missing");
    assert!(checkout_matches(checkout.to_str().unwrap(), &checkout));
    assert!(!checkout_matches(
        f.root.join("other").to_str().unwrap(),
        &checkout
    ));
}

#[test]
fn go_reports_a_missing_pane_without_switching() {
    let f = tmux_fixture();
    let project = f.project("left");
    let other = f.project("right");
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("turn", "hlab-001")]));
    press(&mut app, Down);

    for panes in [
        String::new(),
        format!("%1 hlab-001 {}\n", other.checkout.display()),
    ] {
        fs::write(project.checkout.join("panes"), panes).unwrap();
        go(&f, &mut app);
        assert!(!project.checkout.join("switched").exists());
        let view = draw(&mut app);
        assert!(
            view.lines()
                .last()
                .unwrap()
                .contains("No pane shows hlab-001")
        );
    }

    fs::write(project.checkout.join("panes"), "%1 hlab-001 \n").unwrap();
    go(&f, &mut app);
    assert!(app.message().is_empty(), "{}", app.message());
}

#[test]
fn go_skips_a_kept_popup() {
    let f = tmux_fixture();
    let project = f.project("left");
    let mut app = loaded(&[&[("turn", "hlab-tmp1")]]);
    press(&mut app, Down);
    fs::write(
        project.checkout.join("panes"),
        format!("H %1 hlab-tmp1 {}\n", project.checkout.display()),
    )
    .unwrap();
    app.columns[0].project = project.clone();
    go(&f, &mut app);
    assert_eq!(app.message(), "No pane shows hlab-tmp1");
    assert!(!project.checkout.join("switched").exists());
}

#[test]
fn a_jump_error_expires_when_idle_and_stays_while_busy() {
    let f = tmux_fixture();
    let project = f.project("left");
    fs::write(project.checkout.join("panes"), "").unwrap();
    for busy in [true, false] {
        let mut app = App::new(vec![project.clone()]);
        app.refreshed(0, listing(&[("drop", "hlab-001"), ("drop", "hlab-002")]));
        press(&mut app, Down);
        let drop = busy.then(|| action(&mut app, Char('d')).2);
        let before = Instant::now();
        go(&f, &mut app);
        let message = if busy {
            "No pane shows hlab-002"
        } else {
            "No pane shows hlab-001"
        };
        if let Some(drop) = drop {
            app.tick(Instant::now() + Duration::from_secs(30));
            assert_bar(&mut app, message);
            app.finished(drop, Ok(Finished::Message("Dropped hlab-001".into())));
            assert_message_expires(&mut app, before, 30, message, "g go");
        } else {
            assert_message_expires(&mut app, before, 30, message, "g go");
        }
    }
}

#[test]
fn go_reports_tmux_failures_and_keeps_the_running_drop_message() {
    let f = tmux_fixture();
    let project = f.project("left");
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("drop", "hlab-001"), ("drop", "hlab-002")]));
    press(&mut app, Down);
    let (_, drop, id) = action(&mut app, Char('d'));
    assert!(matches!(drop, Action::Drop { lab, force: false } if lab == "hlab-001"));
    fs::write(project.checkout.join("panes"), "%1 hlab-002 \n").unwrap();

    go(&f, &mut app);
    assert_eq!(app.message(), "Dropping hlab-001…");
    fs::remove_file(project.checkout.join("switched")).unwrap();

    for (failure, message) in [
        ("query-fails", "no server running"),
        ("switch-fails", "no current client"),
    ] {
        let flag = project.checkout.join(failure);
        fs::write(&flag, "").unwrap();
        go(&f, &mut app);
        assert_eq!(app.message(), message);
        let view = draw(&mut app);
        assert!(view.lines().last().unwrap().contains(message));
        assert!(has_pending_actions(&app));
        if failure == "query-fails" {
            assert!(!project.checkout.join("switched").exists());
        }
        fs::remove_file(flag).unwrap();
    }
    go(&f, &mut app);
    assert!(has_pending_actions(&app));
    assert_eq!(
        fs::read_to_string(project.checkout.join("switched")).unwrap(),
        "%1\n%1\n"
    );
    app.finished(id, Ok(Finished::Message("Dropped hlab-001".into())));
    assert_eq!(app.message(), "no current client", "the failure stays");

    let id = action(&mut app, Char('d')).2;
    refuse(&mut app, id, "hlab-002", "hlab-002 is dirty");
    app.report_failure("a failure behind the prompt".into());
    go(&f, &mut app);
    assert_eq!(app.message(), "a failure behind the prompt");
}

#[test]
fn go_requires_a_selected_lab() {
    let mut app = loaded(&[&[("turn", "hlab-001")]]);
    assert!(press(&mut app, Char('g')).is_none());
    press(&mut app, Down);
    assert!(matches!(press(&mut app, Char('g')), Some(Effect::GoTo(..))));
    for rows in [&[][..], &[("broken", "docker")], &[("broken", "coder")]] {
        app.refreshed(0, listing(rows));
        assert!(press(&mut app, Char('g')).is_none());
    }
}

fn listing(rows: &[(&str, &str)]) -> Result<Vec<Lab>, String> {
    rows.iter()
        .map(|(lane, name)| Lab::parse(row(lane, name).trim_end_matches('\n')))
        .collect()
}

fn loaded(columns: &[&[(&str, &str)]]) -> App {
    let project = Project {
        name: "widget".into(),
        checkout: PathBuf::from("/"),
    };
    let mut app = App::new(vec![project; columns.len()]);
    for (column, rows) in columns.iter().enumerate() {
        app.refreshed(column, listing(rows));
    }
    app
}

fn drops(app: &mut App) -> String {
    match action(app, Char('d')) {
        (_, Action::Drop { lab, force: false }, _) => lab,
        _ => panic!("not a drop"),
    }
}

#[test]
fn the_cursor_follows_its_lab_unless_it_goes_from_turn_to_working() {
    for (from, to) in [
        ("turn", "turn"),
        ("working", "working"),
        ("turn", "drop"),
        ("turn", "broken"),
        ("drop", "working"),
        ("broken", "working"),
    ] {
        let mut app = loaded(&[&[(from, "b")]]);
        press(&mut app, Down);
        app.refreshed(0, listing(&[("turn", "a"), (to, "b")]));
        assert_eq!(app.cursor, Some((0, 1)), "{from} -> {to}");
    }
}

#[test]
fn the_cursor_follows_its_lab_across_refreshes() {
    let mut app = loaded(&[&[("turn", "a"), ("working", "b")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, listing(&[("turn", "b"), ("working", "a")]));
    assert_eq!(app.cursor, Some((0, 0)));
    app.refreshed(0, listing(&[("turn", "a"), ("working", "b")]));
    assert_eq!(app.cursor, Some((0, 0)));

    press(&mut app, Down);
    app.refreshed(0, Err("timed out".into()));
    app.refreshed(0, Err("timed out".into()));
    app.refreshed(0, listing(&[("turn", "c"), ("turn", "a"), ("turn", "b")]));
    assert_eq!(app.cursor, Some((0, 2)));

    app.refreshed(0, listing(&[("turn", "c"), ("turn", "a")]));
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!(drops(&mut app), "a");
}

#[test]
fn the_cursor_clamps_to_the_last_row_when_its_lab_moves_to_working() {
    let mut app = loaded(&[&[("turn", "a"), ("turn", "b"), ("turn", "c")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, listing(&[("working", "c"), ("drop", "d")]));
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!(drops(&mut app), "d");
}

#[test]
fn the_cursor_keeps_its_row_when_its_lab_moves_to_working_during_listing_errors() {
    let mut app = loaded(&[&[("turn", "a"), ("turn", "b"), ("turn", "c")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, Err("timed out".into()));
    app.refreshed(0, Err("timed out".into()));
    app.refreshed(
        0,
        listing(&[("turn", "a"), ("turn", "c"), ("working", "b")]),
    );
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!(drops(&mut app), "c");
}

#[test]
fn the_highlighted_row_is_the_one_a_drop_takes() {
    let mut app = loaded(&[&[("turn", "first"), ("working", "second")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    for height in [12, 6] {
        let mut term = Terminal::new(TestBackend::new(30, height)).unwrap();
        term.draw(|frame| app.draw(frame)).unwrap();
        let marked: String = term
            .backend()
            .buffer()
            .content()
            .iter()
            .filter(|cell| cell.modifier.contains(Modifier::REVERSED))
            .map(|cell| cell.symbol())
            .collect();
        assert!(marked.contains("second"), "{height}: {marked}");
        assert!(!marked.contains("first"), "{height}: {marked}");
    }
    assert_eq!(drops(&mut app), "second");
}

#[test]
fn columns_have_no_boxes_and_the_bottom_line_names_the_projects() {
    let mut app = loaded(&[&[("drop", "a")], &[("turn", "b")]]);
    app.columns[0].project.name = "left".into();
    app.columns[1].project.name = "right".into();
    let rendered = draw(&mut app);
    assert!(!rendered.contains(['┌', '│', '└', '─']), "{rendered}");
    assert!(rendered.starts_with("YOUR TURN (0)"), "{rendered}");
    let bar = rendered.lines().last().unwrap();
    assert!(bar.starts_with("left ") && bar.ends_with(" right"), "{bar}");
    assert!(
        bar.contains("(↑↓←→, s start, ⏎ popup, ⇧⏎ window, d drop, g go, p pin, a all, q)"),
        "{bar}"
    );

    let mut term = Terminal::new(TestBackend::new(77, 6)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    let compact = term.backend().to_string();
    assert!(
        compact.contains("p pin, a all, q)") && compact.contains(" right"),
        "{compact}"
    );

    let mut term = Terminal::new(TestBackend::new(75, 6)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    let footer: String = term.backend().buffer().content()[75 * 5..]
        .iter()
        .map(|cell| cell.symbol())
        .collect();
    assert!(
        footer.starts_with("left ") && footer.ends_with(" right"),
        "{footer}"
    );
    assert!(!footer.contains('('), "{footer}");

    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    refuse(
        &mut app,
        id,
        "a",
        "a drop refused for a reason longer than the bar",
    );
    let mut term = Terminal::new(TestBackend::new(20, 6)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    let prompt = term.backend().to_string();
    assert!(prompt.contains("left force? y/n"), "{prompt}");
}

#[test]
fn each_lab_is_one_line_with_only_what_its_heading_leaves_open() {
    let mut app = loaded(&[&[]]);
    let labs = [
        ("turn", "001", "active", "waiting", "1", "3", ""),
        ("turn", "002", "active", "over", "1", "3", "Ready"),
        ("turn", "003", "done", "idle", "1", "0", ""),
        ("turn", "004", "active", "none", "0", "0", ""),
        ("working", "005", "active", "working", "1", "3", ""),
        ("drop", "006", "done", "over", "0", "0", ""),
        ("drop", "007", "canceled", "over", "0", "0", ""),
        ("broken", "008", "active", "stalled", "1", "0", ""),
    ];
    let labs = labs
        .into_iter()
        .map(|(lane, id, task, session, dirty, ahead, status)| {
            let reason = if lane == "broken" { "died" } else { "" };
            Lab::parse(&format!(
                "{lane}\thlab-{id}-cut\thost\t{task}\t{session}\t{dirty}\t{ahead}\t{status}\t{reason}\tcut-no-more"
            ))
        });
    app.refreshed(0, labs.collect());
    let rendered = draw(&mut app);
    let lines: Vec<_> = rendered.lines().map(str::trim_end).take(16).collect();
    assert_eq!(
        lines,
        [
            "YOUR TURN (4)",
            "  001 cut-no-more  ASKS  *+3",
            "  002 cut-no-more  *+3  Ready",
            "  003 cut-no-more  *  DONE",
            "  004 cut-no-more",
            "",
            "WORKING (1)",
            "  005 cut-no-more",
            "",
            "DROP (2)",
            "  006 cut-no-more",
            "  007 cut-no-more  CANCELED",
            "",
            "BROKEN (1)",
            "  008 cut-no-more  *  died",
            "",
        ]
    );
}

/// A listing from `(lane, name, task status, session)` rows.
fn labs(rows: &[(&str, &str, &str, &str)]) -> Result<Vec<Lab>, String> {
    rows.iter()
        .map(|(lane, name, task, session)| {
            Lab::parse(&format!(
                "{lane}\t{name}\thost\t{task}\t{session}\t0\t0\t\t\t"
            ))
        })
        .collect()
}

#[test]
fn show_all_keeps_a_stale_lab_in_its_lane_with_a_tag() {
    let mut app = loaded(&[&[]]);
    press(&mut app, Char('a'));
    app.refreshed(
        0,
        labs(&[
            ("turn", "hlab-001-slug", "stale", "over"),
            ("working", "hlab-002-slug", "stale", "working"),
            ("broken", "hlab-003-slug", "stale", "stalled"),
        ]),
    );
    let rendered = draw(&mut app);
    let lines: Vec<_> = rendered.lines().map(str::trim_end).take(8).collect();
    assert_eq!(
        lines,
        [
            "YOUR TURN (1)",
            "  h001 slug  STALE",
            "",
            "WORKING (1)",
            "  h002 slug  STALE",
            "",
            "BROKEN (1)",
            "  h003 slug  STALE",
        ]
    );
    assert!(!rendered.contains("hidden"), "{rendered}");
}

/// Active labs `a` and `b` around stale ones in three lanes.
fn with_stale() -> Result<Vec<Lab>, String> {
    labs(&[
        ("turn", "asking", "stale", "waiting"),
        ("turn", "a", "active", "over"),
        ("turn", "idle", "stale", "over"),
        ("working", "busy", "stale", "working"),
        ("working", "b", "active", "working"),
        ("broken", "dead", "stale", "stalled"),
    ])
}

/// The left half of the screen, without trailing blanks.
fn left_lines(app: &mut App) -> Vec<String> {
    let rendered = draw(app);
    let half = |line: &str| line.chars().take(49).collect::<String>();
    rendered
        .lines()
        .map(|line| half(line).trim_end().to_owned())
        .collect()
}

fn has_hidden_line(app: &mut App) -> bool {
    draw(app).contains("hidden")
}

#[test]
fn stale_labs_are_only_a_count_above_the_footer_until_a_shows_them() {
    let mut app = loaded(&[&[], &[]]);
    app.refreshed(0, with_stale());
    app.refreshed(1, labs(&[("turn", "only", "stale", "over")]));
    let lines = left_lines(&mut app);
    assert_eq!(
        lines[..5],
        ["YOUR TURN (1)", "  a", "", "WORKING (1)", "  b"]
    );
    assert!(lines[5..24].iter().all(String::is_empty), "{lines:?}");
    assert_eq!(lines[24], "+4 hidden");
    let rendered = draw(&mut app);
    let right = |line: usize| -> String {
        let line = rendered.lines().nth(line).unwrap();
        line.chars().skip(51).collect::<String>().trim_end().into()
    };
    assert_eq!([right(0), right(1)], ["YOUR TURN (0)", ""]);
    assert_eq!(right(24), "+1 hidden");

    press(&mut app, Char('a'));
    assert_eq!(
        left_lines(&mut app)[..11],
        [
            "YOUR TURN (3)",
            "  asking  ASKS  STALE",
            "  a",
            "  idle    STALE",
            "",
            "WORKING (2)",
            "  busy  STALE",
            "  b",
            "",
            "BROKEN (1)",
            "  dead  STALE",
        ]
    );
    let shown = draw(&mut app);
    assert!(shown.contains("  only  STALE"), "{shown}");
    assert!(!shown.contains("hidden"), "{shown}");

    app.tick(Instant::now() + IDLE_TIMEOUT);
    assert_eq!(draw(&mut app), shown, "outlives the idle timeout");
    press(&mut app, Char('a'));
    assert_eq!(draw(&mut app), rendered);
}

#[test]
fn the_hidden_count_is_dim_and_never_over_a_row() {
    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Down);
    press(&mut app, Down);
    let mut term = Terminal::new(TestBackend::new(30, 5)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    let buffer = term.backend().buffer();
    let line = |y: u16| -> String { (0..30).map(|x| buffer[(x, y)].symbol()).collect() };
    assert_eq!(line(2).trim_end(), "  b");
    assert_eq!(line(3).trim_end(), "+4 hidden");
    assert!(buffer[(0, 2)].modifier.contains(Modifier::REVERSED));
    assert_eq!(buffer[(0, 3)].modifier, Modifier::DIM);
}

#[test]
fn no_hidden_count_without_hidden_labs_or_over_an_error_or_the_menu() {
    let mut app = loaded(&[&[("turn", "a")]]);
    assert!(!has_hidden_line(&mut app), "nothing hidden");
    app.refreshed(0, with_stale());
    assert!(has_hidden_line(&mut app));
    open_menu(&mut app);
    assert!(!has_hidden_line(&mut app), "start menu");
    press(&mut app, Char('a'));
    press(&mut app, Esc);
    assert!(has_hidden_line(&mut app), "`a` does nothing in the menu");
    app.refreshed(0, Err("timed out".into()));
    assert!(!has_hidden_line(&mut app), "listing error");
}

#[test]
fn the_cursor_and_its_keys_skip_hidden_labs() {
    let mut app = loaded(&[&[], &[]]);
    app.refreshed(0, labs(&[("turn", "only", "stale", "over")]));
    app.refreshed(1, with_stale());
    press(&mut app, Down);
    assert_eq!(app.cursor, Some((1, 0)), "nothing to select on the left");
    let Some(Effect::GoTo(1, lab)) = press(&mut app, Char('g')) else {
        panic!("not a jump")
    };
    assert_eq!(lab, "a");
    for _ in 0..3 {
        press(&mut app, Down);
    }
    assert_eq!(app.cursor, Some((1, 1)));
    let (_, Action::View { lab }, _) = action(&mut app, Enter) else {
        panic!("not a view")
    };
    assert_eq!(lab, "b");
    assert_eq!(drops(&mut app), "b");

    press(&mut app, Left);
    assert_eq!(app.cursor, Some((1, 0)));
    press(&mut app, Char('a'));
    press(&mut app, Left);
    assert_eq!(app.cursor, Some((0, 0)));
    press(&mut app, Char('a'));
    for key in ['d', 'v', 'g'] {
        assert!(press(&mut app, Char(key)).is_none(), "{key}");
    }
    app.refreshed(0, with_stale());
    press(&mut app, Down);
    press(&mut app, Right);
    app.refreshed(
        0,
        labs(&[
            ("turn", "x", "active", "over"),
            ("turn", "y", "stale", "over"),
        ]),
    );
    press(&mut app, Left);
    assert_eq!(app.cursor, Some((0, 0)), "clamped to the shown rows");
}

#[test]
fn the_cursor_keeps_its_lab_when_a_toggles_and_its_row_when_that_lab_hides() {
    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Down);
    press(&mut app, Down);
    for row in [4, 1] {
        press(&mut app, Char('a'));
        assert_eq!(app.cursor, Some((0, row)));
        let jump = press(&mut app, Char('g'));
        assert!(matches!(jump, Some(Effect::GoTo(0, lab)) if lab == "b"));
    }

    press(&mut app, Char('a'));
    press(&mut app, Down);
    press(&mut app, Char('a'));
    assert_eq!(app.cursor, Some((0, 1)), "`dead` was last: clamped");

    press(&mut app, Char('a'));
    for _ in 0..4 {
        press(&mut app, Up);
    }
    assert_eq!(app.cursor, Some((0, 0)));
    press(&mut app, Char('a'));
    assert_eq!(app.cursor, Some((0, 0)), "`asking` hides, its row stays");
    assert_eq!(drops(&mut app), "a");
}

#[test]
fn a_toggle_during_a_listing_error_keeps_the_cursor_on_its_lab() {
    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, Err("timed out".into()));
    press(&mut app, Char('a'));
    assert_eq!(app.cursor, Some((0, 1)));
    app.refreshed(0, with_stale());
    assert_eq!(app.cursor, Some((0, 4)));
    assert_eq!(drops(&mut app), "b");
}

#[test]
fn hiding_scrolls_a_list_that_now_fits_back_to_its_top() {
    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Char('a'));
    press(&mut app, Down);
    let mut term = Terminal::new(TestBackend::new(30, 8)).unwrap();
    for _ in 0..5 {
        press(&mut app, Down);
        term.draw(|frame| app.draw(frame)).unwrap();
    }
    assert!(!term.backend().to_string().contains("YOUR TURN"));
    press(&mut app, Char('a'));
    term.draw(|frame| app.draw(frame)).unwrap();
    let view = term.backend().to_string();
    assert!(view.contains("YOUR TURN (1)"), "{view}");
}

#[test]
fn hidden_labs_coming_and_going_leave_the_cursor_on_its_lab() {
    let mut app = loaded(&[&[("turn", "a"), ("turn", "b")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    for stale in [&["x"][..], &["x", "y"], &["y"], &[]] {
        let mut rows: Vec<_> = stale
            .iter()
            .map(|name| ("turn", *name, "stale", "over"))
            .collect();
        rows.extend([
            ("turn", "a", "active", "over"),
            ("turn", "b", "active", "over"),
        ]);
        app.refreshed(0, labs(&rows));
        assert_eq!(app.cursor, Some((0, 1)), "{stale:?}");
    }
    assert_eq!(drops(&mut app), "b");
}

#[test]
fn a_refresh_with_stale_labs_shown_leaves_the_cursor_on_its_lab() {
    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Char('a'));
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, with_stale());
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!(drops(&mut app), "a");
}

#[test]
fn a_force_prompt_outlives_hiding_its_stale_lab() {
    let mut app = loaded(&[&[]]);
    let stale = || labs(&[("turn", "old", "stale", "over")]);
    app.refreshed(0, stale());
    press(&mut app, Char('a'));
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    refuse(&mut app, id, "old", "has uncommitted changes");
    press(&mut app, Char('a'));
    app.refreshed(0, stale());
    assert_eq!(left_lines(&mut app)[1], "");
    assert_bar(&mut app, "force? y/n  has uncommitted changes");
    let (_, Action::Drop { lab, force: true }, _) = action(&mut app, Char('y')) else {
        panic!("not a forced drop")
    };
    assert_eq!(lab, "old");
}

#[test]
fn a_stale_lab_being_dropped_is_neither_counted_nor_shown_by_a() {
    let mut app = loaded(&[&[]]);
    let listing = || {
        labs(&[
            ("turn", "old", "stale", "over"),
            ("turn", "older", "stale", "over"),
            ("turn", "live", "active", "over"),
        ])
    };
    app.refreshed(0, listing());
    press(&mut app, Char('a'));
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    app.refreshed(0, listing());
    assert_eq!(
        left_lines(&mut app)[..2],
        ["YOUR TURN (2)", "  older  STALE"]
    );
    press(&mut app, Char('a'));
    assert_eq!(left_lines(&mut app)[..2], ["YOUR TURN (1)", "  live"]);
    assert_eq!(left_lines(&mut app)[24], "+1 hidden");

    refuse(&mut app, id, "old", "dirty");
    assert_eq!(left_lines(&mut app)[24], "+2 hidden");
    assert_eq!(app.cursor, Some((0, 0)), "still on `live`");
    assert_eq!(drops(&mut app), "live");
}

#[test]
fn your_turn_lists_questions_then_unlanded_work_then_the_rest() {
    let f = Fixture::new();
    let project = f.project("left");
    let lab = |name: &str, session: &str, dirty: u8, ahead: u8| {
        format!("turn\t{name}\thost\tactive\t{session}\t{dirty}\t{ahead}\t\t\t\n")
    };
    let rows = [
        lab("clean", "none", 0, 0),
        lab("ahead", "over", 0, 1),
        lab("dirty", "idle", 1, 0),
        lab("asks", "waiting", 0, 0),
    ];
    f.rows(&project, &rows.concat());
    let listed = f.scripts.list(&project).unwrap();
    let names: Vec<_> = listed.iter().map(|lab| lab.name.as_str()).collect();
    assert_eq!(names, ["asks", "ahead", "dirty", "clean"]);
}

fn apply_listing(f: &Fixture, app: &mut App, column: usize, listing: Result<Vec<Lab>, String>) {
    let (tx, rx) = mpsc::channel();
    tx.send(Update::Listing(column, listing)).unwrap();
    apply_updates(&f.scripts, app, &rx, &[]);
}

fn pin_key(f: &Fixture, app: &mut App) {
    let Some(Effect::TogglePin(column, lab)) = press(app, Char('p')) else {
        panic!("expected pin effect");
    };
    toggle_pin(&f.scripts, app, column, &lab);
}

#[test]
fn pinning_and_unpinning_reorder_tied_labs_without_moving_the_cursor() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script("tmux", r#"printf 'V hlab-003-clean 1 003 %s\n' "$PWD""#);
    f.rows(
        &project,
        &format!(
            "turn\thlab-001-asks\thost\tactive\twaiting\t0\t0\t\t\t\n{}{}",
            row("turn", "hlab-002-tied"),
            row("turn", "hlab-003-clean")
        ),
    );
    let mut app = App::new(vec![project.clone()]);
    apply_listing(&f, &mut app, 0, f.scripts.list(&project));
    let before = draw(&mut app);
    press(&mut app, Up);
    let old_listing = f.scripts.list(&project);
    pin_key(&f, &mut app);
    assert_eq!(app.cursor, Some((0, 2)));
    let view = draw(&mut app);
    assert!(view.find("W↑003 clean").unwrap() < view.find("001 asks").unwrap());
    assert!(view.contains("YOUR TURN (3)"));
    let pin = f.pins(&project).join("hlab-003-clean");
    assert_eq!(fs::read(&pin).unwrap(), b"");
    assert_bar(&mut app, "p pin");

    apply_listing(&f, &mut app, 0, old_listing);
    assert_eq!(draw(&mut app), view);
    assert!(matches!(
        press(&mut app, Char('g')),
        Some(Effect::GoTo(0, lab)) if lab == "hlab-002-tied"
    ));

    press(&mut app, Up);
    press(&mut app, Up);
    let old_listing = f.scripts.list(&project);
    pin_key(&f, &mut app);
    assert_eq!(app.cursor, Some((0, 0)));
    assert_eq!(draw(&mut app), before);
    assert!(!pin.exists());
    apply_listing(&f, &mut app, 0, old_listing);
    assert_eq!(draw(&mut app), before);
    assert!(matches!(
        press(&mut app, Char('g')),
        Some(Effect::GoTo(0, lab)) if lab == "hlab-001-asks"
    ));
}

#[test]
fn pins_outlive_apps_and_lane_changes_and_use_each_projects_usual_order() {
    let f = Fixture::new();
    let left = f.project("left");
    let right = f.project("right");
    let asks = "turn\thlab-001-asks\thost\tactive\twaiting\t0\t0\t\t\t\n";
    let ahead = "turn\thlab-002-ahead\thost\tactive\tover\t0\t1\t\t\t\n";
    let clean = row("turn", "hlab-003-clean");
    let stale = "turn\thlab-004-stale\thost\tstale\tover\t0\t0\t\t\t\n";
    let rows = format!(
        "{clean}{ahead}{asks}{stale}{}",
        row("working", "hlab-005-work")
    );
    for project in [&left, &right] {
        f.rows(project, &rows);
    }
    let mut first = App::new(vec![left.clone()]);
    apply_listing(&f, &mut first, 0, f.scripts.list(&left));
    press(&mut first, Up);
    press(&mut first, Up);
    pin_key(&f, &mut first);
    drop(first);
    for lab in ["hlab-001-asks", "hlab-002-ahead", "hlab-004-stale"] {
        fs::write(f.pins(&left).join(lab), "").unwrap();
    }

    let mut app = App::new(vec![left.clone(), right.clone()]);
    for (col, project) in [&left, &right].into_iter().enumerate() {
        apply_listing(&f, &mut app, col, f.scripts.list(project));
    }
    let view = draw(&mut app);
    let left_view = left_lines(&mut app).join("\n");
    let offsets = ["↑001 asks", "↑002 ahead", "↑003 clean", "WORKING (1)"]
        .map(|s| left_view.find(s).unwrap());
    assert!(
        offsets.windows(2).all(|pair| pair[0] < pair[1]),
        "{left_view}"
    );
    for pinned in ["↑001", "↑002", "↑003"] {
        assert_eq!(view.matches(pinned).count(), 1, "{view}");
    }
    assert!(!view.contains("004 stale"));
    assert!(view.contains("+1 hidden"));
    press(&mut app, Char('a'));
    assert!(draw(&mut app).contains("↑h004 stale"));
    press(&mut app, Char('a'));

    f.rows(
        &left,
        &format!(
            "{asks}{ahead}{}{}",
            row("working", "hlab-005-work"),
            row("working", "hlab-003-clean")
        ),
    );
    apply_listing(&f, &mut app, 0, f.scripts.list(&left));
    let view = draw(&mut app);
    assert!(view.find("WORKING (2)").unwrap() < view.find("↑003 clean").unwrap());
    assert!(view.find("↑003 clean").unwrap() < view.find("005 work").unwrap());
}

#[test]
fn pinning_requires_a_selected_lab() {
    let mut app = loaded(&[&[("turn", "hlab-001")]]);
    assert!(press(&mut app, Char('p')).is_none());
    for rows in [&[("broken", "docker")][..], &[("broken", "coder")]] {
        app.refreshed(0, listing(rows));
        press(&mut app, Down);
        assert!(press(&mut app, Char('p')).is_none());
    }
}

#[test]
fn each_app_toggles_the_current_pin_without_overwriting_other_pins() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(
        &project,
        &format!("{}{}", row("turn", "hlab-001"), row("turn", "hlab-002")),
    );
    let mut first = App::new(vec![project.clone()]);
    let mut second = App::new(vec![project.clone()]);
    for app in [&mut first, &mut second] {
        apply_listing(&f, app, 0, f.scripts.list(&project));
    }

    press(&mut first, Down);
    pin_key(&f, &mut first);
    press(&mut second, Up);
    pin_key(&f, &mut second);
    let dir = f.pins(&project);
    assert!(dir.join("hlab-001").is_file() && dir.join("hlab-002").is_file());

    press(&mut first, Esc);
    press(&mut first, Up);
    pin_key(&f, &mut first);
    assert!(dir.join("hlab-001").is_file() && !dir.join("hlab-002").exists());
}

#[test]
fn default_pin_storage_matches_the_lab_scripts() {
    const CHILD: &str = "LABANIA_TEST_PIN_STORAGE";
    if std::env::var_os(CHILD).is_some() {
        let project = Project {
            name: "widget".into(),
            checkout: std::env::current_dir().unwrap(),
        };
        assert!(Scripts::default().toggle_pin(&project, "hlab-001").is_ok());
        return;
    }
    let f = Fixture::new();
    for (home, xdg, state) in [
        ("unset-home", None, "unset-home/.local/state"),
        ("empty-home", Some(""), "empty-home/.local/state"),
        ("home", Some("xdg-state"), "xdg-state"),
    ] {
        let mut cmd = Command::new(std::env::current_exe().unwrap());
        cmd.args([
            "--exact",
            "tests::default_pin_storage_matches_the_lab_scripts",
        ])
        .current_dir(&f.root)
        .env(CHILD, "1")
        .env("HOME", f.root.join(home))
        .env_remove("XDG_STATE_HOME");
        match xdg {
            Some("") => {
                cmd.env("XDG_STATE_HOME", "");
            }
            Some(dir) => {
                cmd.env("XDG_STATE_HOME", f.root.join(dir));
            }
            None => {}
        }
        let out = cmd.output().unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stdout)
        );
        assert!(
            f.root
                .join(state)
                .join("lab-pins/widget/hlab-001")
                .is_file()
        );
    }
}

#[cfg(unix)]
#[test]
fn failed_pin_writes_and_removals_leave_the_rows_alone() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(
        &project,
        &format!("{}{}", row("turn", "hlab-001"), row("turn", "hlab-002")),
    );
    let mut app = App::new(vec![project.clone()]);
    apply_listing(&f, &mut app, 0, f.scripts.list(&project));
    let pins = f.pins(&project);
    fs::create_dir_all(pins.parent().unwrap()).unwrap();
    std::os::unix::fs::symlink(f.root.join("missing"), &pins).unwrap();
    press(&mut app, Up);
    let before = shown(&mut app, 0);
    pin_key(&f, &mut app);
    assert_bar(&mut app, "Could not pin hlab-002");
    assert_eq!(shown(&mut app, 0), before);

    fs::remove_file(&pins).unwrap();
    pin_key(&f, &mut app);
    let pin = pins.join("hlab-002");
    fs::remove_file(&pin).unwrap();
    fs::create_dir(&pin).unwrap();
    let before = left_lines(&mut app);
    press(&mut app, Up);
    pin_key(&f, &mut app);
    assert_bar(&mut app, "Could not unpin hlab-002");
    assert_eq!(left_lines(&mut app)[..25], before[..25]);
}

#[test]
fn unreadable_pins_leave_labs_in_usual_order_with_unknown_markers() {
    let f = Fixture::new();
    let project = f.project("left");
    f.rows(
        &project,
        &format!("{}{}", row("turn", "hlab-001"), row("turn", "hlab-002")),
    );
    let mut app = App::new(vec![project.clone()]);
    apply_listing(&f, &mut app, 0, f.scripts.list(&project));
    press(&mut app, Up);
    pin_key(&f, &mut app);
    let pins = f.pins(&project);
    fs::remove_dir_all(&pins).unwrap();
    fs::write(&pins, "").unwrap();
    apply_listing(&f, &mut app, 0, f.scripts.list(&project));
    let view = draw(&mut app);
    assert!(view.find(" ?001").unwrap() < view.find(" ?002").unwrap());
}

#[test]
fn a_long_slug_is_cut_before_the_task_state() {
    let mut app = loaded(&[&[]]);
    let row = "turn\thlab-001-x\thost\tplanned\tnone\t0\t0\t\t\ta-slug-longer-than-the-column";
    app.refreshed(0, Lab::parse(row).map(|lab| vec![lab]));
    let mut term = Terminal::new(TestBackend::new(34, 6)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    let narrow = term.backend().to_string();
    assert!(
        narrow.contains("  001 a-slug-longer-than-  PLANNED"),
        "{narrow}"
    );
}

#[test]
fn a_lab_shows_its_number_as_a_tag_with_the_backend_letter_on_request() {
    for (name, label, with_backend) in [
        ("hlab-126-show-labs", "126 show-labs", "h126 show-labs"),
        ("dlab-065-steamworks", "065 steamworks", "d065 steamworks"),
        ("clab-009", "009", "c009"),
        ("hlab-tmp1", "tmp1", "h tmp1"),
        ("dwt1", "dwt1", "dwt1"),
        ("docker", "docker", "docker"),
    ] {
        let row = format!("drop\t{name}\thost\t-\tnone\t0\t0\t\t\t");
        let lab = Lab::parse(&row).unwrap();
        assert_eq!(lab.label(false), label);
        assert_eq!(lab.label(true), with_backend);
    }
}

#[test]
fn a_toggles_the_backend_letter_in_the_tags() {
    let mut app = loaded(&[&[
        ("turn", "hlab-001-slug"),
        ("turn", "dlab-002-slug"),
        ("turn", "clab-tmp1"),
    ]]);
    let plain = ["  001 slug", "  002 slug", "  tmp1"];
    let with_backend = ["  h001 slug", "  d002 slug", "  c tmp1"];
    assert_eq!(left_lines(&mut app)[1..4], plain);
    press(&mut app, Char('a'));
    assert_eq!(left_lines(&mut app)[1..4], with_backend);
    press(&mut app, Char('a'));
    assert_eq!(left_lines(&mut app)[1..4], plain);
}

#[test]
fn a_short_pane_still_names_the_selected_lab() {
    let mut app = loaded(&[&[]]);
    let unknown = "broken\thlab-009\thost\t-\tunknown\t?\t?\tstatus\toffline\t";
    app.refreshed(0, Lab::parse(unknown).map(|lab| vec![lab]));
    press(&mut app, Down);
    let mut term = Terminal::new(TestBackend::new(60, 6)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    assert!(term.backend().to_string().contains("  009"));
}

#[test]
fn q_closes_the_menu_before_it_quits() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script("lab-drop.sh", "echo 'a refused' >&2; exit 1");
    let mut app = App::new(vec![project]);
    app.refreshed(0, listing(&[("drop", "a")]));
    press(&mut app, Down);
    let drop = action(&mut app, Char('d'));
    complete(&f, &mut app, drop);
    let prompt = "left force? y/n  a refused";
    assert_eq!(bar(&mut app), prompt);

    open_menu(&mut app);
    assert!(press(&mut app, Char('q')).is_none());
    assert!(matches!(app.mode, Mode::Labs));
    assert_eq!(bar(&mut app), prompt, "q leaves the prompt unanswered");
    assert!(matches!(press(&mut app, Char('q')), Some(Effect::Quit)));

    open_menu(&mut app);
    assert!(matches!(
        app.input(KeyEvent::new(Char('c'), KeyModifiers::CONTROL)),
        Some(Effect::Quit)
    ));
}

#[test]
fn drops_overlap_and_the_menu_opens_without_waiting() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")], &[("drop", "a")]]);
    press(&mut app, Down);
    assert_eq!(drops(&mut app), "a");

    open_menu(&mut app);
    assert_eq!(app.message(), "Dropping a…");
    press(&mut app, Esc);
    app.tasks_listed(0, task_list(&[]));
    assert!(matches!(app.mode, Mode::Labs));

    press(&mut app, Right);
    assert_eq!(drops(&mut app), "a", "same name in another column");
    press(&mut app, Left);
    assert_eq!(drops(&mut app), "b");
    assert!(press(&mut app, Char('d')).is_none());
    assert_eq!(app.running_count(), 3);
}

#[test]
fn the_cursor_stays_inside_the_columns_and_lists() {
    let mut app = loaded(&[&[("drop", "a")]]);
    press(&mut app, Right);
    assert_eq!(app.cursor, Some((0, 0)));

    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")], &[("drop", "c")]]);
    for (key, cursor) in [
        (Down, Some((0, 0))),
        (Down, Some((0, 1))),
        (Down, Some((0, 1))),
        (Right, Some((1, 0))),
        (Left, Some((0, 0))),
        (Up, Some((0, 0))),
        (Esc, None),
    ] {
        press(&mut app, key);
        assert_eq!(app.cursor, cursor, "{key:?}");
    }

    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-todo"]));
    press(&mut app, Down);
    press(&mut app, Down);
    assert!(matches!(
        action(&mut app, Enter),
        (0, Action::Start { task, plan: false }, _) if task.id == "N001-todo"
    ));
}

#[test]
fn left_and_right_skip_empty_lab_columns() {
    let rows = [("turn", "a"), ("drop", "b")];
    for (empty, key) in [(0, Left), (1, Right)] {
        let mut columns = [&rows[..]; 2];
        columns[empty] = &[];
        let mut app = loaded(&columns);

        press(&mut app, key);
        assert_eq!(app.cursor, None, "{key:?} from idle");
        press(&mut app, Down);
        press(&mut app, key);
        assert_eq!(app.cursor, Some((1 - empty, 0)), "{key:?} from a lab");
        press(&mut app, Down);
        assert_eq!(app.cursor, Some((1 - empty, 1)));
    }
}

#[test]
fn the_first_up_or_down_starts_at_the_end_it_moves_from() {
    let two: &[(&str, &str)] = &[("turn", "a"), ("drop", "b")];
    let three: &[(&str, &str)] = &[("turn", "c"), ("drop", "d"), ("drop", "e")];
    for (columns, key, cursor) in [
        ([two, three], Up, Some((0, 1))),
        ([two, three], Down, Some((0, 0))),
        ([&[], three], Up, Some((1, 2))),
        ([&[], three], Down, Some((1, 0))),
        ([&[], &[]], Up, None),
    ] {
        let mut app = loaded(&columns);
        press(&mut app, key);
        assert_eq!(app.cursor, cursor, "{key:?} {columns:?}");
    }

    let mut app = loaded(&[&[]]);
    app.refreshed(0, with_stale());
    press(&mut app, Up);
    assert_eq!(app.cursor, Some((0, 1)));
}

#[test]
fn up_and_down_leave_a_column_emptied_by_refresh() {
    let rows = [("turn", "a"), ("drop", "b")];
    for (key, row) in [(Up, 1), (Down, 0)] {
        let mut app = loaded(&[&rows, &[("drop", "c")]]);
        press(&mut app, Right);
        app.refreshed(1, Ok(vec![]));
        assert_eq!(app.cursor, Some((1, 0)));
        press(&mut app, key);
        assert_eq!(app.cursor, Some((0, row)), "{key:?}");

        app.refreshed(0, Ok(vec![]));
        press(&mut app, key);
        assert_eq!(app.cursor, None, "{key:?} without labs");
    }
}

#[test]
fn up_leaves_a_column_after_its_last_lab_is_dropped() {
    let mut app = loaded(&[&[("drop", "a")], &[("turn", "b"), ("drop", "c")]]);
    press(&mut app, Down);
    assert_eq!(drops(&mut app), "a");
    press(&mut app, Up);
    assert_eq!(app.cursor, Some((1, 1)));
}

#[test]
fn down_leaves_a_column_after_its_last_lab_is_hidden() {
    let mut app = loaded(&[&[], &[("drop", "b")]]);
    app.refreshed(0, labs(&[("turn", "a", "stale", "over")]));
    press(&mut app, Char('a'));
    press(&mut app, Left);
    assert_eq!(app.cursor, Some((0, 0)));
    press(&mut app, Char('a'));
    press(&mut app, Down);
    assert_eq!(app.cursor, Some((1, 0)));
}

#[test]
fn up_and_down_leave_the_cursor_in_place_during_a_listing_error() {
    let mut app = loaded(&[&[("drop", "a")], &[("turn", "b"), ("drop", "c")]]);
    press(&mut app, Right);
    press(&mut app, Down);
    app.refreshed(1, Err("timed out".into()));
    for key in [Up, Down] {
        press(&mut app, key);
        assert_eq!(app.cursor, Some((1, 1)), "{key:?}");
    }
}

#[test]
fn a_force_prompt_ends_when_its_lab_is_gone() {
    let mut app = loaded(&[&[("turn", "hlab-tmp1")]]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    refuse(&mut app, id, "hlab-tmp1", "has uncommitted changes");
    app.refreshed(0, listing(&[("turn", "hlab-tmp1")]));
    assert!(bar(&mut app).contains("force? y/n"));
    app.tick(Instant::now() + Duration::from_secs(30));
    assert_bar(&mut app, "force? y/n  has uncommitted changes");
    let before = Instant::now();
    app.refreshed(0, listing(&[]));
    assert_eq!(bar(&mut app), "widget hlab-tmp1 is gone");
    app.refreshed(0, listing(&[("turn", "hlab-tmp1")]));
    assert!(press(&mut app, Char('y')).is_none());
    assert_message_expires(&mut app, before, 30, "hlab-tmp1 is gone", "s start");
}

#[test]
fn a_success_expires_to_the_lab_hints() {
    let mut app = loaded(&[&[("drop", "hlab-001")]]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    let before = Instant::now();
    app.finished(id, Ok(Finished::Message("Dropped hlab-001".into())));
    assert_message_expires(&mut app, before, 5, "Dropped hlab-001", "s start");
}

#[test]
fn a_success_expires_to_the_start_menu_hints() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a"]));
    let id = action(&mut app, Enter).2;
    let before = Instant::now();
    app.finished(id, Ok(Finished::Message("Started N001-a".into())));
    assert_message_expires(&mut app, before, 5, "Started N001-a", "p plan");
}

#[test]
fn progress_stays_until_the_action_finishes_and_its_error_expires() {
    let mut app = loaded(&[&[("drop", "hlab-001")]]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    app.tick(Instant::now() + Duration::from_secs(29));
    assert_bar(&mut app, "Dropping hlab-001");

    let before = Instant::now();
    app.finished(id, Err("Could not drop hlab-001".into()));
    assert_message_expires(&mut app, before, 30, "Could not drop hlab-001", "d drop");
}

#[test]
fn quitting_with_only_a_force_prompt_leaves_no_pending_work() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "lab-drop.sh",
        "printf '%s\\n' \"$*\" >>drops; echo 'hlab-001 refused' >&2; exit 1",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("drop", "hlab-001")]));
    press(&mut app, Down);
    let drop = action(&mut app, Char('d'));
    complete(&f, &mut app, drop);
    assert!(draw(&mut app).contains("force? y/n"));

    assert!(matches!(press(&mut app, Char('q')), Some(Effect::Quit)));
    assert!(!has_pending_actions(&app));
    let (_tx, rx) = mpsc::channel();
    finish(&app, &rx, |line| panic!("printed {line:?}"));
    assert_eq!(
        fs::read_to_string(project.checkout.join("drops")).unwrap(),
        "hlab-001\n"
    );
}

fn has_pending_actions(app: &App) -> bool {
    app.running_count() != 0
}

#[test]
fn a_running_action_outlives_a_quit() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "lab-new.sh",
        "sleep 0.3; echo progress >&2; touch created; echo hlab-tmp1",
    );
    let (tx, rx) = mpsc::channel();
    tx.send(Update::Listing(0, listing(&[]))).unwrap();
    let mut app = App::new(vec![project.clone()]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&[]));
    let (_, new, id) = action(&mut app, Enter);
    start_action(f.scripts.clone(), project.clone(), id, new, tx);
    let mut lines = Vec::new();
    finish(&app, &rx, |line| lines.push(line.to_owned()));
    assert_eq!(
        lines,
        [
            "Creating tmp lab… (finishing before exit)",
            "Created hlab-tmp1"
        ]
    );
    assert!(project.checkout.join("created").exists());
}

#[test]
fn arguments_select_help_or_the_dashboard() {
    let parsed = |args: &[&str]| parse(&args.iter().map(OsString::from).collect::<Vec<_>>());
    let watch = |with: Option<&str>| Some(Cli::Watch(with.map(PathBuf::from)));
    for (args, expected) in [
        (&["--help"][..], Some(Cli::Help)),
        (&["--watch", "--help"], Some(Cli::Help)),
        (&["--watch"], watch(None)),
        (&["--watch", "--with", "../other"], watch(Some("../other"))),
        (&[], None),
        (&["--with", "other"], None),
        (&["--watch", "--with"], None),
        (&["--watch", "other"], None),
    ] {
        assert_eq!(parsed(args), expected, "{args:?}");
    }
}

#[test]
fn the_start_menu_lists_every_project_side_by_side() {
    let f = Fixture::new();
    let left = f.project("left");
    let right = f.project("right");
    f.script("taskania", r#"[ "$5" = planned ] || echo "N001-from-$3""#);
    let mut app = App::new(vec![left, right]);
    let (tx, rx) = mpsc::channel();
    open_menu(&mut app);
    assert_eq!(draw(&mut app).matches("Loading tasks…").count(), 2);
    assert!(press(&mut app, Enter).is_none(), "nothing to start yet");
    for (column, col) in app.columns.iter().enumerate() {
        let wake = task_worker(f.scripts.clone(), col.project.clone(), column, tx.clone());
        wake.try_send(()).unwrap();
    }
    drop(tx);
    let listed: Vec<_> = rx.iter().collect();
    let (tx, rx) = mpsc::channel();
    listed
        .into_iter()
        .for_each(|update| tx.send(update).unwrap());
    apply_updates(&f.scripts, &mut app, &rx, &[]);
    let view = draw(&mut app);
    assert!(
        view.lines().any(|line| {
            line.find("N001 from-left").is_some_and(|x| x < 50)
                && line.find("N001 from-right").is_some_and(|x| x >= 50)
        }),
        "{view}"
    );
}

#[test]
fn arrows_move_the_menu_cursor_between_its_columns() {
    let mut app = loaded(&[&[], &[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
    press(&mut app, Right);
    press(&mut app, Left);
    press(&mut app, Down);
    press(&mut app, Down);
    press(&mut app, Right);
    app.tasks_listed(1, task_list(&["N004-d", "N005-e"]));
    assert_eq!(menu_cursor(&app), Some((1, 2)), "clamped once listed");
    for (key, cursor) in [
        (Right, (1, 2)),
        (Down, (1, 2)),
        (Left, (0, 2)),
        (Left, (0, 2)),
        (Down, (0, 3)),
        (Right, (1, 2)),
        (Up, (1, 1)),
    ] {
        press(&mut app, key);
        assert_eq!(menu_cursor(&app), Some(cursor), "{key:?}");
    }
    assert!(matches!(
        action(&mut app, Enter),
        (1, Action::Start { task, plan: false }, _) if task.id == "N004-d"
    ));
}

#[test]
fn a_started_task_leaves_the_menu_at_once_and_returns_if_the_start_fails() {
    let shown = |app: &mut App| {
        let view = draw(app);
        ["N001 a", "N002 b", "N003 c"].map(|task| view.contains(task))
    };
    let mut app = loaded(&[&[], &[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
    let first = action(&mut app, Enter).2;
    assert_eq!(shown(&mut app), [false, true, true]);
    assert_eq!(menu_cursor(&app), Some((0, 1)), "the next task slides in");
    let (_, next, second) = action(&mut app, Enter);
    assert!(matches!(next, Action::Start { task, .. } if task.id == "N002-b"));
    app.tasks_listed(1, task_list(&["N004-d"]));
    assert_eq!(app.running_count(), 2, "listing leaves both starts running");
    app.finished(second, Err("no".into()));
    app.finished(first, Ok(Finished::Message("Started N001-a".into())));
    assert_eq!(shown(&mut app), [false, true, true]);

    // From the last row, where the cursor has to back up.
    for (keys, cursor) in [
        (&[][..], (0, 2)),
        (&[Up][..], (0, 0)),
        (&[Right][..], (1, 1)),
    ] {
        press(&mut app, Left);
        press(&mut app, Down);
        press(&mut app, Down);
        let id = action(&mut app, Enter).2;
        assert_eq!(shown(&mut app), [false, true, false]);
        for key in keys {
            press(&mut app, *key);
        }
        app.finished(id, Err("no".into()));
        assert_eq!(shown(&mut app), [false, true, true]);
        assert_eq!(menu_cursor(&app), Some(cursor), "{keys:?}");
    }

    press(&mut app, Left);
    press(&mut app, Up);
    press(&mut app, Up);
    let id = action(&mut app, Enter).2;
    app.finished(id, Err("no".into()));
    assert_eq!(
        shown(&mut app),
        [false, true, true],
        "a tmp lab hides no task"
    );
}

#[test]
fn a_returning_task_does_not_push_the_cursor_off_its_task() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
    let id = action(&mut app, Enter).2;
    press(&mut app, Down);
    app.finished(id, Err("no".into()));
    let (_, Action::Start { task, .. }, _) = action(&mut app, Enter) else {
        panic!("not a start")
    };
    assert_eq!(task.id, "N003-c");
}

#[test]
fn an_open_start_menu_lists_its_tasks_again_without_a_keypress() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "taskania",
        r#"case "$*" in *'--status todo'*) cat todo ;; *) cat planned ;; esac"#,
    );
    let tasks = |todo: &str, planned: &str| {
        fs::write(project.checkout.join("todo"), todo).unwrap();
        fs::write(project.checkout.join("planned"), planned).unwrap();
    };
    tasks("N001-a\n", "");
    let (tx, rx) = mpsc::channel();
    let wake = task_worker(f.scripts.clone(), project.clone(), 0, tx);
    let mut app = App::new(vec![project.clone()]);
    let list = |app: &mut App| {
        wake.try_send(()).unwrap();
        let Update::Tasks(column, list) = rx.recv_timeout(Duration::from_secs(5)).unwrap() else {
            panic!()
        };
        app.tasks_listed(column, list);
    };
    assert!(!app.relist_due(Instant::now() + REFRESH_EVERY));
    let before = Instant::now();
    open_menu(&mut app);
    let opened = Instant::now();
    list(&mut app);
    assert!(draw(&mut app).contains("TODO (1)"));

    tasks("N002-b\n", "N001-a\n");
    assert!(!app.relist_due(before + REFRESH_EVERY - Duration::from_nanos(1)));
    let due = opened + REFRESH_EVERY;
    assert!(app.relist_due(due));
    assert!(!app.relist_due(due), "a yes starts the next wait");
    assert!(app.relist_due(due + REFRESH_EVERY));
    list(&mut app);
    let view = draw(&mut app);
    let positions =
        ["TODO (1)", "N002 b", "PLANNED (1)", "N001 a"].map(|text| view.find(text).unwrap());
    assert!(positions.windows(2).all(|pair| pair[0] < pair[1]), "{view}");
    assert!(matches!(
        action(&mut app, Enter).1,
        Action::Start { task, .. } if task.id == "N001-a" && task.planned
    ));

    press(&mut app, Esc);
    assert!(!app.relist_due(due + Duration::from_secs(60)));
}

#[test]
fn a_due_relist_wakes_every_column_and_never_waits_for_a_busy_one() {
    let mut app = loaded(&[&[], &[]]);
    let (left, left_rx) = mpsc::sync_channel(1);
    let (right, right_rx) = mpsc::sync_channel(1);
    left.try_send(()).unwrap();
    let workers = [left, right];
    open_menu(&mut app);
    // On its own thread, so a blocking send fails the test instead of hanging it.
    let (done, returned) = mpsc::channel();
    std::thread::spawn(move || {
        relist_if_due(&mut app, Instant::now() + REFRESH_EVERY, &workers);
        let _ = done.send(());
    });
    assert!(returned.recv_timeout(Duration::from_secs(5)).is_ok());
    assert_eq!(left_rx.try_iter().count(), 1);
    assert_eq!(right_rx.try_iter().count(), 1);
}

#[test]
fn a_listing_asked_for_during_another_runs_after_it() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "taskania",
        r#"
case "$*" in *'--status planned'*) exit 0 ;; esac
ids=$(cat todo)
if [ "$ids" = N001-a ]; then
    touch entered
    for n in $(seq 250); do [ -f release ] && break; sleep 0.02; done
fi
echo "$ids"
"#,
    );
    let file = |name: &str| project.checkout.join(name);
    fs::write(file("todo"), "N001-a").unwrap();
    let (tx, rx) = mpsc::channel();
    let wake = task_worker(f.scripts.clone(), project.clone(), 0, tx);
    wake.try_send(()).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while !file("entered").exists() {
        assert!(Instant::now() < deadline, "the first listing must start");
        std::thread::sleep(Duration::from_millis(10));
    }
    fs::write(file("todo"), "N002-b").unwrap();
    wake.try_send(()).unwrap();
    assert!(
        rx.recv_timeout(Duration::from_millis(200)).is_err(),
        "the second listing must wait for the first"
    );
    fs::write(file("release"), "").unwrap();
    for id in ["N001-a", "N002-b"] {
        let Update::Tasks(_, list) = rx.recv_timeout(Duration::from_secs(5)).unwrap() else {
            panic!()
        };
        assert_eq!(list.tasks[0].id, id);
    }
}

#[test]
fn the_menu_cursor_follows_its_task_across_listings() {
    let mut app = loaded(&[&[], &[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
    app.tasks_listed(1, task_list(&["N004-d"]));
    press(&mut app, Down);
    for (tasks, cursor, why) in [
        (&["N000-new", "N001-a", "N002-b"][..], 3, "a task above it"),
        (&["N002-b", "N003-c", "N005-e"][..], 1, "none above it"),
        (&["N003-c", "N005-e"][..], 1, "its own gone"),
        (&["N000-new", "N003-c"][..], 2, "the task that took its row"),
        (&["N000-new"][..], 1, "gone from the last row"),
        (&[][..], 0, "no task left"),
        (&["N001-a"][..], 0, "on the tmp lab"),
    ] {
        app.tasks_listed(0, task_list(tasks));
        assert_eq!(menu_cursor(&app), Some((0, cursor)), "{why}");
    }
    app.tasks_listed(1, task_list(&["N006-f", "N004-d"]));
    assert_eq!(menu_cursor(&app), Some((0, 0)), "the other column's list");
}

#[test]
fn the_menu_cursor_follows_its_task_below_a_hidden_one() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    let tasks = ["N001-a", "N002-b", "N003-c"];
    app.tasks_listed(0, task_list(&tasks));
    action(&mut app, Enter);
    app.tasks_listed(0, task_list(&tasks));
    assert_eq!(menu_cursor(&app), Some((0, 1)));
    app.tasks_listed(0, task_list(&["N001-a", "N000-new", "N002-b", "N003-c"]));
    assert_eq!(menu_cursor(&app), Some((0, 2)));
}

#[test]
fn a_task_being_started_stays_hidden_across_listings() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    let tasks = ["N001-a", "N002-b"];
    app.tasks_listed(0, task_list(&tasks));
    let failing = action(&mut app, Enter).2;
    let succeeding = action(&mut app, Enter).2;
    app.finished(succeeding, Ok(Finished::Message("Started".into())));
    app.tasks_listed(0, task_list(&tasks));
    let view = draw(&mut app);
    assert!(
        !view.contains("N001 a") && !view.contains("N002 b"),
        "{view}"
    );
    app.finished(failing, Err("no".into()));
    let view = draw(&mut app);
    assert!(
        view.contains("N001 a") && !view.contains("N002 b"),
        "{view}"
    );
}

#[test]
fn a_failed_listing_keeps_the_last_complete_tasks_and_shows_its_error() {
    let failed = |ids: &[&str]| TaskList {
        error: Some("no tasks repo".into()),
        ..task_list(ids)
    };
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    let mut shown = |list: TaskList| {
        app.tasks_listed(0, list);
        let view = draw(&mut app);
        ["no tasks repo", "N001 a", "N002 b"].map(|text| view.contains(text))
    };
    assert_eq!(shown(failed(&["N001-a"])), [true, true, false]);
    assert_eq!(shown(failed(&["N002-b"])), [true, false, true]);
    assert_eq!(shown(task_list(&["N001-a", "N002-b"])), [false, true, true]);
    assert_eq!(shown(failed(&["N002-b"])), [true, true, true]);
    assert_eq!(shown(failed(&[])), [true, true, true]);
    assert_eq!(shown(task_list(&["N002-b"])), [false, false, true]);
}

#[test]
fn a_listing_error_shows_in_a_scrolled_menu() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    let ids: Vec<_> = (1..=20).map(|n| format!("N{n:03}-task")).collect();
    let ids: Vec<_> = ids.iter().map(String::as_str).collect();
    app.tasks_listed(0, task_list(&ids));
    for _ in 0..12 {
        press(&mut app, Down);
    }
    let mut term = Terminal::new(TestBackend::new(40, 8)).unwrap();
    term.draw(|frame| app.draw(frame)).unwrap();
    app.tasks_listed(
        0,
        TaskList {
            error: Some("no tasks repo".into()),
            ..task_list(&ids)
        },
    );
    term.draw(|frame| app.draw(frame)).unwrap();
    let buffer = term.backend().buffer();
    let view: String = buffer.content().iter().map(|cell| cell.symbol()).collect();
    assert!(view.contains("no tasks repo"), "{view}");
    assert!(view.contains("N013 task"), "{view}");
}

#[test]
fn an_idle_start_menu_closes_and_a_key_restarts_the_wait() {
    let mut app = loaded(&[&[]]);
    let before = Instant::now();
    open_menu(&mut app);
    app.tick(before + IDLE_TIMEOUT - Duration::from_secs(1));
    assert!(menu_cursor(&app).is_some());
    std::thread::sleep(Duration::from_millis(20));
    let opened = Instant::now();
    std::thread::sleep(Duration::from_millis(20));
    press(&mut app, Down);
    app.tick(opened + IDLE_TIMEOUT);
    assert!(menu_cursor(&app).is_some());
    app.tick(Instant::now() + IDLE_TIMEOUT);
    assert!(matches!(app.mode, Mode::Labs));
}

#[test]
fn an_idle_cursor_hides_and_a_key_restarts_the_wait() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
    let before = Instant::now();
    press(&mut app, Down);
    app.tick(before + IDLE_TIMEOUT - Duration::from_secs(1));
    assert_eq!(app.cursor, Some((0, 0)));
    assert_bar(&mut app, "g go");
    std::thread::sleep(Duration::from_millis(20));
    let shown = Instant::now();
    std::thread::sleep(Duration::from_millis(20));
    press(&mut app, Down);
    app.tick(shown + IDLE_TIMEOUT);
    assert_eq!(app.cursor, Some((0, 1)));
    app.tick(Instant::now() + IDLE_TIMEOUT);
    assert_eq!(app.cursor, None);
    let fresh = bar(&mut loaded(&[&[("drop", "a"), ("drop", "b")]]));
    assert_eq!(bar(&mut app), fresh);
}

#[test]
fn an_idle_start_menu_takes_the_cursor_with_it() {
    let mut app = loaded(&[&[("drop", "a")]]);
    press(&mut app, Down);
    open_menu(&mut app);
    app.tick(Instant::now() + IDLE_TIMEOUT);
    assert!(matches!(app.mode, Mode::Labs));
    assert_eq!(app.cursor, None);
}

#[test]
fn the_cursor_outlives_a_long_view() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    let view = action(&mut app, Enter).2;
    let closed = Instant::now() + 5 * IDLE_TIMEOUT;
    app.tick(closed);
    app.finished(view, Ok(Finished::Message(String::new())));
    app.tick(closed + IDLE_TIMEOUT - Duration::from_secs(1));
    assert_eq!(app.cursor, Some((0, 1)));
    app.tick(closed + IDLE_TIMEOUT);
    assert_eq!(app.cursor, None);
}

#[test]
fn a_cursor_hidden_during_a_listing_error_stays_hidden() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
    press(&mut app, Down);
    press(&mut app, Down);
    app.refreshed(0, Err("timed out".into()));
    app.tick(Instant::now() + IDLE_TIMEOUT);
    app.refreshed(0, listing(&[("drop", "a"), ("drop", "b")]));
    assert_eq!(app.cursor, None);
    app.refreshed(0, Err("timed out".into()));
    press(&mut app, Right);
    app.refreshed(0, listing(&[("drop", "a"), ("drop", "b")]));
    assert_eq!(app.cursor, Some((0, 0)), "shown on a, not the hidden b");
}

fn bar(app: &mut App) -> String {
    draw(app).lines().last().unwrap().trim_end().to_owned()
}

fn refuse(app: &mut App, id: ActionId, lab: &str, reason: &str) {
    app.finished(
        id,
        Ok(Finished::Force {
            lab: lab.into(),
            reason: reason.into(),
        }),
    );
}

#[test]
fn two_task_starts_reach_the_script_before_either_finishes() {
    let f = Fixture::new();
    let project = f.project("left");
    fs::write(project.checkout.join("backend"), "host").unwrap();
    f.script(
        "lab-start.sh",
        r#"
touch "$2-entered"
for n in $(seq 100); do
    if [ -f release ]; then echo "Started $2"; exit 0; fi
    sleep 0.02
done
exit 2
"#,
    );
    let mut app = App::new(vec![project.clone()]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b"]));
    let (tx, rx) = mpsc::channel();
    for _ in 0..2 {
        let (_, start, id) = action(&mut app, Enter);
        start_action(f.scripts.clone(), project.clone(), id, start, tx.clone());
    }
    let deadline = Instant::now() + Duration::from_secs(2);
    while !["N001-a-entered", "N002-b-entered"]
        .iter()
        .all(|marker| project.checkout.join(marker).exists())
    {
        assert!(
            Instant::now() < deadline,
            "both starts must reach the script"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(matches!(rx.try_recv(), Err(mpsc::TryRecvError::Empty)));
    fs::write(project.checkout.join("release"), "").unwrap();
    let mut results = Vec::new();
    finish(&app, &rx, |line| results.push(line.to_owned()));
    assert_eq!(results[0], "Starting N002-b… (finishing before exit)");
    results[1..].sort();
    assert_eq!(results[1..], ["Started N001-a", "Started N002-b"]);
}

#[test]
fn plan_and_tmp_actions_overlap_and_the_menu_clears_an_idle_message() {
    let mut app = loaded(&[&[("drop", "a")]]);
    app.report_failure("old message".into());
    open_menu(&mut app);
    assert_eq!(bar(&mut app), "widget (⏎ start, p plan, esc)");
    app.tasks_listed(0, task_list(&["N001-a", "N002-b"]));
    assert!(matches!(
        action(&mut app, Enter).1,
        Action::Start { plan: false, .. }
    ));
    assert!(matches!(
        action(&mut app, Char('p')).1,
        Action::Start { plan: true, task } if task.id == "N002-b"
    ));
    assert!(matches!(action(&mut app, Enter).1, Action::New));
    assert!(matches!(action(&mut app, Enter).1, Action::New));
    assert_eq!(app.running_count(), 4);
    press(&mut app, Esc);
    press(&mut app, Down);
    assert_eq!(drops(&mut app), "a");
}

#[test]
fn a_reopened_menu_hides_running_starts_by_column_and_exact_stem() {
    let mut app = loaded(&[&[], &[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
    press(&mut app, Down);
    let id = action(&mut app, Enter).2;
    press(&mut app, Esc);
    open_menu(&mut app);
    app.tasks_listed(
        0,
        task_list(&["N001-a", "N002-b", "N002-renamed", "N003-c"]),
    );
    app.tasks_listed(1, task_list(&["N002-b"]));
    let view = draw(&mut app);
    assert_eq!(view.matches("N002 b").count(), 1);
    assert!(view.contains("N002 renamed"));
    press(&mut app, Down);
    app.finished(id, Err("start failed".into()));
    assert_eq!(menu_cursor(&app), Some((0, 3)));
    let view = draw(&mut app);
    let positions =
        ["N001 a", "N002 b", "N002 renamed", "N003 c"].map(|task| view.find(task).unwrap());
    assert!(positions.windows(2).all(|pair| pair[0] < pair[1]));

    press(&mut app, Up);
    let old = action(&mut app, Enter).2;
    press(&mut app, Esc);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-renamed", "N003-c"]));
    app.finished(old, Err("start failed".into()));
    assert!(!draw(&mut app).contains("N002 b"));
}

#[test]
fn a_start_that_succeeds_as_a_reopened_menu_loads_stays_hidden_until_close() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a"]));
    let id = action(&mut app, Enter).2;
    press(&mut app, Esc);
    open_menu(&mut app);
    app.finished(id, Ok(Finished::Message("Started N001-a".into())));
    app.tasks_listed(0, task_list(&["N001-a"]));
    assert!(!draw(&mut app).contains("N001 a"));
    press(&mut app, Esc);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a"]));
    assert!(draw(&mut app).contains("N001 a"));
}

#[test]
fn failed_starts_restore_list_order_and_only_the_latest_start_key_can_reselect() {
    for reverse in [false, true] {
        for follow_up_key in [false, true] {
            let mut app = loaded(&[&[]]);
            open_menu(&mut app);
            app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c"]));
            let a = action(&mut app, Enter).2;
            let b = action(&mut app, Enter).2;
            if follow_up_key {
                press(&mut app, Char('x'));
            }
            let order = if reverse { [b, a] } else { [a, b] };
            app.finished(order[0], Err("first failure".into()));
            let expected = if reverse && !follow_up_key { 1 } else { 2 };
            assert_eq!(menu_cursor(&app), Some((0, expected)));
            app.finished(order[1], Err("second failure".into()));
            assert_eq!(
                menu_cursor(&app),
                Some((0, if follow_up_key { 3 } else { 2 }))
            );
            let view = draw(&mut app);
            let positions = ["N001 a", "N002 b", "N003 c"].map(|task| view.find(task).unwrap());
            assert!(positions.windows(2).all(|pair| pair[0] < pair[1]));
        }
    }
}

#[test]
fn the_latest_action_message_counts_other_actions_and_keeps_failures_visible() {
    let mut app = loaded(&[&[]]);
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b", "N003-c", "N004-d"]));
    let a = action(&mut app, Enter).2;
    assert_eq!(bar(&mut app), "widget Starting N001-a…");
    let b = action(&mut app, Enter).2;
    let c = action(&mut app, Enter).2;
    assert_eq!(bar(&mut app), "widget Starting N003-c… · 2 more running");

    app.finished(a, Ok(Finished::Message("Started A".into())));
    assert_eq!(bar(&mut app), "widget Started A · 2 more running");
    app.finished(b, Err("B failed".into()));
    assert_eq!(bar(&mut app), "widget B failed · 1 more running");
    let d = action(&mut app, Enter).2;
    assert_eq!(bar(&mut app), "widget Starting N004-d… · 1 more running");
    app.finished(c, Err("C failed".into()));
    assert_eq!(bar(&mut app), "widget C failed · 1 more running");
    let (_, start, e) = action(&mut app, Enter);
    assert!(matches!(start, Action::Start { task, .. } if task.id == "N002-b"));
    app.finished(e, Err("another failure".into()));
    assert_eq!(bar(&mut app), "widget another failure · 1 more running");
    app.finished(d, Ok(Finished::Message("Started D".into())));
    assert_eq!(bar(&mut app), "widget another failure");
}

#[test]
fn force_prompts_are_answered_in_order_and_leave_the_menu_live() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b"), ("drop", "c")]]);
    press(&mut app, Down);
    let [a, b, c] = [(); 3].map(|()| action(&mut app, Char('d')).2);
    refuse(&mut app, b, "b", "b is dirty");
    assert_eq!(bar(&mut app), "widget force? y/n  b is dirty");
    assert!(press(&mut app, Char('y')).is_some_and(|effect| matches!(
        effect,
        Effect::Run(0, Action::Drop { lab, force: true }, _) if lab == "b"
    )));
    assert!(press(&mut app, Char('d')).is_none(), "b is hidden again");
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&["N001-a", "N002-b"]));
    refuse(&mut app, c, "c", "c has changes");
    refuse(&mut app, a, "a", "a has changes");
    assert_eq!(bar(&mut app), "widget force? y/n  c has changes");
    press(&mut app, Down);
    assert_eq!(menu_cursor(&app), Some((0, 2)));
    let (_, start, started) = action(&mut app, Enter);
    assert!(matches!(start, Action::Start { task, .. } if task.id == "N002-b"));
    let (_, force, forced) = action(&mut app, Char('y'));
    assert!(matches!(force, Action::Drop { lab, force: true } if lab == "c"));
    assert_eq!(bar(&mut app), "widget force? y/n  a has changes");
    assert!(press(&mut app, Char('n')).is_none());
    assert_eq!(menu_cursor(&app), Some((0, 1)));
    assert!(press(&mut app, Char('n')).is_none());
    assert!(press(&mut app, Char('y')).is_none());
    app.finished(started, Err("start failed".into()));
    app.finished(forced, Ok(Finished::Message("Dropped c".into())));
    assert_eq!(bar(&mut app), "widget start failed · 1 more running");
}

#[test]
fn a_prompt_blocks_only_its_drop_and_two_escapes_have_two_jobs() {
    for menu in [false, true] {
        let mut app = loaded(&[&[("drop", "a")]]);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        refuse(&mut app, id, "a", "a is dirty");
        assert!(press(&mut app, Char('d')).is_none());
        assert_eq!(bar(&mut app), "widget force? y/n  a is dirty");
        if menu {
            open_menu(&mut app);
        }
        press(&mut app, Esc);
        assert!(menu_cursor(&app).is_some() == menu);
        assert_eq!(app.cursor, Some((0, 0)));
        assert!(!bar(&mut app).contains("force?"));
        press(&mut app, Esc);
        assert!(matches!(app.mode, Mode::Labs));
        assert_eq!(app.cursor, menu.then_some((0, 0)));
        if menu {
            assert_eq!(drops(&mut app), "a");
        }
    }
}

#[test]
fn a_declined_prompt_leaves_the_line_to_what_still_runs() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b"), ("drop", "c")]]);
    press(&mut app, Down);
    let ids = [(); 3].map(|()| action(&mut app, Char('d')).2);
    refuse(&mut app, ids[0], "a", "a is dirty");
    press(&mut app, Char('n'));
    assert_eq!(bar(&mut app), "widget Dropping c… · 1 more running");
    refuse(&mut app, ids[2], "c", "c is dirty");
    press(&mut app, Char('n'));
    assert_eq!(bar(&mut app), "widget Dropping b…");
    refuse(&mut app, ids[1], "b", "b is dirty");
    press(&mut app, Char('n'));
    assert_eq!(app.message(), "");
}

#[test]
fn a_failure_behind_a_prompt_shows_once_the_prompt_is_gone() {
    let prompted = |failure_first: bool| {
        let mut app = loaded(&[&[("drop", "a"), ("drop", "b")]]);
        press(&mut app, Down);
        let [a, b] = [(); 2].map(|()| action(&mut app, Char('d')).2);
        if failure_first {
            app.finished(b, Err("b failed".into()));
        }
        refuse(&mut app, a, "a", "a is dirty");
        if !failure_first {
            app.finished(b, Err("b failed".into()));
        }
        assert_eq!(bar(&mut app), "widget force? y/n  a is dirty");
        app
    };
    for failure_first in [false, true] {
        let mut app = prompted(failure_first);
        press(&mut app, Char('n'));
        assert_eq!(bar(&mut app), "widget b failed");
    }

    let mut app = prompted(false);
    app.refreshed(0, listing(&[("drop", "b")]));
    assert_eq!(bar(&mut app), "widget b failed");

    let mut app = prompted(false);
    open_menu(&mut app);
    press(&mut app, Char('n'));
    assert_eq!(bar(&mut app), "widget b failed");
}

#[test]
fn a_prompt_concerns_only_the_lab_of_its_own_column() {
    let mut app = loaded(&[&[("drop", "a")], &[("drop", "a")]]);
    press(&mut app, Right);
    let id = action(&mut app, Char('d')).2;
    refuse(&mut app, id, "a", "right a is dirty");
    press(&mut app, Left);
    assert_eq!(drops(&mut app), "a");
    app.refreshed(0, listing(&[]));
    assert!(bar(&mut app).contains("force? y/n  right a is dirty"));
}

#[test]
fn refresh_withdraws_missing_prompts_in_its_column_only_after_a_complete_listing() {
    let mut app = loaded(&[&[("drop", "a"), ("drop", "b")], &[("drop", "a")]]);
    press(&mut app, Down);
    let a = action(&mut app, Char('d')).2;
    press(&mut app, Down);
    let b = action(&mut app, Char('d')).2;
    press(&mut app, Right);
    let right = action(&mut app, Char('d')).2;
    refuse(&mut app, right, "a", "right a is dirty");
    refuse(&mut app, b, "b", "left b is dirty");
    refuse(&mut app, a, "a", "left a is dirty");

    app.refreshed(0, Err("list failed".into()));
    for backend in ["docker", "coder"] {
        app.refreshed(0, listing(&[("broken", backend)]));
    }
    press(&mut app, Char('n'));
    assert!(bar(&mut app).contains("force? y/n  left b is dirty"));
    app.refreshed(0, listing(&[("drop", "b")]));
    assert_eq!(app.message(), "a is gone");
    assert!(bar(&mut app).contains("force? y/n  left b is dirty"));
    press(&mut app, Char('n'));
    assert!(bar(&mut app).contains("a is gone"));
    assert!(press(&mut app, Char('y')).is_none());
}

#[test]
fn quitting_reports_each_result_without_answering_a_pending_prompt() {
    let f = Fixture::new();
    let project = f.project("left");
    f.script(
        "lab-drop.sh",
        "printf '%s\\n' \"$*\" >>drops; echo \"$1 refused\" >&2; exit 1",
    );
    let mut app = App::new(vec![project.clone()]);
    app.refreshed(0, listing(&[("drop", "a"), ("drop", "b")]));
    open_menu(&mut app);
    app.tasks_listed(0, task_list(&[]));
    let tmp = action(&mut app, Enter).2;
    press(&mut app, Esc);
    press(&mut app, Down);
    let a = action(&mut app, Char('d'));
    complete(&f, &mut app, a);
    assert_eq!(app.message(), "Creating tmp lab…", "not the prompt's text");
    press(&mut app, Down);
    let (_, drop, b) = action(&mut app, Char('d'));
    assert_eq!(bar(&mut app), "left force? y/n  a refused");
    assert!(matches!(press(&mut app, Char('q')), Some(Effect::Quit)));

    let (tx, rx) = mpsc::channel();
    tx.send(Update::Tasks(0, task_list(&[]))).unwrap();
    tx.send(Update::Action(tmp, Err("tmp failed".into())))
        .unwrap();
    start_action(f.scripts.clone(), project.clone(), b, drop, tx);
    let mut lines = Vec::new();
    finish(&app, &rx, |line| lines.push(line.to_owned()));
    assert_eq!(
        lines,
        [
            "Dropping b… (finishing before exit)",
            "tmp failed",
            "b refused"
        ]
    );
    assert_eq!(
        fs::read_to_string(project.checkout.join("drops")).unwrap(),
        "a\nb\n"
    );
}

const DROPS: [(&str, &str); 3] = [
    ("drop", "hlab-001"),
    ("drop", "hlab-002"),
    ("drop", "hlab-003"),
];

/// The numbers of the labs drawn in a column, top to bottom.
fn shown(app: &mut App, column: usize) -> Vec<String> {
    let width = 100 / app.columns.len();
    draw(app)
        .lines()
        .filter_map(|line| {
            let cell: String = line.chars().skip(column * width).take(width).collect();
            let number = cell.trim().strip_prefix("00")?.chars().next()?;
            Some(number.to_string())
        })
        .collect()
}

fn dropped() -> Result<Finished, String> {
    Ok(Finished::Message("Dropped".into()))
}

/// Ends a drop the two ways that bring its row back.
fn come_back(app: &mut App, id: ActionId, lab: &str, refused: bool) {
    if refused {
        refuse(app, id, lab, "dirty");
    } else {
        app.finished(id, Err("no".into()));
    }
}

#[test]
fn a_dropped_lab_leaves_its_column_at_once_and_returns_if_the_drop_fails() {
    for refused in [false, true] {
        let mut app = loaded(&[&DROPS, &DROPS]);
        press(&mut app, Down);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        assert_eq!(shown(&mut app, 0), ["1", "3"]);
        assert_eq!(shown(&mut app, 1), ["1", "2", "3"]);
        let view = draw(&mut app);
        assert!(view.contains("DROP (2)") && view.contains("DROP (3)"));

        app.refreshed(0, listing(&DROPS));
        app.refreshed(0, listing(&DROPS));
        assert_eq!(shown(&mut app, 0), ["1", "3"], "still running");

        come_back(&mut app, id, "hlab-002", refused);
        assert_eq!(shown(&mut app, 0), ["1", "2", "3"]);
        assert_bar(&mut app, if refused { "force? y/n  dirty" } else { "no" });
    }
}

#[test]
fn a_forced_drop_hides_the_row_again_and_a_declined_one_leaves_it() {
    for key in [Char('y'), Char('n'), Esc] {
        let mut app = loaded(&[&DROPS]);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        refuse(&mut app, id, "hlab-001", "dirty");
        let effect = press(&mut app, key);
        if key == Char('y') {
            assert!(matches!(
                effect,
                Some(Effect::Run(0, Action::Drop { lab, force: true }, _)) if lab == "hlab-001"
            ));
            assert_eq!(shown(&mut app, 0), ["2", "3"]);
        } else {
            assert!(effect.is_none());
            assert_eq!(shown(&mut app, 0), ["1", "2", "3"]);
        }
    }
}

#[test]
fn repeated_drops_empty_the_lane_then_reach_the_row_before_it() {
    let mut app = loaded(&[&[
        ("turn", "t"),
        ("working", "w"),
        ("drop", "a"),
        ("drop", "b"),
        ("drop", "c"),
    ]]);
    for _ in 0..3 {
        press(&mut app, Down);
    }
    assert_eq!([(); 3].map(|()| drops(&mut app)), ["a", "b", "c"]);
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!([(); 2].map(|()| drops(&mut app)), ["w", "t"]);
    assert_eq!(app.cursor, Some((0, 0)));
    assert!(press(&mut app, Char('d')).is_none());

    let mut app = loaded(&[&[("drop", "a"), ("broken", "docker")]]);
    press(&mut app, Down);
    assert_eq!(drops(&mut app), "a");
    assert!(press(&mut app, Char('d')).is_none(), "docker slid in");
}

#[test]
fn a_forced_drop_elsewhere_in_the_list_keeps_the_cursor_on_its_lab() {
    for (lab, row, index) in [("hlab-001", 0, 0), ("hlab-003", 2, 1)] {
        let mut app = loaded(&[&DROPS]);
        for _ in 0..=row {
            press(&mut app, Down);
        }
        let id = action(&mut app, Char('d')).2;
        refuse(&mut app, id, lab, "dirty");
        press(&mut app, if row == 0 { Down } else { Up });
        action(&mut app, Char('y'));
        assert_eq!(app.cursor, Some((0, index)));
        assert_eq!(drops(&mut app), "hlab-002");
    }
}

#[test]
fn a_returning_lab_takes_the_cursor_only_if_no_key_came_since_its_drop() {
    for refused in [false, true] {
        for (key, expected) in [
            (None, "hlab-001"),
            (Some(Char('x')), "hlab-002"),
            (Some(Down), "hlab-003"),
        ] {
            let mut app = loaded(&[&DROPS]);
            press(&mut app, Down);
            let id = action(&mut app, Char('d')).2;
            if let Some(key) = key {
                press(&mut app, key);
            }
            come_back(&mut app, id, "hlab-001", refused);
            assert!(
                matches!(press(&mut app, Char('g')), Some(Effect::GoTo(0, lab)) if lab == expected),
                "{key:?}"
            );
        }
    }

    // `y` counts as the key of the drop it forces, wherever the cursor is.
    let mut app = loaded(&[&DROPS]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    refuse(&mut app, id, "hlab-001", "dirty");
    press(&mut app, Down);
    let forced = action(&mut app, Char('y')).2;
    app.finished(forced, Err("no".into()));
    assert_eq!(app.cursor, Some((0, 0)));

    // Below the cursor, a row pushes nothing.
    let mut app = loaded(&[&DROPS]);
    press(&mut app, Down);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    press(&mut app, Up);
    app.finished(id, Err("no".into()));
    assert_eq!(app.cursor, Some((0, 0)));
}

#[test]
fn a_forced_drop_failing_out_of_the_cursors_sight_never_moves_it() {
    for (keys, cursor) in [
        (&[Right, Down][..], Some((1, 1))),
        (&[Esc][..], None),
        (&[Down, Char('s')][..], Some((0, 1))),
    ] {
        let mut app = loaded(&[&DROPS, &DROPS]);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        for key in keys {
            press(&mut app, *key);
        }
        refuse(&mut app, id, "hlab-001", "dirty");
        // The row came back above the cursor's lab.
        let before = if keys.contains(&Char('s')) {
            Some((0, 2))
        } else {
            cursor
        };
        assert_eq!(app.cursor, before, "{keys:?}");
        let forced = action(&mut app, Char('y')).2;
        assert_eq!(app.cursor, cursor, "{keys:?}");
        app.finished(forced, Err("no".into()));
        assert_eq!(app.cursor, before, "{keys:?}");
    }
}

#[test]
fn a_lab_returning_to_an_emptied_column_takes_the_cursor() {
    let mut app = loaded(&[&DROPS[..1]]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    assert!(shown(&mut app, 0).is_empty());
    press(&mut app, Char('x'));
    app.finished(id, Err("no".into()));
    assert_eq!(app.cursor, Some((0, 0)));
    assert_eq!(drops(&mut app), "hlab-001");
}

#[test]
fn a_dropped_lab_stays_hidden_until_the_second_listing_after_its_drop() {
    let mut app = loaded(&[&DROPS]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    app.finished(id, dropped());
    assert_eq!(shown(&mut app, 0), ["2", "3"]);
    app.refreshed(0, Err("timed out".into()));
    app.refreshed(0, listing(&DROPS));
    assert_eq!(shown(&mut app, 0), ["2", "3"], "an error says nothing");
    app.refreshed(0, listing(&DROPS));
    assert_eq!(shown(&mut app, 0), ["1", "2", "3"]);
    assert_eq!(app.cursor, Some((0, 1)), "still on hlab-002");

    let id = action(&mut app, Char('d')).2;
    app.finished(id, dropped());
    app.refreshed(0, listing(&[DROPS[0], DROPS[2]]));
    app.refreshed(0, listing(&DROPS));
    assert_eq!(shown(&mut app, 0), ["1", "2", "3"], "a reused name");
}

#[test]
fn a_dropped_lab_expires_in_a_column_the_cursor_left() {
    for key in [Right, Esc] {
        let mut app = loaded(&[&DROPS, &DROPS]);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        app.finished(id, dropped());
        press(&mut app, key);
        app.refreshed(0, listing(&DROPS));
        assert_eq!(shown(&mut app, 0), ["2", "3"]);
        app.refreshed(0, listing(&DROPS));
        assert_eq!(shown(&mut app, 0), ["1", "2", "3"]);
    }
}

#[test]
fn a_refresh_keeps_the_cursor_on_its_lab_beside_a_hidden_one() {
    let mut app = loaded(&[&DROPS]);
    press(&mut app, Down);
    action(&mut app, Char('d'));
    app.refreshed(0, listing(&[DROPS[2], DROPS[0], DROPS[1]]));
    assert_eq!(app.cursor, Some((0, 1)));
    assert_eq!(drops(&mut app), "hlab-002");
}

#[test]
fn a_lab_returning_behind_a_failed_listing_is_found_by_the_next_one() {
    for (key, expected) in [(None, "hlab-001"), (Some(Char('x')), "hlab-002")] {
        let mut app = loaded(&[&DROPS]);
        press(&mut app, Down);
        let id = action(&mut app, Char('d')).2;
        if let Some(key) = key {
            press(&mut app, key);
        }
        app.refreshed(0, Err("timed out".into()));
        app.finished(id, Err("no".into()));
        app.refreshed(0, listing(&DROPS));
        assert_eq!(drops(&mut app), expected);
    }
}

#[test]
fn a_refused_drop_during_a_listing_error_follows_the_lab_into_working() {
    let mut app = loaded(&[&[("turn", "b"), ("turn", "a")]]);
    press(&mut app, Down);
    let id = action(&mut app, Char('d')).2;
    app.refreshed(0, Err("timed out".into()));
    refuse(&mut app, id, "b", "b is dirty");
    app.refreshed(0, listing(&[("turn", "a"), ("working", "b")]));
    assert_eq!(app.cursor, Some((0, 1)));
}
