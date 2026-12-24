//! The history of the built agent on a private bus, with a fake of Plasma's
//! notification server. The agent gets a cleared environment and directories of
//! its own, so it can reach nothing of the real session.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::HashMap;
use std::fs;
use std::future::poll_fn;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::Shutdown;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::sync::mpsc::{Receiver, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use common::{DEADLINE, STEP, TempDir};
use macosglass_agent::bus::BUS_NAME;
use serde_json::{Value, json};
use tokio::time::{sleep, timeout};
use zbus::export::futures_core::Stream;
use zbus::zvariant::{OwnedValue, Value as Variant};
use zbus::{Connection, MatchRule, MessageStream, message};

const PATH: &str = "/org/macosglass/Agent/History";
const INTERFACE: &str = "org.macosglass.Agent.History1";
const SERVICES_PATH: &str = "/org/macosglass/Agent/Services";
const PROPERTIES: &str = "org.freedesktop.DBus.Properties";
const NOT_READY: &str = "org.macosglass.Agent.Error.NotReady";
const BELL: &str = "preferences-desktop-notification-bell";

// Processes.

/// Kills and reaps the process when dropped.
struct Process(Child);

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// A command whose process also dies if the test process is killed.
fn command(program: &str) -> Command {
    let mut command = Command::new("/usr/bin/setpriv");
    command.args(["--pdeathsig", "KILL", program]);
    command
}

/// The lines of a child's output, to read them with a deadline.
fn lines(output: impl std::io::Read + Send + 'static) -> Receiver<String> {
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines().map_while(Result::ok) {
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    rx
}

/// A private bus without any activatable service.
fn start_bus(dir: &TempDir) -> (Process, String) {
    let config = dir.join("bus.conf");
    fs::write(
        &config,
        format!(
            "<busconfig><type>session</type><listen>unix:path={}</listen>\
             <auth>EXTERNAL</auth><policy context='default'>\
             <allow send_destination='*' eavesdrop='true'/><allow eavesdrop='true'/>\
             <allow own='*'/></policy></busconfig>",
            dir.join("bus").display()
        ),
    )
    .expect("bus configuration");
    let mut daemon = Process(
        command("/usr/bin/dbus-daemon")
            .arg(format!("--config-file={}", config.display()))
            .args(["--nofork", "--print-address=1"])
            .stdout(Stdio::piped())
            .spawn()
            .expect("dbus-daemon"),
    );
    let address = lines(daemon.0.stdout.take().expect("stdout"))
        .recv_timeout(DEADLINE)
        .expect("the bus address");
    (daemon, address)
}

/// The fake Plasma, see the role `plasma` in `tests/fake/services.py`.
struct Plasma {
    stdin: ChildStdin,
    replies: Receiver<String>,
    _process: Process,
}

impl Plasma {
    fn start(address: &str, options: Value) -> Self {
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fake/services.py");
        let mut process = Process(
            command("/usr/bin/python3")
                .arg("-I")
                .arg(script)
                .args(["plasma", address, &options.to_string()])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .expect("fake Plasma"),
        );
        let plasma = Self {
            stdin: process.0.stdin.take().expect("stdin"),
            replies: lines(process.0.stdout.take().expect("stdout")),
            _process: process,
        };
        assert_eq!(plasma.reply(), json!({"ready": true}));
        plasma
    }

    fn reply(&self) -> Value {
        let line = self.replies.recv_timeout(DEADLINE).expect("fake reply");
        serde_json::from_str(&line).expect("JSON reply")
    }

    fn send(&mut self, command: Value) -> Value {
        writeln!(self.stdin, "{command}").expect("command");
        self.reply()
    }

    /// Returns once the bus has all of them.
    fn notify(&mut self, messages: &[Value]) {
        self.send(json!({"do": "notify", "messages": messages}));
    }

    /// `Missing` or `Add` from Plasma's connection; `notify` goes out first.
    fn call_agent(&mut self, member: &str, text: &str, notify: &[Value]) -> Result<Value, String> {
        let mut reply = self.send(json!(
            {"do": "call", "member": member, "text": text, "notify": notify}
        ));
        match reply["error"].as_str() {
            Some(error) => Err(error.to_string()),
            None => Ok(reply["value"].take()),
        }
    }

    /// The numbers of `held` that the history lacks.
    fn missing(&mut self, held: &[(u32, u64)]) -> Vec<u32> {
        let answer = self.call_agent("Missing", &json!(held).to_string(), &[]);
        serde_json::from_str(answer.expect("Missing").as_str().expect("s")).expect("numbers")
    }

    /// How many were stored.
    fn add(&mut self, messages: &[Value]) -> u64 {
        let answer = self.call_agent("Add", &json!(messages).to_string(), &[]);
        answer.expect("Add").as_u64().expect("u")
    }

    fn close(&mut self, id: u32) {
        self.send(json!({"do": "close", "id": id}));
    }

    fn closed(&mut self, id: u32, reason: u32) {
        self.send(json!({"do": "closed", "id": id, "reason": reason}));
    }

    fn watchers(&mut self) -> Vec<String> {
        let reply = self.send(json!({"do": "watchers"}));
        serde_json::from_value(reply["watchers"].clone()).expect("names")
    }
}

/// One message, as `Plasma::notify` takes it.
fn note(id: u32, app: &str, summary: &str) -> Value {
    json!({"id": id, "app": app, "summary": summary, "body": "text"})
}

fn with(mut message: Value, more: Value) -> Value {
    let all = message.as_object_mut().expect("object");
    all.extend(more.as_object().expect("object").clone());
    message
}

fn hinted(id: u32, app: &str, summary: &str, hints: Value) -> Value {
    with(note(id, app, summary), json!({"hints": hints}))
}

// The bench.

struct Bench {
    _daemon: Process,
    address: String,
    dir: TempDir,
}

fn bench() -> Bench {
    let dir = TempDir::new();
    for name in ["proc", "dev", "run", "config", "data", "share"] {
        dir.create_dir(name);
    }
    let (daemon, address) = start_bus(&dir);
    Bench {
        _daemon: daemon,
        address,
        dir,
    }
}

impl Bench {
    fn history(&self) -> PathBuf {
        self.dir.join("history")
    }

    /// An agent told nothing about where its history goes.
    fn bare_command(&self) -> Command {
        let mut agent = command(env!("CARGO_BIN_EXE_macosglass-agent"));
        agent
            .arg("--proc-root")
            .arg(self.dir.join("proc"))
            .arg("--dev-root")
            .arg(self.dir.join("dev"))
            .args(["--pw-dump", "/usr/bin/true"])
            // The real audio tools would connect to these buses, too.
            .arg("--tool-dir")
            .arg(self.dir.join("no-tools"))
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", self.dir.path())
            .env("XDG_RUNTIME_DIR", self.dir.join("run"))
            .env("XDG_DATA_HOME", self.dir.join("data"))
            .env("XDG_DATA_DIRS", self.dir.join("share"))
            .env("DBUS_SESSION_BUS_ADDRESS", &self.address)
            .env("DBUS_SYSTEM_BUS_ADDRESS", &self.address);
        agent
    }

    fn agent_command(&self) -> Command {
        let mut agent = self.bare_command();
        agent
            .arg("--history-dir")
            .arg(self.history())
            .arg("--plasma-config")
            .arg(self.dir.join("config"));
        agent
    }

    fn spawn(&self, mut agent: Command) -> Agent {
        let log = self.dir.join("agent.log");
        let file = fs::File::options()
            .create(true)
            .append(true)
            .open(&log)
            .expect("log");
        Agent {
            process: Process(agent.stderr(file).spawn().expect("agent")),
            log,
        }
    }

    fn agent(&self) -> Agent {
        self.spawn(self.agent_command())
    }

    fn plasma(&self) -> Plasma {
        self.plasma_with(json!({}))
    }

    fn plasma_with(&self, options: Value) -> Plasma {
        Plasma::start(&self.address, options)
    }

    async fn client(&self) -> Client {
        let build = zbus::connection::Builder::address(self.address.as_str())
            .expect("address")
            .build();
        let connection = timeout(DEADLINE, build)
            .await
            .expect("connect in time")
            .expect("connect");
        Client { connection }
    }

    /// The fake Plasma, an agent that follows it, and a client.
    async fn ready(&self) -> (Plasma, Agent, Client) {
        let plasma = self.plasma();
        let mut agent = self.agent();
        let client = self.client().await;
        client.wait_ready(&mut agent).await;
        (plasma, agent, client)
    }
}

struct Agent {
    process: Process,
    log: PathBuf,
}

impl Agent {
    fn stderr(&self) -> String {
        fs::read_to_string(&self.log).unwrap_or_default()
    }

    fn check_running(&mut self) {
        if let Some(status) = self.process.0.try_wait().expect("wait") {
            panic!("the agent ended ({status}): {}", self.stderr());
        }
    }

    /// `SIGTERM`, and the exit that follows.
    fn stop(&mut self) -> ExitStatus {
        let status = Command::new("kill")
            .args(["-TERM", &self.process.0.id().to_string()])
            .status()
            .expect("kill");
        assert!(status.success());
        let start = Instant::now();
        loop {
            if let Some(status) = self.process.0.try_wait().expect("wait") {
                return status;
            }
            assert!(start.elapsed() < Duration::from_secs(4), "still running");
            std::thread::sleep(STEP);
        }
    }
}

/// Passes the bytes between the agent and the bus, and can cut the connection
/// on which `RegisterWatcher` went out.
struct Proxy {
    address: String,
    watcher: Arc<Mutex<Vec<UnixStream>>>,
}

fn pump(mut from: UnixStream, mut to: UnixStream, mut seen: impl FnMut(&[u8])) {
    let mut buffer = [0; 4096];
    while let Ok(length) = from.read(&mut buffer) {
        if length == 0 {
            break;
        }
        seen(&buffer[..length]);
        if to.write_all(&buffer[..length]).is_err() {
            break;
        }
    }
    let _ = to.shutdown(Shutdown::Both);
}

impl Proxy {
    fn start(bench: &Bench) -> Self {
        let path = bench.dir.join("proxy");
        let listener = UnixListener::bind(&path).expect("proxy socket");
        let bus = bench.dir.join("bus");
        let watcher = Arc::new(Mutex::new(Vec::new()));
        let marked = Arc::clone(&watcher);
        std::thread::spawn(move || {
            for client in listener.incoming().map_while(Result::ok) {
                let server = UnixStream::connect(&bus).expect("the bus");
                let clone = |stream: &UnixStream| stream.try_clone().expect("clone");
                let (back_from, back_to) = (clone(&server), clone(&client));
                std::thread::spawn(move || pump(back_from, back_to, |_| {}));
                let mut ends = Some([clone(&client), clone(&server)]);
                let marked = Arc::clone(&marked);
                std::thread::spawn(move || {
                    pump(client, server, |bytes| {
                        let registers = bytes
                            .windows(b"RegisterWatcher".len())
                            .any(|part| part == b"RegisterWatcher");
                        if registers && let Some(ends) = ends.take() {
                            marked.lock().expect("lock").extend(ends);
                        }
                    });
                });
            }
        });
        Self {
            address: format!("unix:path={}", path.display()),
            watcher,
        }
    }

    fn cut_the_watcher(&self) {
        let mut watcher = self.watcher.lock().expect("lock");
        assert!(!watcher.is_empty(), "no connection has registered");
        for stream in watcher.drain(..) {
            let _ = stream.shutdown(Shutdown::Both);
        }
    }
}

// The client.

/// Waits until `seen`: what the agent sends arrives when it arrives.
async fn until(agent: &mut Agent, what: &str, mut seen: impl FnMut() -> bool) {
    let start = Instant::now();
    while !seen() {
        agent.check_running();
        assert!(start.elapsed() < DEADLINE, "no {what}: {}", agent.stderr());
        sleep(STEP).await;
    }
}

struct Client {
    connection: Connection,
}

/// The name of the error, or the reply.
type Reply = Result<zbus::Message, String>;

impl Client {
    async fn send<B>(
        &self,
        destination: &str,
        path: &str,
        interface: &str,
        member: &str,
        body: &B,
    ) -> Reply
    where
        B: serde::Serialize + zbus::zvariant::DynamicType,
    {
        let call =
            self.connection
                .call_method(Some(destination), path, Some(interface), member, body);
        let answer = timeout(DEADLINE, call)
            .await
            .unwrap_or_else(|_| panic!("{member} got no answer"));
        answer.map_err(|error| match error {
            zbus::Error::MethodError(name, _, _) => name.to_string(),
            other => other.to_string(),
        })
    }

    async fn call<B>(&self, member: &str, body: &B) -> Reply
    where
        B: serde::Serialize + zbus::zvariant::DynamicType,
    {
        self.send(BUS_NAME, PATH, INTERFACE, member, body).await
    }

    async fn property(
        &self,
        path: &str,
        interface: &str,
        name: &str,
    ) -> Result<OwnedValue, String> {
        let reply = self
            .send(BUS_NAME, path, PROPERTIES, "Get", &(interface, name))
            .await?;
        Ok(reply.body().deserialize().expect("a variant"))
    }

    async fn get(&self, name: &str) -> Result<OwnedValue, String> {
        self.property(PATH, INTERFACE, name).await
    }

    async fn ready(&self) -> bool {
        match self.get("Ready").await {
            Ok(value) => bool::try_from(value).expect("Ready is b"),
            Err(_) => false,
        }
    }

    async fn count(&self) -> u32 {
        u32::try_from(self.get("Messages").await.expect("Messages")).expect("u")
    }

    async fn days(&self) -> u32 {
        let value = self.get("RetentionDays").await.expect("RetentionDays");
        u32::try_from(value).expect("u")
    }

    async fn last_error(&self) -> String {
        let value = self.get("LastError").await.expect("LastError");
        String::try_from(value).expect("s")
    }

    async fn wait_ready(&self, agent: &mut Agent) {
        let start = Instant::now();
        while !self.ready().await {
            agent.check_running();
            assert!(
                start.elapsed() < DEADLINE,
                "the history is not ready: {}",
                agent.stderr()
            );
            sleep(STEP).await;
        }
    }

    async fn wait_count(&self, agent: &mut Agent, count: u32) {
        let start = Instant::now();
        loop {
            agent.check_running();
            let stored = self.count().await;
            if stored == count {
                return;
            }
            assert!(
                start.elapsed() < DEADLINE,
                "{stored} messages, not {count}: {}",
                agent.stderr()
            );
            sleep(STEP).await;
        }
    }

    async fn json<B>(&self, member: &str, body: &B) -> Value
    where
        B: serde::Serialize + zbus::zvariant::DynamicType,
    {
        let reply = self.call(member, body).await.expect(member);
        let text: String = reply.body().deserialize().expect("s");
        serde_json::from_str(&text).expect("JSON")
    }

    async fn groups(&self, limit: u32) -> Value {
        self.json("ListGroups", &(limit,)).await
    }

    async fn page(&self, app: &str, time: u64, id: u64, newer: bool, inclusive: bool) -> Value {
        self.json("ListMessages", &(app, time, id, newer, inclusive, 150u32))
            .await
    }

    /// Every stored message of `app`, newest first.
    async fn all(&self, app: &str) -> Vec<Value> {
        let mut all: Vec<Value> = Vec::new();
        let (mut time, mut id) = (0, 0);
        loop {
            let page = self.page(app, time, id, false, false).await;
            let messages = page["messages"].as_array().expect("messages").clone();
            let Some(last) = messages.last() else {
                return all;
            };
            time = last["timeMs"].as_u64().expect("timeMs");
            id = last["id"].as_u64().expect("id");
            all.extend(messages);
        }
    }

    /// The summaries of every stored message, newest first within each app.
    async fn summaries(&self) -> Vec<String> {
        let groups = self.groups(500).await;
        let mut summaries = Vec::new();
        for group in groups["groups"].as_array().expect("groups") {
            for message in self.all(group["app"].as_str().expect("app")).await {
                summaries.push(message["summary"].as_str().expect("summary").to_string());
            }
        }
        summaries.sort();
        summaries
    }

    async fn delete_all(&self) -> u64 {
        let reply = self.call("DeleteAll", &()).await.expect("DeleteAll");
        reply.body().deserialize().expect("t")
    }

    async fn undo(&self, token: u64) -> bool {
        let reply = self.call("Undo", &(token,)).await.expect("Undo");
        reply.body().deserialize().expect("b")
    }

    async fn set_days(&self, days: u32) -> Result<(), String> {
        self.call("SetRetentionDays", &(days,)).await.map(drop)
    }
}

/// `Changed` numbers and changed properties of the history, as they come.
struct Signals {
    changed: Arc<Mutex<Vec<u32>>>,
    properties: Arc<Mutex<Vec<(String, OwnedValue)>>>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Signals {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn record(bench: &Bench) -> Signals {
    let client = bench.client().await;
    let rule = MatchRule::builder()
        .msg_type(message::Type::Signal)
        .path(PATH)
        .expect("path")
        .build();
    let mut stream = MessageStream::for_match_rule(rule, &client.connection, Some(1024))
        .await
        .expect("match rule");
    let changed = Arc::new(Mutex::new(Vec::new()));
    let properties = Arc::new(Mutex::new(Vec::new()));
    let (numbers, names) = (Arc::clone(&changed), Arc::clone(&properties));
    let task = tokio::spawn(async move {
        let _client = client;
        while let Some(message) = poll_fn(|cx| Pin::new(&mut stream).poll_next(cx)).await {
            let Ok(message) = message else { continue };
            let header = message.header();
            match header.member().map(|member| member.as_str()) {
                Some("Changed") => {
                    let number: u32 = message.body().deserialize().expect("u");
                    numbers.lock().expect("lock").push(number);
                }
                Some("PropertiesChanged") => {
                    let (_, values, _): (String, HashMap<String, OwnedValue>, Vec<String>) =
                        message.body().deserialize().expect("PropertiesChanged");
                    names.lock().expect("lock").extend(values);
                }
                _ => {}
            }
        }
    });
    Signals {
        changed,
        properties,
        task,
    }
}

impl Signals {
    fn changed(&self) -> Vec<u32> {
        self.changed.lock().expect("lock").clone()
    }

    fn properties(&self) -> Vec<String> {
        let changed = self.properties.lock().expect("lock");
        changed.iter().map(|(name, _)| name.clone()).collect()
    }

    /// The values that the property was signalled with, in their order.
    fn values<T: TryFrom<OwnedValue>>(&self, name: &str) -> Vec<T> {
        let changed = self.properties.lock().expect("lock");
        changed
            .iter()
            .filter(|(property, _)| property == name)
            .filter_map(|(_, value)| T::try_from(value.try_clone().ok()?).ok())
            .collect()
    }
}

fn now_ms() -> u64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH).expect("clock");
    u64::try_from(since.as_millis()).expect("millis")
}

fn field<'a>(value: &'a Value, name: &str) -> &'a str {
    value[name]
        .as_str()
        .unwrap_or_else(|| panic!("{name} in {value}"))
}

fn desktop_file(bench: &Bench, name: &str, icon: &str) {
    let dir = bench.dir.join("share/applications");
    fs::create_dir_all(&dir).expect("applications");
    fs::write(
        dir.join(format!("{name}.desktop")),
        format!("[Desktop Entry]\nName={name}\nIcon={icon}\n"),
    )
    .expect("desktop file");
}

// The tests.

#[tokio::test(flavor = "multi_thread")]
async fn stores_what_plasma_shows() {
    let bench = bench();
    desktop_file(&bench, "org.kde.dolphin", "system-file-manager");
    let (mut plasma, mut agent, client) = bench.ready().await;
    let before = now_ms();
    let messages = [
        with(
            hinted(
                1,
                "Dolphin",
                "one",
                json!({"desktop-entry": "org.kde.dolphin"}),
            ),
            json!({"icon": "org.kde.dolphin", "body": "x <b>bold</b>"}),
        ),
        with(
            hinted(
                2,
                "Chat",
                "two",
                json!({"x-kde-origin-name": "web.example"}),
            ),
            json!({"body": "a < b"}),
        ),
        with(
            hinted(3, "Alarm", "three", json!({"urgency": 2})),
            json!({"icon": "dialog-warning", "body": "now"}),
        ),
    ];
    // One at a time, a moment apart: the order of the groups is by time.
    for (i, message) in messages.iter().enumerate() {
        plasma.notify(std::slice::from_ref(message));
        client.wait_count(&mut agent, i as u32 + 1).await;
        sleep(Duration::from_millis(5)).await;
    }
    let after = now_ms();

    let groups = client.groups(50).await;
    let times: Vec<u64> = groups["groups"]
        .as_array()
        .expect("groups")
        .iter()
        .map(|group| group["newest"]["timeMs"].as_u64().expect("timeMs"))
        .collect();
    assert!(
        times.iter().all(|time| (before..=after).contains(time)),
        "{times:?}"
    );
    // Where the ids of this database start: the first message has the next one.
    let first = client.page("org.kde.dolphin\n", 0, 0, false, false).await;
    let base = first["messages"][0]["id"].as_u64().expect("id") - 1;
    assert!((HEARD..1 << 53).contains(&base), "{base}");
    let message = |id: u64,
                   app: &str,
                   name: &str,
                   entry: &str,
                   icon: &str,
                   summary: &str,
                   body: &str,
                   critical: bool,
                   time: u64| {
        json!({"id": base + id, "plasmaId": id, "app": app, "appName": name,
               "desktopEntry": entry, "icon": icon, "summary": summary, "body": body,
               "critical": critical, "timeMs": time, "createdMs": time})
    };
    let alarm = message(
        3,
        "Alarm\n",
        "Alarm",
        "",
        "dialog-warning",
        "three",
        "now",
        true,
        times[0],
    );
    let chat = message(
        2,
        "Chat\nweb.example",
        "Chat",
        "",
        BELL,
        "two",
        "a &lt; b",
        false,
        times[1],
    );
    let dolphin = message(
        1,
        "org.kde.dolphin\n",
        "Dolphin",
        "org.kde.dolphin",
        "org.kde.dolphin",
        "one",
        "x <b>bold</b>",
        false,
        times[2],
    );
    let group = |newest: &Value| json!({"app": newest["app"], "name": newest["appName"], "count": 1, "newest": newest});
    assert_eq!(
        groups,
        json!({"groups": [group(&alarm), group(&chat), group(&dolphin)],
               "total": 3, "messages": 3})
    );
    assert_eq!(
        client.page("Chat\nweb.example", 0, 0, false, false).await,
        json!({"messages": [chat], "newer": 0, "older": 0})
    );

    // A new version of the second one keeps its place in the store.
    plasma.notify(&[with(
        hinted(
            2,
            "Chat",
            "again",
            json!({"x-kde-origin-name": "web.example"}),
        ),
        json!({"replaces": 2, "body": "later"}),
    )]);
    let start = Instant::now();
    let newest = loop {
        let page = client.page("Chat\nweb.example", 0, 0, false, false).await;
        if page["messages"][0]["summary"] == "again" {
            break page["messages"][0].clone();
        }
        assert!(start.elapsed() < DEADLINE, "{page}");
        sleep(STEP).await;
    };
    assert_eq!(newest["id"], base + 2);
    assert_eq!(newest["createdMs"], chat["createdMs"]);
    assert!(newest["timeMs"].as_u64() > chat["timeMs"].as_u64());
    assert_eq!(client.count().await, 3);
    let newer = client
        .call("CountNewer", &(times[0], base + 3))
        .await
        .expect("CountNewer");
    assert_eq!(newer.body().deserialize::<u32>().expect("u"), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn keeps_the_order_of_a_burst() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let messages: Vec<Value> = (1..=1500)
        .map(|n| {
            with(
                note(n, "Burst", &n.to_string()),
                json!({"close": n % 10 == 0}),
            )
        })
        .collect();
    plasma.notify(&messages);
    client.wait_count(&mut agent, 1350).await;

    let stored = client.all("Burst\n").await;
    let ids: Vec<u64> = stored
        .iter()
        .map(|m| m["id"].as_u64().expect("id"))
        .collect();
    assert!(
        ids.windows(2).all(|pair| pair[0] > pair[1]),
        "ids out of order"
    );
    let sent: Vec<String> = (1..=1500)
        .rev()
        .filter(|n| n % 10 != 0)
        .map(|n| n.to_string())
        .collect();
    let kept: Vec<&str> = stored.iter().map(|m| field(m, "summary")).collect();
    assert_eq!(kept, sent);
}

#[tokio::test(flavor = "multi_thread")]
async fn expired_stays_dismissed_goes() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[
        note(1, "App", "expired"),
        note(2, "App", "dismissed"),
        note(3, "App", "closed"),
    ]);
    client.wait_count(&mut agent, 3).await;
    plasma.closed(1, 1);
    plasma.closed(2, 2);
    plasma.closed(3, 3);
    // Something behind them, to know that they were seen.
    plasma.notify(&[note(4, "App", "marker")]);
    client.wait_count(&mut agent, 2).await;
    assert_eq!(client.summaries().await, ["expired", "marker"]);
    // Closed by the app: the call and the signal.
    plasma.close(1);
    client.wait_count(&mut agent, 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn transient_and_excluded_apps_are_not_stored() {
    let bench = bench();
    desktop_file(&bench, "org.kde.x", "x");
    let settings = bench.dir.join("config/plasmanotifyrc");
    fs::write(
        &settings,
        "[Applications][org.kde.x]\nShowInHistory=false\n[Services][y]\nShowInHistory=false\n",
    )
    .expect("settings");
    let (mut plasma, mut agent, client) = bench.ready().await;
    let four = |round: &str, id: u32| {
        [
            hinted(
                id,
                "T",
                &format!("transient {round}"),
                json!({"transient": true}),
            ),
            hinted(
                id + 1,
                "X",
                &format!("x {round}"),
                json!({"desktop-entry": "org.kde.x"}),
            ),
            hinted(
                id + 2,
                "Y",
                &format!("y {round}"),
                json!({"x-kde-appname": "y"}),
            ),
            hinted(
                id + 3,
                "Z",
                &format!("z {round}"),
                json!({"x-kde-appname": "z"}),
            ),
        ]
    };
    plasma.notify(&four("1", 10));
    client.wait_count(&mut agent, 1).await;
    assert_eq!(client.summaries().await, ["z 1"]);

    // Replaced, as KConfig writes it.
    let new = bench.dir.join("config/new");
    fs::write(&new, "[Services][z]\nShowInHistory=false\n").expect("settings");
    fs::rename(&new, &settings).expect("rename");
    plasma.notify(&four("2", 20));
    client.wait_count(&mut agent, 3).await;
    assert_eq!(client.summaries().await, ["x 2", "y 2", "z 1"]);

    fs::remove_file(&settings).expect("remove");
    plasma.notify(&four("3", 30));
    client.wait_count(&mut agent, 6).await;
    assert_eq!(
        client.summaries().await,
        ["x 2", "x 3", "y 2", "y 3", "z 1", "z 3"]
    );
    assert_eq!(client.last_error().await, "");

    // No directory at all.
    assert!(agent.stop().success());
    fs::remove_dir_all(bench.dir.join("config")).expect("remove");
    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    plasma.notify(&four("4", 40));
    client.wait_count(&mut agent, 9).await;
    assert_eq!(client.last_error().await, "");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_that_turns_transient_goes() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "one"), note(2, "App", "two")]);
    client.wait_count(&mut agent, 2).await;
    plasma.notify(&[with(
        hinted(1, "App", "now transient", json!({"transient": true})),
        json!({"replaces": 1}),
    )]);
    client.wait_count(&mut agent, 1).await;
    assert_eq!(client.summaries().await, ["two"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn numbers_are_cleared_when_plasma_restarts() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "old")]);
    client.wait_count(&mut agent, 1).await;
    drop(plasma);
    // It stays ready, and keeps what it has, while there is no Plasma.
    sleep(Duration::from_millis(200)).await;
    assert!(client.ready().await);
    assert_eq!(
        client.page("App\n", 0, 0, false, false).await["messages"][0]["plasmaId"],
        1
    );

    let mut plasma = bench.plasma();
    let start = Instant::now();
    while plasma.watchers().is_empty() {
        assert!(start.elapsed() < DEADLINE, "not registered again");
        sleep(STEP).await;
    }
    plasma.notify(&[note(1, "App", "new")]);
    client.wait_count(&mut agent, 2).await;
    let page = client.page("App\n", 0, 0, false, false).await;
    assert_eq!(page["messages"][0]["plasmaId"], 1);
    assert_eq!(page["messages"][1]["plasmaId"], 0);
    plasma.closed(1, 2);
    client.wait_count(&mut agent, 1).await;
    assert_eq!(client.summaries().await, ["old"]);
    assert!(client.ready().await);
}

#[tokio::test(flavor = "multi_thread")]
async fn strangers_are_not_believed() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "real")]);
    client.wait_count(&mut agent, 1).await;
    let watcher = plasma.watchers().remove(0);

    let hints: HashMap<&str, Variant<'_>> = HashMap::new();
    let actions: Vec<&str> = Vec::new();
    let body = (
        7u32, "App", 0u32, "", "forged", "text", actions, hints, 0i32,
    );
    let answer = client
        .send(
            &watcher,
            "/NotificationWatcher",
            "org.kde.NotificationWatcher",
            "Notify",
            &body,
        )
        .await;
    assert!(answer.is_err(), "a stranger was answered");
    let answer = client
        .send(
            &watcher,
            "/NotificationWatcher",
            "org.kde.NotificationWatcher",
            "CloseNotification",
            &(1u32,),
        )
        .await;
    assert!(answer.is_err());
    client
        .connection
        .emit_signal(
            Some(watcher.as_str()),
            "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications",
            "NotificationClosed",
            &(1u32, 2u32),
        )
        .await
        .expect("signal");

    plasma.notify(&[note(2, "App", "marker")]);
    client.wait_count(&mut agent, 2).await;
    assert_eq!(client.summaries().await, ["marker", "real"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn plasma_starts_later_than_the_agent() {
    let bench = bench();
    let mut agent = bench.agent();
    let client = bench.client().await;
    let start = Instant::now();
    while client.get("Ready").await.is_err() {
        assert!(start.elapsed() < DEADLINE, "no object: {}", agent.stderr());
        agent.check_running();
        sleep(STEP).await;
    }
    sleep(Duration::from_millis(500)).await;
    assert!(!client.ready().await);
    assert_eq!(
        client.call("ListGroups", &(1u32,)).await.err().as_deref(),
        Some(NOT_READY)
    );

    let mut plasma = bench.plasma();
    client.wait_ready(&mut agent).await;
    plasma.notify(&[note(1, "App", "first")]);
    client.wait_count(&mut agent, 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_registration_is_tried_again() {
    let bench = bench();
    // The name is there before the object, as at the start of plasmashell.
    let mut plasma = bench.plasma_with(json!({"export_after": 1.5}));
    let mut agent = bench.agent();
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;
    plasma.notify(&[note(1, "App", "first")]);
    client.wait_count(&mut agent, 1).await;
    assert_eq!(client.last_error().await, "");
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_left_of_refused_registrations() {
    let bench = bench();
    let _plasma = bench.plasma_with(json!({"no_watcher": true}));
    let mut agent = bench.agent();
    let client = bench.client().await;
    let bus = zbus::fdo::DBusProxy::new(&client.connection)
        .await
        .expect("bus proxy");
    // Tries at 0, 1, 3 and 7 s, each with a connection of its own.
    let mut counts = Vec::new();
    for pause in [2000, 6000] {
        sleep(Duration::from_millis(pause)).await;
        agent.check_running();
        let names = bus.list_names().await.expect("names");
        counts.push(names.iter().filter(|name| name.starts_with(':')).count());
    }
    // One more while a try is under way; each try that stayed would add one.
    assert!(counts[1] <= counts[0] + 1, "{counts:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_watcher_that_is_cut_off_is_not_ready() {
    let bench = bench();
    let mut plasma = bench.plasma();
    let proxy = Proxy::start(&bench);
    let mut command = bench.agent_command();
    command.env("DBUS_SESSION_BUS_ADDRESS", &proxy.address);
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;
    let signals = record(&bench).await;

    proxy.cut_the_watcher();
    until(&mut agent, "Ready false and true again", || {
        signals.values::<bool>("Ready") == [false, true]
    })
    .await;
    // The new connection is heard.
    plasma.notify(&[note(1, "App", "after")]);
    client.wait_count(&mut agent, 1).await;
}

/// The agent reads files that senders and settings name; none of them may keep
/// it from answering.
#[tokio::test(flavor = "multi_thread")]
async fn slow_files_do_not_hold_up_the_agent() {
    let bench = bench();
    // Opening a pipe that nobody writes to never returns.
    let made = Command::new("/usr/bin/mkfifo")
        .arg(bench.dir.join("config/plasmanotifyrc"))
        .status()
        .expect("mkfifo");
    assert!(made.success());
    let (mut plasma, mut agent, client) = bench.ready().await;
    let burst: Vec<Value> = (1..=2000)
        .map(|id| {
            let hints = json!({"desktop-entry": "com.example.unknown"});
            hinted(id, "App", "one of many", hints)
        })
        .collect();
    plasma.notify(&burst);
    let services = "org.macosglass.Agent.Services1";
    client
        .send(BUS_NAME, SERVICES_PATH, services, "Refresh", &())
        .await
        .expect("Refresh");
    client.call("ListGroups", &(10_u32,)).await.expect("groups");
    client.wait_count(&mut agent, 2000).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn agent_restarts_with_the_same_plasma() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "one"), note(2, "App", "two")]);
    client.wait_count(&mut agent, 2).await;
    assert!(agent.stop().success());

    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    let page = client.page("App\n", 0, 0, false, false).await;
    assert_eq!(page["messages"][0]["plasmaId"], 2);
    assert_eq!(page["messages"][1]["plasmaId"], 1);
    // Plasma forgot the old connection and knows the new one.
    assert_eq!(plasma.watchers().len(), 2);
    plasma.closed(2, 2);
    client.wait_count(&mut agent, 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn clear_takes_what_came_before() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let long = "x".repeat(4000);
    let messages: Vec<Value> = (1..=50)
        .map(|n| with(note(n, "App", "before"), json!({"body": long})))
        .collect();
    for round in 0..5 {
        plasma.notify(&messages);
        let token = client.delete_all().await;
        assert!(token > 0, "round {round}");
        assert_eq!(client.count().await, 0, "round {round}");
        sleep(Duration::from_millis(300)).await;
        assert_eq!(client.count().await, 0, "round {round}");
    }
    plasma.notify(&[note(51, "App", "after")]);
    client.wait_count(&mut agent, 1).await;
    assert_eq!(client.summaries().await, ["after"]);
}

/// The worker is held by another writer: what Plasma says after the call has
/// reached the agent is waiting when the worker comes to the call.
#[tokio::test(flavor = "multi_thread")]
async fn clear_takes_nothing_heard_after_the_call() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "one")]);
    client.wait_count(&mut agent, 1).await;

    let database = bench.history().join("history.db");
    let writer = rusqlite::Connection::open(database).expect("the database");
    writer.execute_batch("BEGIN IMMEDIATE").expect("locked");
    plasma.notify(&[note(2, "App", "two")]);
    sleep(Duration::from_millis(300)).await;
    let clear = tokio::spawn({
        let connection = client.connection.clone();
        async move { Client { connection }.delete_all().await }
    });
    sleep(Duration::from_millis(300)).await;
    plasma.notify(&[
        note(3, "App", "three"),
        with(note(1, "App", "one again"), json!({"replaces": 1})),
    ]);
    sleep(Duration::from_millis(100)).await;
    writer.execute_batch("COMMIT").expect("released");

    assert!(clear.await.expect("DeleteAll") > 0);
    client.wait_count(&mut agent, 2).await;
    // Past the time of Undo.
    sleep(Duration::from_millis(8500)).await;
    let mut left = client.summaries().await;
    left.sort();
    assert_eq!(left, ["one again", "three"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn changed_is_coalesced() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let signals = record(&bench).await;
    let messages: Vec<Value> = (1..=1000).map(|n| note(n, "App", "n")).collect();
    let start = Instant::now();
    plasma.send(json!({"do": "notify", "messages": messages, "seconds": 2}));
    client.wait_count(&mut agent, 1000).await;
    until(&mut agent, "Changed(1000)", || {
        signals.changed().last() == Some(&1000)
    })
    .await;
    // At most one in 250 ms, however long it all took.
    let most = start.elapsed().as_millis() / 250 + 2;
    let seen = signals.changed();
    assert!(seen.len() >= 2, "{seen:?}");
    assert!(seen.len() as u128 <= most, "{most} at most: {seen:?}");
    assert!(signals.properties().contains(&"Messages".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn undo_within_the_time_and_not_after() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let messages: Vec<Value> = (1..=5).map(|n| note(n, "App", "n")).collect();
    plasma.notify(&messages);
    plasma.notify(&[note(6, "Other", "other")]);
    client.wait_count(&mut agent, 6).await;

    let token = client.delete_all().await;
    assert_eq!(client.count().await, 0);
    sleep(Duration::from_secs(1)).await;
    assert!(client.undo(token).await);
    assert_eq!(client.count().await, 6);
    assert!(!client.undo(token).await, "twice");

    let signals = record(&bench).await;
    let reply = client
        .call("DeleteGroup", &("App\n",))
        .await
        .expect("DeleteGroup");
    let token: u64 = reply.body().deserialize().expect("t");
    assert_eq!(client.count().await, 1);
    until(&mut agent, "Changed(1)", || {
        signals.changed().last() == Some(&1)
    })
    .await;
    let said = signals.changed();
    sleep(Duration::from_millis(8500)).await;
    assert!(!client.undo(token).await);
    assert_eq!(client.count().await, 1);
    // Purging shows nothing new.
    assert_eq!(signals.changed(), said);

    let id = client.page("Other\n", 0, 0, false, false).await["messages"][0]["id"]
        .as_u64()
        .expect("id");
    client.call("Delete", &(id,)).await.expect("Delete");
    assert_eq!(client.count().await, 0);
    // Nothing there: no token.
    assert_eq!(client.delete_all().await, 0);
    assert!(!client.undo(0).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn retention_is_kept() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let signals = record(&bench).await;
    assert_eq!(client.days().await, 7);
    plasma.notify(&[note(1, "App", "one")]);
    client.wait_count(&mut agent, 1).await;

    let said = || signals.values::<u32>("RetentionDays");
    client.set_days(0).await.expect("0 days");
    until(&mut agent, "0 days", || said() == [0]).await;
    assert_eq!(client.days().await, 0);
    assert_eq!(client.count().await, 0);
    assert!(client.ready().await);
    plasma.notify(&[note(2, "App", "two")]);
    sleep(Duration::from_millis(400)).await;
    assert_eq!(client.count().await, 0);

    assert!(client.set_days(31).await.is_err());
    assert_eq!(client.days().await, 0);
    // One after the other is told: two set at once would be told as one.
    let mut all = vec![0];
    for days in [30, 7, 12] {
        client.set_days(days).await.expect("days");
        assert_eq!(client.days().await, days);
        all.push(days);
        until(&mut agent, "the days", || said() == all).await;
    }

    assert!(agent.stop().success());
    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    assert_eq!(client.days().await, 12);
}

#[tokio::test(flavor = "multi_thread")]
async fn limits_are_kept() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let mut messages: Vec<Value> = (1..=600)
        .map(|n| note(n, &format!("App{n}"), "one"))
        .collect();
    messages.extend((601..=800).map(|n| note(n, "Big", "big")));
    plasma.notify(&messages);
    client.wait_count(&mut agent, 800).await;

    let groups = client.groups(10_000).await;
    assert_eq!(groups["groups"].as_array().expect("groups").len(), 500);
    assert_eq!(groups["total"], 601);
    assert_eq!(groups["messages"], 800);
    let none = client.groups(0).await;
    assert_eq!(none["groups"], json!([]));

    let page = client
        .json(
            "ListMessages",
            &("Big\n", 0u64, 0u64, false, false, 10_000u32),
        )
        .await;
    assert_eq!(page["messages"].as_array().expect("messages").len(), 150);
    assert_eq!(page["older"], 50);
    let page = client
        .json("ListMessages", &("Big\n", 0u64, 0u64, false, false, 0u32))
        .await;
    assert_eq!(page["messages"], json!([]));

    for (time, id) in [(u64::MAX, 1u64), (1, u64::MAX)] {
        let answer = client
            .call("ListMessages", &("Big\n", time, id, false, false, 1u32))
            .await;
        assert!(answer.is_err(), "{time} {id}");
        assert!(client.call("CountNewer", &(time, id)).await.is_err());
    }
    assert!(client.call("Delete", &(u64::MAX,)).await.is_err());
    assert!(client.call("Undo", &(u64::MAX,)).await.is_err());
    assert_eq!(client.count().await, 800);
}

/// A message as the Center hands it over.
fn held(id: u32, app: &str, summary: &str, time: u64) -> Value {
    json!({
        "plasmaId": id, "appName": app, "desktopEntry": "", "notifyRc": "", "origin": "",
        "icon": "", "summary": summary, "body": "text", "critical": false,
        "timeMs": time, "createdMs": time,
    })
}

/// Above this the ids of heard messages count, the first one more.
const HEARD: u64 = 1 << 52;
const INVALID: &str = "org.macosglass.Agent.Error.InvalidArgs";

/// The time, and a moment later another one.
fn tick() -> u64 {
    let now = now_ms();
    std::thread::sleep(Duration::from_millis(5));
    now
}

#[tokio::test(flavor = "multi_thread")]
async fn what_the_agent_missed_is_filled_in() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let mut times = vec![tick()];
    plasma.notify(&[note(1, "App", "one")]);
    client.wait_count(&mut agent, 1).await;
    assert!(agent.stop().success());
    for (number, summary) in [(2, "two"), (3, "three"), (4, "four")] {
        times.push(tick());
        plasma.notify(&[note(number, "App", summary)]);
    }

    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    times.push(tick());
    plasma.notify(&[note(5, "App", "five")]);
    client.wait_count(&mut agent, 2).await;

    // What Plasma holds, newest first.
    let held_by_plasma: Vec<(u32, u64)> = (1..=5).rev().zip(times.iter().rev().copied()).collect();
    assert_eq!(plasma.missing(&held_by_plasma), [4, 3, 2]);
    let messages = [
        held(4, "App", "four", times[3]),
        held(3, "App", "three", times[2]),
        held(2, "App", "two", times[1]),
    ];
    assert_eq!(plasma.add(&messages), 3);
    assert_eq!(plasma.add(&messages), 0);
    assert_eq!(plasma.missing(&held_by_plasma), [] as [u32; 0]);
    let listed: Vec<(u64, String)> = client
        .all("App\n")
        .await
        .iter()
        .map(|m| (m["plasmaId"].as_u64().unwrap(), field(m, "summary").into()))
        .collect();
    let expected = [
        (5, "five"),
        (4, "four"),
        (3, "three"),
        (2, "two"),
        (1, "one"),
    ];
    assert_eq!(listed, expected.map(|(n, s)| (n, s.to_string())));
    assert_eq!(client.count().await, 5);
    plasma.closed(3, 2);
    client.wait_count(&mut agent, 4).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn what_plasma_closed_a_moment_ago_is_not_added() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    // Dismissed, closed by its app, and expired.
    for (number, reason) in [(6, 2), (7, 3), (8, 1)] {
        plasma.closed(number, reason);
    }
    let now = now_ms();
    assert_eq!(plasma.missing(&[(6, now), (7, now), (8, now)]), [8]);
    let messages = [6, 7, 8].map(|number| held(number, "App", "one", now));
    assert_eq!(plasma.add(&messages), 1);
    // The number is given to a new message.
    plasma.notify(&[note(7, "App", "new")]);
    client.wait_count(&mut agent, 2).await;
}

/// Another Center can still fill in what was cleared on one of them.
#[tokio::test(flavor = "multi_thread")]
async fn what_was_cleared_before_a_restart_is_not_added() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    plasma.notify(&[note(1, "App", "one"), note(2, "App", "two")]);
    client.wait_count(&mut agent, 2).await;
    client.call("DeleteAll", &()).await.expect("DeleteAll");
    // While Undo is still there.
    assert!(agent.stop().success());
    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    let now = now_ms();
    assert_eq!(plasma.missing(&[(1, now), (2, now)]), [] as [u32; 0]);
    let messages = [1, 2].map(|number| held(number, "App", "one", now));
    assert_eq!(plasma.add(&messages), 0);
    assert_eq!(client.count().await, 0);
    // Plasma has another one under the second number, replaced meanwhile.
    let later = now + 5000;
    assert_eq!(plasma.missing(&[(1, now), (2, later)]), [2]);
    assert_eq!(plasma.add(&[held(2, "App", "replaced", later)]), 1);
    plasma.notify(&[note(1, "App", "new")]);
    client.wait_count(&mut agent, 2).await;
    let mut left = client.summaries().await;
    left.sort();
    assert_eq!(left, ["new", "replaced"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_notification_server_may_add() {
    let bench = bench();
    let (mut plasma, _agent, client) = bench.ready().await;
    let messages = json!([held(7, "App", "one", now_ms())]).to_string();
    for text in ["[]", messages.as_str()] {
        let answer = client.call("Add", &(text,)).await;
        assert_eq!(answer.err().as_deref(), Some(INVALID), "{text}");
    }
    assert_eq!(client.count().await, 0);
    // Comparing says nothing that `ListMessages` does not.
    let reply = client
        .call("Missing", &("[[7,1]]",))
        .await
        .expect("Missing");
    let numbers: String = reply.body().deserialize().expect("s");
    assert_eq!(numbers, "[]");
    assert_eq!(plasma.call_agent("Add", &messages, &[]), Ok(json!(1)));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_step_that_is_not_of_the_form_is_refused() {
    let bench = bench();
    let (mut plasma, _agent, client) = bench.ready().await;
    let now = now_ms();
    let far = now + 120_000;
    let pairs = |count: u64| json!((1..=count).map(|n| (n, now)).collect::<Vec<_>>()).to_string();
    let held_numbers = [
        String::new(),
        "{}".to_string(),
        "[1]".to_string(),
        "[[1]]".to_string(),
        format!("[[1,{now},3]]"),
        format!("[[-1,{now}]]"),
        format!("[[0,{now}]]"),
        format!("[[1,{far}]]"),
        pairs(51),
    ];
    for text in &held_numbers {
        let answer = client.call("Missing", &(text,)).await;
        assert_eq!(answer.err().as_deref(), Some(INVALID), "{text}");
    }
    assert_eq!(plasma.missing(&[]), [] as [u32; 0]);
    assert_eq!(
        plasma.missing(&[(1, now + 30_000), (2, now)]),
        [1, 2],
        "a little ahead is now"
    );
    assert!(client.call("Missing", &(pairs(50),)).await.is_ok());

    let good = held(1, "App", "one", now);
    let many: Vec<Value> = (1..=51).map(|n| held(n, "App", "many", now)).collect();
    let mut short = good.clone();
    short.as_object_mut().expect("object").remove("origin");
    let messages = [
        json!("no list"),
        json!([1]),
        json!([short]),
        json!([with(good.clone(), json!({"more": 1}))]),
        json!([with(good.clone(), json!({"plasmaId": 0}))]),
        json!([with(good.clone(), json!({"timeMs": far}))]),
        json!([with(good.clone(), json!({"createdMs": far}))]),
        json!([with(good.clone(), json!({"critical": 1}))]),
        json!([good, with(good.clone(), json!({"plasmaId": 0}))]),
        json!(many),
    ];
    for text in messages.iter().map(Value::to_string) {
        let answer = plasma.call_agent("Add", &text, &[]);
        assert_eq!(answer, Err(INVALID.to_string()), "{text}");
    }
    assert_eq!(client.count().await, 0);
    assert_eq!(plasma.add(&many[..50]), 50);
}

#[tokio::test(flavor = "multi_thread")]
async fn added_while_the_same_message_arrives_is_one_row() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    for number in 1..=40 {
        let message = held(number, "App", "one", now_ms());
        let text = json!([message]).to_string();
        let arriving = [note(number, "App", "one")];
        assert_eq!(plasma.call_agent("Add", &text, &arriving), Ok(json!(0)));
    }
    client.wait_count(&mut agent, 40).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn pages_and_new_messages_are_served_between_the_steps() {
    const STEPS: u32 = 20;
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let now = now_ms();
    let long = "a <b>line</b> of text ".repeat(200);
    let texts: Vec<String> = (0..STEPS)
        .map(|step| {
            let messages: Vec<Value> = (0..50)
                .map(|n| {
                    let number = 1000 + step * 50 + n;
                    let message = held(number, "Big", "missed", now - u64::from(number));
                    with(message, json!({"body": long}))
                })
                .collect();
            json!(messages).to_string()
        })
        .collect();
    let live: Vec<Value> = (1..=STEPS).map(|n| note(n, "Live", "live")).collect();
    let command = json!({"do": "steps", "texts": texts, "between": live});
    writeln!(plasma.stdin, "{command}").expect("command");

    let total = |page: &Value| {
        let shown = page["messages"].as_array().expect("messages").len() as u64;
        shown + page["older"].as_u64().expect("older")
    };
    let mut seen = Vec::new();
    let mut slowest = Duration::ZERO;
    let start = Instant::now();
    let done = loop {
        if let Ok(line) = plasma.replies.try_recv() {
            break serde_json::from_str::<Value>(&line).expect("JSON reply");
        }
        assert!(start.elapsed() < DEADLINE, "the steps do not end");
        let asked = Instant::now();
        let big = client
            .json("ListMessages", &("Big\n", 0u64, 0u64, false, false, 1u32))
            .await;
        slowest = slowest.max(asked.elapsed());
        let live = client
            .json("ListMessages", &("Live\n", 0u64, 0u64, false, false, 1u32))
            .await;
        seen.push((total(&big), total(&live)));
    };
    assert_eq!(done["answers"], json!(vec![json!({"value": 50}); 20]));
    let step = done["seconds"]
        .as_array()
        .expect("seconds")
        .iter()
        .map(|seconds| Duration::from_secs_f64(seconds.as_f64().expect("seconds")))
        .max()
        .expect("steps");
    println!(
        "slowest page {slowest:?}, slowest step {step:?}, {} pages",
        seen.len()
    );
    // Two steps, and room for a machine with other work.
    assert!(
        slowest <= 2 * step + Duration::from_millis(100),
        "{slowest:?}, steps of {step:?}"
    );
    let half = u64::from(STEPS * 50);
    assert!(
        seen.iter()
            .any(|(big, live)| *big > 0 && *big < half && *live > 0),
        "{seen:?}"
    );
    client.wait_count(&mut agent, STEPS * 51).await;
}

/// Every method, to see how each answers.
async fn every_method(client: &Client) -> Vec<(&'static str, Option<String>)> {
    vec![
        (
            "ListGroups",
            client.call("ListGroups", &(1u32,)).await.err(),
        ),
        (
            "ListMessages",
            client
                .call("ListMessages", &("a", 0u64, 0u64, false, false, 1u32))
                .await
                .err(),
        ),
        (
            "CountNewer",
            client.call("CountNewer", &(0u64, 0u64)).await.err(),
        ),
        ("Delete", client.call("Delete", &(1u64,)).await.err()),
        (
            "DeleteGroup",
            client.call("DeleteGroup", &("a",)).await.err(),
        ),
        ("DeleteAll", client.call("DeleteAll", &()).await.err()),
        ("Undo", client.call("Undo", &(1u64,)).await.err()),
        ("SetRetentionDays", client.set_days(7).await.err()),
        ("Missing", client.call("Missing", &("[]",)).await.err()),
    ]
}

/// The history says it is not ready, and why; System Services works on.
async fn assert_not_ready(bench: &Bench, mut agent: Agent, why: &str) -> Agent {
    let client = bench.client().await;
    let start = Instant::now();
    loop {
        agent.check_running();
        let services = client
            .property(SERVICES_PATH, "org.macosglass.Agent.Services1", "Ready")
            .await;
        let ready = services.ok().and_then(|value| bool::try_from(value).ok());
        if ready == Some(true) && client.last_error().await.contains(why) {
            break;
        }
        assert!(
            start.elapsed() < DEADLINE,
            "LastError {:?}: {}",
            client.last_error().await,
            agent.stderr()
        );
        sleep(STEP).await;
    }
    assert!(!client.ready().await);
    for (method, error) in every_method(&client).await {
        assert_eq!(error.as_deref(), Some(NOT_READY), "{method}");
    }
    let state = client
        .property(SERVICES_PATH, "org.macosglass.Agent.Services1", "State")
        .await
        .expect("State");
    let state: Value = serde_json::from_str(&String::try_from(state).expect("s")).expect("JSON");
    assert_eq!(state["ok"], true);
    agent
}

#[tokio::test(flavor = "multi_thread")]
async fn not_ready_without_a_place_to_store() {
    use std::os::unix::fs::PermissionsExt;

    let bench = bench();
    let locked = bench.dir.create_dir("locked");
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o500)).expect("mode");
    let _plasma = bench.plasma();
    let mut agent = bench.bare_command();
    agent
        .arg("--history-dir")
        .arg(locked.join("history"))
        .arg("--plasma-config")
        .arg(bench.dir.join("config"));
    let agent = bench.spawn(agent);
    assert_not_ready(&bench, agent, "history").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn not_ready_with_a_plasma_that_takes_no_watcher() {
    let bench = bench();
    let mut plasma = bench.plasma_with(json!({"no_watcher": true}));
    let agent = bench.agent();
    let _agent = assert_not_ready(&bench, agent, "RegisterWatcher").await;
    let answer = plasma.call_agent("Add", "[]", &[]);
    assert_eq!(answer, Err(NOT_READY.to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn text_reaches_the_disk_at_the_end() {
    let bench = bench();
    let (mut plasma, mut agent, client) = bench.ready().await;
    let messages: Vec<Value> = (1..=200).map(|n| note(n, "App", "n")).collect();
    plasma.notify(&messages);
    assert!(agent.stop().success(), "{}", agent.stderr());
    assert!(!bench.history().join("history.db-wal").exists());

    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    assert_eq!(client.count().await, 200);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_history_has_its_place_without_options() {
    let bench = bench();
    desktop_file(&bench, "org.kde.x", "x");
    let config = bench.dir.join("xdg-config");
    fs::create_dir(&config).expect("config");
    fs::write(
        config.join("plasmanotifyrc"),
        "[Applications][org.kde.x]\nShowInHistory=false\n",
    )
    .expect("settings");
    let mut plasma = bench.plasma();
    let mut command = bench.bare_command();
    command.env("XDG_CONFIG_HOME", &config);
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;
    plasma.notify(&[
        hinted(1, "X", "x", json!({"desktop-entry": "org.kde.x"})),
        note(2, "App", "kept"),
    ]);
    client.wait_count(&mut agent, 1).await;
    let database = bench.dir.join("data/macos-plasma-suite/history/history.db");
    assert!(database.exists(), "{}", agent.stderr());
}
