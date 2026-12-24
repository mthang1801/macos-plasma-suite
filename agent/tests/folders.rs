//! `dock …` against `trash_helper.py`.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use common::TempDir;
use common::helpers::{Did, Home, golden};
use common::session::{Bus, command};
use serde_json::{Value, json};
use zbus::Connection;
use zbus::fdo;

const SCRIPT: &str = "trash_helper.py";
const OPENERS: [&str; 5] = ["kioclient", "kioclient6", "dolphin", "gio", "xdg-open"];

/// The process id of a program that was started differs each time.
fn without_pid(mut did: Did) -> Did {
    if did.answer["openedInExisting"] == false && did.answer["pid"] != 0 {
        assert!(did.answer["pid"].as_u64().is_some_and(|pid| pid > 1));
        did.answer["pid"] = "some".into();
    }
    did
}

/// The same answer, exit code and started program.
fn same(home: &Home, python: &[&str], agent: &[&str]) -> Did {
    let python = without_pid(home.python(SCRIPT, python));
    let agent = without_pid(home.agent(&[&["dock"], agent].concat()));
    assert_eq!(agent, python);
    assert_eq!(agent.code, Some(0));
    agent
}

fn says(home: &Home, tool: &str, text: &str) {
    home.program(tool, &format!("#!/bin/sh\nprintf '%s\\n' '{text}'\n"));
}

#[test]
fn status() {
    let mut home = Home::new();
    assert_eq!(home.agent(&["dock", "status"]).answer, golden("status"));
    same(&home, &["status"], &["status"]);
    home.env
        .insert("XDG_DATA_HOME", format!("{}/none", home.root()));
    assert_eq!(same(&home, &[], &["status"]).answer["empty"], true);
}

#[test]
fn default_launchers() {
    let mut home = Home::new();
    let arguments = (["--default-launchers"], ["default-launchers"]);
    same(&home, &arguments.0, &arguments.1);
    home.file("home/.local/share/applications/systemsettings.desktop", "");
    home.file("data/applications/org.mozilla.firefox.desktop", "");
    home.env
        .insert("XDG_DATA_HOME", format!(" {}/data ", home.root()));
    let found = same(&home, &arguments.0, &arguments.1).answer["launchers"].to_string();
    assert!(found.contains("systemsettings") && found.contains("firefox"));
}

#[test]
fn user_folders() {
    let home = Home::new();
    home.recorders(&["kioclient"]);
    let folder = |name: &str| -> Value {
        let python = ["--open-folder", name];
        same(&home, &python, &["open-folder", name]).answer["path"].clone()
    };
    let path = |name: &str| Value::from(format!("{}/{name}", home.root()));
    for name in ["downloads", "documents"] {
        let _ = fs::remove_dir_all(home.path("home").join(name));
    }
    for name in ["Downloads", "Documents"] {
        let _ = fs::remove_dir_all(home.path("home").join(name));
    }
    assert_eq!(folder("home"), path("home"));
    assert_eq!(folder("downloads"), path("home"));
    fs::create_dir(home.path("home/Downloads")).unwrap();
    fs::create_dir(home.path("home/Documents")).unwrap();
    assert_eq!(folder("downloads"), path("home/Downloads"));
    assert_eq!(folder("documents"), path("home/Documents"));
    // The user's own folder, only if it is there.
    fs::create_dir(home.path("Tải về #1")).unwrap();
    says(
        &home,
        "xdg-user-dir",
        &format!("{}/Tải về #1/", home.root()),
    );
    assert_eq!(folder("downloads"), path("Tải về #1"));
    says(&home, "xdg-user-dir", "/nonexistent");
    assert_eq!(folder("downloads"), path("home/Downloads"));
    says(&home, "xdg-user-dir", "");
    assert_eq!(folder("documents"), path("home/Documents"));
    home.program("xdg-user-dir", "#!/bin/sh\necho /\nexit 1\n");
    assert_eq!(folder("documents"), path("home/Documents"));
}

#[test]
fn a_tool_that_hangs_is_left_after_2_s() {
    let home = Home::new();
    home.recorders(&["kioclient"]);
    home.program("xdg-mime", "#!/bin/sh\n/usr/bin/sleep 30\n");
    let start = Instant::now();
    let did = home.agent(&["dock", "open"]);
    let took = start.elapsed();
    assert!(
        took >= Duration::from_secs(2) && took < Duration::from_secs(5),
        "{took:?}"
    );
    assert_eq!(did.answer["ok"], true);
    assert_eq!(did.started.unwrap(), ["kioclient", "exec", "trash:/"]);
}

#[test]
fn falls_through_the_programs() {
    let home = Home::new();
    home.recorders(&OPENERS);
    for program in OPENERS {
        let did = same(&home, &["--open"], &["open"]);
        assert_eq!(did.started.unwrap()[0], program);
        same(&home, &["--open-folder", "home"], &["open-folder", "home"]);
        fs::remove_file(home.path("bin").join(program)).unwrap();
    }
    assert_eq!(same(&home, &["--open"], &["open"]).answer["ok"], false);
}

#[test]
fn uses_another_file_manager() {
    let home = Home::new();
    home.recorders(&OPENERS);
    for desktop in [
        "org.gnome.Nautilus.desktop",
        "odd",
        "org.kde.dolphin.desktop",
    ] {
        says(&home, "xdg-mime", desktop);
        // This one only matters for Dolphin.
        home.file(
            "home/.config/dolphinrc",
            "[General]\nOpenExternallyCalledFolderInNewTab=false\n",
        );
        let did = same(&home, &["--open"], &["open"]);
        let dolphin = desktop == "org.kde.dolphin.desktop";
        let program = if dolphin { "dolphin" } else { "kioclient" };
        assert_eq!(did.started.unwrap()[0], program, "{desktop}");
        assert_eq!(did.answer["appId"], desktop.trim_end_matches(".desktop"));
    }
    home.program(
        "xdg-mime",
        "#!/bin/sh\necho org.gnome.Nautilus.desktop\nexit 1\n",
    );
    assert_eq!(
        same(&home, &["--open"], &["open"]).answer["appId"],
        "org.kde.dolphin"
    );
}

#[test]
fn starts_a_new_window_when_tabs_are_off() {
    let mut home = Home::new();
    home.recorders(&OPENERS);
    fs::create_dir_all(home.path("home/Tải về #1 ~a+b")).unwrap();
    says(
        &home,
        "xdg-user-dir",
        &format!("{}/home/Tải về #1 ~a+b", home.root()),
    );
    let off = "OpenExternallyCalledFolderInNewTab";
    for (settings, tabs) in [
        (format!("[General]\n{off}=false\n"), false),
        (
            format!("# x\n; y\n\n [ General ] \n {off}[$i] = No \n"),
            false,
        ),
        (
            format!("[Other]\n{off}=false\n[General]\nx\n{off}=0\n{off}=true\n"),
            false,
        ),
        (format!("[General]\n{off}=true\n"), true),
        (format!("[Other]\n{off}=false\n"), true),
        (format!("{off}=false\n"), true),
        (format!("[General][$i]\n{off}=false\n"), true),
        (String::new(), true),
    ] {
        home.file("home/.config/dolphinrc", &settings);
        let did = same(
            &home,
            &["--open-folder", "downloads"],
            &["open-folder", "downloads"],
        );
        let program = if tabs { "kioclient" } else { "dolphin" };
        assert_eq!(did.started.unwrap()[0], program, "{settings}");
        same(&home, &["--open"], &["open"]);
    }
    home.file("config/dolphinrc", &format!("[General]\n{off}=false\n"));
    home.env
        .insert("XDG_CONFIG_HOME", format!("{}/config", home.root()));
    let did = same(&home, &["--open"], &["open"]);
    assert_eq!(did.started.unwrap(), ["dolphin", "--new-window", "trash:/"]);
    // Without Dolphin the others open it.
    fs::remove_file(home.path("bin/dolphin")).unwrap();
    let did = same(&home, &["--open"], &["open"]);
    assert_eq!(did.started.unwrap()[0], "kioclient");
}

/// A tool that leaves a child behind has emptied the trash all the same. No
/// second one may run: it would delete what has been thrown away since.
#[test]
fn empties_the_trash_only_once() {
    let home = Home::new();
    let files = "home/.local/share/Trash/files";
    let script = |does: &str| {
        let log = "root=${0%/bin/*}\necho \"${0##*/}\" >> \"$root/log\"";
        format!("#!/bin/sh\n{log}\n{does}\n")
    };
    home.program("kioclient", &script("/usr/bin/sleep 12 &"));
    home.program(
        "gio",
        &script(&format!("/usr/bin/rm -rf \"$root/{files}\"")),
    );
    home.file(&format!("{files}/one"), "");
    // Without the pipe of the test, which the child would hold, too.
    let start = Instant::now();
    let status = command(env!("CARGO_BIN_EXE_macosglass-agent"))
        .args(["dock", "empty"])
        .env_clear()
        .envs(&home.env)
        .stdout(Stdio::null())
        .status()
        .unwrap();
    assert!(start.elapsed() < Duration::from_secs(4), "it waited");
    assert!(status.success());
    let log = fs::read_to_string(home.path("log")).unwrap();
    assert_eq!(log, "kioclient\n");
    assert!(home.path(&format!("{files}/one")).exists());
}

#[test]
fn empties_the_trash() {
    let home = Home::new();
    let files = "home/.local/share/Trash/files";
    let tool = |name: &str, does: &str| {
        let script = "root=${0%/bin/*}\nprintf '%s\\n' \"${0##*/} $*\" >> \"$root/log\"\n";
        home.program(name, &format!("#!/bin/sh\n{script}{does}\n"));
    };
    let both = || -> (Value, String) {
        let empty = |agent: bool| {
            home.file(&format!("{files}/one"), "");
            let _ = fs::remove_file(home.path("log"));
            let did = if agent {
                home.agent(&["dock", "empty"])
            } else {
                home.python(SCRIPT, &["--empty"])
            };
            (
                did,
                fs::read_to_string(home.path("log")).unwrap_or_default(),
            )
        };
        let (agent, python) = (empty(true), empty(false));
        assert_eq!(agent, python);
        (agent.0.answer, agent.1)
    };
    let empties = format!("/usr/bin/rm -rf \"$root/{files}\"");
    // Without a program the answer is no, unless it is empty.
    assert_eq!(both().0["ok"], false);
    tool("gio", &empties);
    let (answer, log) = both();
    assert_eq!(
        answer,
        json!({"action": "empty", "ok": true, "count": 0, "empty": true})
    );
    assert_eq!(log, "gio trash --empty\n");
    tool("kioclient6", "exit 1");
    tool("kioclient", "exit 1");
    let (_, log) = both();
    assert_eq!(
        log,
        "kioclient emptytrash\nkioclient6 emptytrash\ngio trash --empty\n"
    );
    // Says yes, but files are left.
    tool("kioclient", "exit 0");
    let (answer, log) = both();
    assert_eq!(log, "kioclient emptytrash\n");
    assert!(answer["ok"] == true && answer["empty"] == false && answer["count"] != 0);
}

/// The addresses, and whether the view is to be split.
type Opened = (Vec<String>, bool);

/// One window of the file manager.
#[derive(Clone, Default)]
struct Window {
    open: &'static str,
    active: bool,
    minimized: bool,
    broken: bool,
    /// What `openDirectories` takes.
    slow: Duration,
    opened: Arc<Mutex<Vec<Opened>>>,
}

struct MainWindow(Window);

#[zbus::interface(name = "org.kde.dolphin.MainWindow")]
impl MainWindow {
    #[zbus(name = "isUrlOpen")]
    fn is_url_open(&self, url: &str) -> bool {
        !self.0.open.is_empty() && url.ends_with(self.0.open)
    }

    #[zbus(name = "isActiveWindow")]
    fn is_active_window(&self) -> bool {
        self.0.active
    }

    #[zbus(name = "openDirectories")]
    async fn open_directories(&self, directories: Vec<String>, split: bool) -> fdo::Result<()> {
        tokio::time::sleep(self.0.slow).await;
        if self.0.broken {
            return Err(fdo::Error::Failed("no".into()));
        }
        self.0.opened.lock().unwrap().push((directories, split));
        Ok(())
    }
}

struct Widget {
    minimized: bool,
    title: String,
}

#[zbus::interface(name = "org.qtproject.Qt.QWidget")]
impl Widget {
    #[zbus(property, name = "minimized")]
    fn minimized(&self) -> bool {
        self.minimized
    }

    #[zbus(property, name = "windowTitle")]
    fn window_title(&self) -> String {
        self.title.clone()
    }
}

struct Desktop {
    home: Home,
    dolphins: Vec<Connection>,
    bus: Bus,
    _dir: TempDir,
}

impl Desktop {
    fn new() -> Self {
        let dir = TempDir::new();
        let bus = Bus::start(&dir);
        let mut home = Home::new();
        home.recorders(&["kioclient"]);
        home.env
            .insert("DBUS_SESSION_BUS_ADDRESS", bus.address.clone());
        Self {
            home,
            dolphins: Vec::new(),
            bus,
            _dir: dir,
        }
    }

    /// A Dolphin of process `pid` with these windows.
    async fn dolphin(&mut self, pid: u32, windows: &[Window]) {
        let connection = self.bus.connect().await;
        for (i, window) in windows.iter().enumerate() {
            let path = format!("/dolphin/Dolphin_{}", i + 1);
            let widget = Widget {
                minimized: window.minimized,
                title: format!("Window {} of {pid}", i + 1),
            };
            let server = connection.object_server();
            server
                .at(path.as_str(), MainWindow(window.clone()))
                .await
                .unwrap();
            server.at(path.as_str(), widget).await.unwrap();
        }
        // Answers also where it has no window, as Dolphin does.
        let other = Widget {
            minimized: false,
            title: String::new(),
        };
        connection
            .object_server()
            .at("/other", other)
            .await
            .unwrap();
        let name = format!("org.kde.dolphin-{pid}");
        connection.request_name(name).await.unwrap();
        self.dolphins.push(connection);
    }
}

fn title(did: &Did) -> &str {
    did.answer["windowTitle"].as_str().unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn opens_a_tab_in_the_best_window() {
    let plain = Window::default();
    let hidden = Window {
        minimized: true,
        ..plain.clone()
    };
    let active = Window {
        active: true,
        ..plain.clone()
    };
    let open = Window {
        open: "home",
        minimized: true,
        ..plain.clone()
    };
    for (windows, best) in [
        (vec![plain.clone()], &[1][..]),
        // Of equals the first one the bus names, which here is any.
        (vec![hidden.clone(), plain.clone(), plain.clone()], &[2, 3]),
        (vec![hidden.clone(), plain.clone(), active.clone()], &[3]),
        (vec![active.clone(), open.clone(), plain.clone()], &[2]),
    ] {
        let mut desktop = Desktop::new();
        desktop.dolphin(4242, &windows).await;
        let did = same(
            &desktop.home,
            &["--open-folder", "home"],
            &["open-folder", "home"],
        );
        let titles = best.iter().map(|n| format!("Window {n} of 4242"));
        assert!(
            titles.into_iter().any(|t| t == title(&did)),
            "{best:?} {did:?}"
        );
        assert_eq!(did.answer["pid"], 4242);
        assert_eq!(did.answer["openedInExisting"], true);
        assert_eq!(did.started, None);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn hands_over_the_address() {
    let mut desktop = Desktop::new();
    let window = Window::default();
    desktop.dolphin(7, std::slice::from_ref(&window)).await;
    let home = &desktop.home;
    let folder = home.path("home/Tải về #1 ~a+b'\"%");
    fs::create_dir_all(&folder).unwrap();
    home.program(
        "xdg-user-dir",
        "#!/bin/sh\nprintf '%s\\n' \"$HOME/Tải về #1 ~a+b'\\\"%\"\n",
    );
    let did = same(
        home,
        &["--open-folder", "downloads"],
        &["open-folder", "downloads"],
    );
    assert_eq!(did.answer["path"], folder.to_str().unwrap());
    same(home, &["--open"], &["open"]);
    let opened = window.opened.lock().unwrap().clone();
    assert_eq!(opened.len(), 4);
    assert_eq!(opened[0], opened[1]);
    assert!(opened[0].0[0].starts_with("file:///") && opened[0].0[0].contains("%20"));
    assert_eq!(opened[2], (vec!["trash:/".to_string()], false));
    assert_eq!(opened[2], opened[3]);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_next_window_is_tried() {
    let mut desktop = Desktop::new();
    let broken = Window {
        active: true,
        broken: true,
        ..Window::default()
    };
    desktop.dolphin(10, std::slice::from_ref(&broken)).await;
    desktop.dolphin(11, &[Window::default()]).await;
    let did = same(&desktop.home, &["--open"], &["open"]);
    assert_eq!(title(&did), "Window 1 of 11");
    // None is left: a new one is started.
    let mut desktop = Desktop::new();
    desktop.dolphin(10, &[broken]).await;
    let did = same(&desktop.home, &["--open"], &["open"]);
    assert_eq!(did.started.unwrap(), ["kioclient", "exec", "trash:/"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn other_names_are_no_window() {
    let mut desktop = Desktop::new();
    let other = desktop.bus.connect().await;
    for name in ["org.kde.dolphin", "org.kde.dolphin-", "org.kde.dolphin-x1"] {
        // The second one is no valid name.
        let _ = other.request_name(name).await;
    }
    // Has the name but no window.
    desktop.dolphin(12, &[]).await;
    let did = same(&desktop.home, &["--open"], &["open"]);
    assert_eq!(did.answer["openedInExisting"], false);
}

#[tokio::test(flavor = "multi_thread")]
async fn opening_may_take_3_s() {
    let slow = |seconds: f32| Window {
        slow: Duration::from_secs_f32(seconds),
        ..Window::default()
    };
    let mut desktop = Desktop::new();
    desktop.dolphin(20, &[slow(2.4)]).await;
    let did = desktop.home.agent(&["dock", "open"]);
    assert_eq!(did.answer["openedInExisting"], true);
    assert_eq!(did.started, None);
    let mut desktop = Desktop::new();
    desktop.dolphin(21, &[slow(6.0)]).await;
    let start = Instant::now();
    let did = desktop.home.agent(&["dock", "open"]);
    let took = start.elapsed();
    assert_eq!(did.answer["openedInExisting"], false);
    assert!(
        took >= Duration::from_secs(3) && took < Duration::from_secs(5),
        "{took:?}"
    );
    assert_eq!(did.started.unwrap(), ["kioclient", "exec", "trash:/"]);
}
