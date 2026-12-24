//! `menu recent`, `actions`, `launch` and `open` against `appmenu_bridge.py`.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fmt::Write as _;
use std::fs;

use common::helpers::{Did, Home};
use serde_json::json;

/// Python first, then the agent; the texts of errors may differ.
fn both(home: &Home, python: &[&str], agent: &[&str]) -> (Did, Did) {
    let mut all = vec![
        home.python_of("topbar", "appmenu_bridge.py", python),
        home.agent(&[&["menu"], agent].concat()),
    ];
    for did in &mut all {
        if did.answer["ok"] == false {
            assert_ne!(did.answer["error"], "", "{agent:?}");
            did.answer["error"] = "…".into();
        }
    }
    let agent = all.pop().unwrap();
    (all.pop().unwrap(), agent)
}

const HEAD: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<xbel version="1.0"
      xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks"
      xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info">
"#;

fn bookmark(address: &str, times: &str, mime: &str) -> String {
    format!(
        r#"  <bookmark href="{address}" {times}>
    <info>
      <metadata owner="http://freedesktop.org">
        <mime:mime-type type="{mime}"/>
        <bookmark:applications>
          <bookmark:application name="x" exec="&apos;x %u&apos;" modified="2026-01-01T00:00:00Z" count="1"/>
        </bookmark:applications>
      </metadata>
    </info>
  </bookmark>
"#
    )
}

const RECENT: &str = "home/.local/share/recently-used.xbel";

/// A home with files of every kind and a list of them.
fn recent_home() -> Home {
    let home = Home::new();
    let mut list = HEAD.to_string();
    let root = home.root().to_string();
    let mut add = |name: &str, address: &str, times: &str, mime: &str| {
        if !name.is_empty() {
            home.file(name, "");
        }
        let address = address.replace('@', &format!("file://{root}"));
        list.push_str(&bookmark(&address, times, mime));
    };
    let visited = |minute: u32| format!(r#"added="1" visited="2026-12-01T10:{minute:02}:00Z""#);
    add("home/a.md", "@/home/a.md", &visited(1), "text/markdown");
    add(
        "home/Tệp mới.pdf",
        "@/home/T%E1%BB%87p%20m%E1%BB%9Bi.pdf",
        &visited(2),
        "x/y",
    );
    add(
        "home/a & b.png",
        "@/home/a%20&amp;%20b.png",
        &visited(3),
        "image/png",
    );
    add(
        "other/song.ogg",
        "@/other/song.ogg",
        &visited(4),
        "audio/ogg",
    );
    add(
        "other/film.mkv",
        "@/other/film.mkv",
        &visited(5),
        "Video/x-matroska",
    );
    add(
        "home/script.PY",
        "@/home/script.PY",
        &visited(6),
        "application/x",
    );
    add(
        "home/unknown",
        "@/home/unknown",
        &visited(7),
        "application/x",
    );
    add(
        "home/doc.odt",
        "@/home/doc.odt",
        &visited(8),
        "application/PDF",
    );
    add("", "@/home", &visited(9), "inode/directory");
    add("", "@/home/Downloads", &visited(10), "inode/directory");
    add("", "@/", &visited(11), "inode/directory");
    add("", "@/home/gone.txt", &visited(12), "text/plain");
    add("", "https://example.org/x", &visited(13), "text/html");
    add("", "@/home/./sub/../a.md", &visited(0), "text/plain");
    add("", "@/home/a.md?query#part", &visited(20), "text/plain");
    add(
        "home/one#two",
        "@/home/one%23two",
        &visited(14),
        "text/plain",
    );
    add("home/bad", "@/home/b%zzad", &visited(15), "text/plain");
    add("home/%", "@/home/%25", &visited(16), "text/plain");
    // By the time that is there; equal ones by `added`, else as listed.
    add(
        "home/m",
        "@/home/m",
        r#"modified="2026-12-01T10:30:00Z""#,
        "text/plain",
    );
    add(
        "home/n",
        "@/home/n",
        r#"added="2026-12-01T10:31:00Z""#,
        "text/plain",
    );
    add("home/o", "@/home/o", "", "text/plain");
    add("home/p", "@/home/p", "", "text/plain");
    add("home/e1", "@/home/e1", r#"visited="2026" added="1""#, "");
    add("home/e2", "@/home/e2", r#"visited="2026" added="2""#, "");
    add(
        "home/e3",
        "@/home/e3",
        r#"visited="" modified="2027" added="3""#,
        "",
    );
    for index in 0..8 {
        let name = format!("home/f{index}");
        add(&name, &format!("@/{name}"), r#"added="2020""#, "text/plain");
    }
    list.push_str("</xbel>\n");
    home.file(RECENT, &list);
    home
}

#[test]
fn recent_is_what_python_says() {
    let home = recent_home();
    for limit in ["1", "10", "0", "-4", "25", "99"] {
        let (python, agent) = both(&home, &["recent-items", limit], &["recent", limit]);
        assert_eq!(agent, python, "{limit}");
    }
    let (python, agent) = both(&home, &["recent-items"], &["recent"]);
    assert_eq!(agent, python);
    assert_eq!(agent.answer["items"].as_array().unwrap().len(), 10);
    let (_, all) = both(&home, &["recent-items", "99"], &["recent", "99"]);
    let items = all.answer["items"].as_array().unwrap();
    assert_eq!(items.len(), 25);
    let labels: Vec<&str> = items.iter().map(|i| i["label"].as_str().unwrap()).collect();
    for label in ["Tệp mới.pdf", "a & b.png", "one#two", "%", "home"] {
        assert!(labels.contains(&label), "{label}: {labels:?}");
    }
}

#[test]
fn a_file_deleted_since_is_not_recent() {
    let home = recent_home();
    let first = home.agent(&["menu", "recent", "1"]).answer;
    fs::remove_file(first["items"][0]["path"].as_str().unwrap()).unwrap();
    let second = home.agent(&["menu", "recent", "1"]).answer;
    assert_ne!(first["items"][0], second["items"][0]);
}

#[test]
fn a_list_that_cannot_be_read_is_empty() {
    let home = recent_home();
    let empty = json!({"ok": true, "items": []});
    let whole = fs::read_to_string(home.path(RECENT)).unwrap();
    for broken in [
        "",
        "no XML",
        "<xbel>",
        "<xbel></other>",
        whole.strip_suffix("</xbel>\n").unwrap(),
        &whole[..whole.len() / 2],
        &whole.replace("&amp;", "&"),
        &format!("{whole}<more/>"),
    ] {
        home.file(RECENT, broken);
        let (python, agent) = both(&home, &["recent-items"], &["recent"]);
        assert_eq!(python.answer, empty, "{}", &broken[..broken.len().min(30)]);
        assert_eq!(agent, python, "{}", &broken[..broken.len().min(30)]);
    }
    fs::remove_file(home.path(RECENT)).unwrap();
    let (python, agent) = both(&home, &["recent-items"], &["recent"]);
    assert_eq!(agent, python);
    assert_eq!(agent.answer, empty);
}

const EDITOR: &str = "[Desktop Entry]
Type=Application
NoDisplay=true
Name=Editor
Name[vi]=Trình soạn thảo
GenericName=Text Editor
Exec=run %U
Actions=new-window; private ;;missing;no-name;no-exec;empty;spaced;

[Desktop Action new-window]
Name = New Window
Name[vi]=Cửa sổ mới
Exec=run --new %u %%f \"two words\" --x=%f %F 100%% a%%Fb %q ''
Icon= window-new

# A comment
; another
[Desktop Action private]
Name=Private
Exec=run --private

[Desktop Action no-name]
Exec=run
[Desktop Action no-exec]
Name=Nothing
[Desktop Action empty]
Name=Only codes
Exec=%u %F
[Desktop Action spaced]
Name=Open quote
Exec=run \"never closed
[Desktop Action unlisted]
Name=Unlisted
Exec=run --unlisted
[Desktop Action absent]
Name=Absent
Exec=no-such-program
[Desktop Entry]
Comment=
";

fn editor_home() -> Home {
    let home = Home::new();
    home.recorders(&["run", "xdg-open"]);
    home.file(
        "home/.local/share/applications/org.example.Editor.desktop",
        EDITOR,
    );
    home.file(
        "usr/share/applications/org.example.Editor.desktop",
        &EDITOR.replace("Name=Editor", "Name=Shadowed"),
    );
    home.file(
        "home/.local/share/flatpak/exports/share/applications/lower.desktop",
        &EDITOR.replace("Comment=", "Comment=Edits text"),
    );
    home.file(
        "opt/share/applications/plain.desktop",
        "[Desktop Entry]\nName=Plain\n",
    );
    home.file("opt/share/applications/other.desktop", "[Other]\nName=x\n");
    home.file(
        "home/with space.desktop",
        &EDITOR.replace("Editor", "Space"),
    );
    home
}

#[test]
fn actions_are_what_python_says() {
    let home = editor_home();
    let path = home.path("home/.local/share/applications/org.example.Editor.desktop");
    let path = path.to_str().unwrap();
    let spaced = format!("file://{}/home/with%20space.desktop", home.root());
    for reference in [
        "org.example.Editor",
        "org.example.Editor.desktop",
        "applications:org.example.Editor.desktop",
        "applications:/org.example.Editor.desktop?iconData=AAAA",
        " org.example.Editor.desktop#x ",
        path,
        &format!("file://{path}"),
        &format!("file://{path}?iconData=x"),
        &spaced,
        "file:///nowhere/org.example.Editor.desktop",
        "/nowhere/org.example.Editor.desktop",
        "Lower",
        "LOWER.desktop",
        "lower",
        "plain",
        "other",
        "org.kde.dolphin",
        "not-utf8",
        "crlf",
        "nobody",
        "",
        "?",
        "/",
        "applications:",
    ] {
        let (python, agent) = both(
            &home,
            &["desktop-actions", reference],
            &["actions", reference],
        );
        assert_eq!(agent, python, "{reference}");
    }
    let found = home
        .agent(&["menu", "actions", "org.example.Editor"])
        .answer;
    let ids: Vec<&str> = found["actions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|action| action["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, ["new-window", "private", "empty", "spaced"]);
    assert_eq!(found["comment"], "Text Editor");
}

#[test]
fn a_line_that_is_no_key_does_not_hide_the_others() {
    let home = editor_home();
    let broken = EDITOR.replace("Type=Application", "no key and no group");
    home.file(
        "home/.local/share/applications/org.example.Editor.desktop",
        &broken,
    );
    let found = home
        .agent(&["menu", "actions", "org.example.Editor"])
        .answer;
    assert_eq!(found["ok"], true);
    assert_eq!(found["actions"].as_array().unwrap().len(), 4);
}

#[test]
fn launch_starts_the_action() {
    let home = editor_home();
    let path = home.path("home/.local/share/applications/org.example.Editor.desktop");
    let path = path.to_str().unwrap();
    for action in ["new-window", "private", "unlisted"] {
        let arguments = [path, action];
        let (python, agent) = both(
            &home,
            &[&["launch-action"], &arguments[..]].concat(),
            &[&["launch"], &arguments[..]].concat(),
        );
        assert!(python.started.is_some(), "{action}: {python:?}");
        assert_eq!(agent, python, "{action}");
    }
}

#[test]
fn launch_refuses_what_python_refuses() {
    let home = editor_home();
    home.file("home/notes.txt", EDITOR);
    let path = home.path("home/.local/share/applications/org.example.Editor.desktop");
    let path = path.to_str().unwrap();
    let text = home.path("home/notes.txt");
    for (file, action) in [
        (path, "no-exec"),
        (path, "empty"),
        // The Dock would start `run "never closed`, the Top Bar never did.
        (path, "spaced"),
        (path, "absent"),
        (path, "missing"),
        (path, ""),
        ("", "private"),
        ("/nowhere/x.desktop", "private"),
        (text.to_str().unwrap(), "private"),
    ] {
        let (python, agent) = both(
            &home,
            &["launch-action", file, action],
            &["launch", file, action],
        );
        assert_eq!(
            python.answer,
            json!({"ok": false, "error": "…"}),
            "{action}"
        );
        assert_eq!(agent, python, "{file} {action}");
        assert_eq!(agent.started, None);
    }
}

#[test]
fn open_shows_a_path() {
    let home = editor_home();
    home.file("home/a file.txt", "");
    let absolute = home.path("home/a file.txt");
    for target in [
        "~",
        "~/Downloads",
        " ~/a file.txt ",
        absolute.to_str().unwrap(),
        "~/nothing",
        "~nobody/x",
        "",
        " ",
        "/nowhere",
    ] {
        let (python, agent) = both(&home, &["open-path", target], &["open", target]);
        assert_eq!(agent, python, "{target}");
        assert_eq!(
            agent.started.is_some(),
            agent.answer["ok"] == true,
            "{target}"
        );
    }
    fs::remove_file(home.path("bin/xdg-open")).unwrap();
    let (python, agent) = both(&home, &["open-path", "~"], &["open", "~"]);
    assert_eq!(agent, python);
    assert_eq!(agent.answer["ok"], false);
}

#[test]
fn both_leave_the_program_running() {
    let home = editor_home();
    let mark = home.path("ended");
    // Longer than the subcommand takes, and with its pipes, were it given any.
    let script = format!(
        "#!/bin/sh\n/usr/bin/touch '{}'\n/usr/bin/sleep 0.6\n/usr/bin/touch '{}'\n",
        home.path("started").display(),
        mark.display()
    );
    let path = home.path("home/.local/share/applications/org.example.Editor.desktop");
    let path = path.to_str().unwrap();
    for (program, arguments) in [
        ("run", ["menu", "launch", path, "private"].as_slice()),
        ("xdg-open", &["menu", "open", "~"]),
    ] {
        home.program(program, &script);
        let start = std::time::Instant::now();
        let did = home.agent(arguments);
        assert_eq!(did.answer["ok"], true, "{program}");
        assert!(!mark.exists(), "{program}: waited {:?}", start.elapsed());
        common::eventually("its end", || mark.exists().then_some(()));
        fs::remove_file(&mark).unwrap();
    }
}

#[test]
fn wrong_arguments_end_with_2_and_do_nothing() {
    let home = editor_home();
    for arguments in [
        &["menu"][..],
        &["menu", "recent", "x"],
        &["menu", "recent", "1", "2"],
        &["menu", "actions"],
        &["menu", "launch", "x.desktop"],
        &["menu", "open"],
        &["menu", "open", "~", "~"],
        &["menu", "close"],
    ] {
        let did = home.agent(arguments);
        let mut shown = String::new();
        write!(shown, "{arguments:?}").unwrap();
        assert_eq!((did.code, did.started), (Some(2), None), "{shown}");
    }
}

#[test]
fn files_that_are_too_large_are_not_read() {
    let home = editor_home();
    let padded = format!("{EDITOR}\n#{}\n", "x".repeat(1 << 20));
    home.file("home/large.desktop", &padded);
    let path = home.path("home/large.desktop");
    let path = path.to_str().unwrap();
    for arguments in [
        &["menu", "actions", path][..],
        &["menu", "launch", path, "private"],
    ] {
        let did = home.agent(arguments);
        assert_eq!(did.answer["ok"], false, "{arguments:?}");
        assert_eq!(did.started, None);
    }
    home.file("home/a.md", "");
    let entry = bookmark(&format!("file://{}/home/a.md", home.root()), "", "");
    for (padding, expected) in [(31 << 20, 1), (33 << 20, 0)] {
        let space = " ".repeat(padding);
        home.file(RECENT, &format!("{HEAD}{entry}{space}</xbel>"));
        let found = home.agent(&["menu", "recent"]).answer;
        assert_eq!(found["items"].as_array().unwrap().len(), expected);
    }
}
