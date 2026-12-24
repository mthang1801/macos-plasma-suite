//! `org.macosglass.Agent.Audio1`.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;
use zbus::object_server::InterfaceRef;
use zbus::{Connection, fdo};

pub const OBJECT_PATH: &str = "/org/macosglass/Agent/Audio";
pub const INTERFACE: &str = "org.macosglass.Agent.Audio1";
/// Most calls that wait for the worker.
pub const CALLS: usize = 16;

/// What a call asks for.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    Status,
    Volume(u32),
    ToggleMute,
    ToggleMicMute,
    Sink(String),
    ToggleNightLight,
}

/// A call on its way to the worker.
#[derive(Debug)]
pub struct Call {
    pub action: Action,
    pub came: Instant,
    /// Takes the document that answers it.
    pub done: oneshot::Sender<fdo::Result<String>>,
}

#[derive(Debug, Default)]
struct Values {
    ready: bool,
    state: String,
    last_error: String,
}

fn lock(values: &Mutex<Values>) -> MutexGuard<'_, Values> {
    values.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The error of a call that was certainly not carried out.
pub fn not_run(why: &str) -> fdo::Error {
    fdo::Error::LimitsExceeded(why.to_string())
}

/// The object at [`OBJECT_PATH`].
#[derive(Debug)]
pub struct Audio {
    values: Arc<Mutex<Values>>,
    calls: mpsc::Sender<Call>,
}

impl Audio {
    async fn ask(&self, action: Action) -> fdo::Result<String> {
        let (done, answer) = oneshot::channel();
        let came = Instant::now();
        let call = Call { action, came, done };
        self.calls
            .try_send(call)
            .map_err(|_| not_run("too many calls wait"))?;
        answer
            .await
            .unwrap_or_else(|_| Err(fdo::Error::Failed("the agent ends".to_string())))
    }
}

#[zbus::interface(name = "org.macosglass.Agent.Audio1")]
impl Audio {
    #[zbus(property)]
    fn ready(&self) -> bool {
        lock(&self.values).ready
    }

    #[zbus(property)]
    fn state(&self) -> String {
        lock(&self.values).state.clone()
    }

    #[zbus(property)]
    fn last_error(&self) -> String {
        lock(&self.values).last_error.clone()
    }

    async fn status(&self) -> fdo::Result<String> {
        self.ask(Action::Status).await
    }

    async fn set_volume(&self, percent: u32) -> fdo::Result<String> {
        self.ask(Action::Volume(percent.min(100))).await
    }

    async fn toggle_mute(&self) -> fdo::Result<String> {
        self.ask(Action::ToggleMute).await
    }

    async fn toggle_mic_mute(&self) -> fdo::Result<String> {
        self.ask(Action::ToggleMicMute).await
    }

    async fn set_sink(&self, name: String) -> fdo::Result<String> {
        // `pactl` would take the latter for an option.
        if name.is_empty() || name.starts_with('-') {
            return Err(fdo::Error::InvalidArgs("no name of a sink".to_string()));
        }
        self.ask(Action::Sink(name)).await
    }

    async fn toggle_night_light(&self) -> fdo::Result<String> {
        self.ask(Action::ToggleNightLight).await
    }
}

/// Changes the properties and signals each change.
pub struct AudioPublisher {
    values: Arc<Mutex<Values>>,
    interface: InterfaceRef<Audio>,
}

/// Puts the object on the bus.
pub async fn serve(
    connection: &Connection,
) -> zbus::Result<(AudioPublisher, mpsc::Receiver<Call>)> {
    let (calls, receiver) = mpsc::channel(CALLS);
    let values = Arc::new(Mutex::new(Values::default()));
    let audio = Audio {
        values: Arc::clone(&values),
        calls,
    };
    connection.object_server().at(OBJECT_PATH, audio).await?;
    let interface = connection.object_server().interface(OBJECT_PATH).await?;
    Ok((AudioPublisher { values, interface }, receiver))
}

impl AudioPublisher {
    /// `State`, then `Ready`; each is signalled only when it differs.
    pub async fn state(&self, state: &str) {
        let (changed, first) = {
            let mut values = lock(&self.values);
            let changed = values.state != state;
            if changed {
                values.state = state.to_string();
            }
            (changed, !std::mem::replace(&mut values.ready, true))
        };
        let object = self.interface.get().await;
        // A signal fails only when the bus is gone, and then the agent ends.
        if changed {
            let _ = object.state_changed(self.interface.signal_emitter()).await;
        }
        if first {
            let _ = object.ready_changed(self.interface.signal_emitter()).await;
        }
    }

    /// `LastError`, signalled only when it differs.
    pub async fn last_error(&self, error: &str) {
        {
            let mut values = lock(&self.values);
            if values.last_error == error {
                return;
            }
            values.last_error = error.to_string();
        }
        let object = self.interface.get().await;
        let _ = object
            .last_error_changed(self.interface.signal_emitter())
            .await;
    }
}
