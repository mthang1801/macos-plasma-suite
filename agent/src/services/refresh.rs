//! `Refresh()`: every source that reads on request reads once, then the
//! document is published. Calls that arrive during a run share the one that
//! follows it, so each gets facts from after it was made. A call that this
//! does not fit into its time limit is answered at the limit.

use std::time::Duration;

use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::timeout;

/// How long the sources get; the call returns after 2 s at the latest.
const READ_LIMIT: Duration = Duration::from_millis(1700);
/// More callers than this get their answer at once.
const MAX_WAITING: usize = 1024;

/// A source's end of the channels, to make a [`Reader`] for each run.
#[derive(Clone, Debug)]
pub struct Handle {
    requested: watch::Receiver<u64>,
    answered: watch::Sender<Option<u64>>,
}

impl Handle {
    pub fn reader(&self) -> Reader {
        let mut requested = self.requested.clone();
        let latest = *requested.borrow_and_update();
        self.answered.send_replace(Some(latest.saturating_sub(1)));
        Reader {
            requested,
            answered: self.answered.clone(),
        }
    }
}

/// Requests are numbered; a source answers with the number of the newest one
/// it has read for. While a source does not run, nobody waits for it.
#[derive(Debug)]
pub struct Reader {
    requested: watch::Receiver<u64>,
    answered: watch::Sender<Option<u64>>,
}

impl Reader {
    /// The number of the newest request made before this reader.
    pub fn latest(&self) -> u64 {
        *self.requested.borrow()
    }

    /// Waits for the next request and returns its number.
    pub async fn requested(&mut self) -> u64 {
        if self.requested.changed().await.is_err() {
            std::future::pending::<()>().await;
        }
        *self.requested.borrow_and_update()
    }

    pub fn answer(&self, number: u64) {
        self.answered.send_if_modified(|answered| {
            let newer = *answered != Some(number);
            *answered = Some(number);
            newer
        });
    }
}

impl Drop for Reader {
    fn drop(&mut self) {
        self.answered.send_replace(None);
    }
}

/// The other end: asks all sources.
#[derive(Debug)]
pub struct Sources {
    requested: watch::Sender<u64>,
    answered: Vec<watch::Receiver<Option<u64>>>,
}

impl Default for Sources {
    fn default() -> Self {
        Self {
            requested: watch::Sender::new(0),
            answered: Vec::new(),
        }
    }
}

impl Sources {
    /// A handle for one more source.
    pub fn handle(&mut self) -> Handle {
        let (answered, receiver) = watch::channel(None);
        self.answered.push(receiver);
        Handle {
            requested: self.requested.subscribe(),
            answered,
        }
    }

    async fn read_all(&mut self) {
        let mut number = 0;
        self.requested.send_modify(|latest| {
            *latest += 1;
            number = *latest;
        });
        for source in &mut self.answered {
            let done = source.wait_for(|answered| answered.is_none_or(|a| a >= number));
            let _ = done.await;
        }
    }
}

/// Serves `requests` until the interface is gone. `publish` is the collector.
pub async fn serve(
    mut requests: mpsc::Receiver<oneshot::Sender<()>>,
    mut sources: Sources,
    publish: mpsc::Sender<oneshot::Sender<()>>,
) {
    let mut waiting = Vec::new();
    loop {
        if waiting.is_empty() {
            let Some(first) = requests.recv().await else {
                break;
            };
            waiting.push(first);
        }
        // All of these called before the reads of this run start.
        while waiting.len() < MAX_WAITING
            && let Ok(next) = requests.try_recv()
        {
            waiting.push(next);
        }
        let mut later = Vec::new();
        let run = async {
            // A source that does not answer in time keeps its old facts.
            let _ = timeout(READ_LIMIT, sources.read_all()).await;
            let (done, published) = oneshot::channel();
            if publish.send(done).await.is_ok() {
                let _ = published.await;
            }
        };
        tokio::pin!(run);
        loop {
            tokio::select! {
                () = &mut run => break,
                Some(next) = requests.recv() => {
                    if later.len() < MAX_WAITING {
                        later.push(next);
                    }
                }
            }
        }
        for caller in waiting {
            let _ = caller.send(());
        }
        waiting = later;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::time::Instant;

    #[tokio::test(start_paused = true)]
    async fn a_source_that_never_answers_is_given_up_after_the_read_limit() {
        let mut sources = Sources::default();
        let _silent = sources.handle().reader();
        let (requests, calls) = mpsc::channel(1);
        let (publish, mut publications) = mpsc::channel::<oneshot::Sender<()>>(1);
        tokio::spawn(serve(calls, sources, publish));
        tokio::spawn(async move {
            while let Some(done) = publications.recv().await {
                let _ = done.send(());
            }
        });

        let start = Instant::now();
        let (done, answer) = oneshot::channel();
        requests.send(done).await.unwrap();
        answer.await.unwrap();
        let took = start.elapsed();
        // In numbers: the call must return within 2 s, publication included.
        assert!((1700..1710).contains(&took.as_millis()), "{took:?}");
    }
}
