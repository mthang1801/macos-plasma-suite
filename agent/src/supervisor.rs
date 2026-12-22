//! Runs a source and restarts it with backoff.

use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::{Instant, sleep};

use crate::services::model::{MAX_STRING, bounded};

const FIRST_DELAY: Duration = Duration::from_secs(1);
const LONGEST_DELAY: Duration = Duration::from_secs(60);
/// A run that lasts this long puts the delay back to the first one.
const STEADY: Duration = Duration::from_secs(60);

/// Why a source ended. `Ok` means it ended without a fault.
pub type SourceResult = Result<(), String>;

/// One run of a source.
pub type SourceFuture = Pin<Box<dyn Future<Output = SourceResult> + Send>>;

/// Where sources report their errors; the newest one becomes `LastError`.
/// Clones share the errors.
#[derive(Clone, Debug, Default)]
pub struct ErrorSink {
    /// `(source, text)` of the sources that fail, the newest last.
    errors: watch::Sender<Vec<(String, String)>>,
}

impl ErrorSink {
    /// `source` failed with `message`.
    pub fn report(&self, source: &str, message: &str) {
        let text = bounded(&format!("{source}: {message}"), MAX_STRING);
        let entry = (source.to_string(), text);
        self.errors.send_if_modified(|errors| {
            // The same again is not newer: two sources that keep failing
            // must not take turns in `LastError`.
            if errors.contains(&entry) {
                return false;
            }
            errors.retain(|(name, _)| name != source);
            errors.push(entry.clone());
            true
        });
    }

    /// `source` works again.
    pub fn clear(&self, source: &str) {
        self.errors.send_if_modified(|errors| {
            let before = errors.len();
            errors.retain(|(name, _)| name != source);
            errors.len() != before
        });
    }

    /// The newest error of a source that still fails, `""` when all work.
    pub fn newest(&self) -> String {
        newest(&self.errors.borrow())
    }

    /// Follows the errors, for [`newest`].
    pub(crate) fn subscribe(&self) -> watch::Receiver<Vec<(String, String)>> {
        self.errors.subscribe()
    }
}

pub(crate) fn newest(errors: &[(String, String)]) -> String {
    errors
        .last()
        .map(|(_, text)| text.clone())
        .unwrap_or_default()
}

/// Runs `make()` again each time it ends, after 1, 2, 4 ... 60 s, back to 1 s
/// after 60 s without a fault. Never returns.
pub async fn supervise(name: &str, make: impl Fn() -> SourceFuture, errors: ErrorSink) {
    let mut delay = FIRST_DELAY;
    loop {
        let started = Instant::now();
        // In a task of its own, so a panic ends the run and not the source.
        // Dropping the set, as when this future is dropped, aborts it.
        let mut run = JoinSet::new();
        run.spawn(make());
        let result = match run.join_next().await {
            Some(Ok(result)) => result,
            Some(Err(e)) => Err(e.to_string()),
            None => Ok(()),
        };
        if let Err(message) = result {
            errors.report(name, &message);
        }
        if started.elapsed() >= STEADY {
            delay = FIRST_DELAY;
        }
        sleep(delay).await;
        delay = (delay * 2).min(LONGEST_DELAY);
    }
}
