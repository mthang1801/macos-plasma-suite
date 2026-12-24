//! `devices`: what KDE Connect is connected to, with its batteries.

use std::time::Duration;

use futures_util::future::join_all;
use serde::Serialize;
use serde_json::{Value as Json, json};
use tokio::time::timeout;
use zbus::Connection;
use zbus::connection::Builder;
use zbus::zvariant::{DynamicType, OwnedValue};

const SERVICE: &str = "org.kde.kdeconnect";
const ROOT: &str = "/modules/kdeconnect";
const LIMIT: Duration = Duration::from_millis(1500);
/// Most devices that are asked, all at the same time.
const ASKED: usize = 16;
/// Most devices that are shown.
const SHOWN: usize = 6;

/// Runs `devices`; `None`: wrong arguments.
#[must_use]
pub fn run(arguments: &[String]) -> Option<(Json, bool)> {
    if !arguments.is_empty() {
        return None;
    }
    if super::is_sandbox() {
        return Some((json!({"ok": true, "sandbox": true, "devices": []}), true));
    }
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build();
    // Without KDE Connect there is no device, which is no error.
    let devices = runtime.map(|runtime| runtime.block_on(devices()));
    let devices = devices.ok().flatten().unwrap_or_default();
    Some((json!({"ok": true, "devices": devices}), true))
}

async fn ask<B>(bus: &Connection, path: &str, to: [&str; 2], body: &B) -> Option<zbus::Message>
where
    B: Serialize + DynamicType,
{
    let [interface, method] = to;
    let call = bus.call_method(Some(SERVICE), path, Some(interface), method, body);
    timeout(LIMIT, call).await.ok()?.ok()
}

async fn property(bus: &Connection, path: &str, interface: &str, name: &str) -> Option<OwnedValue> {
    let get = ["org.freedesktop.DBus.Properties", "Get"];
    let answer = ask(bus, path, get, &(interface, name)).await?;
    answer.body().deserialize().ok()
}

async fn device(bus: &Connection, id: &str) -> Option<Json> {
    let path = format!("{ROOT}/devices/{id}");
    let battery_path = format!("{path}/battery");
    let interface = "org.kde.kdeconnect.device";
    let battery = "org.kde.kdeconnect.device.battery";
    let (name, kind, charge, charging) = tokio::join!(
        property(bus, &path, interface, "name"),
        property(bus, &path, interface, "type"),
        property(bus, &battery_path, battery, "charge"),
        property(bus, &battery_path, battery, "isCharging"),
    );
    let text = |value: Option<OwnedValue>| {
        let text = value.and_then(|value| String::try_from(value).ok());
        text.map(|text| text.trim().to_string())
            .filter(|text| !text.is_empty())
    };
    let charge = charge.and_then(|charge| i32::try_from(charge).ok());
    Some(json!({
        "id": id,
        "name": text(name)?,
        "type": text(kind).unwrap_or_else(|| "phone".to_string()),
        "battery": charge.filter(|charge| (0..=100).contains(charge)).unwrap_or(-1),
        "charging": charging.is_some_and(|charging| bool::try_from(charging).unwrap_or(false)),
    }))
}

async fn devices() -> Option<Vec<Json>> {
    let connect = Builder::session().ok()?.build();
    let bus = timeout(LIMIT, connect).await.ok()?.ok()?;
    // Those that are paired and can be reached.
    let list = ["org.kde.kdeconnect.daemon", "devices"];
    let answer = ask(&bus, ROOT, list, &(true, true)).await?;
    let ids: Vec<String> = answer.body().deserialize().ok()?;
    let asked = ids.iter().take(ASKED).map(|id| device(&bus, id));
    let devices = join_all(asked).await;
    Some(devices.into_iter().flatten().take(SHOWN).collect())
}
