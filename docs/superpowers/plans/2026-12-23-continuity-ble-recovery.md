# Phone service recovers by itself · Plan

**Goal:** after a failed pairing, a lost iPhone or Bluetooth switched off and on, `macos-continuity` works again without a restart.

**Files:** `continuity/ancs_client.py`, new `continuity/tests/test_ancs_recovery.py`, `CHANGELOG.md`. Nothing else. No new dependencies.

**Status:** done on 2026-12-23. On the owner's machine, Bluetooth off for 13 s and on again: advertising at once, iPhone attached after about 5 s. Not tried: suspend, reboot, a failed pairing with the real iPhone, calls.

## What was seen on 2026-12-23

1. The iPhone connected over Bluetooth LE and was not paired. `StartNotify` makes BlueZ start the pairing. The iPhone disconnected 30 s later, and BlueZ never answered the call. `_start_notify` waits without a limit while `_rescan_lock` is held, so every later rescan and the keepalive loop hang until the service is restarted. The next connection did pair, but no notifications came until the restart.
2. Bluetooth was switched off and on. BlueZ still reported `ActiveInstances` 1, the adapter advertised nothing (`btmgmt advinfo`: 0 instances), and the service trusts `ActiveInstances`. Registering again (unregister, then register) repaired it.
3. While Bluetooth is off, the service logged "Could not register BLE ANCS advertisement" every 10 s (8,160 lines).

## Contract

- **No D-Bus call waits forever.** Pairing takes as long as the person needs (BlueZ gives up after 30 s), so `StartNotify` gets 45 s. Every other call (introspect, `WriteValue`, `ReadValue`, register and unregister, property reads, managed objects) gets 10 s. Constants at module level so that tests can shorten them.
- **`StartNotify` ends at once when its device is gone:** `Connected` false, or the device or characteristic removed. A rescan follows, so a device that connected in the meantime is attached without waiting for the 45 s.
- The signal handler never waits; changes that arrive during a subscription are not lost: after it ends, the client looks at the current state again.
- `WriteValue` without an answer frees `_attr_lock`: the next notification is fetched normally.
- **Bluetooth on again** (`Adapter1.Powered` true, or the adapter object added again): the advertisement is unregistered and registered, whatever `ActiveInstances` says, unless the user switched advertising off. Exactly one renewal per switch-on.
- **bluetoothd restarts** while the system bus stays up: everything learnt is dropped, read again, and the advertisement registered anew.
- A registration that fails is repeated by the keepalive, not by every signal, and the same error is logged once.
- **Bluetooth off:** no registration attempts, no repeated log lines (one INFO line per change), `bleAdvertising` false, `lastError` "Bluetooth is off". After switching on the error goes away.
- A late answer to a call that was given up must not raise or log an "exception was never retrieved" message.
- `stop()` finishes within 2 s also while a call is unanswered.
- Unchanged: status fields, notification text, order of subscribing (Data Source before Notification Source), "already notifying" counts as success, "in progress" is retried, no polling added, log texts that exist today.

## Tests

`test_ancs_recovery.py`: a fake BlueZ (dbus_next service, name `org.bluez`) on a private `dbus-daemon`, reached through `DBUS_SYSTEM_BUS_ADDRESS`; skipped with a clear reason when `dbus-daemon` is missing; the real system bus is never touched. The fake can leave a call unanswered, disconnect, remove and add devices, keep a stale `ActiveInstances`, and switch `Powered`.

1. `StartNotify` unanswered, the iPhone disconnects, connects again (same path, and once under a new path): ready within 2 s, limit left at 45 s.
2. `StartNotify` unanswered and still connected: given up after the limit, tried again, then ready.
3. `WriteValue` unanswered: the next notification still arrives.
4. `Powered` off and on with stale `ActiveInstances`: exactly one unregister and one new register.
5. The adapter object removed and added: registered again.
6. Off for several keepalive rounds: no register call, no warning, the status says so; on: status clean.
7. Advertising switched off by the user, then Bluetooth off and on: stays off.
8. `stop()` while a call is unanswered: under 2 s, no pending tasks, no "never retrieved" output.
9. Normal path: connect, both subscriptions in order, a notification arrives, disconnect, connect: ready again.
10. 200 failed connections in a row: number of asyncio tasks and of open calls held by the client does not grow.
