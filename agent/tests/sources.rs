//! The PipeWire and camera sources, with a fake `pw-dump` and temporary `/dev`
//! and `/proc` trees. Nothing here talks to PipeWire or D-Bus.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs::{self, File, Permissions};
use std::io::{self, BufRead, BufReader};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use common::{
    FakePwDump, STEP, TempDir, add_process, alive, current_uid, eventually, remove_process, watched,
};
use inotify::{Inotify, WatchDescriptor, WatchMask, Watches};
use macosglass_agent::services::camera::{self, Backend, CameraConfig};
use macosglass_agent::services::pipewire::{
    self, MAX_OBJECTS, ObjectStore, PipeWireConfig, PwObject, Splitter,
};
use macosglass_agent::supervisor::{ErrorSink, SourceFuture, supervise};
use serde_json::{Value, json};
use tokio::sync::watch;
use tokio::task::JoinHandle;
use tokio::time::timeout;

const DEADLINE: Duration = Duration::from_secs(30);

type Objects = watch::Receiver<Vec<PwObject>>;
type Users = watch::Receiver<Vec<(String, String)>>;

/// A spawned source; dropping it drops the source's future.
struct Task(JoinHandle<()>);

impl Drop for Task {
    fn drop(&mut self) {
        self.0.abort();
    }
}

fn ids(objects: &[PwObject]) -> Vec<u32> {
    objects.iter().map(|object| object.id).collect()
}

/// Fails at once when the source has ended (its sender is gone).
async fn wait_for<T: Clone>(
    rx: &mut watch::Receiver<T>,
    what: &str,
    check: impl FnMut(&T) -> bool,
) -> T {
    match timeout(DEADLINE, rx.wait_for(check)).await {
        Ok(Ok(value)) => value.clone(),
        Ok(Err(_)) => panic!("the source ended while waiting for {what}"),
        Err(_) => panic!("timed out waiting for {what}"),
    }
}

async fn wait_ids(rx: &mut Objects, expected: &[u32]) {
    wait_for(rx, &format!("ids {expected:?}"), |objects| {
        ids(objects) == expected
    })
    .await;
}

async fn until(what: &str, mut check: impl FnMut() -> bool) {
    let waited = timeout(DEADLINE, async {
        while !check() {
            tokio::time::sleep(STEP).await;
        }
    });
    assert!(waited.await.is_ok(), "timed out waiting for {what}");
}

/// A supervised PipeWire source, as the agent runs it.
struct Supervised {
    objects: Objects,
    errors: ErrorSink,
    /// How often the supervisor has started the source.
    runs: Arc<AtomicUsize>,
    task: Task,
}

fn supervised(program: PathBuf, socket: Option<PathBuf>) -> Supervised {
    let (tx, objects) = watch::channel(Vec::new());
    let errors = ErrorSink::default();
    let runs = Arc::new(AtomicUsize::new(0));
    let config = PipeWireConfig { program, socket };
    let counter = Arc::clone(&runs);
    let make = move || -> SourceFuture {
        counter.fetch_add(1, Ordering::SeqCst);
        Box::pin(pipewire::run(
            config.clone(),
            tx.clone(),
            watch::channel(0).0,
        ))
    };
    let sink = errors.clone();
    let task = Task(tokio::spawn(async move {
        supervise("pipewire", make, sink).await;
    }));
    Supervised {
        objects,
        errors,
        runs,
        task,
    }
}

#[test]
fn fake_pw_dump_works() {
    let fake = FakePwDump::new("emit(client(31, 'App'), mic(50, 'App'))\nwait_for('go')\nemit()");
    let mut child = Command::new(fake.program())
        .args(["--monitor", "--no-colors"])
        .stdout(Stdio::piped())
        .spawn()
        .expect("the fake starts");
    fake.signal("go");
    let out = std::io::read_to_string(child.stdout.take().expect("stdout")).expect("output");
    assert!(child.wait().expect("exit").success());
    let documents: Vec<Value> = serde_json::Deserializer::from_str(&out)
        .into_iter()
        .collect::<Result<_, _>>()
        .expect("JSON documents");
    assert_eq!(documents.len(), 2);
    assert_eq!(documents[0][1]["info"]["props"]["application.name"], "App");
    assert_eq!(
        fake.starts(),
        [(
            child.id(),
            vec!["--monitor".to_string(), "--no-colors".to_string()]
        )]
    );
}

#[test]
fn split_documents_any_chunking() {
    let stream = include_bytes!("data/monitor.txt");
    let split = |chunks: &[&[u8]]| -> Vec<Value> {
        let mut splitter = Splitter::default();
        chunks
            .iter()
            .flat_map(|chunk| splitter.push(chunk).expect("within the limit"))
            .map(|document| serde_json::from_slice(&document).expect("one whole document"))
            .collect()
    };

    let expected: Vec<Value> = serde_json::Deserializer::from_slice(stream)
        .into_iter()
        .collect::<Result<_, _>>()
        .expect("the recording is JSON");
    assert_eq!(expected.len(), 5);
    assert_eq!(split(&[stream]), expected);

    for cut in 0..=stream.len() {
        let (head, tail) = stream.split_at(cut);
        assert_eq!(split(&[head, tail]), expected, "cut at byte {cut}");
    }
    let bytes: Vec<&[u8]> = stream.chunks(1).collect();
    assert_eq!(split(&bytes), expected);
}

fn node(id: u32, state: &str, media: &str) -> Value {
    json!({"id": id, "type": "PipeWire:Interface:Node",
           "info": {"state": state, "props": {
               "media.class": "Stream/Input/Audio", "media.name": media}}})
}

#[test]
fn delta_add_change_remove() {
    let mut store = ObjectStore::default();
    let client = json!({"id": 31, "type": "PipeWire:Interface:Client",
                        "info": {"props": {"application.name": "App"}}});

    // Added, out of order: listed in ascending id.
    assert!(store.apply(&json!([node(50, "running", "a"), client])));
    assert_eq!(ids(&store.objects()), [31, 50]);
    assert!(store.apply(&json!([node(40, "running", "b")])));
    assert_eq!(ids(&store.objects()), [31, 40, 50]);

    // The same again changes nothing.
    assert!(!store.apply(&json!([node(50, "running", "a"), client])));

    assert!(store.apply(&json!([node(50, "running", "renamed")])));
    assert_eq!(store.objects()[2].media_name, "renamed");

    // A node that stops running leaves the list, and comes back.
    assert!(store.apply(&json!([node(50, "idle", "renamed")])));
    assert_eq!(ids(&store.objects()), [31, 40]);
    assert!(store.apply(&json!([node(50, "running", "renamed")])));
    assert_eq!(ids(&store.objects()), [31, 40, 50]);

    assert!(store.apply(&json!([{"id": 50, "info": null}])));
    assert_eq!(ids(&store.objects()), [31, 40]);
    assert!(!store.apply(&json!([{"id": 50, "info": null}])));
    assert!(!store.apply(&json!([{"id": 999, "info": null}])));
}

#[test]
fn store_is_bounded() {
    let mut store = ObjectStore::default();
    for id in 0..5000 {
        store.apply(&json!([node(id, "running", "x")]));
    }
    assert_eq!(store.objects().len(), MAX_OBJECTS);
}

#[tokio::test]
async fn oversized_or_broken_document_restarts() {
    // Each bad document also removes the microphone, and that must not be lost.
    let broken = r#"write('[ {"id": 50, "info": nul } ]\n')"#;
    let oversized =
        r#"emit({"id": 50, "info": None}, {"id": 99, "blob": "x" * (17 * 1024 * 1024)})"#;
    for bad in [broken, oversized] {
        let fake = FakePwDump::new(&format!(
            "if RUN == 1:\n    emit(mic(50, 'doomed'))\n    wait_for('go')\n    {bad}\n    stay()\n\
             emit(mic(60, 'after'))\nstay()\n"
        ));
        let mut source = supervised(fake.program(), None);
        wait_ids(&mut source.objects, &[50]).await;

        fake.signal("go");
        wait_ids(&mut source.objects, &[]).await;
        wait_ids(&mut source.objects, &[60]).await;

        let starts = fake.starts();
        assert_eq!(starts.len(), 2);
        until("the first pw-dump to be killed", || !alive(starts[0].0)).await;
    }
}

#[tokio::test]
async fn irrelevant_objects_publish_nothing() {
    let fake = FakePwDump::new(
        r#"
emit(client(31, 'App'), mic(50, 'App', client_id=31))
wait_for('irrelevant')
emit({"id": 60, "type": "PipeWire:Interface:Port", "info": {"props": {"port.name": "in"}}})
emit({"id": 61, "type": "PipeWire:Interface:Link", "info": {"state": "active", "props": {}}})
emit({"id": 62, "type": "PipeWire:Interface:Metadata", "metadata": []})
emit({"id": 60, "info": None}, {"id": 61, "info": None})
emit(node(70, "Audio/Sink", state="idle"))
emit(mic(50, 'App', client_id=31, node_latency="1024/48000"), client(31, 'App'))
touch('irrelevant-sent')
wait_for('relevant')
emit(mic(51, 'Other'))
stay()
"#,
    );
    let mut source = supervised(fake.program(), None);
    wait_ids(&mut source.objects, &[31, 50]).await;
    source.objects.borrow_and_update();

    fake.signal("irrelevant");
    until("the irrelevant documents", || {
        fake.touched("irrelevant-sent")
    })
    .await;
    // Observation window: the absence of a publication.
    let published = timeout(Duration::from_millis(500), source.objects.changed()).await;
    assert!(published.is_err(), "nothing kept changed");

    fake.signal("relevant");
    wait_ids(&mut source.objects, &[31, 50, 51]).await;
}

#[tokio::test]
async fn ordinary_playback_publishes_nothing() {
    let fake = FakePwDump::new(
        r#"
emit(client(31, 'App'), mic(50, 'App', client_id=31))
wait_for('play')
emit(client(32, 'Player'), node(70, "Audio/Sink", node_name="speakers"),
     node(71, "Stream/Output/Audio", client_id=32, media_name="Song"))
emit(node(71, "Stream/Output/Audio", client_id=32, media_name="Next song"))
emit({"id": 71, "info": None}, {"id": 32, "info": None}, {"id": 70, "info": None})
touch('played')
wait_for('record')
emit(mic(51, 'Other'))
stay()
"#,
    );
    let mut source = supervised(fake.program(), None);
    wait_ids(&mut source.objects, &[31, 50]).await;
    source.objects.borrow_and_update();

    fake.signal("play");
    until("the playback", || fake.touched("played")).await;
    // Observation window: the absence of a publication.
    let published = timeout(Duration::from_millis(500), source.objects.changed()).await;
    assert!(published.is_err(), "playback was published");

    fake.signal("record");
    wait_ids(&mut source.objects, &[31, 50, 51]).await;
}

/// A client matters only through the nodes that name it.
#[test]
fn a_client_counts_only_while_a_node_uses_it() {
    let client = |name: &str| {
        json!({"id": 31, "type": "PipeWire:Interface:Client",
               "info": {"props": {"application.name": name}}})
    };
    let mut uses = node(50, "running", "a");
    uses["info"]["props"]["client.id"] = json!(31);
    let mut store = ObjectStore::default();
    assert!(!store.apply(&json!([client("App")])));
    assert!(store.apply(&json!([uses])));
    assert_eq!(ids(&store.objects()), [31, 50]);
    assert!(store.apply(&json!([client("Renamed")])));
    assert!(store.apply(&json!([{"id": 31, "info": null}])));
    // And one that comes after its node.
    assert!(store.apply(&json!([client("Late")])));
}

#[tokio::test]
async fn chatty_stderr_does_not_block() {
    let fake = FakePwDump::new(
        "sys.stderr.write('noise\\n' * 200000)\nsys.stderr.flush()\nemit(mic(50, 'App'))\nstay()\n",
    );
    let mut source = supervised(fake.program(), None);
    wait_ids(&mut source.objects, &[50]).await;
    let pid = fake.starts()[0].0;
    assert_eq!(
        fs::read_link(format!("/proc/{pid}/fd/2")).expect("stderr"),
        Path::new("/dev/null")
    );
}

#[tokio::test]
async fn pipewire_restart_clears() {
    let fake = FakePwDump::new(
        "if RUN == 1:\n    emit(mic(50, 'first'))\n    wait_for('exit')\n    sys.exit(0)\n\
         emit(mic(60, 'second'))\nstay()\n",
    );
    let mut source = supervised(fake.program(), None);
    wait_ids(&mut source.objects, &[50]).await;

    fake.signal("exit");
    wait_ids(&mut source.objects, &[]).await;
    wait_ids(&mut source.objects, &[60]).await;

    let starts = fake.starts();
    assert_eq!(starts.len(), 2);
    for (_, args) in starts {
        assert_eq!(args, ["--monitor", "--no-colors"]);
    }
}

#[tokio::test]
async fn pw_dump_missing() {
    let dir = TempDir::new();
    let source = supervised(dir.join("no-such-pw-dump"), None);
    let window = tokio::time::Instant::now() + Duration::from_secs(2);
    until("an error", || !source.errors.newest().is_empty()).await;
    // Observation window: how often it is tried in the first 2 s.
    tokio::time::sleep_until(window).await;
    let runs = source.runs.load(Ordering::SeqCst);
    assert!((1..=2).contains(&runs), "{runs} starts in 2 s");
    assert!(!source.errors.newest().is_empty());
}

#[tokio::test]
async fn no_socket_no_process() {
    let dir = TempDir::new();
    let socket = dir.join("pipewire-0");
    let fake = FakePwDump::new("emit(mic(50, 'App'))\nstay()\n");
    let mut source = supervised(fake.program(), Some(socket.clone()));
    // Observation window: the first try and the first retry.
    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert!(fake.starts().is_empty(), "started without a socket");
    assert!(!source.task.0.is_finished(), "the source gave up");

    let _listener = UnixListener::bind(&socket).expect("socket");
    wait_ids(&mut source.objects, &[50]).await;
    assert_eq!(fake.starts().len(), 1);
}

#[tokio::test]
async fn child_killed_with_source() {
    let fake = FakePwDump::new("emit(mic(50, 'App'))\nstay()\n");
    let (tx, mut objects) = watch::channel(Vec::new());
    let config = PipeWireConfig {
        program: fake.program(),
        socket: None,
    };
    let task = tokio::spawn(pipewire::run(config, tx, watch::channel(0).0));
    wait_ids(&mut objects, &[50]).await;
    let pid = fake.starts()[0].0;
    assert!(alive(pid));

    task.abort();
    assert!(task.await.expect_err("aborted").is_cancelled());
    until("the child to be gone", || !alive(pid)).await;
}

/// Temporary `/dev` and `/proc`.
struct Trees {
    dir: TempDir,
    dev: PathBuf,
    proc: PathBuf,
}

impl Trees {
    fn new() -> Self {
        let dir = TempDir::new();
        let dev = dir.create_dir("dev");
        let proc = dir.create_dir("proc");
        Self { dir, dev, proc }
    }

    /// A regular file stands in for a camera: inotify reports its open and close.
    fn camera(&self, name: &str) -> PathBuf {
        let path = self.dev.join(name);
        fs::write(&path, "").expect("device");
        path
    }

    fn config(&self) -> CameraConfig {
        CameraConfig {
            proc_root: self.proc.clone(),
            dev_root: self.dev.clone(),
            uid: current_uid(),
        }
    }
}

fn watch_cameras(config: CameraConfig) -> (Task, Users) {
    let (tx, users) = watch::channel(Vec::new());
    let task = Task(tokio::spawn(async move {
        let result = camera::run(config, tx, ErrorSink::default()).await;
        panic!("the camera source ended: {result:?}");
    }));
    (task, users)
}

fn user(comm: &str, device: &Path) -> (String, String) {
    (comm.to_string(), device.to_string_lossy().into_owned())
}

async fn wait_users(rx: &mut Users, expected: &[(String, String)]) {
    wait_for(rx, &format!("users {expected:?}"), |users| {
        users == expected
    })
    .await;
}

async fn until_watched(task: &Task, path: &Path) {
    until(&format!("a watch on {}", path.display()), || {
        assert!(!task.0.is_finished(), "the camera source ended");
        watched(path)
    })
    .await;
}

#[test]
fn fake_watch_probe_sees_inotify_watches() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    assert!(!watched(&device));
    let inotify = inotify::Inotify::init().expect("inotify");
    inotify
        .watches()
        .add(&device, inotify::WatchMask::OPEN)
        .expect("watch");
    assert!(watched(&device));
    drop(inotify);
    assert!(!watched(&device));
}

#[tokio::test]
async fn v4l2_already_open_at_start() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    add_process(&trees.proc, 100, "zoom", &[&device]);
    let (_task, mut users) = watch_cameras(trees.config());
    wait_users(&mut users, &[user("zoom", &device)]).await;
}

#[tokio::test]
async fn v4l2_watch_after_eacces() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    fs::set_permissions(&device, Permissions::from_mode(0o000)).expect("chmod");
    assert!(
        File::open(&device).is_err(),
        "this test needs a user who is not root"
    );
    add_process(&trees.proc, 100, "zoom", &[&device]);
    let (task, mut users) = watch_cameras(trees.config());
    wait_users(&mut users, &[user("zoom", &device)]).await;
    assert!(!watched(&device));

    // What udev does a moment after it creates the node.
    fs::set_permissions(&device, Permissions::from_mode(0o600)).expect("chmod");
    until_watched(&task, &device).await;

    remove_process(&trees.proc, 100);
    drop(File::open(&device).expect("open"));
    wait_users(&mut users, &[]).await;

    add_process(&trees.proc, 101, "cheese", &[&device]);
    let _open = File::open(&device).expect("open");
    wait_users(&mut users, &[user("cheese", &device)]).await;
}

#[tokio::test]
async fn v4l2_open_close() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    let (task, mut users) = watch_cameras(trees.config());
    until_watched(&task, &device).await;

    add_process(&trees.proc, 100, "zoom", &[&device]);
    let open = File::open(&device).expect("open");
    wait_users(&mut users, &[user("zoom", &device)]).await;

    remove_process(&trees.proc, 100);
    drop(open);
    wait_users(&mut users, &[]).await;
}

struct Holder(Child);

impl Drop for Holder {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

// Uses the real /proc (read only), so the kill alone makes the holder disappear.
#[tokio::test]
async fn v4l2_killed_holder() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    let config = CameraConfig {
        proc_root: PathBuf::from("/proc"),
        ..trees.config()
    };
    let (task, mut users) = watch_cameras(config);
    until_watched(&task, &device).await;

    let script =
        "import sys, time\nf = open(sys.argv[1])\nprint('open', flush=True)\ntime.sleep(60)";
    let mut holder = Holder(
        Command::new("/usr/bin/python3")
            .args(["-I", "-c", script])
            .arg(&device)
            .stdout(Stdio::piped())
            .spawn()
            .expect("holder"),
    );
    let mut line = String::new();
    BufReader::new(holder.0.stdout.take().expect("stdout"))
        .read_line(&mut line)
        .expect("holder output");
    assert_eq!(line, "open\n");

    let seen = wait_for(&mut users, "the holder", |users| !users.is_empty()).await;
    assert_eq!(seen.len(), 1);
    assert!(seen[0].0.starts_with("python"), "{seen:?}");
    assert_eq!(seen[0].1, device.to_string_lossy());

    holder.0.kill().expect("kill");
    wait_users(&mut users, &[]).await;
}

#[tokio::test]
async fn camera_hotplug() {
    let trees = Trees::new();
    let (task, mut users) = watch_cameras(trees.config());
    until_watched(&task, &trees.dev).await;

    let device = trees.camera("video1");
    until_watched(&task, &device).await;
    add_process(&trees.proc, 100, "zoom", &[&device]);
    let open = File::open(&device).expect("open");
    wait_users(&mut users, &[user("zoom", &device)]).await;

    remove_process(&trees.proc, 100);
    drop(open);
    wait_users(&mut users, &[]).await;
}

#[test]
fn ignored_daemons() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    // As the kernel reports them: cut to 15 bytes.
    for (pid, comm) in [
        (100, "pipewire"),
        (101, "wireplumber"),
        (102, "kwin_wayland"),
        (103, "xdg-desktop-por"),
        (104, "zoom"),
    ] {
        add_process(&trees.proc, pid, comm, &[&device]);
    }
    // Not camera nodes of this /dev.
    let lookalikes = [
        trees.camera("video0x"),
        trees.camera("videoX"),
        trees.camera("media0"),
        trees.dir.join("video3"),
    ];
    let lookalikes: Vec<&Path> = lookalikes.iter().map(PathBuf::as_path).collect();
    add_process(&trees.proc, 105, "other", &lookalikes);
    fs::create_dir(trees.proc.join("self")).expect("not a pid");

    assert_eq!(camera::scan(&trees.config()), [user("zoom", &device)]);
}

#[test]
fn foreign_uid_ignored() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    add_process(&trees.proc, 100, "zoom", &[&device]);
    assert_eq!(camera::scan(&trees.config()), [user("zoom", &device)]);

    let other = CameraConfig {
        uid: current_uid() + 1,
        ..trees.config()
    };
    assert!(camera::scan(&other).is_empty());
}

#[test]
fn fake_holder_appears_in_proc() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    let holder = Holder(
        Command::new("/usr/bin/python3")
            .args([
                "-I",
                "-c",
                "import sys, time\nf = open(sys.argv[1])\ntime.sleep(60)",
            ])
            .arg(&device)
            .spawn()
            .expect("holder"),
    );
    let fds = format!("/proc/{}/fd", holder.0.id());
    eventually("the holder to open the device", || {
        fs::read_dir(&fds)
            .ok()?
            .filter_map(|entry| fs::read_link(entry.ok()?.path()).ok())
            .any(|target| target == device)
            .then_some(())
    });
}

/// The seconds between the starts of `runs` runs; run `i` fails after
/// `lasting(i)` seconds.
async fn gaps_between_runs(runs: usize, lasting: fn(usize) -> u64) -> Vec<u64> {
    let (tx, mut starts) = tokio::sync::mpsc::unbounded_channel();
    let count = AtomicUsize::new(0);
    let make = move || -> SourceFuture {
        let run = count.fetch_add(1, Ordering::SeqCst);
        let _ = tx.send(tokio::time::Instant::now());
        Box::pin(async move {
            tokio::time::sleep(Duration::from_secs(lasting(run))).await;
            Err("stopped".to_string())
        })
    };
    let _task = Task(tokio::spawn(async move {
        supervise("test", make, ErrorSink::default()).await;
    }));
    let mut gaps = Vec::new();
    let mut previous = starts.recv().await.expect("the first run");
    while gaps.len() + 1 < runs {
        let next = starts.recv().await.expect("the next run");
        gaps.push((next - previous).as_secs_f64().round() as u64);
        previous = next;
    }
    gaps
}

#[tokio::test(start_paused = true)]
async fn backoff_doubles_up_to_60s() {
    let gaps = gaps_between_runs(10, |_| 0).await;
    assert_eq!(gaps, [1, 2, 4, 8, 16, 32, 60, 60, 60]);
}

#[tokio::test(start_paused = true)]
async fn backoff_resets_after_60s_without_a_fault() {
    // Run 4 ends just too early to reset the delay, run 5 just in time.
    let gaps = gaps_between_runs(9, |run| match run {
        4 => 59,
        5 => 60,
        _ => 0,
    })
    .await;
    assert_eq!(gaps, [1, 2, 4, 8, 59 + 16, 60 + 1, 2, 4]);
}

fn watch_cameras_with(config: CameraConfig, errors: ErrorSink, backend: Backend) -> (Task, Users) {
    let (tx, users) = watch::channel(Vec::new());
    let task = Task(tokio::spawn(async move {
        let result = camera::run_with(config, tx, errors, backend).await;
        panic!("the camera source ended: {result:?}");
    }));
    (task, users)
}

async fn scans_every_5s_without(backend: Backend) {
    let trees = Trees::new();
    let device = trees.camera("video0");
    add_process(&trees.proc, 100, "zoom", &[&device]);
    let errors = ErrorSink::default();
    let (_task, mut users) = watch_cameras_with(trees.config(), errors.clone(), backend);
    wait_users(&mut users, &[user("zoom", &device)]).await;
    assert!(!watched(&device));
    until("an error about inotify", || {
        errors.newest().contains("inotify")
    })
    .await;

    // No watch can report these: only the timer finds them.
    remove_process(&trees.proc, 100);
    wait_users(&mut users, &[]).await;
    let scanned = tokio::time::Instant::now();
    add_process(&trees.proc, 101, "cheese", &[&device]);
    wait_users(&mut users, &[user("cheese", &device)]).await;
    let period = scanned.elapsed();
    assert!(
        (Duration::from_secs(4)..Duration::from_secs(6)).contains(&period),
        "scanned after {period:?}"
    );
    assert!(errors.newest().contains("inotify"));
}

#[tokio::test(start_paused = true)]
async fn inotify_instance_limit_scans_every_5s() {
    fn no_instance() -> io::Result<Inotify> {
        Err(io::Error::from_raw_os_error(24)) // EMFILE
    }
    scans_every_5s_without(Backend {
        init: no_instance,
        ..Backend::default()
    })
    .await;
}

#[tokio::test(start_paused = true)]
async fn inotify_watch_limit_scans_every_5s() {
    fn no_watch(_: &mut Watches, _: &Path, _: WatchMask) -> io::Result<WatchDescriptor> {
        Err(io::Error::from_raw_os_error(28)) // ENOSPC
    }
    scans_every_5s_without(Backend {
        watch: no_watch,
        ..Backend::default()
    })
    .await;
}

/// When each scan of the rate limit test began.
static SCANS: Mutex<Vec<tokio::time::Instant>> = Mutex::new(Vec::new());

fn counted_scan(config: &CameraConfig) -> Vec<(String, String)> {
    let now = tokio::time::Instant::now();
    SCANS.lock().expect("lock").push(now);
    camera::scan(config)
}

#[tokio::test(start_paused = true)]
async fn scans_at_most_once_per_250ms_and_after_the_last_event() {
    let trees = Trees::new();
    let device = trees.camera("video0");
    let backend = Backend {
        scan: counted_scan,
        ..Backend::default()
    };
    let (task, mut users) = watch_cameras_with(trees.config(), ErrorSink::default(), backend);
    until_watched(&task, &device).await;
    // Let the scans of the start pass.
    tokio::time::sleep(Duration::from_millis(600)).await;
    SCANS.lock().expect("lock").clear();

    let storm = tokio::time::Instant::now();
    while storm.elapsed() < Duration::from_secs(1) {
        drop(File::open(&device).expect("open"));
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    add_process(&trees.proc, 100, "zoom", &[&device]);
    let last_event = tokio::time::Instant::now();
    let _open = File::open(&device).expect("open");
    wait_users(&mut users, &[user("zoom", &device)]).await;
    // Observation window: no further scans may follow in quick succession.
    tokio::time::sleep(Duration::from_millis(600)).await;

    let scans = SCANS.lock().expect("lock").clone();
    for pair in scans.windows(2) {
        let gap = pair[1] - pair[0];
        assert!(gap >= Duration::from_millis(250), "two scans {gap:?} apart");
    }
    // Events that never stop must not put the scan off for ever.
    let during = scans.iter().filter(|scan| **scan < last_event).count();
    assert!((2..=5).contains(&during), "{during} scans in 1 s of events");
    assert!(
        scans.iter().any(|scan| *scan >= last_event),
        "no scan after the last event"
    );
}
