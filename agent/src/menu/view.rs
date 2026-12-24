//! Holds the name that tells KDE that there is a menu bar.
//!
//! While somebody has it, applications give their menus away instead of showing
//! them in their windows. So it must go when the last bar goes, in whatever way
//! that happens.

use std::collections::{HashMap, HashSet, VecDeque};
use std::pin::Pin;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use futures_util::StreamExt;
use serde::Serialize;
use tokio::sync::{mpsc, oneshot};
use tokio::task::AbortHandle;
use tokio::time::{Instant, sleep, timeout};
use zbus::fdo::{self, DBusProxy, RequestNameFlags, RequestNameReply};
use zbus::names::{BusName, UniqueName, WellKnownName};
use zbus::zvariant::DynamicType;
use zbus::{Connection, Message};

pub const VIEW_NAME: &str = "org.kde.kappmenuview";
/// Most holds at a time.
pub const HOLDS: usize = 16;
/// Tokens of a caller that were released, the newest.
const RELEASED: usize = 64;
/// Callers that are remembered.
const CALLERS: usize = 64;

const REGISTRAR: &str = "com.canonical.AppMenu.Registrar";
const CALL_LIMIT: Duration = Duration::from_millis(500);
/// For the bus itself.
const BUS_LIMIT: Duration = Duration::from_secs(2);
/// Before a caller is followed again that could not be.
const FOLLOW_AGAIN: Duration = Duration::from_secs(1);
/// For the registrar, once its module is loaded.
const REGISTRAR_LIMIT: Duration = Duration::from_secs(2);

/// What a caller holds. It ends with the caller's connection.
#[derive(Debug)]
struct Caller {
    tokens: HashSet<String>,
    /// These never hold again: zbus may run a release before its hold.
    released: VecDeque<String>,
    follower: AbortHandle,
}

impl Drop for Caller {
    fn drop(&mut self) {
        self.follower.abort();
    }
}

/// Whether the name is wanted. The answer: whether the bus has noted it.
pub struct Wish {
    wanted: bool,
    noted: oneshot::Sender<Result<(), String>>,
}

#[derive(Debug)]
struct Holds {
    callers: HashMap<String, Caller>,
    wishes: mpsc::UnboundedSender<Wish>,
}

impl Holds {
    fn count(&self) -> usize {
        self.callers
            .values()
            .map(|caller| caller.tokens.len())
            .sum()
    }

    /// Sent while the list is locked, so the last wish is that of the list.
    fn wish(&self) -> oneshot::Receiver<Result<(), String>> {
        let (noted, answer) = oneshot::channel();
        let wanted = self.count() > 0;
        let _ = self.wishes.send(Wish { wanted, noted });
        answer
    }

    fn release(&mut self, caller: &str, token: &str) {
        let held = self
            .callers
            .get_mut(caller)
            .is_some_and(|caller| caller.tokens.remove(token));
        if held && self.count() == 0 {
            drop(self.wish());
        }
    }
}

/// Who wants the name.
#[derive(Clone, Debug)]
pub struct View {
    session: Connection,
    holds: Arc<Mutex<Holds>>,
}

fn check(token: &str) -> fdo::Result<()> {
    let fits = |c: char| c.is_ascii_alphanumeric() || "._-".contains(c);
    if (1..=64).contains(&token.len()) && token.chars().all(fits) {
        Ok(())
    } else {
        Err(fdo::Error::InvalidArgs("no token".to_string()))
    }
}

impl View {
    #[must_use]
    pub fn new(session: Connection) -> (Self, mpsc::UnboundedReceiver<Wish>) {
        let (wishes, receiver) = mpsc::unbounded_channel();
        let holds = Holds {
            callers: HashMap::new(),
            wishes,
        };
        let holds = Arc::new(Mutex::new(holds));
        (Self { session, holds }, receiver)
    }

    fn lock(&self) -> MutexGuard<'_, Holds> {
        self.holds.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The caller's entry; a new one is followed to its end.
    fn entry<'a>(&self, holds: &'a mut Holds, caller: &str) -> &'a mut Caller {
        holds.callers.entry(caller.to_string()).or_insert_with(|| {
            let (view, name) = (self.clone(), caller.to_string());
            let follower = tokio::spawn(async move {
                view.until_gone(&name).await;
                let mut holds = view.lock();
                let held = holds.count();
                holds.callers.remove(&name);
                if held > 0 && holds.count() == 0 {
                    drop(holds.wish());
                }
            });
            Caller {
                tokens: HashSet::new(),
                released: VecDeque::new(),
                follower: follower.abort_handle(),
            }
        })
    }

    /// Returns when the caller's connection has ended, and never before: a bar
    /// does not ask for its hold again.
    async fn until_gone(&self, caller: &str) {
        let mut said = false;
        while let Err(e) = self.follow_caller(caller).await {
            if !said {
                eprintln!("macosglass-agent: menu bar: {e}");
            }
            said = true;
            sleep(FOLLOW_AGAIN).await;
        }
    }

    async fn follow_caller(&self, caller: &str) -> zbus::Result<()> {
        let bus = DBusProxy::new(&self.session).await?;
        let filter = [(0, caller)];
        let changes = bus.receive_name_owner_changed_with_args(&filter).await;
        // Only now: it may have gone before anybody listened. Also when the bus
        // lets nobody listen.
        let name = BusName::from(UniqueName::try_from(caller)?);
        if !bus.name_has_owner(name).await? {
            return Ok(());
        }
        let mut changes = changes?;
        while let Some(change) = changes.next().await {
            if change.args()?.new_owner().is_none() {
                break;
            }
        }
        Ok(())
    }

    /// Answers when the bus has said that the name is ours or will be.
    pub async fn hold(&self, caller: &str, token: &str) -> fdo::Result<()> {
        check(token)?;
        let noted = {
            let mut holds = self.lock();
            let known = holds.callers.get(caller);
            if known.is_some_and(|known| known.released.iter().any(|old| old == token)) {
                return Ok(());
            }
            let held = known.is_some_and(|known| known.tokens.contains(token));
            if !held
                && (holds.count() >= HOLDS || (known.is_none() && holds.callers.len() >= CALLERS))
            {
                let error = "too many menu bars".to_string();
                return Err(fdo::Error::LimitsExceeded(error));
            }
            let entry = self.entry(&mut holds, caller);
            entry.tokens.insert(token.to_string());
            holds.wish()
        };
        let noted = noted.await;
        noted
            .unwrap_or_else(|_| Err("the agent ends".to_string()))
            .map_err(|error| {
                self.lock().release(caller, token);
                fdo::Error::Failed(error)
            })
    }

    /// Ends the hold for good, also one that has yet to come.
    pub fn release(&self, caller: &str, token: &str) -> fdo::Result<()> {
        check(token)?;
        let mut holds = self.lock();
        if holds.callers.contains_key(caller) || holds.callers.len() < CALLERS {
            let entry = self.entry(&mut holds, caller);
            if !entry.released.iter().any(|old| old == token) {
                entry.released.push_back(token.to_string());
            }
            if entry.released.len() > RELEASED {
                entry.released.pop_front();
            }
        }
        holds.release(caller, token);
        Ok(())
    }
}

async fn ask<B>(session: &Connection, to: [&str; 4], body: &B) -> Result<Message, String>
where
    B: Serialize + DynamicType,
{
    let [service, path, interface, method] = to;
    let call = session.call_method(Some(service), path, Some(interface), method, body);
    match timeout(CALL_LIMIT, call).await {
        Ok(answer) => answer.map_err(|e| format!("{service}: {e}")),
        Err(_) => Err(format!("{service}: no answer")),
    }
}

async fn has_registrar(session: &Connection) -> bool {
    let bus = "org.freedesktop.DBus";
    let to = [bus, "/org/freedesktop/DBus", bus, "NameHasOwner"];
    let answer = ask(session, to, &(REGISTRAR,)).await;
    answer.is_ok_and(|answer| answer.body().deserialize().unwrap_or(false))
}

/// Has KDE's module for menus loaded. An empty text: applications can say what
/// their menus are.
async fn prepare(session: Connection) -> String {
    let mut error = String::new();
    if !has_registrar(&session).await {
        let to = ["org.kde.kded6", "/kded", "org.kde.kded6", "loadModule"];
        let answer = ask(&session, to, &("appmenu",)).await;
        let loaded = answer.map(|answer| answer.body().deserialize().unwrap_or(false));
        let start = Instant::now();
        error = match loaded {
            Err(error) => error,
            Ok(false) => "KDE does not load its module appmenu".to_string(),
            Ok(true) => loop {
                if has_registrar(&session).await {
                    break String::new();
                }
                if start.elapsed() > REGISTRAR_LIMIT {
                    break "KDE's module appmenu takes no menus".to_string();
                }
                sleep(Duration::from_millis(50)).await;
            },
        };
    }
    let module = "org.kde.kappmenu";
    let _ = ask(&session, [module, "/KAppMenu", module, "reconfigure"], &()).await;
    error
}

async fn request(bus: &DBusProxy<'_>, name: &WellKnownName<'_>) -> Result<(), String> {
    // No flags, since two different ones have nothing in common: the request
    // waits behind another owner, and nobody can take the name away.
    let none = RequestNameFlags::AllowReplacement & RequestNameFlags::ReplaceExisting;
    let call = bus.request_name(name.clone(), none);
    match timeout(BUS_LIMIT, call).await {
        Ok(Ok(RequestNameReply::Exists)) => Err("the name is taken".to_string()),
        Ok(Ok(_)) => Ok(()),
        Ok(Err(e)) => Err(e.to_string()),
        Err(_) => Err("the bus does not answer".to_string()),
    }
}

type Preparation = Pin<Box<dyn Future<Output = String> + Send>>;

/// Does what the wishes say, one after the other.
pub async fn follow(
    session: &Connection,
    mut wishes: mpsc::UnboundedReceiver<Wish>,
    errors: mpsc::Sender<String>,
) {
    let start = async {
        let bus = DBusProxy::new(session).await?;
        // Followed before the first request, and never missed so.
        let acquired = bus.receive_name_acquired().await?;
        zbus::Result::Ok((bus, acquired))
    };
    let (bus, mut acquired) = match start.await {
        Ok(started) => started,
        Err(e) => {
            eprintln!("macosglass-agent: menu bar: {e}");
            return;
        }
    };
    let name = WellKnownName::from_static_str_unchecked(VIEW_NAME);
    let mut requested = false;
    let mut preparation: Option<Preparation> = None;
    loop {
        let prepared = async {
            match preparation.as_mut() {
                Some(preparation) => preparation.await,
                None => std::future::pending().await,
            }
        };
        tokio::select! {
            wish = wishes.recv() => {
                let Some(Wish { wanted, noted }) = wish else { return };
                let mut answer = Ok(());
                if wanted && !requested {
                    answer = request(&bus, &name).await;
                    requested = answer.is_ok();
                } else if !wanted && requested {
                    requested = false;
                    preparation = None;
                    let _ = timeout(BUS_LIMIT, bus.release_name(name.clone())).await;
                }
                let _ = noted.send(answer);
            }
            Some(signal) = acquired.next() => {
                let ours = signal.args().is_ok_and(|args| args.name() == VIEW_NAME);
                if ours && requested {
                    preparation = Some(Box::pin(prepare(session.clone())));
                }
            }
            error = prepared => {
                preparation = None;
                let _ = errors.send(error).await;
            }
        }
    }
}
