//! What the Dock needs: the trash, applications and folders.

pub mod apps;
pub mod bus;
pub mod folders;
pub mod run;
pub mod trash;

use std::path::PathBuf;

use tokio::sync::watch;
use tokio::task::JoinSet;

use crate::supervisor::{ErrorSink, SourceFuture, newest, supervise};
use bus::DockPublisher;
use trash::Backend;

/// Follows the trash below `data_home` and publishes it.
pub fn start(data_home: PathBuf, publisher: DockPublisher) -> JoinSet<()> {
    let mut tasks = JoinSet::new();
    let errors = ErrorSink::default();
    let mut said = errors.subscribe();
    let (sender, mut entries) = watch::channel(None);
    let sink = errors.clone();
    let make = move || -> SourceFuture {
        Box::pin(trash::follow(
            data_home.clone(),
            sender.clone(),
            sink.clone(),
            Backend::default(),
        ))
    };
    tasks.spawn(async move { supervise("trash", make, errors).await });
    tasks.spawn(async move {
        loop {
            tokio::select! {
                Ok(()) = entries.changed() => {
                    let count = *entries.borrow_and_update();
                    if let Some(count) = count {
                        publisher.trash(count).await;
                    }
                }
                Ok(()) = said.changed() => {
                    let error = newest(&said.borrow_and_update());
                    publisher.last_error(error).await;
                }
                else => return,
            }
        }
    });
    tasks
}
