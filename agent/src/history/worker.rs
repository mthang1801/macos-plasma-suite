//! The thread of the store: waiting events, commands and timers.
//!
//! It is the only one that touches SQLite. With nothing arriving and the store
//! working, it wakes for the next expiry and nothing else.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::sync::{oneshot, watch};

use super::WAITING_MESSAGES;
use super::senders::Senders;
use super::store::{Event, Failure, Position, Store};
use super::wall_clock_ms;
use super::watcher::{Fence, Held, Waiting};
use crate::supervisor::ErrorSink;

/// The error of a command that arrives while nothing can be stored.
pub const NOT_READY: &str = "history: not ready";
/// And of one that finds too many before it.
pub const BUSY: &str = "history: busy";

/// Under which failures of the store are reported.
const SOURCE: &str = "history";
/// Under which dropped notifications are reported.
const DROPPED: &str = "history queue";

/// What arrives is stored in batches, one this long after its first event.
const BATCH: Duration = Duration::from_millis(100);
/// The WAL is emptied this long after the last change …
const SETTLE_AFTER: Duration = Duration::from_secs(2);
/// … and at the latest this long after the first one not yet settled.
const SETTLE_AT_LATEST: Duration = Duration::from_secs(30);
/// `Changed` goes up at most this often.
const SIGNAL_EVERY: Duration = Duration::from_millis(250);
/// How long what `hide` took can be brought back: the Center offers 5 s, and the
/// call may be held up behind something slow.
const UNDO: Duration = Duration::from_secs(8);
/// The timer of the expiry waits this long, not less and not more: the clock of
/// the messages can be set, and it runs on while the machine sleeps.
const EXPIRY_LOOK: Duration = Duration::from_secs(3600);
/// How long after a failure arriving events try again.
const RETRY_AFTER: Duration = Duration::from_secs(1);
/// And how often it is tried with nothing arriving.
const PROBE: Duration = Duration::from_secs(60);

/// What a D-Bus method asks of the store.
#[derive(Debug)]
pub enum Request {
    Groups(u32),
    Page {
        app: String,
        at: Position,
        newer: bool,
        inclusive: bool,
        limit: u32,
    },
    CountNewer(Position),
    Delete(i64),
    Hide(Option<String>),
    Undo(i64),
    SetRetentionDays(u32),
    /// Numbers that Plasma holds, each with the time of its version.
    Missing(Vec<(u32, i64)>),
    /// What the history missed.
    Add(Vec<Held>),
}

#[derive(Debug)]
pub enum Answer {
    Json(String),
    Count(u32),
    Done,
    Token(i64),
    Undone(bool),
}

#[derive(Debug)]
pub struct Call {
    pub request: Request,
    pub answer: oneshot::Sender<Result<Answer, String>>,
    /// Where "Clear" stops taking: it stands until the call is done.
    pub fence: Option<Fence>,
}

#[derive(Debug)]
pub enum Message {
    /// Events are waiting.
    Wake,
    Call(Call),
    Stop,
}

/// What the object on the bus says.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Status {
    /// The store can be written.
    pub stored: bool,
    /// Plasma has accepted the agent as a listener.
    pub listening: bool,
    pub days: u32,
    pub messages: u32,
    /// Goes up when `Changed` is due.
    pub changed: u64,
}

impl Status {
    pub fn ready(&self) -> bool {
        self.stored && self.listening
    }
}

/// Since when the WAL holds something that is to go.
#[derive(Clone, Copy, Debug)]
struct Unsettled {
    first: Instant,
    last: Instant,
}

impl Unsettled {
    fn due(self) -> Instant {
        (self.last + SETTLE_AFTER).min(self.first + SETTLE_AT_LATEST)
    }
}

#[derive(Debug)]
pub struct Worker {
    dir: PathBuf,
    /// `None` while there is no database that could be opened.
    store: Option<Store>,
    senders: Senders,
    waiting: Arc<Waiting>,
    /// The last owner of the notification service that was stored: a database
    /// that replaces a damaged one has to know it too.
    owner: Option<Event>,
    status: watch::Sender<Status>,
    errors: ErrorSink,
    /// When what waits is stored.
    apply_at: Option<Instant>,
    /// Since when writing fails.
    failed: Option<Instant>,
    /// When it is tried again with nothing arriving.
    retry_at: Option<Instant>,
    unsettled: Option<Unsettled>,
    expire_at: Option<Instant>,
    /// When the next row or copy is due by the clock of the messages: the
    /// timer stands still while the machine sleeps.
    expires: Option<i64>,
    /// Tokens of hidden rows, each with the time to delete them.
    purges: Vec<(i64, Instant)>,
    /// Tokens of rows that are to come back and could not yet: cleared for a
    /// caller that was gone, or asked back while writing failed.
    restores: Vec<i64>,
    signalled: Option<Instant>,
    /// A change that `Changed` has not told yet.
    unsaid: bool,
}

fn json(value: &impl Serialize) -> Result<Answer, Failure> {
    serde_json::to_string(value)
        .map(Answer::Json)
        .map_err(|_| Failure::new("history: writing JSON"))
}

impl Worker {
    /// Opens the store in `dir`. When that fails it is tried again later.
    pub fn new(
        dir: PathBuf,
        senders: Senders,
        waiting: Arc<Waiting>,
        status: watch::Sender<Status>,
        errors: ErrorSink,
        now: Instant,
    ) -> Self {
        let mut worker = Self {
            dir,
            store: None,
            senders,
            waiting,
            owner: None,
            status,
            errors,
            apply_at: None,
            failed: None,
            retry_at: None,
            unsettled: None,
            expire_at: None,
            expires: None,
            purges: Vec::new(),
            restores: Vec::new(),
            signalled: None,
            unsaid: false,
        };
        if let Err(error) = worker.open(now) {
            worker.fail(&error, now);
        }
        worker
    }

    fn open(&mut self, now: Instant) -> Result<(), Failure> {
        let mut store = Store::open(&self.dir, wall_clock_ms())?;
        // Or the next start of the agent takes Plasma for another one and
        // forgets every number.
        if let Some(owner) = &self.owner {
            store.apply(std::slice::from_ref(owner), wall_clock_ms())?;
        }
        // Opening deletes, and the last run may have left a WAL. Another reader
        // of the file can be in the way; that is no reason not to start.
        let settled = store.settle();
        if !matches!(settled, Ok(true)) {
            self.unsettle(now);
        }
        let days = store.retention_days();
        // What was left hidden goes now, step by step, but what was asked back.
        for &token in &self.restores {
            store.keep(token);
        }
        self.purges = (store.unfinished().iter())
            .map(|&token| (token, now))
            .collect();
        self.store = Some(store);
        self.say(|status| status.days = days);
        self.count()?;
        self.set_expiry(now)?;
        settled?;
        self.say(|status| status.stored = self.failed.is_none());
        Ok(())
    }

    fn say(&self, change: impl FnOnce(&mut Status)) {
        self.status.send_if_modified(|status| {
            let before = status.clone();
            change(status);
            *status != before
        });
    }

    /// Writing failed. The database stays unless it is damaged.
    fn fail(&mut self, error: &Failure, now: Instant) {
        let text = error.to_string();
        let text = text.strip_prefix("history: ").unwrap_or(&text);
        self.errors.report(SOURCE, text);
        self.say(|status| status.stored = false);
        self.failed = Some(now);
        self.retry_at = Some(now + PROBE);
        if error.damaged() && self.store.take().is_some() {
            // Opening again sets the file aside.
            self.retry_at = Some(now + RETRY_AFTER);
        }
    }

    fn recovered(&mut self) {
        self.failed = None;
        self.retry_at = None;
        self.errors.clear(SOURCE);
        self.say(|status| status.stored = true);
    }

    /// Whether the disk takes writes again.
    fn retry(&mut self, now: Instant) {
        let tried = match self.store.as_mut() {
            Some(store) => store.probe(),
            None => self.open(now).and_then(|()| match self.store.as_mut() {
                Some(store) => store.probe(),
                None => Ok(()),
            }),
        };
        // What is left to be done comes before the store counts as well again.
        let tried = tried
            .and_then(|()| self.restore(now))
            .and_then(|()| self.settle(now));
        match tried {
            Ok(()) => {
                self.recovered();
                // A failed expiry took the timer with it. Not at once: one that
                // keeps failing would keep the store from working.
                self.expire_at.get_or_insert(now + EXPIRY_LOOK);
                if !self.waiting.is_empty() {
                    self.apply_at = Some(now);
                }
            }
            Err(error) => {
                // What waits stays until the next try.
                self.apply_at = None;
                self.fail(&error, now);
            }
        }
    }

    fn count(&mut self) -> Result<(), Failure> {
        let Some(store) = &self.store else {
            return Ok(());
        };
        let messages = store.count_newer(Position { time_ms: 0, id: 0 })?;
        self.say(|status| status.messages = messages);
        Ok(())
    }

    /// The shown messages changed.
    fn changed(&mut self, now: Instant) {
        if let Err(error) = self.count() {
            self.fail(&error, now);
        }
        self.unsaid = true;
        self.signal(now);
    }

    fn signal(&mut self, now: Instant) {
        if self.unsaid && self.signalled.is_none_or(|at| now >= at + SIGNAL_EVERY) {
            self.unsaid = false;
            self.signalled = Some(now);
            self.status.send_modify(|status| status.changed += 1);
        }
    }

    /// The WAL is emptied at `at` and not before.
    fn settle_at(&mut self, at: Instant) {
        self.unsettled = Some(Unsettled {
            first: at,
            last: at,
        });
    }

    /// Empties the WAL now, when something is to go from it.
    fn settle(&mut self, now: Instant) -> Result<(), Failure> {
        if self.unsettled.is_none() {
            return Ok(());
        }
        let Some(store) = self.store.as_mut() else {
            return Ok(());
        };
        if store.settle()? {
            self.unsettled = None;
        } else {
            // Someone else reads the database: not at once again.
            self.settle_at(now + SETTLE_AT_LATEST - SETTLE_AFTER);
        }
        Ok(())
    }

    /// Something was written: the WAL is to be emptied.
    fn unsettle(&mut self, now: Instant) {
        let first = self.unsettled.map_or(now, |unsettled| unsettled.first);
        self.unsettled = Some(Unsettled { first, last: now });
    }

    fn set_expiry(&mut self, now: Instant) -> Result<(), Failure> {
        let Some(store) = self.store.as_mut() else {
            return Ok(());
        };
        self.expires = store.expire(wall_clock_ms())?;
        self.expire_at = self.expires.map(|_| now + EXPIRY_LOOK);
        Ok(())
    }

    fn report_dropped(&self) {
        match self.waiting.lost() {
            0 => self.errors.clear(DROPPED),
            lost => {
                let message = format!("{lost} notifications were dropped: too many at once");
                self.errors.report(DROPPED, &message);
            }
        }
    }

    /// Stores what waits.
    fn apply(&mut self, now: Instant) {
        self.apply_at = None;
        if self.waiting.is_empty() {
            return;
        }
        if self.failed.is_some() {
            // An event that writes nothing must not pass for working.
            self.retry(now);
            if self.failed.is_some() {
                self.waiting.disarm();
                return;
            }
            self.apply_at = None;
        }
        let batch = self.waiting.take();
        self.report_dropped();
        let events = self.senders.events(&batch);
        let Some(store) = self.store.as_mut() else {
            self.waiting.put_back(batch);
            return;
        };
        let written = store.written();
        let applied = store.apply(&events, wall_clock_ms());
        // Also what no shown row says: a hidden one that its app closed. SQLite
        // counts what it rolled back, too; of that nothing is there.
        if applied.is_ok() && store.written() != written {
            self.unsettle(now);
        }
        if applied.is_ok() {
            let owner = events
                .iter()
                .rev()
                .find(|e| matches!(e, Event::Owner { .. }));
            self.owner = owner.cloned().or(self.owner.take());
        }
        match applied {
            Ok(false) => {}
            Ok(true) => {
                self.changed(now);
                if self.expire_at.is_none()
                    && let Err(error) = self.set_expiry(now)
                {
                    self.fail(&error, now);
                }
            }
            Err(error) => {
                self.waiting.put_back(batch);
                self.fail(&error, now);
            }
        }
    }

    /// Removes what is due now.
    fn expire(&mut self, now: Instant) {
        self.expire_at = None;
        let before = self.status.borrow().messages;
        match self.set_expiry(now).and_then(|()| self.count()) {
            Ok(()) if self.status.borrow().messages != before => {
                self.unsettle(now);
                self.changed(now);
            }
            Ok(()) => {}
            Err(error) => self.fail(&error, now),
        }
    }

    /// Does what a method asked for.
    fn answer(&mut self, request: Request, now: Instant) -> Result<Answer, String> {
        let not_ready = || NOT_READY.to_string();
        if self.failed.is_some() || self.store.is_none() {
            if let Request::Undo(token) = request {
                self.keep_for_restore(token);
            }
            return Err(not_ready());
        }
        let store = self.store.as_mut().ok_or_else(not_ready)?;
        let writes = matches!(
            request,
            Request::Delete(_)
                | Request::Hide(_)
                | Request::Undo(_)
                | Request::SetRetentionDays(_)
                | Request::Add(_)
        );
        let undone = match request {
            Request::Undo(token) => Some(token),
            _ => None,
        };
        let mut changed = false;
        let senders = &mut self.senders;
        let answer: Result<Answer, Failure> = match request {
            Request::Groups(limit) => store.groups(limit).and_then(|groups| json(&groups)),
            Request::Page {
                app,
                at,
                newer,
                inclusive,
                limit,
            } => store
                .page(&app, at, newer, inclusive, limit)
                .and_then(|page| json(&page)),
            Request::CountNewer(at) => store.count_newer(at).map(Answer::Count),
            Request::Delete(id) => store.delete(id, wall_clock_ms()).map(|gone| {
                changed = gone;
                Answer::Done
            }),
            Request::Hide(app) => store.hide(app.as_deref()).map(|token| {
                if token != 0 {
                    changed = true;
                    self.purges.push((token, now + UNDO));
                }
                Answer::Token(token)
            }),
            Request::Undo(token) => store.undo(token).map(|back| {
                changed = back;
                Answer::Undone(back)
            }),
            Request::SetRetentionDays(days) => {
                store.set_retention_days(days, wall_clock_ms()).map(|()| {
                    changed = true;
                    Answer::Done
                })
            }
            Request::Missing(held) => store
                .missing(&held, wall_clock_ms())
                .and_then(|numbers| json(&numbers)),
            Request::Add(messages) => {
                let messages = senders.missed(&messages);
                store.add_missed(&messages, wall_clock_ms()).map(|added| {
                    changed = added.changed;
                    Answer::Count(added.stored)
                })
            }
        };
        match (undone, &answer) {
            (Some(token), Ok(Answer::Undone(true))) => {
                self.purges.retain(|(hidden, _)| *hidden != token);
            }
            (Some(_), Ok(_)) => {}
            (Some(token), Err(_)) => self.keep_for_restore(token),
            (None, _) => {}
        }
        if changed {
            let days = self.store.as_ref().map_or(0, Store::retention_days);
            // What is due goes before it is counted and told: what came back,
            // or is kept for a shorter time now, can be.
            let expired = self.set_expiry(now);
            self.say(|status| status.days = days);
            self.unsettle(now);
            self.changed(now);
            // The change is made: only `LastError` hears of the timer.
            if let Err(error) = expired {
                self.fail(&error, now);
            }
        }
        if let Err(error) = &answer
            && (writes || error.damaged())
        {
            self.fail(error, now);
        }
        answer.map_err(|error| error.to_string())
    }

    /// Answers. A caller that is gone meanwhile has been told that nothing
    /// happened: what was cleared for it comes back, as nobody has the token.
    fn send(
        &mut self,
        to: oneshot::Sender<Result<Answer, String>>,
        answer: Result<Answer, String>,
        now: Instant,
    ) {
        if let Err(Ok(Answer::Token(token))) = to.send(answer)
            && token > 0
        {
            self.purges.retain(|(hidden, _)| *hidden != token);
            self.restores.push(token);
            // Also while writing fails: the failure may be elsewhere.
            if let Err(error) = self.restore(now) {
                self.fail(&error, now);
            }
        }
    }

    /// An Undo that came before the rows were deleted and cannot be written
    /// now: it waits with the other rows that are to come back.
    fn keep_for_restore(&mut self, token: i64) {
        // Of what is being deleted nothing comes back: that goes on.
        if self
            .store
            .as_ref()
            .is_some_and(|store| store.purging(token))
        {
            return;
        }
        let before = self.purges.len();
        self.purges.retain(|(hidden, _)| *hidden != token);
        if self.purges.len() < before {
            self.restores.push(token);
        }
    }

    /// Brings back what was cleared for nobody, or asked back. What cannot be
    /// now stays for when the store has recovered.
    fn restore(&mut self, now: Instant) -> Result<(), Failure> {
        while let (Some(store), Some(&token)) = (self.store.as_mut(), self.restores.last()) {
            let back = store.undo(token)?;
            self.restores.pop();
            if back {
                // Counted and told as far as that works.
                let expired = self.set_expiry(now);
                self.unsettle(now);
                self.unsaid = true;
                let counted = self.count();
                self.signal(now);
                expired.and(counted)?;
            }
        }
        Ok(())
    }

    /// False when the worker is to end.
    pub fn handle(&mut self, message: Message, now: Instant) -> bool {
        match message {
            // While writing fails, only what is new tries again.
            Message::Wake => {
                if let Some(failed) = self.failed {
                    let at = (now + BATCH).max(failed + RETRY_AFTER);
                    self.apply_at.get_or_insert(at);
                }
            }
            Message::Call(call) => {
                // What arrived before the question is part of the answer.
                self.apply(now);
                if self.expires.is_some_and(|due| due <= wall_clock_ms()) {
                    self.expire(now);
                }
                // Who gave up has been told that nothing happened. An Undo is
                // done all the same: it takes nothing away.
                if !call.answer.is_closed() || matches!(call.request, Request::Undo(_)) {
                    let answer = self.answer(call.request, now);
                    self.send(call.answer, answer, now);
                }
                // Now what came after the call may be stored.
                drop(call.fence);
            }
            Message::Stop => {
                self.apply(now);
                // Or the next start deletes what was asked back.
                if let Err(error) = self.restore(now) {
                    self.fail(&error, now);
                }
                if let Some(store) = self.store.as_mut()
                    && let Err(error) = store.settle()
                {
                    self.fail(&error, now);
                }
                return false;
            }
        }
        self.schedule(now);
        true
    }

    /// Plans the storing of what waits, also when a wake-up got lost.
    fn schedule(&mut self, now: Instant) {
        if self.failed.is_none() && self.apply_at.is_none() && !self.waiting.is_empty() {
            self.apply_at = Some(now + BATCH);
        }
    }

    /// Does what is due.
    pub fn tick(&mut self, now: Instant) {
        let due = |at: Instant| at <= now;
        if self.apply_at.is_some_and(due) {
            self.apply(now);
        }
        if self.retry_at.is_some_and(due) {
            self.retry(now);
            if self.apply_at.is_some_and(due) {
                self.apply(now);
            }
        }
        // While writing fails, settling is part of the next try.
        if self.failed.is_none()
            && self.unsettled.is_some_and(|unsettled| due(unsettled.due()))
            && let Err(error) = self.settle(now)
        {
            self.fail(&error, now);
        }
        if self.expire_at.is_some_and(due) {
            self.expire(now);
        }
        let mut purged = false;
        let store = &mut self.store;
        let mut failure = None;
        // One step a turn, of all that are due: calls are answered between.
        let mut stepped = false;
        self.purges.retain_mut(|(token, at)| {
            if !due(*at) || stepped {
                return true;
            }
            stepped = true;
            match store
                .as_mut()
                .map(|store| store.purge(*token, wall_clock_ms()))
            {
                Some(Ok(more)) => {
                    purged = true;
                    more
                }
                Some(Err(error)) => {
                    failure = Some(error);
                    *at = now + PROBE;
                    true
                }
                None => {
                    *at = now + PROBE;
                    true
                }
            }
        });
        if purged {
            self.unsettle(now);
        }
        if let Some(error) = failure {
            self.fail(&error, now);
        }
        self.signal(now);
        self.schedule(now);
    }

    /// When something is due next.
    pub fn due(&self) -> Option<Instant> {
        let signal = self
            .unsaid
            .then(|| self.signalled.map(|at| at + SIGNAL_EVERY))
            .flatten();
        [
            self.apply_at,
            self.retry_at,
            self.unsettled
                .filter(|_| self.failed.is_none())
                .map(Unsettled::due),
            self.expire_at,
            signal,
        ]
        .into_iter()
        .flatten()
        .chain(self.purges.iter().map(|(_, at)| *at))
        .min()
    }

    /// Serves `messages` until it is told to stop.
    pub fn run(mut self, messages: &Receiver<Message>) {
        loop {
            let message = match self.due() {
                Some(due) => messages.recv_timeout(due.saturating_duration_since(Instant::now())),
                None => messages.recv().map_err(RecvTimeoutError::from),
            };
            let now = Instant::now();
            match message {
                Ok(message) => {
                    if !self.handle(message, now) {
                        return;
                    }
                }
                Err(RecvTimeoutError::Timeout) => {}
                // Nothing is left that could ask or tell.
                Err(RecvTimeoutError::Disconnected) => {
                    self.handle(Message::Stop, now);
                    return;
                }
            }
            // What waits already goes before rows are deleted for good: it can
            // be an Undo that something slow has held up. Not without an end.
            for _ in 0..WAITING_MESSAGES {
                let now = Instant::now();
                if !self.purges.iter().any(|&(_, at)| at <= now) {
                    break;
                }
                let Ok(message) = messages.try_recv() else {
                    break;
                };
                if !self.handle(message, now) {
                    return;
                }
            }
            self.tick(Instant::now());
        }
    }

    #[cfg(test)]
    pub(crate) fn store(&mut self) -> Option<&mut Store> {
        self.store.as_mut()
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;
    use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
    use std::sync::mpsc::sync_channel;
    use std::time::Duration;

    use tokio::sync::mpsc;

    use super::super::store::SETTLING_FAILS;
    use super::super::watcher::{Barrier, Heard, Held, Raw};
    use super::*;

    const SECRET: &str = "zebra-4711";

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let path = std::env::temp_dir().join(format!(
                "history-worker-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn raw(number: u32, body: &str) -> Raw {
        Raw {
            id: number,
            app_name: "app".to_string(),
            summary: "title".to_string(),
            body: body.to_string(),
            time_ms: wall_clock_ms(),
            ..Raw::default()
        }
    }

    fn notify(number: u32, body: &str) -> Heard {
        Heard::Notify(raw(number, body))
    }

    fn ms(milliseconds: u64) -> Duration {
        Duration::from_millis(milliseconds)
    }

    fn secs(seconds: u64) -> Duration {
        Duration::from_secs(seconds)
    }

    struct Bench {
        /// How often the worker was woken.
        woken: Arc<AtomicUsize>,
        waiting: Arc<Waiting>,
        status: watch::Receiver<Status>,
        errors: ErrorSink,
        worker: Worker,
        start: Instant,
        dir: TempDir,
    }

    fn bench() -> Bench {
        let dir = TempDir::new();
        let woken = Arc::new(AtomicUsize::new(0));
        let count = Arc::clone(&woken);
        let waiting = Arc::new(Waiting::new(move || {
            count.fetch_add(1, Ordering::Relaxed);
        }));
        let (sender, status) = watch::channel(Status::default());
        let errors = ErrorSink::default();
        let start = Instant::now();
        let history = dir.0.join("history");
        let senders = Senders::new(Vec::new(), Path::new("/nonexistent"));
        let worker = Worker::new(
            history,
            senders,
            Arc::clone(&waiting),
            sender,
            errors.clone(),
            start,
        );
        Bench {
            woken,
            waiting,
            status,
            errors,
            worker,
            start,
            dir,
        }
    }

    impl Bench {
        /// Events arrive at `at`, and what is due 100 ms later is done.
        fn arrive(&mut self, events: Vec<Heard>, at: Instant) {
            for event in events {
                self.waiting.push(event);
            }
            assert!(self.worker.handle(Message::Wake, at));
            self.worker.tick(at + ms(100));
        }

        /// The agent ends and starts again on the same history.
        fn restart(&mut self) {
            let waiting = Arc::new(Waiting::new(|| {}));
            let (sender, status) = watch::channel(Status::default());
            let senders = Senders::new(Vec::new(), Path::new("/nonexistent"));
            let dir = self.dir.0.join("history");
            let errors = self.errors.clone();
            self.worker = Worker::new(
                dir,
                senders,
                Arc::clone(&waiting),
                sender,
                errors,
                self.start,
            );
            self.waiting = waiting;
            self.status = status;
        }
        fn stored(&self) -> u32 {
            self.status.borrow().messages
        }

        fn ready(&self) -> bool {
            self.status.borrow().stored
        }

        fn call(&mut self, request: Request, at: Instant) -> Result<Answer, String> {
            let (answer, mut reply) = oneshot::channel();
            let call = Call {
                request,
                answer,
                fence: None,
            };
            assert!(self.worker.handle(Message::Call(call), at));
            reply.try_recv().expect("an answer")
        }

        fn wal(&self) -> u64 {
            fs::metadata(self.dir.0.join("history/history.db-wal")).map_or(0, |m| m.len())
        }
    }

    #[test]
    fn events_are_stored_after_100_ms_or_before_a_command() {
        let mut bench = bench();
        assert!(bench.ready());
        let start = bench.start;
        bench.waiting.push(notify(1, "one"));
        assert!(bench.worker.handle(Message::Wake, start));
        assert_eq!(bench.worker.due(), Some(start + ms(100)));
        bench.worker.tick(start + ms(99));
        assert_eq!(bench.stored(), 0);
        bench.worker.tick(start + ms(100));
        assert_eq!(bench.stored(), 1);

        bench.waiting.push(notify(2, "two"));
        let answer = bench.call(Request::CountNewer(Position { time_ms: 0, id: 0 }), start);
        assert!(matches!(answer, Ok(Answer::Count(2))), "{answer:?}");
        assert_eq!(bench.stored(), 2);
    }

    #[test]
    fn an_idle_worker_only_waits_for_the_next_expiry() {
        let mut bench = bench();
        assert_eq!(bench.worker.due(), None, "empty and nothing to do");
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        let mut now = start;
        // What follows a message: settling, the trailing signal.
        while let Some(due) = bench.worker.due().filter(|due| *due < start + secs(3500)) {
            now = due.max(now);
            bench.worker.tick(now);
        }
        assert!(now < start + secs(40), "{:?}", now - start);
        // In 7 days; the clock of the messages is looked at every hour, as it
        // can be set, and it runs on while the machine sleeps.
        for _ in 0..3 {
            let expiry = bench.worker.due().expect("the row expires some day");
            assert!(
                expiry > now && expiry <= now + secs(3600),
                "{:?}",
                expiry - now
            );
            now = expiry;
            bench.worker.tick(now);
            assert_eq!(bench.stored(), 1);
        }
    }

    #[test]
    fn a_row_that_is_due_is_not_waited_for_less_than_an_hour() {
        let mut bench = bench();
        let start = bench.start;
        let new = raw(1, "old");
        let time_ms = new.time_ms - 7 * 86_400_000 + 60_000;
        let old = Heard::Notify(Raw { time_ms, ..new });
        bench.arrive(vec![old], start);
        let mut now = start;
        while let Some(due) = bench.worker.due().filter(|due| *due < start + secs(3500)) {
            now = due.max(now);
            bench.worker.tick(now);
        }
        let expiry = bench.worker.due().expect("a timer");
        assert!(expiry >= start + secs(3600), "{:?}", expiry - start);
    }

    #[test]
    fn the_expiry_timer_is_set_again_after_a_failure() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        bench.worker.tick(start + secs(5));
        bench.worker.store().expect("open").refuse_writes(true);
        let at = start + secs(3700);
        bench.worker.tick(at);
        assert!(!bench.ready());
        bench.worker.store().expect("open").refuse_writes(false);
        let at = at + secs(90);
        bench.worker.tick(at);
        assert!(bench.ready(), "{}", bench.errors.newest());
        let next = bench.worker.expire_at.expect("a timer");
        assert!(next <= at + secs(3600), "{:?}", next - at);
    }

    #[test]
    fn the_wal_is_emptied_2_s_after_the_last_deletion_and_at_most_30_s_after_the_first() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one"), notify(2, "two")], start);
        bench.worker.tick(start + secs(3));
        assert_eq!(bench.wal(), 0, "settled after the messages");
        bench.arrive(vec![Heard::Closed(1)], start + secs(10));
        bench.worker.tick(start + secs(10) + ms(1999));
        assert!(bench.wal() > 0);
        bench.worker.tick(start + secs(10) + ms(2100));
        assert_eq!(bench.wal(), 0);

        // A deletion every 1.5 s: never 2 s without one.
        for step in 0..21 {
            let at = start + secs(20) + ms(1500 * step);
            bench.arrive(vec![notify(3, "three"), Heard::Closed(3)], at);
            bench.worker.tick(at + ms(100));
            if at < start + secs(49) {
                assert!(bench.wal() > 0, "step {step}");
            }
        }
        bench.worker.tick(start + secs(20) + secs(30) + ms(200));
        assert_eq!(bench.wal(), 0);
    }

    #[test]
    fn a_failed_write_is_reported_and_recovers() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        bench.worker.tick(start + secs(5));
        assert!(bench.ready());
        bench.worker.store().expect("open").hold_size(true);

        let big = SECRET.repeat(400);
        let batch = || {
            (10..20)
                .map(|number| notify(number, &big))
                .collect::<Vec<_>>()
        };
        let failed = start + secs(10);
        bench.arrive(batch(), failed);
        assert!(!bench.ready());
        assert_eq!(bench.stored(), 1);
        let error = bench.errors.newest();
        assert!(error.contains("full"), "{error}");
        assert!(!error.contains(SECRET), "{error}");
        // What waits is not tried again and again with nothing new.
        let due = bench.worker.due().expect("a probe");
        assert!(due >= failed + secs(60), "{:?}", due - failed);

        // Still so a minute later while the limit stands.
        bench.worker.tick(failed + secs(61));
        assert!(!bench.ready());
        // Also with nothing waiting: a probe fails too.
        bench.waiting.take();
        assert!(bench.waiting.is_empty());
        for minute in 2..5 {
            bench.worker.tick(failed + secs(61 * minute));
            assert!(!bench.ready(), "minute {minute}");
        }
        let probed = failed + secs(61 * 4);
        assert!(
            bench
                .worker
                .due()
                .is_some_and(|due| due <= probed + secs(60))
        );

        // Lifted: the next probe says so.
        bench.worker.store().expect("open").hold_size(false);
        bench.worker.tick(probed + secs(61));
        assert!(bench.ready());
        assert_eq!(bench.errors.newest(), "");

        // And the next event, long before the next probe. Nothing is lost.
        bench.worker.store().expect("open").hold_size(true);
        let again = probed + secs(100);
        bench.arrive(batch(), again);
        assert!(!bench.ready());
        bench.worker.store().expect("open").hold_size(false);
        bench.arrive(vec![notify(2, "after")], again + secs(2));
        assert!(bench.ready());
        assert_eq!(bench.stored(), 12);
    }

    #[test]
    fn a_damaged_database_is_set_aside_while_running() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(
            (1..100).map(|n| notify(n, &"y".repeat(500))).collect(),
            start,
        );
        bench.worker.tick(start + secs(5));
        // What a Center that stays open holds of it.
        let old = heard_ids(&mut bench, start + secs(5));
        // Everything but the header of the file is torn while it is open.
        let database = bench.dir.0.join("history/history.db");
        tear(&database);
        bench.worker.store().expect("open").forget_cache();
        bench.arrive(vec![notify(200, "new")], start + secs(10));
        let broken = bench.dir.0.join("history/history.db.broken");
        bench.worker.tick(start + secs(80));
        assert!(broken.exists(), "{}", bench.errors.newest());
        assert!(bench.ready(), "{}", bench.errors.newest());
        assert_eq!(bench.stored(), 1, "the message that found it");
        // Its cards are still there to be clicked away.
        for &id in &old {
            let at = start + secs(81);
            let answer = bench.call(Request::Delete(id), at);
            assert!(matches!(answer, Ok(Answer::Done)), "{answer:?}");
        }
        assert_eq!(bench.stored(), 1, "another message under an old id");
    }

    /// The ids of the newest messages of the one app of these tests.
    fn heard_ids(bench: &mut Bench, at: Instant) -> Vec<i64> {
        let page = newest(bench, at);
        page.iter().map(|m| m["id"].as_i64().unwrap()).collect()
    }

    fn newest(bench: &mut Bench, at: Instant) -> Vec<serde_json::Value> {
        let request = Request::Page {
            app: "app\n".to_string(),
            at: Position { time_ms: 0, id: 0 },
            newer: false,
            inclusive: false,
            limit: 150,
        };
        let Ok(Answer::Json(json)) = bench.call(request, at) else {
            panic!("a page");
        };
        let page: serde_json::Value = serde_json::from_str(&json).unwrap();
        page["messages"].as_array().unwrap().clone()
    }

    #[test]
    fn a_database_that_follows_a_damaged_one_knows_plasmas_owner() {
        let owner = || Heard::Owner {
            bus_id: "bus".to_string(),
            name: ":1.5".to_string(),
        };
        let mut bench = bench();
        let start = bench.start;
        let mut heard = vec![owner()];
        heard.extend((1..100).map(|n| notify(n, &"y".repeat(500))));
        bench.arrive(heard, start);
        bench.worker.tick(start + secs(5));
        tear(&bench.dir.0.join("history/history.db"));
        bench.worker.store().expect("open").forget_cache();
        bench.arrive(vec![notify(200, "new")], start + secs(10));
        bench.worker.tick(start + secs(80));
        assert!(bench.ready(), "{}", bench.errors.newest());

        // Only the agent starts again, and Plasma is the one it was.
        bench.restart();
        bench.arrive(vec![owner()], start + secs(90));
        assert_eq!(missing(&mut bench, &[200], start + secs(91)), "[]");
        assert_eq!(
            added(&mut bench, vec![held(200, "new")], start + secs(91)),
            0
        );
        assert_eq!(bench.stored(), 1);
        assert_eq!(numbers(&mut bench, start + secs(91)), [200]);
    }

    /// Plasma's numbers of the newest messages of the one app of these tests.
    fn numbers(bench: &mut Bench, at: Instant) -> Vec<i64> {
        let page = newest(bench, at);
        page.iter()
            .map(|m| m["plasmaId"].as_i64().unwrap())
            .collect()
    }

    #[test]
    fn what_was_dropped_is_said_until_all_fits_again() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive((1..=5003).map(|n| notify(n, SECRET)).collect(), start);
        assert_eq!(bench.stored(), 5000);
        let error = bench.errors.newest();
        assert!(error.contains("3 ") && error.contains("dropped"), "{error}");
        assert!(!error.contains(SECRET), "{error}");
        assert!(bench.ready());
        bench.arrive(vec![notify(6000, "one")], start + secs(1));
        assert_eq!(bench.errors.newest(), "");
    }

    #[test]
    fn what_is_due_is_gone_when_asked_for_however_the_timer_stands() {
        // The timer stands still while the machine sleeps; the clock of the
        // messages does not.
        let mut bench = bench();
        let start = bench.start;
        // Time enough to be stored before it is due, also on a busy machine.
        let (old, wait) = due_in(1, secs(3));
        bench.arrive(vec![old], start);
        assert_eq!(bench.stored(), 1);
        wait();
        let answer = bench.call(Request::Groups(10), start + secs(1));
        assert!(
            matches!(&answer, Ok(Answer::Json(json)) if json.contains(r#""messages":0"#)),
            "{answer:?}"
        );
        assert_eq!(bench.stored(), 0);
    }

    /// A message that the default retention of 7 days removes in `left`, and
    /// the wait until then.
    fn due_in(number: u32, left: Duration) -> (Heard, impl FnOnce()) {
        let new = raw(number, "old");
        let left_ms = i64::try_from(left.as_millis()).unwrap();
        let due = new.time_ms + left_ms;
        let time_ms = due - 7 * 86_400_000;
        let wait = move || {
            while wall_clock_ms() <= due {
                std::thread::sleep(ms(50));
            }
        };
        (Heard::Notify(Raw { time_ms, ..new }), wait)
    }

    /// What the store itself says it shows.
    fn shown(bench: &mut Bench, at: Instant) -> u32 {
        match bench.call(Request::CountNewer(Position { time_ms: 0, id: 0 }), at) {
            Ok(Answer::Count(count)) => count,
            answer => panic!("{answer:?}"),
        }
    }

    #[test]
    fn what_comes_back_too_old_is_not_counted() {
        let mut bench = bench();
        let start = bench.start;
        let (old, wait) = due_in(1, secs(3));
        bench.arrive(vec![old], start);
        let Ok(Answer::Token(token)) = bench.call(Request::Hide(None), start) else {
            panic!("a token");
        };
        wait();
        let answer = bench.call(Request::Undo(token), start + secs(1));
        assert!(matches!(answer, Ok(Answer::Undone(true))), "{answer:?}");
        assert_eq!(bench.stored(), 0, "Messages");
        assert_eq!(shown(&mut bench, start + secs(1)), 0);
    }

    #[test]
    fn deleting_nothing_expires_nothing_unnoticed() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "new")], start);
        // Older than the one the timer is set for.
        let (old, wait) = due_in(2, secs(3));
        bench.arrive(vec![old], start);
        assert_eq!(bench.stored(), 2);
        wait();
        let answer = bench.call(Request::Delete(999), start + secs(1));
        assert!(matches!(answer, Ok(Answer::Done)), "{answer:?}");
        let counted = bench.stored();
        assert_eq!(shown(&mut bench, start + secs(1)), counted);
    }

    #[test]
    fn a_change_is_answered_when_the_timer_cannot_be_set() {
        for delete in [true, false] {
            let mut bench = bench();
            let start = bench.start;
            bench.arrive(vec![notify(1, "one")], start);
            let request = if delete {
                Request::Delete(heard_ids(&mut bench, start)[0])
            } else {
                Request::SetRetentionDays(3)
            };
            let name = format!("{request:?}");
            // Nothing can be said about a link to itself.
            let copy = bench.dir.0.join("history/history.db.broken");
            std::os::unix::fs::symlink(&copy, &copy).unwrap();

            let answer = bench.call(request, start + secs(1));
            assert!(matches!(answer, Ok(Answer::Done)), "{name}: {answer:?}");
            assert!(!bench.ready(), "{name}");
            let error = bench.errors.newest();
            assert!(error.contains("damaged copy"), "{name}: {error}");
        }
    }

    /// The caller can give up while the rows are being hidden: then nobody has
    /// the token, and nobody was told that anything happened.
    #[test]
    fn what_was_cleared_for_a_caller_that_is_gone_comes_back() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one"), notify(2, "two")], start);
        let answer = bench.worker.answer(Request::Hide(None), start + secs(1));
        assert!(matches!(answer, Ok(Answer::Token(1..))), "{answer:?}");
        assert_eq!(bench.stored(), 0);
        let (sender, reply) = oneshot::channel();
        drop(reply);
        bench.worker.send(sender, answer, start + secs(5));
        assert_eq!(bench.stored(), 2);
        // Nothing deletes them later.
        bench.worker.tick(start + secs(20));
        assert_eq!(shown(&mut bench, start + secs(20)), 2);
    }

    /// Whether the files of the history hold `SECRET`.
    fn holds_secret(bench: &Bench) -> bool {
        ["history.db", "history.db-wal"].iter().any(|file| {
            fs::read(bench.dir.0.join("history").join(file)).is_ok_and(|bytes| {
                bytes
                    .windows(SECRET.len())
                    .any(|part| part == SECRET.as_bytes())
            })
        })
    }

    #[test]
    fn a_hidden_message_that_its_app_closes_leaves_the_files() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(3, SECRET)], start);
        bench.worker.tick(start + secs(3));
        assert!(holds_secret(&bench));
        let Ok(Answer::Token(token)) = bench.call(Request::Hide(None), start + secs(10)) else {
            panic!("a token");
        };
        bench.worker.tick(start + secs(13));
        // No shown row changes, and nothing is left to undo.
        bench.arrive(vec![Heard::Closed(3)], start + secs(14));
        let answer = bench.call(Request::Undo(token), start + secs(15));
        assert!(matches!(answer, Ok(Answer::Undone(false))), "{answer:?}");
        bench.worker.tick(start + secs(20));
        assert!(!holds_secret(&bench));
    }

    #[test]
    fn a_database_that_cannot_be_settled_is_reported() {
        let mut bench = bench();
        let start = bench.start;
        // Long enough that deleting it leaves free pages to give back.
        let long = SECRET.repeat(1000);
        bench.arrive(vec![notify(1, &long), notify(2, "two")], start);
        bench.worker.tick(start + secs(3));
        bench.arrive(vec![Heard::Closed(1)], start + secs(10));
        bench.worker.store().expect("open").refuse_writes(true);
        bench.worker.tick(start + secs(13));
        assert!(!bench.ready());
        let error = bench.errors.newest();
        assert!(error.contains("settling"), "{error}");
        // Not again before the next try of the store.
        let due = bench.worker.due().expect("a try");
        assert!(due >= start + secs(13 + 60), "{:?}", due - start);
    }

    /// Clears all, for a caller that will be gone when the answer comes.
    fn clear_for_nobody(bench: &mut Bench, at: Instant) -> Result<Answer, String> {
        let answer = bench.worker.answer(Request::Hide(None), at);
        assert!(matches!(answer, Ok(Answer::Token(1..))), "{answer:?}");
        answer
    }

    fn send_to_nobody(bench: &mut Bench, answer: Result<Answer, String>, at: Instant) {
        let (sender, reply) = oneshot::channel();
        drop(reply);
        bench.worker.send(sender, answer, at);
    }

    #[test]
    fn what_was_cleared_for_nobody_comes_back_when_the_timer_fails_with_it() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one"), notify(2, "two")], start);
        // Nothing can be said about a link to itself: the timer fails.
        let copy = bench.dir.0.join("history/history.db.broken");
        std::os::unix::fs::symlink(&copy, &copy).unwrap();
        let answer = clear_for_nobody(&mut bench, start + secs(1));
        assert!(!bench.ready());
        send_to_nobody(&mut bench, answer, start + secs(5));
        assert_eq!(bench.stored(), 2);
        // Past the next try of the store, and the time to delete them.
        fs::remove_file(&copy).unwrap();
        bench.worker.tick(start + secs(90));
        assert!(bench.ready());
        bench.worker.tick(start + secs(200));
        assert_eq!(shown(&mut bench, start + secs(200)), 2);
    }

    #[test]
    fn what_cannot_be_brought_back_waits_for_the_store_and_is_not_deleted() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one"), notify(2, "two")], start);
        let answer = clear_for_nobody(&mut bench, start + secs(1));
        bench.worker.store().expect("open").refuse_writes(true);
        send_to_nobody(&mut bench, answer, start + secs(5));
        assert!(!bench.ready());
        // Past the time to delete them.
        bench.worker.tick(start + secs(10));
        bench.worker.store().expect("open").refuse_writes(false);
        bench.worker.tick(start + secs(90));
        assert!(bench.ready());
        assert_eq!(bench.stored(), 2);
        bench.worker.tick(start + secs(200));
        assert_eq!(shown(&mut bench, start + secs(200)), 2);
    }

    /// Two messages, cleared a second after the start: the token of the clear.
    fn two_cleared(bench: &mut Bench) -> i64 {
        let start = bench.start;
        bench.arrive(vec![notify(1, "one"), notify(2, "two")], start);
        let Ok(Answer::Token(token)) = bench.call(Request::Hide(None), start + secs(1)) else {
            panic!("a token");
        };
        token
    }

    /// Writing works again, and all that was due has been done.
    fn restored(bench: &mut Bench) -> u32 {
        let start = bench.start;
        bench.worker.store().expect("open").refuse_writes(false);
        bench.worker.tick(start + secs(90));
        assert!(bench.ready(), "{}", bench.errors.newest());
        bench.worker.tick(start + secs(200));
        shown(bench, start + secs(200))
    }

    #[test]
    fn an_undo_that_cannot_be_written_is_done_later() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        bench.worker.store().expect("open").refuse_writes(true);
        let answer = bench.call(Request::Undo(token), start + secs(2));
        assert!(answer.is_err(), "{answer:?}");
        assert!(!bench.ready());
        // Past the time to delete them.
        bench.worker.tick(start + secs(10));
        assert_eq!(restored(&mut bench), 2);
    }

    #[test]
    fn an_undo_while_writing_fails_is_done_later() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        bench.worker.store().expect("open").refuse_writes(true);
        bench.arrive(vec![notify(3, "three")], start + secs(2));
        assert!(!bench.ready());
        let answer = bench.call(Request::Undo(token), start + secs(3));
        assert_eq!(answer.unwrap_err(), NOT_READY);
        bench.worker.tick(start + secs(10));
        // The two, and the one that waited.
        assert_eq!(restored(&mut bench), 3);
    }

    /// SQLite can call a database damaged that opens well again.
    #[test]
    fn an_undo_that_waits_is_done_when_the_database_is_opened_again() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        bench.worker.store().expect("open").refuse_writes(true);
        let answer = bench.call(Request::Undo(token), start + secs(2));
        assert!(answer.is_err(), "{answer:?}");
        bench.worker.store = None;
        bench.worker.tick(start + secs(90));
        assert!(bench.ready(), "{}", bench.errors.newest());
        bench.worker.tick(start + secs(200));
        assert_eq!(shown(&mut bench, start + secs(200)), 2);
    }

    #[test]
    fn an_undo_that_waits_is_done_before_the_agent_ends() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        bench.worker.store().expect("open").refuse_writes(true);
        let answer = bench.call(Request::Undo(token), start + secs(2));
        assert!(answer.is_err(), "{answer:?}");
        bench.worker.store().expect("open").refuse_writes(false);
        assert!(!bench.worker.handle(Message::Stop, start + secs(3)));
        bench.restart();
        assert_eq!(shown(&mut bench, start + secs(4)), 2);
    }

    /// Pressed in the 5 s of the Center, and held up behind something slow.
    #[test]
    fn an_undo_may_be_held_up_for_a_while() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        // 5 s and 2.5 s after the clear.
        let late = start + Duration::from_millis(8500);
        bench.worker.tick(late);
        let answer = bench.call(Request::Undo(token), late);
        assert!(matches!(answer, Ok(Answer::Undone(true))), "{answer:?}");
        assert_eq!(shown(&mut bench, late), 2);
    }

    /// Something slow has held up the worker past the time to delete: the Undo
    /// that waits, behind another call, was pressed in time.
    #[test]
    fn an_undo_that_waits_goes_before_the_purge() {
        let mut bench = bench();
        let token = two_cleared(&mut bench);
        for (_, at) in &mut bench.worker.purges {
            *at = Instant::now();
        }
        let (sender, messages) = sync_channel(8);
        let mut replies = Vec::new();
        for request in [Request::Groups(1), Request::Undo(token)] {
            let (answer, reply) = oneshot::channel();
            let fence = None;
            let call = Call {
                request,
                answer,
                fence,
            };
            sender.try_send(Message::Call(call)).expect("room");
            replies.push(reply);
        }
        drop(sender);
        bench.worker.run(&messages);
        let answer = replies.pop().expect("two").try_recv().expect("answered");
        assert!(matches!(answer, Ok(Answer::Undone(true))), "{answer:?}");
    }

    /// The caller was told that it failed; what it asked for takes nothing away.
    #[test]
    fn an_undo_is_done_when_its_caller_has_given_up() {
        let mut bench = bench();
        let start = bench.start;
        let token = two_cleared(&mut bench);
        let (answer, reply) = oneshot::channel();
        drop(reply);
        let call = Call {
            request: Request::Undo(token),
            answer,
            fence: None,
        };
        assert!(bench.worker.handle(Message::Call(call), start + secs(2)));
        bench.worker.tick(start + secs(20));
        assert_eq!(shown(&mut bench, start + secs(20)), 2);
    }

    /// Rows of the database that wait to be deleted.
    fn hidden(bench: &Bench) -> u32 {
        let database = bench.dir.0.join("history/history.db");
        let reader = rusqlite::Connection::open(database).unwrap();
        let sql = "SELECT COUNT(*) FROM messages WHERE hidden != 0";
        reader.query_row(sql, [], |row| row.get(0)).unwrap()
    }

    /// 120 messages, cleared a second after the start, and the time to delete
    /// them has come: the token and that time.
    fn about_to_purge(bench: &mut Bench) -> (i64, Instant) {
        let start = bench.start;
        bench.arrive((1..=120).map(|n| notify(n, "text")).collect(), start);
        let Ok(Answer::Token(token)) = bench.call(Request::Hide(None), start + secs(1)) else {
            panic!("a token");
        };
        (token, start + secs(10))
    }

    #[test]
    fn a_purge_deletes_50_rows_a_turn_and_calls_are_answered_between() {
        let mut bench = bench();
        let (_, at) = about_to_purge(&mut bench);
        for left in [70, 20, 0] {
            bench.worker.tick(at);
            assert_eq!(hidden(&bench), left);
            assert_eq!(shown(&mut bench, at), 0);
            // At once again, while there is more.
            let at_once = bench.worker.due().is_some_and(|due| due <= at);
            assert_eq!(at_once, left > 0, "{left}");
        }
        // All of them are remembered.
        let numbers: Vec<u32> = (1..=50).collect();
        assert_eq!(missing(&mut bench, &numbers, at), "[]");
    }

    #[test]
    fn two_purges_that_are_due_share_the_turn() {
        let mut bench = bench();
        let start = bench.start;
        let heard = (1..=120).map(|n| {
            Heard::Notify(Raw {
                app_name: format!("app{}", n % 2),
                ..raw(n, "text")
            })
        });
        bench.arrive(heard.collect(), start);
        for app in ["app0", "app1"] {
            let request = Request::Hide(Some(format!("{app}\n")));
            let answer = bench.call(request, start + secs(1));
            assert!(matches!(answer, Ok(Answer::Token(1..))), "{answer:?}");
        }
        let mut left = 120;
        while left > 0 {
            bench.worker.tick(start + secs(10));
            let now = hidden(&bench);
            assert!(now < left && left - now <= 50, "{left} {now}");
            left = now;
        }
    }

    /// Half of the messages must not come back.
    #[test]
    fn an_undo_after_the_purge_began_brings_nothing_back() {
        for failing in [false, true] {
            let mut bench = bench();
            let (token, at) = about_to_purge(&mut bench);
            bench.worker.tick(at);
            assert_eq!(hidden(&bench), 70);
            bench.worker.store().expect("open").refuse_writes(failing);
            let answer = bench.call(Request::Undo(token), at);
            if failing {
                assert!(
                    matches!(answer, Ok(Answer::Undone(false)) | Err(_)),
                    "{answer:?}"
                );
            } else {
                assert!(matches!(answer, Ok(Answer::Undone(false))), "{answer:?}");
            }
            bench.worker.store().expect("open").refuse_writes(false);
            // The purge goes on.
            for minute in 1..5 {
                bench.worker.tick(at + secs(61 * minute));
                bench.worker.tick(at + secs(61 * minute));
            }
            assert_eq!(hidden(&bench), 0, "{failing}");
            assert_eq!(shown(&mut bench, at + secs(300)), 0, "{failing}");
        }
    }

    #[test]
    fn what_a_start_finds_hidden_is_deleted_50_rows_a_turn() {
        // Ended within the time of Undo, and in the middle of a purge.
        for begun in [false, true] {
            let mut bench = bench();
            let (token, at) = about_to_purge(&mut bench);
            if begun {
                bench.worker.tick(at);
            }
            assert!(!bench.worker.handle(Message::Stop, at));
            bench.restart();
            let start = bench.start;
            let mut left = if begun { 70 } else { 120 };
            assert_eq!(hidden(&bench), left, "nothing at once");
            assert_eq!(shown(&mut bench, start), 0);
            // Nobody has the token any more: nothing comes back.
            let answer = bench.call(Request::Undo(token), start);
            assert!(matches!(answer, Ok(Answer::Undone(false))), "{answer:?}");
            // Those still there are remembered as closed.
            let numbers: Vec<u32> = (71..=120).collect();
            assert_eq!(missing(&mut bench, &numbers, start), "[]");
            while left > 0 {
                bench.worker.tick(start);
                left = left.saturating_sub(50);
                assert_eq!(hidden(&bench), left, "{begun}");
            }
        }
    }

    /// How long the worker is busy with each way of deleting many messages at
    /// once. `TMPDIR` says on which file system.
    #[test]
    #[ignore = "measurement; run in release mode with --ignored --nocapture"]
    fn measure_mass_deletions() {
        fn timed<T>(what: &str, run: impl FnOnce() -> T) -> T {
            let start = Instant::now();
            let done = run();
            println!("{what}: {:.1} ms", start.elapsed().as_secs_f64() * 1000.0);
            done
        }
        /// 5,000 messages of 500 characters, `age` old and settled.
        fn full(age_ms: i64) -> Bench {
            let mut bench = bench();
            let start = bench.start;
            let body = "x".repeat(500);
            let heard = (1..=5000).map(|n| {
                let new = raw(n, &body);
                let time_ms = new.time_ms - age_ms + i64::from(n);
                Heard::Notify(Raw { time_ms, ..new })
            });
            bench.arrive(heard.collect(), start);
            bench.worker.tick(start + secs(5));
            assert_eq!(bench.stored(), 5000);
            bench
        }
        let settle = |bench: &mut Bench| {
            let at = bench.start + secs(20);
            timed("  settling after it", || bench.worker.tick(at));
            assert_eq!(bench.wal(), 0);
        };
        let database = |bench: &Bench| {
            let size = fs::metadata(bench.dir.0.join("history/history.db"));
            println!("  database: {} KiB", size.unwrap().len() / 1024);
        };

        let mut bench = full(0);
        database(&bench);
        let start = bench.start;
        let hidden = bench.call(Request::Hide(None), start + secs(6));
        assert!(matches!(hidden, Ok(Answer::Token(1..))));
        timed("start with 5,000 hidden rows", || bench.restart());
        assert_eq!(bench.stored(), 0);

        let mut bench = full(2 * 86_400_000);
        let start = bench.start;
        let answer = timed("fewer days, all 5,000 go", || {
            bench.call(Request::SetRetentionDays(1), start + secs(6))
        });
        assert!(answer.is_ok() && bench.stored() == 0);
        settle(&mut bench);

        let mut bench = full(0);
        let start = bench.start;
        let answer = timed("0 days", || {
            bench.call(Request::SetRetentionDays(0), start + secs(6))
        });
        assert!(answer.is_ok() && bench.stored() == 0);
        settle(&mut bench);

        let mut bench = full(0);
        let start = bench.start;
        let hidden = bench.call(Request::Hide(None), start + secs(6));
        assert!(matches!(hidden, Ok(Answer::Token(1..))));
        let (mut longest, mut turns, mut first) = (Duration::ZERO, 0, Duration::ZERO);
        let at = start + secs(14);
        // Settling of the hide, apart.
        bench.worker.settle(at).expect("settled");
        let all = Instant::now();
        while !bench.worker.purges.is_empty() {
            let turn = Instant::now();
            bench.worker.tick(at);
            longest = longest.max(turn.elapsed());
            if turns == 0 {
                first = turn.elapsed();
            }
            turns += 1;
        }
        println!(
            "purge of 5,000: {turns} turns, first {first:?}, longest {longest:?}, all {:?}",
            all.elapsed()
        );
        settle(&mut bench);
    }

    #[test]
    fn settling_that_keeps_failing_is_tried_once_a_minute_with_one_error() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, SECRET), notify(2, "two")], start);
        bench.worker.tick(start + secs(3));
        bench.arrive(vec![Heard::Closed(1)], start + secs(10));
        SETTLING_FAILS.set(true);
        let failed = start + secs(13);
        bench.worker.tick(failed);
        assert!(!bench.ready());
        let error = bench.errors.newest();
        assert!(error.contains("settling"), "{error}");
        // What five minutes bring.
        let mut tries = Vec::new();
        while let Some(due) = bench.worker.due().filter(|due| *due <= failed + secs(300)) {
            bench.worker.tick(due);
            tries.push((due - failed).as_secs());
            assert!(!bench.ready(), "{tries:?}");
            assert_eq!(bench.errors.newest(), error, "{tries:?}");
            assert!(tries.len() <= 5, "{tries:?}");
        }
        assert_eq!(tries, [60, 120, 180, 240, 300]);

        SETTLING_FAILS.set(false);
        bench.worker.tick(failed + secs(360));
        assert!(bench.ready());
        assert_eq!(bench.errors.newest(), "");
        assert_eq!(bench.wal(), 0);
        assert!(!holds_secret(&bench));
    }

    #[test]
    fn a_batch_that_was_rolled_back_leaves_nothing_to_settle() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        bench.worker.tick(start + secs(3));
        bench.worker.store().expect("open").hold_size(true);
        let big = SECRET.repeat(400);
        // The first one is written before the disk is full.
        let mut batch = vec![notify(2, "small")];
        batch.extend((10..20).map(|number| notify(number, &big)));
        bench.arrive(batch, start + secs(10));
        assert!(!bench.ready());
        assert!(bench.worker.unsettled.is_none());
        let due = bench.worker.due().expect("a probe");
        assert!(due >= start + secs(70), "{:?}", due - start);
    }

    #[test]
    fn a_start_whose_settling_failed_empties_the_wal_after_the_recovery() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        assert!(bench.wal() > 0);
        SETTLING_FAILS.set(true);
        let (mut second, status) = another_worker(&bench, ErrorSink::default());
        assert!(!status.borrow().stored);
        SETTLING_FAILS.set(false);
        while let Some(due) = second.due().filter(|due| *due < start + secs(3500)) {
            second.tick(due);
        }
        assert!(status.borrow().stored);
        assert_eq!(bench.wal(), 0);
    }

    /// A worker that opens the history of `bench` beside it.
    fn another_worker(bench: &Bench, errors: ErrorSink) -> (Worker, watch::Receiver<Status>) {
        let (sender, status) = watch::channel(Status::default());
        let dir = bench.dir.0.join("history");
        let waiting = Arc::new(Waiting::new(|| {}));
        let senders = Senders::new(Vec::new(), Path::new("/nonexistent"));
        let worker = Worker::new(dir, senders, waiting, sender, errors, bench.start);
        (worker, status)
    }

    fn held(number: u32, body: &str) -> Held {
        let raw = raw(number, body);
        Held {
            created_ms: raw.time_ms,
            raw,
        }
    }

    fn added(bench: &mut Bench, messages: Vec<Held>, at: Instant) -> u32 {
        match bench.call(Request::Add(messages), at) {
            Ok(Answer::Count(count)) => count,
            other => panic!("{other:?}"),
        }
    }

    fn missing(bench: &mut Bench, numbers: &[u32], at: Instant) -> String {
        let held = numbers
            .iter()
            .map(|number| (*number, wall_clock_ms() - 1000))
            .collect();
        match bench.call(Request::Missing(held), at) {
            Ok(Answer::Json(json)) => json,
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn what_was_missed_is_added_counted_told_and_settled() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(2, "heard")], start);
        bench.worker.tick(start + secs(5));
        let told = bench.status.borrow().changed;
        assert_eq!(missing(&mut bench, &[1, 2, 3], start + secs(10)), "[1,3]");
        let messages = vec![held(1, SECRET), held(2, "heard"), held(3, "three")];
        assert_eq!(added(&mut bench, messages, start + secs(10)), 2);
        assert_eq!(bench.stored(), 3);
        assert_eq!(bench.status.borrow().changed, told + 1);
        assert!(bench.worker.due().expect("settling") <= start + secs(12));
        bench.worker.tick(start + secs(12));
        assert_eq!(bench.wal(), 0);
        assert_eq!(missing(&mut bench, &[1, 2, 3], start + secs(13)), "[]");
    }

    #[test]
    fn what_waits_to_be_stored_is_not_missing_nor_added_again() {
        let mut bench = bench();
        let start = bench.start;
        // Heard, and not stored yet.
        bench.waiting.push(notify(1, "one"));
        assert_eq!(missing(&mut bench, &[1], start), "[]");
        bench.waiting.push(notify(2, "two"));
        assert_eq!(added(&mut bench, vec![held(2, "two")], start), 0);
        assert_eq!(bench.stored(), 2);
    }

    #[test]
    fn what_was_closed_a_moment_ago_is_not_stored_again() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        // One that is stored, and one that the history missed.
        bench.waiting.push(Heard::Closed(1));
        bench.waiting.push(Heard::Closed(2));
        assert_eq!(missing(&mut bench, &[1, 2, 3], start + secs(1)), "[3]");
        let messages = vec![held(1, "one"), held(2, "two"), held(3, "three")];
        assert_eq!(added(&mut bench, messages, start + secs(1)), 1);
        assert_eq!(bench.stored(), 1);
    }

    #[test]
    fn a_new_message_takes_its_number_off_the_closed_ones() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![Heard::Closed(1), notify(1, "new")], start);
        // Plasma holds a newer version of it.
        let held = vec![(1, wall_clock_ms() + 30_000)];
        let answer = bench.call(Request::Missing(held), start + secs(1));
        assert!(
            matches!(&answer, Ok(Answer::Json(json)) if json == "[1]"),
            "{answer:?}"
        );
    }

    #[test]
    fn an_app_that_is_kept_out_is_not_added() {
        let mut bench = bench();
        let start = bench.start;
        let rc = "[Services][loud]\nShowInHistory=false\n";
        fs::write(bench.dir.0.join("plasmanotifyrc"), rc).unwrap();
        bench.worker.senders = Senders::new(Vec::new(), &bench.dir.0);
        let mut loud = held(1, "one");
        loud.raw.notify_rc = "loud".to_string();
        assert_eq!(added(&mut bench, vec![loud, held(2, "two")], start), 1);
        assert_eq!(bench.stored(), 1);
    }

    #[test]
    fn with_the_history_off_nothing_is_missing_or_added() {
        let mut bench = bench();
        let start = bench.start;
        bench
            .call(Request::SetRetentionDays(0), start)
            .expect("days");
        assert_eq!(missing(&mut bench, &[1], start), "[]");
        assert_eq!(added(&mut bench, vec![held(1, "one")], start), 0);
        assert_eq!(bench.stored(), 0);
    }

    #[test]
    fn an_add_that_cannot_be_written_is_reported() {
        let mut bench = bench();
        let start = bench.start;
        bench.worker.store().expect("open").refuse_writes(true);
        let answer = bench.call(Request::Add(vec![held(1, SECRET)]), start);
        let error = answer.unwrap_err();
        assert!(error.contains("adding"), "{error}");
        assert!(!bench.ready());
        assert!(!bench.errors.newest().contains(SECRET));
    }

    #[test]
    fn a_step_with_the_cleaning_of_its_texts_is_short() {
        let mut bench = bench();
        let start = bench.start;
        // 4,096 characters of markup.
        let body = "a <b>line</b> of &amp; text <x>and</x> more  ".repeat(100);
        let body: String = body.chars().take(4096).collect();
        let mut number = 0;
        let mut fastest = Duration::MAX;
        for step in 0..5 {
            let messages = (0..50)
                .map(|_| {
                    number += 1;
                    held(number, &body)
                })
                .collect();
            let asked = Instant::now();
            assert_eq!(added(&mut bench, messages, start + secs(step)), 50);
            fastest = fastest.min(asked.elapsed());
        }
        println!("a step: {fastest:?}");
        // The limit is for the program as it is built to run; without
        // optimising, the cleaning of the texts alone takes that long.
        let limit = ms(if cfg!(debug_assertions) { 100 } else { 20 });
        assert!(fastest < limit, "{fastest:?}");
    }

    #[test]
    fn a_reader_of_the_database_does_not_stop_the_start() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        // Someone looks into the file and stays there, so the WAL cannot be
        // emptied now.
        let database = bench.dir.0.join("history/history.db");
        let reader = rusqlite::Connection::open(database).unwrap();
        reader
            .execute_batch("BEGIN; SELECT COUNT(*) FROM messages;")
            .unwrap();
        let errors = ErrorSink::default();
        let (mut second, status) = another_worker(&bench, errors.clone());
        assert!(status.borrow().stored);
        assert_eq!(status.borrow().messages, 1);
        // Another reader is no failure.
        assert_eq!(errors.newest(), "");
        // Settled later, when the reader is gone.
        drop(reader);
        let due = second.due().expect("a later try");
        second.tick(due);
        assert_eq!(bench.wal(), 0);
    }

    #[test]
    fn every_new_event_after_a_failure_wakes_the_worker_again() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        bench.worker.store().expect("open").hold_size(true);
        let big = SECRET.repeat(400);
        let batch = (10..20).map(|number| notify(number, &big)).collect();
        bench.arrive(batch, start + secs(10));
        assert!(!bench.ready());
        for attempt in 1..4 {
            let before = bench.woken.load(Ordering::Relaxed);
            bench.arrive(
                vec![notify(20 + attempt, "more")],
                start + secs(10 + 2 * u64::from(attempt)),
            );
            assert!(!bench.ready());
            assert_eq!(bench.woken.load(Ordering::Relaxed), before + 1, "{attempt}");
        }
    }

    #[test]
    fn what_the_caller_gave_up_on_is_not_done() {
        let mut bench = bench();
        let start = bench.start;
        bench.arrive(vec![notify(1, "one")], start);
        for request in [Request::Hide(None), Request::SetRetentionDays(0)] {
            let (answer, reply) = oneshot::channel();
            drop(reply);
            let call = Call {
                request,
                answer,
                fence: None,
            };
            assert!(bench.worker.handle(Message::Call(call), start + secs(1)));
            assert_eq!(bench.stored(), 1);
        }
    }

    /// What the route hands on for one call, with the watcher played by the
    /// test: `heard` sees the barrier first.
    async fn routed(
        bench: &Bench,
        request: Request,
        heard: impl FnOnce(Barrier),
    ) -> (Option<Message>, oneshot::Receiver<Result<Answer, String>>) {
        let (calls, asked) = mpsc::channel(1);
        let (worker, messages) = sync_channel(1);
        let (syncs, mut synced) = mpsc::channel(1);
        let waiting = Arc::clone(&bench.waiting);
        let route = tokio::spawn(crate::history::route(asked, worker, syncs, waiting));
        let (answer, reply) = oneshot::channel();
        let call = Call {
            request,
            answer,
            fence: None,
        };
        calls.send(call).await.expect("routed");
        drop(calls);
        heard(synced.recv().await.expect("a barrier"));
        route.await.expect("route ends");
        (messages.try_recv().ok(), reply)
    }

    /// A watcher that does not answer the barrier does not stop a clear, and
    /// what is heard after it gave up is not taken along.
    #[tokio::test]
    async fn a_clear_whose_barrier_times_out_takes_what_was_heard_by_then() {
        let mut bench = bench();
        let start = bench.start;
        bench.waiting.push(notify(1, "one"));
        let mut silent = None;
        let (message, mut reply) =
            routed(&bench, Request::Hide(None), |sync| silent = Some(sync)).await;
        bench.waiting.push(notify(2, "two"));
        assert!(bench.worker.handle(message.expect("passed on"), start));
        let answer = reply.try_recv().expect("an answer");
        assert!(matches!(answer, Ok(Answer::Token(1..))), "{answer:?}");
        bench.worker.tick(start + secs(20));
        bench.worker.tick(start + secs(21));
        assert_eq!(shown(&mut bench, start + secs(21)), 1);
    }

    fn tear(database: &Path) {
        use std::os::unix::fs::FileExt;
        let file = fs::OpenOptions::new().write(true).open(database).unwrap();
        let length = file.metadata().unwrap().len();
        let mut at = 4096;
        while at < length {
            file.write_all_at(&[0xAB; 4096], at).unwrap();
            at += 4096;
        }
    }
}
