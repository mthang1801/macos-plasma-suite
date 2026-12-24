//! Menus of `tests/agent/menu_golden/`, as an application puts them on the bus.

use std::collections::HashMap;
use std::fs;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use serde_json::{Value as Json, json};
use zbus::Connection;
use zbus::zvariant::serialized::Context;
use zbus::zvariant::{Endian, Value, to_bytes};

pub const FULL: i32 = -1;
/// An item: number, properties, children.
pub type Layout = (i32, HashMap<String, Value<'static>>, Vec<Value<'static>>);

/// The recorded menu with that name.
pub fn golden(name: &str) -> Json {
    let store = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/agent/menu_golden");
    let text = fs::read_to_string(store.join(format!("{name}.json"))).expect("golden file");
    serde_json::from_str(&text).expect("golden JSON")
}

pub fn golden_names() -> Vec<String> {
    let store = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/agent/menu_golden");
    let mut names: Vec<String> = fs::read_dir(store)
        .expect("golden directory")
        .map(|file| file.expect("file").path())
        .map(|path| path.file_stem().expect("name").to_string_lossy().into())
        .collect();
    names.sort();
    names
}

fn value(json: &Json) -> Value<'static> {
    if let Json::Object(typed) = json {
        let value = &typed["value"];
        let texts = |value: &Json| -> Vec<String> {
            let texts = value.as_array().expect("array").iter();
            texts.map(|t| t.as_str().expect("text").into()).collect()
        };
        return match typed["type"].as_str().expect("type") {
            "aas" => {
                let all: Vec<_> = value.as_array().expect("array").iter().map(texts).collect();
                Value::new(all)
            }
            "as" => Value::new(texts(value)),
            "u" => Value::U32(value.as_u64().expect("u").try_into().expect("u32")),
            "x" => Value::I64(value.as_i64().expect("x")),
            other => panic!("type {other}"),
        };
    }
    match json {
        Json::Bool(value) => Value::Bool(*value),
        Json::Number(value) => Value::I32(value.as_i64().expect("i").try_into().expect("i32")),
        Json::String(value) => Value::new(value.clone()),
        other => panic!("property {other}"),
    }
}

/// The item with that number.
pub fn find(node: &Json, number: i64) -> Option<&Json> {
    if node[0] == number {
        return Some(node);
    }
    let children = node[2].as_array().expect("children");
    children.iter().find_map(|child| find(child, number))
}

/// `depth` levels below the item; the children of `empty` are left out.
pub fn layout(node: &Json, depth: i32, empty: Option<i64>) -> Layout {
    let number = node[0].as_i64().expect("number");
    let properties = node[1].as_object().expect("properties").iter();
    let children = if depth == 0 || empty == Some(number) {
        Vec::new()
    } else {
        let children = node[2].as_array().expect("children").iter();
        children
            .map(|child| Value::new(layout(child, depth - 1, empty)))
            .collect()
    };
    let properties = properties.map(|(name, json)| (name.clone(), value(json)));
    (
        number.try_into().expect("i32"),
        properties.collect(),
        children,
    )
}

/// The body of an answer to `GetLayout`.
pub fn body(endian: Endian, layout: &Layout) -> Vec<u8> {
    let context = Context::new_dbus(endian, 0);
    let data = to_bytes(context, &(42_u32, layout)).expect("encoded");
    data.bytes().to_vec()
}

/// An application that shows a menu and writes down the calls. As
/// `Application` in `menu_golden.py`.
#[derive(Clone)]
pub struct Application(Arc<Mutex<Shown>>);

struct Shown {
    menu: Json,
    calls: Vec<Json>,
    filled: bool,
    /// The method that never answers.
    hangs: &'static str,
    /// Before each answer.
    delay: Duration,
    /// The answer to `GetLayout`, instead of the menu.
    instead: Option<Layout>,
}

pub const MENU_PATH: &str = "/MenuBar/1";

impl Application {
    pub async fn show(connection: &Connection, menu: &Json) -> Self {
        let application = Self(Arc::new(Mutex::new(Shown {
            menu: menu.clone(),
            calls: Vec::new(),
            filled: false,
            hangs: "",
            delay: Duration::ZERO,
            instead: None,
        })));
        let server = connection.object_server();
        let added = server.at(MENU_PATH, application.clone()).await;
        assert!(added.expect("the menu"));
        application
    }

    fn shown(&self) -> MutexGuard<'_, Shown> {
        self.0.lock().expect("lock")
    }

    pub fn hang(&self, method: &'static str) {
        self.shown().hangs = method;
    }

    pub fn delay(&self, delay: Duration) {
        self.shown().delay = delay;
    }

    pub fn answer_with(&self, layout: Layout) {
        self.shown().instead = Some(layout);
    }

    pub fn calls(&self) -> Vec<Json> {
        self.shown().calls.clone()
    }

    async fn called(&self, method: &'static str, arguments: Json) {
        let (hangs, delay) = {
            let mut shown = self.shown();
            let filler = &shown.menu["filled_by"];
            let opened = method != "Event" || arguments[1] == "opened";
            if opened && filler[0] == method && filler[1] == arguments[0] {
                shown.filled = true;
            }
            let mut call = vec![json!(method)];
            call.extend(arguments.as_array().expect("arguments").iter().cloned());
            shown.calls.push(call.into());
            (shown.hangs == method, shown.delay)
        };
        if hangs {
            std::future::pending::<()>().await;
        }
        tokio::time::sleep(delay).await;
    }
}

#[zbus::interface(name = "com.canonical.dbusmenu")]
impl Application {
    async fn about_to_show(&self, id: i32) -> bool {
        self.called("AboutToShow", json!([id])).await;
        let update = self.shown().menu["update"].clone();
        update
            .as_array()
            .is_some_and(|ids| ids.contains(&json!(id)))
    }

    async fn event(&self, id: i32, event: String, data: Value<'_>, time: u32) {
        assert!(time > 1_700_000_000, "{time}");
        assert_eq!(data, Value::new(""));
        self.called("Event", json!([id, event, ""])).await;
    }

    async fn get_layout(
        &self,
        id: i32,
        depth: i32,
        names: Vec<String>,
    ) -> zbus::fdo::Result<(u32, Layout)> {
        self.called("GetLayout", json!([id, depth, names])).await;
        let shown = self.shown();
        if let Some(layout) = &shown.instead {
            let copy = |v: &Value| v.try_to_owned().expect("value").into();
            let (id, properties, children) = layout;
            let properties = properties.iter().map(|(k, v)| (k.clone(), copy(v)));
            let children = children.iter().map(copy).collect();
            return Ok((42, (*id, properties.collect(), children)));
        }
        let refused = depth == FULL && shown.menu["no_full"] == true;
        let filler = shown.menu["filled_by"][1].as_i64();
        match find(&shown.menu["tree"], id.into()) {
            Some(node) if !refused => {
                Ok((42, layout(node, depth, filler.filter(|_| !shown.filled))))
            }
            _ => Err(zbus::fdo::Error::Failed("no such layout".into())),
        }
    }
}

/// What the agent uses of KDE's `kded6`: the module that shows menus.
#[derive(Clone, Default)]
pub struct Kded(Arc<Mutex<KdedState>>);

#[derive(Default)]
struct KdedState {
    calls: Vec<String>,
    /// The module does not load.
    refuses: bool,
    hangs: bool,
}

const REGISTRAR: &str = "com.canonical.AppMenu.Registrar";

impl Kded {
    pub async fn start(connection: &Connection, registrar: bool) -> Self {
        let kded = Self::default();
        let server = connection.object_server();
        assert!(server.at("/kded", kded.clone()).await.expect("/kded"));
        let menu = KAppMenu(kded.clone());
        assert!(server.at("/KAppMenu", menu).await.expect("/KAppMenu"));
        connection
            .request_name("org.kde.kded6")
            .await
            .expect("name");
        connection
            .request_name("org.kde.kappmenu")
            .await
            .expect("name");
        if registrar {
            connection.request_name(REGISTRAR).await.expect("name");
        }
        kded
    }

    fn state(&self) -> MutexGuard<'_, KdedState> {
        self.0.lock().expect("lock")
    }

    pub fn refuse(&self) {
        self.state().refuses = true;
    }

    pub fn hang(&self) {
        self.state().hangs = true;
    }

    pub fn calls(&self) -> Vec<String> {
        self.state().calls.clone()
    }
}

#[zbus::interface(name = "org.kde.kded6")]
impl Kded {
    #[zbus(name = "loadModule")]
    async fn load_module(&self, name: String, #[zbus(connection)] bus: &Connection) -> bool {
        self.state().calls.push(format!("load {name}"));
        if self.state().hangs {
            std::future::pending::<()>().await;
        }
        if self.state().refuses {
            return false;
        }
        // The real one takes the name a moment later.
        let bus = bus.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(100)).await;
            bus.request_name(REGISTRAR).await.expect("registrar");
        });
        true
    }
}

struct KAppMenu(Kded);

#[zbus::interface(name = "org.kde.kappmenu")]
impl KAppMenu {
    #[zbus(name = "reconfigure")]
    fn reconfigure(&self) {
        self.0.state().calls.push("reconfigure".to_string());
    }
}
