# Notification history: paged Notification Center with bounded memory

**Status:** approved by the owner on 2026-12-23. R5a is implemented and benchmarked (2026-12-24); it is not installed on the owner's machine yet.
**Part of:** `2026-12-21-suite-performance-design.md`, phase R5, split into R5a (this document) and R5b (§9).

## 1. Goal

The Notification Center reads its messages page by page from disk. Memory stays flat, however many messages arrive or are stored. Links in a message open with one click (§11).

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
| The user dismisses it | only the signal, reason 2; `CloseNotification` is **not** called |
| The user runs one of its actions | both, reason 3 |
| Plasma holds 1,000 | it drops the oldest 500 without telling anyone |
| App name | already resolved by Plasma (`Dolphin` for a message that has only `desktop-entry`); the app's icon is not passed on |
| Sent before registering | not delivered later |
| `InvokeAction` after the popup expired | works |

So the agent registers as soon as the name has an owner, and again whenever the owner changes. It does this on a bus connection of its own, where calls and signals arrive in one order, and believes only the owner of the name. It needs no QML and no bus monitoring.

**What arrives while the agent does not listen is filled in** (owner's decision, 2026-12-23): after a restart of the agent, after switching the history off and on, after a full disk. Each time the history becomes usable, the Center compares what Plasma still holds with the history and hands over what is missing. This runs in the background, at most 50 messages per step, newest first; the next step starts only when the agent has stored the last one. No step may block the UI thread for more than 8 ms. Not filled in: transient messages, those older than the days kept, those with a time more than a minute ahead of the clock, and those that were closed or cleared. For the last ones the agent remembers for a minute, in memory, the numbers of what was closed or what it has deleted itself, because each Center fills in on its own and knows only its own deletions. What Plasma itself no longer has stays missing.

**Rules for storing:**

- A replaced notification updates its row and gets the time of the update, as today.
- Closed by the app or dismissed by the user: the row is removed, as today. Expired: it stays. Closing a merged popup (R5b) removes nothing.
- `transient` notifications and apps with "Show in history" switched off in Plasma's own notification settings are not stored. The suite adds no second list of excluded apps.
- Images are not stored; the Center shows only icons today.
- Title and app name are cut at 512 characters, the text at 4,096; a cut text ends in `…`. The text keeps its markup in the store, and the Center removes it, as today.
- The agent marks its own popups with a hint, so a phone message is not stored twice.

## 4. Storage

- `~/.local/share/macos-plasma-suite/history/history.db`, directory 0700, files 0600. `rusqlite` with bundled SQLite, one thread of its own, WAL, 2 MB cache.
- Writes are collected for at most 100 ms and saved in one transaction.
- The number of days is also kept in the file `retention` beside the database, so that it survives a damaged database. If the two differ, the database counts.
- Ids of heard messages count up from 2^52, those of messages filled in later count down from there: within one millisecond the list is then still in the right order. JavaScript holds such numbers exactly.
- Old rows go when a row is added and by a timer that looks once an hour, so that clock changes and sleep do not matter. `secure_delete` overwrites them. A few seconds after a deletion the WAL is truncated and the file shrinks. Copies made by the file system (Btrfs, snapshots, SSD) are outside our control; the README says so.
- A damaged file is moved to `history.db.broken` (one copy, deleted after 7 days) and a new one is started. If writing fails, for example on a full disk, the module reports `Ready = false` and the Center falls back (§6).
- Measured with text rows: 5,000 take 1 MB, 100,000 take 20 MB; a page of 100 takes less than 0.2 ms in both.

## 5. D-Bus contract

Object `/org/macosglass/Agent/History`, interface `org.macosglass.Agent.History1`.

| Member | Meaning |
|---|---|
| `Ready b`, `LastError s` | `Ready`: the store can be written and Plasma has accepted the agent as a listener. It turns false when writing fails, and true again when it works |
| `RetentionDays u`, `SetRetentionDays(u)` | 0 to 30, default 7; 0 switches the history off and empties it, and the Center shows Plasma's list again. Stored in the database |
| `Messages u` | number of stored messages, for the header and the tooltip |
| `ListGroups(u limit) → s` | the groups with the newest messages: app key, name, count, newest message; also the number of all groups and messages; `limit` at most 500 |
| `ListMessages(s app, t time_ms, t id, b newer, b inclusive, u limit) → s` | messages after or before a position, newest first; `limit` at most 150 |
| `CountNewer(t time_ms, t id) → u` | messages of all apps, for the button "↑ N new" |
| `Delete(t id)`, `DeleteGroup(s app) → t`, `DeleteAll() → t`, `Undo(t token) → b` | see §7 |
| `Missing(s held) → s` | which of at most 50 `[number, time_ms]` pairs of Plasma's messages the history lacks |
| `Add(s messages) → u` | stores at most 50 of them and tells how many; only the owner of `org.freedesktop.Notifications` may call it (§3) |
| `Changed(u messages)` | something was added, changed or removed; at most 4 a second |

Replies are JSON text, like `State` of the Services module.

The agent only listens to Plasma. The unread badge, the buttons of a message and closing it stay with Plasma's own model in the Center, exactly as today: only that way does the app get the token that lets it come to the front on Wayland. A row carries Plasma's number of the message for this; the agent clears these numbers when `plasmashell` restarts, because Plasma then starts again at 1.

Positions are (time, id), not row numbers. A new message cannot make a page repeat or skip rows.

## 6. The Center

- One `ListView`, one model: the group rows, and under the open group its messages. Groups are loaded 50 at a time, up to 500.
- The next page is requested 20 rows before the edge. One request runs at a time; an answer for a group that has been closed since is dropped.
- When rows are removed or inserted above the visible area, the message being read stays in place to the pixel.
- The scroll bar shows the place among the loaded rows, not among all 5,000.
- The header of the open group stays pinned. When the user changes groups, the clicked header keeps its position.
- At the top, new messages appear at once and groups are reordered. Scrolled down, only the button changes. It counts the new messages of all apps since the list was last at the top. Clicking it leads to the very top and loads the newest 100 of the open group.
- Closing the panel frees all loaded rows. The next opening starts with every group collapsed.
- Buttons of a message appear only while Plasma can still run them: its number is still in Plasma's model, for the same app. This is checked again at the click. Otherwise a click focuses the app, as today.
- The number of days is set on the Center's own settings page and takes effect with "Apply".
- **Without the agent** the Center works as it does today, from Plasma's list. It changes the source only while the panel is closed; if the very first page of an opening does not come, it shows Plasma's list at once.

## 7. Deleting

- One message: removed at once.
- A group or everything: the rows are hidden and "Undo" is offered for 5 s. After that they are deleted, and the Center closes those that Plasma still has. If the agent stops within the 5 s, they are deleted at the next start. Messages that arrive or are replaced in the meantime are not affected. Plasma's copies are closed in small steps, so that the desktop does not stall.
- The Dynamic Island keeps today's behaviour: dismissing one message there also dismisses it on the iPhone.
- What is removed on the iPhone stays in the KDE history.
- The iPhone reports deleted messages again at every connection. A keyed hash of app, time and text, without the text itself, is kept for 7 days so that they do not come back. The same hash recognises duplicates, because the iPhone numbers its notifications anew for every connection.

## 8. Tests and benchmark

TDD throughout. Every row is measured before and after, and **both READMEs get the results in the same push as the feature** (the owner's rule of 2026-12-23).

| Measurement, two screens, isolated session | Today | Target |
|---|---|---|
| `plasmashell` memory: 5,000 stored messages against 100, group opened and scrolled to its end | not possible, 1,000 at most | ≤ 5 MB difference, median of many sessions |
| `plasmashell` memory: scrolling through all 5,000 a second time | not possible | ≤ 1 MB more |
| Message rows held while scrolling through 5,000 and back | all | ≤ 150 |
| Longest UI freeze while scrolling through 5,000 | not possible | ≤ 50 ms |
| First opening with 5,000 stored | 24 ms, no messages | ≤ 50 ms |
| Opening a group of 5,000 until its first page shows | not measured | ≤ 100 ms |
| 2,000 new messages in 60 s, panel closed / open: longest freeze | 133 / 226 ms | ≤ 100 ms |
| the same: messages in the history | 1,000 | 2,000 |
| "Clear All" with 1,000 messages in Plasma, panel closed / open before: longest freeze | 173 / 205 ms | ≤ 100 ms |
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

- Keeping the read message in place while rows above it are removed was the hardest part. Tried on 2026-12-23 with the real cards and 5,000 messages of different heights: 195 page changes, 0 px of movement, 3 ms each (7 ms at most), a running flick goes on.
- The watcher interface belongs to Plasma and is not a public standard. If it is missing, the module is not `Ready` and the Center works as today.
- Plasma still keeps 500 to 1,000 notifications of its own in RAM. The suite cannot switch that off.

## 11. Opening what a message is about (owner's wish, 2026-12-23)

The iPhone sends only the app, title, subtitle, text, date and the labels of its two actions. There is no address of the conversation or article, so KDE cannot open exactly that place.

- **"Open link · example.com":** when the text of a message contains `http` or `https` addresses, its card gets one button for each different address, at most three. This holds for every app, not only for the iPhone.
- **"Open Messenger":** iPhone messages of known apps get a button for the app's web version. It appears when the card is unfolded ("Details"), so that a long list does not grow. The user has to be signed in there and picks the conversation.
- Nothing is opened without a click. The button names the real host, in ASCII (`xn--…`) for international names; of a long host the end stays visible, because that is the part that counts. No button for an address with a user name (`https://bank.com@evil.example`), without a host, of another scheme, or cut off at the end of the text.
- Banks and unknown apps get no web button.
- The iPhone's text is cut at 512 bytes today. R5b asks for 2,048.

| App | Web version |
|---|---|
| Messenger, Facebook | `https://www.facebook.com/messages/`, `https://www.facebook.com/` (Messenger.com was shut down in April 2026) |
| Zalo, WhatsApp, Telegram | `https://chat.zalo.me/`, `https://web.whatsapp.com/`, `https://web.telegram.org/` |
| Gmail, Instagram, X | `https://mail.google.com/`, `https://www.instagram.com/direct/inbox/`, `https://x.com/notifications` |
| Discord, Slack | `https://discord.com/channels/@me`, `https://app.slack.com/client` |
