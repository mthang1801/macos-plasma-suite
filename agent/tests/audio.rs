//! `Audio1` on a private bus, with stub tools: nothing here can reach a real
//! audio server.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use common::session::{Bus, Process, command, until};
use common::{DEADLINE, FakePwDump, TempDir};
use futures_util::StreamExt;
use macosglass_agent::audio::bus::{CALLS, INTERFACE, OBJECT_PATH, serve};
use macosglass_agent::audio::start;
use macosglass_agent::audio::tools::Tools;
use macosglass_agent::bus::BUS_NAME;
use serde_json::{Value, json};
use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::{sleep, timeout};
use zbus::{Connection, MessageStream};

/// The directory with the stub tools and what they work on.
struct Stubs(PathBuf);

impl Stubs {
    fn new(dir: &TempDir) -> Self {
        let stubs = Self(dir.create_dir("tools"));
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fake/audio-tool");
        for name in ["wpctl", "pactl", "kwriteconfig6"] {
            symlink(&script, stubs.0.join(name)).unwrap();
        }
        stubs.put("volume", "Volume: 0.30");
        stubs.put("mic", "Volume: 1.00");
        stubs.put("default", "speaker");
        stubs.put(
            "sinks",
            r#"[{"name":"speaker","description":"The speaker"},{"name":"tv","description":"TV"}]"#,
        );
        stubs
    }

    fn put(&self, name: &str, line: &str) {
        fs::write(self.0.join(name), format!("{line}\n")).unwrap();
    }

    fn log(&self) -> Vec<String> {
        let log = fs::read_to_string(self.0.join("log")).unwrap_or_default();
        log.lines().map(str::to_string).collect()
    }

    /// The starts that change something.
    fn changes(&self) -> Vec<String> {
        let mut log = self.log();
        log.retain(|line| !line.contains("get-volume") && !line.contains("--format=json"));
        log
    }

    /// How often the state was read.
    fn readings(&self) -> usize {
        let log = self.log();
        log.iter()
            .filter(|line| line.contains("get-volume @DEFAULT_AUDIO_SINK@"))
            .count()
    }
}

struct Bench {
    stubs: Stubs,
    changes: watch::Sender<u64>,
    client: Connection,
    server: String,
    _tasks: JoinSet<()>,
    bus: Bus,
    _dir: TempDir,
}

async fn bench_with(prepare: impl FnOnce(&Stubs)) -> Bench {
    let dir = TempDir::new();
    let stubs = Stubs::new(&dir);
    prepare(&stubs);
    let bus = Bus::start(&dir);
    let session = bus.connect().await;
    let (publisher, calls) = serve(&session).await.unwrap();
    let (changes, receiver) = watch::channel(0);
    let tools = Tools {
        dir: Some(stubs.0.clone()),
    };
    let tasks = start(tools, session.clone(), publisher, calls, receiver);
    Bench {
        client: bus.connect().await,
        server: session.unique_name().unwrap().to_string(),
        stubs,
        changes,
        _tasks: tasks,
        bus,
        _dir: dir,
    }
}

/// With an agent that is ready.
async fn bench() -> Bench {
    let bench = bench_with(|_| ()).await;
    bench.wait_ready().await;
    bench
}

async fn property(
    client: &Connection,
    server: &str,
    name: &str,
) -> Option<zbus::zvariant::OwnedValue> {
    let body = (INTERFACE, name);
    let call = client.call_method(
        Some(server),
        OBJECT_PATH,
        Some("org.freedesktop.DBus.Properties"),
        "Get",
        &body,
    );
    let reply = timeout(DEADLINE, call).await.expect("an answer").ok()?;
    reply.body().deserialize().ok()
}

async fn state_of(client: &Connection, server: &str) -> Value {
    let state = property(client, server, "State").await;
    let text = state.map(|state| String::try_from(state).unwrap());
    serde_json::from_str(&text.unwrap_or_default()).unwrap_or(Value::Null)
}

impl Bench {
    async fn ready(&self) -> bool {
        let ready = property(&self.client, &self.server, "Ready").await;
        ready.is_some_and(|ready| bool::try_from(ready).unwrap())
    }

    async fn wait_ready(&self) {
        let start = Instant::now();
        while !self.ready().await {
            assert!(start.elapsed() < DEADLINE, "never ready");
            sleep(common::STEP).await;
        }
    }

    async fn state(&self) -> Value {
        state_of(&self.client, &self.server).await
    }

    async fn wait_state(&self, what: &str, check: impl Fn(&Value) -> bool) -> Value {
        let start = Instant::now();
        loop {
            let state = self.state().await;
            if check(&state) {
                return state;
            }
            assert!(start.elapsed() < DEADLINE, "{what}: {state}");
            sleep(common::STEP).await;
        }
    }

    async fn call<B>(&self, member: &str, body: &B) -> Result<Value, String>
    where
        B: serde::Serialize + zbus::zvariant::DynamicType,
    {
        let call = self.client.call_method(
            Some(self.server.as_str()),
            OBJECT_PATH,
            Some(INTERFACE),
            member,
            body,
        );
        let reply = timeout(3 * DEADLINE, call).await.expect("an answer");
        let text: String = reply
            .map_err(|e| e.to_string())?
            .body()
            .deserialize()
            .unwrap();
        Ok(serde_json::from_str(&text).unwrap())
    }

    fn change(&self) {
        self.changes.send_modify(|count| *count += 1);
    }
}

#[tokio::test]
async fn publishes_state_before_ready() {
    let bench = bench_with(|stubs| stubs.put("slow---format=json", "0.2")).await;
    let mut signals = MessageStream::from(&bench.client);
    bench
        .client
        .call_method(
            Some("org.freedesktop.DBus"),
            "/org/freedesktop/DBus",
            Some("org.freedesktop.DBus"),
            "AddMatch",
            &format!("type='signal',path='{OBJECT_PATH}'"),
        )
        .await
        .unwrap();
    assert!(!bench.ready().await, "ready before anything was read");

    let mut seen = Vec::new();
    while !seen.iter().any(|name| name == "Ready") {
        let message = timeout(DEADLINE, signals.next())
            .await
            .expect("a signal in time")
            .unwrap()
            .unwrap();
        if message.header().member().map(|m| m.as_str()) != Some("PropertiesChanged") {
            continue;
        }
        let body = message.body();
        let (_, changed, _): Changed = body.deserialize().unwrap();
        seen.extend(changed.into_keys());
    }
    assert_eq!(seen, ["State", "Ready"]);
    assert_eq!(
        bench.state().await,
        json!({"ok": true, "volume": 30, "muted": false, "micAvailable": true,
               "micMuted": false, "defaultSink": "speaker", "defaultSinkLabel": "The speaker",
               "sinks": [{"name": "speaker", "label": "The speaker", "active": true},
                         {"name": "tv", "label": "TV", "active": false}]})
    );
}

async fn last_error(bench: &Bench) -> String {
    let error = property(&bench.client, &bench.server, "LastError").await;
    error.map_or_else(String::new, |error| String::try_from(error).unwrap())
}

#[tokio::test]
async fn a_missing_tool_is_said_and_tried_again() {
    let bench = bench_with(|stubs| {
        fs::rename(stubs.0.join("pactl"), stubs.0.join("away")).unwrap();
    })
    .await;
    let start = Instant::now();
    while !last_error(&bench).await.contains("pactl") {
        assert!(start.elapsed() < DEADLINE, "no error");
        sleep(common::STEP).await;
    }
    assert!(!bench.ready().await, "there is no state to show");
    assert!(bench.call("Status", &()).await.is_err());
    // Without a word from PipeWire.
    fs::rename(bench.stubs.0.join("away"), bench.stubs.0.join("pactl")).unwrap();
    bench.wait_ready().await;
    assert_eq!(bench.state().await["volume"], 30);
    while !last_error(&bench).await.is_empty() {
        assert!(start.elapsed() < DEADLINE, "still an error");
        sleep(common::STEP).await;
    }
}

/// Who hears that all is well again takes the state for true.
#[tokio::test]
async fn the_new_state_comes_before_the_end_of_an_error() {
    let bench = bench().await;
    let away = bench.stubs.0.join("away");
    fs::rename(bench.stubs.0.join("pactl"), &away).unwrap();
    assert!(bench.call("Status", &()).await.is_err());
    assert!(last_error(&bench).await.contains("pactl"));
    let mut signals = MessageStream::for_match_rule(
        zbus::MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .path(OBJECT_PATH)
            .unwrap()
            .build(),
        &bench.client,
        None,
    )
    .await
    .unwrap();
    bench.stubs.put("volume", "Volume: 0.80");
    fs::rename(&away, bench.stubs.0.join("pactl")).unwrap();
    let mut seen = Vec::new();
    while seen.len() < 2 {
        let signal = timeout(DEADLINE, signals.next()).await.unwrap().unwrap();
        let (_, changed, _): (
            String,
            std::collections::BTreeMap<String, zbus::zvariant::OwnedValue>,
            Vec<String>,
        ) = signal.unwrap().body().deserialize().unwrap();
        seen.extend(changed.into_keys());
    }
    assert_eq!(seen, ["State", "LastError"]);
}

#[tokio::test]
async fn a_failed_pactl_is_tried_again() {
    let bench = bench_with(|stubs| stubs.put("fail---format=json", "")).await;
    bench.wait_ready().await;
    // As the Python helper says it.
    let state = bench.state().await;
    assert_eq!((&state["ok"], &state["sinks"]), (&json!(true), &json!([])));
    fs::remove_file(bench.stubs.0.join("fail---format=json")).unwrap();
    bench
        .wait_state("the sinks", |s| s["defaultSink"] == "speaker")
        .await;
}

#[tokio::test]
async fn a_tool_that_goes_on_failing_is_left_alone() {
    let bench = bench_with(|stubs| stubs.put("fail---format=json", "")).await;
    // Read at once and after 1, 2 and 4 s.
    until("four readings", || bench.stubs.readings() == 4).await;
    sleep(Duration::from_secs(9)).await;
    assert_eq!(bench.stubs.readings(), 4);
}

#[tokio::test]
async fn an_old_reading_never_follows_an_answer() {
    let bench = bench().await;
    let seen = states(&bench).await;
    for volume in [50_u32, 60, 70] {
        bench.stubs.put("slow-get-volume", "0.1");
        // A reading of the old value is under way when the call comes.
        bench.change();
        sleep(Duration::from_millis(80)).await;
        let answer = bench.call("SetVolume", &volume).await.unwrap();
        assert_eq!(answer["volume"], volume);
        let answered = seen.lock().unwrap().len();
        sleep(Duration::from_millis(600)).await;
        let later = seen.lock().unwrap()[answered..].to_vec();
        assert!(
            later.iter().all(|seen| *seen == volume),
            "{volume}: {later:?}"
        );
    }
}

/// The volumes `State` is signalled with, from now on.
async fn states(bench: &Bench) -> std::sync::Arc<std::sync::Mutex<Vec<u32>>> {
    let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let listener = bench.bus.connect().await;
    let rule = format!("type='signal',path='{OBJECT_PATH}',member='PropertiesChanged'");
    let mut signals = MessageStream::for_match_rule(rule.as_str(), &listener, None)
        .await
        .unwrap();
    let store = seen.clone();
    tokio::spawn(async move {
        while let Some(Ok(message)) = signals.next().await {
            let body = message.body();
            let (_, changed, _): Changed = body.deserialize().unwrap();
            if let Some(zbus::zvariant::Value::Str(text)) = changed.get("State") {
                let state: Value = serde_json::from_str(text).unwrap();
                let volume = u32::try_from(state["volume"].as_u64().unwrap()).unwrap();
                store.lock().unwrap().push(volume);
            }
        }
    });
    seen
}

type Changed<'a> = (
    String,
    std::collections::HashMap<String, zbus::zvariant::Value<'a>>,
    Vec<String>,
);

#[tokio::test]
async fn follows_a_change() {
    let bench = bench().await;
    bench.stubs.put("volume", "Volume: 0.55 [MUTED]");
    bench.change();
    let state = bench.wait_state("volume 55", |s| s["volume"] == 55).await;
    assert_eq!(state["muted"], true);
}

#[tokio::test]
async fn idle_starts_nothing() {
    let bench = bench().await;
    // Observation window: whatever the start still had to do is over.
    sleep(Duration::from_millis(300)).await;
    let before = bench.stubs.log().len();
    sleep(Duration::from_secs(2)).await;
    assert_eq!(bench.stubs.log().len(), before);
}

#[tokio::test]
async fn a_burst_is_read_a_few_times() {
    let bench = bench().await;
    let before = bench.stubs.readings();
    for i in 1..=200 {
        bench
            .stubs
            .put("volume", &format!("Volume: {}", f64::from(i % 100) / 100.0));
        bench.change();
        sleep(Duration::from_millis(5)).await;
    }
    bench.stubs.put("volume", "Volume: 0.77");
    bench.change();
    bench
        .wait_state("the last one", |s| s["volume"] == 77)
        .await;
    let readings = bench.stubs.readings() - before;
    assert!((2..=40).contains(&readings), "{readings} readings");
}

#[tokio::test]
async fn actions_run_in_order_and_answer_with_the_state() {
    let bench = bench().await;
    let state = bench.call("SetVolume", &(45_u32)).await.unwrap();
    assert_eq!((&state["ok"], &state["volume"]), (&json!(true), &json!(45)));
    assert_eq!(bench.call("ToggleMute", &()).await.unwrap()["muted"], true);
    assert_eq!(
        bench.call("ToggleMicMute", &()).await.unwrap()["micMuted"],
        true
    );
    let state = bench.call("SetSink", &("tv")).await.unwrap();
    assert_eq!(state["defaultSinkLabel"], "TV");
    assert_eq!(bench.state().await, state, "the property follows");
    assert_eq!(bench.call("Status", &()).await.unwrap(), state);
    assert_eq!(
        bench.stubs.changes(),
        [
            "wpctl set-volume @DEFAULT_AUDIO_SINK@ 45%",
            "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle",
            "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle",
            "pactl set-default-sink tv",
        ]
    );
}

#[tokio::test]
async fn volume_above_100_is_cut() {
    let bench = bench().await;
    assert_eq!(
        bench.call("SetVolume", &(4000_u32)).await.unwrap()["volume"],
        100
    );
    assert_eq!(
        bench.call("SetVolume", &(0_u32)).await.unwrap()["volume"],
        0
    );
}

#[tokio::test]
async fn sink_names_are_exact() {
    let bench = bench().await;
    let name = format!("bluez {}; $(x)", "ä".repeat(300));
    bench.call("SetSink", &name).await.unwrap();
    assert_eq!(
        bench.stubs.changes(),
        [format!("pactl set-default-sink {name}")]
    );
}

#[tokio::test]
async fn a_name_like_an_option_is_refused() {
    let bench = bench().await;
    for name in ["", "--server=elsewhere", "-s"] {
        assert!(bench.call("SetSink", &name).await.is_err(), "{name:?}");
    }
    assert!(bench.stubs.changes().is_empty());
}

#[tokio::test]
async fn a_tool_that_fails_shows_the_state_as_it_is() {
    let bench = bench().await;
    bench.stubs.put("fail-set-mute", "");
    let state = bench.call("ToggleMicMute", &()).await.unwrap();
    assert_eq!(state["micMuted"], false);
    assert_eq!(bench.stubs.changes().len(), 1, "tried once");
}

#[tokio::test]
async fn a_hanging_tool_ends_after_2_s() {
    let bench = bench().await;
    bench.stubs.put("slow-set-mute", "30");
    let start = Instant::now();
    let state = bench.call("ToggleMute", &()).await.unwrap();
    let took = start.elapsed();
    assert_eq!(state["muted"], false);
    assert!(took >= Duration::from_millis(1900), "{took:?}");
    assert!(took < Duration::from_millis(3500), "{took:?}");
    // It works on.
    assert_eq!(
        bench.call("SetVolume", &(5_u32)).await.unwrap()["volume"],
        5
    );
}

#[tokio::test]
async fn a_call_that_waited_too_long_does_not_run() {
    let bench = bench().await;
    bench.stubs.put("slow-set-mute", "30");
    let (first, second) = tokio::join!(bench.call("ToggleMute", &()), async {
        // Behind the first one.
        sleep(Duration::from_millis(100)).await;
        // A second hanging one keeps the third waiting for more than 2 s.
        let hanging = bench.call("ToggleMicMute", &());
        let late = async {
            sleep(Duration::from_millis(100)).await;
            bench.call("SetVolume", &(9_u32)).await
        };
        tokio::join!(hanging, late).1
    });
    assert!(first.is_ok());
    let error = second.unwrap_err();
    assert!(error.contains("LimitsExceeded"), "{error}");
    assert!(
        !bench
            .stubs
            .changes()
            .iter()
            .any(|line| line.contains("set-volume"))
    );
}

#[tokio::test]
async fn the_queue_is_bounded() {
    let bench = bench().await;
    bench.stubs.put("slow-set-mute", "1");
    let calls = (0..CALLS + 10).map(|_| bench.call("Status", &()));
    let (_, answers) = tokio::join!(bench.call("ToggleMute", &()), async {
        until("the first one runs", || !bench.stubs.changes().is_empty()).await;
        futures_util::future::join_all(calls).await
    });
    let refused = answers.iter().filter(|answer| answer.is_err()).count();
    assert!((9..=11).contains(&refused), "{refused} refused");
    assert!(
        answers
            .iter()
            .flat_map(|answer| answer.as_ref().err())
            .all(|error| error.contains("LimitsExceeded"))
    );
    // Those that waited are answered, and new ones are taken again.
    assert!(bench.call("Status", &()).await.is_ok());
}

/// KWin with a Night Light that `reconfigure` counts on.
struct KWin {
    enabled: bool,
}

#[zbus::interface(name = "org.kde.KWin.NightLight")]
impl KWin {
    #[zbus(property, name = "enabled")]
    fn enabled(&self) -> bool {
        self.enabled
    }
}

struct Reconfigured(std::sync::Arc<std::sync::atomic::AtomicUsize>);

#[zbus::interface(name = "org.kde.KWin")]
impl Reconfigured {
    #[zbus(name = "reconfigure")]
    fn reconfigure(&self) {
        self.0.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    }
}

#[tokio::test]
async fn night_light_turns_over() {
    let bench = bench().await;
    for (enabled, written) in [(true, "false"), (false, "true")] {
        let count = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let kwin = bench.bus.connect().await;
        let server = kwin.object_server();
        let night = KWin { enabled };
        server.at("/org/kde/KWin/NightLight", night).await.unwrap();
        server
            .at("/KWin", Reconfigured(count.clone()))
            .await
            .unwrap();
        kwin.request_name("org.kde.KWin.NightLight").await.unwrap();
        kwin.request_name("org.kde.KWin").await.unwrap();

        let answer = bench.call("ToggleNightLight", &()).await.unwrap();
        assert_eq!(answer, json!({"ok": true, "enabled": !enabled}));
        assert_eq!(count.load(std::sync::atomic::Ordering::SeqCst), 1);
        assert_eq!(
            bench.stubs.changes().pop().unwrap(),
            format!("kwriteconfig6 --file kwinrc --group NightColor --key Active {written}")
        );
    }
}

#[tokio::test]
async fn night_light_without_kwin_turns_on() {
    let bench = bench().await;
    let answer = bench.call("ToggleNightLight", &()).await.unwrap();
    assert_eq!(answer, json!({"ok": true, "enabled": true}));
}

/// The built agent: PipeWire's changes reach the state, also over a restart.
#[tokio::test]
async fn follows_a_restart() {
    let dir = TempDir::new();
    let stubs = Stubs::new(&dir);
    let bus = Bus::start(&dir);
    let runtime = dir.create_dir("run");
    let _socket = UnixListener::bind(runtime.join("pipewire-0")).unwrap();
    let pw = FakePwDump::new(
        "def sink(mute):\n    n = node(57, 'Audio/Sink', state='suspended', node_name='speaker')\n    \
         n['info']['params'] = {'Props': [{'mute': mute}]}\n    return n\n\
         emit(sink(False))\n\
         if RUN == 1:\n    wait_for('change')\n    emit(sink(True))\n    wait_for('exit')\n    \
         sys.exit(0)\nstay()\n",
    );
    let agent = command(env!("CARGO_BIN_EXE_macosglass-agent"))
        .arg("--pw-dump")
        .arg(pw.program())
        .arg("--tool-dir")
        .arg(&stubs.0)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", dir.path())
        .env("XDG_RUNTIME_DIR", &runtime)
        .env("DBUS_SESSION_BUS_ADDRESS", &bus.address)
        .env("DBUS_SYSTEM_BUS_ADDRESS", &bus.address)
        .spawn()
        .unwrap();
    let _agent = Process(agent);
    let client = bus.connect().await;
    let wait = async |volume: u32| {
        let start = Instant::now();
        while state_of(&client, BUS_NAME).await["volume"] != volume {
            assert!(start.elapsed() < DEADLINE, "never at {volume}");
            sleep(common::STEP).await;
        }
    };
    wait(30).await;
    // Nothing tells the agent of this one yet.
    stubs.put("volume", "Volume: 0.40");
    pw.signal("change");
    wait(40).await;
    // What changes while `pw-dump` is away is seen, too.
    stubs.put("volume", "Volume: 0.50");
    pw.signal("exit");
    wait(50).await;
    until("a second pw-dump", || pw.starts().len() == 2).await;
}
