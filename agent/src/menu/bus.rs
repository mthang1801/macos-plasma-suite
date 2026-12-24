//! `org.macosglass.Agent.Menu1`.

use std::sync::{Arc, Mutex, PoisonError};

use tokio::sync::{Semaphore, SemaphorePermit, mpsc};
use tokio::task::JoinSet;
use zbus::message::Header;
use zbus::object_server::InterfaceRef;
use zbus::{Connection, fdo};

use super::view::{View, follow};
use super::{Menu, Menus, document};

pub use super::view::{HOLDS, VIEW_NAME};

pub const OBJECT_PATH: &str = "/org/macosglass/Agent/Menu";
pub const INTERFACE: &str = "org.macosglass.Agent.Menu1";
/// Most menu calls at a time.
pub const CALLS: usize = 16;

/// The object at [`OBJECT_PATH`].
#[derive(Debug)]
struct Menu1 {
    menus: Menus,
    calls: Semaphore,
    view: View,
    last_error: Arc<Mutex<String>>,
}

impl Menu1 {
    fn enter(&self) -> fdo::Result<SemaphorePermit<'_>> {
        self.calls
            .try_acquire()
            .map_err(|_| fdo::Error::LimitsExceeded("too many calls wait".to_string()))
    }

    fn menu<'a>(&'a self, service: &'a str, path: &'a str) -> Menu<'a> {
        Menu {
            menus: &self.menus,
            service,
            path,
        }
    }
}

fn number(id: &str) -> fdo::Result<i32> {
    id.parse()
        .map_err(|_| fdo::Error::InvalidArgs("no number of an item".to_string()))
}

fn caller<'a>(header: &'a Header<'_>) -> fdo::Result<&'a str> {
    let sender = header.sender().map(|sender| sender.as_str());
    sender.ok_or_else(|| fdo::Error::InvalidArgs("no caller".to_string()))
}

#[zbus::interface(name = "org.macosglass.Agent.Menu1")]
impl Menu1 {
    #[zbus(property(emits_changed_signal = "const"))]
    fn ready(&self) -> bool {
        true
    }

    #[zbus(property)]
    fn last_error(&self) -> String {
        let error = self.last_error.lock();
        error.unwrap_or_else(PoisonError::into_inner).clone()
    }

    async fn top_level(&self, service: &str, path: &str) -> fdo::Result<String> {
        let _call = self.enter()?;
        Ok(document(self.menu(service, path).top_level().await))
    }

    async fn sub_menu(&self, service: &str, path: &str, id: &str) -> fdo::Result<String> {
        let id = number(id)?;
        let _call = self.enter()?;
        Ok(document(self.menu(service, path).submenu(id).await))
    }

    async fn trigger(&self, service: &str, path: &str, id: &str) -> fdo::Result<String> {
        let id = number(id)?;
        let _call = self.enter()?;
        Ok(document(self.menu(service, path).trigger(id).await))
    }

    async fn search(
        &self,
        service: &str,
        path: &str,
        query: &str,
        limit: u32,
    ) -> fdo::Result<String> {
        let _call = self.enter()?;
        let menu = self.menu(service, path);
        Ok(document(menu.search(query, limit).await))
    }

    async fn find_settings(&self, service: &str, path: &str) -> fdo::Result<String> {
        let _call = self.enter()?;
        Ok(document(self.menu(service, path).find_settings().await))
    }

    async fn hold_view(&self, token: &str, #[zbus(header)] header: Header<'_>) -> fdo::Result<()> {
        self.view.hold(caller(&header)?, token).await
    }

    fn release_view(&self, token: &str, #[zbus(header)] header: Header<'_>) -> fdo::Result<()> {
        self.view.release(caller(&header)?, token)
    }
}

/// Publishes why KDE's registrar is missing, or that nothing is.
async fn publish(
    interface: InterfaceRef<Menu1>,
    last_error: Arc<Mutex<String>>,
    mut errors: mpsc::Receiver<String>,
) {
    while let Some(error) = errors.recv().await {
        {
            let mut last = last_error.lock().unwrap_or_else(PoisonError::into_inner);
            if *last == error {
                continue;
            }
            *last = error;
        }
        let object = interface.get().await;
        // A signal fails only when the bus is gone, and then the agent ends.
        let _ = object.last_error_changed(interface.signal_emitter()).await;
    }
}

/// Puts the object on the bus. The tasks hold the view while a bar wants it.
pub async fn serve(connection: &Connection) -> zbus::Result<JoinSet<()>> {
    let (view, wishes) = View::new(connection.clone());
    let last_error = Arc::new(Mutex::new(String::new()));
    let object = Menu1 {
        menus: Menus {
            session: connection.clone(),
            reading: tokio::sync::Mutex::new(()),
        },
        calls: Semaphore::new(CALLS),
        view,
        last_error: Arc::clone(&last_error),
    };
    connection.object_server().at(OBJECT_PATH, object).await?;
    let interface = connection.object_server().interface(OBJECT_PATH).await?;
    let (errors, said) = mpsc::channel(4);
    let mut tasks = JoinSet::new();
    let session = connection.clone();
    tasks.spawn(async move { follow(&session, wishes, errors).await });
    tasks.spawn(publish(interface, last_error, said));
    Ok(tasks)
}
