//! How many files are in the trash: inotify on its directory.

use std::ffi::OsString;
use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use futures_util::StreamExt;
use inotify::{Event, EventMask, EventStream, Inotify, WatchDescriptor, WatchMask, Watches};
use tokio::sync::watch;
use tokio::time::{Instant, sleep_until};

use crate::supervisor::{ErrorSink, SourceResult};

/// From an event to its count: files are thrown away in groups.
const REST: Duration = Duration::from_millis(100);
/// Between two counts at least this many times what the last one took.
const PAUSE: u32 = 10;
/// How often to look for what gives no event: a disk that is mounted on the
/// way, the target of a link, what another machine does on a network disk; and
/// all of it while it cannot be watched.
const FALLBACK: Duration = Duration::from_secs(15);

/// The system calls of the source, so a test can act like a full inotify limit
/// or count what is done.
#[derive(Clone, Copy, Debug)]
pub struct Backend {
    pub init: fn() -> io::Result<Inotify>,
    pub watch: fn(&mut Watches, &Path, WatchMask) -> io::Result<WatchDescriptor>,
    pub count: fn(&Path) -> u32,
}

impl Default for Backend {
    fn default() -> Self {
        Self {
            init: Inotify::init,
            watch: |watches, path, mask| watches.add(path, mask),
            count,
        }
    }
}

/// The entries of a directory; 0 when it cannot be read.
#[must_use]
pub fn count(files: &Path) -> u32 {
    let entries = fs::read_dir(files).and_then(|mut entries| {
        entries.try_fold(0_u32, |count, entry| entry.map(|_| count.saturating_add(1)))
    });
    entries.unwrap_or(0)
}

/// The directories on the way, from the outside in, each with the name in it
/// that counts; `None`: every name.
const NAMES: [Option<&str>; 3] = [Some("Trash"), Some("files"), None];

/// What is at each of the three places now: device and inode, and of the files
/// the time of the last change.
type Places = [Option<(u64, u64, Option<SystemTime>)>; NAMES.len()];

fn places(data_home: &Path) -> Places {
    let mut path = data_home.to_path_buf();
    NAMES.map(|name| {
        let found = fs::metadata(&path).ok().map(|m| {
            // What goes on beside the trash does not matter.
            let changed = m.modified().ok().filter(|_| name.is_none());
            (m.dev(), m.ino(), changed)
        });
        path.extend(name);
        found
    })
}

struct Watching {
    data_home: PathBuf,
    backend: Backend,
    inotify: Option<(Watches, EventStream<Vec<u8>>)>,
    /// The watches in place, in the order of [`NAMES`].
    held: Vec<WatchDescriptor>,
}

impl Watching {
    /// Puts the watches where the directories are now. From the outside in, so
    /// whatever changes behind a watch that is in place gives an event.
    /// An error: not everything there is can be watched.
    fn renew(&mut self) -> io::Result<()> {
        let (watches, _) = match &mut self.inotify {
            Some(inotify) => inotify,
            None => {
                let inotify = (self.backend.init)()?;
                let watches = inotify.watches();
                let events = inotify.into_event_stream(vec![0; 16 * 1024])?;
                self.inotify.insert((watches, events))
            }
        };
        let mask = WatchMask::CREATE
            | WatchMask::DELETE
            | WatchMask::MOVED_FROM
            | WatchMask::MOVED_TO
            | WatchMask::DELETE_SELF
            | WatchMask::MOVE_SELF
            | WatchMask::ONLYDIR;
        let before = std::mem::take(&mut self.held);
        let mut path = self.data_home.clone();
        let mut result = Ok(());
        for name in NAMES {
            match (self.backend.watch)(watches, &path, mask) {
                Ok(watch) => self.held.push(watch),
                Err(e) => {
                    let absent = [io::ErrorKind::NotFound, io::ErrorKind::NotADirectory];
                    if !absent.contains(&e.kind()) {
                        result = Err(e);
                    }
                    break;
                }
            }
            path.extend(name);
        }
        for watch in before {
            if !self.held.contains(&watch) {
                // It may be gone with its directory.
                let _ = watches.remove(watch);
            }
        }
        result
    }

    async fn next(&mut self) -> Result<Event<OsString>, String> {
        match &mut self.inotify {
            Some((_, events)) => match events.next().await {
                Some(Ok(event)) => Ok(event),
                Some(Err(e)) => Err(format!("inotify: {e}")),
                None => Err("inotify ended".to_string()),
            },
            None => std::future::pending().await,
        }
    }

    /// What the event asks for.
    fn read(&self, event: &Event<OsString>) -> Asks {
        if event.mask.contains(EventMask::Q_OVERFLOW) {
            return Asks::Renew;
        }
        // One this program has removed says so, too: that is no news.
        let Some(place) = self.held.iter().position(|watch| *watch == event.wd) else {
            return Asks::Nothing;
        };
        let itself = EventMask::DELETE_SELF | EventMask::MOVE_SELF | EventMask::IGNORED;
        if event.mask.intersects(itself) {
            return Asks::Renew;
        }
        match NAMES.get(place) {
            Some(Some(name)) if event.name.as_deref().is_some_and(|n| n == *name) => Asks::Renew,
            Some(None) => Asks::Count,
            _ => Asks::Nothing,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Asks {
    Nothing,
    Count,
    /// New watches, then a count.
    Renew,
}

/// Not in the thread that serves the bus: a disk may take its time.
async fn look_at(data_home: &Path) -> Result<Places, String> {
    let data_home = data_home.to_path_buf();
    tokio::task::spawn_blocking(move || places(&data_home))
        .await
        .map_err(|e| format!("looking: {e}"))
}

/// Follows `data_home/Trash/files` until something fails.
pub async fn follow(
    data_home: PathBuf,
    entries: watch::Sender<Option<u32>>,
    errors: ErrorSink,
    backend: Backend,
) -> SourceResult {
    let files = data_home.join("Trash/files");
    let mut watching = Watching {
        data_home,
        backend,
        inotify: None,
        held: Vec::new(),
    };
    let mut renew = true;
    // `None`: they are not all watched.
    let mut known = None;
    let mut look = Instant::now() + FALLBACK;
    let mut due = Some(Instant::now());
    let mut earliest = Instant::now();
    loop {
        if std::mem::take(&mut renew) {
            // Before the watches: what changes in between is seen at the next look.
            let before = look_at(&watching.data_home).await?;
            known = match watching.renew() {
                Ok(()) => {
                    errors.clear("trash");
                    Some(before)
                }
                Err(e) => {
                    errors.report("trash", &format!("inotify: {e}, counting every 15 s"));
                    None
                }
            };
            look = Instant::now() + FALLBACK;
        }
        let asks = tokio::select! {
            event = watching.next() => watching.read(&event?),
            () = sleep_until(look) => {
                look = Instant::now() + FALLBACK;
                if known == Some(look_at(&watching.data_home).await?) {
                    Asks::Nothing
                } else {
                    Asks::Renew
                }
            }
            () = sleep_until(due.unwrap_or_else(Instant::now)), if due.is_some() => {
                due = None;
                let started = Instant::now();
                let (files, count) = (files.clone(), backend.count);
                let found = tokio::task::spawn_blocking(move || count(&files))
                    .await
                    .map_err(|e| format!("counting: {e}"))?;
                earliest = Instant::now() + started.elapsed() * PAUSE;
                entries.send_if_modified(|entries| entries.replace(found) != Some(found));
                Asks::Nothing
            }
        };
        renew = asks == Asks::Renew;
        if asks != Asks::Nothing && due.is_none() {
            due = Some(earliest.max(Instant::now() + REST));
        }
    }
}
