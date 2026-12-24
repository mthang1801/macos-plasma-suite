//! `dock …`, as `trash_helper.py` answers it.

use std::fmt::Write as _;
use std::fs;
use std::path::{Path, PathBuf, absolute};
use std::time::Duration;

use serde_json::{Value, json};
use tokio::time::timeout;
use zbus::Connection;
use zbus::zvariant::{DynamicType, OwnedValue};

use super::run::{home, start, tidy, which, xdg_dir};
use super::trash::count;
use crate::tool;

const LAUNCHERS: [&str; 6] = [
    "org.kde.dolphin.desktop",
    "org.mozilla.firefox.desktop",
    "org.kde.konsole.desktop",
    "org.kde.spectacle.desktop",
    "org.kde.kcalc.desktop",
    "systemsettings.desktop",
];
const DOLPHIN: &str = "org.kde.dolphin";
const QUESTION: Duration = Duration::from_secs(2);
/// A slow window that does open the folder must not get a second one beside it.
const OPENING: Duration = Duration::from_secs(3);
const EMPTYING: Duration = Duration::from_secs(8);

/// Runs `dock ARGUMENTS`: the answer and whether it went well. `None`: there is
/// no such subcommand.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Value, bool)> {
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let answer = match arguments.as_slice() {
        ["status"] => status(),
        ["default-launchers"] => {
            json!({"ok": true, "action": "default-launchers", "launchers": default_launchers()})
        }
        ["open"] => wait(async { with(open("trash:/").await, "action", "open") })?,
        ["empty"] => wait(empty())?,
        ["open-folder", name @ ("downloads" | "home" | "documents")] => wait(async {
            let folder = folder(name).await.to_string_lossy().into_owned();
            let answer = with(open(&folder).await, "action", "open-folder");
            with(answer, "path", folder)
        })?,
        _ => return None,
    };
    // As in Python, also when nothing could be opened: `ok` says so.
    Some((answer, true))
}

fn wait<T>(work: impl Future<Output = T>) -> Option<T> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build();
    Some(runtime.ok()?.block_on(work))
}

fn with(mut answer: Value, key: &str, value: impl Into<Value>) -> Value {
    if let Some(answer) = answer.as_object_mut() {
        answer.insert(key.to_string(), value.into());
    }
    answer
}

fn in_trash() -> u32 {
    count(&xdg_dir("XDG_DATA_HOME", ".local/share").join("Trash/files"))
}

fn status() -> Value {
    let count = in_trash();
    json!({"ok": true, "action": "status", "count": count, "empty": count == 0})
}

async fn empty() -> Value {
    let mut ran = false;
    for (tool, arguments) in [
        ("kioclient", &["emptytrash"][..]),
        ("kioclient6", &["emptytrash"]),
        ("gio", &["trash", "--empty"]),
    ] {
        if let Some(program) = which(tool)
            && let Ok(true) = tool::succeeds(&program, arguments, EMPTYING).await
        {
            ran = true;
            break;
        }
    }
    let count = in_trash();
    let empty = count == 0;
    json!({"ok": ran || empty, "action": "empty", "count": count, "empty": empty})
}

fn default_launchers() -> Vec<String> {
    let directories = [
        xdg_dir("XDG_DATA_HOME", ".local/share").join("applications"),
        home().join(".local/share/applications"),
        "/usr/local/share/applications".into(),
        "/usr/share/applications".into(),
        "/var/lib/flatpak/exports/share/applications".into(),
    ];
    let there = |id: &&str| directories.iter().any(|dir| dir.join(id).is_file());
    let found = LAUNCHERS.iter().copied().filter(|id| there(id));
    found.map(|id| format!("applications:{id}")).collect()
}

/// What a tool says in its 2 s, else nothing.
async fn ask(tool: &str, arguments: &[&str]) -> String {
    let Some(program) = which(tool) else {
        return String::new();
    };
    let said = tool::run(&program, arguments, QUESTION).await;
    said.ok().flatten().unwrap_or_default().trim().to_string()
}

async fn folder(name: &str) -> PathBuf {
    let (key, fallback) = match name {
        "downloads" => ("DOWNLOAD", "Downloads"),
        "documents" => ("DOCUMENTS", "Documents"),
        _ => return tidy(&home()),
    };
    let named = ask("xdg-user-dir", &[key]).await;
    if !named.is_empty() && Path::new(&named).exists() {
        return tidy(Path::new(&named));
    }
    let fallback = home().join(fallback);
    tidy(&if fallback.exists() { fallback } else { home() })
}

/// Whether Dolphin shows folders that others open in a tab: its own default.
fn dolphin_prefers_tabs() -> bool {
    let file = xdg_dir("XDG_CONFIG_HOME", ".config").join("dolphinrc");
    let text = fs::read(file).unwrap_or_default();
    // Without what follows the first `[`, as in `Key[$i]`.
    let bare = |name: &str| {
        let name = name.trim().split('[').next().unwrap_or_default();
        name.trim().to_string()
    };
    let mut general = false;
    for line in String::from_utf8_lossy(&text).lines().map(str::trim) {
        if line.starts_with(['#', ';']) {
            continue;
        }
        if let Some(group) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            general = bare(group) == "General";
        } else if let Some((key, value)) = line.split_once('=')
            && general
            && bare(key) == "OpenExternallyCalledFolderInNewTab"
        {
            let value = value.trim().to_lowercase();
            return !["false", "0", "no"].contains(&value.as_str());
        }
    }
    true
}

/// The address of a path; an address stays as it is.
fn address(target: &str) -> String {
    if target.starts_with("trash:") || target.contains("://") {
        return target.to_string();
    }
    let path = absolute(target).unwrap_or_else(|_| target.into());
    let mut address = "file://".to_string();
    for byte in path.as_os_str().as_encoded_bytes() {
        if byte.is_ascii_alphanumeric() || b"_.-~/".contains(byte) {
            address.push(char::from(*byte));
        } else {
            // Writing to a string does not fail.
            let _ = write!(address, "%{byte:02X}");
        }
    }
    address
}

fn answer(ok: bool, app: &str, pid: u32, title: &str, existing: bool) -> Value {
    json!({
        "ok": ok,
        "appId": app,
        "pid": pid,
        "windowTitle": title,
        "openedInExisting": existing,
    })
}

/// Shows a path or an address in the user's file manager.
async fn open(target: &str) -> Value {
    let manager = ask("xdg-mime", &["query", "default", "inode/directory"]).await;
    let app = manager.strip_suffix(".desktop").unwrap_or(&manager);
    // The name of the file, not only the id.
    if ["", "org.kde.dolphin.desktop"].contains(&manager.as_str()) {
        if dolphin_prefers_tabs() {
            if let Some(answer) = open_in_window(target).await {
                return answer;
            }
        } else if let Some(dolphin) = which("dolphin")
            && let Some(pid) = start(&dolphin, &["--new-window", &address(target)])
        {
            return answer(true, DOLPHIN, pid, "", false);
        }
    }
    for (tool, arguments) in [
        ("kioclient", &["exec", target][..]),
        ("kioclient6", &["exec", target]),
        ("dolphin", &[target]),
        ("gio", &["open", target]),
        ("xdg-open", &[target]),
    ] {
        if let Some(program) = which(tool)
            && let Some(pid) = start(&program, arguments)
        {
            // Only Dolphin itself is the process that owns the window.
            let (default, pid) = match tool {
                "dolphin" => (DOLPHIN, pid),
                _ => ("", 0),
            };
            let app = if app.is_empty() { default } else { app };
            return answer(true, app, pid, "", false);
        }
    }
    answer(false, app, 0, "", false)
}

/// A window of a Dolphin that runs.
struct Window {
    bus: Connection,
    service: String,
    path: String,
    pid: u32,
}

impl Window {
    /// Calls a method of `interface` and reads its answer.
    async fn call<B, R>(
        &self,
        interface: &str,
        method: &str,
        body: &B,
        limit: Duration,
    ) -> Option<R>
    where
        B: serde::Serialize + DynamicType,
        R: for<'d> zbus::zvariant::DynamicDeserialize<'d>,
    {
        let service = Some(self.service.as_str());
        let call = self
            .bus
            .call_method(service, self.path.as_str(), Some(interface), method, body);
        let reply = timeout(limit, call).await.ok()?.ok()?;
        reply.body().deserialize().ok()
    }

    async fn is(
        &self,
        question: &str,
        body: &(impl serde::Serialize + DynamicType),
    ) -> Option<bool> {
        let interface = "org.kde.dolphin.MainWindow";
        self.call(interface, question, body, QUESTION).await
    }

    async fn property<T: TryFrom<OwnedValue>>(&self, name: &str) -> Option<T> {
        let body = ("org.qtproject.Qt.QWidget", name);
        let interface = "org.freedesktop.DBus.Properties";
        let value: OwnedValue = self.call(interface, "Get", &body, QUESTION).await?;
        value.try_into().ok()
    }

    /// The more fitting, the greater. `None`: it does not answer.
    async fn rank(&self, target: &str, address: &str) -> Option<(bool, bool, bool)> {
        let mut open = self.is("isUrlOpen", &address).await?;
        if !open && target != address {
            open = self.is("isUrlOpen", &target).await?;
        }
        let active = self.is("isActiveWindow", &()).await.unwrap_or(false);
        let minimized = self.property("minimized").await.unwrap_or(false);
        Some((open, active, !minimized))
    }
}

/// The windows of every Dolphin on the bus.
async fn windows(bus: &Connection) -> Option<Vec<Window>> {
    let proxy = zbus::fdo::DBusProxy::new(bus).await.ok()?;
    let names = timeout(QUESTION, proxy.list_names()).await.ok()?.ok()?;
    let mut windows = Vec::new();
    for name in names {
        let Some(pid) = name.strip_prefix("org.kde.dolphin-") else {
            continue;
        };
        let Ok(pid) = pid.parse::<u32>() else {
            continue;
        };
        let window = |path: String| Window {
            bus: bus.clone(),
            service: name.to_string(),
            path,
            pid,
        };
        let interface = "org.freedesktop.DBus.Introspectable";
        let xml: Option<String> = window("/dolphin".to_string())
            .call(interface, "Introspect", &(), QUESTION)
            .await;
        let before = windows.len();
        for node in xml.unwrap_or_default().split("<node").skip(1) {
            let tag = node.split('>').next().unwrap_or_default();
            let path = tag.split(['"', '\'']).nth(1).unwrap_or_default();
            if tag.contains("name=") && path.starts_with("Dolphin_") {
                windows.push(window(format!("/dolphin/{path}")));
            }
        }
        if windows.len() == before {
            let first = window("/dolphin/Dolphin_1".to_string());
            let interface = "org.freedesktop.DBus.Peer";
            let pong: Option<()> = first.call(interface, "Ping", &(), QUESTION).await;
            windows.extend(pong.map(|()| first));
        }
    }
    Some(windows)
}

/// Opens the target in a new tab of the most fitting window.
async fn open_in_window(target: &str) -> Option<Value> {
    let bus = timeout(QUESTION, Connection::session()).await.ok()?.ok()?;
    let address = address(target);
    let mut ranked = Vec::new();
    for window in windows(&bus).await? {
        if let Some(rank) = window.rank(target, &address).await {
            ranked.push((rank, window));
        }
    }
    // Stable: of equals the first one stays first.
    ranked.sort_by(|(a, _), (b, _)| b.cmp(a));
    for (_, window) in ranked {
        let body = (vec![address.as_str()], false);
        let interface = "org.kde.dolphin.MainWindow";
        let opened: Option<()> = window
            .call(interface, "openDirectories", &body, OPENING)
            .await;
        if opened.is_some() {
            let title: Option<String> = window.property("windowTitle").await;
            let title = title.unwrap_or_default();
            return Some(answer(true, DOLPHIN, window.pid, &title, true));
        }
    }
    None
}
