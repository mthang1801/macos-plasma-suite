//! `org.macosglass.Agent.Dock1`.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use zbus::Connection;
use zbus::object_server::InterfaceRef;

pub const OBJECT_PATH: &str = "/org/macosglass/Agent/Dock";
pub const INTERFACE: &str = "org.macosglass.Agent.Dock1";

#[derive(Debug, Default)]
struct Values {
    /// `None`: not counted yet.
    trash: Option<u32>,
    last_error: String,
}

fn lock(values: &Mutex<Values>) -> MutexGuard<'_, Values> {
    values.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The object at [`OBJECT_PATH`].
#[derive(Debug)]
pub struct Dock {
    values: Arc<Mutex<Values>>,
    program: String,
}

#[zbus::interface(name = "org.macosglass.Agent.Dock1")]
impl Dock {
    #[zbus(property)]
    fn ready(&self) -> bool {
        lock(&self.values).trash.is_some()
    }

    #[zbus(property)]
    fn trash_count(&self) -> u32 {
        lock(&self.values).trash.unwrap_or(0)
    }

    #[zbus(property(emits_changed_signal = "const"))]
    fn program(&self) -> String {
        self.program.clone()
    }

    #[zbus(property)]
    fn last_error(&self) -> String {
        lock(&self.values).last_error.clone()
    }
}

/// Changes the properties and signals each change.
pub struct DockPublisher {
    values: Arc<Mutex<Values>>,
    interface: InterfaceRef<Dock>,
}

/// Puts the object on the bus. `program` is the path of this program.
pub async fn serve(connection: &Connection, program: String) -> zbus::Result<DockPublisher> {
    let values = Arc::new(Mutex::new(Values::default()));
    let dock = Dock {
        values: Arc::clone(&values),
        program,
    };
    connection.object_server().at(OBJECT_PATH, dock).await?;
    let interface = connection.object_server().interface(OBJECT_PATH).await?;
    Ok(DockPublisher { values, interface })
}

impl DockPublisher {
    /// `TrashCount`, the first time also `Ready`.
    pub async fn trash(&self, count: u32) {
        let before = lock(&self.values).trash.replace(count);
        let object = self.interface.get().await;
        // A signal fails only when the bus is gone, and then the agent ends.
        if before != Some(count) {
            let _ = object
                .trash_count_changed(self.interface.signal_emitter())
                .await;
        }
        if before.is_none() {
            let _ = object.ready_changed(self.interface.signal_emitter()).await;
        }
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
