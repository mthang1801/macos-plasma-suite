//! Programs that opened a camera without PipeWire: inotify on `/dev`, scan of
//! `/proc`.

use std::collections::{HashMap, HashSet};
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use futures_util::StreamExt;
use inotify::{Event, EventMask, EventStream, Inotify, WatchDescriptor, WatchMask, Watches};
use tokio::sync::watch;
use tokio::time::{Instant, Interval, MissedTickBehavior, interval_at, sleep_until};

use super::model::{MAX_STRING, bounded};
use super::refresh::Reader;
use crate::supervisor::{ErrorSink, SourceResult};

/// Daemons that hold cameras on behalf of others.
const IGNORED_DAEMONS: &[&str] = &[
    "pipewire",
    "wireplumber",
    "kwin_wayland",
    "xdg-desktop-portal",
    "xdg-desktop-portal-kde",
    "xdg-desktop-portal-gtk",
];
/// Most programs listed, and most camera nodes watched.
const MAX_USERS: usize = 256;
const MAX_CAMERAS: usize = 64;
/// At least this long from the start of a scan to the next one.
const SCAN_GAP: Duration = Duration::from_millis(250);
/// How often to scan when the `inotify` limit is reached.
const FALLBACK: Duration = Duration::from_secs(5);
/// `add_watch` when the user has no watches left.
const ENOSPC: i32 = 28;

type Users = Vec<(String, String)>;

#[derive(Clone, Debug)]
pub struct CameraConfig {
    pub proc_root: PathBuf,
    pub dev_root: PathBuf,
    /// Only processes of this user are looked at.
    pub uid: u32,
}

/// The system calls of the source, so a test can act like a full inotify limit
/// or count the scans.
#[derive(Clone, Copy, Debug)]
pub struct Backend {
    pub init: fn() -> io::Result<Inotify>,
    pub watch: fn(&mut Watches, &Path, WatchMask) -> io::Result<WatchDescriptor>,
    pub scan: fn(&CameraConfig) -> Vec<(String, String)>,
}

fn add_watch(watches: &mut Watches, path: &Path, mask: WatchMask) -> io::Result<WatchDescriptor> {
    watches.add(path, mask)
}

impl Default for Backend {
    fn default() -> Self {
        Self {
            init: Inotify::init,
            watch: add_watch,
            scan,
        }
    }
}

/// The kernel keeps 15 bytes of a process name.
fn kernel_name(name: &str) -> &[u8] {
    let bytes = name.as_bytes();
    bytes.get(..15).unwrap_or(bytes)
}

fn is_daemon(comm: &str) -> bool {
    let comm = comm.to_lowercase();
    IGNORED_DAEMONS
        .iter()
        .any(|daemon| kernel_name(daemon) == kernel_name(&comm))
}

/// Drops the daemons that hold cameras on behalf of others, and empty names.
/// The kernel cuts process names to 15 bytes, so cut names are compared.
pub fn filter_users(users: Vec<(String, String)>) -> Vec<(String, String)> {
    users
        .into_iter()
        .map(|(comm, device)| {
            (
                bounded(comm.trim(), MAX_STRING),
                bounded(&device, MAX_STRING),
            )
        })
        .filter(|(comm, _)| !comm.is_empty() && !is_daemon(comm))
        .take(MAX_USERS)
        .collect()
}

/// `video<N>`
fn is_camera_name(name: &OsStr) -> bool {
    name.to_str()
        .and_then(|name| name.strip_prefix("video"))
        .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

/// The process's name and the first camera it holds.
fn holder(config: &CameraConfig, process: &Path) -> Option<(String, String)> {
    if fs::metadata(process).ok()?.uid() != config.uid {
        return None;
    }
    let comm = fs::read(process.join("comm")).ok()?;
    // The kernel may cut a name in the middle of a character.
    let comm = String::from_utf8_lossy(&comm).replace(char::REPLACEMENT_CHARACTER, "");
    let comm = comm.trim();
    if comm.is_empty() || is_daemon(comm) {
        return None;
    }
    let device = fs::read_dir(process.join("fd")).ok()?.find_map(|fd| {
        let target = fs::read_link(fd.ok()?.path()).ok()?;
        let is_camera = target.parent() == Some(&config.dev_root)
            && target.file_name().is_some_and(is_camera_name);
        is_camera.then_some(target)
    })?;
    Some((comm.to_string(), device.to_string_lossy().into_owned()))
}

/// One scan of `/proc`: `(comm, device path)` of every process that holds a
/// `video<N>` node of `dev_root`, already filtered.
pub fn scan(config: &CameraConfig) -> Vec<(String, String)> {
    let Ok(entries) = fs::read_dir(&config.proc_root) else {
        return Vec::new();
    };
    let mut processes: Vec<(u32, PathBuf)> = entries
        .filter_map(|entry| {
            let entry = entry.ok()?;
            let pid = entry.file_name().to_str()?.parse().ok()?;
            Some((pid, entry.path()))
        })
        .collect();
    processes.sort_unstable();

    let mut users: Users = Vec::new();
    let mut names = HashSet::new();
    for (_, process) in processes {
        if let Some((comm, device)) = holder(config, &process)
            && names.insert(comm.clone())
        {
            users.push((comm, device));
        }
    }
    filter_users(users)
}

/// The watches on `/dev` and on its cameras.
struct Cameras {
    events: EventStream<[u8; 4096]>,
    watches: Watches,
    dev_root: PathBuf,
    dev_watch: Option<WatchDescriptor>,
    watched: HashMap<OsString, WatchDescriptor>,
    backend: Backend,
}

impl Cameras {
    fn new(dev_root: PathBuf, backend: Backend) -> io::Result<Self> {
        let inotify = (backend.init)()?;
        let watches = inotify.watches();
        Ok(Self {
            events: inotify.into_event_stream([0; 4096])?,
            watches,
            dev_root,
            dev_watch: None,
            watched: HashMap::new(),
            backend,
        })
    }

    /// Watches `/dev` and every camera there is now, and forgets those that
    /// are gone. Returns whether a camera is watched for the first time.
    /// An error means a watch is missing because of the limit, or `/dev`
    /// cannot be watched at all.
    async fn sync(&mut self) -> io::Result<bool> {
        if self.dev_watch.is_none() {
            let mask =
                WatchMask::CREATE | WatchMask::DELETE | WatchMask::ATTRIB | WatchMask::MOVED_TO;
            self.dev_watch = Some((self.backend.watch)(
                &mut self.watches,
                &self.dev_root,
                mask,
            )?);
        }

        let mut present = HashSet::new();
        let mut entries = tokio::fs::read_dir(&self.dev_root).await?;
        while let Some(entry) = entries.next_entry().await? {
            if is_camera_name(&entry.file_name()) && present.len() < MAX_CAMERAS {
                present.insert(entry.file_name());
            }
        }
        let watches = &mut self.watches;
        self.watched.retain(|name, watch| {
            let keep = present.contains(name);
            if !keep {
                // Fails when the kernel has removed it with the node.
                let _ = watches.remove(watch.clone());
            }
            keep
        });

        let mut new = false;
        let mut limit = None;
        for name in present {
            let path = self.dev_root.join(&name);
            // For a node already watched this returns the same watch. A
            // refusal (udev has not yet granted access) is tried again on the
            // next change in `/dev`.
            let mask = WatchMask::OPEN | WatchMask::CLOSE;
            match (self.backend.watch)(&mut self.watches, &path, mask) {
                Ok(watch) => match self.watched.insert(name, watch.clone()) {
                    Some(old) if old == watch => {}
                    Some(old) => {
                        let _ = self.watches.remove(old);
                        new = true;
                    }
                    None => new = true,
                },
                Err(e) if e.raw_os_error() == Some(ENOSPC) => limit = Some(e),
                Err(_) => {}
            }
        }
        limit.map_or(Ok(new), Err)
    }

    async fn next_event(&mut self) -> Result<Event<OsString>, String> {
        match self.events.next().await {
            Some(Ok(event)) => Ok(event),
            Some(Err(e)) => Err(format!("inotify: {e}")),
            None => Err("inotify ended".to_string()),
        }
    }

    /// Whether the event means the watches must be brought up to date, and
    /// whether it means a scan.
    fn read_event(&self, event: &Event<OsString>) -> (bool, bool) {
        // Events were lost: anything may have happened.
        if event.mask.contains(EventMask::Q_OVERFLOW) {
            return (true, true);
        }
        if self.dev_watch.as_ref() == Some(&event.wd) {
            let camera = event.name.as_deref().is_some_and(is_camera_name);
            return (camera, camera && event.mask.contains(EventMask::DELETE));
        }
        let used = event
            .mask
            .intersects(EventMask::OPEN | EventMask::CLOSE_WRITE | EventMask::CLOSE_NOWRITE);
        (false, used)
    }
}

/// The watches, or the timer that stands in for them.
struct Watching {
    cameras: Option<Cameras>,
    /// Set while the `inotify` limit keeps a watch away.
    fallback: Option<Interval>,
    dev_root: PathBuf,
    backend: Backend,
    errors: ErrorSink,
}

impl Watching {
    /// Brings the watches up to date. Returns whether a camera is watched for
    /// the first time.
    async fn sync(&mut self) -> Result<bool, String> {
        let result = match &mut self.cameras {
            Some(cameras) => cameras.sync().await,
            None => match Cameras::new(self.dev_root.clone(), self.backend) {
                Ok(cameras) => self.cameras.insert(cameras).sync().await,
                Err(e) => Err(e),
            },
        };
        match result {
            Ok(new) => {
                self.fallback = None;
                self.errors.clear("camera");
                Ok(new)
            }
            // Without an instance, or without watches: look every few seconds.
            Err(e) if self.cameras.is_none() || e.raw_os_error() == Some(ENOSPC) => {
                let message = format!("inotify: {e}, scanning every 5 s");
                self.errors.report("camera", &message);
                self.fallback.get_or_insert_with(|| {
                    let mut timer = interval_at(Instant::now() + FALLBACK, FALLBACK);
                    timer.set_missed_tick_behavior(MissedTickBehavior::Delay);
                    timer
                });
                Ok(false)
            }
            Err(e) => Err(format!("watching {}: {e}", self.dev_root.display())),
        }
    }

    /// Returns whether to scan.
    async fn on_event(&mut self, event: Event<OsString>) -> Result<bool, String> {
        let Some(cameras) = &self.cameras else {
            return Ok(false);
        };
        let (sync, scan) = cameras.read_event(&event);
        Ok(if sync {
            self.sync().await? || scan
        } else {
            scan
        })
    }
}

async fn publish(
    config: &CameraConfig,
    backend: Backend,
    users: &watch::Sender<Users>,
    first: &mut bool,
) -> SourceResult {
    let (config, scan) = (config.clone(), backend.scan);
    let found = tokio::task::spawn_blocking(move || scan(&config))
        .await
        .map_err(|e| format!("scan: {e}"))?;
    if std::mem::take(first) {
        users.send_replace(found);
    } else {
        users.send_if_modified(|current| {
            let changed = *current != found;
            *current = found;
            changed
        });
    }
    Ok(())
}

// Each takes one field, so the loop can wait for both.

async fn next_event(cameras: &mut Option<Cameras>) -> Result<Event<OsString>, String> {
    match cameras {
        Some(cameras) => cameras.next_event().await,
        None => std::future::pending().await,
    }
}

async fn next_tick(fallback: &mut Option<Interval>) {
    match fallback {
        Some(timer) => {
            timer.tick().await;
        }
        None => std::future::pending().await,
    }
}

/// Watches the cameras until something fails; answers `refresh` with a scan.
pub(crate) async fn follow(
    config: CameraConfig,
    users: watch::Sender<Users>,
    errors: ErrorSink,
    backend: Backend,
    mut refresh: Option<Reader>,
) -> SourceResult {
    let mut watching = Watching {
        cameras: None,
        fallback: None,
        dev_root: config.dev_root.clone(),
        backend,
        errors,
    };
    watching.sync().await?;

    let mut latest = refresh.as_ref().map_or(0, Reader::latest);
    // A camera opened before now gives no event, so scan at the start.
    let mut dirty = true;
    let mut first = true;
    let mut next_scan = Instant::now();
    loop {
        tokio::select! {
            event = next_event(&mut watching.cameras) => dirty |= watching.on_event(event?).await?,
            () = next_tick(&mut watching.fallback) => {
                watching.sync().await?;
                dirty = true;
            }
            number = async {
                match refresh.as_mut() {
                    Some(refresh) => refresh.requested().await,
                    None => std::future::pending().await,
                }
            } => {
                latest = number;
                dirty = true;
            }
            () = sleep_until(next_scan), if dirty => {
                dirty = false;
                next_scan = Instant::now() + SCAN_GAP;
                publish(&config, backend, &users, &mut first).await?;
                if let Some(refresh) = &refresh {
                    refresh.answer(latest);
                }
            }
        }
    }
}

/// Watches the cameras and sends the users each time they change.
pub async fn run(
    config: CameraConfig,
    users: watch::Sender<Vec<(String, String)>>,
    errors: ErrorSink,
) -> SourceResult {
    run_with(config, users, errors, Backend::default()).await
}

/// [`run`] with other system calls.
pub async fn run_with(
    config: CameraConfig,
    users: watch::Sender<Vec<(String, String)>>,
    errors: ErrorSink,
    backend: Backend,
) -> SourceResult {
    follow(config, users, errors, backend, None).await
}
