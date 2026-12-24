//! Light, dark and the glass of the suite: `theme` and `glass`, as
//! `theme_switcher.py` and `suite_glass_sync.py` answer them.

pub mod assets;
pub mod glass;
pub mod ini;
pub mod switch;

use std::env;
use std::fs::{File, TryLockError};
use std::path::Path;
use std::thread::sleep;
use std::time::{Duration, Instant};

use serde::Serialize;
use tokio::time::timeout;
use zbus::connection::Builder;
use zbus::zvariant::DynamicType;
use zbus::{Connection, Message};

/// For each program and each call.
const LIMIT: Duration = Duration::from_secs(5);
/// For a change that runs. Its steps together may take some 75 s.
const TURN_LIMIT: Duration = Duration::from_secs(90);

/// Changes run one after the other, also when the widget that asked for one is
/// gone: waits for the one that runs. The
/// next begins when what this returns is dropped.
fn turn() -> Result<Option<File>, String> {
    let folder = env::var_os("XDG_RUNTIME_DIR");
    folder.map_or(Ok(None), |folder| turn_in(Path::new(&folder), TURN_LIMIT))
}

/// Without a file to lock there is nothing to wait for.
fn turn_in(folder: &Path, limit: Duration) -> Result<Option<File>, String> {
    let file = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(folder.join("macosglass-appearance.lock"));
    let Ok(file) = file else { return Ok(None) };
    let start = Instant::now();
    loop {
        match file.try_lock() {
            Ok(()) => return Ok(Some(file)),
            Err(TryLockError::Error(_)) => return Ok(None),
            Err(TryLockError::WouldBlock) if start.elapsed() >= limit => {
                return Err("another change does not end".to_string());
            }
            Err(TryLockError::WouldBlock) => sleep(Duration::from_millis(20)),
        }
    }
}

/// Runs to its end on this thread; `None`: there is no runtime.
fn wait_for<T>(work: impl Future<Output = T>) -> Option<T> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build();
    runtime.ok().map(|runtime| runtime.block_on(work))
}

/// The session bus of the desktop.
struct Desktop(Connection);

impl Desktop {
    async fn connect() -> Result<Self, String> {
        let connect = async { Builder::session()?.build().await };
        match timeout(LIMIT, connect).await {
            Ok(Ok(session)) => Ok(Self(session)),
            Ok(Err(e)) => Err(e.to_string()),
            Err(_) => Err("the session bus does not answer".to_string()),
        }
    }

    /// `to`: service, path, interface and method.
    async fn call<B>(&self, to: [&str; 4], body: &B) -> Result<Message, String>
    where
        B: Serialize + DynamicType,
    {
        let [service, path, interface, method] = to;
        let call = self
            .0
            .call_method(Some(service), path, Some(interface), method, body);
        match timeout(LIMIT, call).await {
            Ok(answer) => answer.map_err(|e| e.to_string()),
            Err(_) => Err(format!("{service} does not answer")),
        }
    }

    /// Runs a script in `plasmashell`: what it printed.
    async fn evaluate(&self, script: &str) -> Result<String, String> {
        let shell = [
            "org.kde.plasmashell",
            "/PlasmaShell",
            "org.kde.PlasmaShell",
            "evaluateScript",
        ];
        let answer = self.call(shell, &(script,)).await?;
        answer.body().deserialize().map_err(|e| e.to_string())
    }
}

/// What follows `mark` in the output of a script.
fn after_mark<'a>(output: &'a str, mark: &str) -> Option<&'a str> {
    output
        .lines()
        .filter_map(|l| l.strip_prefix(mark))
        .next_back()
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use std::fs;
    use std::process;
    use std::sync::mpsc::channel;
    use std::thread;

    use super::*;

    #[test]
    fn a_change_that_never_ends_is_an_error() {
        let folder = env::temp_dir().join(format!("mga-turn-{}", process::id()));
        fs::create_dir(&folder).unwrap();
        let first = turn_in(&folder, Duration::ZERO);
        let (answer, answered) = channel();
        let place = folder.clone();
        thread::spawn(move || {
            let second = turn_in(&place, Duration::from_millis(200));
            answer.send(second.is_err())
        });
        let second = answered.recv_timeout(Duration::from_secs(5));
        let held = first.is_ok_and(|first| first.is_some());
        let next = turn_in(&folder, Duration::ZERO).is_ok_and(|next| next.is_some());
        fs::remove_dir_all(&folder).unwrap();
        assert!(held && next);
        assert_eq!(second, Ok(true));
    }
}
