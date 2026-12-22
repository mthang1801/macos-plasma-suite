//! PowerDevil, KWin Night Light and GeoClue.
//!
//! Each follows the owner of its name and reads only while there is one, always
//! from the owner's unique name, so no service is ever started.
//!
//! Replies and signals reach the source through different queues. Where they
//! stood on the wire (`recv_position`) says which of the two is newer.

use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use futures_util::StreamExt;
use tokio::sync::watch;
use tokio::time::{Instant, sleep_until, timeout};
use zbus::message::Sequence;
use zbus::names::OwnedUniqueName;
use zbus::zvariant::{OwnedValue, Value};
use zbus::{Connection, MatchRule, MessageStream, message};

use super::model::{Inhibition, MAX_STRING, NightLight, bounded};
use super::refresh::Handle;
use crate::supervisor::{ErrorSink, SourceResult};

/// One row of `ActiveInhibitions`: what, app, reason, mode, cookie.
pub type InhibitionRow = (String, String, String, String, u32);

const PROPERTIES: &str = "org.freedesktop.DBus.Properties";
const BUS: &str = "org.freedesktop.DBus";
const BUS_PATH: &str = "/org/freedesktop/DBus";
const CALL_LIMIT: Duration = Duration::from_millis(800);
/// For each step before a source can read: connecting and asking the bus.
pub(crate) const SETUP_LIMIT: Duration = Duration::from_secs(2);
/// A failed read is tried again after 1, 2, 4 ... 60 s.
const FIRST_RETRY: Duration = Duration::from_secs(1);
const LONGEST_RETRY: Duration = Duration::from_secs(60);
const MAX_ROWS: usize = 1024;
/// Signals that may wait for a source.
const MAX_QUEUED: usize = 16;
/// An app may be given as a path, of which only the end is shown.
const MAX_PATH: usize = 4096;

pub fn inhibitions_from(rows: Vec<InhibitionRow>) -> Vec<Inhibition> {
    rows.into_iter()
        .take(MAX_ROWS)
        .map(|(what, app, reason, _mode, _cookie)| Inhibition {
            what: bounded(&what, MAX_STRING),
            app: bounded(&app, MAX_PATH),
            reason: bounded(&reason, MAX_STRING),
        })
        .collect()
}

/// From the properties of `org.kde.KWin.NightLight`.
pub fn night_light_from(properties: &HashMap<String, OwnedValue>) -> NightLight {
    let flag = |name| matches!(properties.get(name).map(|v| &**v), Some(Value::Bool(true)));
    let default = NightLight::default();
    NightLight {
        available: flag("available"),
        enabled: flag("enabled"),
        running: flag("running"),
        inhibited: flag("inhibited"),
        temperature: match properties.get("currentTemperature").map(|v| &**v) {
            Some(Value::U32(kelvin)) => *kelvin,
            _ => default.temperature,
        },
    }
}

type Properties = HashMap<String, OwnedValue>;

/// One service and how its properties become a fact.
pub(crate) struct Service<T> {
    pub label: &'static str,
    name: &'static str,
    path: &'static str,
    interface: &'static str,
    /// The only properties that are kept.
    wanted: &'static [&'static str],
    /// `None`: the service is not there, or could not be read.
    fact: fn(Option<&Properties>) -> T,
}

fn inhibitions(properties: Option<&Properties>) -> Vec<Inhibition> {
    let rows = properties
        .and_then(|p| p.get("ActiveInhibitions"))
        .and_then(|value| value.try_clone().ok())
        .and_then(|value| Vec::<InhibitionRow>::try_from(value).ok());
    inhibitions_from(rows.unwrap_or_default())
}

pub(crate) const INHIBITIONS: Service<Vec<Inhibition>> = Service {
    label: "power management",
    name: "org.kde.Solid.PowerManagement.PolicyAgent",
    path: "/org/kde/Solid/PowerManagement/PolicyAgent",
    interface: "org.kde.Solid.PowerManagement.PolicyAgent",
    wanted: &["ActiveInhibitions"],
    fact: inhibitions,
};

pub(crate) const NIGHT_LIGHT: Service<Option<NightLight>> = Service {
    label: "night light",
    name: "org.kde.KWin.NightLight",
    path: "/org/kde/KWin/NightLight",
    interface: "org.kde.KWin.NightLight",
    wanted: &[
        "available",
        "enabled",
        "running",
        "inhibited",
        "currentTemperature",
    ],
    fact: |properties| properties.map(night_light_from),
};

/// On the system bus.
pub(crate) const LOCATION: Service<bool> = Service {
    label: "location",
    name: "org.freedesktop.GeoClue2",
    path: "/org/freedesktop/GeoClue2/Manager",
    interface: "org.freedesktop.GeoClue2.Manager",
    wanted: &["InUse"],
    fact: |properties| {
        let in_use = properties.and_then(|p| p.get("InUse")).map(|v| &**v);
        matches!(in_use, Some(Value::Bool(true)))
    },
};

type Read = Pin<Box<dyn Future<Output = Result<(Sequence, Properties), String>> + Send>>;

/// All wanted properties from `owner`, and where the reply stood. A unique name
/// cannot start a service.
fn read<T: 'static>(
    connection: &Connection,
    owner: &OwnedUniqueName,
    service: &Service<T>,
) -> Read {
    let (connection, owner) = (connection.clone(), owner.clone());
    let (path, interface, wanted) = (service.path, service.interface, service.wanted);
    Box::pin(async move {
        let body = (interface,);
        let call = connection.call_method(
            Some(owner.as_str()),
            path,
            Some(PROPERTIES),
            "GetAll",
            &body,
        );
        let reply = timeout(CALL_LIMIT, call)
            .await
            .map_err(|_| "no answer within 800 ms".to_string())?
            .map_err(|e| e.to_string())?;
        let mut properties: Properties = reply.body().deserialize().map_err(|e| e.to_string())?;
        properties.retain(|name, _| wanted.contains(&name.as_str()));
        Ok((reply.recv_position(), properties))
    })
}

async fn finish(reading: &mut Option<Read>) -> Result<(Sequence, Properties), String> {
    match reading {
        Some(reading) => reading.await,
        None => std::future::pending().await,
    }
}

async fn due(retry: Option<Instant>) {
    match retry {
        Some(at) => sleep_until(at).await,
        None => std::future::pending().await,
    }
}

async fn within<T>(what: &str, call: impl Future<Output = T>) -> Result<T, String> {
    timeout(SETUP_LIMIT, call)
        .await
        .map_err(|_| format!("{what} got no answer within 2 s"))
}

async fn signals(connection: &Connection, rule: MatchRule<'_>) -> Result<MessageStream, String> {
    let stream = MessageStream::for_match_rule(rule, connection, Some(MAX_QUEUED));
    within("AddMatch", stream).await?.map_err(|e| e.to_string())
}

/// The owner of `name`, and where the answer stood.
async fn owner_of(
    connection: &Connection,
    name: &str,
) -> Result<(Sequence, Option<OwnedUniqueName>), String> {
    let call = connection.call_method(Some(BUS), BUS_PATH, Some(BUS), "GetNameOwner", &name);
    match within("GetNameOwner", call).await? {
        Ok(reply) => {
            let owner = reply.body().deserialize().map_err(|e| e.to_string())?;
            Ok((reply.recv_position(), Some(owner)))
        }
        Err(zbus::Error::MethodError(error, _, reply))
            if error.as_str() == "org.freedesktop.DBus.Error.NameHasNoOwner" =>
        {
            Ok((reply.recv_position(), None))
        }
        Err(e) => Err(e.to_string()),
    }
}

async fn next(stream: &mut MessageStream) -> Result<zbus::Message, String> {
    match stream.next().await {
        Some(Ok(message)) => Ok(message),
        Some(Err(e)) => Err(e.to_string()),
        None => Err("the bus is gone".to_string()),
    }
}

/// What signals said while a read was on its way; its reply may be older.
#[derive(Default)]
struct Meanwhile {
    /// Each changed property with the place of its signal.
    changed: HashMap<String, (Sequence, OwnedValue)>,
    /// The place of the last signal that named a property without its value.
    invalidated: Sequence,
}

/// Follows one service until the bus fails; answers `refresh` by reading again.
pub(crate) async fn follow<T: PartialEq + Send + Sync + 'static>(
    connection: Connection,
    service: &'static Service<T>,
    facts: watch::Sender<T>,
    refresh: Handle,
    errors: ErrorSink,
) -> SourceResult {
    let text = |e: zbus::Error| e.to_string();
    let owner_rule = MatchRule::builder()
        .msg_type(message::Type::Signal)
        .sender(BUS)
        .map_err(text)?
        .interface(BUS)
        .map_err(text)?
        .member("NameOwnerChanged")
        .map_err(text)?
        .arg(0, service.name)
        .map_err(text)?
        .build();
    // The sender is checked against the owner below.
    let change_rule = MatchRule::builder()
        .msg_type(message::Type::Signal)
        .interface(PROPERTIES)
        .map_err(text)?
        .member("PropertiesChanged")
        .map_err(text)?
        .path(service.path)
        .map_err(text)?
        .arg(0, service.interface)
        .map_err(text)?
        .build();
    // Subscribed before the question, so no change of owner is missed. Those
    // from before the answer are part of it.
    let mut owners = signals(&connection, owner_rule).await?;
    let (owner_at, mut owner) = owner_of(&connection, service.name).await?;
    // From before the first read on. Not before the question above: a stream
    // that nobody empties stops the whole connection when it is full, and the
    // answer would never come. The loop below never stops emptying both.
    let mut changes = signals(&connection, change_rule).await?;

    // Only now: `Refresh()` does not wait for a source that cannot read.
    let mut refresh = refresh.reader();
    let mut latest = refresh.latest();
    let mut reading = owner.as_ref().map(|o| read(&connection, o, service));
    let mut read_at = Sequence::default();
    let mut meanwhile = Meanwhile::default();
    let mut retry = None;
    let mut pause = FIRST_RETRY;
    let mut cache: Option<Properties> = None;
    let mut first = true;
    // The first fact is always sent: it says that this source has reported.
    let mut publish = |cache: &Option<Properties>| {
        let fact = (service.fact)(cache.as_ref());
        if std::mem::take(&mut first) {
            facts.send_replace(fact);
        } else {
            facts.send_if_modified(|current| {
                let changed = *current != fact;
                *current = fact;
                changed
            });
        }
    };
    if owner.is_none() {
        // The bus answers and there is nothing to read.
        errors.clear(service.label);
        publish(&cache);
    }

    loop {
        if reading.is_some() {
            retry = None;
        } else {
            refresh.answer(latest);
        }
        tokio::select! {
            message = next(&mut owners) => {
                let message = message?;
                if message.recv_position() < owner_at {
                    continue;
                }
                let body = message.body();
                let Ok((_, _, new)) = body.deserialize::<(String, String, String)>() else {
                    continue;
                };
                // Empty when the name is gone.
                owner = OwnedUniqueName::try_from(new).ok();
                reading = owner.as_ref().map(|o| read(&connection, o, service));
                // What the last owner said does not hold for the next one.
                cache = None;
                meanwhile = Meanwhile::default();
                retry = None;
                pause = FIRST_RETRY;
                if owner.is_none() {
                    errors.clear(service.label);
                    publish(&cache);
                }
            }
            message = next(&mut changes) => {
                let message = message?;
                let header = message.header();
                let from_owner = owner
                    .as_ref()
                    .is_some_and(|o| header.sender().is_some_and(|s| s.as_str() == o.as_str()));
                let at = message.recv_position();
                // An older one is already part of the last reply.
                if !from_owner || at < read_at {
                    continue;
                }
                let body = message.body();
                let Ok((_, mut changed, invalidated)) =
                    body.deserialize::<(String, Properties, Vec<String>)>()
                else {
                    continue;
                };
                changed.retain(|name, _| service.wanted.contains(&name.as_str()));
                let stale = invalidated.iter().any(|name| service.wanted.contains(&name.as_str()));
                if reading.is_some() {
                    for (name, value) in &changed {
                        if let Ok(value) = value.try_clone() {
                            meanwhile.changed.insert(name.clone(), (at, value));
                        }
                    }
                    if stale {
                        meanwhile.invalidated = at;
                    }
                }
                // Without a cache the last read failed, and the retry alone
                // decides when to read again: signals must not hurry it.
                if let Some(properties) = &mut cache {
                    properties.extend(changed);
                    if !stale {
                        publish(&cache);
                    } else if reading.is_none() {
                        // One read at a time: one on its way is not restarted.
                        reading = owner.as_ref().map(|o| read(&connection, o, service));
                    }
                }
            }
            number = refresh.requested() => {
                latest = number;
                reading = owner.as_ref().map(|o| read(&connection, o, service));
            }
            () = due(retry) => {
                retry = None;
                reading = owner.as_ref().map(|o| read(&connection, o, service));
            }
            result = finish(&mut reading) => {
                reading = None;
                let newer = std::mem::take(&mut meanwhile);
                match result {
                    Ok((at, mut properties)) => {
                        read_at = at;
                        pause = FIRST_RETRY;
                        for (name, (seen, value)) in newer.changed {
                            if seen > at {
                                properties.insert(name, value);
                            }
                        }
                        cache = Some(properties);
                        errors.clear(service.label);
                        publish(&cache);
                        // Before reading again, or a `Refresh()` would wait
                        // for as long as the service keeps signalling.
                        refresh.answer(latest);
                        if newer.invalidated > at {
                            reading = owner.as_ref().map(|o| read(&connection, o, service));
                        }
                    }
                    Err(e) => {
                        cache = None;
                        errors.report(service.label, &e);
                        publish(&cache);
                        retry = Some(Instant::now() + pause);
                        pause = (pause * 2).min(LONGEST_RETRY);
                    }
                }
            }
        }
    }
}
