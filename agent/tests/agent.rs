//! The built binary on a private session bus and a private system bus, with
//! fake PowerDevil, Night Light, GeoClue and `pw-dump`. The agent gets a cleared
//! environment, so it can reach nothing of the real session.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::{HashMap, HashSet};
use std::fs;
use std::future::poll_fn;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::Shutdown;
use std::os::unix::net::{UnixDatagram, UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::sync::mpsc::{Receiver, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use common::{DEADLINE, FakePwDump, STEP, TempDir, add_process, alive, current_uid, eventually};
use macosglass_agent::bus::{BUS_NAME, EXIT_NAME_TAKEN, INTERFACE, OBJECT_PATH};
use macosglass_agent::services::model::{Facts, Inhibition, NightLight, build_state};
use macosglass_agent::services::pipewire::ObjectStore;
use serde_json::{Value, json};
use tokio::time::{sleep, timeout};
use zbus::export::futures_core::Stream;
use zbus::zvariant::OwnedValue;
use zbus::{Connection, MatchRule, MessageStream, message};

const PROPERTIES: &str = "org.freedesktop.DBus.Properties";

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

struct Bus {
    daemon: Process,
    address: String,
}

/// A private bus without any activatable service, except those in `services`.
fn start_bus(dir: &TempDir, name: &str, services: Option<&Path>) -> Bus {
    let services = services
        .map(|path| format!("<servicedir>{}</servicedir>", path.display()))
        .unwrap_or_default();
    let config = dir.join(&format!("{name}.conf"));
    fs::write(
        &config,
        format!(
            r#"<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={}</listen>
  <auth>EXTERNAL</auth>
  {services}
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>"#,
            dir.join(name).display()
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
    Bus { daemon, address }
}

/// A fake service, see `tests/fake/services.py`.
struct Fake {
    stdin: ChildStdin,
    replies: Receiver<String>,
    _process: Process,
}

impl Fake {
    fn start(role: &str, address: &str, options: Value) -> Self {
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fake/services.py");
        let mut process = Process(
            command("/usr/bin/python3")
                .arg("-I")
                .arg(script)
                .args([role, address, &options.to_string()])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .expect("fake service"),
        );
        let fake = Self {
            stdin: process.0.stdin.take().expect("stdin"),
            replies: lines(process.0.stdout.take().expect("stdout")),
            _process: process,
        };
        assert_eq!(fake.reply(), json!({"ready": true}), "{role}");
        fake
    }

    fn reply(&self) -> Value {
        let line = self.replies.recv_timeout(DEADLINE).expect("fake reply");
        serde_json::from_str(&line).expect("JSON reply")
    }

    fn send(&mut self, command: Value) -> Value {
        self.post(command);
        self.reply()
    }

    /// Without waiting for the answer.
    fn post(&mut self, command: Value) {
        writeln!(self.stdin, "{command}").expect("command");
    }

    /// The `times` of the reads once there are `count` of them.
    fn read_times(&mut self, count: usize) -> Vec<f64> {
        let start = Instant::now();
        loop {
            let reply = self.send(json!({"do": "reads"}));
            let times = reply["times"].as_array().expect("times");
            if times.len() >= count {
                return times.iter().filter_map(Value::as_f64).collect();
            }
            assert!(start.elapsed() < 2 * DEADLINE, "{} reads", times.len());
            std::thread::sleep(STEP);
        }
    }

    /// Changes values and signals them.
    fn set(&mut self, values: Value) {
        self.send(json!({"do": "set", "values": values}));
    }

    /// Changes values without telling anyone.
    fn set_quietly(&mut self, values: Value) {
        self.send(json!({"do": "quiet", "values": values}));
    }

    fn reads(&mut self) -> u64 {
        self.send(json!({"do": "reads"}))["reads"]
            .as_u64()
            .expect("reads")
    }
}

fn inhibition(app: &str) -> Value {
    json!([["sleep", app, "Playing", "block", 1]])
}

fn night_values(temperature: u32) -> Value {
    json!({"available": true, "enabled": true, "running": true,
           "inhibited": false, "currentTemperature": temperature})
}

/// Temporary directory, both buses, and the trees the agent is pointed at.
struct Bench {
    session: Bus,
    system: Bus,
    pw: FakePwDump,
    proc: PathBuf,
    dev: PathBuf,
    runtime: PathBuf,
    activated: PathBuf,
    _socket: Option<UnixListener>,
    dir: TempDir,
}

/// With `behaviour`, PipeWire "runs" (there is a socket) and `pw-dump` does it.
fn bench(behaviour: Option<&str>) -> Bench {
    let dir = TempDir::new();
    let proc = dir.create_dir("proc");
    let dev = dir.create_dir("dev");
    let runtime = dir.create_dir("run");
    let services = dir.create_dir("services");
    let activated = dir.join("geoclue-was-activated");
    fs::write(
        services.join("org.freedesktop.GeoClue2.service"),
        format!(
            "[D-BUS Service]\nName=org.freedesktop.GeoClue2\nExec=/usr/bin/touch {}\n",
            activated.display()
        ),
    )
    .expect("service file");
    Bench {
        session: start_bus(&dir, "session", None),
        system: start_bus(&dir, "system", Some(&services)),
        pw: FakePwDump::new(behaviour.unwrap_or("stay()")),
        _socket: behaviour.map(|_| UnixListener::bind(runtime.join("pipewire-0")).expect("socket")),
        proc,
        dev,
        runtime,
        activated,
        dir,
    }
}

/// One microphone stream of "Zoom", then silence.
const ONE_MIC: &str = "emit(client(31, 'Zoom'), mic(50, 'Zoom', client_id=31))\nstay()";

impl Bench {
    fn powerdevil(&self, app: &str) -> Fake {
        self.powerdevil_with(json!({"values": {"ActiveInhibitions": inhibition(app)}}))
    }

    fn powerdevil_with(&self, options: Value) -> Fake {
        Fake::start("powerdevil", &self.session.address, options)
    }

    fn nightlight_with(&self, options: Value) -> Fake {
        Fake::start("nightlight", &self.session.address, options)
    }

    fn nightlight(&self, temperature: u32) -> Fake {
        self.nightlight_with(json!({"values": night_values(temperature)}))
    }

    fn geoclue_with(&self, options: Value) -> Fake {
        Fake::start("geoclue", &self.system.address, options)
    }

    fn geoclue(&self, in_use: bool) -> Fake {
        self.geoclue_with(json!({"values": {"InUse": in_use}}))
    }

    fn agent_command(&self) -> Command {
        let mut agent = command(env!("CARGO_BIN_EXE_macosglass-agent"));
        agent
            .arg("--proc-root")
            .arg(&self.proc)
            .arg("--dev-root")
            .arg(&self.dev)
            .arg("--pw-dump")
            .arg(self.pw.program())
            // The real audio tools would connect to these buses, too.
            .arg("--tool-dir")
            .arg(self.dir.join("no-tools"))
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", self.dir.path())
            .env("XDG_RUNTIME_DIR", &self.runtime)
            .env("DBUS_SESSION_BUS_ADDRESS", &self.session.address)
            .env("DBUS_SYSTEM_BUS_ADDRESS", &self.system.address);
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

    async fn client(&self) -> Client {
        Client {
            connection: connect(&self.session.address).await,
            name: BUS_NAME.to_string(),
        }
    }

    /// An agent that has said it is ready.
    async fn ready_agent(&self) -> (Agent, Client) {
        let mut agent = self.agent();
        let client = self.client().await;
        client.wait_ready(&mut agent).await;
        (agent, client)
    }
}

struct Agent {
    process: Process,
    log: PathBuf,
}

impl Agent {
    fn check_running(&mut self) {
        if let Some(status) = self.process.0.try_wait().expect("wait") {
            panic!("the agent ended ({status}): {}", self.stderr());
        }
    }

    fn stderr(&self) -> String {
        fs::read_to_string(&self.log).unwrap_or_default()
    }

    fn exit_within(&mut self, limit: Duration) -> ExitStatus {
        let start = Instant::now();
        loop {
            if let Some(status) = self.process.0.try_wait().expect("wait") {
                return status;
            }
            assert!(
                start.elapsed() < limit,
                "the agent still runs after {limit:?}"
            );
            std::thread::sleep(STEP);
        }
    }

    fn signal(&self, signal: &str) {
        let status = Command::new("kill")
            .args([signal, &self.process.0.id().to_string()])
            .status()
            .expect("kill");
        assert!(status.success());
    }
}

async fn connect(address: &str) -> Connection {
    let build = zbus::connection::Builder::address(address)
        .expect("address")
        .build();
    timeout(DEADLINE, build)
        .await
        .expect("connect in time")
        .expect("connect")
}

struct Client {
    connection: Connection,
    name: String,
}

impl Client {
    async fn call<B>(
        &self,
        destination: &str,
        path: &str,
        interface: &str,
        member: &str,
        body: &B,
    ) -> zbus::Result<zbus::Message>
    where
        B: serde::Serialize + zbus::zvariant::DynamicType,
    {
        let call =
            self.connection
                .call_method(Some(destination), path, Some(interface), member, body);
        timeout(DEADLINE, call)
            .await
            .unwrap_or_else(|_| panic!("{member} got no answer"))
    }

    async fn name_has_owner(&self, name: &str) -> bool {
        let reply = self
            .call(
                "org.freedesktop.DBus",
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "NameHasOwner",
                &name,
            )
            .await
            .expect("NameHasOwner");
        reply.body().deserialize().expect("bool")
    }

    async fn get(&self, property: &str) -> zbus::Result<OwnedValue> {
        let reply = self
            .call(
                &self.name,
                OBJECT_PATH,
                PROPERTIES,
                "Get",
                &(INTERFACE, property),
            )
            .await?;
        reply.body().deserialize()
    }

    async fn ready(&self) -> bool {
        match self.get("Ready").await {
            Ok(value) => bool::try_from(value).expect("Ready is b"),
            Err(_) => false,
        }
    }

    async fn state(&self) -> Value {
        let value = self.get("State").await.expect("State");
        parse(&String::try_from(value).expect("State is s"))
    }

    async fn last_error(&self) -> String {
        let value = self.get("LastError").await.expect("LastError");
        String::try_from(value).expect("LastError is s")
    }

    async fn wait_last_error(&self, agent: &mut Agent, what: &str, check: impl Fn(&str) -> bool) {
        let start = Instant::now();
        loop {
            agent.check_running();
            let error = self.last_error().await;
            if check(&error) {
                return;
            }
            assert!(
                start.elapsed() < DEADLINE,
                "no {what}, LastError is {error:?}: {}",
                agent.stderr()
            );
            sleep(STEP).await;
        }
    }

    async fn refresh(&self) {
        self.call(&self.name, OBJECT_PATH, INTERFACE, "Refresh", &())
            .await
            .expect("Refresh");
    }

    async fn wait_ready(&self, agent: &mut Agent) {
        let start = Instant::now();
        loop {
            agent.check_running();
            if self.name_has_owner(&self.name).await && self.ready().await {
                return;
            }
            assert!(
                start.elapsed() < DEADLINE,
                "the agent is not ready: {}",
                agent.stderr()
            );
            sleep(STEP).await;
        }
    }

    async fn wait_state(
        &self,
        agent: &mut Agent,
        what: &str,
        check: impl Fn(&Value) -> bool,
    ) -> Value {
        let start = Instant::now();
        loop {
            agent.check_running();
            let state = self.state().await;
            if check(&state) {
                return state;
            }
            assert!(
                start.elapsed() < DEADLINE,
                "no {what} in {state}: {}",
                agent.stderr()
            );
            sleep(STEP).await;
        }
    }
}

fn parse(state: &str) -> Value {
    serde_json::from_str(state).unwrap_or_else(|e| panic!("State {state:?}: {e}"))
}

/// The `appName`s listed in a category.
fn apps(state: &Value, category: &str) -> Vec<String> {
    state["services"]
        .as_array()
        .expect("services")
        .iter()
        .filter(|service| service["category"] == category)
        .map(|service| service["appName"].as_str().expect("appName").to_string())
        .collect()
}

fn blocks_sleep(state: &Value, app: &str) -> bool {
    apps(state, "inhibition") == [app]
}

fn locating(state: &Value) -> bool {
    !apps(state, "location").is_empty()
}

/// PowerDevil "vlc", Night Light at `temperature` and GeoClue in use.
fn shows_all(state: &Value, temperature: u32) -> bool {
    blocks_sleep(state, "vlc")
        && state["nightLight"]["available"] == true
        && state["nightLight"]["temperature"] == temperature
        && locating(state)
}

fn shows_nothing(state: &Value) -> bool {
    state["activeCount"] == 0
        && state["nightLight"]["available"] == false
        && state["nightLight"]["temperature"] == 6500
}

#[derive(Clone, Debug)]
struct Change {
    changed: HashMap<String, String>,
    ready: Option<bool>,
}

/// Every `PropertiesChanged` of one object, in the order they arrive.
struct Signals {
    seen: Arc<Mutex<Vec<Change>>>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Signals {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn record(address: &str, path: &'static str) -> Signals {
    let connection = connect(address).await;
    let rule = MatchRule::builder()
        .msg_type(message::Type::Signal)
        .interface(PROPERTIES)
        .expect("interface")
        .member("PropertiesChanged")
        .expect("member")
        .path(path)
        .expect("path")
        .build();
    let mut stream = MessageStream::for_match_rule(rule, &connection, Some(1024))
        .await
        .expect("match rule");
    let seen = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&seen);
    let task = tokio::spawn(async move {
        while let Some(message) = poll_fn(|cx| Pin::new(&mut stream).poll_next(cx)).await {
            let Ok(message) = message else { continue };
            let (_, values, _): (String, HashMap<String, OwnedValue>, Vec<String>) =
                message.body().deserialize().expect("PropertiesChanged");
            let mut change = Change {
                changed: HashMap::new(),
                ready: None,
            };
            for (name, value) in values {
                if name == "Ready" {
                    change.ready = bool::try_from(value).ok();
                } else {
                    let text = match String::try_from(value.try_clone().expect("clone")) {
                        Ok(text) => text,
                        Err(_) => format!("{value:?}"),
                    };
                    change.changed.insert(name, text);
                }
            }
            sink.lock().expect("lock").push(change);
        }
    });
    Signals { seen, task }
}

impl Signals {
    fn all(&self) -> Vec<Change> {
        self.seen.lock().expect("lock").clone()
    }

    /// The `State` values signalled so far.
    fn states(&self) -> Vec<String> {
        self.all()
            .iter()
            .filter_map(|change| change.changed.get("State").cloned())
            .collect()
    }

    /// Waits until nothing has arrived for half a second.
    async fn settle(&self) {
        let start = Instant::now();
        let mut count = self.all().len();
        let mut quiet = Instant::now();
        while quiet.elapsed() < Duration::from_millis(500) {
            assert!(start.elapsed() < DEADLINE, "signals never stop");
            sleep(STEP).await;
            if self.all().len() != count {
                count = self.all().len();
                quiet = Instant::now();
            }
        }
    }
}

// Self-checks of the fakes. They pass without the agent.

#[tokio::test(flavor = "multi_thread")]
async fn fake_services_answer() {
    let bench = bench(None);
    let mut power = bench.powerdevil("vlc");
    let mut night = bench.nightlight(3400);
    let _geo = bench.geoclue(true);

    let gdbus = |address: &str, name: &str, path: &str, seconds: &str| {
        let out = Command::new("/usr/bin/gdbus")
            .args(["call", "--address", address, "--dest", name])
            .args(["--object-path", path, "--timeout", seconds])
            .args(["--method", "org.freedesktop.DBus.Properties.GetAll", name])
            .output()
            .expect("gdbus");
        (
            out.status.success(),
            String::from_utf8_lossy(&out.stdout).into_owned(),
        )
    };
    let (ok, out) = gdbus(
        &bench.session.address,
        "org.kde.KWin.NightLight",
        "/org/kde/KWin/NightLight",
        "5",
    );
    assert!(
        ok && out.contains("'currentTemperature': <uint32 3400>"),
        "{out}"
    );
    assert_eq!(night.reads(), 1);

    let client = bench.client().await;
    let reply = client
        .call(
            "org.kde.Solid.PowerManagement.PolicyAgent",
            "/org/kde/Solid/PowerManagement/PolicyAgent",
            PROPERTIES,
            "Get",
            &(
                "org.kde.Solid.PowerManagement.PolicyAgent",
                "ActiveInhibitions",
            ),
        )
        .await
        .expect("Get");
    let rows: OwnedValue = reply.body().deserialize().expect("variant");
    assert_eq!(rows.value_signature().to_string(), "a(ssssu)");
    assert_eq!(power.reads(), 1);

    let system = Client {
        connection: connect(&bench.system.address).await,
        name: String::new(),
    };
    assert!(system.name_has_owner("org.freedesktop.GeoClue2").await);

    // The recorder used on the agent sees the fake's signals.
    let signals = record(&bench.session.address, "/org/kde/KWin/NightLight").await;
    night.set(json!({"currentTemperature": 2800}));
    eventually("the signal", || (!signals.all().is_empty()).then_some(()));
    assert!(signals.all()[0].changed.contains_key("currentTemperature"));
    signals.settle().await;
    night.set_quietly(json!({"currentTemperature": 2900}));
    signals.settle().await;
    assert_eq!(signals.all().len(), 1);
}

#[test]
fn fake_hanging_service_never_answers() {
    let bench = bench(None);
    let mut night = bench.nightlight_with(json!({"values": night_values(3400), "hang": true}));
    let start = Instant::now();
    let out = Command::new("/usr/bin/gdbus")
        .args(["call", "--address", &bench.session.address])
        .args(["--dest", "org.kde.KWin.NightLight", "--timeout", "1"])
        .args(["--object-path", "/org/kde/KWin/NightLight"])
        .args(["--method", "org.freedesktop.DBus.Properties.GetAll"])
        .arg("org.kde.KWin.NightLight")
        .output()
        .expect("gdbus");
    assert!(!out.status.success());
    assert!(
        start.elapsed() >= Duration::from_millis(900),
        "not a timeout"
    );
    assert_eq!(night.reads(), 1);
}

#[test]
fn fake_geoclue_activation_works() {
    let bench = bench(None);
    assert!(!bench.activated.exists());
    let _ = Command::new("/usr/bin/gdbus")
        .args(["call", "--address", &bench.system.address])
        .args(["--dest", "org.freedesktop.GeoClue2", "--timeout", "2"])
        .args(["--object-path", "/org/freedesktop/GeoClue2/Manager"])
        .args(["--method", "org.freedesktop.DBus.Properties.Get"])
        .args(["org.freedesktop.GeoClue2.Manager", "InUse"])
        .output()
        .expect("gdbus");
    eventually("the activation", || bench.activated.exists().then_some(()));
}

#[tokio::test(flavor = "multi_thread")]
async fn fake_agent_is_read_by_the_client() {
    let bench = bench(None);
    let signals = record(&bench.session.address, OBJECT_PATH).await;
    let mut fake = Fake::start(
        "agent",
        &bench.session.address,
        json!({"values": {"Ready": false, "State": ""}}),
    );
    let client = bench.client().await;
    assert!(client.name_has_owner(BUS_NAME).await);
    assert!(!client.ready().await);

    fake.set(json!({"State": "{\"activeCount\": 0}"}));
    fake.set(json!({"Ready": true}));
    eventually("both signals", || (signals.all().len() == 2).then_some(()));
    assert_eq!(signals.states(), ["{\"activeCount\": 0}"]);
    assert_eq!(signals.all()[0].ready, None);
    assert_eq!(signals.all()[1].ready, Some(true));
    assert!(client.ready().await);
    assert_eq!(client.state().await, json!({"activeCount": 0}));
}

// The agent.

#[tokio::test(flavor = "multi_thread")]
async fn state_matches_model() {
    let bench = bench(Some(ONE_MIC));
    let camera = bench.dev.join("video0");
    fs::write(&camera, "").expect("device");
    add_process(&bench.proc, 100, "cheese", &[&camera]);
    let _power = bench.powerdevil("vlc");
    let _night = bench.nightlight(3400);
    let _geo = bench.geoclue(true);
    let (mut agent, client) = bench.ready_agent().await;

    let state = client
        .wait_state(&mut agent, "all sources", |state| state["activeCount"] == 4)
        .await;

    let mut store = ObjectStore::default();
    store.apply(&json!([
        {"id": 31, "type": "PipeWire:Interface:Client",
         "info": {"props": {"application.name": "Zoom"}}},
        {"id": 50, "type": "PipeWire:Interface:Node",
         "info": {"state": "running", "props": {
             "application.name": "Zoom", "client.id": 31, "media.class": "Stream/Input/Audio"}}},
    ]));
    let expected = build_state(&Facts {
        pipewire: store.objects(),
        video_users: vec![("cheese".into(), camera.to_string_lossy().into_owned())],
        inhibitions: vec![Inhibition {
            what: "sleep".into(),
            app: "vlc".into(),
            reason: "Playing".into(),
        }],
        night_light: Some(NightLight {
            available: true,
            enabled: true,
            running: true,
            inhibited: false,
            temperature: 3400,
        }),
        location_in_use: true,
    });
    assert_eq!(state, serde_json::to_value(expected).expect("State"));
    assert_eq!(state["dotCategory"], "camera");
}

#[tokio::test(flavor = "multi_thread")]
async fn ready_within_3s_with_nothing_running() {
    let bench = bench(None);
    let client = bench.client().await;
    let start = Instant::now();
    let mut agent = bench.agent();
    client.wait_ready(&mut agent).await;
    // 3 s after its start, and a little for the process to start.
    assert!(
        start.elapsed() < Duration::from_millis(3300),
        "{:?}",
        start.elapsed()
    );
    let state = client.state().await;
    assert_eq!(state["ok"], true);
    assert_eq!(state["dotCategory"], "none");
    assert_eq!(state["services"], json!([]));
    assert!(shows_nothing(&state), "{state}");
    assert!(bench.pw.starts().is_empty(), "pw-dump without a socket");
}

#[tokio::test(flavor = "multi_thread")]
async fn state_before_ready() {
    let bench = bench(Some(ONE_MIC));
    let _power = bench.powerdevil("vlc");
    let _night = bench.nightlight(3400);
    let _geo = bench.geoclue(true);
    let signals = record(&bench.session.address, OBJECT_PATH).await;
    let (_agent, _client) = bench.ready_agent().await;

    let ready = eventually("Ready to be signalled", || {
        signals.all().iter().position(|c| c.ready == Some(true))
    });
    let before = signals.all()[..=ready]
        .iter()
        .rev()
        .find_map(|c| c.changed.get("State").cloned())
        .expect("State is published before Ready");
    let before = parse(&before);
    assert!(shows_all(&before, 3400), "{before}");
    assert_eq!(apps(&before, "microphone"), ["Zoom"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn name_appears_later() {
    let bench = bench(None);
    let (mut agent, client) = bench.ready_agent().await;
    assert!(shows_nothing(&client.state().await));

    let _power = bench.powerdevil("vlc");
    let _night = bench.nightlight(3400);
    let _geo = bench.geoclue(true);
    client
        .wait_state(&mut agent, "the services", |s| shows_all(s, 3400))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn service_restarts() {
    let bench = bench(None);
    let services = (
        bench.powerdevil("vlc"),
        bench.nightlight(3400),
        bench.geoclue(true),
    );
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "the services", |s| shows_all(s, 3400))
        .await;

    drop(services);
    client
        .wait_state(&mut agent, "empty values", shows_nothing)
        .await;

    let mut power = bench.powerdevil("mpv");
    let _night = bench.nightlight(2800);
    let _geo = bench.geoclue(true);
    client
        .wait_state(&mut agent, "the new services", |s| {
            blocks_sleep(s, "mpv") && s["nightLight"]["temperature"] == 2800 && locating(s)
        })
        .await;
    // The new owner is followed too.
    power.set(json!({"ActiveInhibitions": inhibition("celluloid")}));
    client
        .wait_state(&mut agent, "the change", |s| blocks_sleep(s, "celluloid"))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn invalidated_property_is_read_again() {
    let bench = bench(None);
    let mut power = bench.powerdevil("vlc");
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "vlc", |s| blocks_sleep(s, "vlc"))
        .await;
    power.send(json!({"do": "invalidate",
                      "values": {"ActiveInhibitions": inhibition("mpv")}}));
    client
        .wait_state(&mut agent, "mpv", |s| blocks_sleep(s, "mpv"))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn slow_service_does_not_block_others() {
    let bench = bench(None);
    let _night = bench.nightlight_with(json!({"values": night_values(3400), "hang": true}));
    let mut power = bench.powerdevil("vlc");
    let _geo = bench.geoclue(true);
    let start = Instant::now();
    let (mut agent, client) = bench.ready_agent().await;
    assert!(
        start.elapsed() < Duration::from_millis(3300),
        "{:?}",
        start.elapsed()
    );
    let state = client
        .wait_state(&mut agent, "the others", |s| {
            blocks_sleep(s, "vlc") && locating(s)
        })
        .await;
    assert_eq!(state["nightLight"]["available"], false);

    power.set(json!({"ActiveInhibitions": inhibition("mpv")}));
    client
        .wait_state(&mut agent, "mpv", |s| blocks_sleep(s, "mpv"))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn geoclue_is_not_started() {
    let bench = bench(None);
    let (mut agent, client) = bench.ready_agent().await;
    client.refresh().await;
    // Observation window: activation happens after the call returns.
    sleep(Duration::from_millis(500)).await;
    assert!(!bench.activated.exists(), "the agent started GeoClue");

    let _geo = bench.geoclue(true);
    client.wait_state(&mut agent, "location", locating).await;
}

/// Coalesced to one signal per 100 ms, plus the first and the last one.
fn assert_coalesced(states: &[String], elapsed: f64) {
    let allowed = (elapsed * 10.0).ceil() as usize + 2;
    assert!(
        (1..=allowed).contains(&states.len()),
        "{} State signals in {elapsed:.2} s",
        states.len()
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn burst_is_coalesced() {
    // 500 stream changes in 1 s, as an app that creates and destroys streams.
    let bench = bench(Some(
        r#"
emit(mic(50, 'Steady'))
wait_for('burst')
start = time.monotonic()
for i in range(500):
    time.sleep(max(0.0, start + i * 0.002 - time.monotonic()))
    emit(mic(51, 'Flicker') if i % 2 == 0 else {"id": 51, "info": None})
emit(mic(52, 'Last'))
with open(path('elapsed.tmp'), 'w') as out:
    out.write(str(time.monotonic() - start))
os.rename(path('elapsed.tmp'), path('elapsed'))
stay()
"#,
    ));
    let mut night = bench.nightlight(6500);
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "the start", |s| {
            apps(s, "microphone") == ["Steady"] && s["nightLight"]["available"] == true
        })
        .await;
    let signals = record(&bench.session.address, OBJECT_PATH).await;

    // Measured up to the client: a loaded machine spreads the burst out.
    let start = Instant::now();
    bench.pw.signal("burst");
    bench.pw.wait_for("elapsed");
    let last = client
        .wait_state(&mut agent, "the last change", |s| {
            apps(s, "microphone") == ["Steady", "Last"]
        })
        .await;
    let elapsed = start.elapsed().as_secs_f64();
    signals.settle().await;
    let states = signals.states();
    assert_coalesced(&states, elapsed);
    assert_eq!(parse(states.last().expect("a signal")), last);

    // The same for a D-Bus source.
    let count = states.len();
    let temperatures: Vec<u32> = (0..500).rev().map(|i| 3400 + i).collect();
    let start = Instant::now();
    night.send(json!({"do": "burst", "name": "currentTemperature",
                      "values": temperatures, "seconds": 1.0}));
    let last = client
        .wait_state(&mut agent, "the last temperature", |s| {
            s["nightLight"]["temperature"] == 3400
        })
        .await;
    let elapsed = start.elapsed().as_secs_f64();
    signals.settle().await;
    let states = signals.states().split_off(count);
    assert_coalesced(&states, elapsed);
    assert_eq!(parse(states.last().expect("a signal")), last);
}

#[tokio::test(flavor = "multi_thread")]
async fn no_signal_without_change() {
    let bench = bench(Some(
        "emit(mic(50, 'Zoom'))\nwait_for('again')\nemit(mic(50, 'Zoom'))\n\
         emit(mic(50, 'Zoom', node_latency='1024/48000'))\ntouch('sent')\nstay()",
    ));
    let mut power = bench.powerdevil("vlc");
    let mut night = bench.nightlight(3400);
    let mut geo = bench.geoclue(true);
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "all sources", |s| {
            shows_all(s, 3400) && apps(s, "microphone") == ["Zoom"]
        })
        .await;
    let signals = record(&bench.session.address, OBJECT_PATH).await;
    signals.settle().await;

    power.set(json!({"ActiveInhibitions": inhibition("vlc")}));
    night.set(night_values(3400));
    geo.set(json!({"InUse": true}));
    bench.pw.signal("again");
    bench.pw.wait_for("sent");
    client.refresh().await;
    signals.settle().await;
    assert_eq!(signals.states(), Vec::<String>::new());

    night.set(json!({"currentTemperature": 2800}));
    eventually("a signal for a real change", || {
        (!signals.states().is_empty()).then_some(())
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn refresh_returns_new_state() {
    let bench = bench(None);
    let camera = bench.dev.join("video0");
    fs::write(&camera, "").expect("device");
    let mut power = bench.powerdevil("vlc");
    let mut night = bench.nightlight(3400);
    let mut geo = bench.geoclue(false);
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "the start", |s| {
            blocks_sleep(s, "vlc") && s["nightLight"]["temperature"] == 3400
        })
        .await;

    // Changes that announce themselves to nobody.
    power.set_quietly(json!({"ActiveInhibitions": inhibition("mpv")}));
    night.set_quietly(json!({"currentTemperature": 2800}));
    geo.set_quietly(json!({"InUse": true}));
    add_process(&bench.proc, 100, "cheese", &[&camera]);
    assert!(blocks_sleep(&client.state().await, "vlc"));

    client.refresh().await;
    let state = client.state().await;
    assert!(blocks_sleep(&state, "mpv"), "{state}");
    assert_eq!(state["nightLight"]["temperature"], 2800);
    assert!(locating(&state), "{state}");
    assert_eq!(apps(&state, "camera"), ["cheese"]);
}

/// The reads of each fake once no read is on its way any more.
async fn settled_reads<const N: usize>(mut fakes: [&mut Fake; N]) -> [u64; N] {
    let start = Instant::now();
    let mut before = [0; N];
    loop {
        for (count, fake) in before.iter_mut().zip(fakes.iter_mut()) {
            *count = fake.reads();
        }
        sleep(Duration::from_millis(900)).await;
        let mut same = true;
        for (count, fake) in before.iter().zip(fakes.iter_mut()) {
            same &= *count == fake.reads();
        }
        if same {
            return before;
        }
        assert!(start.elapsed() < DEADLINE, "the reads never stop");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn refresh_calls_share_one_run() {
    let bench = bench(Some(ONE_MIC));
    // Slow enough that all calls arrive while the first run reads.
    let mut power = bench
        .powerdevil_with(json!({"values": {"ActiveInhibitions": inhibition("vlc")}, "lag": 0.6}));
    let mut night = bench.nightlight_with(json!({"values": night_values(3400), "lag": 0.6}));
    let mut geo = bench.geoclue_with(json!({"values": {"InUse": true}, "lag": 0.6}));
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "all sources", |s| shows_all(s, 3400))
        .await;
    let before = settled_reads([&mut power, &mut night, &mut geo]).await;

    // All on the wire before any answer can be back.
    let mut replies = MessageStream::from(&client.connection);
    let mut unanswered = HashSet::new();
    for _ in 0..20 {
        let call = zbus::Message::method_call(OBJECT_PATH, "Refresh")
            .and_then(|m| m.destination(BUS_NAME))
            .and_then(|m| m.interface(INTERFACE))
            .and_then(|m| m.build(&()))
            .expect("call");
        client.connection.send(&call).await.expect("send");
        unanswered.insert(call.primary_header().serial_num());
    }
    while !unanswered.is_empty() {
        let next = poll_fn(|cx| Pin::new(&mut replies).poll_next(cx));
        let reply = timeout(DEADLINE, next)
            .await
            .expect("a Refresh got no answer")
            .expect("connection")
            .expect("message");
        if let Some(serial) = reply.header().reply_serial() {
            assert_eq!(reply.message_type(), message::Type::MethodReturn);
            unanswered.remove(&serial);
        }
    }

    let after = [power.reads(), night.reads(), geo.reads()];
    // The run the first call starts, and one for all that came meanwhile.
    for (after, before) in after.into_iter().zip(before) {
        assert!(
            (before + 1..=before + 2).contains(&after),
            "{before} to {after} reads"
        );
    }
    assert_eq!(bench.pw.starts().len(), 1, "no second pw-dump");
}

#[tokio::test(flavor = "multi_thread")]
async fn refresh_with_dead_source_within_2s() {
    let bench = bench(None);
    let _night = bench.nightlight_with(json!({"values": night_values(3400), "hang": true}));
    let mut power = bench.powerdevil("vlc");
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "vlc", |s| blocks_sleep(s, "vlc"))
        .await;
    power.set_quietly(json!({"ActiveInhibitions": inhibition("mpv")}));

    let start = Instant::now();
    client.refresh().await;
    assert!(
        start.elapsed() < Duration::from_millis(2200),
        "{:?}",
        start.elapsed()
    );
    assert!(blocks_sleep(&client.state().await, "mpv"));
}

#[tokio::test(flavor = "multi_thread")]
async fn partial_night_light_change() {
    let bench = bench(None);
    let mut night = bench.nightlight(3400);
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "night light", |s| {
            s["nightLight"]["temperature"] == 3400
        })
        .await;
    night.set(json!({"currentTemperature": 2800}));
    let state = client
        .wait_state(&mut agent, "the new temperature", |s| {
            s["nightLight"]["temperature"] == 2800
        })
        .await;
    assert_eq!(
        state["nightLight"],
        json!({"available": true, "enabled": true, "running": true,
               "inhibited": false, "temperature": 2800})
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn watchdog_pings() {
    let bench = bench(None);
    let path = bench.dir.join("notify");
    let socket = UnixDatagram::bind(&path).expect("notify socket");
    socket
        .set_read_timeout(Some(Duration::from_millis(100)))
        .expect("timeout");
    let mut command = bench.agent_command();
    command
        .env("NOTIFY_SOCKET", &path)
        .env("WATCHDOG_USEC", "10000000");
    let mut agent = bench.spawn(command);

    let start = Instant::now();
    let mut ready = false;
    let mut pings = Vec::new();
    let mut buffer = [0; 256];
    while pings.len() < 3 {
        agent.check_running();
        assert!(
            start.elapsed() < Duration::from_secs(12),
            "ready: {ready}, pings: {pings:?}"
        );
        let Ok(length) = socket.recv(&mut buffer) else {
            continue;
        };
        for line in String::from_utf8_lossy(&buffer[..length]).lines() {
            ready |= line == "READY=1";
            if line == "WATCHDOG=1" {
                pings.push(start.elapsed());
            }
        }
    }
    // The unit is Type=notify.
    assert!(ready, "no READY=1");
    assert!(pings[0] < Duration::from_secs(4), "{pings:?}");
    assert!(pings[1] - pings[0] <= Duration::from_secs(4), "{pings:?}");
    let step = pings[2] - pings[1];
    assert!(
        (Duration::from_secs(2)..=Duration::from_secs(4)).contains(&step),
        "{pings:?}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn second_instance_exits_3() {
    let bench = bench(None);
    let name = "org.macosglass.AgentTest";
    let start = || {
        let mut command = bench.agent_command();
        command.args(["--bus-name", name]);
        bench.spawn(command)
    };
    let client = Client {
        name: name.to_string(),
        ..bench.client().await
    };
    let mut first = start();
    client.wait_ready(&mut first).await;
    assert!(!client.name_has_owner(BUS_NAME).await);

    let status = start().exit_within(Duration::from_secs(5));
    assert_eq!(status.code(), Some(i32::from(EXIT_NAME_TAKEN)));
    first.check_running();
    assert!(client.ready().await);
}

#[tokio::test(flavor = "multi_thread")]
async fn sigterm_is_clean() {
    for signal in ["-TERM", "-INT"] {
        let bench = bench(Some("emit(mic(50, 'Zoom'))\nstay()"));
        let (mut agent, client) = bench.ready_agent().await;
        client
            .wait_state(&mut agent, "the microphone", |s| {
                apps(s, "microphone") == ["Zoom"]
            })
            .await;
        let child = bench.pw.starts()[0].0;
        assert!(alive(child));

        agent.signal(signal);
        let status = agent.exit_within(Duration::from_secs(2));
        assert_eq!(status.code(), Some(0), "{signal}: {}", agent.stderr());
        assert!(!client.name_has_owner(BUS_NAME).await);
        eventually("pw-dump to be gone", || (!alive(child)).then_some(()));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn session_bus_loss_exits_0() {
    let mut bench = bench(None);
    let (mut agent, _client) = bench.ready_agent().await;
    bench.session.daemon.0.kill().expect("kill the bus");
    let status = agent.exit_within(Duration::from_secs(5));
    assert_eq!(status.code(), Some(0), "{}", agent.stderr());
}

#[test]
fn fake_temporary_proc_belongs_to_this_user() {
    let bench = bench(None);
    let camera = bench.dev.join("video0");
    fs::write(&camera, "").expect("device");
    add_process(&bench.proc, 100, "cheese", &[&camera]);
    let owner = std::os::unix::fs::MetadataExt::uid(
        &fs::metadata(bench.proc.join("100")).expect("process"),
    );
    assert_eq!(owner, current_uid());
    assert_eq!(
        fs::read_link(bench.proc.join("100/fd/3")).expect("fd"),
        camera
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn last_error_is_set_and_cleared() {
    let bench = bench(Some(
        "if RUN == 1:\n    emit(mic(50, 'first'))\n    wait_for('fail')\n    sys.exit(1)\n\
         wait_for('recover')\nemit(mic(60, 'second'))\nstay()",
    ));
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "the microphone", |s| {
            apps(s, "microphone") == ["first"]
        })
        .await;
    assert_eq!(client.last_error().await, "");
    let signals = record(&bench.session.address, OBJECT_PATH).await;

    bench.pw.signal("fail");
    client
        .wait_last_error(&mut agent, "error", |e| e.contains("pipewire"))
        .await;
    bench.pw.signal("recover");
    client
        .wait_last_error(&mut agent, "recovery", str::is_empty)
        .await;
    client
        .wait_state(&mut agent, "the microphone", |s| {
            apps(s, "microphone") == ["second"]
        })
        .await;

    signals.settle().await;
    let errors: Vec<String> = signals
        .all()
        .iter()
        .filter_map(|change| change.changed.get("LastError").cloned())
        .collect();
    assert_eq!(errors.len(), 2, "{errors:?}");
    assert!(errors[0].contains("pipewire"), "{errors:?}");
    assert_eq!(errors[1], "");
}

#[tokio::test(flavor = "multi_thread")]
async fn last_error_of_a_silent_service_is_cleared_when_it_answers() {
    let bench = bench(None);
    // Without PipeWire its source fails for good, so give it one.
    let _socket = UnixListener::bind(bench.runtime.join("pipewire-0")).expect("socket");
    let silent = bench.nightlight_with(json!({"values": night_values(3400), "hang": true}));
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_last_error(&mut agent, "error", |e| e.contains("night light"))
        .await;

    drop(silent);
    let _night = bench.nightlight(3400);
    client
        .wait_last_error(&mut agent, "recovery", str::is_empty)
        .await;
}

/// A source that recovers has no error, also when its service is not there.
#[tokio::test(flavor = "multi_thread")]
async fn last_error_is_cleared_when_the_bus_comes_back_without_the_service() {
    let bench = bench(None);
    let _socket = UnixListener::bind(bench.runtime.join("pipewire-0")).expect("socket");
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SYSTEM_BUS_ADDRESS",
        format!("unix:path={}", bench.dir.join("late").display()),
    );
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;
    client
        .wait_last_error(&mut agent, "error", |e| e.contains("location"))
        .await;

    // Nothing there provides GeoClue.
    let _system = start_bus(&bench.dir, "late", None);
    client
        .wait_last_error(&mut agent, "recovery", str::is_empty)
        .await;
}

fn temperature(state: &Value) -> u64 {
    state["nightLight"]["temperature"].as_u64().unwrap_or(0)
}

/// A service answers, changes and signals, all before the agent has looked.
#[tokio::test(flavor = "multi_thread")]
async fn changes_right_behind_a_reply_are_not_lost() {
    let bench = bench(None);
    let mut night = bench.nightlight(3000);
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "night light", |s| temperature(s) == 3000)
        .await;

    for round in 1..=60_u64 {
        let new = 3000 + round;
        // In half of the rounds the signal has only the name of the value.
        night.send(json!({"do": "race", "values": {"currentTemperature": new},
                          "invalidate": round % 4 >= 2}));
        // Every other round the agent knows nothing when the reply comes.
        if round % 2 == 0 {
            night.send(json!({"do": "reown"}));
        } else {
            client.refresh().await;
        }
        let what = format!("temperature of round {round}");
        client
            .wait_state(&mut agent, &what, |s| temperature(s) == new)
            .await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_service_that_signals_all_the_time_is_read_one_at_a_time() {
    let bench = bench(None);
    let mut night = bench.nightlight_with(json!({"values": night_values(3000), "lag": 0.1}));
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "night light", |s| temperature(s) == 3000)
        .await;

    // Faster than a read, for longer than we look.
    night.post(json!({"do": "storm", "seconds": 4.0}));
    let mut seen = HashSet::new();
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(3) {
        seen.insert(temperature(&client.state().await));
        sleep(Duration::from_millis(50)).await;
    }
    assert!(seen.len() > 3, "published during the storm: {seen:?}");
    let last = night.reply()["last"].as_u64().expect("last");
    client
        .wait_state(&mut agent, "the last value", |s| temperature(s) == last)
        .await;
    assert_eq!(night.send(json!({"do": "reads"}))["most"], 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_failed_read_is_tried_again() {
    let bench = bench(None);
    let _socket = UnixListener::bind(bench.runtime.join("pipewire-0")).expect("socket");
    let (mut agent, client) = bench.ready_agent().await;
    // The name is there before the object, and no signal ever follows.
    let _night = bench.nightlight_with(json!({"values": night_values(3400), "export_after": 1.5}));
    client
        .wait_last_error(&mut agent, "error", |e| e.contains("night light"))
        .await;
    client
        .wait_state(&mut agent, "night light", |s| temperature(s) == 3400)
        .await;
    client
        .wait_last_error(&mut agent, "recovery", str::is_empty)
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn failed_reads_are_retried_with_growing_pauses_while_there_is_an_owner() {
    let bench = bench(None);
    let (_agent, _client) = bench.ready_agent().await;
    let mut night = bench.nightlight_with(json!({"values": night_values(3400), "fail": true}));

    let times = night.read_times(3);
    assert!(times[1] - times[0] >= 0.9, "{times:?}");
    assert!(times[2] - times[1] >= 1.9, "{times:?}");

    // Without an owner the retries stop; the next one would be after 4 s.
    night.send(json!({"do": "release"}));
    sleep(Duration::from_millis(4500)).await;
    assert_eq!(night.reads(), 3, "read without an owner");

    // A new owner is read at once, and the pauses start again at 1 s.
    night.send(json!({"do": "own"}));
    let times = night.read_times(5);
    let pause = times[4] - times[3];
    assert!((0.9..1.9).contains(&pause), "{times:?}");
}

/// The length of what comes next from a client: a line of the authentication,
/// or one D-Bus message (little endian). `None`: not all of it is there yet.
fn next_piece(bytes: &[u8], authenticated: &mut bool) -> Option<usize> {
    let number = |at: usize| {
        let word = bytes.get(at..at + 4)?.try_into().expect("four bytes");
        Some(u32::from_le_bytes(word) as usize)
    };
    let length = if *authenticated {
        16 + number(12)?.next_multiple_of(8) + number(4)?
    } else {
        let end = bytes.windows(2).position(|w| w == b"\r\n")? + 2;
        *authenticated = bytes[..end].ends_with(b"BEGIN\r\n");
        end
    };
    (bytes.len() >= length).then_some(length)
}

/// Which connections through a proxy the client still holds open.
type Open = Arc<Mutex<Vec<bool>>>;

/// Forwards connections to `bus`. `pass` sees each message from a client first,
/// with the number of its connection; `false` swallows it.
fn proxy(
    socket: &Path,
    bus: &str,
    pass: impl FnMut(usize, &[u8]) -> bool + Send + 'static,
) -> Open {
    let listener = UnixListener::bind(socket).expect("proxy");
    let path = bus
        .strip_prefix("unix:path=")
        .and_then(|address| address.split(',').next())
        .expect("address")
        .to_string();
    let pass = Arc::new(Mutex::new(pass));
    let open = Open::default();
    let opened = Arc::clone(&open);
    std::thread::spawn(move || {
        for client in listener.incoming().map_while(Result::ok) {
            let server = UnixStream::connect(&path).expect("bus");
            let mut from_server = server.try_clone().expect("clone");
            let mut to_client = client.try_clone().expect("clone");
            std::thread::spawn(move || {
                let _ = std::io::copy(&mut from_server, &mut to_client);
                let _ = to_client.shutdown(Shutdown::Both);
            });
            let number = {
                let mut open = opened.lock().expect("lock");
                open.push(true);
                open.len() - 1
            };
            let (pass, opened) = (Arc::clone(&pass), Arc::clone(&opened));
            std::thread::spawn(move || {
                let (mut client, mut server) = (client, server);
                let mut buffer = vec![0; 64 * 1024];
                let (mut pending, mut authenticated) = (Vec::new(), false);
                while let Ok(length @ 1..) = client.read(&mut buffer) {
                    pending.extend_from_slice(&buffer[..length]);
                    while let Some(length) = next_piece(&pending, &mut authenticated) {
                        let piece: Vec<u8> = pending.drain(..length).collect();
                        if (pass.lock().expect("lock"))(number, &piece) {
                            let _ = server.write_all(&piece);
                        }
                    }
                }
                opened.lock().expect("lock")[number] = false;
            });
        }
    });
    open
}

fn contains(chunk: &[u8], word: &str) -> bool {
    chunk.windows(word.len()).any(|w| w == word.as_bytes())
}

/// The owner goes and comes between the agent's subscription and the answer to
/// its question for the owner.
#[tokio::test(flavor = "multi_thread")]
async fn owner_changes_from_before_the_answer_are_ignored() {
    let bench = bench(None);
    let night = Arc::new(Mutex::new(
        bench.nightlight_with(json!({"values": night_values(3400), "lag": 0.5})),
    ));
    let flap = Arc::downgrade(&night);
    let mut done = false;
    let socket = bench.dir.join("proxy");
    proxy(&socket, &bench.session.address, move |_, chunk| {
        if !done && contains(chunk, "GetNameOwner") && contains(chunk, "org.kde.KWin.NightLight") {
            done = true;
            if let Some(night) = flap.upgrade() {
                night.lock().expect("lock").send(json!({"do": "reown"}));
            }
        }
        true
    });
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SESSION_BUS_ADDRESS",
        format!("unix:path={}", socket.display()),
    );
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;

    // `Ready` means that every source has had its say.
    let state = client.state().await;
    assert_eq!(state["nightLight"]["available"], true, "{state}");
}

/// The system bus stops answering at some point: `Refresh()` stays fast and the
/// source gives up and says so.
async fn a_stalled_system_bus(swallow: Option<&'static str>) {
    let bench = bench(None);
    let socket = bench.dir.join("stalled");
    let _silent = match swallow {
        // Not even the authentication is answered.
        None => Some(UnixListener::bind(&socket).expect("socket")),
        Some(word) => {
            proxy(&socket, &bench.system.address, move |_, chunk| {
                !contains(chunk, word)
            });
            None
        }
    };
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SYSTEM_BUS_ADDRESS",
        format!("unix:path={}", socket.display()),
    );
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;

    for _ in 0..3 {
        let start = Instant::now();
        client.refresh().await;
        let took = start.elapsed();
        assert!(took < Duration::from_millis(1000), "Refresh took {took:?}");
    }
    client
        .wait_last_error(&mut agent, "a time limit", |e| e.contains("location"))
        .await;
}

#[tokio::test(flavor = "multi_thread")]
async fn system_bus_that_never_authenticates() {
    a_stalled_system_bus(None).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn system_bus_that_never_answers_add_match() {
    a_stalled_system_bus(Some("AddMatch")).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn system_bus_that_never_answers_get_name_owner() {
    a_stalled_system_bus(Some("GetNameOwner")).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn sigterm_during_a_stalled_start_ends_the_agent() {
    let bench = bench(None);
    let socket = bench.dir.join("stalled");
    let listener = UnixListener::bind(&socket).expect("socket");
    listener.set_nonblocking(true).expect("nonblocking");
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SESSION_BUS_ADDRESS",
        format!("unix:path={}", socket.display()),
    );
    let mut agent = bench.spawn(command);
    // Connected, and waiting for an answer that never comes.
    let _connection = eventually("the agent to connect", || listener.accept().ok());

    agent.signal("-TERM");
    let status = agent.exit_within(Duration::from_secs(2));
    assert_eq!(status.code(), Some(0), "{status}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_call_made_during_a_run_gets_facts_from_after_it() {
    let bench = bench(None);
    let mut power = bench.powerdevil("vlc");
    let mut night = bench.nightlight_with(json!({"values": night_values(3400), "lag": 0.6}));
    let (mut agent, client) = bench.ready_agent().await;
    client
        .wait_state(&mut agent, "all sources", |s| {
            blocks_sleep(s, "vlc") && temperature(s) == 3400
        })
        .await;
    let [before, _] = settled_reads([&mut power, &mut night]).await;

    let client = Arc::new(client);
    let first = tokio::spawn({
        let client = Arc::clone(&client);
        async move { client.refresh().await }
    });
    eventually("the run to read", || (power.reads() > before).then_some(()));
    // Power management has answered the run, Night Light not yet.
    sleep(Duration::from_millis(100)).await;
    power.set_quietly(json!({"ActiveInhibitions": inhibition("mpv")}));
    client.refresh().await;
    let state = client.state().await;
    assert!(blocks_sleep(&state, "mpv"), "{state}");
    first.await.expect("Refresh");
}

#[tokio::test(flavor = "multi_thread")]
async fn signals_do_not_cut_the_pause_after_a_failed_read_short() {
    let bench = bench(None);
    let (mut agent, client) = bench.ready_agent().await;
    let mut night = bench.nightlight_with(json!({"values": night_values(3400), "fail": true}));
    night.read_times(1);
    night.send(json!({"do": "chatter", "count": 100, "seconds": 3.0}));
    // At the start, and 1 and 3 s later.
    let reads = night.reads();
    assert!(reads <= 4, "{reads} reads while the service signalled");

    night.send(json!({"do": "heal"}));
    client
        .wait_state(&mut agent, "night light", |s| temperature(s) == 3400)
        .await;
}

fn sockets(pid: u32) -> usize {
    fs::read_dir(format!("/proc/{pid}/fd"))
        .expect("fd")
        .filter_map(|entry| fs::read_link(entry.ok()?.path()).ok())
        .filter(|target| target.to_string_lossy().starts_with("socket:"))
        .count()
}

/// The system bus answers the first `AddMatch` of each connection, then nothing.
#[tokio::test(flavor = "multi_thread")]
async fn a_system_bus_that_goes_silent_leaves_no_connection_behind() {
    let bench = bench(None);
    let socket = bench.dir.join("proxy");
    let mut silent = HashSet::new();
    let open = proxy(
        &socket,
        &bench.system.address,
        move |connection, message| {
            if silent.contains(&connection) {
                return false;
            }
            if contains(message, "AddMatch") {
                silent.insert(connection);
            }
            true
        },
    );
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SYSTEM_BUS_ADDRESS",
        format!("unix:path={}", socket.display()),
    );
    let agent = bench.spawn(command);
    let pid = agent.process.0.id();
    let connections = || open.lock().expect("lock").clone();

    eventually("a connection", || (!connections().is_empty()).then_some(()));
    let with_one = sockets(pid);
    eventually("two retries", || (connections().len() >= 3).then_some(()));
    // The next one is 4 s away when the last has failed.
    let what = format!("all connections to close: {:?}", connections());
    eventually(&what, || (!connections().contains(&true)).then_some(()));
    assert!(sockets(pid) < with_one, "{} sockets", sockets(pid));
}

/// One question and the `RemoveMatch` after it get no answer. The session bus
/// must still take new match rules.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_remove_match_does_not_block_the_session_bus_for_good() {
    let bench = bench(None);
    let _night = bench.nightlight(3400);
    let socket = bench.dir.join("proxy");
    let (mut asked, mut removed) = (false, false);
    proxy(&socket, &bench.session.address, move |_, message| {
        if !contains(message, "org.kde.KWin.NightLight") {
            return true;
        }
        if !asked && contains(message, "GetNameOwner") {
            asked = true;
            return false;
        }
        if !removed && contains(message, "RemoveMatch") {
            removed = true;
            return false;
        }
        true
    });
    let mut command = bench.agent_command();
    command.env(
        "DBUS_SESSION_BUS_ADDRESS",
        format!("unix:path={}", socket.display()),
    );
    let mut agent = bench.spawn(command);
    let client = bench.client().await;
    client.wait_ready(&mut agent).await;
    client
        .wait_state(&mut agent, "night light", |s| temperature(s) == 3400)
        .await;
}

/// The binary with arguments only, away from any real bus.
fn cli(args: &[&str]) -> (Option<i32>, String, String) {
    let dir = TempDir::new();
    let nowhere = format!("unix:path={}", dir.join("no-bus").display());
    let mut process = Process(
        command(env!("CARGO_BIN_EXE_macosglass-agent"))
            .args(args)
            .env_clear()
            .env("XDG_RUNTIME_DIR", dir.path())
            .env("DBUS_SESSION_BUS_ADDRESS", &nowhere)
            .env("DBUS_SYSTEM_BUS_ADDRESS", &nowhere)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("agent"),
    );
    let status = eventually("the program to end", || process.0.try_wait().expect("wait"));
    let out = std::io::read_to_string(process.0.stdout.take().expect("stdout")).expect("out");
    let err = std::io::read_to_string(process.0.stderr.take().expect("stderr")).expect("err");
    (status.code(), out, err)
}

#[test]
fn version_is_printed() {
    let (code, out, err) = cli(&["--version"]);
    assert_eq!(code, Some(0), "{err}");
    assert_eq!(
        out,
        format!("macosglass-agent {}\n", env!("CARGO_PKG_VERSION"))
    );
}

#[test]
fn help_names_every_option() {
    let (code, out, err) = cli(&["--help"]);
    assert_eq!(code, Some(0), "{err}");
    for option in [
        "--version",
        "--help",
        "--bus-name",
        "--proc-root",
        "--dev-root",
        "--pw-dump",
        "--history-dir",
        "--plasma-config",
    ] {
        assert!(out.contains(option), "{option} is missing:\n{out}");
    }
}

#[test]
fn unknown_argument_exits_2() {
    for args in [
        &["--bogus"][..],
        &["extra"],
        &["--bus-name"],
        &["--pw-dump"],
    ] {
        let (code, out, err) = cli(args);
        assert_eq!(code, Some(2), "{args:?}: {err}");
        assert!(out.is_empty(), "{out}");
        assert!(err.contains(args[0]), "{args:?}: {err}");
    }
}

/// What the agent holds: match rules on a bus, open descriptors, inotify watches.
#[derive(Debug, PartialEq, Eq)]
struct Held {
    session_rules: u32,
    system_rules: u32,
    descriptors: usize,
    watches: usize,
}

/// Match rules of all connections of process `pid`, as the bus daemon counts them.
async fn match_rules(address: &str, pid: u32) -> u32 {
    let client = Client {
        connection: connect(address).await,
        name: String::new(),
    };
    let bus = |interface: &'static str, member: &'static str| {
        (
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            interface,
            member,
        )
    };
    let (name, path, interface, member) = bus("org.freedesktop.DBus", "ListNames");
    let reply = client
        .call(name, path, interface, member, &())
        .await
        .expect("ListNames");
    let names: Vec<String> = reply.body().deserialize().expect("names");
    let mut rules = 0;
    for unique in names.iter().filter(|n| n.starts_with(':')) {
        let (name, path, interface, member) =
            bus("org.freedesktop.DBus", "GetConnectionUnixProcessID");
        let reply = client.call(name, path, interface, member, unique).await;
        let Ok(owner) = reply.and_then(|r| r.body().deserialize::<u32>()) else {
            continue;
        };
        if owner == pid {
            let (name, path, interface, member) =
                bus("org.freedesktop.DBus.Debug.Stats", "GetConnectionStats");
            let reply = client
                .call(name, path, interface, member, unique)
                .await
                .expect("the bus daemon keeps statistics");
            let stats: HashMap<String, OwnedValue> = reply.body().deserialize().expect("stats");
            rules += u32::try_from(&stats["MatchRules"]).expect("MatchRules");
        }
    }
    rules
}

async fn held(bench: &Bench, pid: u32) -> Held {
    let entries = |dir: String| {
        fs::read_dir(dir)
            .expect("proc")
            .map(|e| e.expect("entry").path())
    };
    Held {
        session_rules: match_rules(&bench.session.address, pid).await,
        system_rules: match_rules(&bench.system.address, pid).await,
        descriptors: entries(format!("/proc/{pid}/fd")).count(),
        watches: entries(format!("/proc/{pid}/fdinfo"))
            .filter_map(|path| fs::read_to_string(path).ok())
            .map(|info| info.lines().filter(|l| l.starts_with("inotify ")).count())
            .sum(),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_accumulates_over_restarts() {
    let bench = bench(Some(ONE_MIC));
    let (mut agent, client) = bench.ready_agent().await;
    let pid = agent.process.0.id();

    let cycle = async |agent: &mut Agent, round: u32| {
        let services = (
            bench.powerdevil("vlc"),
            bench.nightlight(3400),
            bench.geoclue(true),
        );
        client
            .wait_state(agent, "the services", |s| shows_all(s, 3400))
            .await;
        let camera = bench.dev.join(format!("video{round}"));
        fs::write(&camera, "").expect("device");
        add_process(&bench.proc, 100, "cheese", &[&camera]);
        client.refresh().await;
        client
            .wait_state(agent, "the camera", |s| apps(s, "camera") == ["cheese"])
            .await;
        fs::remove_file(&camera).expect("unplug");
        common::remove_process(&bench.proc, 100);
        drop(services);
        client
            .wait_state(agent, "nothing left", |s| {
                s["nightLight"]["available"] == false
                    && apps(s, "camera").is_empty()
                    && !locating(s)
            })
            .await;
    };

    cycle(&mut agent, 0).await;
    sleep(Duration::from_millis(500)).await;
    let before = held(&bench, pid).await;
    assert!(before.session_rules > 0 && before.watches > 0, "{before:?}");
    for round in 1..=10 {
        cycle(&mut agent, round).await;
    }
    // Rules are removed, and watches go, a moment after their owner.
    let start = Instant::now();
    loop {
        // Fewer is fine: what matters is that nothing piles up.
        let after = held(&bench, pid).await;
        if after.session_rules <= before.session_rules
            && after.system_rules <= before.system_rules
            && after.descriptors <= before.descriptors
            && after.watches <= before.watches
        {
            break;
        }
        assert!(start.elapsed() < DEADLINE, "{before:?} became {after:?}");
        sleep(Duration::from_millis(100)).await;
    }
}
