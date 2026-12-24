//! Changes to configuration files, which belong to the user and to KDE.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use common::TempDir;
use macosglass_agent::theme::ini::{Change, change, entries, get, update};

fn set(group: &str, key: &str, value: &str) -> Change {
    Change {
        group: group.to_string(),
        key: key.to_string(),
        value: value.to_string(),
    }
}

/// What becomes of `before` when that one key is set.
fn after(before: &str, group: &str, key: &str, value: &str) -> String {
    change(before, &[set(group, key, value)]).unwrap_or_else(|| "unchanged".to_string())
}

const FILE: &str = "\
# My settings
top=1

[General]
; a comment = no key
ColorScheme=BreezeLight
  Odd line without a sign
Name[vi]=Tên

[KDE]
LookAndFeelPackage=x
AnimationDurationFactor=0.5


[Last]
a=b
";

#[test]
fn keeps_every_other_line() {
    let changed = after(FILE, "General", "ColorScheme", "BreezeDark");
    let expected = FILE.replace("ColorScheme=BreezeLight", "ColorScheme=BreezeDark");
    assert_eq!(changed, expected);
    let changes = [
        set("KDE", "LookAndFeelPackage", "y"),
        set("Last", "a", ""),
        set("General", "ColorScheme", "BreezeLight"),
    ];
    let expected = FILE.replace("Package=x", "Package=y").replace("a=b", "a=");
    assert_eq!(change(FILE, &changes).unwrap(), expected);
}

#[test]
fn nothing_to_change_is_nothing() {
    let changes = [
        set("General", "ColorScheme", "BreezeLight"),
        set("Last", "a", "b"),
    ];
    assert_eq!(change(FILE, &changes), None);
    assert_eq!(change("", &[]), None);
    assert_eq!(after("[a]\nk = v \n", "a", "k", "v"), "unchanged");
}

#[test]
fn changes_the_last_of_repeated_keys() {
    let text = "[a]\nk=1\nk=2\n[b]\nk=3\n[a]\nk=4\nx=5\n";
    assert_eq!(get(text, "a", "k"), "4");
    let expected = "[a]\nk=1\nk=2\n[b]\nk=3\n[a]\nk=9\nx=5\n";
    assert_eq!(after(text, "a", "k", "9"), expected);
}

#[test]
fn adds_a_key_to_its_group() {
    let changed = after(FILE, "KDE", "widgetStyle", "Darkly");
    let expected = FILE.replace("Factor=0.5\n", "Factor=0.5\nwidgetStyle=Darkly\n");
    assert_eq!(changed, expected);
    assert_eq!(after("[a]\n", "a", "k", "v"), "[a]\nk=v\n");
    assert_eq!(after("[a]\n\n[b]\n", "a", "k", "v"), "[a]\nk=v\n\n[b]\n");
}

#[test]
fn adds_a_group() {
    assert_eq!(after("", "a", "k", "v"), "[a]\nk=v\n");
    assert_eq!(after("[b]\nx=1\n", "a", "k", "v"), "[b]\nx=1\n\n[a]\nk=v\n");
    let two = [set("a", "k", "v"), set("a", "l", "w"), set("c", "k", "")];
    assert_eq!(change("", &two).unwrap(), "[a]\nk=v\nl=w\n\n[c]\nk=\n");
}

#[test]
fn a_last_line_without_an_end() {
    assert_eq!(after("[a]\nk=1", "a", "k", "2"), "[a]\nk=2\n");
    assert_eq!(after("[a]\nk=1", "a", "l", "2"), "[a]\nk=1\nl=2\n");
    assert_eq!(after("[a]\nk=1", "b", "l", "2"), "[a]\nk=1\n\n[b]\nl=2\n");
}

#[test]
fn nested_groups() {
    let text = "[Colors:Header]\nk=1\n\n[Colors:Header][Inactive]\nk=2\n";
    let inactive = "Colors:Header][Inactive";
    assert_eq!(get(text, inactive, "k"), "2");
    assert_eq!(after(text, inactive, "k", "3"), text.replace("k=2", "k=3"));
    assert_eq!(
        after(text, "Colors:Header", "k", "3"),
        text.replace("k=1", "k=3")
    );
    let all = entries(text);
    assert_eq!(all[1], (inactive.into(), "k".into(), "2".into()));
    assert_eq!(all.len(), 2);
}

#[test]
fn odd_keys() {
    let text = "[a]\nx:y=1\nk[vi]=2\nk =  3\nf(x)=a=b\n";
    assert_eq!(get(text, "a", "x:y"), "1");
    assert_eq!(get(text, "a", "f(x)"), "a=b");
    assert_eq!(after(text, "a", "x", "5"), format!("{text}x=5\n"));
    assert_eq!(after(text, "a", "k", "5"), text.replace("k =  3", "k=5"));
    assert_eq!(get("[a]\nk=1\r\n", "a", "k"), "1");
    assert_eq!(get("k=0\n[a]\n", "a", "k"), "");
}

#[test]
fn marked_keys() {
    // Expanded or deleted: replaced by a plain key.
    for mark in ["[$e]", "[$d]"] {
        let text = format!("[a]\nk{mark}=$HOME\nl=1\n");
        assert_eq!(after(&text, "a", "k", "v"), "[a]\nk=v\nl=1\n", "{mark}");
    }
    assert_eq!(after("[a]\nk[$d]\n", "a", "k", "v"), "[a]\nk=v\n");
    // Locked by an administrator: the key, its group, the file.
    for text in [
        "[a]\nk[$i]=1\n",
        "[a]\nk[$ei]=1\n",
        "[a][$i]\nk=1\n",
        "[a][$i]\n",
        "[$i]\n[a]\nk=1\n",
    ] {
        assert_eq!(after(text, "a", "k", "v"), "unchanged", "{text}");
    }
    let text = "[a][$i]\nk=1\n[b]\nk=1\n";
    assert_eq!(after(text, "b", "k", "2"), "[a][$i]\nk=1\n[b]\nk=2\n");
}

fn write(path: &Path, text: &str) {
    fs::write(path, text).unwrap();
}

const WAIT: Duration = Duration::from_millis(300);

fn names(directory: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(directory)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort_unstable();
    names
}

#[test]
fn writes_in_one_step() {
    let dir = TempDir::new();
    let file = dir.join("rc");
    write(&file, "[a]\nk=1\n");
    fs::set_permissions(&file, fs::Permissions::from_mode(0o640)).unwrap();
    // Who has it open keeps reading the old one.
    let mut open = fs::File::open(&file).unwrap();
    assert_eq!(update(&file, &[set("a", "k", "2")], WAIT), Ok(true));
    assert_eq!(std::io::read_to_string(&mut open).unwrap(), "[a]\nk=1\n");
    assert_eq!(fs::read_to_string(&file).unwrap(), "[a]\nk=2\n");
    let mode = fs::metadata(&file).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o640);
    let changed = fs::metadata(&file).unwrap().modified().unwrap();
    assert_eq!(update(&file, &[set("a", "k", "2")], WAIT), Ok(false));
    assert_eq!(fs::metadata(&file).unwrap().modified().unwrap(), changed);
    assert_eq!(names(dir.path()), ["rc"]);
    // Also where there is nothing yet.
    let new = dir.join("deeper/still/rc");
    assert_eq!(update(&new, &[set("a", "k", "2")], WAIT), Ok(true));
    assert_eq!(fs::read_to_string(&new).unwrap(), "[a]\nk=2\n");
}

#[test]
fn follows_a_link() {
    let dir = TempDir::new();
    let real = dir.create_dir("dotfiles").join("rc");
    write(&real, "[a]\nk=1\n");
    for (name, target) in [
        ("absolute", real.clone()),
        ("relative", "dotfiles/rc".into()),
    ] {
        let link = dir.join(name);
        symlink(&target, &link).unwrap();
        assert_eq!(update(&link, &[set("a", "k", name)], WAIT), Ok(true));
        assert_eq!(fs::read_link(&link).unwrap(), target);
        let text = fs::read_to_string(&real).unwrap();
        assert_eq!(text, format!("[a]\nk={name}\n"));
    }
    // One that leads nowhere yet.
    let link = dir.join("new");
    symlink("dotfiles/new", &link).unwrap();
    assert_eq!(update(&link, &[set("a", "k", "1")], WAIT), Ok(true));
    assert!(fs::symlink_metadata(&link).unwrap().is_symlink());
    assert!(dir.join("dotfiles/new").is_file());
}

#[test]
fn what_cannot_be_changed_is_an_error() {
    let dir = TempDir::new();
    let change = [set("a", "k", "2")];
    let locked = dir.join("read-only");
    write(&locked, "[a]\nk=1\n");
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o444)).unwrap();
    let odd = dir.join("latin");
    fs::write(&odd, b"[a]\nk=\xe9\n").unwrap();
    let large = dir.join("large");
    write(&large, &format!("[a]\nk={}\n", "x".repeat(9 << 20)));
    let directory = dir.create_dir("directory");
    for path in [&locked, &odd, &large, &directory] {
        let before = fs::read(path).ok();
        let error = update(path, &change, WAIT).unwrap_err();
        let name = path.file_name().unwrap().to_str().unwrap();
        assert!(error.contains(name), "{error}");
        assert_eq!(fs::read(path).ok(), before);
    }
    let closed = dir.create_dir("closed");
    write(&closed.join("rc"), "[a]\nk=1\n");
    fs::set_permissions(&closed, fs::Permissions::from_mode(0o555)).unwrap();
    assert!(update(&closed.join("rc"), &change, WAIT).is_err());
    fs::set_permissions(&closed, fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(names(&closed), ["rc"]);
    assert_eq!(names(dir.path()).len(), 5, "nothing is left behind");
}

/// The lock of a program that runs, as `QLockFile` makes it.
fn lock(path: &Path, pid: u32, name: &str) -> fs::File {
    let host = fs::read_to_string("/proc/sys/kernel/hostname").unwrap();
    write(path, &format!("{pid}\n{name}\n{host}"));
    fs::File::open(path).unwrap()
}

fn own_name() -> String {
    let path = std::env::current_exe().unwrap();
    path.file_name().unwrap().to_str().unwrap().to_string()
}

#[test]
fn waits_for_the_lock_of_kde() {
    let dir = TempDir::new();
    let file = dir.join("rc");
    write(&file, "[a]\nk=1\nl=1\n");
    let path = dir.join("rc.lock");
    let held = lock(&path, std::process::id(), &own_name());
    held.try_lock().unwrap();
    let start = Instant::now();
    let error = update(&file, &[set("a", "k", "2")], WAIT).unwrap_err();
    assert!(error.contains("rc"), "{error}");
    assert!(start.elapsed() >= WAIT);
    assert_eq!(get(&fs::read_to_string(&file).unwrap(), "a", "k"), "1");
    assert!(path.exists(), "not ours to remove");

    // What KDE writes while it has the lock is not lost.
    let other = file.clone();
    let writer = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(150));
        write(&other, "[a]\nk=1\nl=2\n");
        fs::remove_file(&path).unwrap();
        drop(held);
    });
    let wait = Duration::from_secs(5);
    assert_eq!(update(&file, &[set("a", "k", "2")], wait), Ok(true));
    writer.join().unwrap();
    assert_eq!(fs::read_to_string(&file).unwrap(), "[a]\nk=2\nl=2\n");
    assert_eq!(names(dir.path()), ["rc"]);
}

#[test]
fn a_lock_that_was_left_does_not_stop_it() {
    let dir = TempDir::new();
    let file = dir.join("rc");
    write(&file, "[a]\nk=0\n");
    let mut child = Command::new("/usr/bin/true").spawn().unwrap();
    let gone = child.id();
    child.wait().unwrap();
    // A process that is gone, and one with the number of an old one.
    let old = [(gone, "kded6"), (std::process::id(), "kded6")];
    for (index, (pid, name)) in old.into_iter().enumerate() {
        drop(lock(&dir.join("rc.lock"), pid, name));
        let value = (index + 1).to_string();
        assert_eq!(update(&file, &[set("a", "k", &value)], WAIT), Ok(true));
    }
    assert_eq!(names(dir.path()), ["rc"]);
}

/// Both ways, with KDE's own program where there is one.
#[test]
fn takes_turns_with_kde() {
    let kde = Path::new("/usr/bin/kwriteconfig6");
    if !kde.exists() {
        return;
    }
    let dir = TempDir::new();
    let file = dir.join("rc");
    write(&file, "[a]\nk=0\n");
    let (path, home) = (file.clone(), dir.path().to_path_buf());
    let writer = std::thread::spawn(move || {
        for index in 0..25 {
            let status = Command::new(kde)
                .env_clear()
                .env("HOME", &home)
                .env("QT_QPA_PLATFORM", "offscreen")
                .env("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nowhere")
                .args(["--file", path.to_str().unwrap()])
                .args(["--group", "kde", "--key", &format!("k{index}"), "1"])
                .status();
            assert!(status.unwrap().success());
        }
    });
    let mut own = 0;
    while !writer.is_finished() || own < 25 {
        let key = format!("k{own}");
        let wait = Duration::from_secs(5);
        assert_eq!(update(&file, &[set("own", &key, "1")], wait), Ok(true));
        own += 1;
    }
    writer.join().unwrap();
    let text = fs::read_to_string(&file).unwrap();
    for index in 0..25 {
        assert_eq!(get(&text, "kde", &format!("k{index}")), "1", "{index}");
    }
    for index in 0..own {
        assert_eq!(get(&text, "own", &format!("k{index}")), "1", "{index}");
    }
}
