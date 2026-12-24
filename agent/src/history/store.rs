//! SQLite: the stored notifications. Synchronous, no D-Bus; it belongs to one
//! thread. No error text carries anything a message said.

use std::cmp::Reverse;
use std::collections::VecDeque;
use std::fmt;
use std::fs::{self, DirBuilder, OpenOptions, Permissions};
use std::io::{self, Read, Write as _};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

use rusqlite::config::DbConfig;
use rusqlite::{
    Connection, ErrorCode, OpenFlags, OptionalExtension, Row, ToSql, TransactionBehavior, params,
};
use serde::Serialize;

const DATABASE: &str = "history.db";
/// The one copy of a database that was damaged.
const DAMAGED: &str = "history.db.broken";
/// The chosen days beside the database, for the one that follows a damaged one.
const RETENTION: &str = "retention";
/// What SQLite keeps beside a database.
const WAL: &str = "history.db-wal";
const COMPANIONS: [&str; 3] = [WAL, "history.db-shm", "history.db-journal"];
/// How every SQLite database starts.
const MAGIC: &[u8; 16] = b"SQLite format 3\0";
const SCHEMA_VERSION: i64 = 1;

const DEFAULT_DAYS: u32 = 7;
const MAX_DAYS: u32 = 30;
/// Most messages that are shown and kept.
const MAX_ROWS: u32 = 5000;
const DAY_MS: i64 = 86_400_000;
const DAMAGED_KEPT_MS: i64 = 7 * DAY_MS;
/// Plasma's time of a message and the agent's differ by less than this.
const SAME_VERSION_MS: i64 = 2000;
/// For how long, and how many of, the numbers that Plasma closed are remembered.
const CLOSED_KEPT_MS: i64 = 60_000;
/// Twice what Plasma holds: a purge of all of that pushes out nothing closed
/// around it.
const MAX_CLOSED: usize = 2000;
/// Rows that one step of `purge` deletes: calls are answered between two.
const PURGE_STEP: usize = 50;
/// The ids of messages that are added late count down from below here, those of
/// heard ones count up from above. Of one millisecond the higher id is listed
/// first: what is heard is newer than what was missed, and that comes newest
/// first.
const MISSED_IDS_BELOW: i64 = 1 << 52;
/// How far from there a new database starts for each millisecond of the clock:
/// no id of the one before it, which a Center can still hold, comes again. A
/// clock that is behind would have to hit the very moments it covered. Up to
/// this time the ids stay above 0 and below 2^53, which JavaScript holds.
const IDS_PER_MS: i64 = 1000;
const LAST_ID_MS: i64 = MISSED_IDS_BELOW / IDS_PER_MS;

/// In the order in which [`message`] reads them.
const COLUMNS: &str = "id, plasma_id, app, app_name, desktop_entry, icon, summary, body, \
                       critical, time_ms, created_ms";

/// `hidden`: 0, or the token of the `hide` that took the row away.
const SCHEMA: &str = "
    CREATE TABLE messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        plasma_id INTEGER NOT NULL,
        app TEXT NOT NULL,
        app_name TEXT NOT NULL,
        desktop_entry TEXT NOT NULL,
        icon TEXT NOT NULL,
        summary TEXT NOT NULL,
        body TEXT NOT NULL,
        critical INTEGER NOT NULL,
        time_ms INTEGER NOT NULL,
        created_ms INTEGER NOT NULL,
        hidden INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX messages_app ON messages (app, time_ms DESC, id DESC) WHERE hidden = 0;
    CREATE INDEX messages_time ON messages (time_ms, id) WHERE hidden = 0;
    CREATE INDEX messages_number ON messages (plasma_id) WHERE plasma_id > 0;
    CREATE TABLE meta (key TEXT PRIMARY KEY, value);
    PRAGMA user_version = 1;
";

/// What Plasma said, in the order of the bus.
#[derive(Clone, Debug)]
pub enum Event {
    /// Who owns the notification service; another one counts from 1 again.
    Owner {
        bus_id: String,
        name: String,
    },
    Notify(Incoming),
    Closed(u32),
}

/// A notification as it arrives; the texts are already cut.
#[derive(Clone, Debug)]
pub struct Incoming {
    pub plasma_id: u32,
    pub replaces: bool,
    pub app: String,
    pub app_name: String,
    pub desktop_entry: String,
    pub icon: String,
    pub summary: String,
    pub body: String,
    pub critical: bool,
    pub time_ms: i64,
}

/// A stored notification.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Message {
    pub id: i64,
    /// Plasma's number of it, 0 once that is gone.
    pub plasma_id: u32,
    pub app: String,
    pub app_name: String,
    pub desktop_entry: String,
    pub icon: String,
    pub summary: String,
    pub body: String,
    pub critical: bool,
    pub time_ms: i64,
    pub created_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Group {
    pub app: String,
    pub name: String,
    pub count: u32,
    pub newest: Message,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Groups {
    pub groups: Vec<Group>,
    /// Of all groups, listed or not.
    pub total: u32,
    /// Of all messages.
    pub messages: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Page {
    /// Newest first.
    pub messages: Vec<Message>,
    /// Rows of the group above the page.
    pub newer: u32,
    /// Rows of the group below the page.
    pub older: u32,
}

/// A place in the order of the messages; `(0, 0)`: from the newest.
#[derive(Clone, Copy, Debug)]
pub struct Position {
    pub time_ms: i64,
    pub id: i64,
}

/// What [`Store::add_missed`] did.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Added {
    /// Messages that were stored or updated, and are there.
    pub stored: u32,
    /// Whether what is shown changed.
    pub changed: bool,
}

/// The numbers that Plasma closed a moment ago, and those of rows that the
/// store removed itself, each with the time: a step of filling in that was put
/// together before can still hold such a message.
#[derive(Debug, Default)]
struct JustClosed(VecDeque<Gone>);

#[derive(Debug)]
struct Gone {
    number: u32,
    /// When it went.
    at: i64,
    /// Of a row that the store removed: the time of its version. Plasma may
    /// still have a newer one. `None`: Plasma closed it, in every version.
    version: Option<i64>,
}

impl JustClosed {
    fn insert(&mut self, number: u32, version: Option<i64>, now_ms: i64) {
        // What is over goes first: it takes no room from what counts.
        self.0
            .retain(|gone| gone.number != number && counts(gone.at, now_ms));
        if self.0.len() >= MAX_CLOSED {
            self.0.pop_front();
        }
        let at = now_ms;
        self.0.push_back(Gone {
            number,
            at,
            version,
        });
    }

    /// The number and time of rows that the store deleted itself. Of many, the
    /// highest numbers are kept: Plasma's newest, which it holds the longest.
    fn insert_deleted(&mut self, mut rows: Vec<(u32, i64)>, now_ms: i64) {
        // 0: a row that no longer has a number.
        rows.retain(|&(number, _)| number > 0);
        rows.sort_unstable();
        let over = rows.len().saturating_sub(MAX_CLOSED);
        for (number, version) in rows.into_iter().skip(over) {
            self.insert(number, Some(version), now_ms);
        }
    }

    fn remove(&mut self, number: u32) {
        self.0.retain(|gone| gone.number != number);
    }

    fn clear(&mut self) {
        self.0.clear();
    }

    /// Whether this version of the number is to stay away.
    fn contains(&self, number: u32, time_ms: i64, now_ms: i64) -> bool {
        self.0.iter().any(|gone| {
            gone.number == number
                && counts(gone.at, now_ms)
                && gone
                    .version
                    .is_none_or(|removed| !lacks(Some(removed), time_ms))
        })
    }
}

/// Whether a number closed at `at` is still kept. A time ahead of the clock,
/// which was set back, counts as over.
fn counts(at: i64, now_ms: i64) -> bool {
    now_ms >= at && now_ms.saturating_sub(at) < CLOSED_KEPT_MS
}

#[derive(Debug)]
pub struct Store {
    dir: PathBuf,
    connection: Connection,
    days: u32,
    /// The token of the next `hide`. It starts at the clock, so that a token
    /// from before a restart matches nothing.
    next_token: i64,
    closed: JustClosed,
    /// Tokens of which `purge` has deleted a part.
    purging: Vec<i64>,
}

/// What went wrong with the store. The text names the step and the cause,
/// never a value.
#[derive(Debug)]
pub struct Failure {
    text: String,
    damaged: bool,
}

impl Failure {
    pub fn new(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            damaged: false,
        }
    }

    /// Whether SQLite says that the database is damaged: "corrupt" or "not a
    /// database".
    pub fn damaged(&self) -> bool {
        self.damaged
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.text)
    }
}

fn is_damage(error: &rusqlite::Error) -> bool {
    matches!(
        error.sqlite_error_code(),
        Some(ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase)
    )
}

/// Only SQLite's name for the code: its messages can quote values.
fn failed(what: &str) -> impl Fn(rusqlite::Error) -> Failure {
    move |error| Failure {
        text: match error.sqlite_error() {
            Some(code) => format!("history: {what}: {code}"),
            None => format!("history: {what}: unexpected value"),
        },
        damaged: is_damage(&error),
    }
}

fn io_failed(what: &str) -> impl Fn(io::Error) -> Failure {
    move |error| Failure::new(format!("history: {what}: {error}"))
}

/// Why a database could not be used.
enum Refused {
    /// Not a database, or a torn one: it is set aside.
    Damaged,
    Failed(Failure),
}

fn refused(error: rusqlite::Error) -> Refused {
    if is_damage(&error) {
        Refused::Damaged
    } else {
        Refused::Failed(failed("opening")(error))
    }
}

fn private_dir(dir: &Path) -> io::Result<()> {
    DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    fs::set_permissions(dir, Permissions::from_mode(0o700))
}

/// A file that is not there needs nothing done to it.
fn unless_missing(done: io::Result<()>) -> io::Result<()> {
    match done {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        done => done,
    }
}

fn remove_companions(dir: &Path) -> io::Result<()> {
    for name in COMPANIONS {
        unless_missing(fs::remove_file(dir.join(name)))?;
    }
    Ok(())
}

/// The days that the file beside the database says, when it says any.
fn kept_days(dir: &Path) -> Option<u32> {
    let file = dir.join(RETENTION);
    // Opening a pipe would block.
    if !fs::metadata(&file).is_ok_and(|found| found.is_file()) {
        return None;
    }
    let mut text = String::new();
    // Longer than any number of days: cut, it is none.
    let read = fs::File::open(file).and_then(|file| file.take(8).read_to_string(&mut text));
    let days = read.ok().and_then(|_| text.trim().parse::<u32>().ok());
    days.filter(|days| *days <= MAX_DAYS)
}

fn keep_days(dir: &Path, days: u32) -> io::Result<()> {
    let new = dir.join("retention.new");
    let mut file = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&new)?;
    file.set_permissions(Permissions::from_mode(0o600))?;
    file.write_all(format!("{days}\n").as_bytes())?;
    // Or a power cut leaves an empty file under the name.
    file.sync_all()?;
    fs::rename(new, dir.join(RETENTION))
}

/// Makes the database file private before SQLite opens it; SQLite gives what
/// it puts beside it the same mode. `false`: what is there is no database.
fn prepare_files(dir: &Path) -> io::Result<bool> {
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(dir.join(DATABASE))?;
    file.set_permissions(Permissions::from_mode(0o600))?;
    if file.metadata()?.len() == 0 {
        // Left over from another database: not for this one.
        remove_companions(dir)?;
        return Ok(true);
    }
    for name in COMPANIONS {
        unless_missing(fs::set_permissions(
            dir.join(name),
            Permissions::from_mode(0o600),
        ))?;
    }
    // Looked at here: with an old WAL beside it, SQLite would read noise as
    // the database that the WAL belonged to.
    let mut start = [0; MAGIC.len()];
    match file.read_exact(&mut start) {
        Ok(()) => Ok(start == *MAGIC),
        Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => Ok(false),
        Err(error) => Err(error),
    }
}

/// The tables of a new database, and where its ids start.
fn create(rows: &Connection, now_ms: i64) -> rusqlite::Result<()> {
    rows.execute_batch(SCHEMA)?;
    let away = now_ms.clamp(0, LAST_ID_MS) * IDS_PER_MS;
    let sql = "INSERT INTO sqlite_sequence (name, seq) VALUES ('messages', ?1)";
    run(rows, sql, [MISSED_IDS_BELOW + away])?;
    set_meta(rows, "missed_id", MISSED_IDS_BELOW - away)
}

fn connect(dir: &Path, now_ms: i64) -> Result<Connection, Refused> {
    let files = prepare_files(dir).map_err(io_failed("opening"));
    if !files.map_err(Refused::Failed)? {
        return Err(Refused::Damaged);
    }
    let old_wal = dir.join(WAL).exists();
    let flags = OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX;
    let mut connection = Connection::open_with_flags(dir.join(DATABASE), flags).map_err(refused)?;
    // Until the database is accepted, closing must not fold an old WAL into
    // it. Without one, SQLite removes the empty WAL it makes for reading.
    let no_checkpoint = DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE;
    connection
        .set_db_config(no_checkpoint, old_wal)
        .map_err(refused)?;
    let version: i64 = connection
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .map_err(refused)?;
    if version > SCHEMA_VERSION {
        let newer = "history: the database was made by a newer version";
        return Err(Refused::Failed(Failure::new(newer)));
    }
    let check: String = connection
        .query_row("PRAGMA quick_check(1)", [], |row| row.get(0))
        .map_err(refused)?;
    if check != "ok" {
        return Err(Refused::Damaged);
    }
    // `auto_vacuum` takes only on an empty file, before WAL writes its header.
    // Temporary files would hold text outside the directory.
    connection
        .execute_batch(
            "PRAGMA auto_vacuum = INCREMENTAL;
             PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             PRAGMA secure_delete = ON;
             PRAGMA cache_size = -2048;
             PRAGMA temp_store = MEMORY;",
        )
        .map_err(refused)?;
    connection
        .set_db_config(no_checkpoint, false)
        .map_err(refused)?;
    if version < SCHEMA_VERSION {
        transaction(&mut connection, |rows| create(rows, now_ms)).map_err(refused)?;
    }
    Ok(connection)
}

/// All of `work` or nothing of it.
fn transaction<T>(
    connection: &mut Connection,
    work: impl FnOnce(&Connection) -> rusqlite::Result<T>,
) -> rusqlite::Result<T> {
    let transaction = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let result = work(&transaction)?;
    transaction.commit()?;
    Ok(result)
}

/// The number of rows changed.
fn run(rows: &Connection, sql: &str, values: impl rusqlite::Params) -> rusqlite::Result<usize> {
    rows.prepare_cached(sql)?.execute(values)
}

fn count(rows: &Connection, sql: &str, values: impl rusqlite::Params) -> rusqlite::Result<u32> {
    rows.prepare_cached(sql)?
        .query_row(values, |row| row.get(0))
}

fn meta<T: rusqlite::types::FromSql>(rows: &Connection, key: &str) -> rusqlite::Result<Option<T>> {
    rows.prepare_cached("SELECT value FROM meta WHERE key = ?1")?
        .query_row([key], |row| row.get(0))
        .optional()
}

fn set_meta(rows: &Connection, key: &str, value: impl ToSql) -> rusqlite::Result<()> {
    let sql = "INSERT OR REPLACE INTO meta (key, value) VALUES (?1, ?2)";
    run(rows, sql, params![key, value]).map(drop)
}

/// Stores who owns the service. `None`: the one that did before; else whether
/// a shown row lost its number.
fn set_owner(rows: &Connection, bus_id: &str, name: &str) -> rusqlite::Result<Option<bool>> {
    let same_bus = meta::<String>(rows, "bus_id")?.as_deref() == Some(bus_id);
    if same_bus && meta::<String>(rows, "owner")?.as_deref() == Some(name) {
        return Ok(None);
    }
    set_meta(rows, "bus_id", bus_id)?;
    set_meta(rows, "owner", name)?;
    let numbered = "SELECT EXISTS (SELECT 1 FROM messages WHERE plasma_id > 0 AND hidden = 0)";
    let shown = count(rows, numbered, [])? > 0;
    let sql = "UPDATE messages SET plasma_id = 0 WHERE plasma_id > 0";
    run(rows, sql, [])?;
    Ok(Some(shown))
}

/// A new notification, or a new version of one. `created_ms` is for a new row;
/// a row that is updated keeps its own.
/// `id`: that of a new row; without one it is the next.
fn add(
    rows: &Connection,
    new: &Incoming,
    created_ms: i64,
    id: Option<i64>,
) -> rusqlite::Result<bool> {
    let number = new.plasma_id;
    if new.replaces && number > 0 {
        let sql = "SELECT id, hidden FROM messages WHERE plasma_id = ?1 AND plasma_id > 0";
        let old: Option<(i64, i64)> = rows
            .prepare_cached(sql)?
            .query_row([number], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        match old {
            Some((id, 0)) => {
                let sql = "UPDATE messages SET app = ?1, app_name = ?2, desktop_entry = ?3, \
                           icon = ?4, summary = ?5, body = ?6, critical = ?7, time_ms = ?8 \
                           WHERE id = ?9";
                let values = params![
                    new.app,
                    new.app_name,
                    new.desktop_entry,
                    new.icon,
                    new.summary,
                    new.body,
                    new.critical,
                    new.time_ms,
                    id
                ];
                run(rows, sql, values)?;
                return Ok(true);
            }
            // That one is on its way out; the new version is not.
            Some((id, _)) => {
                run(rows, "DELETE FROM messages WHERE id = ?1", [id])?;
            }
            None => {}
        }
    }
    // A number belongs to one row.
    let sql = "UPDATE messages SET plasma_id = 0 WHERE plasma_id = ?1 AND plasma_id > 0";
    run(rows, sql, [number])?;
    let sql = "INSERT INTO messages (plasma_id, app, app_name, desktop_entry, icon, summary, \
               body, critical, time_ms, created_ms, id) \
               VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)";
    let values = params![
        number,
        new.app,
        new.app_name,
        new.desktop_entry,
        new.icon,
        new.summary,
        new.body,
        new.critical,
        new.time_ms,
        created_ms,
        id
    ];
    run(rows, sql, values)?;
    Ok(true)
}

/// Runs a query for `plasma_id, time_ms`, mostly of a `DELETE … RETURNING`:
/// the number and the time of each row.
fn numbers_and_times(
    rows: &Connection,
    sql: &str,
    values: impl rusqlite::Params,
) -> rusqlite::Result<Vec<(u32, i64)>> {
    let mut statement = rows.prepare_cached(sql)?;
    let gone = statement.query_map(values, |row| Ok((row.get(0)?, row.get(1)?)))?;
    gone.collect()
}

/// What is not newer than the last of a full history would be dropped at once.
fn floor(rows: &Connection) -> rusqlite::Result<Option<i64>> {
    let sql = "SELECT time_ms FROM messages WHERE hidden = 0 \
               ORDER BY time_ms DESC, id DESC LIMIT 1 OFFSET ?1";
    rows.prepare_cached(sql)?
        .query_row([MAX_ROWS.saturating_sub(1)], |row| row.get(0))
        .optional()
}

/// The time of the row that has this number, shown or hidden.
fn time_of(rows: &Connection, number: u32) -> rusqlite::Result<Option<i64>> {
    let sql = "SELECT time_ms FROM messages WHERE plasma_id = ?1 AND plasma_id > 0";
    rows.prepare_cached(sql)?
        .query_row([number], |row| row.get(0))
        .optional()
}

/// Whether Plasma's version is one the history does not have.
fn lacks(stored: Option<i64>, time_ms: i64) -> bool {
    stored.is_none_or(|stored| time_ms > stored.saturating_add(SAME_VERSION_MS))
}

/// Messages from this time and before are older than the days kept.
fn too_old(days: u32, now_ms: i64) -> i64 {
    now_ms.saturating_sub(i64::from(days) * DAY_MS)
}

/// Removes the row Plasma closed. True when it was shown.
fn close(rows: &Connection, number: u32) -> rusqlite::Result<bool> {
    let sql = "DELETE FROM messages WHERE plasma_id = ?1 AND plasma_id > 0 RETURNING hidden";
    let mut statement = rows.prepare_cached(sql)?;
    let gone = statement
        .query_map([number], |row| row.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    Ok(gone.contains(&0))
}

/// Removes the oldest shown rows over the limit.
fn cap(rows: &Connection) -> rusqlite::Result<bool> {
    let sql = "DELETE FROM messages WHERE id IN (SELECT id FROM messages WHERE hidden = 0 \
               ORDER BY time_ms DESC, id DESC LIMIT -1 OFFSET ?1)";
    Ok(run(rows, sql, [MAX_ROWS])? > 0)
}

/// Removes the shown rows that are too old or too many; hidden ones wait for
/// `purge` or `undo`. Only the indexes are searched, not the texts.
fn retain(rows: &Connection, days: u32, now_ms: i64) -> rusqlite::Result<bool> {
    let gone = too_old(days, now_ms);
    let sql = "DELETE FROM messages WHERE hidden = 0 AND time_ms <= ?1";
    let old = run(rows, sql, [gone])?;
    let many = cap(rows)?;
    Ok(old > 0 || many)
}

fn message(row: &Row<'_>) -> rusqlite::Result<Message> {
    Ok(Message {
        id: row.get(0)?,
        plasma_id: row.get(1)?,
        app: row.get(2)?,
        app_name: row.get(3)?,
        desktop_entry: row.get(4)?,
        icon: row.get(5)?,
        summary: row.get(6)?,
        body: row.get(7)?,
        critical: row.get(8)?,
        time_ms: row.get(9)?,
        created_ms: row.get(10)?,
    })
}

fn list_groups(rows: &Connection, limit: u32) -> rusqlite::Result<Groups> {
    let sql = "SELECT COUNT(DISTINCT app) FROM messages WHERE hidden = 0";
    let total = count(rows, sql, [])?;
    let sql = "SELECT COUNT(*) FROM messages WHERE hidden = 0";
    let messages = count(rows, sql, [])?;
    let sql = format!(
        "SELECT {COLUMNS}, size FROM \
         (SELECT app AS key, COUNT(*) AS size FROM messages WHERE hidden = 0 GROUP BY app) \
         JOIN messages ON id = (SELECT id FROM messages WHERE app = key AND hidden = 0 \
         ORDER BY time_ms DESC, id DESC LIMIT 1) \
         ORDER BY time_ms DESC, app_name, app LIMIT ?1"
    );
    let groups = rows
        .prepare_cached(&sql)?
        .query_map([limit], |row| {
            let newest = message(row)?;
            Ok(Group {
                app: newest.app.clone(),
                name: newest.app_name.clone(),
                count: row.get(11)?,
                newest,
            })
        })?
        .collect::<rusqlite::Result<Vec<Group>>>()?;
    Ok(Groups {
        groups,
        total,
        messages,
    })
}

fn list_page(
    rows: &Connection,
    app: &str,
    at: Position,
    newer: bool,
    inclusive: bool,
    limit: u32,
) -> rusqlite::Result<Page> {
    // "From the newest" is everything at or below the highest position.
    let (at, newer, inclusive) = if at.time_ms == 0 && at.id == 0 {
        let top = Position {
            time_ms: i64::MAX,
            id: i64::MAX,
        };
        (top, false, true)
    } else {
        (at, newer, inclusive)
    };
    let beyond = match (newer, inclusive) {
        (false, false) => "<",
        (false, true) => "<=",
        (true, false) => ">",
        (true, true) => ">=",
    };
    // Upwards the rows next to the position come first, and are turned round.
    let order = if newer { "ASC" } else { "DESC" };
    let these =
        format!("FROM messages WHERE app = ?1 AND hidden = 0 AND (time_ms, id) {beyond} (?2, ?3)");

    let sql = "SELECT COUNT(*) FROM messages WHERE app = ?1 AND hidden = 0";
    let total = count(rows, sql, [app])?;
    let sql = format!("SELECT COUNT(*) {these}");
    let on_this_side = count(rows, &sql, params![app, at.time_ms, at.id])?;
    let sql = format!("SELECT {COLUMNS} {these} ORDER BY time_ms {order}, id {order} LIMIT ?4");
    let mut messages = rows
        .prepare_cached(&sql)?
        .query_map(params![app, at.time_ms, at.id, limit], message)?
        .collect::<rusqlite::Result<Vec<Message>>>()?;

    let read = u32::try_from(messages.len()).unwrap_or(u32::MAX);
    let behind = total.saturating_sub(on_this_side);
    let beyond_page = on_this_side.saturating_sub(read);
    let (newer_rows, older_rows) = if newer {
        messages.reverse();
        (beyond_page, behind)
    } else {
        (behind, beyond_page)
    };
    Ok(Page {
        messages,
        newer: newer_rows,
        older: older_rows,
    })
}

impl Store {
    /// Opens the history in `dir`, or starts one. A damaged database is set
    /// aside; one of a newer version is an error and stays as it is.
    pub fn open(dir: &Path, now_ms: i64) -> Result<Store, Failure> {
        private_dir(dir).map_err(io_failed("directory"))?;
        let mut started = Self::start(dir, now_ms);
        if matches!(started, Err(Refused::Damaged)) {
            // What lies beside it goes when the new, empty one is prepared.
            fs::rename(dir.join(DATABASE), dir.join(DAMAGED))
                .map_err(io_failed("setting the damaged database aside"))?;
            started = Self::start(dir, now_ms);
        }
        let store = started.map_err(|refused| match refused {
            Refused::Damaged => Failure::new("history: the database is damaged"),
            Refused::Failed(error) => error,
        })?;
        store.tend_damaged_copy(now_ms)?;
        Ok(store)
    }

    fn start(dir: &Path, now_ms: i64) -> Result<Store, Refused> {
        let mut connection = connect(dir, now_ms)?;
        let (days, hidden, left_over) = transaction(&mut connection, |rows| {
            let days = match meta::<u32>(rows, "days")? {
                Some(days) => days,
                // A new database: what was chosen for the one before it.
                None => {
                    let days = kept_days(dir).unwrap_or(DEFAULT_DAYS);
                    set_meta(rows, "days", days)?;
                    days
                }
            };
            // They were on their way out when the agent stopped: `purge` goes on.
            let sql = "SELECT plasma_id, time_ms FROM messages WHERE hidden != 0";
            let hidden = numbers_and_times(rows, sql, [])?;
            let sql = "SELECT DISTINCT hidden FROM messages WHERE hidden != 0";
            let mut tokens = rows.prepare_cached(sql)?;
            let tokens = tokens.query_map([], |row| row.get(0))?;
            let left_over = tokens.collect::<rusqlite::Result<Vec<i64>>>()?;
            if days > 0 {
                retain(rows, days, now_ms)?;
            }
            Ok((days, hidden, left_over))
        })
        .map_err(refused)?;
        // The database is what counts; the file beside it follows. It is for a
        // later database, so this one opens also when it cannot be written.
        if kept_days(dir) != Some(days) {
            let _ = keep_days(dir, days);
        }
        let mut closed = JustClosed::default();
        closed.insert_deleted(hidden, now_ms);
        Ok(Store {
            dir: dir.to_path_buf(),
            connection,
            days,
            // Past the tokens that are left over: the clock may be behind.
            next_token: (left_over.iter())
                .map(|token| token.saturating_add(1))
                .fold(now_ms.max(1), i64::max),
            closed,
            purging: left_over,
        })
    }

    /// Dates the copy of a damaged database and removes it when its time is
    /// up, or with the history switched off. Returns that time while the copy
    /// is there.
    fn tend_damaged_copy(&self, now_ms: i64) -> Result<Option<i64>, Failure> {
        const KEY: &str = "damaged_ms";
        let copy = self.dir.join(DAMAGED);
        let there = copy.try_exists().map_err(io_failed("damaged copy"))?;
        if !there {
            return Ok(None);
        }
        let dated = failed("damaged copy");
        let since = match meta::<i64>(&self.connection, KEY).map_err(&dated)? {
            Some(since) => since,
            None => {
                set_meta(&self.connection, KEY, now_ms).map_err(&dated)?;
                now_ms
            }
        };
        let until = since.saturating_add(DAMAGED_KEPT_MS);
        if self.days > 0 && now_ms < until {
            return Ok(Some(until));
        }
        unless_missing(fs::remove_file(copy)).map_err(io_failed("damaged copy"))?;
        run(&self.connection, "DELETE FROM meta WHERE key = ?1", [KEY]).map_err(&dated)?;
        Ok(None)
    }

    /// The events in their order, then retention, all in one transaction.
    /// True when a shown row changed.
    pub fn apply(&mut self, events: &[Event], now_ms: i64) -> Result<bool, Failure> {
        let days = self.days;
        // A batch that is rolled back is applied again, to the same end.
        let closed = &mut self.closed;
        transaction(&mut self.connection, |rows| {
            let mut changed = false;
            for event in events {
                changed |= match event {
                    Event::Owner { bus_id, name } => match set_owner(rows, bus_id, name)? {
                        // The new one counts from 1 again.
                        Some(shown) => {
                            closed.clear();
                            shown
                        }
                        None => false,
                    },
                    Event::Notify(new) => {
                        closed.remove(new.plasma_id);
                        days > 0 && add(rows, new, new.time_ms, None)?
                    }
                    Event::Closed(number) => {
                        closed.insert(*number, None, now_ms);
                        close(rows, *number)?
                    }
                };
            }
            if days > 0 {
                changed |= retain(rows, days, now_ms)?;
            }
            Ok(changed)
        })
        .map_err(failed("storing"))
    }

    /// The `limit` groups with the newest messages.
    pub fn groups(&self, limit: u32) -> Result<Groups, Failure> {
        list_groups(&self.connection, limit).map_err(failed("reading the groups"))
    }

    /// Up to `limit` messages of `app` that are older than `at`, or newer;
    /// with `inclusive` the row at `at` counts.
    pub fn page(
        &self,
        app: &str,
        at: Position,
        newer: bool,
        inclusive: bool,
        limit: u32,
    ) -> Result<Page, Failure> {
        list_page(&self.connection, app, at, newer, inclusive, limit)
            .map_err(failed("reading a page"))
    }

    /// Messages of all apps that are newer than `at`.
    pub fn count_newer(&self, at: Position) -> Result<u32, Failure> {
        let sql = "SELECT COUNT(*) FROM messages WHERE hidden = 0 AND (time_ms, id) > (?1, ?2)";
        count(&self.connection, sql, [at.time_ms, at.id]).map_err(failed("counting"))
    }

    /// Removes one shown message.
    pub fn delete(&mut self, id: i64, now_ms: i64) -> Result<bool, Failure> {
        let sql = "DELETE FROM messages WHERE id = ?1 AND hidden = 0 RETURNING plasma_id, time_ms";
        let gone = numbers_and_times(&self.connection, sql, [id]).map_err(failed("deleting"))?;
        let removed = !gone.is_empty();
        self.closed.insert_deleted(gone, now_ms);
        Ok(removed)
    }

    /// Takes the shown messages of one app, or of all, out of sight until
    /// `undo` or `purge`. Returns their token, 0 when there was nothing.
    pub fn hide(&mut self, app: Option<&str>) -> Result<i64, Failure> {
        let token = self.next_token;
        let hidden = match app {
            Some(app) => run(
                &self.connection,
                "UPDATE messages SET hidden = ?1 WHERE app = ?2 AND hidden = 0",
                params![token, app],
            ),
            None => run(
                &self.connection,
                "UPDATE messages SET hidden = ?1 WHERE hidden = 0",
                [token],
            ),
        }
        .map_err(failed("hiding"))?;
        if hidden == 0 {
            return Ok(0);
        }
        self.next_token = token.saturating_add(1);
        Ok(token)
    }

    /// Brings back what `hide` took. False when none of it is left.
    pub fn undo(&mut self, token: i64) -> Result<bool, Failure> {
        // 0 is what the shown rows have. Half of what was cleared must not
        // come back.
        if token <= 0 || self.purging(token) {
            return Ok(false);
        }
        transaction(&mut self.connection, |rows| {
            let sql = "UPDATE messages SET hidden = 0 WHERE hidden = ?1";
            let back = run(rows, sql, [token])?;
            // What came in the meantime counts towards the limit.
            cap(rows)?;
            Ok(back > 0)
        })
        .map_err(failed("undoing"))
    }

    /// Deletes the next rows of what `hide` took, at most 50. True while more
    /// are left. They stay out of sight, and a start deletes what is left.
    pub fn purge(&mut self, token: i64, now_ms: i64) -> Result<bool, Failure> {
        if token <= 0 {
            return Ok(false);
        }
        let purging = failed("purging");
        // All of them are remembered at once, the highest numbers kept.
        let all = if self.purging(token) {
            Vec::new()
        } else {
            let sql = "SELECT plasma_id, time_ms FROM messages \
                       WHERE hidden = ?1 AND plasma_id > 0";
            numbers_and_times(&self.connection, sql, [token]).map_err(&purging)?
        };
        let sql = "DELETE FROM messages WHERE id IN \
                   (SELECT id FROM messages WHERE hidden = ?1 LIMIT ?2)";
        let deleted =
            run(&self.connection, sql, params![token, PURGE_STEP as i64]).map_err(purging)?;
        self.closed.insert_deleted(all, now_ms);
        let more = deleted == PURGE_STEP;
        if !more {
            self.purging.retain(|begun| *begun != token);
        } else if !self.purging(token) {
            self.purging.push(token);
        }
        Ok(more)
    }

    /// Whether what this token took is being deleted: a part of it is gone, or
    /// it was left over at the start.
    pub fn purging(&self, token: i64) -> bool {
        self.purging.contains(&token)
    }

    /// Rows left over that are to come back after all.
    pub fn keep(&mut self, token: i64) {
        self.purging.retain(|begun| *begun != token);
    }

    /// The tokens that are being deleted.
    pub fn unfinished(&self) -> &[i64] {
        &self.purging
    }

    /// Which of the numbers that Plasma holds, each with the time of its
    /// version, the history lacks.
    pub fn missing(&self, held: &[(u32, i64)], now_ms: i64) -> Result<Vec<u32>, Failure> {
        if self.days == 0 {
            return Ok(Vec::new());
        }
        let gone = too_old(self.days, now_ms);
        let mut missing = Vec::new();
        for &(number, time_ms) in held {
            if time_ms <= gone || self.closed.contains(number, time_ms, now_ms) {
                continue;
            }
            let stored = time_of(&self.connection, number).map_err(failed("comparing"))?;
            if lacks(stored, time_ms) {
                missing.push(number);
            }
        }
        Ok(missing)
    }

    /// Stores what Plasma holds and the history missed, each message with the
    /// time it was created, then retention, all in one transaction. What is
    /// there by now is left as it is.
    pub fn add_missed(
        &mut self,
        missed: &[(Incoming, i64)],
        now_ms: i64,
    ) -> Result<Added, Failure> {
        let days = self.days;
        if days == 0 {
            return Ok(Added::default());
        }
        let closed = &self.closed;
        let mut newest_first: Vec<&(Incoming, i64)> = missed.iter().collect();
        newest_first.sort_by_key(|(new, _)| (Reverse(new.plasma_id), Reverse(new.time_ms)));
        // Of a number that is there twice, the newer version.
        newest_first.dedup_by_key(|(new, _)| new.plasma_id);
        let gone = too_old(days, now_ms);
        transaction(&mut self.connection, |rows| {
            let gone = floor(rows)?.map_or(gone, |floor| floor.max(gone));
            let mut ids = Vec::with_capacity(newest_first.len());
            let mut next: i64 = meta(rows, "missed_id")?.unwrap_or(MISSED_IDS_BELOW);
            for &(message, created_ms) in &newest_first {
                let number = message.plasma_id;
                let stored = time_of(rows, number)?;
                if message.time_ms <= gone
                    || closed.contains(number, message.time_ms, now_ms)
                    || !lacks(stored, message.time_ms)
                {
                    continue;
                }
                // A newer version goes the way of a replacement that is heard.
                let message = Incoming {
                    replaces: stored.is_some(),
                    ..message.clone()
                };
                next -= 1;
                add(rows, &message, *created_ms, Some(next))?;
                let sql = "SELECT id FROM messages WHERE plasma_id = ?1 AND plasma_id > 0";
                let id: i64 = rows
                    .prepare_cached(sql)?
                    .query_row([number], |row| row.get(0))?;
                ids.push(id);
            }
            // Nothing new: nothing is written.
            if ids.is_empty() {
                return Ok(Added::default());
            }
            set_meta(rows, "missed_id", next)?;
            let removed = retain(rows, days, now_ms)?;
            // What the step itself has pushed over the limit is gone again.
            let mut stored = 0;
            for id in ids {
                stored += count(rows, "SELECT COUNT(*) FROM messages WHERE id = ?1", [id])?;
            }
            Ok(Added {
                stored,
                changed: removed || stored > 0,
            })
        })
        .map_err(failed("adding"))
    }

    pub fn retention_days(&self) -> u32 {
        self.days
    }

    /// 0 empties the store and keeps it empty.
    pub fn set_retention_days(&mut self, days: u32, now_ms: i64) -> Result<(), Failure> {
        if days > MAX_DAYS {
            let most = format!("history: at most {MAX_DAYS} days");
            return Err(Failure::new(most));
        }
        // First: whatever becomes of the database, the choice is kept.
        keep_days(&self.dir, days).map_err(io_failed("keeping the days"))?;
        let set = transaction(&mut self.connection, |rows| {
            set_meta(rows, "days", days)?;
            if days == 0 {
                run(rows, "DELETE FROM messages", [])?;
            } else {
                retain(rows, days, now_ms)?;
            }
            Ok(())
        })
        .map_err(failed("setting the days"));
        if let Err(error) = &set
            && !error.damaged()
        {
            // The database keeps the days it had. A damaged one is replaced,
            // and its successor gets the new choice.
            let _ = keep_days(&self.dir, self.days);
        }
        set?;
        self.days = days;
        // The days are set. `expire` tends the copy again and reports what
        // goes wrong there.
        let _ = self.tend_damaged_copy(now_ms);
        Ok(())
    }

    /// Removes what is due and returns when something is due next.
    pub fn expire(&mut self, now_ms: i64) -> Result<Option<i64>, Failure> {
        let days = self.days;
        let oldest = transaction(&mut self.connection, |rows| {
            if days == 0 {
                return Ok(None);
            }
            retain(rows, days, now_ms)?;
            let sql = "SELECT min(time_ms) FROM messages WHERE hidden = 0";
            rows.prepare_cached(sql)?
                .query_row([], |row| row.get::<_, Option<i64>>(0))
        })
        .map_err(failed("expiring"))?;
        let row = oldest.map(|time| time.saturating_add(i64::from(days) * DAY_MS));
        let copy = self.tend_damaged_copy(now_ms)?;
        Ok(row.into_iter().chain(copy).min())
    }

    /// After deletions: gives the free pages back and empties the WAL, which
    /// still holds what was deleted. False: someone else has the database, so
    /// it was not done now.
    pub fn settle(&mut self) -> Result<bool, Failure> {
        match self.vacuum_and_checkpoint() {
            Ok(busy) => Ok(busy == 0),
            Err(error) if error.sqlite_error_code() == Some(ErrorCode::DatabaseBusy) => Ok(false),
            Err(error) => Err(failed("settling")(error)),
        }
    }

    /// The `busy` of the checkpoint.
    fn vacuum_and_checkpoint(&mut self) -> rusqlite::Result<i64> {
        #[cfg(test)]
        if SETTLING_FAILS.get() {
            let full = rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_FULL);
            return Err(rusqlite::Error::SqliteFailure(full, None));
        }
        // Vacuum first: the checkpoint is what shortens the file.
        let mut vacuum = self
            .connection
            .prepare_cached("PRAGMA incremental_vacuum")?;
        // One free page a step.
        let mut steps = vacuum.query([])?;
        while steps.next()?.is_some() {}
        self.connection
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |row| row.get(0))
    }

    /// Grows with each row that is written or deleted.
    pub fn written(&self) -> u64 {
        self.connection.total_changes()
    }

    /// For tests: with `refused`, every write fails, as on a filesystem that
    /// went read-only.
    #[cfg(test)]
    pub(crate) fn refuse_writes(&mut self, refused: bool) {
        let set = format!("PRAGMA query_only = {}", i32::from(refused));
        self.connection.execute_batch(&set).unwrap();
    }

    /// For tests: with `held`, the database cannot grow any more.
    #[cfg(test)]
    pub(crate) fn hold_size(&mut self, held: bool) {
        let pages: i64 = self
            .connection
            .query_row("PRAGMA page_count", [], |row| row.get(0))
            .unwrap();
        let limit = if held { pages } else { 1_000_000 };
        let sql = format!("PRAGMA max_page_count = {limit}");
        self.connection
            .query_row(&sql, [], |row| row.get::<_, i64>(0))
            .unwrap();
    }

    /// For tests: what was read from the file is read from it again.
    #[cfg(test)]
    pub(crate) fn forget_cache(&mut self) {
        self.connection
            .execute_batch("PRAGMA shrink_memory")
            .unwrap();
    }

    /// Whether the disk takes writes: stores 8 KB and removes them.
    pub fn probe(&mut self) -> Result<(), Failure> {
        let probing = failed("probing");
        let sql = "INSERT OR REPLACE INTO meta (key, value) VALUES ('probe', zeroblob(8192))";
        run(&self.connection, sql, []).map_err(&probing)?;
        let sql = "DELETE FROM meta WHERE key = 'probe'";
        run(&self.connection, sql, []).map_err(&probing)?;
        Ok(())
    }
}

#[cfg(test)]
thread_local! {
    /// For tests: while set, settling fails on this thread, also when a store
    /// is opened.
    pub(crate) static SETTLING_FAILS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::time::Instant;

    use rusqlite::config::DbConfig;

    use super::*;
    use crate::history::wall_clock_ms;

    const DAY: i64 = 86_400_000;
    /// A clock for the tests in which age matters.
    const NOW: i64 = 1_800_000_000_000;
    const START: Position = Position { time_ms: 0, id: 0 };
    const SECRET: &str = "zebra-4711";
    /// Above this the ids of heard messages count, the first one more.
    const HEARD: i64 = MISSED_IDS_BELOW;

    /// A directory of its own, removed with all in it at the end.
    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let path = std::env::temp_dir().join(format!(
                "history-test-{}-{}-{}",
                std::process::id(),
                wall_clock_ms(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            // Fails rather than take over a directory that is already there.
            fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn history(&self) -> PathBuf {
            self.0.join("history")
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn open(dir: &Path) -> Store {
        Store::open(dir, 0).unwrap()
    }

    fn incoming(app: &str, number: u32, time_ms: i64) -> Incoming {
        Incoming {
            plasma_id: number,
            replaces: false,
            app: format!("{app}\n"),
            app_name: app.to_string(),
            desktop_entry: app.to_string(),
            icon: "bell".to_string(),
            summary: "title".to_string(),
            body: "text".to_string(),
            critical: false,
            time_ms,
        }
    }

    fn notify(app: &str, number: u32, time_ms: i64) -> Event {
        Event::Notify(incoming(app, number, time_ms))
    }

    /// Deletes all that the token took, step by step.
    fn purge(store: &mut Store, token: i64, now_ms: i64) {
        while store.purge(token, now_ms).unwrap() {}
    }

    fn replacement(app: &str, number: u32, time_ms: i64, body: &str) -> Event {
        Event::Notify(Incoming {
            replaces: true,
            body: body.to_string(),
            ..incoming(app, number, time_ms)
        })
    }

    fn owner(bus_id: &str, name: &str) -> Event {
        Event::Owner {
            bus_id: bus_id.to_string(),
            name: name.to_string(),
        }
    }

    /// `count` messages of one app, at the times 1, 2, …
    fn series(app: &str, count: i64) -> Vec<Event> {
        (1..=count).map(|time| notify(app, 0, time)).collect()
    }

    fn apply(store: &mut Store, events: &[Event]) -> bool {
        store.apply(events, 0).unwrap()
    }

    /// Every message of `app`, newest first.
    fn all(store: &Store, app: &str) -> Vec<Message> {
        let key = format!("{app}\n");
        store
            .page(&key, START, false, false, 10_000)
            .unwrap()
            .messages
    }

    fn stored(store: &Store) -> u32 {
        store.groups(1000).unwrap().messages
    }

    fn position(message: &Message) -> Position {
        Position {
            time_ms: message.time_ms,
            id: message.id,
        }
    }

    fn ids(messages: &[Message]) -> Vec<i64> {
        messages.iter().map(|message| message.id).collect()
    }

    fn bytes_hold(bytes: &[u8], needle: &str) -> bool {
        bytes
            .windows(needle.len())
            .any(|window| window == needle.as_bytes())
    }

    /// Whether the database or its WAL holds `needle`.
    fn files_hold(dir: &Path, needle: &str) -> bool {
        ["history.db", "history.db-wal"]
            .iter()
            .filter_map(|name| fs::read(dir.join(name)).ok())
            .any(|bytes| bytes_hold(&bytes, needle))
    }

    fn noise(length: usize) -> Vec<u8> {
        let mut state = 0x2545_f491_4f6c_dd1d_u64;
        (0..length)
            .map(|_| {
                state ^= state << 13;
                state ^= state >> 7;
                state ^= state << 17;
                state.to_le_bytes()[0]
            })
            .collect()
    }

    #[test]
    fn groups_are_ordered_by_time_then_name() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        // The keys sort the other way round than the names.
        let named = |key: &str, name: &str, time_ms| {
            Event::Notify(Incoming {
                app: key.to_string(),
                app_name: name.to_string(),
                ..incoming("x", 0, time_ms)
            })
        };
        apply(
            &mut store,
            &[
                named("k3", "A", 10),
                named("k2", "B", 20),
                named("k1", "C", 20),
                named("k2", "B", 20),
            ],
        );

        let groups = store.groups(50).unwrap();
        let listed: Vec<(&str, &str, u32, i64)> = groups
            .groups
            .iter()
            .map(|group| {
                (
                    group.name.as_str(),
                    group.app.as_str(),
                    group.count,
                    group.newest.id,
                )
            })
            .collect();
        // Of the two at the same time the higher id is the newest.
        assert_eq!(
            listed,
            [
                ("B", "k2", 2, HEARD + 4),
                ("C", "k1", 1, HEARD + 3),
                ("A", "k3", 1, HEARD + 1)
            ]
        );
        assert_eq!((groups.total, groups.messages), (3, 4));
        let newest = &groups.groups.first().unwrap().newest;
        assert_eq!((newest.app_name.as_str(), newest.time_ms), ("B", 20));

        // The same time and name: the key decides.
        apply(&mut store, &[named("k9", "C", 20), named("k0", "C", 20)]);
        let groups = store.groups(50).unwrap();
        let keys: Vec<&str> = groups.groups.iter().map(|g| g.app.as_str()).collect();
        assert_eq!(keys, ["k2", "k0", "k1", "k9", "k3"]);

        // The limit cuts the list, not the totals.
        let cut = store.groups(2).unwrap();
        assert_eq!((cut.groups.len(), cut.total, cut.messages), (2, 5, 6));
        let none = store.groups(0).unwrap();
        assert_eq!((none.groups.len(), none.total, none.messages), (0, 5, 6));
    }

    #[test]
    fn pages_follow_time_then_id() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        let events: Vec<Event> = (0..250)
            .map(|_| notify("app", 0, 100))
            .chain((0..5).map(|_| notify("other", 0, 100)))
            .collect();
        apply(&mut store, &events);

        let mut at = START;
        let mut seen = Vec::new();
        for (limit, newer, older) in [(100, 0, 150), (50, 100, 100), (50, 150, 50), (50, 200, 0)] {
            let page = store.page("app\n", at, false, false, limit).unwrap();
            assert_eq!(
                (page.messages.len(), page.newer, page.older),
                (limit as usize, newer, older)
            );
            at = position(page.messages.last().unwrap());
            seen.extend(ids(&page.messages));
        }
        assert_eq!(seen.len(), 250);
        assert!(seen.windows(2).all(|pair| pair[0] > pair[1]));

        let past = store.page("app\n", at, false, false, 50).unwrap();
        assert_eq!((past.messages.len(), past.newer, past.older), (0, 250, 0));
        let none = store.page("app\n", START, false, false, 0).unwrap();
        assert_eq!((none.messages.len(), none.newer, none.older), (0, 0, 250));
    }

    #[test]
    fn pages_upwards_are_newest_first() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &series("app", 250));
        let rows = all(&store, "app");

        // Row 200, counted from 1 at the top.
        let at = position(&rows[199]);
        let page = store.page("app\n", at, true, false, 50).unwrap();
        assert_eq!(ids(&page.messages), ids(&rows[149..199]));
        assert_eq!((page.newer, page.older), (149, 51));

        let top = store
            .page("app\n", position(&rows[0]), true, false, 50)
            .unwrap();
        assert_eq!((top.messages.len(), top.newer, top.older), (0, 0, 250));
        // (0, 0) is the newest in both directions.
        let newest = store.page("app\n", START, true, false, 50).unwrap();
        assert_eq!(ids(&newest.messages), ids(&rows[..50]));
        assert_eq!((newest.newer, newest.older), (0, 200));
    }

    #[test]
    fn inclusive_keeps_the_row_itself() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &series("app", 10));
        let rows = all(&store, "app");
        let at = position(&rows[3]);

        let down = store.page("app\n", at, false, true, 3).unwrap();
        assert_eq!(ids(&down.messages), ids(&rows[3..6]));
        assert_eq!((down.newer, down.older), (3, 4));
        let up = store.page("app\n", at, true, true, 2).unwrap();
        assert_eq!(ids(&up.messages), ids(&rows[2..4]));
        assert_eq!((up.newer, up.older), (2, 6));

        assert!(store.delete(rows[3].id, NOW).unwrap());
        assert!(!store.delete(rows[3].id, NOW).unwrap());
        let down = store.page("app\n", at, false, true, 3).unwrap();
        assert_eq!(ids(&down.messages), ids(&rows[4..7]));
        assert_eq!((down.newer, down.older), (3, 3));
    }

    #[test]
    fn a_new_message_does_not_shift_pages() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &series("app", 20));
        let before = all(&store, "app");

        let first = store.page("app\n", START, false, false, 10).unwrap();
        let later: Vec<Event> = (21..=25).map(|time| notify("app", 0, time)).collect();
        apply(&mut store, &later);
        let at = position(first.messages.last().unwrap());
        let second = store.page("app\n", at, false, false, 10).unwrap();

        let read: Vec<i64> = [ids(&first.messages), ids(&second.messages)].concat();
        assert_eq!(read, ids(&before));
        assert_eq!((second.newer, second.older), (15, 0));
    }

    #[test]
    fn replacing_moves_the_row_up() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 1, 10), notify("app", 2, 20)]);
        let original = all(&store, "app")[1].clone();

        assert!(apply(&mut store, &[replacement("app", 1, 30, "new text")]));
        let rows = all(&store, "app");
        assert_eq!(rows.len(), 2);
        assert_eq!(
            rows[0],
            Message {
                time_ms: 30,
                body: "new text".to_string(),
                ..original
            }
        );
        assert_eq!((rows[0].created_ms, rows[0].plasma_id), (10, 1));

        // Nothing to replace: the message is added.
        assert!(apply(&mut store, &[replacement("app", 9, 40, "added")]));
        assert_eq!(stored(&store), 3);
    }

    #[test]
    fn replacing_a_hidden_row_adds_a_new_one() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 1, 10), notify("app", 2, 20)]);
        let original = all(&store, "app")[1].id;
        let token = store.hide(None).unwrap();

        assert!(apply(&mut store, &[replacement("app", 1, 30, "new text")]));
        assert_eq!(stored(&store), 1);
        assert!(store.undo(token).unwrap());

        let rows = all(&store, "app");
        let bodies: Vec<&str> = rows.iter().map(|row| row.body.as_str()).collect();
        assert_eq!(bodies, ["new text", "text"]);
        assert_ne!(rows[0].id, original);
        assert_eq!((rows[0].created_ms, rows[0].plasma_id), (30, 1));
    }

    #[test]
    fn events_apply_in_order() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        let with = |body: &str, time_ms| {
            Event::Notify(Incoming {
                body: body.to_string(),
                ..incoming("app", 1, time_ms)
            })
        };
        assert!(apply(
            &mut store,
            &[
                with("first", 10),
                Event::Closed(1),
                owner("bus", ":1.9"),
                with("second", 20),
            ],
        ));
        let rows = all(&store, "app");
        assert_eq!(rows.len(), 1);
        assert_eq!((rows[0].body.as_str(), rows[0].plasma_id), ("second", 1));
    }

    #[test]
    fn closed_removes_only_that_row() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 5, 10), notify("app", 6, 20)]);
        assert!(!apply(&mut store, &[Event::Closed(99)]));
        assert_eq!(stored(&store), 2);

        // Both rows lose their numbers; 0 must not match them.
        apply(&mut store, &[owner("bus", ":1.9")]);
        assert!(!apply(&mut store, &[Event::Closed(0)]));
        assert_eq!(stored(&store), 2);

        apply(&mut store, &[notify("app", 7, 30)]);
        assert!(apply(&mut store, &[Event::Closed(7)]));
        let times: Vec<i64> = all(&store, "app").iter().map(|m| m.time_ms).collect();
        assert_eq!(times, [20, 10]);
    }

    #[test]
    fn new_owner_clears_the_numbers() {
        let tmp = TempDir::new();
        let number = |store: &Store| all(store, "app")[0].plasma_id;
        let mut store = open(&tmp.history());
        apply(&mut store, &[owner("bus1", ":1.5"), notify("app", 1, 10)]);
        assert!(!apply(&mut store, &[owner("bus1", ":1.5")]));
        assert_eq!(number(&store), 1);
        // Also after a restart of the agent.
        drop(store);
        let mut store = open(&tmp.history());
        assert!(!apply(&mut store, &[owner("bus1", ":1.5")]));
        assert_eq!(number(&store), 1);

        assert!(apply(&mut store, &[owner("bus1", ":1.9")]));
        assert_eq!(number(&store), 0);
        apply(&mut store, &[notify("app", 1, 20)]);
        assert!(apply(&mut store, &[owner("bus2", ":1.9")]));
        assert!(all(&store, "app").iter().all(|row| row.plasma_id == 0));
    }

    #[test]
    fn a_number_belongs_to_one_row() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 7, 10), notify("app", 7, 20)]);
        let numbers: Vec<u32> = all(&store, "app").iter().map(|m| m.plasma_id).collect();
        assert_eq!(numbers, [7, 0]);
    }

    #[test]
    fn clearing_spares_what_comes_later() {
        for undo in [false, true] {
            let tmp = TempDir::new();
            let mut store = open(&tmp.history());
            assert_eq!(store.hide(None).unwrap(), 0);
            assert_eq!(store.hide(Some("a\n")).unwrap(), 0);
            apply(
                &mut store,
                &[
                    notify("a", 0, 1),
                    notify("a", 0, 2),
                    notify("b", 0, 3),
                    notify("b", 0, 4),
                ],
            );

            let token = store.hide(None).unwrap();
            assert_ne!(token, 0);
            let groups = store.groups(50).unwrap();
            assert_eq!(
                (groups.groups.len(), groups.total, groups.messages),
                (0, 0, 0)
            );
            let page = store.page("a\n", START, false, false, 10).unwrap();
            assert_eq!((page.messages.len(), page.newer, page.older), (0, 0, 0));
            assert_eq!(store.count_newer(START).unwrap(), 0);

            apply(
                &mut store,
                &[notify("a", 0, 5), notify("a", 0, 6), notify("c", 0, 7)],
            );
            assert_eq!(stored(&store), 3);
            // 0 means "nothing was there", never "the visible rows".
            assert!(!store.undo(0).unwrap());
            store.purge(0, NOW).unwrap();
            assert_eq!(stored(&store), 3);

            if undo {
                assert!(store.undo(token).unwrap());
                assert_eq!(stored(&store), 7);
            } else {
                purge(&mut store, token, NOW);
                assert_eq!(stored(&store), 3);
            }
        }
    }

    #[test]
    fn a_group_is_hidden_alone() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("a", 0, 1), notify("b", 0, 2)]);
        let hidden = all(&store, "a")[0].id;

        let first = store.hide(Some("a\n")).unwrap();
        assert_eq!((stored(&store), all(&store, "b").len()), (1, 1));
        // What is not shown cannot be deleted one by one.
        assert!(!store.delete(hidden, NOW).unwrap());
        let second = store.hide(Some("b\n")).unwrap();
        assert_ne!(first, second);

        assert!(store.undo(first).unwrap());
        assert_eq!(ids(&all(&store, "a")), [hidden]);
        assert_eq!(stored(&store), 1);
    }

    #[test]
    fn an_app_closes_a_hidden_message() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 3, 10)]);
        let token = store.hide(None).unwrap();
        // Nothing visible changed, and the app has taken its message back.
        assert!(!apply(&mut store, &[Event::Closed(3)]));
        assert!(!store.undo(token).unwrap());
        assert_eq!(stored(&store), 0);
    }

    #[test]
    fn undo_after_purge_is_false() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("app", 0, 10)]);
        let token = store.hide(None).unwrap();
        purge(&mut store, token, NOW);
        assert!(!store.undo(token).unwrap());
        assert_eq!(stored(&store), 0);
    }

    #[test]
    fn hidden_rows_go_at_the_next_start() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &[notify("a", 0, 1), notify("b", 0, 2)]);
        let token = store.hide(Some("a\n")).unwrap();
        drop(store);

        let mut store = open(&tmp.history());
        assert!(!store.undo(token).unwrap());
        assert_eq!((stored(&store), all(&store, "b").len()), (1, 1));
    }

    /// The clock may be behind at the next start: a new clear must not get the
    /// token of rows that wait to be deleted.
    #[test]
    fn a_token_of_left_over_rows_is_not_given_again() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        // Young enough for the start not to remove them.
        let events = [notify("a", 0, NOW - 2), notify("b", 0, NOW - 1)];
        store.apply(&events, NOW).unwrap();
        let old = store.hide(Some("a\n")).unwrap();
        drop(store);

        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let new = store.hide(Some("b\n")).unwrap();
        assert!(store.undo(new).unwrap());
        assert!(!store.undo(old).unwrap());
        assert_eq!((stored(&store), all(&store, "b").len()), (1, 1));
    }

    #[test]
    fn count_newer_counts_all_apps() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(
            &mut store,
            &[notify("a", 0, 10), notify("b", 0, 20), notify("a", 0, 30)],
        );
        let oldest = position(&all(&store, "a")[1]);
        let middle = position(&all(&store, "b")[0]);
        assert_eq!(store.count_newer(START).unwrap(), 3);
        assert_eq!(store.count_newer(oldest).unwrap(), 2);
        assert_eq!(store.count_newer(middle).unwrap(), 1);
        store.hide(Some("b\n")).unwrap();
        assert_eq!(store.count_newer(oldest).unwrap(), 1);
    }

    #[test]
    fn retention_by_age_and_number() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let events = [
            notify("app", 0, NOW - 8 * DAY),
            notify("app", 0, NOW - 6 * DAY),
        ];
        store.apply(&events, NOW).unwrap();
        let times: Vec<i64> = all(&store, "app").iter().map(|m| m.time_ms).collect();
        assert_eq!(times, [NOW - 6 * DAY]);

        // The time it names is the time at which the row goes.
        assert_eq!(store.expire(NOW).unwrap(), Some(NOW + DAY));
        store.expire(NOW + DAY - 1).unwrap();
        assert_eq!(stored(&store), 1);
        assert_eq!(store.expire(NOW + DAY).unwrap(), None);
        assert_eq!(stored(&store), 0);

        let events: Vec<Event> = (0..5100)
            .map(|i| notify("app", 0, NOW - 5100 + i))
            .collect();
        assert!(store.apply(&events, NOW).unwrap());
        assert_eq!(stored(&store), 5000);
        let oldest = Position { time_ms: 1, id: 0 };
        let bottom = store.page("app\n", oldest, true, false, 1).unwrap();
        assert_eq!(bottom.messages[0].time_ms, NOW - 5000);
        assert_eq!(store.expire(NOW).unwrap(), Some(NOW - 5000 + 7 * DAY));
    }

    #[test]
    fn undo_keeps_the_limit() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &series("app", 5000));
        let token = store.hide(None).unwrap();
        let later: Vec<Event> = (5001..=5010).map(|t| notify("app", 0, t)).collect();
        apply(&mut store, &later);

        assert!(store.undo(token).unwrap());
        assert_eq!(stored(&store), 5000);
        assert_eq!(all(&store, "app")[0].time_ms, 5010);
    }

    #[test]
    fn days_zero_empties_and_stores_nothing() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        let broken = dir.join("history.db.broken");
        let mut store = Store::open(&dir, NOW).unwrap();
        assert_eq!(store.retention_days(), 7);
        store
            .apply(&[notify("a", 0, NOW), notify("b", 0, NOW + DAY)], NOW)
            .unwrap();
        let token = store.hide(Some("a\n")).unwrap();
        fs::write(&broken, SECRET).unwrap();

        store.set_retention_days(0, NOW).unwrap();
        assert_eq!(store.retention_days(), 0);
        assert_eq!(stored(&store), 0);
        assert!(!store.undo(token).unwrap());
        assert!(!broken.exists());
        assert!(!store.apply(&[notify("a", 1, NOW)], NOW).unwrap());
        assert_eq!(stored(&store), 0);
        assert_eq!(store.expire(NOW).unwrap(), None);

        // A copy that is still there at the start goes too.
        drop(store);
        fs::write(&broken, SECRET).unwrap();
        let mut store = Store::open(&dir, NOW).unwrap();
        assert_eq!(store.retention_days(), 0);
        assert!(!broken.exists());
        assert!(!store.apply(&[notify("a", 1, NOW)], NOW).unwrap());

        store.set_retention_days(7, NOW).unwrap();
        assert!(store.apply(&[notify("a", 1, NOW)], NOW).unwrap());
        assert_eq!(stored(&store), 1);
    }

    #[test]
    fn days_survive_a_restart() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        let mut store = Store::open(&dir, NOW).unwrap();
        let events = [notify("app", 0, NOW - 2 * DAY), notify("app", 0, NOW)];
        store.apply(&events, NOW).unwrap();

        assert!(store.set_retention_days(31, NOW).is_err());
        assert_eq!(store.retention_days(), 7);
        store.set_retention_days(30, NOW).unwrap();
        drop(store);

        let mut store = Store::open(&dir, NOW).unwrap();
        assert_eq!(store.retention_days(), 30);
        // Fewer days take effect at once.
        store.set_retention_days(1, NOW).unwrap();
        assert_eq!(stored(&store), 1);
    }

    #[test]
    fn clock_set_back() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        let at = |body: &str, time_ms| {
            Event::Notify(Incoming {
                body: body.to_string(),
                ..incoming("app", 0, time_ms)
            })
        };
        store.apply(&[at("first", 100)], 100).unwrap();
        store.apply(&[at("second", 50)], 50).unwrap();
        let bodies: Vec<String> = all(&store, "app").into_iter().map(|m| m.body).collect();
        assert_eq!(bodies, ["first", "second"]);
        assert_eq!(store.expire(50).unwrap(), Some(50 + 7 * DAY));
        assert_eq!(stored(&store), 2);
    }

    /// 300 messages, every third with the secret in all its texts. Their
    /// numbers are 1 to 300.
    fn with_secrets() -> Vec<Event> {
        (0..300_u32)
            .map(|i| {
                let secret = i % 3 == 0;
                let word = if secret { SECRET } else { "plain-0000" };
                Event::Notify(Incoming {
                    app: format!("{word}\n"),
                    app_name: word.to_string(),
                    desktop_entry: word.to_string(),
                    icon: word.to_string(),
                    summary: word.to_string(),
                    body: word.repeat(100),
                    // The secrets are old enough to expire before the others.
                    ..incoming(word, i + 1, if secret { NOW - 6 * DAY } else { NOW })
                })
            })
            .collect()
    }

    #[test]
    fn deleted_text_is_not_in_the_files() {
        #[derive(Clone, Copy, Debug)]
        enum Way {
            Delete,
            Closed,
            Replaced,
            Purge,
            Expire,
            DaysZero,
        }
        /// Removes the messages of `word` in this way.
        fn remove(store: &mut Store, way: Way, word: &str) {
            let rows = all(store, word);
            match way {
                Way::Delete => {
                    for row in rows {
                        assert!(store.delete(row.id, NOW).unwrap());
                    }
                }
                Way::Closed => {
                    let events: Vec<Event> =
                        rows.iter().map(|r| Event::Closed(r.plasma_id)).collect();
                    store.apply(&events, NOW).unwrap();
                }
                Way::Replaced => {
                    let events: Vec<Event> = rows
                        .iter()
                        .map(|r| replacement("other", r.plasma_id, NOW, "gone"))
                        .collect();
                    store.apply(&events, NOW).unwrap();
                }
                Way::Purge => {
                    let token = store.hide(Some(&format!("{word}\n"))).unwrap();
                    purge(store, token, NOW);
                }
                Way::Expire => {
                    let later = if word == SECRET { 2 } else { 8 };
                    store.expire(NOW + later * DAY).unwrap();
                }
                Way::DaysZero => store.set_retention_days(0, NOW).unwrap(),
            }
        }

        for way in [
            Way::Delete,
            Way::Closed,
            Way::Replaced,
            Way::Purge,
            Way::Expire,
            Way::DaysZero,
        ] {
            let tmp = TempDir::new();
            let dir = tmp.history();
            let mut store = Store::open(&dir, NOW).unwrap();
            store.apply(&with_secrets(), NOW).unwrap();
            store.settle().unwrap();
            assert!(files_hold(&dir, SECRET), "{way:?}");

            remove(&mut store, way, SECRET);
            store.settle().unwrap();
            assert!(!files_hold(&dir, SECRET), "{way:?}");

            // Then everything else: an emptied database is small again.
            match way {
                Way::Replaced => {
                    remove(&mut store, Way::DaysZero, "other");
                }
                Way::DaysZero => {}
                _ => remove(&mut store, way, "plain-0000"),
            }
            store.settle().unwrap();
            assert_eq!(stored(&store), 0, "{way:?}");
            assert!(!files_hold(&dir, "plain-0000"), "{way:?}");
            let size = fs::metadata(dir.join("history.db")).unwrap().len();
            assert!(size < 100 * 1024, "{way:?}: {size} bytes");
        }
    }

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    fn set_mode(path: &Path, mode: u32) {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
    }

    /// Runs itself again in a shell with umask 000.
    #[test]
    fn permissions() {
        const CHILD: &str = "HISTORY_PERMISSIONS_DIR";
        let Some(base) = std::env::var_os(CHILD).map(PathBuf::from) else {
            let tmp = TempDir::new();
            let output = Command::new("sh")
                .args(["-c", "umask 000 && exec \"$@\"", "sh"])
                .arg(std::env::current_exe().unwrap())
                .args(["--exact", "history::store::tests::permissions"])
                .arg("--nocapture")
                .env(CHILD, &tmp.0)
                .output()
                .unwrap();
            let said = String::from_utf8_lossy(&output.stdout).into_owned()
                + &String::from_utf8_lossy(&output.stderr);
            assert!(output.status.success(), "{said}");
            assert!(said.contains("1 passed"), "{said}");
            return;
        };

        // The umask is what the test says it is.
        let probe = base.join("probe");
        fs::write(&probe, "").unwrap();
        assert_eq!(mode(&probe), 0o666);

        let dir = base.join("share").join("history");
        let files = ["history.db", "history.db-wal", "history.db-shm"];
        let mut store = Store::open(&dir, 0).unwrap();
        apply(&mut store, &[notify("app", 0, 10)]);
        assert_eq!(mode(&dir), 0o700);
        for name in files {
            assert_eq!(mode(&dir.join(name)), 0o600, "{name}");
        }
        drop(store);

        // What is there with other modes is made private.
        set_mode(&dir, 0o755);
        set_mode(&dir.join("history.db"), 0o644);
        // Not empty: SQLite itself corrects the mode of an empty one.
        fs::write(dir.join("history.db-wal"), noise(100)).unwrap();
        set_mode(&dir.join("history.db-wal"), 0o644);
        let mut store = Store::open(&dir, 0).unwrap();
        apply(&mut store, &[notify("app", 0, 20)]);
        assert_eq!(mode(&dir), 0o700);
        for name in files {
            assert_eq!(mode(&dir.join(name)), 0o600, "{name}");
        }
    }

    #[test]
    fn damaged_file_is_set_aside() {
        // A database whose newest write is still in its WAL.
        let tmp = TempDir::new();
        let source = tmp.history();
        let mut store = open(&source);
        let filler: Vec<Event> = (1..=400)
            .map(|time| {
                Event::Notify(Incoming {
                    body: "filler".repeat(80),
                    ..incoming("app", 0, time)
                })
            })
            .collect();
        apply(&mut store, &filler);
        store.settle().unwrap();
        let last = Event::Notify(Incoming {
            body: SECRET.to_string(),
            ..incoming("app", 0, 401)
        });
        apply(&mut store, &[last]);
        let read = |name: &str| fs::read(source.join(name)).unwrap();
        let (database, wal, shm) = (
            read("history.db"),
            read("history.db-wal"),
            read("history.db-shm"),
        );
        assert!(!bytes_hold(&database, SECRET) && bytes_hold(&wal, SECRET));
        drop(store);

        // A database that was never folded in: its WAL holds every page.
        let young = tmp.0.join("young");
        let mut store = open(&young);
        let secret = Event::Notify(Incoming {
            body: SECRET.to_string(),
            ..incoming("app", 0, 1)
        });
        apply(&mut store, &[secret]);
        let read = |name: &str| fs::read(young.join(name)).unwrap();
        let (whole_wal, whole_shm) = (read("history.db-wal"), read("history.db-shm"));
        assert!(bytes_hold(&whole_wal, SECRET));
        drop(store);

        let mut torn = database.clone();
        let page = 4096;
        let middle = torn.len() / page / 2 * page;
        torn[middle..middle + page].copy_from_slice(&noise(page));

        for (case, damaged, wal, shm) in [
            ("noise", noise(8 * page), &wal, &shm),
            ("torn", torn, &wal, &shm),
            ("noise, whole WAL", noise(8 * page), &whole_wal, &whole_shm),
        ] {
            let dir = tmp.0.join(case);
            fs::create_dir(&dir).unwrap();
            fs::write(dir.join("history.db"), &damaged).unwrap();
            fs::write(dir.join("history.db-wal"), wal).unwrap();
            fs::write(dir.join("history.db-shm"), shm).unwrap();
            let broken = dir.join("history.db.broken");

            let mut store = Store::open(&dir, NOW).unwrap();
            assert_eq!(stored(&store), 0, "{case}");
            assert_eq!(fs::read(&broken).unwrap(), damaged, "{case}");
            assert!(!files_hold(&dir, SECRET), "{case}");
            let copies = fs::read_dir(&dir)
                .unwrap()
                .filter(|entry| {
                    let name = entry.as_ref().unwrap().file_name();
                    name.to_string_lossy().starts_with("history.db.broken")
                })
                .count();
            assert_eq!(copies, 1, "{case}");
            assert!(apply(&mut store, &[notify("app", 0, 10)]), "{case}");
            drop(store);

            // The copy goes after 7 days.
            drop(Store::open(&dir, NOW + 7 * DAY - 1).unwrap());
            assert!(broken.exists(), "{case}");
            drop(Store::open(&dir, NOW + 7 * DAY).unwrap());
            assert!(!broken.exists(), "{case}");
        }

        // Without a restart the expiry timer removes it.
        let dir = tmp.0.join("timer");
        fs::create_dir(&dir).unwrap();
        fs::write(dir.join("history.db"), "not a database").unwrap();
        let broken = dir.join("history.db.broken");
        let mut store = Store::open(&dir, NOW).unwrap();
        assert_eq!(store.expire(NOW).unwrap(), Some(NOW + 7 * DAY));
        assert!(broken.exists());
        assert_eq!(store.expire(NOW + 7 * DAY).unwrap(), None);
        assert!(!broken.exists());
        drop(store);

        // A copy without a date, as after a crash while setting aside.
        fs::write(&broken, "old").unwrap();
        drop(Store::open(&dir, NOW).unwrap());
        assert!(broken.exists());
        drop(Store::open(&dir, NOW + 7 * DAY).unwrap());
        assert!(!broken.exists());
    }

    #[test]
    fn the_database_is_set_up_as_planned() {
        let tmp = TempDir::new();
        let store = open(&tmp.history());
        let value = |name: &str| {
            let sql = format!("PRAGMA {name}");
            store
                .connection
                .query_row(&sql, [], |row| row.get::<_, rusqlite::types::Value>(0))
                .unwrap()
        };
        assert_eq!(value("journal_mode"), "wal".to_string().into());
        for (name, expected) in [
            ("auto_vacuum", 2_i64), // incremental
            ("synchronous", 1),     // normal
            ("secure_delete", 1),
            ("cache_size", -2048),
            ("temp_store", 2), // memory
            ("user_version", 1),
        ] {
            assert_eq!(value(name), expected.into(), "{name}");
        }
    }

    #[test]
    fn a_closed_store_leaves_no_wal() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        // A new database, then one that is opened again.
        for time in [1, 2] {
            let mut store = open(&dir);
            apply(&mut store, &[notify("app", 0, time)]);
            drop(store);
            assert!(!dir.join("history.db-wal").exists());
        }
        assert_eq!(stored(&open(&dir)), 2);
    }

    #[test]
    fn full_disk_is_an_error() {
        let tmp = TempDir::new();
        let mut store = open(&tmp.history());
        apply(&mut store, &series("app", 3));
        store.settle().unwrap();
        let limit = |store: &Store, pages: i64| {
            let sql = format!("PRAGMA max_page_count = {pages}");
            store
                .connection
                .query_row(&sql, [], |row| row.get::<_, i64>(0))
                .unwrap();
        };
        let pages = store
            .connection
            .query_row("PRAGMA page_count", [], |row| row.get(0))
            .unwrap();
        limit(&store, pages);

        let big: Vec<Event> = (4..9)
            .map(|time| {
                Event::Notify(Incoming {
                    body: SECRET.repeat(400),
                    ..incoming("app", 0, time)
                })
            })
            .collect();
        let error = store.apply(&big, 0).unwrap_err();
        assert!(error.to_string().contains("full"), "{error}");
        assert!(!error.to_string().contains(SECRET), "{error}");
        let error = store.probe().unwrap_err();
        assert!(error.to_string().contains("full"), "{error}");
        // Nothing of the failed batch is there, and reading works.
        assert_eq!(stored(&store), 3);
        assert_eq!(all(&store, "app").len(), 3);

        limit(&store, 1_000_000);
        store.probe().unwrap();
        assert!(apply(&mut store, &big));
        assert_eq!(stored(&store), 8);
    }

    #[test]
    fn damage_is_told_from_other_errors() {
        let of = |code| {
            let error = rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(code), None);
            failed("storing")(error)
        };
        // Corrupt, corrupt index, not a database.
        for code in [11, 779, 26] {
            assert!(of(code).damaged(), "{}", of(code));
        }
        // Busy, disk full, I/O, too big, constraint.
        for code in [5, 13, 266, 18, 19] {
            assert!(!of(code).damaged(), "{}", of(code));
        }
        // An error of the system with such a number is none of SQLite's.
        let refused = io::Error::from_raw_os_error(11);
        assert!(!io_failed("directory")(refused).damaged());
    }

    #[test]
    fn the_days_outlive_a_damaged_database() {
        for days in [0, 12] {
            let tmp = TempDir::new();
            let dir = tmp.history();
            let mut store = Store::open(&dir, NOW).unwrap();
            store.set_retention_days(days, NOW).unwrap();
            drop(store);
            let kept = dir.join("retention");
            let mode = fs::metadata(&kept).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600);
            fs::write(dir.join("history.db"), noise(8192)).unwrap();

            let mut store = Store::open(&dir, NOW).unwrap();
            assert_eq!(store.retention_days(), days);
            assert_eq!(dir.join("history.db.broken").exists(), days > 0);
            let stored = store.apply(&[notify("a", 1, NOW)], NOW).unwrap();
            assert_eq!(stored, days > 0);
        }
    }

    #[test]
    fn the_database_says_the_days_and_the_file_only_a_new_one() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        let kept = dir.join("retention");
        let mut store = Store::open(&dir, NOW).unwrap();
        store.set_retention_days(12, NOW).unwrap();
        drop(store);
        fs::write(&kept, "3").unwrap();
        assert_eq!(Store::open(&dir, NOW).unwrap().retention_days(), 12);
        for nonsense in ["", "31", "-1", "seven", "12 days", "123456789012345678"] {
            fs::write(&kept, nonsense).unwrap();
            fs::remove_file(dir.join("history.db")).unwrap();
            let store = Store::open(&dir, NOW).unwrap();
            assert_eq!(store.retention_days(), 7, "{nonsense:?}");
        }
        fs::remove_file(&kept).unwrap();
        fs::create_dir(&kept).unwrap();
        fs::remove_file(dir.join("history.db")).unwrap();
        assert_eq!(Store::open(&dir, NOW).unwrap().retention_days(), 7);
    }

    /// The days of the store that follows when the database in `dir` is damaged.
    fn days_after_damage(dir: &Path) -> u32 {
        fs::write(dir.join("history.db"), noise(8192)).unwrap();
        Store::open(dir, NOW).unwrap().retention_days()
    }

    /// A history with 0 days.
    fn switched_off(dir: &Path) -> Store {
        let mut store = Store::open(dir, NOW).unwrap();
        store.set_retention_days(0, NOW).unwrap();
        store
    }

    #[test]
    fn days_that_could_not_be_set_are_not_kept_beside_the_database() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        let mut store = switched_off(&dir);
        store.refuse_writes(true);
        store.set_retention_days(12, NOW).unwrap_err();
        assert_eq!(store.retention_days(), 0);
        drop(store);
        assert_eq!(days_after_damage(&dir), 0);
    }

    #[test]
    fn opening_keeps_the_days_of_the_database_beside_it() {
        // Missing, as with a database from before there was such a file, and
        // left behind by a change that never reached the database.
        for stale in [None, Some("12"), Some("nonsense")] {
            let tmp = TempDir::new();
            let dir = tmp.history();
            drop(switched_off(&dir));
            let kept = dir.join("retention");
            match stale {
                Some(text) => fs::write(&kept, text).unwrap(),
                None => fs::remove_file(&kept).unwrap(),
            }
            assert_eq!(Store::open(&dir, NOW).unwrap().retention_days(), 0);
            assert_eq!(days_after_damage(&dir), 0, "{stale:?}");
        }
    }

    #[test]
    fn days_that_cannot_be_kept_beside_the_database_do_not_stop_the_start() {
        let tmp = TempDir::new();
        let dir = tmp.history();
        drop(switched_off(&dir));
        let kept = dir.join("retention");
        fs::remove_file(&kept).unwrap();
        fs::create_dir(&kept).unwrap();
        assert_eq!(Store::open(&dir, NOW).unwrap().retention_days(), 0);
    }

    /// A database that follows another one, after damage, gives no id that a
    /// Center can still hold from the one before.
    #[test]
    fn a_new_database_starts_its_ids_elsewhere() {
        // Of a heard message and of one added late.
        let first_ids = |dir: &Path, now_ms: i64| {
            let mut store = Store::open(dir, now_ms).unwrap();
            apply(&mut store, &[notify("heard", 1, 10)]);
            let added = store.add_missed(&[late("late", 2, 10)], 10).unwrap();
            assert_eq!(added.stored, 1);
            (all(&store, "heard")[0].id, all(&store, "late")[0].id)
        };
        let tmp = TempDir::new();
        let (early_heard, early_late) = first_ids(&tmp.history().join("a"), NOW);
        let (heard, late_id) = first_ids(&tmp.history().join("b"), NOW + 1);
        assert!(heard >= early_heard + 1000, "{early_heard} {heard}");
        assert!(late_id <= early_late - 1000, "{early_late} {late_id}");
        // Held exactly by JavaScript, and what is heard above what is added.
        for now_ms in [0, -5, NOW, i64::MAX] {
            let dir = tmp.history().join(now_ms.to_string());
            let (heard, late_id) = first_ids(&dir, now_ms);
            assert!(heard > HEARD && heard < (1 << 53), "{now_ms}: {heard}");
            assert!(late_id > 0 && late_id < HEARD, "{now_ms}: {late_id}");
        }
    }

    #[test]
    fn a_database_keeps_its_ids() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        apply(&mut store, &[notify("a", 1, 10)]);
        store.add_missed(&[late("b", 2, 10)], 10).unwrap();
        let (heard, added) = (all(&store, "a")[0].id, all(&store, "b")[0].id);
        drop(store);
        let mut store = Store::open(&tmp.history(), NOW + 100_000).unwrap();
        apply(&mut store, &[notify("a", 3, 11)]);
        store.add_missed(&[late("b", 4, 11)], 11).unwrap();
        assert_eq!(all(&store, "a")[0].id, heard + 1);
        assert_eq!(all(&store, "b")[0].id, added - 1);
    }

    /// Cleared on one Center, another can still hand the message over, and
    /// Plasma may have a newer one under the number by then.
    #[test]
    fn only_the_version_that_was_removed_is_held_back() {
        let then = NOW - 10_000;
        for way in ["delete", "purge", "restart"] {
            let tmp = TempDir::new();
            let mut store = Store::open(&tmp.history(), NOW).unwrap();
            apply(&mut store, &[notify("a", 7, then)]);
            match way {
                "delete" => {
                    let id = all(&store, "a")[0].id;
                    assert!(store.delete(id, NOW).unwrap());
                }
                "purge" => {
                    let token = store.hide(None).unwrap();
                    purge(&mut store, token, NOW);
                }
                _ => {
                    store.hide(None).unwrap();
                    drop(store);
                    store = Store::open(&tmp.history(), NOW).unwrap();
                }
            }
            // The same version, as Plasma may date it, and an older one.
            for time in [then, then + SAME_VERSION_MS, then - 5000] {
                assert!(
                    store.missing(&[(7, time)], NOW).unwrap().is_empty(),
                    "{way}"
                );
                assert_eq!(add_late(&mut store, &[late("a", 7, time)], NOW), 0, "{way}");
            }
            let newer = then + SAME_VERSION_MS + 1;
            assert_eq!(store.missing(&[(7, newer)], NOW).unwrap(), [7], "{way}");
            assert_eq!(
                add_late(&mut store, &[late("a", 7, newer)], NOW),
                1,
                "{way}"
            );
        }
    }

    /// What Plasma itself took away stays away, whatever time it is given.
    #[test]
    fn what_plasma_closed_is_held_back_in_every_version() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        apply(&mut store, &[notify("a", 7, NOW - 10_000)]);
        store.apply(&[Event::Closed(7)], NOW).unwrap();
        assert!(store.missing(&[(7, NOW)], NOW).unwrap().is_empty());
        assert_eq!(add_late(&mut store, &[late("a", 7, NOW)], NOW), 0);
    }

    #[test]
    fn newer_schema_is_left_alone() {
        // With its WAL folded in, and with a WAL left behind.
        for keep_wal in [false, true] {
            let tmp = TempDir::new();
            let dir = tmp.history();
            fs::create_dir(&dir).unwrap();
            let database = dir.join("history.db");
            let connection = Connection::open(&database).unwrap();
            connection
                .query_row("PRAGMA journal_mode=WAL", [], |row| row.get::<_, String>(0))
                .unwrap();
            connection
                .set_db_config(DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, keep_wal)
                .unwrap();
            connection
                .execute_batch("CREATE TABLE future(x); PRAGMA user_version = 99")
                .unwrap();
            drop(connection);
            let files = || {
                (
                    fs::read(&database).unwrap(),
                    fs::read(dir.join("history.db-wal")).ok(),
                )
            };
            let before = files();
            assert_eq!(before.1.is_some(), keep_wal);

            let error = Store::open(&dir, NOW).unwrap_err();
            assert!(error.to_string().contains("newer"), "{error}");
            assert!(files() == before, "keep_wal {keep_wal}");
            assert!(!dir.join("history.db.broken").exists());
        }
    }

    /// `(median, slowest)` of the times, in milliseconds.
    fn summary(mut times: Vec<f64>) -> (f64, f64) {
        times.sort_by(f64::total_cmp);
        (times[times.len() / 2], times[times.len() - 1])
    }

    fn timed<T>(times: &mut Vec<f64>, run: impl FnOnce() -> T) -> T {
        let start = Instant::now();
        let result = run();
        times.push(start.elapsed().as_secs_f64() * 1000.0);
        result
    }

    /// What the Center hands over: a message with the time it was created.
    fn late(app: &str, number: u32, time_ms: i64) -> (Incoming, i64) {
        (incoming(app, number, time_ms), time_ms)
    }

    fn add_late(store: &mut Store, missed: &[(Incoming, i64)], now_ms: i64) -> u32 {
        store.add_missed(missed, now_ms).unwrap().stored
    }

    #[test]
    fn missing_is_what_is_not_there_in_a_newer_version() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let then = NOW - 10_000;
        store
            .apply(&[notify("app", 1, then), notify("gone", 2, then)], NOW)
            .unwrap();
        // Undo can still bring it back.
        store.hide(Some("gone\n")).unwrap();
        let held = [
            (1, then),
            (1, then - 5_000),
            (1, then + 2_000),
            (1, then + 2_001),
            (2, then),
            (3, then),
            (4, NOW - 7 * DAY),
            (5, NOW - 7 * DAY + 1),
        ];
        assert_eq!(store.missing(&held, NOW).unwrap(), [1, 3, 5]);
        store.set_retention_days(0, NOW).unwrap();
        assert_eq!(store.missing(&held, NOW).unwrap(), [] as [u32; 0]);
    }

    #[test]
    fn numbers_from_before_a_restart_of_plasma_are_missing() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store
            .apply(&[owner("bus", ":1.5"), notify("app", 1, NOW)], NOW)
            .unwrap();
        assert_eq!(store.missing(&[(1, NOW)], NOW).unwrap(), [] as [u32; 0]);
        store.apply(&[owner("bus", ":1.9")], NOW).unwrap();
        assert_eq!(store.missing(&[(1, NOW)], NOW).unwrap(), [1]);
    }

    #[test]
    fn a_message_added_late_is_as_a_heard_one() {
        let (heard, late_dir) = (TempDir::new(), TempDir::new());
        let mut heard = Store::open(&heard.history(), NOW).unwrap();
        let mut added = Store::open(&late_dir.history(), NOW).unwrap();
        let message = Incoming {
            critical: true,
            ..incoming("app", 7, NOW - 60_000)
        };
        heard.apply(&[Event::Notify(message.clone())], NOW).unwrap();
        assert_eq!(add_late(&mut added, &[(message, NOW - 60_000)], NOW), 1);
        // All but the id, which says which way it came.
        let mut listed = all(&added, "app");
        assert_eq!(listed.len(), 1);
        listed[0].id = all(&heard, "app")[0].id;
        assert_eq!(listed, all(&heard, "app"));
    }

    #[test]
    fn its_place_follows_its_time_and_it_keeps_when_it_was_created() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store
            .apply(
                &[notify("app", 1, NOW - 30), notify("app", 3, NOW - 10)],
                NOW,
            )
            .unwrap();
        let (message, _) = late("app", 2, NOW - 20);
        let missed = [(message, NOW - 25)];
        let added = store.add_missed(&missed, NOW).unwrap();
        assert_eq!(
            added,
            Added {
                stored: 1,
                changed: true
            }
        );
        let rows = all(&store, "app");
        let seen: Vec<(u32, i64, i64)> = rows
            .iter()
            .map(|m| (m.plasma_id, m.time_ms, m.created_ms))
            .collect();
        assert_eq!(
            seen,
            [
                (3, NOW - 10, NOW - 10),
                (2, NOW - 20, NOW - 25),
                (1, NOW - 30, NOW - 30)
            ]
        );
    }

    #[test]
    fn added_twice_is_one_row_and_a_newer_version_updates_it() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let then = NOW - 10_000;
        let first = [late("app", 1, then), late("app", 1, then)];
        assert_eq!(add_late(&mut store, &first, NOW), 1);
        let id = all(&store, "app")[0].id;
        for same in [then - 9_000, then, then + 2_000] {
            let again = store.add_missed(&[late("app", 1, same)], NOW).unwrap();
            assert_eq!(
                again,
                Added {
                    stored: 0,
                    changed: false
                },
                "{same}"
            );
        }
        let (mut newer, created) = late("app", 1, then + 2_001);
        newer.body = "newer".to_string();
        assert_eq!(add_late(&mut store, &[(newer, created)], NOW), 1);
        let rows = all(&store, "app");
        assert_eq!(rows.len(), 1);
        let row = &rows[0];
        assert_eq!(
            (row.id, row.body.as_str(), row.time_ms, row.created_ms),
            (id, "newer", then + 2_001, then)
        );
    }

    #[test]
    fn a_hidden_row_stays_hidden_unless_the_version_is_newer() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let then = NOW - 10_000;
        store.apply(&[notify("app", 1, then)], NOW).unwrap();
        let token = store.hide(None).unwrap();
        assert_eq!(add_late(&mut store, &[late("app", 1, then)], NOW), 0);
        assert_eq!(stored(&store), 0);
        // As a replacement that is heard: the new version is not on its way out.
        assert_eq!(
            add_late(&mut store, &[late("app", 1, then + 5_000)], NOW),
            1
        );
        assert!(!store.undo(token).unwrap());
        assert_eq!(stored(&store), 1);
    }

    /// Plasma lists what came in one millisecond by its number. What is added
    /// late comes newest first, in steps.
    #[test]
    fn what_was_missed_in_one_millisecond_is_listed_in_plasmas_order() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let step = |numbers: &[u32]| -> Vec<(Incoming, i64)> {
            numbers.iter().map(|&n| late("app", n, NOW)).collect()
        };
        add_late(&mut store, &step(&[5, 4]), NOW);
        add_late(&mut store, &step(&[2, 3]), NOW);
        add_late(&mut store, &step(&[1]), NOW);
        // And what is heard from then on is newer than all of it.
        store.apply(&[notify("app", 6, NOW)], NOW).unwrap();
        store.apply(&[notify("app", 7, NOW)], NOW).unwrap();
        let listed = all(&store, "app");
        let numbers: Vec<u32> = listed.iter().map(|message| message.plasma_id).collect();
        assert_eq!(numbers, [7, 6, 5, 4, 3, 2, 1]);
        // The Center holds them as numbers of JavaScript.
        assert!(
            listed.iter().all(|message| message.id < 1 << 53),
            "{listed:?}"
        );
        // One that is gone does not lend its id to the next.
        let lowest = listed.last().unwrap().id;
        store.apply(&closes([1]), NOW).unwrap();
        add_late(&mut store, &step(&[8]), NOW);
        assert!(
            all(&store, "app")
                .iter()
                .all(|message| message.id != lowest)
        );
    }

    fn closes(numbers: impl IntoIterator<Item = u32>) -> Vec<Event> {
        numbers.into_iter().map(Event::Closed).collect()
    }

    #[test]
    fn what_plasma_closed_counts_as_there_for_a_minute() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store.apply(&closes([1]), NOW).unwrap();
        let held = [(1, NOW), (2, NOW)];
        assert_eq!(store.missing(&held, NOW + 59_999).unwrap(), [2]);
        let late = [late("app", 1, NOW)];
        assert_eq!(add_late(&mut store, &late, NOW + 59_999), 0);
        assert_eq!(store.missing(&held, NOW + 60_000).unwrap(), [1, 2]);
        assert_eq!(add_late(&mut store, &late, NOW + 60_000), 1);
    }

    #[test]
    fn at_most_two_thousand_closed_numbers_are_remembered() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store.apply(&closes(1..=2000), NOW).unwrap();
        // Closed again: the same number, not one more.
        store.apply(&closes([1]), NOW).unwrap();
        let oldest = [(1, NOW), (2, NOW), (3, NOW)];
        assert_eq!(store.missing(&oldest, NOW).unwrap(), [] as [u32; 0]);
        store.apply(&closes([2001]), NOW).unwrap();
        assert_eq!(store.missing(&oldest, NOW).unwrap(), [2]);
    }

    /// Plasma holds at most 1,000: a purge of all of them leaves room.
    #[test]
    fn a_purge_of_all_plasma_holds_pushes_out_nothing_closed_since_or_before() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        // By ×, a moment before the purge.
        store.apply(&closes([1001]), NOW).unwrap();
        let events: Vec<Event> = (1..=1000).map(|n| notify("app", n, NOW)).collect();
        store.apply(&events, NOW).unwrap();
        let token = store.hide(None).unwrap();
        purge(&mut store, token, NOW);
        let mut held = same([1, 1000]);
        held.extend(newer([1001]));
        assert_eq!(store.missing(&held, NOW).unwrap(), [] as [u32; 0]);
    }

    #[test]
    fn what_is_over_leaves_the_list() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store.apply(&closes(1..=3), NOW).unwrap();
        store.apply(&closes([4]), NOW + 59_999).unwrap();
        assert_eq!(store.closed.0.len(), 4);
        store.apply(&closes([5]), NOW + 60_000).unwrap();
        assert_eq!(store.closed.0.len(), 2);
    }

    /// The versions the store had: what it removed itself stays away.
    fn same(numbers: impl IntoIterator<Item = u32>) -> Vec<(u32, i64)> {
        numbers.into_iter().map(|n| (n, NOW)).collect()
    }

    /// Versions newer than any that is stored: of what Plasma closed, only its
    /// number is left out.
    fn newer(numbers: impl IntoIterator<Item = u32>) -> Vec<(u32, i64)> {
        numbers.into_iter().map(|n| (n, NOW + 30_000)).collect()
    }

    fn numbers_of(store: &Store, app: &str) -> Vec<u32> {
        all(store, app).iter().map(|m| m.plasma_id).collect()
    }

    fn three(tmp: &TempDir) -> Store {
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let events = [1, 2, 3].map(|n| notify("app", n, NOW));
        store.apply(&events, NOW).unwrap();
        store
    }

    #[test]
    fn what_is_deleted_counts_as_closed() {
        let tmp = TempDir::new();
        let mut store = three(&tmp);
        let id = all(&store, "app")[2].id;
        assert!(store.delete(id, NOW).unwrap());
        assert_eq!(store.missing(&same([1, 2, 3, 4]), NOW).unwrap(), [4]);
        assert_eq!(add_late(&mut store, &[late("app", 1, NOW)], NOW), 0);
    }

    #[test]
    fn what_is_purged_counts_as_closed_and_what_is_undone_does_not() {
        let tmp = TempDir::new();
        let mut store = three(&tmp);
        let token = store.hide(None).unwrap();
        assert!(store.undo(token).unwrap());
        assert_eq!(store.missing(&newer([1, 2, 3]), NOW).unwrap(), [1, 2, 3]);
        let token = store.hide(None).unwrap();
        purge(&mut store, token, NOW);
        assert_eq!(store.missing(&same([1, 2, 3, 4]), NOW).unwrap(), [4]);
    }

    #[test]
    fn what_was_hidden_when_the_agent_stopped_counts_as_closed() {
        let tmp = TempDir::new();
        let mut store = three(&tmp);
        store.apply(&[owner("bus", ":1.5")], NOW).unwrap();
        store.apply(&[notify("app", 4, NOW)], NOW).unwrap();
        store.hide(None).unwrap();
        drop(store);
        let mut store = Store::open(&tmp.history(), NOW + 1000).unwrap();
        // The watcher finds the same server.
        store.apply(&[owner("bus", ":1.5")], NOW + 1000).unwrap();
        assert_eq!(store.missing(&same([4, 5]), NOW + 1000).unwrap(), [5]);
        store
            .apply(&[notify("app", 4, NOW + 1000)], NOW + 1000)
            .unwrap();
        assert_eq!(numbers_of(&store, "app"), [4]);
    }

    #[test]
    fn what_retention_removes_does_not_count_as_closed() {
        let tmp = TempDir::new();
        let mut store = three(&tmp);
        store.set_retention_days(0, NOW).unwrap();
        store.set_retention_days(30, NOW).unwrap();
        assert_eq!(store.missing(&newer([1, 2, 3]), NOW).unwrap(), [1, 2, 3]);
        let full: Vec<Event> = (1..=MAX_ROWS + 1)
            .map(|n| notify("app", n, NOW + i64::from(n)))
            .collect();
        store.apply(&full, NOW).unwrap();
        // 1 is gone, 2 is stored in an older version: neither is closed.
        assert_eq!(store.missing(&newer([1, 2]), NOW).unwrap(), [1, 2]);
    }

    /// Plasma's newest, which have the highest numbers, are what it still holds.
    #[test]
    fn of_many_deleted_at_once_the_highest_numbers_are_remembered() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let events: Vec<Event> = (1..=2005).rev().map(|n| notify("app", n, NOW)).collect();
        store.apply(&events, NOW).unwrap();
        let token = store.hide(None).unwrap();
        purge(&mut store, token, NOW);
        let held = same([1, 5, 6, 2005]);
        assert_eq!(store.missing(&held, NOW).unwrap(), [1, 5]);
    }

    #[test]
    fn a_clock_set_back_keeps_no_number_closed() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        store.apply(&closes([1]), NOW).unwrap();
        assert_eq!(store.missing(&[(1, NOW - 5)], NOW).unwrap(), [] as [u32; 0]);
        assert_eq!(store.missing(&[(1, NOW - 5)], NOW - 1).unwrap(), [1]);
    }

    /// Heard first and added late with the same millisecond: the heard one is
    /// the newer.
    fn heard_is_above_late(store: &mut Store, heard: u32) {
        store.apply(&[notify("app", heard, NOW)], NOW).unwrap();
        let missed: Vec<(Incoming, i64)> =
            (1..=3).rev().map(|n| late("app", heard - n, NOW)).collect();
        assert_eq!(add_late(store, &missed, NOW), 3);
        let listed = all(store, "app");
        let numbers: Vec<u32> = listed.iter().map(|m| m.plasma_id).collect();
        assert_eq!(numbers, [heard, heard - 1, heard - 2, heard - 3]);
        for (at, message) in listed.iter().enumerate() {
            let newer = store.count_newer(position(message)).unwrap();
            assert_eq!(newer, u32::try_from(at).unwrap(), "{}", message.plasma_id);
        }
    }

    fn clear(store: &mut Store) {
        let token = store.hide(None).unwrap();
        purge(store, token, NOW);
    }

    #[test]
    fn heard_messages_have_the_higher_ids_from_the_first_on() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        // A new database.
        heard_is_above_late(&mut store, 10);
        // All deleted.
        clear(&mut store);
        heard_is_above_late(&mut store, 20);
        // A damaged one set aside.
        drop(store);
        fs::write(tmp.history().join(DATABASE), "noise, not a database").unwrap();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        assert_eq!(stored(&store), 0);
        heard_is_above_late(&mut store, 30);
    }

    fn wal(tmp: &TempDir) -> u64 {
        fs::metadata(tmp.history().join(WAL)).map_or(0, |found| found.len())
    }

    const NOTHING: Added = Added {
        stored: 0,
        changed: false,
    };

    #[test]
    fn adding_what_is_there_or_too_old_writes_nothing() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let held = [late("app", 1, NOW), late("app", 2, NOW)];
        assert_eq!(add_late(&mut store, &held, NOW), 2);
        assert!(store.settle().unwrap());
        let old = [late("app", 3, NOW - 31 * DAY)];
        for (what, missed) in [("there", &held[..]), ("old", &old[..]), ("none", &[])] {
            assert_eq!(store.add_missed(missed, NOW).unwrap(), NOTHING, "{what}");
            assert_eq!(wal(&tmp), 0, "{what}");
        }
    }

    #[test]
    fn adding_what_the_limit_would_drop_at_once_writes_nothing() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let full: Vec<Event> = (1..=MAX_ROWS)
            .map(|n| notify("app", n, NOW - 100_000 + i64::from(n)))
            .collect();
        store.apply(&full, NOW).unwrap();
        assert!(store.settle().unwrap());
        // Older than all, and of the same millisecond as the oldest.
        let dropped = [
            late("app", MAX_ROWS + 1, NOW - 200_000),
            late("app", MAX_ROWS + 2, NOW - 99_999),
        ];
        assert_eq!(store.add_missed(&dropped, NOW).unwrap(), NOTHING);
        assert_eq!(wal(&tmp), 0);
        let mixed = [late("app", MAX_ROWS + 3, NOW), dropped[0].clone()];
        let added = store.add_missed(&mixed, NOW).unwrap();
        assert_eq!(
            added,
            Added {
                stored: 1,
                changed: true
            }
        );
        assert_eq!(stored(&store), MAX_ROWS);
    }

    #[test]
    fn a_number_twice_in_one_step_counts_once_and_the_newer_stays() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let (old, new) = (late("app", 5, NOW - 10_000), late("app", 5, NOW));
        assert_eq!(add_late(&mut store, &[old.clone(), new.clone()], NOW), 1);
        let other = [late("app", 6, NOW), late("app", 6, NOW - 10_000)];
        assert_eq!(add_late(&mut store, &other, NOW), 1);
        let mut times: Vec<(u32, i64)> = all(&store, "app")
            .iter()
            .map(|m| (m.plasma_id, m.time_ms))
            .collect();
        times.sort_unstable();
        assert_eq!(times, [(5, NOW), (6, NOW)]);
    }

    #[test]
    fn another_owner_of_the_service_forgets_what_was_closed() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let closed = [owner("bus", ":1.5"), Event::Closed(1)];
        store.apply(&closed, NOW).unwrap();
        // The watcher says it again when it has lost the bus.
        store.apply(&[owner("bus", ":1.5")], NOW).unwrap();
        assert_eq!(store.missing(&[(1, NOW)], NOW).unwrap(), [] as [u32; 0]);
        store.apply(&[owner("bus", ":1.9")], NOW).unwrap();
        assert_eq!(store.missing(&[(1, NOW)], NOW).unwrap(), [1]);
    }

    #[test]
    fn what_is_added_late_is_held_to_the_days_and_the_limit() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let full: Vec<Event> = (0..i64::from(MAX_ROWS))
            .map(|i| notify("app", 0, NOW - 10_000 + i))
            .collect();
        store.apply(&full, NOW).unwrap();
        // Too old, and older than all of a full history.
        let missed = [
            late("old", 1, NOW - 7 * DAY),
            late("older", 2, NOW - 20_000),
            late("new", 3, NOW - 1),
        ];
        assert_eq!(add_late(&mut store, &missed, NOW), 1);
        assert_eq!(stored(&store), MAX_ROWS);
        assert_eq!(all(&store, "new").len(), 1);
        assert_eq!(all(&store, "old").len() + all(&store, "older").len(), 0);

        store.set_retention_days(0, NOW).unwrap();
        let added = store.add_missed(&[late("app", 4, NOW)], NOW).unwrap();
        assert_eq!(
            added,
            Added {
                stored: 0,
                changed: false
            }
        );
        assert_eq!(stored(&store), 0);
    }

    /// The fastest of five runs, in milliseconds: others share the machine.
    fn fastest(mut run: impl FnMut()) -> f64 {
        let mut times = Vec::new();
        for _ in 0..5 {
            timed(&mut times, &mut run);
        }
        times.into_iter().fold(f64::MAX, f64::min)
    }

    #[test]
    fn a_step_is_short() {
        let tmp = TempDir::new();
        let mut store = Store::open(&tmp.history(), NOW).unwrap();
        let full: Vec<Event> = (1..=MAX_ROWS)
            .map(|i| notify("app", i, NOW - 10_000 + i64::from(i)))
            .collect();
        store.apply(&full, NOW).unwrap();
        store.apply(&closes(100_001..=102_000), NOW).unwrap();
        let held: Vec<(u32, i64)> = (1..=50).map(|i| (i * 100, NOW)).collect();
        let missing = fastest(|| {
            assert_eq!(store.missing(&held, NOW).unwrap().len(), 50);
        });
        let mut number = MAX_ROWS;
        let body = "b".repeat(4096);
        let adding = fastest(|| {
            let missed: Vec<(Incoming, i64)> = (0..50)
                .map(|_| {
                    number += 1;
                    let (mut message, created) = late("app", number, NOW);
                    message.body.clone_from(&body);
                    (message, created)
                })
                .collect();
            assert_eq!(add_late(&mut store, &missed, NOW), 50);
        });
        println!("missing: {missing:.2} ms, add: {adding:.2} ms");
        assert!(missing < 2.0, "{missing} ms");
        assert!(adding < 20.0, "{adding} ms");
    }

    #[test]
    #[ignore = "measurement; run in release mode with --ignored --nocapture"]
    fn store_speed() {
        for (shape, length) in [("usual text", 160), ("longest text", 4096)] {
            let tmp = TempDir::new();
            let dir = tmp.history();
            let mut store = Store::open(&dir, NOW).unwrap();
            // Half of all messages in one group, the rest in 60.
            let batch = |first: i64| -> Vec<Event> {
                (first..first + 100)
                    .map(|i| {
                        let app = if i % 2 == 0 {
                            "big".to_string()
                        } else {
                            format!("app{}", i % 120)
                        };
                        Event::Notify(Incoming {
                            body: "b".repeat(length),
                            ..incoming(&app, u32::try_from(i + 1).unwrap(), NOW + i)
                        })
                    })
                    .collect()
            };
            let (mut filling, mut full, mut groups) = (Vec::new(), Vec::new(), Vec::new());
            let (mut pages, mut opens, mut newer) = (Vec::new(), Vec::new(), Vec::new());
            for number in 0..50 {
                let events = batch(number * 100);
                timed(&mut filling, || store.apply(&events, NOW).unwrap());
            }
            // Full: every batch pushes as many rows out as it brings.
            for number in 50..100 {
                let events = batch(number * 100);
                timed(&mut full, || store.apply(&events, NOW).unwrap());
            }
            assert_eq!(stored(&store), 5000);
            store.settle().unwrap();

            let rows = store
                .page("big\n", START, false, false, 5000)
                .unwrap()
                .messages;
            for i in 0..100 {
                let listed = timed(&mut groups, || store.groups(50).unwrap());
                assert_eq!(listed.groups.len(), 50);
                let at = position(&rows[i * 23 % (rows.len() - 150)]);
                let page = timed(&mut pages, || {
                    store.page("big\n", at, i % 2 == 1, false, 150).unwrap()
                });
                assert!(page.newer + page.older > 0);
                timed(&mut newer, || store.count_newer(at).unwrap());
            }
            let size = fs::metadata(dir.join("history.db")).unwrap().len();
            drop(store);
            for _ in 0..30 {
                drop(timed(&mut opens, || Store::open(&dir, NOW).unwrap()));
            }
            let mut store = Store::open(&dir, NOW).unwrap();
            let (mut hides, mut undos) = (Vec::new(), Vec::new());
            for _ in 0..5 {
                let token = timed(&mut hides, || store.hide(None).unwrap());
                timed(&mut undos, || store.undo(token).unwrap());
            }

            println!("\n5,000 rows, {shape} ({length} bytes), {size} bytes on disk");
            for (name, budget, times) in [
                ("apply of 100, filling", "20", filling),
                ("apply of 100, full", "20", full),
                ("groups(50)", "10", groups),
                ("page of 150", "2", pages),
                ("open", "50", opens),
                ("count_newer", "-", newer),
                ("hide all", "-", hides),
                ("undo all", "-", undos),
            ] {
                let (median, slowest) = summary(times);
                println!(
                    "{name:<24} median {median:8.3} ms  slowest {slowest:8.3} ms  budget {budget}"
                );
            }
        }
    }

    /// A filled store for the benchmark of the Center: one group, texts of
    /// different lengths, the newest a second ago.
    #[test]
    #[ignore = "fills $HISTORY_SEED_DIR with $HISTORY_SEED_ROWS rows"]
    fn seed_for_bench() {
        let (Some(dir), Ok(rows)) = (
            std::env::var_os("HISTORY_SEED_DIR"),
            std::env::var("HISTORY_SEED_ROWS"),
        ) else {
            println!("HISTORY_SEED_DIR and HISTORY_SEED_ROWS are not set: nothing done");
            return;
        };
        let rows: i64 = rows.parse().unwrap();
        let dir = PathBuf::from(dir);
        let now = wall_clock_ms();
        let mut store = Store::open(&dir, now).unwrap();
        let events: Vec<Event> = (0..rows)
            .map(|i| {
                let lines = usize::try_from(i * 7 % 6).unwrap() + 1;
                Event::Notify(Incoming {
                    app: "org.example.bench\n".to_string(),
                    app_name: "Bench Chat".to_string(),
                    desktop_entry: "org.example.bench".to_string(),
                    icon: "dialog-information".to_string(),
                    summary: format!("Message {}", i + 1),
                    body: "A line of a stored message for the benchmark. ".repeat(lines),
                    ..incoming("bench", 0, now - (rows - i) * 1000)
                })
            })
            .collect();
        store.apply(&events, now).unwrap();
        store.settle().unwrap();
        println!("{} rows in {}", stored(&store), dir.display());
    }
}
