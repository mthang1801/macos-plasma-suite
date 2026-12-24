//! The object `org.macosglass.Agent.History1`.

use std::fmt;
use std::time::Duration;

use serde::Deserialize;
use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::timeout;
use zbus::Connection;
use zbus::message::Header;
use zbus::object_server::{InterfaceRef, SignalEmitter};

use super::senders::MAX_TITLE;
use super::store::Position;
use super::wall_clock_ms;
use super::watcher::{Held, Raw, SERVICE};
use super::worker::{Answer, BUSY, Call, NOT_READY, Request, Status};
use crate::supervisor::{ErrorSink, newest};

pub const OBJECT_PATH: &str = "/org/macosglass/Agent/History";
pub const INTERFACE: &str = "org.macosglass.Agent.History1";

/// Longest a method waits for the store.
const ANSWER_LIMIT: Duration = Duration::from_secs(4);
/// Calls that may wait for the store.
pub(super) const CALLS: usize = 64;
/// Most groups and most messages of one answer.
const MAX_GROUPS: u32 = 500;
const MAX_PAGE: u32 = 150;
const MAX_DAYS: u32 = 30;
/// Most messages of one step of filling in what the history missed.
const MAX_STEP: usize = 50;
/// Bytes of the argument of `Missing` and of `Add`, above all that the Center
/// sends: 50 pairs, and 50 messages with names of 2,048 units and texts of
/// 262,144 together, at most six bytes a unit.
const MAX_HELD_TEXT: usize = 4 << 10;
const MAX_HANDED_TEXT: usize = 8 << 20;
/// Bytes of an app key: a name and an origin, each cut, and what is between.
const MAX_APP: usize = 2 * 4 * MAX_TITLE + 1;
/// How far a time may be ahead of the clock.
const MAX_AHEAD_MS: u64 = 60_000;

/// The object at [`OBJECT_PATH`]. Each method hands its request to the thread
/// of the store and waits a limited time for the answer.
#[derive(Debug)]
pub struct History1 {
    status: watch::Receiver<Status>,
    calls: mpsc::Sender<Call>,
    errors: ErrorSink,
}

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.macosglass.Agent.Error")]
pub enum Error {
    #[zbus(error)]
    ZBus(zbus::Error),
    NotReady(String),
    Busy(String),
    InvalidArgs(String),
    Failed(String),
}

fn invalid(what: &str) -> Error {
    Error::InvalidArgs(format!("{what} is out of range"))
}

fn number(value: u64, what: &str) -> Result<i64, Error> {
    i64::try_from(value).map_err(|_| invalid(what))
}

fn position(time: u64, id: u64) -> Result<Position, Error> {
    Ok(Position {
        time_ms: number(time, "the time")?,
        id: number(id, "the id")?,
    })
}

/// An app key that the agent can have made.
fn known(app: String) -> Result<String, Error> {
    if app.len() > MAX_APP {
        return Err(invalid("the app"));
    }
    Ok(app)
}

/// An answer of another kind than was asked for.
fn mixed_up() -> Error {
    Error::Failed("history: unexpected answer".to_string())
}

impl History1 {
    pub fn new(status: watch::Receiver<Status>, calls: mpsc::Sender<Call>) -> Self {
        Self {
            status,
            calls,
            errors: ErrorSink::default(),
        }
    }

    async fn ask(&self, request: Request) -> Result<Answer, Error> {
        let not_ready = || Error::NotReady("the history is not ready".to_string());
        // The store is told of an Undo also then: it keeps what it cannot
        // write yet. The call fails all the same.
        let ready = self.status.borrow().ready();
        if !ready && !matches!(request, Request::Undo(_)) {
            return Err(not_ready());
        }
        let (answer, reply) = oneshot::channel();
        let asked = async {
            let call = Call {
                request,
                answer,
                fence: None,
            };
            self.calls.send(call).await.ok()?;
            reply.await.ok()
        };
        match timeout(ANSWER_LIMIT, asked).await {
            _ if !ready => Err(not_ready()),
            Ok(Some(Ok(answer))) => Ok(answer),
            Ok(Some(Err(error))) if error == NOT_READY => Err(not_ready()),
            Ok(Some(Err(error))) if error == BUSY => {
                Err(Error::Busy("too many questions at once".to_string()))
            }
            Ok(Some(Err(error))) => Err(Error::Failed(error)),
            Ok(None) => Err(Error::Failed("history: stopped".to_string())),
            Err(_) => Err(Error::Busy(
                "the history did not answer in time".to_string(),
            )),
        }
    }

    async fn json(&self, request: Request) -> Result<String, Error> {
        match self.ask(request).await? {
            Answer::Json(json) => Ok(json),
            _ => Err(mixed_up()),
        }
    }

    async fn token(&self, app: Option<String>) -> Result<u64, Error> {
        match self.ask(Request::Hide(app)).await? {
            Answer::Token(token) => u64::try_from(token).map_err(|_| mixed_up()),
            _ => Err(mixed_up()),
        }
    }

    async fn done(&self, request: Request) -> Result<(), Error> {
        match self.ask(request).await? {
            Answer::Done => Ok(()),
            _ => Err(mixed_up()),
        }
    }
}

#[zbus::interface(name = "org.macosglass.Agent.History1")]
impl History1 {
    #[zbus(property)]
    fn ready(&self) -> bool {
        self.status.borrow().ready()
    }

    #[zbus(property)]
    fn last_error(&self) -> String {
        self.errors.newest()
    }

    #[zbus(property)]
    fn retention_days(&self) -> u32 {
        self.status.borrow().days
    }

    #[zbus(property)]
    fn messages(&self) -> u32 {
        self.status.borrow().messages
    }

    /// JSON: the groups with the newest messages, at most 500.
    pub async fn list_groups(&self, limit: u32) -> Result<String, Error> {
        self.json(Request::Groups(limit.min(MAX_GROUPS))).await
    }

    /// JSON: at most 150 messages of `app` next to `(time, id)`.
    async fn list_messages(
        &self,
        app: String,
        time: u64,
        id: u64,
        newer: bool,
        inclusive: bool,
        limit: u32,
    ) -> Result<String, Error> {
        let request = Request::Page {
            app: known(app)?,
            at: position(time, id)?,
            newer,
            inclusive,
            limit: limit.min(MAX_PAGE),
        };
        self.json(request).await
    }

    async fn count_newer(&self, time: u64, id: u64) -> Result<u32, Error> {
        match self.ask(Request::CountNewer(position(time, id)?)).await? {
            Answer::Count(count) => Ok(count),
            _ => Err(mixed_up()),
        }
    }

    async fn delete(&self, id: u64) -> Result<(), Error> {
        self.done(Request::Delete(number(id, "the id")?)).await
    }

    /// Returns the token for `Undo`, 0 when there was nothing.
    async fn delete_group(&self, app: String) -> Result<u64, Error> {
        self.token(Some(known(app)?)).await
    }

    async fn delete_all(&self) -> Result<u64, Error> {
        self.token(None).await
    }

    async fn undo(&self, token: u64) -> Result<bool, Error> {
        match self.ask(Request::Undo(number(token, "the token")?)).await? {
            Answer::Undone(back) => Ok(back),
            _ => Err(mixed_up()),
        }
    }

    async fn set_retention_days(&self, days: u32) -> Result<(), Error> {
        if days > MAX_DAYS {
            return Err(invalid("the number of days"));
        }
        self.done(Request::SetRetentionDays(days)).await
    }

    /// Which of the messages that Plasma holds the history lacks: JSON, at
    /// most 50 `[number, time]` in, their numbers out.
    async fn missing(&self, held: &str) -> Result<String, Error> {
        self.json(Request::Missing(held_numbers(held)?)).await
    }

    /// Stores what the history missed: JSON, at most 50 messages. Returns how
    /// many were stored or updated.
    async fn add(
        &self,
        messages: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> Result<u32, Error> {
        only_the_notification_server(connection, &header).await?;
        match self.ask(Request::Add(handed_over(messages)?)).await? {
            Answer::Count(count) => Ok(count),
            _ => Err(mixed_up()),
        }
    }

    #[zbus(signal)]
    async fn changed(emitter: &SignalEmitter<'_>, messages: u32) -> zbus::Result<()>;
}

/// A message of `Add`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Handed {
    plasma_id: u32,
    app_name: String,
    desktop_entry: String,
    notify_rc: String,
    origin: String,
    icon: String,
    summary: String,
    body: String,
    critical: bool,
    time_ms: u64,
    created_ms: u64,
}

/// Not what `Missing` or `Add` take. It says nothing of what was given: that
/// is what messages say.
fn wrong_form() -> Error {
    Error::InvalidArgs("not of the expected form".to_string())
}

/// The list of one step.
fn step<'a, T: Deserialize<'a>>(text: &'a str, most: usize) -> Result<Vec<T>, Error> {
    // Before anything is made of it.
    if text.len() > most {
        return Err(wrong_form());
    }
    let list: Vec<T> = serde_json::from_str(text).map_err(|_| wrong_form())?;
    if list.len() > MAX_STEP {
        return Err(wrong_form());
    }
    Ok(list)
}

/// A time of a message: not ahead of the clock by more than a minute.
fn past(time_ms: u64) -> Result<i64, Error> {
    let now = u64::try_from(wall_clock_ms()).unwrap_or(0);
    if time_ms > now.saturating_add(MAX_AHEAD_MS) {
        return Err(wrong_form());
    }
    i64::try_from(time_ms).map_err(|_| wrong_form())
}

/// Plasma counts from 1.
fn numbered(number: u32) -> Result<u32, Error> {
    if number == 0 {
        return Err(wrong_form());
    }
    Ok(number)
}

/// The argument of `Missing`: numbers, each with the time of its version.
fn held_numbers(text: &str) -> Result<Vec<(u32, i64)>, Error> {
    step::<(u32, u64)>(text, MAX_HELD_TEXT)?
        .into_iter()
        .map(|(number, time)| Ok((numbered(number)?, past(time)?)))
        .collect()
}

/// The argument of `Add`, cut as what is heard is.
fn handed_over(text: &str) -> Result<Vec<Held>, Error> {
    step::<Handed>(text, MAX_HANDED_TEXT)?
        .into_iter()
        .map(|handed| {
            let raw = Raw {
                id: numbered(handed.plasma_id)?,
                app_name: handed.app_name,
                app_icon: handed.icon,
                summary: handed.summary,
                body: handed.body,
                desktop_entry: handed.desktop_entry,
                notify_rc: handed.notify_rc,
                origin: handed.origin,
                critical: handed.critical,
                time_ms: past(handed.time_ms)?,
                ..Raw::default()
            };
            Ok(Held {
                raw: raw.cut(),
                created_ms: past(handed.created_ms)?,
            })
        })
        .collect()
}

/// Only the server of the notifications may add to the history: the Center is
/// part of it and calls on its connection. To lift this rule, take out this
/// function and its one call.
async fn only_the_notification_server(
    connection: &Connection,
    header: &Header<'_>,
) -> Result<(), Error> {
    const BUS: &str = "org.freedesktop.DBus";
    let path = "/org/freedesktop/DBus";
    let asked = connection.call_method(Some(BUS), path, Some(BUS), "GetNameOwner", &(SERVICE,));
    let reply = timeout(ANSWER_LIMIT, asked).await.ok().and_then(Result::ok);
    let owner = reply.and_then(|reply| reply.body().deserialize::<String>().ok());
    match (header.sender(), owner) {
        (Some(sender), Some(owner)) if sender.as_str() == owner => Ok(()),
        _ => Err(Error::InvalidArgs(
            "only the notification server may add".to_string(),
        )),
    }
}

/// The object on the bus, and what it shows.
pub struct HistoryPublisher {
    object: InterfaceRef<History1>,
    pub(super) status: watch::Sender<Status>,
    pub(super) errors: ErrorSink,
}

impl fmt::Debug for HistoryPublisher {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("HistoryPublisher")
    }
}

/// Puts the object on the connection, not ready. Its requests come out of the
/// receiver.
pub async fn serve(
    connection: &Connection,
) -> zbus::Result<(HistoryPublisher, mpsc::Receiver<Call>)> {
    let (status, shown) = watch::channel(Status::default());
    let (calls, asked) = mpsc::channel(CALLS);
    let errors = ErrorSink::default();
    let object = History1 {
        errors: errors.clone(),
        ..History1::new(shown, calls)
    };
    connection.object_server().at(OBJECT_PATH, object).await?;
    let publisher = HistoryPublisher {
        object: connection.object_server().interface(OBJECT_PATH).await?,
        status,
        errors,
    };
    Ok((publisher, asked))
}

impl HistoryPublisher {
    /// Signals what changes. Returns when nothing can change any more.
    pub(super) async fn publish(self) {
        let mut status = self.status.subscribe();
        let mut errors = self.errors.subscribe();
        let emitter = self.object.signal_emitter();
        let mut shown = Status::default();
        let mut shown_error = String::new();
        loop {
            let now = status.borrow_and_update().clone();
            let error = newest(&errors.borrow_and_update());
            let object = self.object.get().await;
            // A signal that cannot be sent means the bus is gone.
            if now.ready() != shown.ready() {
                let _ = object.ready_changed(emitter).await;
            }
            if error != shown_error {
                let _ = object.last_error_changed(emitter).await;
            }
            if now.days != shown.days {
                let _ = object.retention_days_changed(emitter).await;
            }
            if now.messages != shown.messages {
                let _ = object.messages_changed(emitter).await;
            }
            if now.changed != shown.changed {
                let _ = History1::changed(emitter, now.messages).await;
            }
            drop(object);
            shown = now;
            shown_error = error;
            let more = tokio::select! {
                more = status.changed() => more.is_ok(),
                more = errors.changed() => more.is_ok(),
            };
            if !more {
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tokio::time::{Instant, timeout};

    use super::super::settings::app_key;
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn a_method_does_not_hang_when_the_worker_is_stuck() {
        let ready = Status {
            stored: true,
            listening: true,
            ..Status::default()
        };
        let (_status, status) = watch::channel(ready);
        // Nothing takes the calls.
        let (calls, _waiting) = mpsc::channel(1);
        let object = History1::new(status, calls);
        for call in 0..3 {
            let start = Instant::now();
            let answer = timeout(Duration::from_secs(60), object.list_groups(50))
                .await
                .expect("an answer");
            assert!(matches!(answer, Err(Error::Busy(_))), "{call}: {answer:?}");
            assert!(start.elapsed() <= Duration::from_secs(5), "{call}");
        }
    }

    /// The store keeps what it cannot write yet, so it has to hear of it.
    #[tokio::test]
    async fn an_undo_reaches_a_store_that_is_not_ready() {
        let (_status, status) = watch::channel(Status::default());
        let (calls, mut waiting) = mpsc::channel(1);
        let object = History1::new(status, calls);
        let store = async {
            let call = timeout(Duration::from_secs(5), waiting.recv()).await;
            let call = call.expect("passed on").expect("a call");
            assert!(matches!(call.request, Request::Undo(5)), "{call:?}");
            let _ = call.answer.send(Err(NOT_READY.to_string()));
        };
        let (answer, ()) = tokio::join!(object.undo(5), store);
        assert!(matches!(answer, Err(Error::NotReady(_))), "{answer:?}");
    }

    /// Refused by its length alone: what is in it has the right form.
    #[test]
    fn a_text_that_is_too_long_is_not_read() {
        let padded = |bytes: usize| format!("[{}]", " ".repeat(bytes));
        assert!(held_numbers(&padded(8 << 10)).is_err(), "Missing");
        assert!(handed_over(&padded(8 << 20)).is_err(), "Add");
        assert!(held_numbers(&padded(2 << 10)).is_ok());
        assert!(handed_over(&padded(5 << 20)).is_ok());
    }

    /// What `HistoryFill.qml` sends at most: 50 messages, their names 2,048
    /// units long, their texts 262,144 together, each unit six bytes in JSON.
    #[test]
    fn the_longest_step_of_the_center_is_taken() {
        let text = |length: usize| "\u{1}".repeat(length);
        let name = text(2048);
        let messages: Vec<serde_json::Value> = (1..=50)
            .map(|number| {
                serde_json::json!({
                    "plasmaId": number, "appName": name, "desktopEntry": name,
                    "notifyRc": name, "origin": name, "icon": name,
                    "summary": "", "body": text(262_144 / 50), "critical": false,
                    "timeMs": 1, "createdMs": 1,
                })
            })
            .collect();
        let step = serde_json::to_string(&messages).unwrap();
        assert!(step.len() > 4 << 20, "{}", step.len());
        assert_eq!(handed_over(&step).map(|held| held.len()).ok(), Some(50));
    }

    #[tokio::test]
    async fn an_app_key_longer_than_any_of_the_agent_is_refused() {
        let ready = Status {
            stored: true,
            listening: true,
            ..Status::default()
        };
        let (_status, status) = watch::channel(ready);
        let (calls, mut waiting) = mpsc::channel(1);
        let object = History1::new(status, calls);
        // The longest: a name and an origin of 512 characters of four bytes.
        let part = "\u{1f600}".repeat(512);
        let longest = app_key("", &part, &part);
        let too_long = format!("{longest}x");
        let answer = timeout(
            Duration::from_secs(1),
            object.delete_group(too_long.clone()),
        )
        .await;
        let answer = answer.expect("at once");
        assert!(matches!(answer, Err(Error::InvalidArgs(_))), "{answer:?}");
        let asked = object.list_messages(too_long, 0, 0, false, false, 1);
        let answer = timeout(Duration::from_secs(1), asked)
            .await
            .expect("at once");
        assert!(matches!(answer, Err(Error::InvalidArgs(_))), "{answer:?}");
        assert!(waiting.try_recv().is_err(), "passed on");
        // The longest real one goes to the store.
        let store = async {
            let call = waiting.recv().await.expect("a call");
            let _ = call.answer.send(Ok(Answer::Token(0)));
        };
        let (answer, ()) = tokio::join!(object.delete_group(longest), store);
        assert!(matches!(answer, Ok(0)), "{answer:?}");
    }

    #[tokio::test]
    async fn nothing_is_asked_of_a_store_that_is_not_ready() {
        let (_status, status) = watch::channel(Status::default());
        let (calls, mut waiting) = mpsc::channel(1);
        let object = History1::new(status, calls);
        let answer = object.list_groups(50).await;
        assert!(matches!(answer, Err(Error::NotReady(_))), "{answer:?}");
        assert!(waiting.try_recv().is_err());
    }
}
