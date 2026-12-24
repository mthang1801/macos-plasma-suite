//! `apps list` and `apps launch` against `apps_scanner.py`.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::time::{Duration, Instant};

use common::helpers::{Home, golden};
use common::{alive, eventually};
use serde_json::{Value, json};

const SCRIPT: &str = "apps_scanner.py";

#[test]
fn lists_what_the_python_helper_lists() {
    let mut home = Home::new();
    for (name, lang) in [
        ("none", None),
        ("c", Some("C")),
        ("en", Some("en_US.UTF-8")),
        ("vi", Some("vi_VN.UTF-8")),
    ] {
        home.env.remove("LANG");
        home.env.extend(lang.map(|lang| ("LANG", lang.to_string())));
        let did = home.agent(&["apps", "list"]);
        assert_eq!(did.code, Some(0));
        let mut answer = did.answer;
        // The machine's own Flatpak and Snap apps are listed as well.
        let apps = answer["apps"].as_array_mut().expect("apps");
        apps.retain(|app| {
            app["desktopPath"]
                .as_str()
                .unwrap()
                .starts_with(home.root())
        });
        let text = answer.to_string().replace(home.root(), "@");
        let answer: Value = serde_json::from_str(&text).unwrap();
        let expected = golden(&format!("apps-{name}"));
        let ids = |answer: &Value| -> Vec<Value> {
            let apps = answer["apps"].as_array().unwrap();
            apps.iter().map(|app| app["id"].clone()).collect()
        };
        assert_eq!(ids(&answer), ids(&expected), "{name}");
        assert_eq!(answer, expected, "{name}");
    }
}

#[test]
fn other_ways_to_say_the_language() {
    let mut home = Home::new();
    for (key, value) in [
        ("LC_ALL", "vi_VN"),
        ("LC_MESSAGES", "vi@latin"),
        ("LC_CTYPE", "vi_VN.UTF-8"),
        ("LANG", "vi"),
    ] {
        home.env.insert(key, value.to_string());
        let (python, agent) = (
            home.python(SCRIPT, &["list", "--refresh"]),
            home.agent(&["apps", "list", "--refresh"]),
        );
        assert_eq!(agent.answer["apps"], python.answer["apps"], "{key}={value}");
        home.env.remove(key);
    }
}

#[test]
fn keeps_no_cache() {
    let home = Home::new();
    home.agent(&["apps", "list"]);
    assert!(!home.path("home/.cache").exists());
    let file = "home/.local/share/applications/new.desktop";
    home.file(
        file,
        "[Desktop Entry]\nType=Application\nName=Before\nExec=x\n",
    );
    let names = |home: &Home| home.agent(&["apps", "list"]).answer["apps"].to_string();
    assert!(names(&home).contains("Before"));
    // The directory does not change when a file is written again.
    home.file(
        file,
        "[Desktop Entry]\nType=Application\nName=After\nExec=x\n",
    );
    assert!(names(&home).contains("After"));
}

#[test]
fn a_linked_loop_ends() {
    let home = Home::new();
    let applications = home.path("usr/share/applications");
    symlink(&applications, applications.join("kde/again")).unwrap();
    let start = Instant::now();
    let did = home.agent(&["apps", "list"]);
    assert!(start.elapsed() < Duration::from_secs(5));
    let apps = did.answer["apps"].as_array().unwrap();
    let nested = apps.iter().filter(|app| app["name"] == "Nested").count();
    assert_eq!(nested, 1);
}

#[test]
fn nowhere_to_look_is_an_empty_list() {
    let mut home = Home::new();
    home.env.insert("HOME", "/nonexistent".into());
    home.env
        .insert("XDG_DATA_DIRS", "/nonexistent:relative".into());
    let did = home.agent(&["apps", "list"]);
    assert_eq!(did.code, Some(0));
    assert!(did.answer["apps"].is_array());
}

/// The same answer, exit code and started program.
fn same(home: &Home, target: &str) -> Value {
    let python = home.python(SCRIPT, &["launch", target]);
    let agent = home.agent(&["apps", "launch", target]);
    assert_eq!(agent, python, "{target}");
    agent.answer
}

#[test]
fn launch_finds_the_file() {
    let home = Home::new();
    home.recorders(&["kioclient", "kioclient6", "gtk-launch", "run"]);
    let path = format!("{}/usr/share/applications/zebra.desktop", home.root());
    let odd = format!("{}/usr//share/./applications/zebra.desktop", home.root());
    for target in [
        path.as_str(),
        odd.as_str(),
        &format!("file://{path}"),
        "applications:zebra.desktop",
        "zebra.desktop",
        "zebra",
        "  zebra  ",
        "kde-deep-nested.desktop",
        "kde-deep-nested",
        "linked-found",
        "org.flat.App",
        "usr/share/applications/zebra.desktop",
        // Hidden ones can still be started.
        "hidden-by-user",
        "a name with spaces",
        "unknown",
        "applications:",
        "-x",
        "../zebra",
    ] {
        same(&home, target);
    }
}

#[test]
fn launch_tries_one_program_after_the_other() {
    let programs = ["kioclient", "kioclient6", "kioclient5", "gtk-launch", "run"];
    let home = Home::new();
    home.recorders(&programs);
    for program in programs {
        let known = same(&home, "zebra");
        assert_eq!(known["ok"], true, "{program}");
        // `gtk-launch` starts, so this counts as done, as it always has.
        let unknown = same(&home, "unknown");
        assert_eq!(unknown["ok"], program != "run", "{program}");
        fs::remove_file(home.path("bin").join(program)).unwrap();
    }
    assert_eq!(
        same(&home, "zebra"),
        json!({"action": "launch", "ok": false, "id": "zebra.desktop",
               "error": "Unable to launch target"})
    );
}

#[test]
fn launch_reads_the_command_line() {
    let home = Home::new();
    home.recorders(&["run", "with space"]);
    for (i, line) in [
        "run",
        "run %U --x=%%f %i %c%k",
        "run \"a b\" 'c \"d\"' e\\ f \"\" \"g\\\"h\\\\i\\j\" 'k\\l'",
        "\"with space\" x",
        "run a\"b c\"d'e f'",
        "run 'no end",
        "run no end \\",
        "run # no comment",
        "run  \t two   blanks",
        "%U",
        "%%",
        "missing-program x",
        "run ä 🔊 %",
    ]
    .iter()
    .enumerate()
    {
        let name = format!("exec{i}");
        home.file(
            &format!("usr/share/applications/{name}.desktop"),
            &format!("[Desktop Entry]\nType=Application\nName=x\nExec={line}\n"),
        );
        same(&home, &name);
    }
}

/// The Python helper makes `%` of its own placeholder; the agent has none.
#[test]
fn launch_keeps_a_word_that_python_uses_inside() {
    let home = Home::new();
    home.recorders(&["run"]);
    home.file(
        "usr/share/applications/odd.desktop",
        "[Desktop Entry]\nType=Application\nName=x\nExec=run __PCT_LIT__ %%\n",
    );
    let started = home.agent(&["apps", "launch", "odd"]).started;
    assert_eq!(started.unwrap(), ["run", "__PCT_LIT__", "%"]);
}

#[test]
fn launch_leaves_the_program_running() {
    let home = Home::new();
    home.program(
        "kioclient",
        "#!/bin/sh\necho $$ > \"${0%/bin/*}/pid.new\"\n/usr/bin/mv \"${0%/bin/*}/pid.new\" \"${0%/bin/*}/pid\"\n\
         exec /usr/bin/sleep 30\n",
    );
    let start = Instant::now();
    // The helper of the tests reads until the pipe has no writer any more.
    let did = home.agent(&["apps", "launch", "zebra"]);
    assert!(start.elapsed() < Duration::from_secs(5), "it waited");
    assert_eq!(did.answer["ok"], true);
    let pid: u32 = eventually("the program", || {
        fs::read_to_string(home.path("pid"))
            .ok()?
            .trim()
            .parse()
            .ok()
    });
    assert!(alive(pid));
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).unwrap();
    let group = stat
        .rsplit_once(") ")
        .unwrap()
        .1
        .split(' ')
        .nth(2)
        .unwrap()
        .to_string();
    let killed = std::process::Command::new("/usr/bin/kill")
        .arg(pid.to_string())
        .status();
    assert!(killed.unwrap().success());
    assert_eq!(group, pid.to_string(), "a process group of its own");
}

#[test]
fn wrong_arguments() {
    let home = Home::new();
    for target in [&["apps", "launch"][..], &["apps", "launch", " "]] {
        let did = home.agent(target);
        assert_eq!(did, home.python(SCRIPT, &target[1..]));
        assert_eq!(did.code, Some(1));
    }
    for arguments in [
        &["apps"][..],
        &["apps", "lost"],
        &["apps", "list", "--fresh"],
        &["apps", "launch", "a", "b"],
        &["apps", "--bus-name", "x"],
        &["dock"],
        &["dock", "lost"],
        &["dock", "open-folder"],
        &["dock", "open-folder", "music"],
        &["dock", "status", "x"],
    ] {
        // It says so at once and does not become the service.
        assert_eq!(home.agent(arguments).code, Some(2), "{arguments:?}");
    }
}
