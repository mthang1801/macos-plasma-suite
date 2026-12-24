//! `Menu1` on a private bus, with an application, KDE and a bar that are all
//! made up here.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::HashMap;
use std::time::{Duration, Instant};

use common::menu::{Application, Kded, MENU_PATH, golden, golden_names};
use common::session::{Bus, Process, command};
use common::{DEADLINE, STEP, TempDir};
use macosglass_agent::bus::BUS_NAME;
use macosglass_agent::menu::bus::{CALLS, HOLDS, INTERFACE, OBJECT_PATH, VIEW_NAME, serve};
use macosglass_agent::menu::wire::MAX_NODES;
use macosglass_agent::tools;
use serde::Serialize;
use serde_json::{Value as Json, json};
use tokio::task::JoinSet;
use tokio::time::{sleep, timeout};
use zbus::fdo::{DBusProxy, RequestNameFlags};
use zbus::zvariant::{DynamicType, OwnedValue, Value};
use zbus::{Connection, names::BusName};

struct Bench {
    agent: Connection,
    server: String,
    /// The connection of a Top Bar.
    bar: Connection,
    app: Connection,
    app_name: String,
    bus: Bus,
    _tasks: JoinSet<()>,
    _dir: TempDir,
}

async fn bench() -> Bench {
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    let agent = bus.connect().await;
    let tasks = serve(&agent).await.unwrap();
    let app = bus.connect().await;
    Bench {
        server: agent.unique_name().unwrap().to_string(),
        bar: bus.connect().await,
        app_name: app.unique_name().unwrap().to_string(),
        app,
        agent,
        bus,
        _tasks: tasks,
        _dir: dir,
    }
}

type Answer = Result<Option<String>, String>;

/// The text of the answer, or the name of the D-Bus error.
async fn call<B>(from: &Connection, server: &str, method: &str, body: &B) -> Answer
where
    B: Serialize + DynamicType,
{
    let sent = from.call_method(Some(server), OBJECT_PATH, Some(INTERFACE), method, body);
    match timeout(DEADLINE, sent).await.expect("an answer in time") {
        Ok(reply) => Ok(reply.body().deserialize().ok()),
        Err(zbus::Error::MethodError(name, ..)) => {
            Err(name.rsplit('.').next().unwrap().to_string())
        }
        Err(other) => panic!("{other}"),
    }
}

fn json_of(answer: Answer) -> Json {
    serde_json::from_str(&answer.expect("no error").expect("a text")).expect("JSON")
}

impl Bench {
    async fn ask<B: Serialize + DynamicType>(&self, method: &str, body: &B) -> Json {
        json_of(call(&self.bar, &self.server, method, body).await)
    }

    /// The call that a command of the Python bridge stands for.
    async fn run(&self, arguments: &[&str]) -> Json {
        let (app, path) = (self.app_name.as_str(), MENU_PATH);
        match arguments {
            ["toplevel"] => self.ask("TopLevel", &(app, path)).await,
            ["submenu", id] => self.ask("SubMenu", &(app, path, id)).await,
            ["trigger", id] => self.ask("Trigger", &(app, path, id)).await,
            ["search", query] => self.ask("Search", &(app, path, query, 12_u32)).await,
            ["search", query, limit] => {
                let limit = u32::try_from(limit.parse::<i64>().unwrap().max(0)).unwrap();
                self.ask("Search", &(app, path, query, limit)).await
            }
            ["find-settings"] => self.ask("FindSettings", &(app, path)).await,
            other => panic!("{other:?}"),
        }
    }

    async fn hold(&self, token: &str) -> Answer {
        call(&self.bar, &self.server, "HoldView", &(token,)).await
    }

    async fn release(&self, token: &str) -> Answer {
        call(&self.bar, &self.server, "ReleaseView", &(token,)).await
    }

    /// Who has the name that says that there is a menu bar.
    async fn owner(&self) -> Option<String> {
        let bus = DBusProxy::new(&self.app).await.unwrap();
        let name = BusName::try_from(VIEW_NAME).unwrap();
        bus.get_name_owner(name).await.ok().map(|o| o.to_string())
    }

    async fn wait_owner(&self, owner: Option<&str>) {
        let start = Instant::now();
        loop {
            let found = self.owner().await;
            if found.as_deref() == owner {
                return;
            }
            assert!(start.elapsed() < DEADLINE, "{found:?}, not {owner:?}");
            sleep(STEP).await;
        }
    }

    async fn last_error(&self) -> String {
        let reply = self
            .bar
            .call_method(
                Some(self.server.as_str()),
                OBJECT_PATH,
                Some("org.freedesktop.DBus.Properties"),
                "Get",
                &(INTERFACE, "LastError"),
            )
            .await
            .unwrap();
        let value: OwnedValue = reply.body().deserialize().unwrap();
        value.try_into().unwrap()
    }
}

async fn until(what: &str, mut check: impl AsyncFnMut() -> bool) {
    let start = Instant::now();
    while !check().await {
        assert!(start.elapsed() < DEADLINE, "timed out waiting for {what}");
        sleep(STEP).await;
    }
}

fn sorted(mut calls: Vec<Json>) -> Vec<String> {
    calls.sort_by_key(ToString::to_string);
    calls.iter().map(ToString::to_string).collect()
}

#[tokio::test]
async fn answers_and_calls_are_those_of_python() {
    let bench = bench().await;
    for name in golden_names() {
        let recorded = golden(&name);
        for case in recorded["cases"].as_array().unwrap() {
            let application = Application::show(&bench.app, &recorded["menu"]).await;
            let arguments: Vec<&str> = case["arguments"]
                .as_array()
                .unwrap()
                .iter()
                .map(|a| a.as_str().unwrap())
                .collect();
            let mut answer = bench.run(&arguments).await;
            if answer["ok"] != true {
                assert_ne!(answer["error"], "", "{name} {arguments:?}");
                answer["error"] = "…".into();
            }
            assert_eq!(answer, case["answer"], "{name} {arguments:?}");
            let calls = case["calls"].as_array().unwrap().clone();
            assert_eq!(application.calls(), calls, "{name} {arguments:?}");
            let server = bench.app.object_server();
            server
                .remove::<Application, _>(MENU_PATH)
                .await
                .expect("removed");
        }
    }
}

#[tokio::test]
async fn an_application_that_hangs_ends_at_its_limit() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    for (method, arguments, least, most) in [
        // Without that answer the menu is read anyway.
        ("AboutToShow", vec!["toplevel"], 490, 1200),
        ("GetLayout", vec!["toplevel"], 690, 1300),
        ("GetLayout", vec!["submenu", "1"], 690, 1300),
        ("GetLayout", vec!["search", "find"], 1790, 2600),
        ("GetLayout", vec!["find-settings"], 590, 1200),
        ("Event", vec!["submenu", "24"], 390, 1200),
        ("Event", vec!["trigger", "12"], 690, 1300),
    ] {
        application.hang(method);
        let start = Instant::now();
        let answer = bench.run(&arguments).await;
        let took = start.elapsed().as_millis();
        assert!(
            (least..most).contains(&took),
            "{method} {arguments:?}: {took}"
        );
        let still = method == "AboutToShow" || arguments[0] == "submenu" && method == "Event";
        assert_eq!(answer["ok"], still, "{method} {arguments:?}: {answer}");
    }
}

#[tokio::test]
async fn a_click_is_sent_once() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    assert_eq!(bench.run(&["trigger", "12"]).await["triggered"], 12);
    assert_eq!(application.calls(), [json!(["Event", 12, "clicked", ""])]);
    application.hang("Event");
    assert_eq!(bench.run(&["trigger", "13"]).await["ok"], false);
    sleep(Duration::from_millis(300)).await;
    assert_eq!(application.calls().len(), 2);
}

#[tokio::test]
async fn an_application_that_goes_is_an_error() {
    let bench = bench().await;
    let app = bench.app_name.clone();
    // Nobody shows a menu there.
    assert_eq!(bench.run(&["toplevel"]).await["ok"], false);
    for (service, path) in [
        ("org.example.Nobody", MENU_PATH),
        ("no name", MENU_PATH),
        ("", MENU_PATH),
        (app.as_str(), "no path"),
        (app.as_str(), ""),
    ] {
        let answer = bench.ask("TopLevel", &(service, path)).await;
        assert_eq!(answer["ok"], false, "{service} {path}");
        assert_ne!(answer["error"], "", "{service} {path}");
    }
    // As Python: nothing to look for, no error.
    for (service, path) in [("", MENU_PATH), (app.as_str(), "")] {
        let answer = bench.ask("Search", &(service, path, "x", 12_u32)).await;
        assert_eq!(answer, json!({"ok": true, "items": []}));
        let answer = bench.ask("FindSettings", &(service, path)).await;
        assert_eq!(answer, json!({"ok": true, "item": null}));
    }
}

#[tokio::test]
async fn a_wrong_number_is_refused() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    let app = bench.app_name.as_str();
    for id in ["", "x", "1.5", "2147483648"] {
        for method in ["SubMenu", "Trigger"] {
            let body = (app, MENU_PATH, id);
            let answer = call(&bench.bar, &bench.server, method, &body).await;
            assert_eq!(answer, Err("InvalidArgs".into()), "{method} {id}");
        }
    }
    assert!(application.calls().is_empty());
    let answer = bench.ask("SubMenu", &(app, MENU_PATH, "-7")).await;
    assert_eq!(answer["ok"], false, "a number, but of nothing");
    assert_eq!(sorted(application.calls()).len(), 2);
}

#[tokio::test]
async fn an_answer_that_is_too_large_is_an_error() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    let picture = HashMap::from([("icon-data".into(), Value::new("x".repeat(5 << 20)))]);
    application.answer_with((0, picture, vec![]));
    let answer = bench.run(&["toplevel"]).await;
    assert_eq!(answer["ok"], false);
    assert!(
        answer["error"].as_str().unwrap().contains("too large"),
        "{answer}"
    );
    let child = |id| Value::new((id, HashMap::<String, Value>::new(), Vec::<Value>::new()));
    let many = (1..=MAX_NODES as i32).map(child).collect();
    application.answer_with((0, HashMap::new(), many));
    assert_eq!(bench.run(&["search", "x"]).await["ok"], false);
}

#[tokio::test]
async fn a_slow_application_holds_up_no_other() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    let other = bench.bus.connect().await;
    Application::show(&other, &golden("vietnamese")["menu"]).await;
    let other = other.unique_name().unwrap().to_string();
    application.hang("GetLayout");
    let quick = async {
        sleep(Duration::from_millis(100)).await;
        let start = Instant::now();
        let answer = bench.ask("TopLevel", &(other.as_str(), MENU_PATH)).await;
        assert_eq!(answer["items"].as_array().unwrap().len(), 3);
        assert!(start.elapsed() < Duration::from_millis(300));
        assert_eq!(bench.hold("bar").await, Ok(None));
        assert!(start.elapsed() < Duration::from_millis(400));
    };
    let (slow, ()) = tokio::join!(bench.run(&["toplevel"]), quick);
    assert_eq!(slow["ok"], false);
}

#[tokio::test]
async fn too_many_calls_are_refused() {
    let bench = bench().await;
    let application = Application::show(&bench.app, &golden("editor")["menu"]).await;
    application.hang("GetLayout");
    let body = (bench.app_name.as_str(), MENU_PATH);
    let calls = (0..CALLS + 4).map(|_| call(&bench.bar, &bench.server, "TopLevel", &body));
    let answers = futures_util::future::join_all(calls).await;
    let refused = answers
        .iter()
        .filter(|a| **a == Err("LimitsExceeded".into()));
    assert_eq!(refused.count(), 4);
    // They are free again.
    application.hang("");
    assert_eq!(bench.run(&["toplevel"]).await["ok"], true);
}

#[tokio::test]
async fn the_view_is_held_while_a_bar_wants_it() {
    let bench = bench().await;
    let kded = Kded::start(&bench.app, true).await;
    assert_eq!(bench.owner().await, None);
    assert_eq!(bench.hold("one").await, Ok(None));
    // At once: the answer says that the bus knows.
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    assert_eq!(bench.hold("two").await, Ok(None));
    assert_eq!(bench.hold("two").await, Ok(None), "the same hold");
    assert_eq!(bench.release("one").await, Ok(None));
    assert_eq!(bench.release("never-held").await, Ok(None));
    sleep(Duration::from_millis(100)).await;
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    assert_eq!(bench.release("two").await, Ok(None));
    bench.wait_owner(None).await;
    assert_eq!(bench.hold("three").await, Ok(None));
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    until("reconfigure", async || kded.calls().len() == 2).await;
    assert_eq!(kded.calls(), ["reconfigure", "reconfigure"]);
    assert_eq!(bench.last_error().await, "");
}

#[tokio::test]
async fn a_release_that_comes_first_wins() {
    let bench = bench().await;
    assert_eq!(bench.release("bar").await, Ok(None));
    assert_eq!(bench.hold("bar").await, Ok(None));
    sleep(Duration::from_millis(100)).await;
    assert_eq!(bench.owner().await, None);
    // Of this caller only.
    let other = bench.bus.connect().await;
    call(&other, &bench.server, "HoldView", &("bar",))
        .await
        .unwrap();
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
}

#[tokio::test]
async fn a_caller_that_goes_releases_its_hold() {
    let bench = bench().await;
    let shell = bench.bus.connect().await;
    for token in ["one", "two"] {
        call(&shell, &bench.server, "HoldView", &(token,))
            .await
            .unwrap();
    }
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    drop(shell);
    bench.wait_owner(None).await;
}

fn rule(n: usize) -> zbus::MatchRule<'static> {
    let rule = zbus::MatchRule::builder().msg_type(zbus::message::Type::Signal);
    rule.arg(0, format!("full{n}")).unwrap().build()
}

/// Has the bus refuse the agent any further rule; the number of those it took.
async fn fill(agent: &DBusProxy<'_>) -> usize {
    let mut rules = 0;
    while agent.add_match_rule(rule(rules)).await.is_ok() {
        rules += 1;
        assert!(rules < 5000, "the bus takes any number");
    }
    rules
}

/// A bar never asks again, so its hold ends with nothing but the bar.
#[tokio::test]
async fn a_bus_that_refuses_ends_no_hold() {
    let bench = bench().await;
    let agent = DBusProxy::new(&bench.agent).await.unwrap();
    let rules = fill(&agent).await;
    let shell = bench.bus.connect().await;
    let hold = call(&shell, &bench.server, "HoldView", &("bar",));
    hold.await.unwrap();
    sleep(Duration::from_millis(300)).await;
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    for n in 0..rules {
        agent.remove_match_rule(rule(n)).await.unwrap();
    }
    drop(shell);
    bench.wait_owner(None).await;
}

#[tokio::test]
async fn a_caller_that_goes_while_the_bus_refuses() {
    let bench = bench().await;
    let agent = DBusProxy::new(&bench.agent).await.unwrap();
    fill(&agent).await;
    let shell = bench.bus.connect().await;
    let hold = call(&shell, &bench.server, "HoldView", &("bar",));
    hold.await.unwrap();
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
    drop(shell);
    bench.wait_owner(None).await;
}

#[tokio::test]
async fn a_caller_that_is_already_gone_leaves_none() {
    let bench = bench().await;
    for _ in 0..20 {
        let shell = bench.bus.connect().await;
        let message = zbus::Message::method_call(OBJECT_PATH, "HoldView")
            .unwrap()
            .destination(bench.server.as_str())
            .unwrap()
            .interface(INTERFACE)
            .unwrap()
            .build(&("bar",))
            .unwrap();
        shell.send(&message).await.unwrap();
        drop(shell);
    }
    sleep(Duration::from_millis(200)).await;
    bench.wait_owner(None).await;
    // Nothing is left that would count.
    for token in 0..HOLDS {
        assert_eq!(bench.hold(&token.to_string()).await, Ok(None));
    }
}

#[tokio::test]
async fn waits_behind_another_owner_and_follows() {
    let bench = bench().await;
    let kded = Kded::start(&bench.app, true).await;
    let python = bench.bus.connect().await;
    let bus = DBusProxy::new(&python).await.unwrap();
    let name = || VIEW_NAME.try_into().unwrap();
    bus.request_name(name(), RequestNameFlags::DoNotQueue.into())
        .await
        .unwrap();
    let start = Instant::now();
    assert_eq!(bench.hold("bar").await, Ok(None));
    assert!(start.elapsed() < Duration::from_millis(500));
    let owner = python.unique_name().unwrap().to_string();
    assert_eq!(bench.owner().await, Some(owner));
    sleep(Duration::from_millis(200)).await;
    assert!(kded.calls().is_empty(), "not its turn yet");
    drop(bus);
    drop(python);
    bench.wait_owner(Some(&bench.server)).await;
    until("reconfigure", async || kded.calls() == ["reconfigure"]).await;
}

#[tokio::test]
async fn a_release_while_it_waits() {
    let bench = bench().await;
    let python = bench.bus.connect().await;
    python.request_name(VIEW_NAME).await.unwrap();
    assert_eq!(bench.hold("bar").await, Ok(None));
    assert_eq!(bench.release("bar").await, Ok(None));
    sleep(Duration::from_millis(100)).await;
    python.release_name(VIEW_NAME).await.unwrap();
    sleep(Duration::from_millis(200)).await;
    assert_eq!(bench.owner().await, None);
}

#[tokio::test]
async fn loads_the_registrar_only_when_missing() {
    let bench = bench().await;
    let kded = Kded::start(&bench.app, false).await;
    assert_eq!(bench.hold("bar").await, Ok(None));
    until("both", async || kded.calls().len() == 2).await;
    assert_eq!(kded.calls(), ["load appmenu", "reconfigure"]);
    assert_eq!(bench.last_error().await, "");
}

#[tokio::test]
async fn a_module_that_does_not_load_is_said() {
    let bench = bench().await;
    let kded = Kded::start(&bench.app, false).await;
    kded.refuse();
    assert_eq!(bench.hold("bar").await, Ok(None));
    until("the error", async || !bench.last_error().await.is_empty()).await;
    // Held all the same, as by Python.
    assert_eq!(bench.owner().await, Some(bench.server.clone()));
}

#[tokio::test]
async fn a_kded_that_hangs_holds_up_nothing() {
    let bench = bench().await;
    Application::show(&bench.app, &golden("editor")["menu"]).await;
    let desktop = bench.bus.connect().await;
    let kded = Kded::start(&desktop, false).await;
    kded.hang();
    let start = Instant::now();
    assert_eq!(bench.hold("bar").await, Ok(None));
    until("the call", async || !kded.calls().is_empty()).await;
    assert_eq!(bench.run(&["toplevel"]).await["ok"], true);
    assert_eq!(bench.release("bar").await, Ok(None));
    bench.wait_owner(None).await;
    assert!(start.elapsed() < Duration::from_millis(450));
}

#[tokio::test]
async fn odd_tokens_are_refused() {
    let bench = bench().await;
    for token in ["", "a b", "ä", "a/b", &"x".repeat(65)] {
        assert_eq!(
            bench.hold(token).await,
            Err("InvalidArgs".into()),
            "{token}"
        );
        assert_eq!(bench.release(token).await, Err("InvalidArgs".into()));
    }
    assert_eq!(bench.owner().await, None);
    assert_eq!(bench.hold(&"x".repeat(64)).await, Ok(None));
    assert_eq!(bench.hold("tb-1._Z").await, Ok(None));
}

#[tokio::test]
async fn too_many_holds_are_refused() {
    let bench = bench().await;
    for token in 0..HOLDS {
        assert_eq!(bench.hold(&token.to_string()).await, Ok(None));
    }
    assert_eq!(bench.hold("more").await, Err("LimitsExceeded".into()));
    assert_eq!(bench.hold("0").await, Ok(None), "that one is held");
    assert_eq!(bench.release("0").await, Ok(None));
    assert_eq!(bench.hold("then").await, Ok(None));
}

#[tokio::test]
async fn tools_says_its_program() {
    let bench = bench().await;
    tools::serve(&bench.agent, "/opt/an agent".into())
        .await
        .unwrap();
    let all = (tools::INTERFACE,);
    let reply = bench.bar.call_method(
        Some(bench.server.as_str()),
        tools::OBJECT_PATH,
        Some("org.freedesktop.DBus.Properties"),
        "GetAll",
        &all,
    );
    let reply = timeout(DEADLINE, reply).await.expect("an answer").unwrap();
    let all: HashMap<String, OwnedValue> = reply.body().deserialize().unwrap();
    assert_eq!(all.len(), 3);
    assert_eq!(all["Ready"], Value::Bool(true).try_into().unwrap());
    assert_eq!(all["LastError"], Value::new("").try_into().unwrap());
    let program: String = all["Program"].clone().try_into().unwrap();
    assert_eq!(program, "/opt/an agent");
}

/// Memory of a process in kB, by its name in `/proc/PID/status`.
fn memory(pid: u32, name: &str) -> u64 {
    let status = std::fs::read_to_string(format!("/proc/{pid}/status")).unwrap();
    let line = status.lines().find(|line| line.starts_with(name)).unwrap();
    line.split_whitespace().nth(1).unwrap().parse().unwrap()
}

/// The built program with an application and a bar.
struct Built {
    agent: Process,
    bar: Connection,
    app: Connection,
    application: Application,
    bus: Bus,
    _dir: TempDir,
}

async fn built() -> Built {
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    let agent = command(env!("CARGO_BIN_EXE_macosglass-agent"))
        .args(["--pw-dump", "/usr/bin/true", "--tool-dir"])
        .arg(dir.join("no-tools"))
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", dir.path())
        .env("XDG_RUNTIME_DIR", dir.path())
        .env("DBUS_SESSION_BUS_ADDRESS", &bus.address)
        .env("DBUS_SYSTEM_BUS_ADDRESS", &bus.address)
        .spawn()
        .unwrap();
    let agent = Process(agent);
    let (bar, app) = (bus.connect().await, bus.connect().await);
    let owned = async || {
        bar.call_method(
            Some("org.freedesktop.DBus"),
            "/",
            Some("org.freedesktop.DBus"),
            "NameHasOwner",
            &(BUS_NAME,),
        )
        .await
        .unwrap()
        .body()
        .deserialize::<bool>()
        .unwrap()
    };
    until("the agent", owned).await;

    let application = Application::show(&app, &golden("editor")["menu"]).await;
    Built {
        agent,
        bar,
        app,
        application,
        bus,
        _dir: dir,
    }
}

/// Large menus hold up nothing else in it.
#[tokio::test(flavor = "multi_thread")]
async fn large_menus_hold_up_no_other_module() {
    let built = built().await;
    let Built { bar, app, bus, .. } = &built;
    // 2 MiB: 1,000 items, each with a picture.
    let child = |id| {
        let properties: HashMap<String, Value> = HashMap::from([
            ("label".into(), Value::new(format!("Entry {id}"))),
            ("icon-data".into(), Value::new("x".repeat(2000))),
        ]);
        Value::new((id, properties, Vec::<Value>::new()))
    };
    let menu = (0, HashMap::new(), (1..=1000).map(child).collect());
    built.application.answer_with(menu);
    // On a thread of its own: this test is busy with the menus.
    let (stop, stopped) = std::sync::mpsc::channel::<()>();
    let address = bus.address.clone();
    let watch = async move {
        let builder = zbus::connection::Builder::address(address.as_str()).unwrap();
        let other = builder.build().await.unwrap();
        let (mut slowest, mut readings) = (Duration::ZERO, 0);
        while stopped.try_recv() == Err(std::sync::mpsc::TryRecvError::Empty) {
            let start = Instant::now();
            let get = (tools::INTERFACE, "Program");
            let properties = Some("org.freedesktop.DBus.Properties");
            let path = tools::OBJECT_PATH;
            let answer = other.call_method(Some(BUS_NAME), path, properties, "Get", &get);
            answer.await.expect("Tools1 answers");
            slowest = slowest.max(start.elapsed());
            readings += 1;
            sleep(Duration::from_millis(2)).await;
        }
        (slowest, readings)
    };
    let watcher = std::thread::spawn(|| {
        let mut runtime = tokio::runtime::Builder::new_current_thread();
        runtime.enable_all().build().unwrap().block_on(watch)
    });
    let name = app.unique_name().unwrap().to_string();
    for _ in 0..3 {
        let body = (name.as_str(), MENU_PATH, "entry 9", 30_u32);
        let calls = (0..CALLS).map(|_| call(bar, BUS_NAME, "Search", &body));
        for answer in futures_util::future::join_all(calls).await {
            assert!(matches!(answer, Ok(Some(_))), "{answer:?}");
        }
    }
    stop.send(()).unwrap();
    let (slowest, readings) = watcher.join().unwrap();
    let peak = memory(built.agent.0.id(), "VmHWM") / 1024;
    println!("{readings} answers, slowest {slowest:?}, peak {peak} MB");
    assert!(readings > 20, "{readings}");
    // 3 to 6 ms as it is installed; without optimization reading takes longer.
    let limit = if cfg!(debug_assertions) { 400 } else { 100 };
    assert!(slowest < Duration::from_millis(limit), "{slowest:?}");
    // The unit is stopped at 128 MB.
    assert!(peak < 90, "{peak} MB");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_label_of_a_megabyte_fills_no_memory() {
    let built = built().await;
    let item = |id: i32, label: String, children: Vec<Value<'static>>| -> Value<'static> {
        let label = HashMap::from([("label".to_string(), Value::new(label))]);
        Value::new((id, label, children))
    };
    let entries = (1..=480).map(|id| item(id, format!("Entry {id}"), vec![]));
    let menu = item(1000, "x".repeat(1_000_000), entries.collect());
    let menu = (0, HashMap::new(), vec![menu]);
    built.application.answer_with(menu);
    let name = built.app.unique_name().unwrap().to_string();
    let body = (name.as_str(), MENU_PATH, "entry", 30_u32);
    let found = json_of(call(&built.bar, BUS_NAME, "Search", &body).await);
    assert_eq!(found["items"].as_array().unwrap().len(), 30);
    let peak = memory(built.agent.0.id(), "VmHWM") / 1024;
    assert!(peak < 60, "{peak} MB");
}
