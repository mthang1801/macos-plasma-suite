//! `weather`, `devices` and `zones` against `widgets_helper.py`.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

mod common;

use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use common::TempDir;
use common::helpers::{Did, Home};
use common::session::Bus;
use macosglass_agent::widgets::{weather, zones};
use serde_json::{Value, json};
use zbus::Connection;

/// Writes down its arguments and prints `answer`; ends with the code in `code`.
const CURL: &str = "#!/bin/sh\nroot=${0%/bin/*}\n\
    { printf '%s\\n' \"${0##*/}\" \"$@\"; } > \"$root/started.new\"\n\
    /usr/bin/mv \"$root/started.new\" \"$root/started\"\n\
    /usr/bin/cat \"$root/answer\"\n\
    [ ! -e \"$root/code\" ] || exit \"$(/usr/bin/cat \"$root/code\")\"\n";
const CACHE: &str = "home/.cache/macos-plasma-suite/weather-cache.json";

fn weather_home() -> Home {
    let mut home = Home::new();
    home.program("curl", CURL);
    let answer = home.path("answer").to_str().unwrap().to_string();
    home.env.insert("ANSWER", answer);
    home
}

fn page() -> Value {
    json!({
        "current_condition": [{
            "temp_C": "29", "temp_F": "84", "FeelsLikeC": "33", "FeelsLikeF": "91",
            "humidity": "74", "weatherCode": "386",
            "weatherDesc": [{"value": " Thundery outbreaks "}],
        }],
        "weather": [{"maxtempC": "34", "mintempC": "25", "maxtempF": "93", "mintempF": "77"}],
        "nearest_area": [{"areaName": [{"value": "Thủ Đức"}]}],
    })
}

/// Both without a cache, on the same page.
fn both(home: &Home, arguments: &[&str]) -> (Did, Did) {
    let _ = fs::remove_file(home.path(CACHE));
    let mut python = home.python_weather(arguments);
    let written = fs::read(home.path(CACHE)).ok();
    let _ = fs::remove_file(home.path(CACHE));
    let agent = home.agent(&[&["weather"], arguments].concat());
    let parse = |bytes: Vec<u8>| {
        let mut cache: Value = serde_json::from_slice(&bytes).unwrap();
        for entry in cache.as_object_mut().unwrap().values_mut() {
            assert!(entry["_ts"].as_f64().unwrap() > 1.7e9);
            entry["_ts"] = 0.into();
        }
        cache
    };
    let own = fs::read(home.path(CACHE)).ok().map(parse);
    assert_eq!(own, written.map(parse), "the cache");
    python.started.clone_from(&agent.started);
    (python, agent)
}

#[test]
fn weather_is_what_python_says() {
    let mut pages = vec![("whole".to_string(), page().to_string())];
    let mut change = |name: &str, pointer: &str, value: Option<Value>| {
        let mut page = page();
        let (parent, key) = pointer.rsplit_once('/').unwrap();
        let parent = page.pointer_mut(parent).unwrap().as_object_mut().unwrap();
        match value {
            Some(value) => parent.insert(key.to_string(), value),
            None => parent.remove(key),
        };
        pages.push((format!("{name} {pointer}"), page.to_string()));
    };
    for key in [
        "temp_C",
        "temp_F",
        "FeelsLikeC",
        "FeelsLikeF",
        "humidity",
        "weatherCode",
    ] {
        change("no", &format!("/current_condition/0/{key}"), None);
    }
    for key in ["maxtempC", "mintempC", "maxtempF", "mintempF"] {
        change("no", &format!("/weather/0/{key}"), None);
    }
    for key in ["current_condition", "weather", "nearest_area"] {
        change("no", &format!("/{key}"), None);
        change("null", &format!("/{key}"), Some(Value::Null));
        change("empty", &format!("/{key}"), Some(json!([])));
        change("odd", &format!("/{key}"), Some(json!("text")));
    }
    let now = "/current_condition/0";
    for (key, value) in [
        ("weatherDesc", json!([])),
        ("weatherDesc", json!([{}])),
        ("weatherCode", json!("999")),
        ("weatherCode", json!(113)),
        ("humidity", json!("140")),
        ("humidity", json!(-3)),
        ("humidity", json!("x")),
        ("temp_C", json!(30)),
        ("temp_C", json!(" 30.5 ")),
        ("temp_C", json!("31.5")),
        ("temp_C", json!("-0.5")),
        ("temp_C", json!("-7")),
        ("temp_C", json!("inf")),
        ("temp_C", json!("nan")),
        ("temp_C", json!(null)),
        ("temp_C", json!("")),
    ] {
        change(&value.to_string(), &format!("{now}/{key}"), Some(value));
    }
    change(
        "blank",
        "/nearest_area/0/areaName",
        Some(json!([{"value": " "}])),
    );
    change("none", "/nearest_area/0/areaName", Some(json!([])));
    for text in [
        "",
        "[]",
        "{}",
        "null",
        "Sorry, we are out of queries",
        "{\"weather\":",
    ] {
        pages.push((format!("page {text}"), text.to_string()));
    }
    // Each in a home of its own, at the same time.
    std::thread::scope(|scope| {
        for arguments in [&["", "C"][..], &["", "F"], &["Hà Nội", "c"]] {
            let pages = &pages;
            scope.spawn(move || {
                let home = weather_home();
                for (name, page) in pages {
                    home.file("answer", &format!("{page}\n200"));
                    let (python, agent) = both(&home, arguments);
                    assert_eq!(agent, python, "{name} {arguments:?}");
                }
            });
        }
    });
}

#[test]
fn every_code_has_the_icon_of_python() {
    let home = weather_home();
    for code in (113..=395).step_by(3) {
        let mut page = page();
        page["current_condition"][0]["weatherCode"] = code.to_string().into();
        let icon = weather::icon_of(&code.to_string());
        // Python takes 50 ms: ask it for those the agent says something about.
        if icon != "weather-few-clouds" || code == 116 {
            home.file("answer", &format!("{page}\n200"));
            let python = home.python_weather(&["", "C", "--force"]).answer;
            assert_eq!(python["icon"], icon, "{code}");
        }
    }
    let script = home.path("codes");
    let code = "import runpy, sys, json\n\
        print(json.dumps(runpy.run_path(sys.argv[1])['WEATHER_ICON_MAP']))\n";
    fs::write(&script, code).unwrap();
    let helper = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../plasmoids/notifications/contents/code/widgets_helper.py");
    let output = Command::new("/usr/bin/python3")
        .arg("-B")
        .args([&script, &helper])
        .output()
        .unwrap();
    let all: HashMap<String, String> = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(all.len(), 48);
    for (code, icon) in all {
        assert_eq!(weather::icon_of(&code), icon, "{code}");
    }
}

#[test]
fn an_error_page_is_no_weather() {
    let home = weather_home();
    for status in ["404", "500", "302", "000", ""] {
        home.file("answer", &format!("{}\n{status}", page()));
        let (python, agent) = both(&home, &["Huế", "F"]);
        assert_eq!(agent, python, "{status}");
        assert_eq!(agent.answer["offline"], true);
    }
    // Whatever it has printed.
    home.file("answer", &format!("{}\n200", page()));
    home.file("code", "28");
    let agent = home.agent(&["weather", "", "C"]);
    assert_eq!(agent.answer["offline"], true);
    assert_eq!(agent.code, Some(0));
}

#[test]
fn asks_as_agreed() {
    let home = weather_home();
    home.file("answer", &format!("{}\n200", page()));
    for location in [
        "",
        " Ho Chi Minh City ",
        "Đà Nẵng",
        "a/b?c&d#e%f",
        "-x",
        "--force",
        "~u_s.e-r+[1-3]{a,b}",
        "@London",
    ] {
        let agent = home.agent(&["weather", location, "C", "--force"]);
        let address = if location == "--force" {
            "https://wttr.in/--force?format=j1".to_string()
        } else {
            home.python_weather(&[location, "C", "--force"]);
            fs::read_to_string(home.path("answer.address")).unwrap()
        };
        let started = agent.started.unwrap();
        assert_eq!(started.last(), Some(&address), "{location}");
    }
    let started = home.agent(&["weather", "Hue", "C", "--force"]).started;
    let expected = [
        "curl",
        "-q",
        "--silent",
        "--fail",
        "--location",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--connect-timeout",
        "3.5",
        "--max-time",
        "10",
        "--max-filesize",
        "1048576",
        "--write-out",
        "\\n%{http_code}",
        "--user-agent",
        "macos-plasma-suite/1.0",
        "--header",
        "Accept: application/json",
        "--url",
        "https://wttr.in/Hue?format=j1",
    ];
    assert_eq!(started.unwrap(), expected);
}

#[test]
fn without_curl_it_ends_with_2() {
    let home = weather_home();
    fs::remove_file(home.path("bin/curl")).unwrap();
    let agent = home.agent(&["weather", "", "C"]);
    assert_eq!((agent.code, agent.answer), (Some(2), Value::Null));
    // Fresh weather needs none.
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    let cache = json!({"|C": {"_ts": now.as_secs(), "payload": {"ok": true, "temp": 3}}});
    home.file(CACHE, &cache.to_string());
    let agent = home.agent(&["weather", "", "C"]);
    assert_eq!(agent.answer, json!({"ok": true, "temp": 3, "cached": true}));
}

#[test]
fn the_cache_is_that_of_python() {
    let home = weather_home();
    home.file("answer", &format!("{}\n200", page()));
    // Each reads what the other has written.
    let fresh = home.python_weather(&["Huế ", "C"]).answer;
    home.file("answer", "\n500");
    let mut cached = fresh.clone();
    cached["cached"] = true.into();
    for location in ["Huế", " huế"] {
        assert_eq!(home.agent(&["weather", location, "C"]).answer, cached);
    }
    assert_eq!(home.agent(&["weather", "Huế", "F"]).answer["offline"], true);
    let mut stale = fresh.clone();
    stale["stale"] = true.into();
    let forced = home.agent(&["weather", "Huế", "C", "--force"]);
    assert_eq!(forced.answer, stale);

    home.file("answer", &format!("{}\n200", page()));
    let fresh = home.agent(&["weather", "", "F"]).answer;
    home.file("answer", "\n500");
    let mut cached = fresh.clone();
    cached["cached"] = true.into();
    assert_eq!(home.python_weather(&["", "F"]).answer, cached);
    // The other place is still there.
    assert_eq!(home.python_weather(&["Huế", "C"]).answer["cached"], true);

    let age = |seconds: u64| {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        let cache = json!({
            "|C": {"_ts": now.as_secs() - seconds, "payload": {"ok": true, "temp": 3}},
        });
        home.file(CACHE, &cache.to_string());
        let python = home.python_weather(&["", "C"]).answer;
        let agent = home.agent(&["weather", "", "C"]).answer;
        assert_eq!(agent, python, "{seconds}");
        agent
    };
    assert_eq!(age(1190)["cached"], true);
    assert_eq!(age(1201)["stale"], true);
    for broken in [
        "",
        "[]",
        "{\"|C\":",
        "{\"|C\": 3}",
        "{\"|C\": {\"_ts\": 9e9, \"payload\": 1}}",
    ] {
        home.file(CACHE, broken);
        let python = home.python_weather(&["", "C"]).answer;
        let agent = home.agent(&["weather", "", "C"]).answer;
        assert_eq!(agent, python, "{broken}");
        assert_eq!(agent["offline"], true);
    }
    // It leaves nothing else behind.
    let left = fs::read_dir(home.path(CACHE).parent().unwrap()).unwrap();
    assert_eq!(left.count(), 1);
}

#[test]
fn the_cache_directory_of_the_user() {
    let mut home = weather_home();
    let own = home.path("own cache");
    home.env
        .insert("XDG_CACHE_HOME", own.to_str().unwrap().to_string());
    home.file("answer", &format!("{}\n200", page()));
    home.agent(&["weather", "", "C"]);
    assert!(own.join("macos-plasma-suite/weather-cache.json").exists());
    // One that cannot be written is no error.
    home.env
        .insert("XDG_CACHE_HOME", "/proc/nothing".to_string());
    assert_eq!(home.agent(&["weather", "", "C"]).answer["temp"], 29);
}

#[test]
fn the_sandbox_asks_nobody() {
    let mut home = weather_home();
    for set in ["1", " TRUE ", "yes"] {
        home.env.insert("MACOS_GLASS_SANDBOX", set.to_string());
        for arguments in [&["", "C"][..], &["", "F"], &["Huế", "x"]] {
            let (python, agent) = both(&home, arguments);
            assert_eq!(agent, python, "{set} {arguments:?}");
            assert_eq!(agent.answer["sandbox"], true);
            assert_eq!(agent.started, None);
        }
    }
    let agent = home.agent(&["devices"]).answer;
    assert_eq!(agent, json!({"ok": true, "sandbox": true, "devices": []}));
}

/// Answers each connection with `answer`; its address.
fn serve(answer: Vec<u8>) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let _ = stream.read(&mut [0; 4096]);
            let _ = stream.write_all(&answer);
        }
    });
    format!("http://{address}/x?format=j1")
}

fn http(status: &str, body: &[u8]) -> Vec<u8> {
    let mut answer = format!("HTTP/1.1 {status}\r\nConnection: close\r\n\r\n").into_bytes();
    answer.extend(body);
    answer
}

/// What a stub cannot show: the real `curl`.
#[test]
fn curl_keeps_the_limits() {
    let curl = Path::new("/usr/bin/curl");
    let fetch = |answer: Vec<u8>| weather::fetch(curl, "=http", &serve(answer));
    let page = page().to_string();
    assert_eq!(
        fetch(http("200 OK", page.as_bytes())).unwrap(),
        page.as_bytes()
    );
    for status in ["404 Not Found", "500 Error", "302 Found"] {
        assert!(fetch(http(status, page.as_bytes())).is_err(), "{status}");
    }
    let most = vec![b' '; 1 << 20];
    assert_eq!(fetch(http("200 OK", &most)).unwrap().len(), 1 << 20);
    assert!(fetch(http("200 OK", &vec![b' '; (1 << 20) + 1])).is_err());
    assert!(fetch(http("200 OK", &vec![b' '; 20 << 20])).is_err());
    assert!(fetch(Vec::new()).is_err(), "no answer at all");
    let address = serve(http("200 OK", page.as_bytes()));
    let refused = weather::fetch(curl, "=https", &address);
    assert!(refused.is_err(), "only https");
}

/// A phone as KDE Connect shows it: everything is a property.
struct Device {
    name: &'static str,
    kind: &'static str,
    /// Answers never.
    slow: bool,
}

#[zbus::interface(name = "org.kde.kdeconnect.device")]
impl Device {
    #[zbus(property, name = "name")]
    async fn name(&self) -> String {
        if self.slow {
            std::future::pending::<()>().await;
        }
        self.name.to_string()
    }

    #[zbus(property, name = "type")]
    async fn kind(&self) -> String {
        self.kind.to_string()
    }
}

struct Battery(i32, bool);

#[zbus::interface(name = "org.kde.kdeconnect.device.battery")]
impl Battery {
    #[zbus(property, name = "charge")]
    async fn charge(&self) -> i32 {
        self.0
    }

    #[zbus(property, name = "isCharging")]
    async fn is_charging(&self) -> bool {
        self.1
    }
}

struct Daemon {
    ids: Vec<String>,
    slow: bool,
}

#[zbus::interface(name = "org.kde.kdeconnect.daemon")]
impl Daemon {
    #[zbus(name = "devices")]
    async fn devices(&self, reachable: bool, paired: bool) -> Vec<String> {
        assert!(reachable && paired);
        if self.slow {
            std::future::pending::<()>().await;
        }
        self.ids.clone()
    }
}

type Phone = (&'static str, &'static str, Option<(i32, bool)>, bool);

async fn kdeconnect(bus: &Bus, phones: &[Phone], slow: bool) -> Connection {
    let connection = bus.connect().await;
    let server = connection.object_server();
    let mut ids = Vec::new();
    for (index, (name, kind, battery, slow)) in phones.iter().enumerate() {
        let id = format!("phone_{index}");
        let path = format!("/modules/kdeconnect/devices/{id}");
        let (name, kind, slow) = (*name, *kind, *slow);
        server
            .at(path.as_str(), Device { name, kind, slow })
            .await
            .unwrap();
        if let Some((charge, charging)) = *battery {
            let battery = Battery(charge, charging);
            server.at(format!("{path}/battery"), battery).await.unwrap();
        }
        ids.push(id);
    }
    let daemon = Daemon { ids, slow };
    server.at("/modules/kdeconnect", daemon).await.unwrap();
    connection.request_name("org.kde.kdeconnect").await.unwrap();
    connection
}

/// `devices` of the agent, and of Python where there is a `qdbus`.
async fn devices(bus: &Bus) -> (Value, Option<Value>) {
    let address = bus.address.clone();
    let ask = move || {
        let mut home = Home::new();
        home.env.insert("DBUS_SESSION_BUS_ADDRESS", address);
        let agent = home.agent(&["devices"]);
        assert_eq!(agent.code, Some(0));
        let qdbus = ["/usr/bin/qdbus", "/usr/bin/qdbus-qt6"];
        let qdbus = qdbus.iter().find(|path| Path::new(path).exists());
        let python = qdbus.map(|qdbus| {
            std::os::unix::fs::symlink(qdbus, home.path("bin/qdbus")).unwrap();
            let did = home.python_of("notifications", "widgets_helper.py", &["kdeconnect"]);
            did.answer
        });
        (agent.answer, python)
    };
    tokio::task::spawn_blocking(ask).await.unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn devices_are_what_python_says() {
    let cases: [&[Phone]; 5] = [
        &[],
        &[("Điện thoại", "smartphone", Some((81, true)), false)],
        &[
            ("", "phone", Some((5, false)), false),
            (" ", "phone", None, false),
            ("No type", "", None, false),
            ("Empty", "tablet", Some((0, false)), false),
            ("Full", "laptop", Some((100, true)), false),
        ],
        &[
            ("Odd", "phone", Some((101, true)), false),
            ("Unknown", "phone", Some((-1, false)), false),
        ],
        &[("A", "phone", None, false); 8],
    ];
    for phones in cases {
        let dir = TempDir::new();
        let bus = Bus::start(&dir);
        let _phones = kdeconnect(&bus, phones, false).await;
        let (agent, python) = devices(&bus).await;
        let named = phones.iter().filter(|(name, ..)| !name.trim().is_empty());
        let shown = agent["devices"].as_array().unwrap();
        assert_eq!(shown.len(), named.count().min(6), "{agent}");
        assert_eq!(python.unwrap_or_else(|| agent.clone()), agent);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn no_kde_connect_is_no_device() {
    let none = json!({"ok": true, "devices": []});
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    assert_eq!(devices(&bus).await.0, none);
    let _daemon = kdeconnect(&bus, &[("A", "phone", None, false)], true).await;
    let start = Instant::now();
    assert_eq!(devices(&bus).await.0, none);
    assert!(start.elapsed() < Duration::from_secs(5));
    // Not even a bus.
    drop(bus);
    let mut home = Home::new();
    home.env
        .insert("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nowhere".into());
    assert_eq!(home.agent(&["devices"]).answer, none);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_slow_device_does_not_hide_the_others() {
    let dir = TempDir::new();
    let bus = Bus::start(&dir);
    let phones = [
        ("Slow", "phone", None, true),
        ("Slow", "phone", None, true),
        ("Quick", "phone", Some((50, false)), false),
    ];
    let _phones = kdeconnect(&bus, &phones, false).await;
    let address = bus.address.clone();
    let ask = move || {
        let mut home = Home::new();
        home.env.insert("DBUS_SESSION_BUS_ADDRESS", address);
        let start = Instant::now();
        (home.agent(&["devices"]).answer, start.elapsed())
    };
    let (answer, took) = tokio::task::spawn_blocking(ask).await.unwrap();
    let quick = json!([{
        "id": "phone_2", "name": "Quick", "type": "phone", "battery": 50, "charging": false,
    }]);
    assert_eq!(answer["devices"], quick);
    // All at the same time, not one after the other.
    assert!(took < Duration::from_millis(2500), "{took:?}");
}

#[test]
fn zones_are_what_python_says() {
    let home = Home::new();
    for list in [
        "",
        " , ,",
        "Hà Nội=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo",
        "UTC",
        " London = Europe/London , New York=America/New_York ",
        "Asia/Kolkata,Asia/Kathmandu,Australia/Eucla,Pacific/Marquesas",
        "A=Asia/Tokyo,B=Asia/Tokyo,A=UTC",
        "Nowhere/City,X=Europe,Y=,=UTC,a=b=c",
        "Europe/,./UTC,Europe//Paris,/usr/share/zoneinfo/UTC",
        "../zoneinfo/UTC,Europe/../Asia/Tokyo,..,.",
        "zone.tab,tzdata.zi,utc,EST5EDT,Etc/GMT+12",
    ] {
        let python = home.python_of("notifications", "widgets_helper.py", &["tzoffsets", list]);
        assert_eq!(home.agent(&["zones", list]), python, "{list}");
    }
    let offsets = home.agent(&["zones", "Asia/Kathmandu,Tokyo=Asia/Tokyo"]);
    assert_eq!(
        offsets.answer,
        json!({"ok": true, "offsets": {"Asia/Kathmandu": 345, "Asia/Tokyo": 540}})
    );
}

#[test]
fn a_zone_stays_below_its_directory() {
    let dir = TempDir::new();
    let inside = dir.create_dir("zoneinfo").join("Europe");
    fs::create_dir(&inside).unwrap();
    let tokyo = fs::read("/usr/share/zoneinfo/Asia/Tokyo").unwrap();
    fs::write(dir.join("x"), &tokyo).unwrap();
    fs::write(inside.join("y"), &tokyo).unwrap();
    fs::write(inside.join("large"), vec![0; 2 << 20]).unwrap();
    let directory = dir.join("zoneinfo");
    let absolute = dir.join("x");
    assert_eq!(zones::offset(&directory, "Europe/y", 0), Some(540));
    for zone in [
        "../x",
        "Europe/../../x",
        "Europe/../Europe/y",
        absolute.to_str().unwrap(),
        "Europe",
        "Europe/large",
        "Europe/y\0",
        "",
    ] {
        assert_eq!(zones::offset(&directory, zone, 0), None, "{zone}");
    }
}

/// Every zone of this machine, now and in years for which only the rule at the
/// end of its file speaks.
#[test]
fn zones_know_their_summer_time() {
    // Around the changes in Europe, and winter and summer of 2045.
    let times = [1_774_745_999, 1_774_746_000, 2_367_100_800, 2_382_998_400];
    let code = "
import datetime, json, sys, zoneinfo
times = json.loads(sys.argv[1])
found = {}
for zone in sorted(zoneinfo.available_timezones()):
    info = zoneinfo.ZoneInfo(zone)
    found[zone] = [round(datetime.datetime.fromtimestamp(t, info).utcoffset().total_seconds() / 60)
                   for t in times]
print(json.dumps(found))
";
    let output = Command::new("/usr/bin/python3")
        .args(["-I", "-c", code, &json!(times).to_string()])
        .output()
        .unwrap();
    let all: HashMap<String, Vec<i64>> = serde_json::from_slice(&output.stdout).unwrap();
    assert!(all.len() > 400, "{}", all.len());
    assert_eq!(all["Europe/Paris"], [60, 120, 60, 120]);
    let directory = Path::new("/usr/share/zoneinfo");
    for (zone, offsets) in all {
        let own = times.map(|time| zones::offset(directory, &zone, time).unwrap());
        assert_eq!(own.as_slice(), offsets, "{zone}");
    }
}

#[test]
fn wrong_arguments_end_with_2() {
    let home = weather_home();
    for arguments in [
        &["weather"][..],
        &["weather", "Huế"],
        &["weather", "Huế", "C", "now"],
        &["weather", "Huế", "C", "--force", "x"],
        &["devices", "all"],
        &["zones"],
        &["zones", "UTC", "UTC"],
    ] {
        let did = home.agent(arguments);
        assert_eq!((did.code, did.started), (Some(2), None), "{arguments:?}");
    }
}
