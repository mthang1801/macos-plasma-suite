# R5a: Paged Notification History · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.
>
> - Tasks 1 to 5: Claude Sonnet 5.6 (high) writes the RED tests, then the code. From Task 6 on: Gemini Helium xhigh, fallback Claude Sonnet 5.6 (high).
> - Gemini Neon xhigh reviews this plan before Task 1, and each slice (Tasks 1–2, 3–5, 6–7) before acceptance.
> - Claude confirms every RED and GREEN with its own run, and commits after the owner's OK.

**Status:** approved by the owner on 2026-12-23. In progress.

**Goal:** The Notification Center shows up to 5,000 stored messages page by page, its memory does not depend on how many there are, and links in a message open with one click.

**Architecture:** A new `history` module in `macosglass-agent` follows Plasma's notifications and stores them in SQLite. The Center asks it for pages over D-Bus and holds at most 150 messages of one open group. Badge, buttons and closing stay with Plasma's own model. Without the agent the Center works as it does today.

**Tech Stack:** Rust 2024 (`tokio`, `zbus` 5, new: `rusqlite` with `bundled`), QML (Qt 6.10, Plasma 6.7), `qmltestrunner`, `tests/bench`.

**Spec:** [`../specs/2026-12-23-notification-history-design.md`](../specs/2026-12-23-notification-history-design.md). Points 9 and 10 of its §2 belong to R5b and are not part of this plan.

## Global Constraints

- **TDD for every task (owner's rule):** the test first, seen failing for the stated reason, then the code. The RED output goes into the task report. No production code without a failing test.
- **Benchmark (owner's rule):** Task 7 measures every row of the spec's §8 that belongs to R5a. Both READMEs get the numbers in the same push as the feature.
- Hard rule: features stay the same or better, no crash, no hidden bug, no memory leak.
- Branch `feat/notification-history` from `main`. Nothing under `plasmoids/island`, `island-ai/` or `continuity/` changes.
- Limits: 100 messages at first, then 50 loaded and 50 dropped, at most 150 held. Groups 50 at a time, at most 500. 5,000 messages stored. 7 days by default, 0 to 30. `Changed` at most every 250 ms. Undo 5 s in the Center, 8 s in the agent.
- Files: `$XDG_DATA_HOME/macos-plasma-suite/history/history.db`, directory 0700, files 0600.
- Message text never appears in a log, an error or `LastError`.
- Rust lints of the crate stay: no `unsafe`, no `unwrap`, `expect` or indexing outside tests. SQLite runs on a thread of its own, never on the runtime's thread.
- QML: no `delete` on plain objects, `Map`/`Set` for bookkeeping, no timer or process while the panel is closed (exception: the 5 s of Undo and the closing that follows).
- Agents never commit, push or run `rm -rf`, and never touch the owner's live session or notifications.

## Review Focus

1. **`plasmashell` restarts:** Plasma numbers its notifications from 1 again. A button or × of an old card must never act on a new message. Task 2 `numbers_are_cleared_when_plasma_restarts`, Task 4 `test_old_number_is_not_used`.
2. **A message arrives or is replaced between "Clear All" and the end of Undo:** it stays, whatever the user does. Task 1 `clearing_spares_what_comes_later`, Task 4 `test_replaced_during_undo_stays`.
3. **A message is replaced or deleted while its page is on the way, or the read messages expire:** no message twice, none lost, no jump, no empty group. Task 3 `test_replaced_while_loading`, `test_held_range_is_gone`.
4. **The disk is full or the database is damaged:** the Center shows Plasma's list, never an empty panel. Task 1 `full_disk_is_an_error`, `damaged_file_is_set_aside`, Task 2 `a_failed_write_is_reported_and_recovers`, Task 4 `test_falls_back`.
5. **The user drags the scroll bar to the end, or flicks fast up to the header of a group:** one request at a time, the end is reached, the read card stays. Task 5 `test_drag_to_the_end`, `test_flick_to_the_header`.

## File Structure

| File | Responsibility |
|---|---|
| `agent/src/history/store.rs` (new) | SQLite: schema, rows, pages, deleting, retention. Synchronous, no D-Bus |
| `agent/src/history/watcher.rs` (new) | what Plasma says → `Event`s, in the order of the bus |
| `agent/src/history/settings.rs` (new) | which apps Plasma keeps out of the history; icon of an app; cutting text |
| `agent/src/history/worker.rs` (new) | the store's thread: waiting events, commands, timers, `Ready` |
| `agent/src/history/bus.rs`, `mod.rs` (new) | the object `History1`; starts and stops the parts |
| `agent/src/main.rs`, `lib.rs` | start the module; `--history-dir DIR`, `--plasma-config DIR` for tests |
| `plasmoids/notifications/contents/ui/HistoryPager.qml` (new) | which rows are loaded; no D-Bus, no view |
| `…/HistorySource.qml` (new) | the D-Bus side; the only file that needs Plasma's D-Bus module |
| `…/PlasmaRows.qml` (new) | today's grouped model and its functions, moved out of the controller unchanged |
| `…/MessageLinks.js` (new) | addresses in a message; web version of an app |
| `…/NotificationsController.qml` | chooses the source, adds the buttons, closes in Plasma, Undo |
| `…/NotificationCenterContent.qml` | near the edge → load; pinned header; "↑ N new"; Undo bar; link buttons |
| `…/config/configGeneral.qml` | days to keep |
| `tests/qml/tst_HistoryPager.qml`, `tst_HistoryController.qml`, `tst_MessageLinks.qml` (new), `fake_agent.py`, `tst_NotificationCenter.qml`, `tst_NotificationRows.qml` | unit tests |
| `tests/bench/history.py`, `test_history.sh` (new), `drivers/notifications.qml`, `burst.py`, `session.sh`, `measure.sh` | benchmark in a real `plasmashell` |

## Contract

**Rust, `store.rs`:**

```rust
pub enum Event { Owner { bus_id: String, name: String }, Notify(Incoming), Closed(u32) }
pub struct Incoming { pub plasma_id: u32, pub replaces: bool, pub app: String, pub app_name: String,
    pub desktop_entry: String, pub icon: String, pub summary: String, pub body: String,
    pub critical: bool, pub time_ms: i64 }
#[derive(Serialize)] #[serde(rename_all = "camelCase")]
pub struct Message { pub id: i64, pub plasma_id: u32, pub app: String, pub app_name: String,
    pub desktop_entry: String, pub icon: String, pub summary: String, pub body: String,
    pub critical: bool, pub time_ms: i64, pub created_ms: i64 }
#[derive(Serialize)] pub struct Group { pub app: String, pub name: String, pub count: u32, pub newest: Message }
#[derive(Serialize)] pub struct Groups { pub groups: Vec<Group>, pub total: u32, pub messages: u32 } // all groups, all messages
#[derive(Serialize)] pub struct Page { pub messages: Vec<Message>, pub newer: u32, pub older: u32 }  // rows outside the page
#[derive(Clone, Copy)] pub struct Position { pub time_ms: i64, pub id: i64 }          // (0, 0): from the newest

impl Store {
    pub fn open(dir: &Path, now_ms: i64) -> Result<Store, String>;
    pub fn apply(&mut self, events: &[Event], now_ms: i64) -> Result<bool, String>;   // in order, one transaction, then retention; true: a visible row changed
    pub fn groups(&self, limit: u32) -> Result<Groups, String>;
    pub fn page(&self, app: &str, at: Position, newer: bool, inclusive: bool, limit: u32) -> Result<Page, String>;
    pub fn count_newer(&self, at: Position) -> Result<u32, String>;                   // of all apps
    pub fn delete(&mut self, id: i64) -> Result<bool, String>;
    pub fn hide(&mut self, app: Option<&str>) -> Result<i64, String>;                 // None: all; a token, 0 when nothing was there
    pub fn undo(&mut self, token: i64) -> Result<bool, String>;
    pub fn purge(&mut self, token: i64) -> Result<(), String>;
    pub fn retention_days(&self) -> u32;
    pub fn set_retention_days(&mut self, days: u32, now_ms: i64) -> Result<(), String>; // 0 empties the store
    pub fn expire(&mut self, now_ms: i64) -> Result<Option<i64>, String>;             // when the next row expires
    pub fn settle(&mut self) -> Result<(), String>;                                   // wal_checkpoint(TRUNCATE), incremental_vacuum
    pub fn probe(&mut self) -> Result<(), String>;                                    // writes and removes 8 KB
}
```

- Table `messages(id INTEGER PRIMARY KEY AUTOINCREMENT, plasma_id, app, app_name, desktop_entry, icon, summary, body, critical, time_ms, created_ms, hidden)`, `hidden` = the token or 0. Indexes `(app, time_ms DESC, id DESC) WHERE hidden = 0`, `(time_ms, id) WHERE hidden = 0`, `(plasma_id) WHERE plasma_id > 0`. Table `meta(key, value)`: days, bus id, owner, time of the damaged copy. `PRAGMA user_version = 1`.
- `app` = (`desktop-entry` without `.desktop`, or else the app name) + `\n` + `x-kde-origin-name`: the grouping Plasma uses today. Control characters are removed from the parts first, so two apps never share a key.
- Order of groups: `time_ms` of the newest message descending, then `name`, then `app`, ascending. Messages: `time_ms`, then `id`, descending; this also decides which message of a group is the newest. `Page.messages` is newest first in both directions.
- **Plasma's numbers:** an `Owner` other than the stored one sets all to 0. 0 never matches. One number belongs to one row at most: a new message takes it from an older row.
- **Replaced message:** it keeps `id` and `created_ms` and gets the new `time_ms`. If its row is hidden, that row is deleted and the new version is added as a new, visible row. If there is no row, it is added.
- **Text** is stored as Plasma passes it on, with its markup. The Center removes the markup, as today. Title, app name and icon are cut at 512 characters, the text at 4,096, never inside a tag or an entity; a cut text ends in `…`.

**D-Bus:** the table in §5 of the spec. JSON of `ListGroups` = `Groups`, of `ListMessages` = `Page`. A `limit` over the maximum is cut to it, 0 gives no rows. Over 30 days, or a number that does not fit an `i64`, is an error. While `Ready` is false every method answers with the error `org.macosglass.Agent.Error.NotReady`.

**QML, `HistoryPager.qml`** (a `QtObject`):

```qml
property var backend: null          // { listGroups(limit, cb), listMessages(app, timeMs, id, newer, inclusive, limit, cb), countNewer(timeMs, id, cb) }
                                    // cb(result), null when it failed
property bool active: false         // false frees every row
property bool viewAtTop: true       // set by the view: the list is at its very beginning
readonly property bool following    // viewAtTop, and the open group shows its newest message
readonly property bool loading      // active, and no answer yet
readonly property string openApp    // key of the open group, ""
readonly property int newer         // messages of the open group above the held ones
readonly property int newCount      // new messages of all apps since the list was last following
signal rowsReady()                  // the answer to something the user did: show it now
signal rowsChanged()                // something arrived: show it soon
signal failed()
function entries()                  // for NotificationRows: "g:<app>" rows, "h:<id>" rows, in display order
function toggle(app)                // the old group stays until the new one's page is here; then both change in one step
function loadOlder()                // more messages of the open group, downwards
function loadNewer()                // the same, upwards
function loadMoreGroups()
function toNewest()                 // the button: newest groups, newest 100 of the open group
function reload()                   // brings back what was dropped, without moving anything; after Undo or a failed Delete
function drop(key)                  // a row the user has just deleted; "" = all
function changed()                  // the agent's Changed signal
```

A group with one message is a single card, as today, and is never "open": when an open group shrinks to one message, `openApp` becomes "". A closed group of more shows its header and its newest message.

---

### Task 1: The store

**Files:** Create `agent/src/history/store.rs`, `agent/src/history/mod.rs` (only `pub mod store;`). Modify `agent/src/lib.rs`, `agent/Cargo.toml`, `agent/Cargo.lock`. Tests: in `store.rs`.

**Interfaces:** Produces `store.rs` of the contract.

- [x] **Step 1: RED.** Empty functions that return `Err("not written")`, and these tests with a temporary directory and a clock passed in as `now_ms`:
  - `groups_are_ordered_by_time_then_name`: A at 10, then B, then C, both at 20 → B, C, A; counts, `total`, `messages` and the newest message are right; with two messages at the same time the higher `id` is the newest.
  - `pages_follow_time_then_id`: 250 messages with the same `time_ms` in one app; pages of 100, 50, 50, 50 to the end, each from the last row of the page before → 250 different ids in descending order, `older` 150, 100, 50, 0.
  - `pages_upwards_are_newest_first`: `newer = true` from row 200 with limit 50 → rows 150 to 199, newest first, `newer` 149.
  - `inclusive_keeps_the_row_itself`; also when that row is gone: the page starts at the next older one.
  - `a_new_message_does_not_shift_pages`: read page 1, add 5, read page 2 → no id twice, none missing.
  - `replacing_moves_the_row_up`: same `id` and `created_ms`, new `time_ms` and text, count unchanged.
  - `replacing_a_hidden_row_adds_a_new_one`: then `undo` → the other rows are back, the replaced message is there once, with its new text.
  - `events_apply_in_order`: `Notify(1)`, `Closed(1)`, `Owner(new)`, `Notify(1)`, all in one call → one row, the second message, with number 1.
  - `closed_removes_only_that_row`: unknown number → `false`; `Closed(0)` removes nothing although rows have number 0.
  - `new_owner_clears_the_numbers`: the same owner twice keeps them; another name, or the same name on another bus, sets all to 0.
  - `a_number_belongs_to_one_row`: `Notify(7)` twice without `replaces` → two rows, only the newer has number 7.
  - `clearing_spares_what_comes_later`: hide all, add 3 → 3 visible; `purge` leaves these 3; the same with `undo` leaves everything. `hide` without a row → 0.
  - `undo_after_purge_is_false`; `hidden_rows_go_at_the_next_start`: hide, drop the store, open again → gone.
  - `count_newer_counts_all_apps`, hidden rows excluded.
  - `retention_by_age_and_number`: 8 days old goes, 6 days stays; of 5,100 the newest 5,000 stay; `expire` returns the time of the next expiry.
  - `days_zero_empties_and_stores_nothing`, and it removes `history.db.broken`; `days_survive_a_restart`.
  - `clock_set_back`: messages at 100, then 50 → order by `time_ms`, nothing expires early.
  - `deleted_text_is_not_in_the_files`: store `"zebra-4711"`, then each of `delete`, `Closed`, `purge`, `expire`, `set_retention_days(0)`, followed by `settle` → the bytes are in neither `history.db` nor `history.db-wal`, and an emptied database is smaller than 100 KB.
  - `permissions`: directory 0700, database and WAL 0600, also when the umask is 000 (run in a child process).
  - `damaged_file_is_set_aside`: noise as `history.db`, and a valid file with a damaged page in the middle, each with an old `-wal` and `-shm` → opens empty, one `history.db.broken`, nothing of the old WAL comes back; the copy goes 7 days later by `now_ms`.
  - `full_disk_is_an_error`: `PRAGMA max_page_count` as small as the file → `apply` and `probe` are `Err`, the store still reads, and the error text has no message text.
  - `newer_schema_is_left_alone`: `user_version = 99` → `Err`, file unchanged.
- [x] **Step 2:** `cargo test --lib history::store` → every test fails with `not written`.
- [x] **Step 3: GREEN.** `auto_vacuum=INCREMENTAL` (before the first table), WAL, `synchronous=NORMAL`, `secure_delete=ON`, `cache_size=-2048`, `quick_check` when opening. The directory is made with mode 0700, and the database file is created with 0600 before SQLite opens it.
- [x] **Step 4:** `cargo test --lib history::store`, `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check` → all pass.
- [x] **Step 5: Measure** with an ignored test `store_speed`: 5,000 rows, `apply` in batches of 100, `groups(50)`, `page` of 150, `open`. Report median and slowest. Budget: `groups` ≤ 10 ms, `page` ≤ 2 ms, a batch ≤ 20 ms, `open` ≤ 50 ms. A second ignored test `seed_for_bench` fills `$HISTORY_SEED_DIR` with `$HISTORY_SEED_ROWS` rows for Task 7.

### Task 2: Following Plasma, and the D-Bus object

**Files:** Create `watcher.rs`, `settings.rs`, `worker.rs`, `bus.rs`; fill `history/mod.rs`. Modify `main.rs` (options, `HELP`), `lib.rs`, `agent/tests/agent.rs` (`help_names_every_option`), `tests/agent/soak.py`. Tests: in the files, new `agent/tests/history.rs`, new role `plasma` in `agent/tests/fake/services.py`, new `tests/agent/history_parity.py`.

**Interfaces:**
- Consumes: `Store` and `Event` of Task 1; `supervise`, `ErrorSink`; `own_name` in `main.rs` (the object must be on the connection before the name is taken).
- Produces: `org.macosglass.Agent.History1` for Task 4. `pub async fn watcher::follow(waiting: Arc<Waiting>, …) -> SourceResult`, `pub struct Waiting` (the events that wait for the store: `push(Event)`, `take() -> Vec<Event>`), `pub fn history::start(config: HistoryConfig, publisher: HistoryPublisher, calls: …) -> History` with `async fn stop(self)`.

**Plasma's side** (6.7.6, tried on 2026-12-23; the fake `plasma` copies it):

| What | How |
|---|---|
| Register | `RegisterWatcher()` of `org.kde.NotificationManager` at `/org/freedesktop/Notifications`, service `org.freedesktop.Notifications`; only once the name has an owner |
| New or replaced | Plasma calls `Notify(u id, s app_name, u replaces_id, s app_icon, s summary, s body, as actions, a{sv} hints, i timeout)` of `org.kde.NotificationWatcher` at `/NotificationWatcher`; replaced: `replaces_id` = its number |
| Closed by the app, or an action was run | `CloseNotification(u id)` of the same interface **and** the signal `NotificationClosed(u id, u reason)` of `org.freedesktop.Notifications` with reason 3 |
| Dismissed by the user | only the signal, reason 2 |
| Popup expired | only the signal, reason 1; the row stays |
| Names | app names arrive resolved, icons do not |

- [x] **Step 1: RED.** `agent/tests/history.rs` runs the built agent on a private bus with the fake:
  - `stores_what_plasma_shows`: 3 shapes (desktop entry only; app name and origin; critical with icon) → `ListGroups` and `ListMessages` as written in the contract.
  - `keeps_the_order_of_a_burst`: 1,500 messages in one go, every tenth closed right after it was sent → 1,350 rows, ids in the order sent, no closed one left.
  - `expired_stays_dismissed_goes`: reasons 1, 2, 3.
  - `transient_and_excluded_apps_are_not_stored`: hint `transient`; `ShowInHistory=false` under `[Applications][x]` and `[Services][y]` (hint `x-kde-appname`) in `plasmanotifyrc`, also when the file is replaced while the agent runs. A missing file or directory means: nothing is excluded, no error.
  - `numbers_are_cleared_when_plasma_restarts`: stop the fake, start it again, it sends number 1 → the old row 1 has `plasmaId` 0 and survives `NotificationClosed(1, 2)`.
  - `strangers_are_not_believed`: `Notify` and `NotificationClosed` from another connection than the owner's → nothing changes.
  - `plasma_starts_later_than_the_agent`; `agent_restarts_with_the_same_plasma`: the numbers stay.
  - `clear_takes_what_came_before`: 50 messages, `DeleteAll` right behind them → 0 left, one that comes after it stays.
  - `changed_is_coalesced`: 1,000 messages in 2 s → at most 10 signals, one after the last message, and its number equals `Messages`.
  - `undo_within_the_time_and_not_after`: 1 s → `true`, all back; 7 s → `false`.
  - `retention_is_kept`: `SetRetentionDays` 0, 7, 30 work, are signalled and survive a restart; 31 is an error.
  - `not_ready`: read-only directory, or a Plasma without `RegisterWatcher` → `Ready` false, `LastError` says why without text of a message, methods answer `NotReady`; the Services module works on. `Ready` turns true with the first registration and stays while `plasmashell` restarts.
  - `text_reaches_the_disk_at_the_end`: 200 messages, `SIGTERM` at once → all 200 are there at the next start, and no `-wal` is left.
  - `services_module_is_untouched`: all of `tests/agent.rs` still passes.
  - Unit tests: `cut` (512/4,096, `…`, never inside `<a href=…>` or `&amp;`, on a character boundary); `app_key`; icon order: `app_icon`, icon of the `.desktop` file, `IconName` of the `.notifyrc`, `preferences-desktop-notification-bell`; a path is kept only if the file exists; 50,000 app names leave ≤ 512 remembered icons.
  - `waiting_is_bounded`: 20,000 events with nobody taking them → at most 5,000 and 8 MB of text; the oldest `Notify` goes first, then the oldest `Closed`, an `Owner` never, but two in a row become one, also when what stood between them was dropped; the number lost is counted.
  - `a_failed_write_is_reported_and_recovers` (the worker with a store of limited size): `Ready` false after the failed write; still false 60 s later while the limit stands, also with nothing waiting; true again after it is lifted, at the next event or `probe` (every 60 s).
- [x] **Step 2:** `cargo test --test history` → fails, no object at `/org/macosglass/Agent/History`.
- [x] **Step 3: GREEN.**
  - *One order:* the watcher has a bus connection of its own without an object server. One unfiltered `MessageStream` gives calls and signals in the order of the bus (tried on 2026-12-23: 5,000 calls and 500 signals in 0.2 s, three runs, none out of order); it answers the calls itself. The sender must be the current owner of `org.freedesktop.Notifications`. This part never waits for the store: a client that stops reading is thrown off the bus.
  - *Worker:* applies what waits every 100 ms, and always before it answers a command. `settle` runs 2 s after the last deletion, at most 30 s after the first, and at the end. One timer for the next expiry, at least an hour ahead. No other wake-up while nothing arrives and `Ready` is true.
  - *Excluded apps:* time and inode of `plasmanotifyrc` are compared before a batch; no watch on the file.
  - *End:* the worker finishes what waits and is joined, for at most 2 s.
- [x] **Step 4:** `cargo test`, clippy, fmt → all pass, three runs in a row.
- [x] **Step 5: Parity** in the isolated session: `tests/agent/history_parity.py` sends 12 shapes to a real `plasmashell` and compares group key, app name, icon, desktop entry, title and body (both through `cleanNotificationBody`) with what `NotificationsController.readRows()` gives today. RED first with one wrong expectation, then no difference. Intended differences are listed in the file.
- [x] **Step 6: Soak:** `tests/agent/soak.py --history`: 50,000 messages, half of them replaced or closed. RSS ≤ 30 MB and no growth in the second half; database ≤ 10 MB; two threads when idle (the check expects one today); at most 1 clock tick in 10 s of silence.

### Task 3: The pager

**Files:** Create `HistoryPager.qml`, `tests/qml/tst_HistoryPager.qml`.

**Interfaces:** Produces `HistoryPager.qml` of the contract. Independent of Tasks 1 and 2.

**Rules** (they decide every case below):
- One request at a time. A refresh asks for the groups, then for the open group, then for `countNewer`, and shows all of it in one step. A `changed()` during a request causes exactly one refresh afterwards.
- Answers are merged by `id`; the newly fetched row wins. After loading downwards, what is over 150 goes at the top, after loading upwards at the bottom.
- *Following:* groups in the agent's order, the newest messages of the open group. The first group's newest message is remembered as "seen".
- *Not following:* rows and order of groups stay, only the counts change. A known group goes only when the answer is complete (`groups.length === total`) and it is not in it, or when its own page is empty with `newer` and `older` 0. New groups wait; `newCount` = `countNewer(seen)`. The open group reloads its held range: inclusive, from the first held position, as many as held, at least 100. If that is empty but `newer > 0`, the 100 rows above that position are loaded.
- `loadMoreGroups()` asks for 50 more than the last time, up to 500, and adds the unknown groups that come after the last loaded one in the agent's order (time, then name, then key; with the time the last one had when it was loaded). If there are none, it asks for the next 50 at once. When the answer was complete or 500 were asked for, it does nothing until the groups are loaded anew.
- When `following` turns true and still is on the next turn of the event loop (`Qt.callLater`), a refresh runs; during another request it runs afterwards, while `loading` not at all. So the last `loadNewer()`, which sets `newer` to 0 before the view has moved the read card down, starts none.
- The first answer of an opening always fills the groups and sets "seen", wherever the view stands.
- `reload()` is a refresh that also brings back what was dropped: `drop()` remembers the group with its place and the first held position; if the agent still has them, the group returns to its place and the held range starts there again. Everything else follows the two rules above, so groups are not reordered while scrolled down. It asks for as many groups as were asked for before plus `newCount`, at most 500. After `drop("")` the list is empty, and the answer counts as the first of an opening.

- [x] **Step 1: RED.** A fake backend in the test with 5,000 messages, answers held back until the test releases them:
  - `test_opening_loads_groups_only`: one `listGroups(50)`, no `listMessages`; `loading` until the answer.
  - `test_window`: toggle → 100 rows; `loadOlder` → 150; again → 150, rows 51 to 200; twenty times more → never over 150; `loadNewer` → the 50 before.
  - `test_walk_through_all`: down to the last and back up → every id seen once in each direction, the last page is the newest 100 to 150.
  - `test_one_request_at_a_time`: `loadOlder` ten times before the answer → one request; after the answer the next call works.
  - `test_late_answer_is_dropped`: toggle A, then B, then A's answer → only B's rows.
  - `test_groups_change_in_one_step`: A open, toggle B → A's rows stay until B's page is here, then one `rowsReady` with A closed and B open.
  - `test_toggle_twice_closes`.
  - `test_replaced_while_loading`: a row of the held window gets a new time while an older, and in a second run a newer, page is on the way, then `changed()` → no id twice, order right.
  - `test_deleted_rows_leave_the_window`: `changed()` while scrolled down → they go, the others stay; a window shrunk to 30 rows is filled by the next load and drops nothing.
  - `test_held_range_is_gone`: the last 150 of 5,000 are held, 150 new ones arrive and these expire → the group shows the 100 above them, not an empty group.
  - `test_at_the_top_new_ones_appear`: following, `changed()` → new message first, groups reordered, `newCount` 0.
  - `test_scrolled_down_nothing_moves`: 200 rows down, 5 new messages in three apps, one of them unknown → same rows and same order of groups, counts updated, `newCount` 5 and not 205; a change without a new message → still 5; `toNewest()` → all groups in order, newest 100, `newCount` 0.
  - `test_beginning_above_a_gap_is_not_the_top`: `viewAtTop` true while `newer > 0` → not following, `changed()` keeps the held range. The last page upwards (`newer` 50 → 0) with `viewAtTop` set to false inside `rowsReady` → no refresh, 150 rows held; left true → one refresh. Reaching the top during a `changed()` → one more refresh, `newCount` 0.
  - `test_opening_with_the_view_far_down`: `viewAtTop` false from the last time → the first answer shows all its groups, `newCount` 0.
  - `test_open_group_is_pushed_out`: the 50th of 60 groups is open, 5 new apps → it stays open; `loadMoreGroups()` adds no group twice and none at the wrong place.
  - `test_more_groups_than_loaded`: 55 groups, 50 loaded, 60 new apps → `loadMoreGroups()` reaches the 5 old ones; two groups with the same time at the border → none missing; called again at the end, and at 500 of 600 → no request.
  - `test_changed_during_a_request` → exactly one refresh follows.
  - `test_group_goes_while_open`: its last message is deleted → the group row goes, `openApp` ""; one message left → a single card, `openApp` "", a second message does not open it again.
  - `test_drop`: a message, a group, all → gone at once; `reload()` brings back what the agent still has. The same scrolled down after 10 new apps, with the first held message, the 45th of 50 groups (back at its place), the open group and all; the order of the others and `newCount` 10 stay. With the 50th group open and a failed `Delete` it stays open.
  - `test_failure`: `null` → `failed()`, rows stay, the next call works.
  - `test_random_walk`: 20 seeds, 300 steps each: open and close groups, load in both directions, new, replaced, deleted and expired messages, delete, Undo, failed and late answers. After every step: no key twice, at most 150 held, messages in order and all of the open group, `openApp` is a row or ""; at the end everything the agent has can be reached. A failure prints seed and step.
  - `test_inactive_frees_everything`: `active = false` → `entries()` empty, a late answer changes nothing; active again → all groups closed.
- [x] **Step 2:** stage and run → fails, `HistoryPager` is not a type.
- [x] **Step 3: GREEN.**
- [x] **Step 4:** Basic and Fusion → all pass, 0 `QWARN`.

### Task 4: Source, controller and fallback

**Files:** Create `HistorySource.qml`, `PlasmaRows.qml`, `tests/qml/tst_HistoryController.qml`. Modify `NotificationsController.qml`, `main.qml`, `tests/qml/fake_agent.py` (`--history`; without it unchanged), `test_fake_agent.py`, `tst_NotificationRows.qml`, `config/configGeneral.qml`.

**Interfaces:**
- Consumes: D-Bus of Task 2, pager of Task 3.
- `HistorySource.qml` (a `QtObject`, always behind a `Loader`): `ready`, `lastError`, `retentionDays`, `messages`, signal `changed()`; `listGroups`, `listMessages`, `countNewer` as in the pager's `backend`; `deleteMessage(id, cb)`, `hide(app, cb)`, `undo(token, cb)`, `setRetentionDays(days, cb)`. No answer after 2.5 s → `cb(null)`.
- Produces for Task 5, on the controller: `usesHistory`, `loading`, `newer`, `newCount`, `following`, `viewAtTop`, `loadOlder()`, `loadNewer()`, `loadMoreGroups()`, `toNewest()`, `openGroup` (key of the open group's row, ""), `undoText` ("" = no bar), `undo()`, signals `rowsReady()` and `failed()`. New input `panelOpen`, bound in `main.qml` to `drawerWindow.visible || root.expanded || !root.inPanel`. Unchanged for the view: `readRows()`, `rowsChanged()`, `toggleGroup(key)`, `closeRow(key)`, `clearAll()`, `invokeAction(key, actionId, window)`, `notifCount`.

**D-Bus from QML** (tried on 2026-12-23): `DBus.SessionBus.asyncCall` with `new DBus.uint64(n)`, `uint32`, `string`, `bool` sends exact types, also for 1797977474539. An error comes to the reject function without a log line. `DBus.Properties` is not used: it would log an error for an older agent without this object. Instead `GetAll` is called when the name gets an owner, and `DBus.SignalWatcher` hears `Changed` (`dbusChanged`) and `PropertiesChanged` (`dbusPropertiesChanged`). Numbers and strings arrive wrapped (`Number(x)`, `String(x)`), booleans do not.

- [x] **Step 1: RED.** The test runner is the notification server of its private bus, as in `tst_NotificationRows`, so Plasma's real model is used; `fake_agent.py --history` serves `History1`:
  - `test_same_rows_without_agent`: `PlasmaRows` gives exactly the entries of today's `readRows()`; all of `tst_NotificationRows` passes, with `ctrl.notificationsModel` still the grouped model there.
  - `test_uses_history_when_ready`; `test_falls_back`: `Ready` false, object missing in an older agent, no D-Bus module, `RetentionDays` 0, no answer for 2.5 s to the first request of an opening (then at once, with the panel open) → Plasma's list, 0 `QWARN`.
  - `test_switches_only_while_closed`: the agent dies with rows on screen → they stay until the panel closes; opened again → Plasma's list, not an empty panel.
  - `test_buttons_come_from_plasma`: a row whose number is in Plasma's model has its actions and default action; one without has none. × is there for every row of the history.
  - `test_a_click_finds_the_message_again`: rows are read, then 3 messages arrive and one goes → the click runs the action of the right message, with the window it was given; the notification's sender hears it.
  - `test_old_number_is_not_used`: same number, another app → no buttons, and × closes nothing in Plasma.
  - `test_buttons_go_with_the_sender`: Plasma's model changes without `Changed` → the buttons follow.
  - `test_close_one`: `Delete(id)` and Plasma's `close` for that message; the row goes at once and comes back if `Delete` fails.
  - `test_clear_and_undo`: "Clear All" → the bar; `undo()` → rows back, nothing closed in Plasma; without it, after 5 s, exactly the messages from before are closed in Plasma, also when the panel was closed meanwhile. The same for one group, and only its messages. A second "Clear" settles the first. `Undo` answers `false` → they are closed. Token 0 → no bar.
  - `test_replaced_during_undo_stays`: a message is replaced 2 s after "Clear All" → it is not closed in Plasma.
  - `test_count_and_clear_after_a_restart`: Plasma has 0, the history 5,000 → `notifCount` 5,000, also with the panel closed; "Clear All" is offered.
  - `test_grouped_model_only_without_agent`: `PlasmaRows` is not loaded while `usesHistory`.
  - `test_badge_as_today`, with and without the history: 3 unread popups and 2 expired unread → 5, none counted twice; reading a popup and opening the panel clear it.
  - `test_large_numbers`: `time_ms` 1797977474539 goes there and back unchanged.
  - `test_two_screens`: two controllers; after 20 times creating and destroying them the bus has as many match rules as before.
  - `test_days_setting`: the page shows the agent's value; changing it writes nothing until "Apply" (`unsavedChanges`, `saveConfig()`); 0 says that it deletes the stored messages; from 0 back to 7 works; without the agent it is disabled and says why.
- [x] **Step 2:** run → fails, `HistorySource` is not a type.
- [x] **Step 3: GREEN.**
  - *Plasma's models:* `activePopups` stays as it is. A second permanent, ungrouped model with expired messages gives `unreadNotificationsCount`, `markRead()`, buttons and closing, and keeps Plasma's notification server running. The grouped one moves to `PlasmaRows`, in a `Loader`.
  - *Same message:* same number **and** same app key; looked up in the model at the moment of the click, never from a remembered row.
  - *Undo:* at the click, number and time (`UpdatedRole`, else `CreatedRole`) of Plasma's messages are noted; after 5 s those with an unchanged time are closed, 50 per step of the event loop.
- [x] **Step 4:** all QML test files, Basic and Fusion, plus `check_command_names.sh` → pass, 0 `QWARN`.

### Task 4b: Messages the history missed (added by the owner on 2026-12-23)

**Files:** `agent/src/history/{store,worker,bus}.rs`, `agent/tests/history.rs`, `tests/agent/history_parity.py` (`--filled`); create `HistoryFill.qml`, `tests/qml/tst_HistoryFill.qml`, `tst_HistoryFillBlock.qml`, `tst_HistoryFillScreens.qml`; modify `HistorySource.qml`, `NotificationsController.qml`, `tests/qml/fake_agent.py`.

**Interfaces:** Produces `Missing(s) → s` and `Add(s) → u` (design §3 and §5), and `filling` of the controller.

**Rules:** in the background, at most 50 messages per step, the next step only after the agent's answer; no step blocks the UI thread for more than 8 ms with 1,000 messages of 4,096 characters; a message filled in is stored as if it had been heard.

- [x] **Step 1: RED**, agent and Center: missing, present, hidden, too old, newer version; two Centers at once; the agent goes between two steps; cleared or closed messages do not come back, also not through the other screen after a restart of the agent.
- [x] **Step 2: GREEN.** `history_parity.py --filled` against a real `plasmashell`: every message once, in the right order, all fields equal.

### Task 5: The view

**Files:** Modify `NotificationCenterContent.qml`, `tests/qml/tst_NotificationCenter.qml`.

**Interfaces:** Consumes the controller members of Task 4, each with a default, so that a controller without them works. `NotificationRows` stays as it is.

**Rules:**
- `rowsReady()` → `notificationRows.sync()` at once. `rowsChanged()` → `schedule()`, as today. While `loading`, the "No New Notifications" card is not shown.
- *Edges* are looked at when the view moves and after every sync, and only while a message of the open group is on screen: within 20 rows of the last held one → `loadOlder()`; of the first → `loadNewer()`. Within 20 rows of the last group → `loadMoreGroups()`.
- *Place:* `savePlace()` gives up at the beginning only if `newer` was 0 at the end of the last sync, because by now it can already be 0. While it was over 0 and a message of the open group is on screen, the first such message is the anchor, never a header or a group above it: new rows come in between them.
- `viewAtTop` is set when the view moves and at the end of every sync.
- *Always to the very beginning:* opening the panel, and the `rowsReady()` that follows a click on "↑ N new".
- *A click on a header* holds that header instead: where it is, or at the top for "Collapse" of the pinned one, until the `rowsReady()` that follows. `failed()`, another click, closing the panel and Plasma's list (`!usesHistory`) forget it, and the same for "↑ N new".

- [x] **Step 1: RED.**
  - `test_shown_at_once`: `rowsReady()` → rows in the same event; no empty card between opening and the first answer.
  - `test_loads_before_the_edge`: 20 rows before the end of the held messages → one `loadOlder()`; the same upwards with `loadNewer()`.
  - `test_page_change_keeps_the_card`: cards of different heights, 20 page changes down and up → the first card on screen moves by ≤ 0.5 px, and a running flick keeps running.
  - `test_flick_to_the_header`: the view reaches the group's header while `newer` is 200 and the answer is on its way → the message that was on screen stays, the header is pinned, and one request was made. The same for the last page (`newer` 50 → 0), and with another group above the open one on screen.
  - `test_drag_to_the_end`: put the view to the last held message again and again → it arrives at message 5,000, never more than 150 held.
  - `test_other_groups_load_nothing`: scrolled past the open group to the next groups and the widgets → no `loadOlder()`, no pinned header.
  - `test_pinned_header`: its own header scrolled out → a copy at the top with name, count, "Collapse"; a click collapses and the header is at the top of the view.
  - `test_changing_groups_keeps_the_clicked_header`: open B below the open A, also with two cards of A still on screen and the answer 100 ms late → B's header has the same y (or the list's end is reached).
  - `test_new_button`: visible only with `newCount > 0`, text "↑ 5 new", click → `toNewest()` and the list is at its very beginning, from 10 and from 200 rows down.
  - `test_failed_click_moves_nothing`: header or "↑ 5 new" clicked, `failed()`, then a normal `loadOlder()` → the read card stays.
  - `test_view_at_top`: `viewAtTop` true only at the very beginning; closed while the widgets were on screen and opened again → at the beginning, with rows.
  - `test_undo_bar`: visible with `undoText`, click → `undo()`; reachable by keyboard.
  - All tests of N1 stay green unchanged. The pinned header has no property `isGroupRow`: they and the benchmark count cards by it.
- [x] **Step 2:** run → the new tests fail, the old ones pass.
- [x] **Step 3: GREEN.** Header copy, button and bar lie over the `ListView`, not in it. Colours, radii and fonts from `GlassTokens`, sizes like "Clear All". Texts through `i18n`.
- [ ] **Step 4:** Basic and Fusion → pass, 0 `QWARN`. Screenshots light and dark from the bench for the owner.

### Task 6: Open link, open the web version

**Files:** Create `plasmoids/notifications/contents/ui/MessageLinks.js`, `tests/qml/tst_MessageLinks.qml`. Modify `NotificationsController.qml` and `PlasmaRows.qml` (rows of both sources), `HistoryPager.qml`, `NotificationRows.qml` (role `linksJson`), `NotificationCenterContent.qml`, `tests/qml/tst_NotificationCenter.qml`, `tst_HistoryPager.qml`.

**Interfaces:**
- Consumes: the raw text of a row, before `cleanNotificationBody` removes the tags; the card of Task 5.
- Produces: `linksIn(summary, body, fromIPhone) → [{ url, host }]`, at most 3; `webVersion(appName) → { name, url } | null`. New role `linksJson` (string, "" = none).

Facts (Qt 6.10, tried on 2026-12-23): QML has `URL`; 1,000 of them take 3 ms. `hostname` can come back in Unicode (`аpple.com` with a Cyrillic а), `href` always has the ASCII form (`xn--pple-43d.com`). `https://example.com\@evil.example/` leads to `evil.example`, and `https://@evil.example/` has neither user name nor password. `new URL` throws for a host with a space. The phone service sends `html.escape(subtitle + "\n" + message)`, so `&` arrives as `&amp;`; the iPhone cuts the title at 128 bytes and the message at 512.

**Rules:**
- The title is plain text, the message has markup, as in `readRows()` today. The message is read once from left to right: of an `<a>` its `href` counts and its text is skipped; other tags (`<img src>`) are skipped; addresses in the text between them count. Entities are turned back into characters in both, after the tags are recognised.
- What is opened is `href` of the parsed address, and the host shown (with a port, if there is one) is cut out of the same string.
- Refused: any scheme but `http` and `https`; no host; `@` or `\` between `//` and the next `/`, `?` or `#`; control characters; an address right before `…`.
- From the iPhone: an address that touches the end of a text of 509 bytes or more, or of a title of 125 or more, counts as cut off. (UTF-8, after the entities; a character of up to 4 bytes may be missing at the cut.) A subtitle can make this too strict; then a button is missing, but no broken link is offered.

- [x] **Step 1: RED.** `tst_MessageLinks.qml`:
  - `test_plain_text`: `"see https://example.com/a?b=1&c=2."` → that address without the full stop, host `example.com`; also in brackets, quotes and before a comma; a `)` that belongs to the address stays (`/wiki/A_(b)`).
  - `test_escaped_text`: `https://example.com/a?x=1&amp;y=2` → `…?x=1&y=2`; `&lt;https://example.com/x&gt;` → without the bracket.
  - `test_markup`: `<a href="https://a.example/full">https://a.example/sh…</a>` → only the `href`; `<a href="https://a.example/?x=1&amp;y=2">` → `…?x=1&y=2`; `<img src="https://…">` → none; `<https://a.example/x>` in the title → found.
  - `test_same_address_once`, `test_at_most_three`, `test_order_as_in_the_text` (a plain address before an `<a>`).
  - `test_refused`: `javascript:`, `file:`, `ftp:`, `https:///x`, `https://google.com@evil.example/`, `https://:google.com@evil.example/`, `https://@evil.example/`, `https://example.com\@evil.example/`, `https://exa mple.com`, a control character.
  - `test_real_host_is_named`: the Cyrillic `аpple.com` → `xn--pple-43d.com`; `http://[::1]:8080/x` → `[::1]:8080`; `http://0x7f.1/` → `127.0.0.1`.
  - `test_cut_off`: Vietnamese texts of 509 to 512 bytes, with and without a subtitle and `&amp;`, that end inside an address → none; the same address in the middle → found; a short text that ends with an address → found; a title of 126 bytes; an address before `…` in the middle → none.
  - `test_long_text_is_fast`: 4,096 characters without a space, `https://` repeated and `<a ` repeated to 4,096 characters → ≤ 5 ms each.
  - `test_web_version`: the ten apps of the spec by their name after "iPhone · "; a bank, an unknown app and a desktop app of the same name → `null`.
- [x] **Step 2:** run → fails, `MessageLinks.js` missing.
- [x] **Step 3: RED for the card**, in `tst_NotificationCenter.qml`, with a function property `openUrl` of the content that the test replaces: one button per address with "Open link · example.com"; a click opens exactly this address once and closes the Center; a click on the card itself opens nothing; "Open Messenger" only on an unfolded card; `accounts.google.com.verify.session.evil.example` → the end of the host is visible, the front is elided (`ElideLeft`, in a label of its own), and the button stays inside the card; `test_page_change_keeps_the_card` with cards that have link buttons.
- [x] **Step 4: GREEN.** The addresses are found when a message arrives in the pager and kept in that message object, so they go with it, and a replaced message brings its own (test in `tst_HistoryPager`). Rows of Plasma's list are searched when they are read; without `://` in the text nothing is searched.
- [x] **Step 5:** all QML test files, Basic and Fusion → pass, 0 `QWARN`. Reading a page of 150 messages with three addresses each takes ≤ 10 ms more than without.

### Task 7: Benchmark, packaging, documents

**Files:** Create `tests/bench/test_history.sh`, `tests/bench/history.py`. Modify `drivers/notifications.qml`, `tests/bench/session.sh` (`--history FILE`, `shell.pid`), `measure.sh` (`--agent`), `burst.py`, `test_burst.sh` (`--agent`), `scripts/setup-agent.sh`, `tests/agent/test_setup.sh`, `README.md`, `README.vi.md`, `CHANGELOG.md`, both specs.

- [x] **Step 1: RED.** The cases with the limits of §8, first against `main` without the history. The database is filled by `seed_for_bench` before the session. `session.sh` gets `--history FILE` and puts it in place before it starts the agent and the measured `plasmashell`, so Plasma's own memory for live notifications is not in the numbers. A run script that starts another `plasmashell` (`restart`) writes its number to `$BENCH_DIR/shell.pid`; the checks at the end and the cleaning up use that one. Every case first checks that the Center reports the expected number of messages; on `main` it reports 0 and the case fails there. `burst-*` and `clear` fail on `main` with 133 / 226 and 173 / 205 ms.

  | Case | Limit |
  |---|---|
  | `memory`: 5,000 stored, group opened, scrolled to the end and back twice | the second time ≤ 1 MB more than the first |
  | `scroll`: 5,000 down and back up | open group ≤ 150 messages, freeze ≤ 50 ms |
  | `open`: first opening with 5,000 stored / opening a group of 5,000 | ≤ 50 ms / ≤ 100 ms |
  | `burst-closed`, `burst-open`: 2,000 in 60 s | freeze ≤ 100 ms, 2,000 stored |
  | `clear`: "Clear All" with 1,000 in Plasma, until after the 5 s | freeze ≤ 100 ms |
  | `cycles`: 100 openings with a group opened | no growth in the last 50 |
  | `kill`: agent killed while scrolling, started again | no crash, no QML error, Plasma's list, then history again |
  | `restart`: `plasmashell` restarted | the history is still there, old cards without buttons |

  `open` is timed inside QML: from the call to the first `frameSwapped` after the rows are in. Each case is its own session: at most 330 s for `memory`, 240 s for `burst-*`, `clear` and `cycles`, 120 s for the others. At most two at a time; the cases that measure time run alone.
  Changed on 2026-12-24: `memory` compared the medians of three sessions with 100 and with 5,000 messages (≤ 5 MB). Seven rounds of the same case gave −4 to +11 MB, with the code before that day's changes too, so it could not tell a leak from noise. It now compares two passes in one session and only prints the difference.
- [x] **Step 2: GREEN**, three runs each; report the worst. If a limit is missed, the cause goes to the owner, not a new limit.
- [x] **Step 3: Regression:** `test_burst.sh` (N1) without the agent unchanged, and with `--agent` (rows ≥ 100 in the open group, 0 rows held while closed, "Clear All" judged after 8 s); `test_agent.sh`, `test_overlay_screen.sh`, `measure.sh` with and without the agent → no worse than `main` measured on the same evening.
- [x] **Step 4: Packaging.** (Build time was not measured.) RED in `test_setup.sh`: `--uninstall` also names the history folder; `--help` says that the agent stores notifications for 7 days. Then the code. The checks on removing files that fail on `main` today wait for the owner's decision and are reported as such. Record binary size and build time before and after.
- [x] **Step 5: READMEs (both), CHANGELOG:** section "Notification history" in "Benchmarks & Install Size" with before, after and the command to repeat it; what is stored, where, how long, unencrypted, and how to switch it off (`0` days); the link buttons. New binary size in the install table.
- [ ] **Step 6: On the owner's machine**, only after their OK: install, own notifications for a day, then agent and `plasmashell` memory. A new iPhone message appears in the history; a link in one opens.

## Order

Tasks 1 → 2 and Task 3 can run at the same time in two worktrees. Then 4 → 4b → 5 → 6 → 7. Nothing is installed before Task 7 has passed.
