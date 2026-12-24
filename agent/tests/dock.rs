//! The trash and `Dock1`, in temporary directories and on a private bus.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use common::session::{Bus, Process, command, until};
use common::{DEADLINE, TempDir, watched};
use macosglass_agent::bus::BUS_NAME;
use macosglass_agent::dock::bus::{INTERFACE, OBJECT_PATH};
use macosglass_agent::dock::trash::{Backend, count, follow};
use macosglass_agent::supervisor::ErrorSink;
use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::{sleep, timeout};
use zbus::Connection;
use zbus::zvariant::OwnedValue;

struct Trash {
    home: PathBuf,
    entries: watch::Receiver<Option<u32>>,
    errors: ErrorSink,
    _task: JoinSet<()>,
    _dir: TempDir,
}

fn trash_with(prepare: impl FnOnce(&Path), backend: Backend) -> Trash {
    let dir = TempDir::new();
    let home = dir.create_dir("share");
    prepare(&home);
    let (sender, entries) = watch::channel(None);
    let errors = ErrorSink::default();
    let mut task = JoinSet::new();
    let run = follow(home.clone(), sender, errors.clone(), backend);
    task.spawn(async move { drop(run.await) });
    Trash {
        home,
        entries,
        errors,
        _task: task,
        _dir: dir,
    }
}

fn fill(directory: &Path, names: impl IntoIterator<Item = u32>) {
    fs::create_dir_all(directory).unwrap();
    for name in names {
        fs::write(directory.join(name.to_string()), "").unwrap();
    }
}

impl Trash {
    fn files(&self) -> PathBuf {
        self.home.join("Trash/files")
    }

    async fn wait(&mut self, expected: u32) {
        let found = timeout(DEADLINE, self.entries.wait_for(|n| *n == Some(expected))).await;
        let found = found.is_ok_and(|entries| entries.is_ok());
        assert!(found, "not {expected}: {:?}", self.entries.borrow());
    }
}

/// With three files, and the watch on them in place.
async fn trash() -> Trash {
    let mut trash = trash_with(
        |home| fill(&home.join("Trash/files"), 0..3),
        Backend::default(),
    );
    trash.wait(3).await;
    assert!(watched(&trash.files()));
    trash
}

#[tokio::test]
async fn counts_at_start() {
    trash().await;
    trash_with(
        |home| fill(&home.join("Trash/files"), []),
        Backend::default(),
    )
    .wait(0)
    .await;
    trash_with(|_| (), Backend::default()).wait(0).await;
}

#[test]
fn counts_like_the_python_helper() {
    let dir = TempDir::new();
    fill(dir.path(), 0..2);
    fs::write(dir.join(".hidden"), "").unwrap();
    fs::create_dir(dir.join("folder")).unwrap();
    fs::write(dir.join("folder/inside"), "").unwrap();
    std::os::unix::fs::symlink("nowhere", dir.join("dangling")).unwrap();
    assert_eq!(count(dir.path()), 5);
    assert_eq!(count(&dir.join("missing")), 0);
    assert_eq!(count(&dir.join("0")), 0, "no directory");
}

#[tokio::test]
async fn follows_new_deleted_and_moved_files() {
    let mut trash = trash().await;
    let files = trash.files();
    fs::write(files.join("new"), "").unwrap();
    trash.wait(4).await;
    fs::remove_file(files.join("0")).unwrap();
    fs::remove_file(files.join("1")).unwrap();
    trash.wait(2).await;
    fs::rename(files.join("new"), trash.home.join("restored")).unwrap();
    trash.wait(1).await;
    fs::create_dir(trash.home.join("folder")).unwrap();
    fs::rename(trash.home.join("folder"), files.join("folder")).unwrap();
    trash.wait(2).await;
}

#[tokio::test]
async fn follows_directories_that_come_and_go() {
    let mut trash = trash_with(|_| (), Backend::default());
    trash.wait(0).await;
    fill(&trash.files(), 0..2);
    trash.wait(2).await;
    // `files` goes and comes.
    fs::remove_dir_all(trash.files()).unwrap();
    trash.wait(0).await;
    fill(&trash.files(), 0..4);
    trash.wait(4).await;
    // The whole trash is moved away, and another one, already filled, comes.
    let (gone, other) = (trash.home.join("gone"), trash.home.join("other"));
    fs::rename(trash.home.join("Trash"), &gone).unwrap();
    trash.wait(0).await;
    fill(&other.join("files"), 0..6);
    fs::rename(&other, trash.home.join("Trash")).unwrap();
    trash.wait(6).await;
    // The one that was moved away is no longer followed.
    until("the old watch to go", || !watched(&gone.join("files"))).await;
    fs::write(trash.files().join("last"), "").unwrap();
    trash.wait(7).await;
}

#[tokio::test]
async fn only_files_moves() {
    let mut trash = trash().await;
    fs::rename(trash.files(), trash.home.join("Trash/old")).unwrap();
    trash.wait(0).await;
    fs::rename(trash.home.join("Trash/old"), trash.files()).unwrap();
    trash.wait(3).await;
    fs::write(trash.files().join("new"), "").unwrap();
    trash.wait(4).await;
}

#[tokio::test]
async fn a_burst_is_counted_a_few_times() {
    static COUNTS: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        count: |files| {
            COUNTS.fetch_add(1, Ordering::SeqCst);
            count(files)
        },
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), []), backend);
    trash.wait(0).await;
    let before = COUNTS.load(Ordering::SeqCst);
    let files = trash.files();
    let work = tokio::task::spawn_blocking(move || fill(&files, 0..2000));
    work.await.unwrap();
    trash.wait(2000).await;
    let counts = COUNTS.load(Ordering::SeqCst) - before;
    assert!((1..=25).contains(&counts), "{counts} counts");
}

#[tokio::test]
async fn steady_traffic_does_not_hold_the_count() {
    let mut trash = trash().await;
    let files = trash.files();
    let mut busy = JoinSet::new();
    busy.spawn(async move {
        fs::write(files.join("new"), "").unwrap();
        loop {
            // Comes and goes, faster than the rest before a count.
            fs::write(files.join("flicker"), "").unwrap();
            sleep(Duration::from_millis(10)).await;
            fs::remove_file(files.join("flicker")).unwrap();
            sleep(Duration::from_millis(10)).await;
        }
    });
    let changed = trash.entries.wait_for(|n| *n != Some(3));
    let found = timeout(Duration::from_secs(1), changed).await;
    assert!(found.is_ok(), "still not counted after 1 s");
}

#[tokio::test]
async fn a_slow_count_is_not_repeated_at_once() {
    static COUNTS: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        count: |files| {
            COUNTS.fetch_add(1, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(60));
            count(files)
        },
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), []), backend);
    trash.wait(0).await;
    let before = COUNTS.load(Ordering::SeqCst);
    let start = Instant::now();
    let mut name = 0;
    while start.elapsed() < Duration::from_secs(2) {
        fs::write(trash.files().join(name.to_string()), "").unwrap();
        name += 1;
        sleep(Duration::from_millis(20)).await;
    }
    let counts = COUNTS.load(Ordering::SeqCst) - before;
    assert!((2..=5).contains(&counts), "{counts} counts in 2 s");
    trash.wait(name).await;
}

#[tokio::test]
async fn other_files_beside_the_trash_wake_nothing() {
    static COUNTS: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        count: |files| {
            COUNTS.fetch_add(1, Ordering::SeqCst);
            count(files)
        },
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
    trash.wait(3).await;
    sleep(Duration::from_millis(300)).await;
    let before = COUNTS.load(Ordering::SeqCst);
    for name in ["beside", "Trash/directorysizes", "Trash/files2"] {
        fs::write(trash.home.join(name), "").unwrap();
    }
    fill(&trash.home.join("Trash/info"), 0..5);
    // Observation window.
    sleep(Duration::from_millis(500)).await;
    assert_eq!(COUNTS.load(Ordering::SeqCst), before);
}

#[tokio::test]
async fn one_rename_rebuilds_a_few_times() {
    static WATCHES: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        watch: |watches, path, mask| {
            WATCHES.fetch_add(1, Ordering::SeqCst);
            watches.add(path, mask)
        },
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
    trash.wait(3).await;
    let before = WATCHES.load(Ordering::SeqCst);
    fs::rename(trash.home.join("Trash"), trash.home.join("gone")).unwrap();
    trash.wait(0).await;
    // Observation window: a loop would go on.
    sleep(Duration::from_millis(700)).await;
    let watches = WATCHES.load(Ordering::SeqCst) - before;
    assert!((1..=12).contains(&watches), "{watches} watches");
}

#[tokio::test(start_paused = true)]
async fn counts_on_a_timer_without_inotify() {
    let no_instance = Backend {
        init: || Err(io::Error::from_raw_os_error(24)),
        ..Backend::default()
    };
    let no_watches = Backend {
        watch: |_, _, _| Err(io::Error::from_raw_os_error(28)),
        ..Backend::default()
    };
    for backend in [no_instance, no_watches] {
        let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
        trash.wait(3).await;
        assert!(trash.errors.newest().contains("inotify"));
        fs::write(trash.files().join("new"), "").unwrap();
        let start = tokio::time::Instant::now();
        let new = trash.entries.wait_for(|n| *n == Some(4));
        timeout(Duration::from_secs(20), new)
            .await
            .unwrap()
            .unwrap();
        assert!(
            start.elapsed() >= Duration::from_secs(10),
            "{:?}",
            start.elapsed()
        );
    }
}

#[tokio::test]
async fn watches_again_when_there_is_room() {
    static ROOM: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        watch: |watches, path, mask| {
            if ROOM.load(Ordering::SeqCst) == 0 {
                return Err(io::Error::from_raw_os_error(28));
            }
            watches.add(path, mask)
        },
        ..Backend::default()
    };
    tokio::time::pause();
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
    trash.wait(3).await;
    ROOM.store(1, Ordering::SeqCst);
    let start = tokio::time::Instant::now();
    while !watched(&trash.files()) {
        assert!(start.elapsed() < Duration::from_secs(40), "never watched");
        sleep(Duration::from_secs(1)).await;
    }
    tokio::time::resume();
    assert_eq!(trash.errors.newest(), "");
    fs::write(trash.files().join("new"), "").unwrap();
    trash.wait(4).await;
}

#[tokio::test(start_paused = true)]
async fn a_data_directory_that_comes_later() {
    let dir = TempDir::new();
    let home = dir.join("later/share");
    let (sender, mut entries) = watch::channel(None);
    let mut task = JoinSet::new();
    let run = follow(
        home.clone(),
        sender,
        ErrorSink::default(),
        Backend::default(),
    );
    task.spawn(async move { drop(run.await) });
    let empty = timeout(DEADLINE, entries.wait_for(|n| *n == Some(0))).await;
    assert!(empty.is_ok_and(|entries| entries.is_ok()));
    fill(&home.join("Trash/files"), 0..2);
    let found = timeout(Duration::from_secs(20), entries.wait_for(|n| *n == Some(2))).await;
    assert!(found.is_ok());
}

/// The path leads elsewhere without an event: as with a disk that is mounted
/// on the trash, or that a link in its place leads to.
#[tokio::test(start_paused = true)]
async fn a_trash_that_changes_without_an_event() {
    use std::os::unix::fs::symlink;
    let mut trash = trash_with(
        |home| symlink("disk/trash", home.join("Trash")).unwrap(),
        Backend::default(),
    );
    trash.wait(0).await;
    // Observation window: the watches are in place.
    sleep(Duration::from_secs(1)).await;
    fs::create_dir(trash.home.join("disk")).unwrap();
    fill(&trash.home.join("first/files"), 0..3);
    symlink("../first", trash.home.join("disk/trash")).unwrap();
    let limit = Duration::from_secs(20);
    let found = timeout(limit, trash.entries.wait_for(|n| *n == Some(3))).await;
    assert!(found.is_ok_and(|n| n.is_ok()), "the target came");
    fill(&trash.home.join("second/files"), 0..5);
    fs::remove_file(trash.home.join("disk/trash")).unwrap();
    symlink("../second", trash.home.join("disk/trash")).unwrap();
    let found = timeout(limit, trash.entries.wait_for(|n| *n == Some(5))).await;
    assert!(found.is_ok_and(|n| n.is_ok()), "another target");
    // And it is watched from then on.
    tokio::time::resume();
    fs::write(trash.home.join("second/files/new"), "").unwrap();
    trash.wait(6).await;
}

/// On a network disk inotify tells nothing of what another machine does.
#[tokio::test(start_paused = true)]
async fn files_that_come_without_an_event() {
    let backend = Backend {
        watch: |watches, _, mask| watches.add("/", mask),
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
    trash.wait(3).await;
    // The clock of the file system goes in steps.
    std::thread::sleep(Duration::from_millis(50));
    fs::write(trash.files().join("new"), "").unwrap();
    let limit = Duration::from_secs(20);
    let found = timeout(limit, trash.entries.wait_for(|n| *n == Some(4))).await;
    assert!(found.is_ok_and(|n| n.is_ok()));
}

#[tokio::test(start_paused = true)]
async fn an_unchanged_trash_is_not_counted_again() {
    static COUNTS: AtomicU32 = AtomicU32::new(0);
    let backend = Backend {
        count: |files| {
            COUNTS.fetch_add(1, Ordering::SeqCst);
            count(files)
        },
        ..Backend::default()
    };
    let mut trash = trash_with(|home| fill(&home.join("Trash/files"), 0..3), backend);
    trash.wait(3).await;
    sleep(Duration::from_secs(1)).await;
    let before = COUNTS.load(Ordering::SeqCst);
    sleep(Duration::from_secs(120)).await;
    assert_eq!(COUNTS.load(Ordering::SeqCst), before);
}

async fn property(client: &Connection, name: &str) -> Option<OwnedValue> {
    let body = (INTERFACE, name);
    let call = client.call_method(
        Some(BUS_NAME),
        OBJECT_PATH,
        Some("org.freedesktop.DBus.Properties"),
        "Get",
        &body,
    );
    let reply = timeout(DEADLINE, call).await.expect("an answer").ok()?;
    reply.body().deserialize().ok()
}

/// The built agent.
#[tokio::test]
async fn serves_the_count_and_names_its_own_program() {
    let dir = TempDir::new();
    let home = dir.join("data home");
    fill(&home.join("Trash/files"), 0..3);
    let bus = Bus::start(&dir);
    // A path as odd as a home directory can be.
    let program = dir
        .create_dir("it's a \"program\"")
        .join("macosglass-agent");
    fs::copy(env!("CARGO_BIN_EXE_macosglass-agent"), &program).unwrap();
    let agent = command(program.to_str().unwrap())
        .args(["--pw-dump", "/usr/bin/true", "--tool-dir"])
        .arg(dir.join("no-tools"))
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", dir.path())
        .env("XDG_DATA_HOME", &home)
        .env("XDG_RUNTIME_DIR", dir.path())
        .env("DBUS_SESSION_BUS_ADDRESS", &bus.address)
        .env("DBUS_SYSTEM_BUS_ADDRESS", &bus.address)
        .spawn()
        .unwrap();
    let _agent = Process(agent);
    let client = bus.connect().await;
    let wait = async |expected: u32| {
        let start = Instant::now();
        loop {
            let ready = property(&client, "Ready").await;
            let entries = property(&client, "TrashCount").await;
            let ready = ready.is_some_and(|ready| bool::try_from(ready).unwrap());
            let entries = entries.map(|entries| u32::try_from(entries).unwrap());
            assert!(!ready || entries.is_some());
            if ready && entries == Some(expected) {
                return;
            }
            assert!(start.elapsed() < DEADLINE, "{ready} {entries:?}");
            sleep(common::STEP).await;
        }
    };
    wait(3).await;
    fs::write(home.join("Trash/files/new"), "").unwrap();
    wait(4).await;
    let named = property(&client, "Program").await.unwrap();
    assert_eq!(String::try_from(named).unwrap(), program.to_str().unwrap());
    let error = property(&client, "LastError").await.unwrap();
    assert_eq!(String::try_from(error).unwrap(), "");
}
