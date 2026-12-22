# N1: Notification Center survives a burst · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.
>
> - Claude Sonnet 5.6 (high) writes the RED tests, then the code. Fallback: Gemini Helium xhigh.
> - Gemini Neon xhigh reviews this plan before Task 1, and the finished slice before acceptance.
> - Claude confirms every RED and GREEN with its own run, and commits after the owner's OK.

**Status:** done on 2026-12-22.

**Goal:** 200 notifications in 10 s, with the panel closed, open, or with a group expanded, never freeze Plasma for more than 100 ms, and the memory comes back.

**Architecture:** The view no longer binds to Plasma's notification model. While the panel is open, a small QML component reads the model at most every 100 ms and applies only the differences to its own `ListModel`, keyed by notification. A `ListView` shows that list and creates cards only for visible rows. While the panel is closed the list is empty and nothing is read.

**Tech Stack:** QML (Qt 6.10, Plasma 6.7), `qmltestrunner`, `tests/bench`.

**Spec:** [`../specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§6 burst, §7 budgets, §9 N1).

## Root cause (measured 2026-12-22)

- `NotificationManager.Notifications` with grouping re-sorts for every message and emits `layoutChanged` without a hint: 180 times for 200 messages, 40 rows each. A QML view treats that as a new model: it destroys and rebuilds every card.
- The `Repeater` in `NotificationCenterContent.qml` builds all cards, also in the hidden window of both screens. After 80 s each screen had made 4,600 cards for 40 rows and was still busy. Destroyed cards are freed only when Qt gets back to its event loop, so the memory grows by GBs and each card takes longer than the last.
- Reading 18 roles of all 40 rows takes 2 ms. The model is not the problem, the cards are.
- Cards only while the panel is open (trial) cures the closed case (36 ms), but not the open one: every message would still rebuild all visible cards.

## Global Constraints

- Branch `fix/notification-burst` from `main`. Only `plasmoids/notifications`, `tests/` and docs change. Nothing under `plasmoids/island`, `island-ai/` or `continuity/`.
- Hard rule (spec §3): features stay the same or better, no crash, no hidden regression, no memory leak. Look, texts, order of rows, group behaviour, actions, focus-app fallback, badge and keyboard stay as they are.
- Opening the panel still marks as read without expiring anything (existing comment in `onDrawerOpened`).
- No `delete` on objects that QML bindings or engine callbacks can reach (known V4 crash). No new processes or timers while the panel is closed.
- Agents never commit, push or run `rm -rf`, and never touch the owner's live session.

## Review Focus

1. **A message arrives between looking and clicking:** the click closes or opens the card that was clicked, not the row that moved into its place. Task 1, `test_actions_use_the_key`.
2. **The user reads an expanded card ("Details") while messages arrive:** the card stays expanded and stays the same object. Task 2, `test_card_survives_new_message`.
3. **The user has scrolled down when a message arrives:** the content under the pointer does not jump. At the top, the newest message is visible. Task 2, `test_scroll_position`.
4. **The last message of a burst:** it is always shown, even if it falls inside the 100 ms wait. Task 1, `test_last_change_is_applied`.
5. **200 messages of one app with its group expanded:** cards exist only for visible rows. Task 2, `test_only_visible_cards`, and Task 3, case `expanded`.

## File Structure

| File | Responsibility |
|---|---|
| `contents/ui/NotificationRows.qml` (new) | throttle, diff, own `ListModel`, details state |
| `contents/ui/NotificationsController.qml` | reads rows from Plasma's model, finds a row by key, acts on it |
| `contents/ui/NotificationCenterContent.qml` | `ListView` with header (title), cards, footer (widgets) |
| `contents/ui/NotificationCenterDrawer.qml`, `main.qml` | say whether the panel is open |
| `tests/qml/tst_NotificationRows.qml`, `tst_NotificationCenter.qml` (new), `stage.sh` | unit tests, also staging `notifications` |
| `tests/bench/test_burst.sh`, `burst.py`, `drivers/notifications.qml` (new), `session.sh` (`--driver` with `--widget suite`: the driver goes into the notifications widget) | the burst in a real two-screen Plasma |

## Contract

`NotificationRows.qml`, an `Item` with `visible: false`:

```qml
property bool active: false            // the panel is open
property int interval: 100             // at most one update per interval
property var read: function() { return []; }   // entries, newest state, in display order
readonly property ListModel rows       // what the view shows
function schedule()                    // the source changed; ignored while not active
function sync()                        // apply read() now
function setDetails(key, on)           // "Details" / "Show less"
```

- `active` turning true applies `sync()` at once. If it is true from the start, the first `sync()` runs in `Component.onCompleted`, when `read` is bound. Turning false stops the wait and empties `rows` and every key and details state kept beside it.
- The signals `beforeSync()` and `afterSync()` surround every change of the list, so the view can keep its place.
- `schedule()` starts the wait if none runs. It does not restart a running one, so a steady stream still updates every 100 ms, and a change during the wait is included at its end.
- `sync()` never clears and refills. It removes keys that are gone, then walks the new order with insert and move, and writes only roles whose value differs. One new message in front of 40 rows is one insert (plus moves for its own group). It compares with a plain JS copy of the last entries, not with `rows.get()`.
- Every entry is completed before it is inserted: a missing, `undefined` or `NaN` value becomes `""`, `0` or `false`, and `detailsExpanded` is there from the first insert, because a `ListModel` fixes its roles and types then.
- `setDetails()` changes the row at once.
- Roles of an entry, all of a fixed type: `key` s, `notificationId` i, `isGroup` b, `isInGroup` b, `groupExpanded` b, `groupCount` i, `appName` s, `summary` s, `body` s (already cleaned), `iconName` s, `timeMs` real (updated, else created, 0 if unknown), `createdMs` real, `critical` b, `closable` b, `hasDefaultAction` b, `actionsJson` s (`[{"name","label"}]`), `desktopEntry` s. `rows` adds `detailsExpanded` b, kept while the key exists.
- `key`: `"n:" + id` for a notification, `"g:" + (desktopEntry || applicationName) + "|" + originName` for a group: that is how Plasma groups, and the group row takes the id of its newest message. A key that occurs twice in one read gets `"#2"`, `"#3"`; `rowForKey()` uses the same function, so it finds them.
- A group row has empty `summary`, `body` and `actionsJson` `"[]"` and no default action, as today.

`NotificationsController.qml`:

```qml
signal rowsChanged()                              // any structural or data signal of notifModel
function readRows(): var                          // the entries above
function rowForKey(key): int                      // current row or -1
function closeRow(key)
function invokeAction(key, actionId, sourceWindow): bool   // as today, false for a group or unknown key
function toggleGroup(key)                         // setData(IsGroupExpandedRole)
```

After opening or closing a group the view calls `sync()` at once instead of waiting. Plasma removes a closed row about 60 ms after `close()`, so closing and Clear All follow through `rowsChanged()`. `clearAll()` loses its limit of 200 rows: one pass from the last row to the first is enough.

`readRows()` fills in what the card fills in today: the icon falls back to the application's icon, then to the bell, and an empty application name to "Notification". It also adds the `"#2"` to repeated keys.

**Intended difference:** `critical` is true for `CriticalUrgency` only. Today's card compares with 2, but Plasma's values are 1, 2 and 4, so normal messages have the red bar and critical ones do not.

`NotificationCenterContent.qml` gets `property bool panelOpen: false`. The drawer passes `drawerWin.visible`, the fallback view `root.expanded || !root.inPanel`. The content itself stops its clock while closed (an inner property with a `Binding`), so the test covers the real code. A card keeps the property `isGroupRow`; the bench counts cards by it.

---

### Task 1: Rows without rebuilds

**Files:** create `NotificationRows.qml`, `tests/qml/tst_NotificationRows.qml`; modify `NotificationsController.qml`, `tests/qml/stage.sh` (add `notifications`).

- [x] **Step 1: RED.** `tst_NotificationRows.qml` with a JS array as the source and `SignalSpy`/counters on `rows`:
  - `test_closed_does_nothing`: inactive, 200 × `schedule()`, wait 300 ms → `read` called 0 times, `rows.count` 0.
  - `test_open_shows_at_once`: `active = true` → `rows` equals the source in the same call.
  - `test_burst_is_throttled`: 200 changes with `schedule()` over 1 s → `read` called at least twice and at most `ceil(elapsed / interval) + 1` times.
  - `test_last_change_is_applied`: change during the wait → shown at most 150 ms later without another `schedule()`.
  - `test_insert_is_one_insert`: 40 rows, one new in front → 1 `rowsInserted` of 1 row, 0 removed, 0 resets.
  - `test_reorder`, `test_remove_middle`, `test_replace_text` (same id, new text → only `dataChanged`), `test_everything_replaced`: `rows` equals the source; compare with a plain model over 300 random steps (fixed seed): `test_random_steps`.
  - `test_group_key_is_stable`: the group's id changes with its newest message → no remove, no insert.
  - `test_active_from_the_start` (rows are there after creation), `test_incomplete_entry` (missing, `undefined`, `NaN` → defaults, a second sync changes nothing, no warning), `test_close_forgets_details`.
  - `test_duplicate_keys` (also through `rowForKey`), `test_details_survive` (reorder, new text), `test_details_end_with_the_row`, `test_close_empties`.
  - `test_actions_use_the_key`: controller functions against the row that has the key now, `-1`/`false` for an unknown key.
- [x] **Step 2:** run on Basic and Fusion. Expected: every test fails because the type or function is missing, no crash.
- [x] **Step 3:** implement. Convert dates and arrays in `readRows()`, once per read.
- [x] **Step 4:** run again. Expected: all pass, no `QWARN`.

### Task 2: Cards only for visible rows

**Files:** create `tests/qml/tst_NotificationCenter.qml` (real `NotificationCenterContent` 348 × 700, fake `notifCtrl`); modify `NotificationCenterContent.qml`, `NotificationCenterDrawer.qml`, `main.qml`.

- [x] **Step 1: RED:**
  - `test_closed_has_no_cards`: 200 rows, `panelOpen: false` → 0 cards.
  - `test_only_visible_cards`: 200 rows, open → at least 3 and at most 25 cards; every row can be reached by scrolling; the last row is followed by the widgets.
  - `test_card_survives_new_message`: "Details" open on a card, new message arrives → same object, still expanded.
  - `test_scroll_position`: at the top the new card is visible under the title; scrolled down, the first visible card keeps its place on screen (± 1 px) for an insert above it, also inside an expanded group, a removal and a move above it. If that card itself is gone, the next one that is left takes its place, as today, so the next "×" is under the pointer.
  - `test_time_stops_while_closed`: `nowDate` ticks reach the content only while open, and the current time is there at once on opening.
  - `test_header_and_empty_state`: title, count and "Clear All" with rows; the empty card without; Focus text. After "Clear All" the empty card never shows together with cards: both come from the list.
  - `test_buttons`: close, group header, default action, named action, focus-app fallback and iPhone "Details" call the same controller function as before with the key of their card; opening actions close the panel.
- [x] **Step 2:** run. Expected: fails on behaviour, not on loading.
- [x] **Step 3:** implement. `ListView`, `spacing: 10`, title in `header`, widgets in `footer`, the empty card as the only row of an empty list (key `"empty"`, its own `NotificationEmptyCard.qml`): a `ListView` without rows goes to its beginning at every layout, `boundsBehavior: Flickable.StopAtBounds`, `cacheBuffer: 160`, no `reuseItems`, no add/move transitions (there are none today). `ListView.spacing` does not apply between header, cards and footer, and `Layout.leftMargin` does nothing in a delegate: give header and footer their own gap (10 px, above the widgets 12 px as today) and indent grouped cards through a wrapper item. The place on screen: in `beforeSync` note whether the list is at its beginning, or else the key and position of the first visible card; in `afterSync` go to the beginning (`originY`) or put that card back. Room for the scroll bar is kept only while the list can scroll, as today. `Binding { when: panelOpen; restoreMode: Binding.RestoreNone }` for the inner clock.
- [x] **Step 4:** run. Expected: all pass, no `QWARN`, no binding or polish loop.

### Task 3: The burst in a real Plasma

**Files:** create `tests/bench/test_burst.sh`, `tests/bench/burst.py`, `tests/bench/drivers/notifications.qml`.

- [x] **Step 1: RED.** Two screens, widget `notifications`, 200 messages of 20 apps in 10 s (`expanded`: of one app). `burst.py` samples the UI thread's `schedstat` every 5 ms and reads `Private_Dirty + Swap`. Cases: `closed`; `open` (panel opened first); `expanded` (two messages first, so that a group exists; open, expand it, check that it is expanded, then the burst); `open-after` (burst while closed, then open: the opening counts too); `twice` (`open`, twice in a row).
  `burst.py` is embedded in the run script, because the bench hides `$HOME` and `/tmp`; sessions get `--timeout 240`. It adds the running and the waiting time of `schedstat` (fields 1 and 2), so a freeze under load is seen.
  Before the first number: 10 messages, open, close, "Clear All" (warm-up). At the end: read badge and row count, "Clear All" with the panel open, close, wait, measure memory.
  A case passes when: longest block ≤ 100 ms; 20 s after the burst the UI thread uses ≤ 5 %; memory 20 s after closing ≤ +60 MB against after the warm-up (`twice`: the second burst adds ≤ 10 MB); `closed` shows the badge before opening; `open`, `expanded` and `twice` prove at the end that the panel was visible all the time, that the model has ≥ 40 rows (`expanded`: ≥ 200, still expanded) and that 3 to 30 cards exist; "Clear All" leaves 0 rows; `plasmashell` is the same process, and its log has no new QML error after the driver is ready (the driver's own lines do not count).
- [x] **Step 2:** run against `main`. Expected: every case fails on the freeze.
- [x] **Step 3:** run against this branch. Expected: all pass. At most 2 sessions at once, a case that misses only a limit is repeated alone before it counts.

### Task 4: Acceptance (Claude)

- [x] All QML files on Basic and Fusion, `check_command_names.sh`, `test_overlay_screen.sh notifications-*`, `test_agent.sh`.
- [x] Suite with all widgets: burst with the panel closed and open, compared with `main` and stock Plasma.
- [x] Screenshots of the panel before and after (empty, 3 messages, 40 rows, group expanded, "Details").
- [x] Neon review, `CHANGELOG.md`, spec §9 status, report to the owner, then ask about commit, merge and install.

## Not in this slice

- The unread count reads the active popups once per pass of the event loop. It is part of the 429 ms the UI thread needs for the whole burst with cards off, so it stays.
- The Island's own phone list (R5) and the phone's Bluetooth pairing.
