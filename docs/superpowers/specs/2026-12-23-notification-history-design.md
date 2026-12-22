# Notification history: paged Notification Center with bounded memory

**Status:** approved by the owner on 2026-12-23. No code yet.
**Part of:** `2026-12-21-suite-performance-design.md`, phase R5, split into R5a (this document) and R5b (§9).

## 1. Goal

The Notification Center reads its messages page by page from disk. Memory stays flat, however many messages arrive or are stored.

Today `plasmashell` keeps up to 1,000 notifications in RAM and loses them at logout. The Center reads the whole list at every update. Messages that wait on the iPhone when it connects never reach the Center.

## 2. The owner's decisions (2026-12-23)

| # | Decision |
|---|---|
| 1 | Old notifications are stored on disk in SQLite, owned by the Rust agent. |
| 2 | They are kept for 7 days, at most 5,000, whichever comes first. A setting changes the number of days. |
| 3 | Text is stored as it is, one-time codes included. The owner knows that the disk is not encrypted. |
| 4 | Grouped by app. Groups: `createdAt` of the newest message descending, then app name ascending. Inside a group: `createdAt` descending, then id descending. |
| 5 | Opening a group loads 100 messages. Each further step loads 50 and drops 50. At most 150 are held, in both directions. |
| 6 | Only one group is open. Opening another collapses the first. |
| 7 | While the user is scrolled down, new messages move nothing. A button "↑ N new" counts them and leads back to the top. |
| 8 | Deleting in the Center deletes on KDE only, never on the iPhone. |
| 9 | Messages that already wait on the iPhone go into the history in the background, without popups. Calls and new messages come first. |
| 10 | A burst from one iPhone app becomes one popup that updates itself. Calls and one-time codes are never merged. |

## 3. Where messages come from

Plasma offers `org.kde.NotificationManager.RegisterWatcher` on `org.freedesktop.Notifications`. It then calls `Notify` and `CloseNotification` of `org.kde.NotificationWatcher` at `/NotificationWatcher` on the registered client. Tried on 2026-12-23 in the isolated session, Plasma 6.7.6:

| Case | Result |
|---|---|
| 1,500 notifications sent in 1.3 s | the watcher received all 1,500 |
| Replaced notification | `Notify` again with `replaces_id` set |
| The app closes its notification | `CloseNotification`, and the signal `NotificationClosed` with reason 3 |
| Popup expired | only the signal, reason 1 |
| Sent before registering | not delivered later |
| `InvokeAction` after the popup expired | works |

So the agent registers as soon as the name has an owner, and again whenever the owner changes. It needs no QML and no bus monitoring. What arrives while the agent is stopped is missing from the history.

**Rules for storing:**

- A replaced notification updates its row and gets the time of the update, as today.
- Closed by the app or dismissed by the user: the row is removed, as today. Expired: it stays. Closing a merged popup (R5b) removes nothing.
- `transient` notifications and apps with "Show in history" switched off in Plasma's own notification settings are not stored. The suite adds no second list of excluded apps.
- Images are not stored; the Center shows only icons today.
- Title and app name are cut at 512 characters, the text at 4,096.
- The agent marks its own popups with a hint, so a phone message is not stored twice.

## 4. Storage

- `~/.local/share/macos-plasma-suite/history/history.db`, directory 0700, files 0600. `rusqlite` with bundled SQLite, one thread of its own, WAL, 2 MB cache.
- Writes are collected for at most 100 ms and saved in one transaction.
- Old rows go when a row is added and by one timer set to the next expiry, at least an hour apart. `secure_delete` overwrites them and the WAL is truncated. Copies made by the file system (Btrfs, snapshots, SSD) are outside our control; the README says so.
- A damaged file is moved to `history.db.broken` (one copy, deleted after 7 days) and a new one is started. If writing fails, for example on a full disk, the module reports `Ready = false` and the Center falls back (§6).
- Measured with text rows: 5,000 take 1 MB, 100,000 take 20 MB; a page of 100 takes less than 0.2 ms in both.

## 5. D-Bus contract

Object `/org/macosglass/Agent/History`, interface `org.macosglass.Agent.History1`.

| Member | Meaning |
|---|---|
| `Ready b`, `LastError s` | as in every module |
| `UnreadCount u` | newer than the last time the Center was opened |
| `RetentionDays u` (rw) | 1 to 30, default 7; stored in the agent's config |
| `ListGroups(t before_ms, s after_app, u limit) → aa{sv}` | app key, name, icon, count, newest message |
| `ListMessages(s app, t from_ms, t from_id, b newer, u limit) → aa{sv}` | rows after or before a position; `limit` at most 100 |
| `Delete(t id)`, `DeleteGroup(s app) → t undo`, `DeleteAll() → t undo`, `Undo(t undo) → b` | see §7 |
| `Invoke(t id, s action) → b` | false if the agent knows that Plasma no longer has the notification; `InvokeAction` itself reports nothing |
| `MarkRead()` | |
| `Changed(a{sv})` | revision, unread count and the number of new messages per changed app; at most 4 a second |

Positions are (time, id), not row numbers. A new message cannot make a page repeat or skip rows.

## 6. The Center

- One `ListView`, one model: the group rows, and under the open group its messages. Group rows are paged like messages, at most 150 held.
- The next page is requested 20 rows before the edge. One request runs at a time; an answer for a group that has been closed since is dropped.
- When rows are removed or inserted above the visible area, the message being read stays in place to the pixel.
- The header of the open group stays pinned. When the user changes groups, the clicked header keeps its position.
- At the top, new messages appear at once and groups are reordered. Scrolled down, only the button changes. Clicking it loads the newest 100.
- Closing the panel frees all loaded rows. The next opening starts with every group collapsed.
- Buttons of a message appear only while Plasma can still run them: it is one of the newest 1,000 since `plasmashell` started and has not been closed. Otherwise a click focuses the app, as today.
- The number of days is set on the Center's own settings page.
- **Without the agent** the Center works as it does today, from Plasma's list. It changes the source only while the panel is closed.

## 7. Deleting

- One message: removed at once.
- A group or everything: the rows are hidden and "Undo" is offered for 5 s. After that they are deleted and closed in Plasma. If the agent stops within the 5 s, they are deleted at the next start. Messages that arrive in the meantime are not affected.
- The Dynamic Island keeps today's behaviour: dismissing one message there also dismisses it on the iPhone.
- What is removed on the iPhone stays in the KDE history.
- The iPhone reports deleted messages again at every connection. A keyed hash of app, time and text, without the text itself, is kept for 7 days so that they do not come back. The same hash recognises duplicates, because the iPhone numbers its notifications anew for every connection.

## 8. Tests and benchmark

TDD throughout. Every row is measured before and after, and **both READMEs get the results in the same push as the feature** (the owner's rule of 2026-12-23).

| Measurement, two screens, isolated session | Today | Target |
|---|---|---|
| `plasmashell` memory: 5,000 stored messages against 100, group opened and scrolled to its end | not possible, 1,000 at most | ≤ 5 MB difference |
| Message rows held while scrolling through 5,000 and back | all | ≤ 150 |
| Longest UI freeze while scrolling through 5,000 | not possible | ≤ 50 ms |
| First opening with 5,000 stored | 24 ms, no messages | ≤ 50 ms |
| Opening a group of 5,000 until its first page shows | not measured | ≤ 100 ms |
| 2,000 new messages in 60 s, panel closed / open: longest freeze | 133 / 226 ms | ≤ 100 ms |
| the same: messages in the history | 1,000 | 2,000 |
| Agent memory after 50,000 messages | — | ≤ 30 MB, no growth in the second half |
| Database after 50,000 messages of normal length | — | ≤ 10 MB |
| R5b: a call behind 2,000 waiting iPhone messages | 120 s (calculated from 60 ms each) | ≤ 0.5 s |
| R5b: popups for 35 messages of one app in a minute | 35 | ≤ 4 |

Further tests: the agent killed while scrolling; `plasmashell` restarted; clock set back; damaged database; full disk; two messages with the same time; a message replaced while its page is loaded; deleting while a page is on its way; 100 openings without memory growth.

## 9. Order

- **R5a, this document except points 9 and 10:** the `History` module and the paged Center, for every app. New iPhone messages are included, because today's Python service sends them as ordinary notifications. It touches no Island file and does not depend on R2 to R4.
- **R5b, with the rest of R5:** the phone service in Rust, the two switches, and points 9 and 10. It also uses the iPhone's own date as `createdAt`; today the date is fetched and thrown away.
- The Android side (does KDE Connect close a message on the phone, can its popups be merged) is checked with a connected phone at the start of R5b.

## 10. Risks

- Keeping the read message in place while rows above it are removed is the hardest part of the QML work, because cards have different heights. It is built and measured first. If `ListView` cannot do it, dropping rows waits until scrolling stops, and the limit of 150 may be exceeded by one page for that time.
- The watcher interface belongs to Plasma and is not a public standard. If it is missing, the module is not `Ready` and the Center works as today.
- Plasma still keeps its own 1,000 notifications in RAM. The suite cannot switch that off.
