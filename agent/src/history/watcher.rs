//! What Plasma says, as it says it, in the order of the bus.
//!
//! The watcher has a connection of its own without an object server: messages
//! of one stream keep the order in which Plasma sent them, the closing of a
//! notification after its `Notify`. It never waits for the store.

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::future::poll_fn;
use std::num::NonZeroU32;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::{Instant, sleep_until};
use zbus::export::futures_core::Stream;
use zbus::message::{Flags, Header, Type};
use zbus::zvariant::{DynamicType, Value};
use zbus::{Connection, Message, MessageStream};

use super::markup;
use super::wall_clock_ms;
use super::worker::Status;
use crate::supervisor::{ErrorSink, SourceResult};

/// The name under which the watcher reports its errors.
pub const SOURCE: &str = "history watcher";

pub(super) const SERVICE: &str = "org.freedesktop.Notifications";
const SERVICE_PATH: &str = "/org/freedesktop/Notifications";
/// The interface of Plasma with `RegisterWatcher`.
const MANAGER: &str = "org.kde.NotificationManager";
/// Where and as what Plasma calls a watcher.
const WATCHER_PATH: &str = "/NotificationWatcher";
const WATCHER: &str = "org.kde.NotificationWatcher";
const BUS: &str = "org.freedesktop.DBus";
const BUS_PATH: &str = "/org/freedesktop/DBus";

/// Events that may wait for the store, and bytes of their texts.
const MAX_WAITING: usize = 5000;
const MAX_WAITING_TEXT: usize = 8 << 20;
/// Bytes that are kept of a body, and of each other field: more than is read
/// of them, so that it is seen when something is missing.
const MAX_RAW_BODY: usize = markup::MAX_READ + 4;
const MAX_RAW_FIELD: usize = 2048 + 4;
/// How long the bus or Plasma may take for an answer.
const ANSWER_LIMIT: Duration = Duration::from_secs(5);
/// Messages zbus holds before it stops reading the socket.
const QUEUE: usize = 1024;

/// The body of a `Notify`: id, app name, replaced number, icon, title, text,
/// actions, hints and timeout.
type Notify<'a> = (
    u32,
    &'a str,
    u32,
    &'a str,
    &'a str,
    &'a str,
    Vec<&'a str>,
    HashMap<&'a str, Value<'a>>,
    i32,
);

/// What the watcher heard, in the order of the bus. No file was looked at and
/// no text was worked on: the thread of the store does that.
pub enum Heard {
    /// Who owns the notification service; another one counts from 1 again.
    Owner {
        bus_id: String,
        name: String,
    },
    Notify(Raw),
    Closed(u32),
}

/// A `Notify` of Plasma as it came.
#[derive(Default)]
pub struct Raw {
    pub id: u32,
    pub replaces: bool,
    pub app_name: String,
    pub app_icon: String,
    pub summary: String,
    pub body: String,
    /// The hints that are read.
    pub desktop_entry: String,
    pub notify_rc: String,
    pub image: String,
    pub origin: String,
    pub transient: bool,
    pub critical: bool,
    /// When it arrived.
    pub time_ms: i64,
}

fn field(text: &str) -> String {
    markup::prefix(text, MAX_RAW_FIELD).to_string()
}

fn cut_body(body: &str) -> String {
    markup::prefix(body, MAX_RAW_BODY).to_string()
}

impl Raw {
    fn new(notify: Notify<'_>, time_ms: i64) -> Self {
        let (id, app_name, replaces, app_icon, summary, body, _, hints, _) = notify;
        let text = |hint: &str| match hints.get(hint) {
            Some(Value::Str(text)) => text.as_str(),
            _ => "",
        };
        // Hints come in whatever type the sender chose.
        let number = |hint: &str| match hints.get(hint)? {
            Value::Bool(value) => Some(i64::from(*value)),
            Value::U8(value) => Some(i64::from(*value)),
            Value::I16(value) => Some(i64::from(*value)),
            Value::U16(value) => Some(i64::from(*value)),
            Value::I32(value) => Some(i64::from(*value)),
            Value::U32(value) => Some(i64::from(*value)),
            _ => None,
        };
        Self {
            id,
            replaces: replaces != 0,
            app_name: field(app_name),
            app_icon: field(app_icon),
            summary: field(summary),
            body: cut_body(body),
            desktop_entry: field(text("desktop-entry")),
            notify_rc: field(text("x-kde-appname")),
            image: field(text("image-path")),
            origin: field(text("x-kde-origin-name")),
            transient: number("transient").is_some_and(|value| value != 0),
            critical: number("urgency") == Some(2),
            time_ms,
        }
    }

    /// Without what is never read of it, as what is heard is kept.
    pub fn cut(self) -> Self {
        Self {
            app_name: field(&self.app_name),
            app_icon: field(&self.app_icon),
            summary: field(&self.summary),
            body: cut_body(&self.body),
            desktop_entry: field(&self.desktop_entry),
            notify_rc: field(&self.notify_rc),
            image: field(&self.image),
            origin: field(&self.origin),
            ..self
        }
    }
}

/// A message that Plasma holds, as the Center hands it over.
#[derive(Default)]
pub struct Held {
    pub raw: Raw,
    pub created_ms: i64,
}

impl fmt::Debug for Held {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Not the texts.
        f.write_str("Held")
    }
}

/// The events and what is counted of them.
#[derive(Default)]
struct Queue {
    events: VecDeque<Heard>,
    /// Bytes of the texts of the events.
    text: usize,
    notifies: usize,
    closes: usize,
    lost: u64,
    /// The store has been woken for what is here.
    woken: bool,
    /// The fences that stand: a number each, and how many events are before it.
    fences: VecDeque<(u64, usize)>,
    /// Of the last fence.
    fenced: u64,
}

fn text_size(heard: &Heard) -> usize {
    match heard {
        Heard::Notify(new) => [
            &new.app_name,
            &new.app_icon,
            &new.summary,
            &new.body,
            &new.desktop_entry,
            &new.notify_rc,
            &new.image,
            &new.origin,
        ]
        .iter()
        .map(|text| text.len())
        .sum(),
        _ => 0,
    }
}

fn is_owner(event: Option<&Heard>) -> bool {
    matches!(event, Some(Heard::Owner { .. }))
}

impl Queue {
    /// Adds `event`; over the limits the oldest message goes, then the oldest
    /// close. A change of the owner stays: without it, numbers that count from
    /// 1 again would close old messages.
    fn push(&mut self, event: Heard) {
        let fenced = (self.fences.back()).is_some_and(|&(_, before)| before == self.events.len());
        match &event {
            // Nothing stands between the two, so the first says nothing.
            Heard::Owner { .. } if is_owner(self.events.back()) && !fenced => {
                self.events.pop_back();
            }
            Heard::Owner { .. } => {}
            Heard::Notify(_) => self.notifies += 1,
            Heard::Closed(_) => self.closes += 1,
        }
        self.text += text_size(&event);
        self.events.push_back(event);
        while self.events.len() > MAX_WAITING || self.text > MAX_WAITING_TEXT {
            if !self.drop_oldest() {
                break;
            }
        }
    }

    fn drop_oldest(&mut self) -> bool {
        let messages = self.notifies > 0;
        if !messages && self.closes == 0 {
            return false;
        }
        let oldest = self.events.iter().position(|event| match event {
            Heard::Notify(_) => messages,
            Heard::Closed(_) => !messages,
            Heard::Owner { .. } => false,
        });
        let Some((at, gone)) = oldest.and_then(|at| Some((at, self.events.remove(at)?))) else {
            return false;
        };
        match gone {
            Heard::Notify(_) => self.notifies -= 1,
            _ => self.closes -= 1,
        }
        self.text -= text_size(&gone);
        self.lost += 1;
        self.shorten_fences(at);
        // Two owners may stand side by side now.
        if let Some(before) = at.checked_sub(1)
            && is_owner(self.events.get(before))
            && is_owner(self.events.get(at))
        {
            self.events.remove(before);
            self.shorten_fences(before);
        }
        true
    }

    /// The event at `at` is gone.
    fn shorten_fences(&mut self, at: usize) {
        for (_, before) in &mut self.fences {
            if *before > at {
                *before -= 1;
            }
        }
    }

    /// How many events are before the first fence.
    fn free(&self) -> usize {
        self.fences
            .front()
            .map_or(self.events.len(), |&(_, before)| before)
    }

    /// The first `count` events.
    fn drain(&mut self, count: usize) -> VecDeque<Heard> {
        let rest = self.events.split_off(count);
        let taken = std::mem::replace(&mut self.events, rest);
        for event in &taken {
            self.text -= text_size(event);
            match event {
                Heard::Notify(_) => self.notifies -= 1,
                Heard::Closed(_) => self.closes -= 1,
                Heard::Owner { .. } => {}
            }
        }
        for (_, before) in &mut self.fences {
            *before = before.saturating_sub(count);
        }
        taken
    }
}

/// The events that wait for the store.
pub struct Waiting {
    queue: Mutex<Queue>,
    wake: Box<dyn Fn() + Send + Sync>,
}

impl fmt::Debug for Waiting {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Not the texts.
        f.write_str("Waiting")
    }
}

impl Waiting {
    /// `wake` is called when something arrives and none has asked for it.
    pub fn new(wake: impl Fn() + Send + Sync + 'static) -> Self {
        Self {
            queue: Mutex::default(),
            wake: Box::new(wake),
        }
    }

    fn queue(&self) -> MutexGuard<'_, Queue> {
        self.queue.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn push(&self, event: Heard) {
        let wake = {
            let mut queue = self.queue();
            queue.push(event);
            !std::mem::replace(&mut queue.woken, true)
        };
        if wake {
            (self.wake)();
        }
    }

    /// What is before the first fence.
    pub fn take(&self) -> Vec<Heard> {
        let mut queue = self.queue();
        queue.woken = false;
        let free = queue.free();
        queue.drain(free).into()
    }

    /// Marks this place: until the fence is dropped, nothing that arrives from
    /// now on is taken.
    pub fn fence(self: &Arc<Self>) -> Fence {
        let mut queue = self.queue();
        queue.fenced += 1;
        let (number, before) = (queue.fenced, queue.events.len());
        queue.fences.push_back((number, before));
        Fence {
            waiting: Arc::clone(self),
            number,
        }
    }

    /// The next event that arrives wakes the store again.
    pub fn disarm(&self) {
        self.queue().woken = false;
    }

    /// Whether there is nothing to take.
    pub fn is_empty(&self) -> bool {
        self.queue().free() == 0
    }

    /// Puts events that were taken back in front of what came since. The next
    /// one that arrives wakes the store again.
    pub fn put_back(&self, events: Vec<Heard>) {
        let mut queue = self.queue();
        let fences = std::mem::take(&mut queue.fences);
        let all = queue.events.len();
        let mut since = queue.drain(all).into_iter();
        queue.woken = false;
        for event in events {
            queue.push(event);
        }
        // Each fence goes back where it was in what came since.
        let mut passed = 0;
        for (number, before) in fences {
            for event in since.by_ref().take(before - passed) {
                queue.push(event);
            }
            passed = before;
            let here = queue.events.len();
            queue.fences.push_back((number, here));
        }
        for event in since {
            queue.push(event);
        }
    }

    /// How many events were dropped since the last call.
    pub fn lost(&self) -> u64 {
        std::mem::take(&mut self.queue().lost)
    }
}

/// A place in what waits, see [`Waiting::fence`].
pub struct Fence {
    waiting: Arc<Waiting>,
    number: u64,
}

impl fmt::Debug for Fence {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Fence")
    }
}

impl Drop for Fence {
    fn drop(&mut self) {
        let wake = {
            let mut queue = self.waiting.queue();
            queue.fences.retain(|&(number, _)| number != self.number);
            !queue.events.is_empty()
        };
        // Nothing else may arrive to wake the store for what was held back.
        if wake {
            (self.waiting.wake)();
        }
    }
}

/// Asks the watcher to say when it has handled all that the bus had for it.
#[derive(Debug)]
pub struct Barrier {
    /// Whether that place is to be marked with a fence.
    pub mark: bool,
    pub done: oneshot::Sender<Option<Fence>>,
}

/// What the watcher shares with the rest, and with its next run.
#[derive(Clone, Debug)]
pub struct Shared {
    pub waiting: Arc<Waiting>,
    pub status: watch::Sender<Status>,
    pub errors: ErrorSink,
    /// Each is answered once all that the bus had for the watcher before has
    /// been handled.
    pub syncs: Arc<tokio::sync::Mutex<mpsc::Receiver<Barrier>>>,
}

fn failed(what: &'static str) -> impl Fn(zbus::Error) -> String {
    move |error| format!("{what}: {error}")
}

/// The connection and whose word counts on it.
struct Link {
    connection: Connection,
    shared: Shared,
    bus_id: String,
    /// The unique name of the owner of the notification service.
    owner: Option<String>,
    /// The serials of the calls that wait for their replies.
    asked_id: Option<NonZeroU32>,
    asked_owner: Option<NonZeroU32>,
    asked_register: Option<NonZeroU32>,
    syncs: HashMap<NonZeroU32, Barrier>,
    /// Until when the reply that matters has to be there.
    deadline: Option<Instant>,
}

impl Link {
    /// Sends a call without waiting: replies arrive in the stream, in their
    /// place between the rest.
    async fn ask<B>(
        &self,
        to: (&str, &str, &str),
        member: &str,
        body: &B,
    ) -> Result<NonZeroU32, String>
    where
        B: serde::Serialize + DynamicType,
    {
        let (destination, path, interface) = to;
        let message = Message::method_call(path, member)
            .and_then(|call| call.destination(destination))
            .and_then(|call| call.interface(interface))
            .and_then(|call| call.build(body))
            .map_err(failed("writing a call"))?;
        let serial = message.primary_header().serial_num();
        self.connection
            .send(&message)
            .await
            .map_err(failed("sending"))?;
        Ok(serial)
    }

    async fn ask_bus<B>(&self, member: &str, body: &B) -> Result<NonZeroU32, String>
    where
        B: serde::Serialize + DynamicType,
    {
        self.ask((BUS, BUS_PATH, BUS), member, body).await
    }

    async fn subscribe(&mut self) -> Result<(), String> {
        let owners = format!(
            "type='signal',sender='{BUS}',interface='{BUS}',member='NameOwnerChanged',\
             arg0='{SERVICE}'"
        );
        let closes = format!(
            "type='signal',interface='{SERVICE}',member='NotificationClosed',path='{SERVICE_PATH}'"
        );
        self.ask_bus("AddMatch", &(owners,)).await?;
        self.ask_bus("AddMatch", &(closes,)).await?;
        self.asked_id = Some(self.ask_bus("GetId", &()).await?);
        self.asked_owner = Some(self.ask_bus("GetNameOwner", &(SERVICE,)).await?);
        self.deadline = Some(Instant::now() + ANSWER_LIMIT);
        Ok(())
    }

    /// The service has this owner now; `""`: none.
    async fn owned_by(&mut self, name: &str) -> Result<(), String> {
        self.asked_register = None;
        self.deadline = None;
        if name.is_empty() {
            self.owner = None;
            return Ok(());
        }
        self.owner = Some(name.to_string());
        // Before what the new one says.
        self.shared.waiting.push(Heard::Owner {
            bus_id: self.bus_id.clone(),
            name: name.to_string(),
        });
        let to = (name, SERVICE_PATH, MANAGER);
        self.asked_register = Some(self.ask(to, "RegisterWatcher", &()).await?);
        self.deadline = Some(Instant::now() + ANSWER_LIMIT);
        Ok(())
    }

    fn listening(&self, listening: bool) {
        self.shared.status.send_if_modified(|status| {
            std::mem::replace(&mut status.listening, listening) != listening
        });
    }

    /// Plasma did not take the watcher: the run ends and the next one asks.
    fn refused(&self, why: &str) -> Result<(), String> {
        self.listening(false);
        Err(format!("RegisterWatcher: {why}"))
    }

    async fn reply(&mut self, message: &Message, header: &Header<'_>) -> Result<(), String> {
        let serial = header.reply_serial();
        if serial.is_none() {
            return Ok(());
        }
        let sender = header.sender().map(|sender| sender.as_str());
        let error = header.error_name().map(|name| name.as_str());
        if serial == self.asked_id && sender == Some(BUS) {
            self.asked_id = None;
            self.bus_id = message.body().deserialize().map_err(failed("the bus id"))?;
        } else if serial == self.asked_owner && sender == Some(BUS) {
            self.asked_owner = None;
            self.deadline = None;
            let owner: String = match error {
                None => message.body().deserialize().map_err(failed("the owner"))?,
                Some("org.freedesktop.DBus.Error.NameHasNoOwner") => String::new(),
                Some(name) => return Err(format!("GetNameOwner: {name}")),
            };
            self.owned_by(&owner).await?;
        } else if serial == self.asked_register {
            // The bus answers for a peer that is gone.
            if sender != self.owner.as_deref() && !(sender == Some(BUS) && error.is_some()) {
                return Ok(());
            }
            self.asked_register = None;
            self.deadline = None;
            match error {
                None => {
                    self.listening(true);
                    self.shared.errors.clear(SOURCE);
                }
                Some(name) => return self.refused(name),
            }
        } else if sender == Some(BUS)
            && let Some(sync) = serial.and_then(|serial| self.syncs.remove(&serial))
        {
            // Here, before the next message of the bus is looked at. A fence
            // that nobody waits for any more is dropped at once.
            if !sync.done.is_closed() {
                let fence = sync.mark.then(|| self.shared.waiting.fence());
                let _ = sync.done.send(fence);
            }
        }
        Ok(())
    }

    async fn signal(&mut self, message: &Message, header: &Header<'_>) -> Result<(), String> {
        let sender = header.sender().map(|sender| sender.as_str());
        let interface = header.interface().map(|interface| interface.as_str());
        let member = header.member().map(|member| member.as_str());
        match (interface, member) {
            (Some(BUS), Some("NameOwnerChanged")) if sender == Some(BUS) => {
                // Until the answer of `GetNameOwner`, that answer is newer.
                if self.asked_owner.is_none()
                    && let Ok((name, _, new)) = message.body().deserialize::<(&str, &str, &str)>()
                    && name == SERVICE
                {
                    self.owned_by(new).await?;
                }
            }
            (Some(SERVICE), Some("NotificationClosed")) if sender == self.owner.as_deref() => {
                // 2: dismissed by the user, 3: closed by the app.
                if let Ok((number, 2 | 3)) = message.body().deserialize::<(u32, u32)>() {
                    self.shared.waiting.push(Heard::Closed(number));
                }
            }
            _ => {}
        }
        Ok(())
    }

    /// Takes in what a call of Plasma says. The error is the name of the error
    /// to answer with.
    fn take(&mut self, message: &Message, header: &Header<'_>) -> Result<(), &'static str> {
        const UNKNOWN: &str = "org.freedesktop.DBus.Error.UnknownMethod";
        const INVALID: &str = "org.freedesktop.DBus.Error.InvalidArgs";

        let sender = header.sender().map(|sender| sender.as_str());
        if self.owner.is_none() || sender != self.owner.as_deref() {
            return Err("org.freedesktop.DBus.Error.AccessDenied");
        }
        let path = header.path().map(|path| path.as_str());
        let interface = header.interface().map(|interface| interface.as_str());
        if path != Some(WATCHER_PATH) || interface.is_some_and(|name| name != WATCHER) {
            return Err(UNKNOWN);
        }
        match header.member().map(|member| member.as_str()) {
            Some("Notify") => {
                let body = message.body();
                let notify = body.deserialize::<Notify<'_>>().map_err(|_| INVALID)?;
                let new = Raw::new(notify, wall_clock_ms());
                self.shared.waiting.push(Heard::Notify(new));
            }
            Some("CloseNotification") => {
                let number: u32 = message.body().deserialize().map_err(|_| INVALID)?;
                self.shared.waiting.push(Heard::Closed(number));
            }
            _ => return Err(UNKNOWN),
        }
        Ok(())
    }

    async fn handle(&mut self, message: &Message) -> Result<(), String> {
        let header = message.header();
        match header.message_type() {
            Type::MethodReturn | Type::Error => self.reply(message, &header).await,
            Type::Signal => self.signal(message, &header).await,
            Type::MethodCall => {
                let taken = self.take(message, &header);
                if header.primary().flags().contains(Flags::NoReplyExpected) {
                    return Ok(());
                }
                let answered = match taken {
                    Ok(()) => self.connection.reply(&header, &()).await,
                    Err(name) => {
                        let text = "not taken";
                        self.connection.reply_error(&header, name, &text).await
                    }
                };
                answered.map_err(failed("answering"))
            }
        }
    }
}

/// Says on drop that Plasma is no longer listened to.
struct Deaf(watch::Sender<Status>);

impl Drop for Deaf {
    fn drop(&mut self) {
        self.0
            .send_if_modified(|status| std::mem::replace(&mut status.listening, false));
    }
}

/// Registers with Plasma, again with each new one, and puts what it says into
/// `shared.waiting`. Returns when the bus is gone or Plasma refuses.
pub async fn follow(shared: Shared) -> SourceResult {
    let syncs = Arc::clone(&shared.syncs);
    // One run at a time.
    let mut syncs = syncs.lock().await;
    // However this run ends, nothing is heard until the next one registers.
    let _deaf = Deaf(shared.status.clone());
    let connection = zbus::connection::Builder::session()
        .map_err(failed("the session bus"))?
        .max_queued(QUEUE)
        .method_timeout(ANSWER_LIMIT)
        .build()
        .await
        .map_err(failed("the session bus"))?;
    // Before the first call: nothing that answers it may be missed.
    let mut stream = MessageStream::from(&connection);
    let mut link = Link {
        connection,
        shared,
        bus_id: String::new(),
        owner: None,
        asked_id: None,
        asked_owner: None,
        asked_register: None,
        syncs: HashMap::new(),
        deadline: None,
    };
    link.subscribe().await?;
    loop {
        let deadline = link.deadline;
        tokio::select! {
            // What is here already goes before a new question.
            biased;
            message = poll_fn(|cx| Pin::new(&mut stream).poll_next(cx)) => {
                let message = message
                    .ok_or("the session bus closed")?
                    .map_err(failed("receiving"))?;
                link.handle(&message).await?;
            }
            Some(sync) = syncs.recv() => {
                let serial = link.ask_bus("GetId", &()).await?;
                link.syncs.insert(serial, sync);
            }
            () = sleep_until(deadline.unwrap_or_else(Instant::now)), if deadline.is_some() => {
                return match link.asked_register {
                    Some(_) => link.refused("no answer"),
                    None => Err("the session bus does not answer".to_string()),
                };
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    fn notify(number: u32, text: usize) -> Heard {
        Heard::Notify(Raw {
            id: number,
            app_name: "app".to_string(),
            app_icon: "bell".to_string(),
            summary: "title".to_string(),
            body: "x".repeat(text),
            time_ms: i64::from(number),
            ..Raw::default()
        })
    }

    fn owner(name: &str) -> Heard {
        Heard::Owner {
            bus_id: "bus".to_string(),
            name: name.to_string(),
        }
    }

    /// Short names for what was taken.
    fn names(events: &[Heard]) -> Vec<String> {
        events
            .iter()
            .map(|event| match event {
                Heard::Owner { name, .. } => format!("o{name}"),
                Heard::Notify(new) => format!("n{}", new.id),
                Heard::Closed(number) => format!("c{number}"),
            })
            .collect()
    }

    fn text(event: &Heard) -> usize {
        match event {
            Heard::Notify(new) => {
                new.app_name.len()
                    + new.app_icon.len()
                    + new.summary.len()
                    + new.body.len()
                    + new.desktop_entry.len()
                    + new.notify_rc.len()
                    + new.image.len()
                    + new.origin.len()
            }
            _ => 0,
        }
    }

    fn raw(hints: &[(&str, Value<'_>)], replaces: u32, body: &str) -> Raw {
        let hints = hints
            .iter()
            .map(|(name, value)| (*name, value.try_clone().unwrap()))
            .collect();
        let notify = (9, "App", replaces, "", "title", body, Vec::new(), hints, -1);
        Raw::new(notify, 77)
    }

    #[test]
    fn the_hints_that_count_are_read() {
        let new = raw(&[], 0, "text");
        assert_eq!((new.id, new.replaces, new.time_ms), (9, false, 77));
        assert_eq!((new.app_name.as_str(), new.body.as_str()), ("App", "text"));
        assert!(!new.critical && !new.transient);
        let new = raw(
            &[
                ("desktop-entry", Value::from("entry")),
                ("x-kde-appname", Value::from("rc")),
                ("image-path", Value::from("image")),
                ("x-kde-origin-name", Value::from("origin")),
            ],
            9,
            "",
        );
        assert!(new.replaces);
        assert_eq!(
            [new.desktop_entry, new.notify_rc, new.image, new.origin],
            ["entry", "rc", "image", "origin"]
        );

        let critical = |value| raw(&[("urgency", value)], 1, "").critical;
        assert!(critical(Value::U8(2)));
        assert!(critical(Value::I32(2)));
        assert!(!critical(Value::U8(1)));
        assert!(!critical(Value::from("2")));
        for yes in [
            Value::Bool(true),
            Value::I32(1),
            Value::U32(1),
            Value::U8(1),
        ] {
            assert!(raw(&[("transient", yes)], 0, "").transient);
        }
        for no in [Value::Bool(false), Value::I32(0), Value::from("yes")] {
            assert!(!raw(&[("transient", no)], 0, "").transient);
        }
    }

    /// What may wait is bounded, so each field is.
    #[test]
    fn a_raw_message_is_cut_to_size() {
        let long = "é€".repeat(100_000);
        let hints = [
            "desktop-entry",
            "x-kde-appname",
            "image-path",
            "x-kde-origin-name",
        ]
        .map(|name| (name, Value::from(long.as_str())))
        .into_iter()
        .collect();
        let notify = (
            1,
            long.as_str(),
            0,
            long.as_str(),
            long.as_str(),
            long.as_str(),
            Vec::new(),
            hints,
            -1,
        );
        let new = Raw::new(notify, 0);
        let fields = [
            &new.app_name,
            &new.app_icon,
            &new.summary,
            &new.desktop_entry,
            &new.notify_rc,
            &new.image,
            &new.origin,
        ];
        for field in fields {
            // A title of 512 characters of four bytes fits, and it is seen that
            // there was more.
            assert!((2048..=2052).contains(&field.len()), "{}", field.len());
            assert!(long.starts_with(field.as_str()));
        }
        // The same for the body: more than is read, so that it gets its "…".
        let read = 1 << 16;
        assert!(
            (read + 1..=read + 4).contains(&new.body.len()),
            "{}",
            new.body.len()
        );
        assert!(long.starts_with(&new.body));
        assert!(markup::body(&new.body).ends_with('…'));
    }

    #[test]
    fn waiting_keeps_the_order() {
        let woken = Arc::new(AtomicUsize::new(0));
        let count = Arc::clone(&woken);
        let waiting = Waiting::new(move || {
            count.fetch_add(1, Ordering::Relaxed);
        });
        assert!(waiting.is_empty());
        waiting.push(owner("A"));
        waiting.push(notify(1, 1));
        waiting.push(Heard::Closed(1));
        waiting.push(notify(2, 1));
        waiting.push(owner("B"));
        waiting.push(notify(3, 1));
        assert!(!waiting.is_empty());
        // Once for all that waits, not once for each.
        assert_eq!(woken.load(Ordering::Relaxed), 1);
        assert_eq!(names(&waiting.take()), ["oA", "n1", "c1", "n2", "oB", "n3"]);
        assert!(waiting.is_empty());
        assert_eq!(waiting.lost(), 0);
        waiting.push(notify(4, 1));
        assert_eq!(woken.load(Ordering::Relaxed), 2);
    }

    #[test]
    fn waiting_is_bounded() {
        let waiting = Waiting::new(|| {});
        waiting.push(owner("A"));
        for number in 0..20_000 {
            waiting.push(notify(number, 10));
        }
        // The oldest messages went.
        assert_eq!(waiting.lost(), 15_001);
        assert_eq!(waiting.lost(), 0);
        let taken = waiting.take();
        assert_eq!(taken.len(), 5000);
        assert_eq!(names(&taken[..2]), ["oA", "n15001"]);
        assert_eq!(names(&taken[4999..]), ["n19999"]);

        // Long texts: the size counts too.
        for number in 0..5000 {
            waiting.push(notify(number, 4096));
        }
        let taken = waiting.take();
        let size: usize = taken.iter().map(text).sum();
        assert!(size <= 8 << 20, "{size}");
        assert!(size > 7 << 20, "{size}");
        assert_eq!(names(&taken[taken.len() - 1..]), ["n4999"]);
        assert_eq!(waiting.lost(), 5000 - taken.len() as u64);
    }

    #[test]
    fn closes_go_after_the_messages() {
        let waiting = Waiting::new(|| {});
        for number in 0..100 {
            waiting.push(notify(number, 1));
        }
        for number in 0..6000 {
            waiting.push(Heard::Closed(number));
        }
        let taken = waiting.take();
        assert_eq!(taken.len(), 5000);
        assert_eq!(names(&taken[..1]), ["c1000"]);
        assert_eq!(waiting.lost(), 100 + 1000);
    }

    #[test]
    fn an_owner_is_never_dropped_and_two_in_a_row_are_one() {
        let waiting = Waiting::new(|| {});
        waiting.push(owner("A"));
        waiting.push(owner("B"));
        assert_eq!(names(&waiting.take()), ["oB"]);

        // A close between two owners keeps them apart.
        waiting.push(owner("A"));
        waiting.push(Heard::Closed(9));
        waiting.push(owner("B"));
        assert_eq!(names(&waiting.take()), ["oA", "c9", "oB"]);

        waiting.push(owner("A"));
        waiting.push(notify(1, 1));
        waiting.push(owner("B"));
        waiting.push(notify(2, 1));
        waiting.push(owner("C"));
        for number in 3..5002 {
            waiting.push(notify(number, 1));
        }
        // What stood between them was dropped, the oldest message first.
        let taken = waiting.take();
        assert_eq!(names(&taken[..2]), ["oC", "n3"]);
        assert_eq!(taken.len(), 5000);

        // A great many owners with a message each.
        for number in 0..20_000 {
            waiting.push(owner(&number.to_string()));
            waiting.push(notify(number, 1));
        }
        let taken = waiting.take();
        assert!(taken.len() <= 5000, "{}", taken.len());
        assert_eq!(names(&taken[taken.len() - 2..]), ["o19999", "n19999"]);
    }

    #[test]
    fn a_fence_holds_back_what_came_after_it() {
        let woken = Arc::new(AtomicUsize::new(0));
        let count = Arc::clone(&woken);
        let waiting = Arc::new(Waiting::new(move || {
            count.fetch_add(1, Ordering::Relaxed);
        }));
        waiting.push(notify(1, 1));
        let first = waiting.fence();
        waiting.push(notify(2, 1));
        let second = waiting.fence();
        waiting.push(notify(3, 1));
        let taken = waiting.take();
        assert_eq!(names(&taken), ["n1"]);
        assert!(waiting.is_empty(), "nothing to take");
        // What could not be stored goes back before the fences.
        waiting.put_back(taken);
        waiting.push(notify(4, 1));
        assert_eq!(names(&waiting.take()), ["n1"]);
        // What was held back wakes the store.
        let before = woken.load(Ordering::Relaxed);
        drop(first);
        assert_eq!(woken.load(Ordering::Relaxed), before + 1);
        assert_eq!(names(&waiting.take()), ["n2"]);
        drop(second);
        assert_eq!(names(&waiting.take()), ["n3", "n4"]);
    }

    #[test]
    fn a_fence_keeps_its_place_when_the_oldest_goes() {
        let waiting = Arc::new(Waiting::new(|| {}));
        for number in 1..=3 {
            waiting.push(notify(number, 1));
        }
        let fence = waiting.fence();
        // Two more than may wait: the two oldest go.
        for number in 4..=5002 {
            waiting.push(notify(number, 1));
        }
        assert_eq!(names(&waiting.take()), ["n3"]);
        drop(fence);
        assert_eq!(waiting.take().len(), 4999);

        // Two owners with a fence between them stay two.
        waiting.push(owner("A"));
        let fence = waiting.fence();
        waiting.push(owner("B"));
        assert_eq!(names(&waiting.take()), ["oA"]);
        drop(fence);
        assert_eq!(names(&waiting.take()), ["oB"]);
    }

    #[test]
    fn what_could_not_be_stored_goes_back_in_front() {
        let waiting = Waiting::new(|| {});
        waiting.push(notify(3, 1));
        waiting.put_back(vec![owner("A"), notify(1, 1), notify(2, 1)]);
        assert_eq!(names(&waiting.take()), ["oA", "n1", "n2", "n3"]);
    }
}
