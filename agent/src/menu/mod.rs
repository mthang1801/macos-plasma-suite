//! Menus of applications (`com.canonical.dbusmenu`), for the Top Bar.
//!
//! Which calls an application gets, and in which order, is that of
//! `appmenu_bridge.py`: applications fill their menus at different moments.

pub mod bus;
pub mod files;
pub mod layout;
pub mod view;
pub mod wire;

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use serde_json::{Value as Json, json};
use tokio::sync::Mutex;
use tokio::time::{sleep, timeout};
use zbus::zvariant::{DynamicType, Endian, Value};
use zbus::{Connection, Message};

use wire::Node;

const DBUS_MENU: &str = "com.canonical.dbusmenu";
/// Largest answer that is read.
const MAX_BODY: usize = 4 * 1024 * 1024;
/// A larger one is read on another thread: it takes milliseconds.
const SMALL_BODY: usize = 64 * 1024;
/// Every level of a menu.
const FULL: i32 = -1;

const fn ms(milliseconds: u64) -> Duration {
    Duration::from_millis(milliseconds)
}

const SHOW_LIMIT: Duration = ms(500);
const LAYOUT_LIMIT: Duration = ms(700);
const SETTINGS_LIMIT: Duration = ms(600);
const SEARCH_LIMIT: Duration = ms(900);
const OPENED_LIMIT: Duration = ms(400);
const CLICK_LIMIT: Duration = ms(700);
/// What an application gets to change its menu.
const PAUSE: Duration = ms(40);

/// Asks applications for their menus.
#[derive(Debug)]
struct Menus {
    session: Connection,
    /// One answer is read at a time, so that their memory does not add up.
    reading: Mutex<()>,
}

/// The menu of one application.
struct Menu<'a> {
    menus: &'a Menus,
    service: &'a str,
    path: &'a str,
}

type Asked<T> = Result<T, String>;

fn document(answer: Asked<Json>) -> String {
    answer
        .unwrap_or_else(|error| json!({"ok": false, "error": error}))
        .to_string()
}

impl Menu<'_> {
    async fn call<B>(&self, method: &str, body: &B, limit: Duration) -> Asked<Message>
    where
        B: Serialize + DynamicType,
    {
        let session = &self.menus.session;
        let call =
            session.call_method(Some(self.service), self.path, Some(DBUS_MENU), method, body);
        match timeout(limit, call).await {
            Ok(answer) => answer.map_err(|e| e.to_string()),
            Err(_) => Err(format!("{method}: no answer in {} ms", limit.as_millis())),
        }
    }

    /// Whether the menu has changed. `false` also without an answer.
    async fn about_to_show(&self, id: i32) -> bool {
        let answer = self.call("AboutToShow", &(id,), SHOW_LIMIT).await;
        answer.is_ok_and(|answer| answer.body().deserialize().unwrap_or(false))
    }

    async fn event(&self, id: i32, event: &str, limit: Duration) -> Asked<()> {
        let now = SystemTime::now().duration_since(UNIX_EPOCH);
        let now = now.map_or(0, |now| u32::try_from(now.as_secs()).unwrap_or(0));
        let body = (id, event, Value::from(""), now);
        self.call("Event", &body, limit).await.map(drop)
    }

    async fn layout(&self, id: i32, depth: i32, limit: Duration) -> Asked<(u32, Node)> {
        let names: &[&str] = &[];
        let answer = self.call("GetLayout", &(id, depth, names), limit).await?;
        let body = answer.body();
        if body.signature().to_string_no_parens() != wire::SIGNATURE {
            return Err("the answer is no menu".to_string());
        }
        if body.len() > MAX_BODY {
            return Err("the menu is too large".to_string());
        }
        let read = move || {
            let big_endian = matches!(body.data().context().endian(), Endian::Big);
            wire::read(body.data().bytes(), big_endian)
        };
        let _turn = self.menus.reading.lock().await;
        if answer.body().len() <= SMALL_BODY {
            return read();
        }
        let read = tokio::task::spawn_blocking(read).await;
        read.unwrap_or_else(|e| Err(e.to_string()))
    }

    /// The layout of a menu that is about to be shown.
    async fn shown(&self, id: i32, depth: i32) -> Asked<(u32, Node)> {
        let changed = self.about_to_show(id).await;
        let first = self.layout(id, depth, LAYOUT_LIMIT).await?;
        if !changed && !first.1.children.is_empty() {
            return Ok(first);
        }
        sleep(PAUSE).await;
        self.layout(id, depth, LAYOUT_LIMIT).await
    }

    async fn top_level(&self) -> Asked<Json> {
        let (revision, root) = self.shown(0, 1).await?;
        Ok(layout::top_level(revision, &root))
    }

    async fn submenu(&self, id: i32) -> Asked<Json> {
        let (mut revision, mut root) = self.shown(id, 2).await?;
        // Some fill a menu only once it is open.
        if root.children.is_empty() && self.event(id, "opened", OPENED_LIMIT).await.is_ok() {
            sleep(PAUSE).await;
            (revision, root) = self.layout(id, 2, LAYOUT_LIMIT).await?;
        }
        Ok(layout::submenu(revision, id, &root))
    }

    async fn trigger(&self, id: i32) -> Asked<Json> {
        self.event(id, "clicked", CLICK_LIMIT).await?;
        Ok(json!({"ok": true, "triggered": id}))
    }

    /// Whether there is an application to ask.
    fn is_named(&self) -> bool {
        !self.service.is_empty() && !self.path.is_empty()
    }

    async fn search(&self, query: &str, limit: u32) -> Asked<Json> {
        if query.trim().is_empty() || !self.is_named() {
            return Ok(json!({"ok": true, "items": []}));
        }
        let root = match self.layout(0, FULL, SEARCH_LIMIT).await {
            Ok((_, root)) => root,
            Err(_) => self.layout(0, 4, SEARCH_LIMIT).await?.1,
        };
        Ok(layout::search(&root, query, limit))
    }

    async fn find_settings(&self) -> Asked<Json> {
        if !self.is_named() {
            return Ok(json!({"ok": true, "item": null}));
        }
        let (_, root) = self.layout(0, 2, SETTINGS_LIMIT).await?;
        Ok(layout::find_settings(&root))
    }
}
