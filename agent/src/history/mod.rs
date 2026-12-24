//! The notification history: what Plasma shows, stored for the Center.
//!
//! ```text
//! Plasma ──► watcher ──► Waiting ──► worker (a thread) ──► SQLite
//!              ▲                        ▲    │
//!              └──── barrier ──── router┘    ├─► Status ──► publisher ──► signals
//!                                   ▲        ▼
//!                       methods of History1 ◄┘
//! ```
//!
//! The watcher never waits for the store, and nothing on the runtime does
//! longer than a limit: what a stuck disk holds up is the worker alone.

pub mod bus;
pub mod markup;
pub mod senders;
pub mod settings;
pub mod store;
pub mod watcher;
pub mod worker;

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::{SyncSender, TrySendError, sync_channel};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::JoinSet;
use tokio::time::{sleep, timeout, timeout_at};

pub use bus::HistoryPublisher;

use crate::supervisor::{ErrorSink, supervise};
use bus::CALLS;
use senders::Senders;
use watcher::{Barrier, Fence, Shared, Waiting};
use worker::{BUSY, Call, Message, Request, Status, Worker};

/// How long the watcher may take to hand over what the bus had for it.
const BARRIER: Duration = Duration::from_millis(500);
/// How long the worker may take at the end.
const END: Duration = Duration::from_secs(2);
/// Messages that may wait for the worker.
pub(super) const WAITING_MESSAGES: usize = 64;

/// Milliseconds since 1970, as the messages are dated.
fn wall_clock_ms() -> i64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH);
    since.map_or(0, |since| {
        i64::try_from(since.as_millis()).unwrap_or(i64::MAX)
    })
}

/// Runs the work of the thread of the store. When it ends otherwise than in
/// order, by a panic, nothing is stored from then on, and that is said.
fn guarded(status: &watch::Sender<Status>, errors: &ErrorSink, work: impl FnOnce()) {
    struct Guard<'a> {
        status: &'a watch::Sender<Status>,
        errors: &'a ErrorSink,
    }
    impl Drop for Guard<'_> {
        fn drop(&mut self) {
            if thread::panicking() {
                self.errors
                    .report("history", "the store stopped unexpectedly");
                self.status.send_modify(|status| status.stored = false);
            }
        }
    }
    let _guard = Guard { status, errors };
    work();
}

/// Where the history is and what it reads.
#[derive(Clone, Debug)]
pub struct HistoryConfig {
    /// The directory of the database.
    pub dir: PathBuf,
    /// The directory with `plasmanotifyrc`.
    pub config_dir: PathBuf,
    /// The XDG data directories, the user's first.
    pub data_dirs: Vec<PathBuf>,
}

/// The running history.
#[derive(Debug)]
pub struct History {
    tasks: JoinSet<()>,
    syncs: mpsc::Sender<Barrier>,
    worker: SyncSender<Message>,
    /// Ends when the thread of the worker does.
    done: oneshot::Receiver<()>,
}

/// A question to the watcher that is on its way.
struct Asked {
    synced: Option<oneshot::Receiver<Option<Fence>>>,
    until: tokio::time::Instant,
}

impl Asked {
    /// Returns once the watcher has handled all that the bus had for it when it
    /// was asked, with the fence it set there if `mark`. `None`: it did not in
    /// time.
    async fn heard(self) -> Option<Option<Fence>> {
        timeout_at(self.until, self.synced?).await.ok()?.ok()
    }
}

/// Asks the watcher to say when it has handled all that the bus has for it now.
async fn barrier(syncs: &mpsc::Sender<Barrier>, mark: bool) -> Asked {
    let until = tokio::time::Instant::now() + BARRIER;
    let (done, synced) = oneshot::channel();
    let sent = timeout_at(until, syncs.send(Barrier { mark, done })).await;
    let synced = matches!(sent, Ok(Ok(()))).then_some(synced);
    Asked { synced, until }
}

/// Passes the requests of the object on to the worker, in their order.
async fn route(
    mut calls: mpsc::Receiver<Call>,
    worker: SyncSender<Message>,
    syncs: mpsc::Sender<Barrier>,
    waiting: Arc<Waiting>,
) {
    let (asked, mut waits) = mpsc::channel::<(Call, Option<Asked>)>(CALLS);
    // "Clear" takes what Plasma had said when the call came and nothing heard
    // later, and what Plasma sent before a step of filling in is heard before
    // the history is compared. The watcher is asked as each call comes, not
    // only when those before it are through.
    let ask = async move {
        while let Some(call) = calls.recv().await {
            let barrier = match call.request {
                Request::Hide(_) => Some(barrier(&syncs, true).await),
                Request::Missing(_) | Request::Add(_) => Some(barrier(&syncs, false).await),
                _ => None,
            };
            if asked.send((call, barrier)).await.is_err() {
                return;
            }
        }
    };
    let pass_on = async {
        while let Some((mut call, barrier)) = waits.recv().await {
            if let Some(barrier) = barrier {
                let heard = barrier.heard().await;
                if matches!(call.request, Request::Hide(_)) {
                    // The watcher is silent: the place is this moment.
                    call.fence = Some(heard.flatten().unwrap_or_else(|| waiting.fence()));
                } else if heard.is_none() {
                    // What has not been heard would be taken for missing.
                    let _ = call.answer.send(Err(BUSY.to_string()));
                    continue;
                }
            }
            if let Err(TrySendError::Full(Message::Call(call))) =
                worker.try_send(Message::Call(call))
            {
                let _ = call.answer.send(Err(BUSY.to_string()));
            }
        }
    };
    tokio::join!(ask, pass_on);
}

/// Starts following Plasma and serving the object of `publisher`.
pub fn start(
    config: HistoryConfig,
    publisher: HistoryPublisher,
    calls: mpsc::Receiver<Call>,
) -> History {
    let (worker, messages) = sync_channel(WAITING_MESSAGES);
    let (syncs, synced) = mpsc::channel(8);
    let (finished, done) = oneshot::channel();
    let wake = worker.clone();
    // When the channel is full the worker is awake, and it looks here.
    let waiting = Arc::new(Waiting::new(move || {
        let _ = wake.try_send(Message::Wake);
    }));
    let shared = Shared {
        waiting: Arc::clone(&waiting),
        status: publisher.status.clone(),
        errors: publisher.errors.clone(),
        syncs: Arc::new(tokio::sync::Mutex::new(synced)),
    };
    // The route marks a place in what waits when the watcher does not.
    let routed = Arc::clone(&waiting);
    let status = publisher.status.clone();
    let errors = publisher.errors.clone();
    let dir = config.dir;
    let senders = Senders::new(config.data_dirs, &config.config_dir);
    let thread = thread::Builder::new()
        .name("history".to_string())
        .spawn(move || {
            guarded(&status.clone(), &errors.clone(), move || {
                let worker = Worker::new(dir, senders, waiting, status, errors, Instant::now());
                worker.run(&messages);
            });
            let _ = finished.send(());
        });
    if let Err(error) = thread {
        publisher.errors.report("history", &error.to_string());
    }

    let mut tasks = JoinSet::new();
    let errors = publisher.errors.clone();
    tasks.spawn(async move {
        let follow = move || Box::pin(watcher::follow(shared.clone())) as _;
        supervise(watcher::SOURCE, follow, errors).await;
    });
    tasks.spawn(route(calls, worker.clone(), syncs.clone(), routed));
    tasks.spawn(publisher.publish());
    History {
        tasks,
        syncs,
        worker,
        done,
    }
}

impl History {
    /// Stores what Plasma has said and ends, within a few seconds at most.
    pub async fn stop(mut self) {
        barrier(&self.syncs, false).await.heard().await;
        self.tasks.shutdown().await;
        let ended = async {
            while let Err(TrySendError::Full(_)) = self.worker.try_send(Message::Stop) {
                sleep(Duration::from_millis(10)).await;
            }
            let _ = self.done.await;
        };
        let _ = timeout(END, ended).await;
    }
}

#[cfg(test)]
mod tests {
    use super::bus::{Error, History1};
    use super::*;

    #[tokio::test]
    async fn a_full_queue_is_busy() {
        let ready = Status {
            stored: true,
            listening: true,
            ..Status::default()
        };
        let (_status, status) = watch::channel(ready);
        let (calls, asked) = mpsc::channel(1);
        // The worker does not take what waits.
        let (worker, _messages) = sync_channel(1);
        assert!(worker.try_send(Message::Wake).is_ok());
        let (syncs, _synced) = mpsc::channel(1);
        tokio::spawn(route(asked, worker, syncs, Arc::new(Waiting::new(|| {}))));
        let answer = History1::new(status, calls).list_groups(1).await;
        assert!(matches!(answer, Err(Error::Busy(_))), "{answer:?}");
    }

    #[tokio::test]
    async fn what_plasma_sent_is_heard_before_a_step_of_filling_in() {
        let (calls, asked) = mpsc::channel(1);
        let (worker, messages) = sync_channel(1);
        let (syncs, mut synced) = mpsc::channel(1);
        tokio::spawn(route(asked, worker, syncs, Arc::new(Waiting::new(|| {}))));
        for request in [Request::Missing(Vec::new()), Request::Add(Vec::new())] {
            let (answer, _reply) = oneshot::channel();
            let call = Call {
                request,
                answer,
                fence: None,
            };
            calls.send(call).await.expect("routed");
            let sync = timeout(Duration::from_secs(5), synced.recv()).await;
            let sync = sync.expect("a barrier").expect("the watcher");
            assert!(messages.try_recv().is_err(), "before the watcher had all");
            sync.done.send(None).expect("route waits");
            let passed_on = async {
                while messages.try_recv().is_err() {
                    sleep(Duration::from_millis(1)).await;
                }
            };
            timeout(Duration::from_secs(5), passed_on)
                .await
                .expect("passed on");
        }
    }

    /// "Clear" that comes while a step of filling in still waits for the watcher.
    #[tokio::test]
    async fn the_place_of_a_clear_is_marked_when_it_comes() {
        let limit = Duration::from_secs(5);
        let (calls, asked) = mpsc::channel(4);
        let (worker, messages) = sync_channel(4);
        let (syncs, mut synced) = mpsc::channel(4);
        tokio::spawn(route(asked, worker, syncs, Arc::new(Waiting::new(|| {}))));
        for request in [Request::Missing(Vec::new()), Request::Hide(None)] {
            let (answer, _reply) = oneshot::channel();
            let call = Call {
                request,
                answer,
                fence: None,
            };
            calls.send(call).await.expect("routed");
        }
        let step = timeout(limit, synced.recv()).await;
        let step = step.expect("a barrier").expect("the watcher");
        // The step is still not answered.
        let clear = timeout(BARRIER / 2, synced.recv()).await;
        let clear = clear.expect("in time").expect("the watcher");
        assert!(clear.mark && !step.mark);
        clear.done.send(None).expect("route waits");
        sleep(Duration::from_millis(20)).await;
        assert!(messages.try_recv().is_err(), "it overtook the step");
        step.done.send(None).expect("route waits");
        for clear in [false, true] {
            let passed_on = async {
                loop {
                    match messages.try_recv() {
                        Ok(message) => return message,
                        Err(_) => sleep(Duration::from_millis(1)).await,
                    }
                }
            };
            let message = timeout(limit, passed_on).await.expect("passed on");
            let Message::Call(call) = message else {
                panic!("{message:?}");
            };
            assert_eq!(matches!(call.request, Request::Hide(_)), clear);
        }
    }

    /// What is still on its way from the watcher would be added a second time.
    #[tokio::test]
    async fn a_step_of_filling_in_is_busy_when_the_watcher_does_not_answer() {
        for request in [Request::Missing(Vec::new()), Request::Add(Vec::new())] {
            // Silent, and ending with the barrier in its hands.
            for dropped in [false, true] {
                let name = format!("{request:?}, {dropped}");
                let (calls, asked) = mpsc::channel(1);
                let (worker, messages) = sync_channel(1);
                let (syncs, mut synced) = mpsc::channel(1);
                let waiting = Arc::new(Waiting::new(|| {}));
                tokio::spawn(route(asked, worker, syncs, waiting));
                let (answer, reply) = oneshot::channel();
                let request = match request {
                    Request::Add(_) => Request::Add(Vec::new()),
                    _ => Request::Missing(Vec::new()),
                };
                let call = Call {
                    request,
                    answer,
                    fence: None,
                };
                calls.send(call).await.expect("routed");
                let sync = synced.recv().await.expect("a barrier");
                let _kept = (!dropped).then_some(sync);
                let answer = timeout(Duration::from_secs(5), reply).await;
                let answer = answer.expect("in time");
                assert!(
                    matches!(&answer, Ok(Err(error)) if error == BUSY),
                    "{name}: {answer:?}"
                );
                assert!(messages.try_recv().is_err(), "{name}: passed on");
            }
        }
    }

    #[tokio::test]
    async fn a_worker_that_panics_is_not_ready() {
        let ready = Status {
            stored: true,
            listening: true,
            ..Status::default()
        };
        let (sender, status) = watch::channel(ready);
        let errors = ErrorSink::default();
        // An end in order says nothing.
        guarded(&sender, &errors, || {});
        assert!(status.borrow().ready());

        let (thread_sender, thread_errors) = (sender.clone(), errors.clone());
        let ended = thread::spawn(move || {
            guarded(&thread_sender, &thread_errors, || panic!("on purpose"));
        });
        assert!(ended.join().is_err());
        assert!(!status.borrow().ready());
        assert!(errors.newest().contains("stopped"), "{:?}", errors.newest());
        let (calls, _waiting) = mpsc::channel(1);
        let answer = History1::new(status, calls).list_groups(1).await;
        assert!(matches!(answer, Err(Error::NotReady(_))), "{answer:?}");
    }
}
