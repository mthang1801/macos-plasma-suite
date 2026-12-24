//! The System Services module: collects the facts of the sources, coalesces
//! them and publishes the document.

pub mod camera;
pub mod dbus_sources;
pub mod model;
pub mod notify;
pub mod pipewire;
pub mod refresh;

use std::future::Future;
use std::time::Duration;

use tokio::sync::{mpsc, oneshot, watch};
use tokio::task::JoinSet;
use tokio::time::{Instant, MissedTickBehavior, interval, sleep_until, timeout};
use zbus::Connection;
use zbus::connection::Builder;

use crate::bus::Publisher;
use crate::supervisor::{ErrorSink, SourceFuture, SourceResult, newest, supervise};
use camera::{Backend, CameraConfig};
use dbus_sources::{INHIBITIONS, LOCATION, NIGHT_LIGHT, SETUP_LIMIT, Service};
use model::{Facts, Inhibition, NightLight, build_state};
use notify::Notifier;
use pipewire::{PipeWireConfig, PwObject};

/// At most one publication in this time.
const COALESCE: Duration = Duration::from_millis(100);
/// `Ready` at the latest this long after the start.
const READY_LIMIT: Duration = Duration::from_millis(2900);
const WATCHDOG: Duration = Duration::from_secs(3);

#[derive(Debug)]
pub struct Config {
    pub pipewire: PipeWireConfig,
    pub camera: CameraConfig,
}

/// The newest facts of each source.
struct Inputs {
    pipewire: watch::Receiver<Vec<PwObject>>,
    video_users: watch::Receiver<Vec<(String, String)>>,
    inhibitions: watch::Receiver<Vec<Inhibition>>,
    night_light: watch::Receiver<Option<NightLight>>,
    location: watch::Receiver<bool>,
    errors: watch::Receiver<Vec<(String, String)>>,
}

impl Inputs {
    fn state(&self) -> String {
        let facts = Facts {
            pipewire: self.pipewire.borrow().clone(),
            video_users: self.video_users.borrow().clone(),
            inhibitions: self.inhibitions.borrow().clone(),
            night_light: self.night_light.borrow().clone(),
            location_in_use: *self.location.borrow(),
        };
        // Strings, numbers and booleans only: this cannot fail.
        serde_json::to_string(&build_state(&facts)).unwrap_or_default()
    }
}

/// One run of a source. However it ends, its facts are void. The collector
/// takes the send as the source's report, so also one that gave up counts.
async fn once<T: Default + PartialEq>(
    facts: watch::Sender<T>,
    run: impl Future<Output = SourceResult>,
) -> SourceResult {
    // Left over if the run before this one panicked.
    facts.send_if_modified(|fact| {
        let stale = *fact != T::default();
        *fact = T::default();
        stale
    });
    let result = run.await;
    facts.send_replace(T::default());
    result
}

/// A connection on which no call waits for ever. That includes the
/// `RemoveMatch` zbus sends from a task of its own when a stream is dropped:
/// waiting for a silent bus it would keep the connection for good.
async fn system_bus() -> Result<Connection, String> {
    let text = |e: zbus::Error| e.to_string();
    let builder = Builder::system().map_err(text)?.method_timeout(SETUP_LIMIT);
    timeout(SETUP_LIMIT, builder.build())
        .await
        .map_err(|_| "the system bus got no answer within 2 s".to_string())?
        .map_err(text)
}

fn start_dbus<T: Default + PartialEq + Send + Sync + 'static>(
    tasks: &mut JoinSet<()>,
    service: &'static Service<T>,
    connection: Option<Connection>,
    refresh: refresh::Handle,
    errors: &ErrorSink,
) -> watch::Receiver<T> {
    let (facts, receiver) = watch::channel(T::default());
    let sink = errors.clone();
    let make = move || -> SourceFuture {
        let (facts, connection) = (facts.clone(), connection.clone());
        let (refresh, errors) = (refresh.clone(), sink.clone());
        Box::pin(once(facts.clone(), async move {
            // Without a connection of its own it follows the system bus.
            let connection = match connection {
                Some(connection) => connection,
                None => system_bus().await?,
            };
            dbus_sources::follow(connection, service, facts, refresh, errors).await
        }))
    };
    let errors = errors.clone();
    tasks.spawn(async move { supervise(service.label, make, errors).await });
    receiver
}

/// One run of `pw-dump`. Its first document shows that PipeWire works again.
async fn follow_pipewire(
    config: PipeWireConfig,
    facts: watch::Sender<Vec<PwObject>>,
    audio: watch::Sender<u64>,
    errors: ErrorSink,
) -> SourceResult {
    let mut published = facts.subscribe();
    let run = pipewire::run(config, facts, audio);
    tokio::pin!(run);
    tokio::select! {
        // First, so that a run that fails at once keeps its error.
        biased;
        result = &mut run => result,
        Ok(()) = published.changed() => {
            errors.clear("pipewire");
            run.await
        }
    }
}

/// Starts all sources and the publisher. Dropping the set stops them and kills
/// `pw-dump`. `audio` counts what may have changed the audio state.
pub fn start(
    config: Config,
    session: Connection,
    publisher: Publisher,
    audio: watch::Sender<u64>,
    refresh_calls: mpsc::Receiver<oneshot::Sender<()>>,
    notifier: Notifier,
) -> JoinSet<()> {
    let mut tasks = JoinSet::new();
    let errors = ErrorSink::default();
    let mut readers = refresh::Sources::default();
    // Before any source runs, so that the first error is seen.
    let watched_errors = errors.subscribe();

    let (facts, pipewire) = watch::channel(Vec::new());
    let settings = config.pipewire;
    let sink = errors.clone();
    let make = move || -> SourceFuture {
        let run = follow_pipewire(settings.clone(), facts.clone(), audio.clone(), sink.clone());
        Box::pin(once(facts.clone(), run))
    };
    let sink = errors.clone();
    tasks.spawn(async move { supervise("pipewire", make, sink).await });

    let (facts, video_users) = watch::channel(Vec::new());
    let settings = config.camera;
    let (refresh, sink) = (readers.handle(), errors.clone());
    let make = move || -> SourceFuture {
        let run = camera::follow(
            settings.clone(),
            facts.clone(),
            sink.clone(),
            Backend::default(),
            Some(refresh.reader()),
        );
        Box::pin(once(facts.clone(), run))
    };
    let sink = errors.clone();
    tasks.spawn(async move { supervise("camera", make, sink).await });

    let inhibitions = start_dbus(
        &mut tasks,
        &INHIBITIONS,
        Some(session.clone()),
        readers.handle(),
        &errors,
    );
    let night_light = start_dbus(
        &mut tasks,
        &NIGHT_LIGHT,
        Some(session),
        readers.handle(),
        &errors,
    );
    let location = start_dbus(&mut tasks, &LOCATION, None, readers.handle(), &errors);

    let inputs = Inputs {
        pipewire,
        video_users,
        inhibitions,
        night_light,
        location,
        errors: watched_errors,
    };
    let (publish, publish_now) = mpsc::channel(1);
    tasks.spawn(refresh::serve(refresh_calls, readers, publish));
    tasks.spawn(collect(inputs, publisher, publish_now, notifier));
    tasks
}

/// Publishes what the sources say, and feeds the watchdog from the same task:
/// if publishing hangs, `systemd` restarts the agent.
async fn collect(
    mut inputs: Inputs,
    publisher: Publisher,
    mut publish_now: mpsc::Receiver<oneshot::Sender<()>>,
    notifier: Notifier,
) {
    const ALL: u8 = 0b1_1111;
    let mut reported = 0;
    let mut ready = false;
    let mut dirty = false;
    let ready_by = Instant::now() + READY_LIMIT;
    let mut next_publish = Instant::now();
    let mut watchdog = interval(WATCHDOG);
    watchdog.set_missed_tick_behavior(MissedTickBehavior::Delay);

    loop {
        if !ready && (reported == ALL || Instant::now() >= ready_by) {
            // `State` first: whoever sees `Ready` must find it complete.
            publisher.state(inputs.state()).await;
            publisher.ready().await;
            ready = true;
            dirty = false;
            next_publish = Instant::now() + COALESCE;
        }
        tokio::select! {
            Ok(()) = inputs.pipewire.changed() => { reported |= 1; dirty = true; }
            Ok(()) = inputs.video_users.changed() => { reported |= 2; dirty = true; }
            Ok(()) = inputs.inhibitions.changed() => { reported |= 4; dirty = true; }
            Ok(()) = inputs.night_light.changed() => { reported |= 8; dirty = true; }
            Ok(()) = inputs.location.changed() => { reported |= 16; dirty = true; }
            Ok(()) = inputs.errors.changed() => {
                let newest = newest(&inputs.errors.borrow_and_update());
                publisher.last_error(newest).await;
            }
            () = sleep_until(ready_by), if !ready => {}
            () = sleep_until(next_publish), if ready && dirty => {
                publisher.state(inputs.state()).await;
                dirty = false;
                next_publish = Instant::now() + COALESCE;
            }
            Some(done) = publish_now.recv() => {
                publisher.state(inputs.state()).await;
                let _ = done.send(());
            }
            _ = watchdog.tick() => notifier.send("WATCHDOG=1"),
        }
    }
}
