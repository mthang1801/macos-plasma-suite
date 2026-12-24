//! The audio state of the Control Center and what it can change.
//!
//! PipeWire only says *that* something changed; `wpctl` and `pactl` say what
//! holds now. One worker runs the calls and the readings, so nothing older than
//! an answer is published after it.

pub mod bus;
pub mod tools;
pub mod trigger;

use std::time::Duration;

use serde_json::json;
use tokio::sync::{mpsc, watch};
use tokio::task::JoinSet;
use tokio::time::{Instant, sleep_until, timeout};
use zbus::{Connection, fdo};

use crate::services::model::{MAX_STRING, bounded};
use bus::{Action, AudioPublisher, Call, not_run};
use tools::Tools;

/// From a change to its reading: changes come in groups.
const REST: Duration = Duration::from_millis(30);
/// A call that waited longer is not carried out: the widget may have given up.
const WAIT: Duration = Duration::from_secs(2);
/// When to read again after a reading that failed.
const AGAIN: [Duration; 3] = [
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
];
/// How long KWin may take.
const KWIN: Duration = Duration::from_secs(1);

/// Starts the worker. `changes` counts what may have changed the state.
pub fn start(
    tools: Tools,
    session: Connection,
    publisher: AudioPublisher,
    calls: mpsc::Receiver<Call>,
    changes: watch::Receiver<u64>,
) -> JoinSet<()> {
    let mut tasks = JoinSet::new();
    let worker = Worker {
        tools,
        session,
        publisher,
        next: Some(Instant::now()),
        failures: 0,
    };
    tasks.spawn(worker.run(calls, changes));
    tasks
}

struct Worker {
    tools: Tools,
    session: Connection,
    publisher: AudioPublisher,
    /// When to read next without being called.
    next: Option<Instant>,
    /// Readings that failed one after the other.
    failures: usize,
}

impl Worker {
    async fn run(mut self, mut calls: mpsc::Receiver<Call>, mut changes: watch::Receiver<u64>) {
        loop {
            let next = self.next;
            tokio::select! {
                // Calls first: their reading covers one that is due.
                biased;
                call = calls.recv() => match call {
                    Some(call) => self.answer(call, &mut changes).await,
                    None => return,
                },
                Ok(()) = changes.changed() => {
                    self.failures = 0;
                    let soon = Instant::now() + REST;
                    self.next = Some(next.map_or(soon, |next| next.min(soon)));
                }
                () = sleep_until(next.unwrap_or_else(Instant::now)), if next.is_some() => {
                    // Its failure is in `LastError`.
                    let _ = self.read(&mut changes).await;
                }
            }
        }
    }

    async fn answer(&mut self, call: Call, changes: &mut watch::Receiver<u64>) {
        let answer = if call.came.elapsed() > WAIT {
            Err(not_run("waited too long"))
        } else {
            self.act(call.action, changes).await
        };
        // The caller may be gone.
        let _ = call.done.send(answer);
    }

    async fn act(
        &mut self,
        action: Action,
        changes: &mut watch::Receiver<u64>,
    ) -> fdo::Result<String> {
        let acted = match action {
            Action::Status => Ok(()),
            Action::Volume(percent) => self.tools.set_volume(percent).await,
            Action::ToggleMute => self.tools.toggle_mute().await,
            Action::ToggleMicMute => self.tools.toggle_mic_mute().await,
            Action::Sink(name) => self.tools.set_sink(&name).await,
            Action::ToggleNightLight => return self.toggle_night_light().await,
        };
        let read = self.read(changes).await;
        // The state tells whether it worked; that it could not be tried is said
        // when the reading itself went well.
        if let (Err(error), Ok(_)) = (acted, &read) {
            self.publisher
                .last_error(&bounded(&error, MAX_STRING))
                .await;
        }
        read.map_err(fdo::Error::Failed)
    }

    /// Reads the state and publishes it.
    async fn read(&mut self, changes: &mut watch::Receiver<u64>) -> Result<String, String> {
        // What changes from here on needs another reading.
        changes.mark_unchanged();
        self.next = None;
        let outputs = self.tools.read().await;
        if outputs.as_ref().map_or(true, tools::Outputs::incomplete) {
            self.next = AGAIN
                .get(self.failures)
                .map(|pause| Instant::now() + *pause);
            self.failures += 1;
        } else {
            self.failures = 0;
        }
        match outputs {
            Ok(outputs) => {
                // Strings, numbers and booleans only: this cannot fail.
                let state = serde_json::to_string(&outputs.state()).unwrap_or_default();
                let error = if outputs.incomplete() {
                    "pactl failed"
                } else {
                    ""
                };
                // First the state: who hears that all is well again shows it.
                self.publisher.state(&state).await;
                self.publisher.last_error(error).await;
                Ok(state)
            }
            Err(error) => {
                let error = bounded(&error, MAX_STRING);
                self.publisher.last_error(&error).await;
                Err(error)
            }
        }
    }

    /// As `audio_bridge.py toggle-nightlight`.
    async fn toggle_night_light(&self) -> fdo::Result<String> {
        let enabled = self.night_light().await.unwrap_or(false);
        self.tools
            .write_night_light(!enabled)
            .await
            .map_err(fdo::Error::Failed)?;
        let reconfigure = self.session.call_method(
            Some("org.kde.KWin"),
            "/KWin",
            Some("org.kde.KWin"),
            "reconfigure",
            &(),
        );
        let _ = timeout(KWIN, reconfigure).await;
        Ok(json!({"ok": true, "enabled": !enabled}).to_string())
    }

    async fn night_light(&self) -> Option<bool> {
        let get = self.session.call_method(
            Some("org.kde.KWin.NightLight"),
            "/org/kde/KWin/NightLight",
            Some("org.freedesktop.DBus.Properties"),
            "Get",
            &("org.kde.KWin.NightLight", "enabled"),
        );
        let reply = timeout(KWIN, get).await.ok()?.ok()?;
        let value: zbus::zvariant::OwnedValue = reply.body().deserialize().ok()?;
        bool::try_from(value).ok()
    }
}
