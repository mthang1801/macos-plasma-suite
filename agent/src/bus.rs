//! The D-Bus interface the applet reads.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use tokio::sync::{mpsc, oneshot};
use tokio::time::timeout;
use zbus::Connection;
use zbus::object_server::InterfaceRef;

pub const BUS_NAME: &str = "org.macosglass.Agent";
pub const OBJECT_PATH: &str = "/org/macosglass/Agent/Services";
pub const INTERFACE: &str = "org.macosglass.Agent.Services1";

/// Exit code when another agent already owns the name.
pub const EXIT_NAME_TAKEN: u8 = 3;

/// `Refresh()` returns after this long whatever happens.
const REFRESH_LIMIT: Duration = Duration::from_millis(1900);

#[derive(Debug, Default)]
struct Values {
    ready: bool,
    state: String,
    last_error: String,
}

fn lock(values: &Mutex<Values>) -> MutexGuard<'_, Values> {
    values.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The object at [`OBJECT_PATH`].
#[derive(Debug)]
pub struct Services {
    values: Arc<Mutex<Values>>,
    refresh: mpsc::Sender<oneshot::Sender<()>>,
}

#[zbus::interface(name = "org.macosglass.Agent.Services1")]
impl Services {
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

    async fn refresh(&self) {
        let (done, answer) = oneshot::channel();
        let _ = timeout(REFRESH_LIMIT, async {
            if self.refresh.send(done).await.is_ok() {
                let _ = answer.await;
            }
        })
        .await;
    }
}

/// Changes the properties and signals each change.
///
/// The values live behind their own lock, not behind zbus's, so a `Refresh()`
/// in progress never holds up a publication.
pub struct Publisher {
    values: Arc<Mutex<Values>>,
    interface: InterfaceRef<Services>,
}

impl Publisher {
    /// Puts the object on the bus; `refresh` receives the calls of `Refresh()`.
    pub async fn serve(
        connection: &Connection,
        refresh: mpsc::Sender<oneshot::Sender<()>>,
    ) -> zbus::Result<Self> {
        let values = Arc::new(Mutex::new(Values::default()));
        let services = Services {
            values: Arc::clone(&values),
            refresh,
        };
        connection.object_server().at(OBJECT_PATH, services).await?;
        let interface = connection.object_server().interface(OBJECT_PATH).await?;
        Ok(Self { values, interface })
    }

    /// `State`, signalled only when it differs.
    pub async fn state(&self, state: String) {
        {
            let mut values = lock(&self.values);
            if values.state == state {
                return;
            }
            values.state = state;
        }
        let object = self.interface.get().await;
        // A signal fails only when the bus is gone, and then the agent ends.
        let _ = object.state_changed(self.interface.signal_emitter()).await;
    }

    /// `Ready` turns true and stays.
    pub async fn ready(&self) {
        lock(&self.values).ready = true;
        let object = self.interface.get().await;
        let _ = object.ready_changed(self.interface.signal_emitter()).await;
    }

    /// `LastError`, signalled only when it differs.
    pub async fn last_error(&self, error: String) {
        {
            let mut values = lock(&self.values);
            if values.last_error == error {
                return;
            }
            values.last_error = error;
        }
        let object = self.interface.get().await;
        let _ = object
            .last_error_changed(self.interface.signal_emitter())
            .await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::Instant;

    #[tokio::test(start_paused = true)]
    async fn refresh_returns_at_its_limit_without_an_answer() {
        // Nothing receives, so no answer ever comes.
        let (refresh, _calls) = mpsc::channel(1);
        let services = Services {
            values: Arc::default(),
            refresh,
        };
        let start = Instant::now();
        timeout(Duration::from_secs(60), services.refresh())
            .await
            .unwrap();
        let took = start.elapsed();
        // In numbers: the contract says 2 s at the latest.
        assert!((1900..1910).contains(&took.as_millis()), "{took:?}");
    }
}
