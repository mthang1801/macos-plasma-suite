# Suite performance, multi-screen and phone-sync overhaul · Design

**Status:** decisions agreed with the owner on 2026-12-21 (grill session), revised on 2026-12-22. On the evening of 2026-12-22 the owner put the **Rust refactor first** and changed the roles; §9 has the new order, §13 the reasons. Work outside `plasmoids/island` and `island-ai/` starts now. Everything that edits Island files waits until Island AI is finished.
**Plans:** first slice R1 in [`../plans/2026-12-22-suite-rust-agent-r1.md`](../plans/2026-12-22-suite-rust-agent-r1.md). The earlier P0 + P1 plan ([`../plans/2026-12-21-suite-perf-p0-p1.md`](../plans/2026-12-21-suite-perf-p0-p1.md)) stays as the reference for the parts §9 still uses. Every later phase gets its own plan when it starts.

## 1. Problems reported by the owner

1. **Wrong screen.** With two screens, the first time the Island on the primary screen is opened, the popup appears on the secondary screen and is offset. After closing and reopening, it is correct.
2. **Long-uptime lag.** After the machine has run a long time, the top bar, panels and the Island stutter and sometimes freeze for a long time.
3. **Phone sync.** There are no settings to switch off phone notifications or phone calls/video calls on KDE. When the phone has many pending messages, the first sync makes the UI stutter.
4. **Whole-suite review.** The owner asked for a review of the whole project for optimisation, UI/UX and memory leaks, not only of the three problems above.

## 2. What the review found (2026-12-21, owner's machine)

- **Screens:** `HDMI-A-1` at `0,0` 1920×1080, scale 1, priority 2. `eDP-1` at `0,1080` 2458×1536 logical, scale 1.25, priority 1 (primary). The screens are stacked vertically and have different scales. KWin `activeOutputName` answers over D-Bus.
- **Two of everything:** each screen's top bar hosts its own Island, Control Center, Notifications and Visual Intelligence instance. Each Island has its own `IslandMorphWindow` (LayerShell, `wantsToBeOnActiveScreen: false`). Every poller, banner and animation runs twice.
- **Screen choice:** `resolvePanelScreen()` (`plasmoids/island/contents/ui/main.qml:70`) uses the panel window's screen, then the containment geometry, then `screens[0]`. `openFromAnchor()` sets `morphWin.screen` before the first show.
- **Wrong screen, root cause proven (2026-12-22)** on two virtual outputs with the owner's layout:
  - The code picks the right screen. The popup window has no position yet, so it sits at `0,0`. When the window is created on its first show, its screen changes to the one that contains `0,0`, within the same call (`Virtual-0` before `visible = true`, `Virtual-1` after). The second open is right because the window already exists.
  - Swapping the two outputs moves the fault to the other screen, so it follows the position and not the screen's identity or order.
  - Setting `morphWin.x`/`y` to the target screen's `virtualX`/`virtualY` before the show makes the first open correct.
  - The panel-window branch of `resolvePanelScreen()` is dead code: a `PanelView` has no `screen` property in QML. Every open used the containment geometry.
- **`plasmashell`:** 833 MB RSS after 2 h 13 min, about 12 % of one core averaged over its lifetime. The QML error spam in the journal is negligible.
- **Long-uptime lag, root cause proven and fixed (hotfix `698739a`, 2026-12-22):**
  - Every poll used a new command string. Plasma's shared "executable" engine keeps a permanent entry for each string in every `DataSource`, so each result cost more UI-thread time the longer the shell ran.
  - Measured live: 40–60 ms stalls after 25 min, 141 ms after 50 min. With the hotfix there was no stall ≥ 20 ms after 26 min.
  - On the two-screen bench, UI-thread time over 20 s fell from 14.2 s to 2.5 s.
  - Whether it also removes the memory growth (about +800 MB in 9.5 h) is **not yet proven**. P0 measures it.
- **Idle cost that remains after the hotfix** (live, 20 s samples): 14 % of a core in Python probes, and 4–13 % in rendering while music plays. Only two render threads are busy, one per screen, which points to the media visualizer running on both screens. P0 confirms this per widget.
- **Python pollers:**
  - `privacy_probe.py` runs every 4 s.
  - `system_services_probe.py` runs every 5 s.
  - Each run spawns `python3`, runs `pw-dump` (213 KB of JSON) and walks the fds of about 724 processes.
  - One run costs 60–100 ms of CPU and 16–31 MB peak RSS.
  - There are two instances. Together they cost about 7 % of a core in the first review, and 14 % measured live after the hotfix.
  - Two `appmenu_bridge.py hold-view` processes stay resident (about 23 MB each).
- **Continuity:**
  - The daemon (`continuity/`, Python, aiohttp) already caps the list at 12 notifications and fetches at most 10 pre-existing notifications.
  - The real cost is elsewhere: every change bumps `rev`, and **each Island instance** long-polls `/local/events` and receives the **whole snapshot**, which includes the clipboard history.
  - Each instance then re-parses it and reassigns `notifications`, which rebuilds the views.
  - A connect burst therefore produces one full snapshot per notification, per screen.
  - Banners are shown on both screens.
- **Notification Center (`plasmoids/notifications`)** is where a first sync hurts most:
  - KDE Connect posts each pending phone message as a Plasma notification, and `NotificationCenterContent.qml` shows Plasma's notification model through a `Repeater`. Every row has a card at once, on both screens, also while the panel is closed. Collapsed groups show one row per app (`groupLimit: 1`); many apps or an expanded group mean many cards.
  - A second, ungrouped model in `NotificationsController.qml` counts unread popups. `recount()` walks all of them after every change, so a burst of N messages costs about N² steps, per screen.
  - `clockTickTimer` in `main.qml` runs every second all the time and updates the time text of every card. The clock in the panel needs the tick, the hidden cards do not.
- **Phone notifications reach KDE by three paths, not one:**
  1. the continuity daemon to the Island
  2. KDE Connect's own `kdeconnect_notifications` and `kdeconnect_telephony` plugins, straight to Plasma's notifications
  3. the ANCS client, which calls `notify-send` for each new iPhone notification (`forwardDesktopNotifications`, default on)
- **Animations:** the media visualizer and the blinking call/privacy dots are guarded by `visible`/`morphedAway`. They still run on both screens while music plays, so KWin re-blurs two surfaces every frame.
- **Liquid Glass:**
  - The frosted look is drawn by KWin on the GPU (Radeon 880M/890M). It uses the stock `blur` effect with `BlurStrength=14`, `NoiseStrength=6` and `Saturation=177`, plus `blurplus` with `BlurDecorations=true` and `BlurMenus=true`.
  - The plasmoids only add a translucent QML tint (`shared/PanelGlassBackdrop.qml`, `GlassSurface.qml`). They use no QML shader and no `MultiEffect`.
  - `suite_glass_sync.py` only pushes the settings, through `qdbus … evaluateScript`.
  - The GPU load can be read without root from `/sys/class/drm/card1/device/gpu_busy_percent`.

## 3. Decisions

| # | Decision |
|---|---|
| D1 | **Measure first (P0)**, then fix. The measurements are the acceptance yardstick. |
| D2 | **Rewrite all Python in Rust:** (A) the `continuity/` daemon and (B) every plasmoid helper in `plasmoids/*/contents/code/*.py`. **(C) `island-ai/` stays in Go for now. This is deferred, not dropped (see §11).** |
| D3 | **One resident Rust daemon** (`macosglass-agent`, a systemd user service, `tokio` + `zbus`). It exposes D-Bus and is driven by events, not polling. QML talks to it through Plasma's `org.kde.plasma.workspace.dbus` module (`SessionBus.asyncCall`, `DBusPropertyMap`, `SignalWatcher`, `DBusServiceWatcher`). No custom QML plugin, no per-poll process spawns, no HTTP long-poll to QML. The LAN HTTP endpoints for the iPhone (clipboard and setup) live inside the daemon (`axum`). |
| D4 | **Phone sync switches live in the daemon and are shared by both screens.** They are stored in the daemon config and exposed as D-Bus properties `NotificationSync` and `CallSync`. The Island settings page ("Live Activity" section) reads and writes them over D-Bus, and a change on one screen updates the other at once. **Off means nothing reaches KDE by any of the three paths of §2;** §6 defines each combination and is the authority. The daemon unsubscribes from a source and frees its data only when no active switch needs that source. Where a path bypasses the daemon it also stops `notify-send` forwarding and switches KDE Connect's own plugins off per paired device (`setPluginEnabled`). It records what it switched off and restores only that, so a plugin the owner disabled by hand stays disabled. Default: both on. |
| D5 | **Calls:** a call Live Activity for voice and video showing name, number and app. Accept, Decline and Mute ringer act **on the phone**. Messaging-app video calls are detected from notifications with Answer/Decline-style actions plus a known-app list. A missed call becomes a normal notification. Audio on the PC (Bluetooth HFP) is backlog. |
| D6 | **Multi-screen:** (1) the popup opens on the screen whose pill was clicked, at the pill. (2) Automatic banners and Live Activities show on **one** screen only, the active output (KWin `activeOutputName`), falling back to the primary screen. The other screen shows only a small dot on its pill. (3) Both instances read one shared state from the daemon. (4) Continuous animations run only on the screen showing the banner/activity; the other screen is static. |
| D7 | **Budgets:** see §7. |
| D8 | **Phase order (changed 2026-12-22):** the Rust refactor comes first, R1 → R8 (§9). The screen bugs are fixed already. Phases that edit Island files come after Island AI. |
| D9 | **Safety mechanism:** characterization tests before each rewrite. The applet uses a Rust module when it is on the bus and `Ready`, else the Python helper it uses today, so stopping the service is the rollback. Python is removed only in R8. Leak and crash gates: §8. |
| D10 | **Liquid Glass smoothness is a GPU/compositor matter, not a language matter.** Rust does not go into the render path. A Rust KWin effect would need FFI to KWin's unstable C++ effect API and a rebuild on every Plasma update, and a crash there kills the whole session. Instead: (1) P2 first measures what glass costs (GPU busy, `kwin_wayland` CPU, the owner's smoothness rating) across a blur matrix on the real machine. (2) P2 tunes it from those numbers without losing the glass look: the default blur strength, a fixed blur region during the morph instead of one per frame, no blur work for surfaces that are hidden or off the active screen, and the `blurplus` scope. (3) Settings sync moves into the Rust daemon's `theme` module (R3), so there is no `qdbus` spawn. (4) Real macOS-26-style refraction (lens edges, specular) needs a **KWin effect in C++**. It is a separate backlog project with its own crash gates (§11). |
| D11 | **UI/UX is its own phase (P2U).** An audit without code changes runs during P0. The owner picks from the ranked list, and only the picked items are built. |
| D12 | **Test bench:** a private two-output KWin session (`kwin_wayland --virtual --output-count 2`) running the real `plasmashell` and the six widgets from the real installer. It reproduces both reported bugs and needs no VM. The host file system is read-only inside it, and the real home, runtime directory, system bus and network are hidden. KVM stays only for the existing Island AI leak harness. |
| Hard rule | Features stay the same or get better. No crash, no hidden regression and **no memory leak**. |

## 4. Architecture (target, after R6)

```
plasmashell (2 screens × applets, pure QML/JS)
   │  org.kde.plasma.workspace.dbus: DBusPropertyMap / SignalWatcher / asyncCall
   ▼
macosglass-agent (Rust, systemd --user, one process)
   ├─ supervisor: one tokio task per module, restart with backoff, panics contained
   ├─ privacy      one resident `pw-dump --monitor` (§12); inotify on /dev/video* for apps that open the camera without PipeWire, then one /proc scan
   ├─ services     same event source, the Control Center view
   ├─ audio        `Audio1`: `pw-dump` events trigger, `wpctl`/`pactl` give the values; actions answer with the new state
   ├─ media        MPRIS (zbus) incl. xesam:url
   ├─ continuity   KDE Connect (zbus signals), iPhone ANCS (bluer), clipboard, QR, LAN HTTP (axum)
   ├─ activeoutput KWin script → SetActiveOutput (event-driven active screen for D6)
   ├─ appmenu      `Menu1`: asks applications for their menus, holds `org.kde.kappmenuview` while a Top Bar wants it. Recent files, desktop actions: `menu …`
   ├─ dock         `Dock1`: trash count (inotify). App list, launch, folders: one-shot subcommands of the same program (`apps …`, `dock …`)
   ├─ widgets      not resident, one-shot subcommands: `weather` (cached), `devices`, `zones`
   ├─ theme        not resident, one-shot subcommands: `theme …`, `glass …`. `Tools1` says where the program is
   └─ vi           OCR/QR for Visual Intelligence (one-shot method)
```

**Draft D-Bus contract** (R1 finalises the common part and the Services module, each later plan its own module; Neon reviews it before any code):

- Bus name `org.macosglass.Agent`. One object per module, at `/org/macosglass/Agent/<Module>` with interface `org.macosglass.Agent.<Module>1`.
- Every interface has the properties `Ready b` and `LastError s`.
- Continuity interface:
  - Properties: `NotificationSync b` (rw), `CallSync b` (rw), `UnreadCount u`, `Revision t`, `Call a{sv}`, `Devices aa{sv}`.
  - Methods: `ListNotifications(t cursor, u limit) → (aa{sv} items, t next_cursor)`, `Dismiss(t uid)`, `Reply(t uid, s text)`, `CallAction(t call_id, s action)`, `ClearNotifications()`.
  - `Call` carries `id`, a number that is never reused, and `actions`, the list of what this phone really supports for this call (Android offers only `mute` today). `CallAction` with an ended or replaced `call_id`, or an action that is not in the list, returns an error and does nothing.
  - Signals: `NotificationAdded(a{sv})`, `NotificationRemoved(t uid)`, `Banner(a{sv})`.
  - QML loads the first page and then applies deltas. It never receives a full snapshot after start-up. Older items load on scroll.
- The history of the Notification Center is a module of its own, `History1` (`2026-12-23-notification-history-design.md`, §5). `ListNotifications` serves only the Island.
- Bounded everything: notification store cap (≥ the current 12, final value set in R5), bounded channels, and burst coalescing (≤ 1 `Banner` per 250 ms, the rest only update the counter).
- QML calls use the three-argument `SessionBus.asyncCall(message, resolve, reject)`. The one-argument form returns a `DBusPendingReply` object that the caller must destroy.
- The daemon is optional at runtime. Each applet watches the bus name (`DBusServiceWatcher`) and degrades to "not available" UI. It must never block or spam when the service is missing.

## 5. Multi-screen rules (D6), testable form

- Before every show, the popup's `x`/`y` are the target screen's `virtualX`/`virtualY`.
- `popup.screen == clicked pill's screen` and `|popup centre x − pill centre x| ≤ 1 logical px` (unless clamped at a screen edge), for every cold start, on screens with different scales and vertical stacking.
- At any moment exactly one Island is the **owner**. Only the owner shows calls and banners and runs continuous animations. All Islands share this one choice, no Island decides for itself.
- The owner is chosen again when a call, banner, playback, track or privacy activity starts: the Island on KWin's `activeOutputName`. If the call fails or returns `""`, or that screen has no Island that can show live events, it is the primary screen's Island, or else any that can. Until KWin has answered, the previous owner stays.
- The call controls in the popup work on every screen, whichever pill shows the call.
- The non-showing instance runs no continuous animation.

## 6. Phone sync (D4, D5)

- Settings UI: Island config "General & Modules" → "Live Activity" section, with two switches: "Sync phone notifications" and "Sync phone calls". They are bound to the daemon properties, not to `Plasmoid.configuration`.
- While the daemon is missing, the switches are disabled with the hint "Phone service not running".
- Before R5 these switches cannot exist (the daemon has no D-Bus yet). They ship in R5.
- **What each combination does**, for Android and iPhone alike:

  | Notifications | Calls | Message | Ordinary call | Call in an app (Zalo, Messenger, FaceTime) | Missed call |
  |---|---|---|---|---|---|
  | on | on | shown | shown as a call | shown as a call | notification |
  | off | on | nothing | shown as a call | shown as a call | notification |
  | on | off | shown | nothing | nothing | nothing |
  | off | off | nothing | nothing | nothing | nothing |

- "Nothing" holds for all three paths of §2. The two switches share sources, so the daemon filters by kind before anything reaches the desktop:
  - **iPhone:** one ANCS source carries calls and messages. The category id (incoming call, missed call, other) decides. The source is dropped only when both switches are off.
  - **Android:** app calls and missed calls arrive only as notifications, through a plugin that also posts them to Plasma directly. So neither mixed combination works by switching plugins alone: "off, on" would lose app calls, "on, off" would still show them.
- **First task of R5, with a connected Android phone and an iPhone, before any code:** find out for both mixed combinations how app calls can be told apart from messages, and whether KDE Connect's own popups can be silenced while its D-Bus signals keep coming. The owner decides about every combination that turns out to be impossible.
- **Acceptance:** all four combinations, checked in the Island, in Plasma's popups and in the notification history, with a message, an ordinary call, an app call and a missed call.
- The state must hold after a reconnect, a newly paired phone, a daemon restart, and for an event that is in flight while the switch is turned. Uninstalling the suite or going back to the Python version restores the plugins the daemon switched off.
- **First sync with many pending messages** has two halves:
  - **N1, in QML, for KDE Connect's own path:** in the Notification Center, cards exist only for visible rows (`ListView`), relative times update only while the panel is open, and unread counting does one pass per burst instead of one per message. Expansion state is stored per notification id, not in the card, because cards are reused.
  - **R5, in the daemon, for the Island:** pages and deltas instead of snapshots.
- KDE Connect notification actions (`sendAction`) and the telephony plugin must be **introspected with a connected phone** at the start of R5 (the review ran with the phone disconnected).

## 7. Budgets (D7)

| Metric | Acceptance budget | Stretch target |
|---|---|---|
| Process spawns by the suite while idle, after R6 | ≤ 1 per minute, no periodic polling | 0 |
| Rust daemon RSS / idle CPU | ≤ 30 MB / ≤ 0.5 % | 15 MB / 0.2 % |
| UI-thread stalls (`tests/perf/stalls.py`, ±5 ms), idle, 30 s sample, at 1 h, 4 h and 24 h uptime | no stall ≥ 50 ms, at most 1 ≥ 20 ms, no upward trend | 0 ≥ 20 ms |
| `plasmashell` idle CPU (no media) | ≤ 2 % mean over 1 h | 1 % |
| `plasmashell` RSS growth, 24 h soak after 30 min warm-up | ≤ 50 MB | 20 MB |
| Suite RSS overhead vs stock Plasma (two-screen bench) | −25 % vs P0 | −40 % |
| Burst of 200 phone notifications in 10 s | p95 frame ≤ 33 ms, no frame > 100 ms; RSS back to baseline within 5 min | max 50 ms, 2 min |
| First popup open on primary, 2 screens with different scales | **20/20 correct screen and position** | — |
| Open/close leak (existing `cycles-verdict`) | slope ≤ 128 KiB/cycle (N ≥ 10), no growth in the last 10 cycles | — |
| Liquid Glass (D10), real machine | The new default glass setting has GPU busy and `kwin_wayland` CPU no higher than P0 in every scenario (idle, visualizer, popup open/close), and the owner rates its look the same as today in a blind A/B and its smoothness ≥ 4/5, with no visible stutter | GPU busy −30 % in the animation scenarios |

Budgets may be revised once P0 numbers exist. Any revision needs the owner's agreement.

## 8. Quality gates (D9), required for every merge

1. **Characterization first.** Before a helper is rewritten, a parity matrix lists its arguments, outputs, D-Bus calls and error behaviour. Golden tests are recorded against the Python version, and the Rust version must pass the same tests. Every intended difference (for example snapshot → delta) is listed in that phase's plan.
2. **Dual-run.** `tests/agent/parity.py` compares the running Rust module with the Python helper and lists every divergence. The applet uses the Rust module only while it is on the bus and `Ready`, so stopping the service is the rollback. Python is deleted only in R8, after the soak passes. **Exception, continuity (P5):** two daemons cannot share the BLE connection, the LAN port or the notification actions. Shadow mode covers only the KDE Connect signals. ANCS and LAN HTTP use recorded sessions replayed against both versions, and one real-phone session per version.
3. **Leak gates.**
   - Rust: bounded collections and channels, a `dhat` test proving no monotonic allocation growth over N cycles per module, a heaptrack soak of the daemon, `clippy -D warnings`, `cargo-deny`, and no `unsafe` without a written reason.
   - QML: `qmltestrunner` open/close and Loader cycles counting destroyed objects, a check for dangling `Connections` and JS closures, and a `plasmashell` heaptrack/`Private_Dirty` comparison before and after each phase.
4. **Crash gates.**
   - `cargo-fuzz` on every parser of external input: ANCS BLE frames, LAN HTTP bodies, KDE Connect payloads.
   - A supervisor per module and systemd `Restart=on-failure`.
   - QML degrade tests that kill the daemon mid-stream.
   - QML engine rules learned from the freeze hotfix: a command name comes from `CommandSlots.acquire`, never from a counter or a clock; bookkeeping that adds and removes keys uses `Map`, `Set` or arrays, never `delete` on a plain object (Qt 6.10 crashes). `tests/qml/check_command_names.sh` enforces both.
5. **Real-shell gate.** Green unit tests are not acceptance. Claude measures every phase in a real `plasmashell` on the bench (D12), then on the owner's machine.
6. **Process.**
   - TDD: Helium writes the RED test, Claude confirms RED, then GREEN, then independent verification.
   - Neon and Astra review every phase.
   - Claude runs superpowers verification-before-completion on the bench and on the real machine before acceptance.
7. **Benchmark (owner's rule, 2026-12-23).** Every finished feature has tests and a concrete benchmark with before and after. Both READMEs get the numbers in the same push.

## 9. Phases (D8), order of 2026-12-22

Rust first. The order inside the Rust work follows two rules: the largest measured cost first, and nothing that edits `plasmoids/island` until Island AI is finished.

| # | Phase | Edits Island files | Exit criterion |
|---|---|---|---|
| **R1** | Agent skeleton (D-Bus contract, supervisor, config-free start, packaging, degrade path) with its first module, **system services** for the Control Center | no | parity with the Python probe; the Control Center starts 0 processes while the agent runs; kill and restart tests; leak soak. Plan: R1 |
| **N1** | Notification Center survives a burst (QML, not Rust): cards only for visible rows, one unread pass per burst, no per-second work while closed | no | 200 notifications in 10 s with the panel closed, open and with a group expanded: no freeze > 100 ms, memory back within 5 min |
| **R2** | The other pollers outside the Island: Dock trash check, Control Center audio; Dock app list and launch | no | 0 periodic spawns by Dock and Control Center; parity |
| **R3** | Top bar `appmenu` (replaces two resident Python processes), Notification widgets (weather, devices, time zones), theme switch and glass sync | no | no resident Python outside continuity and the Island; parity |
| **R4** | Visual Intelligence: `vi_engine.py`, `qr_decoder.py` | no | parity on the sample images; the secret-transport tests pass unchanged |
| **R5a** | Notification history: SQLite in the agent, paged Notification Center, links in messages. Design: `2026-12-23-notification-history-design.md` | no | the benchmark of its §8 |
| **R5b** | Continuity in Rust: deltas and lazy load, the two phone switches, calls, ANCS, LAN HTTP. The daemon side can be written and replay-tested before Island AI is finished; switching the Island over cannot | the switch-over | burst budget; parity with the real iPhone and Android |
| **R6** | Island helpers: privacy probe, MPRIS URL lookup, Drop Shelf `--stat`/`--copy`. The Rust `privacy` data comes with R1 | yes | 0 periodic spawns by the whole suite |
| **P1b** | Banners, calls and continuous animations on one screen only (Tasks 9–11 of the P0 + P1 plan) | yes | the gates of those tasks |
| **P2** | What is left of the QML and Liquid Glass review: Dock app-grid growth (~0.1 MB per open), glass matrix (needs the owner at the machine), UI/UX audit and the fixes the owner picks | partly | measured improvement; owner's rating |
| **R8** | 24 h soak, acceptance against §7, Python removed | yes | all budgets met, owner sign-off |

N1 was a serious defect and independent of the Rust work.

**Status on 2026-12-24:** R1, N1, R5a, R2 and R3 are done (R3 plan: `../plans/2026-12-24-suite-rust-agent-r3.md`): two resident Python processes with 37 MB of private memory are gone, no helper starts in 60 s. Measured on the way: the closed Control Center started no sound helper by itself before R2 either; the periodic starts were the Dock's trash check. R4 is written and measured (plan: `../plans/2026-12-24-suite-rust-agent-r4.md`): 73 comparisons with Python without a difference, no Python started, a whole dark screen in about 40 % less time. Next: R5b.

R5 also has to cover two things found while checking the owner's iPhone:

- An iPhone paired only over classic Bluetooth cannot deliver notifications: ANCS needs a Bluetooth LE bond. Today the Island only says "Waiting for iPhone (BLE)". Say what is wrong and how to pair again from the iPhone.
- Fixed in Python on 2026-12-23, to be kept in Rust: recovery after a failed pairing, Bluetooth off and on, and a restart of `bluetoothd`; no retries while Bluetooth is off. `continuity/tests/test_ancs_recovery.py` describes the behaviour. Plan: `2026-12-23-continuity-ble-recovery.md`.

Status of the old phases:

- **P0:** the bench and `tests/bench/measure.sh` (idle cost of the suite against stock Plasma, opening speed) are on `main`. The separate sampler and report scripts are dropped. The 24 h run moves to R8. The glass matrix and the audit move to P2.
- **P1:** the wrong-screen fix is done for the Island and the three overlays (`30cd9fb`, `17572d2`), confirmed by the owner on the real screens. The rest is P1b.

**Every Python entry point has a phase.** R8 deletes nothing that is not on this list with a passing characterization test:

| Phase | Script | Entry points to keep |
|---|---|---|
| R6 | `island/…/privacy_probe.py` | the poll; also `--stat` and `--copy`, which the Drop Shelf uses |
| R1 | `controlcenter/…/system_services_probe.py` | the poll |
| R2 | `controlcenter/…/audio_bridge.py` | `status`, `set-volume`, `set-sink`, `toggle-mute`, `toggle-mic`, `toggle-nightlight` |
| R6 | `island/…/mpris_url_probe.py` | the URL lookup |
| R5 | `continuity/*.py` | the whole daemon, incl. clipboard sync and pairing QR |
| R3 | `topbar/…/appmenu_bridge.py` | `toplevel`, `submenu`, `trigger`, `desktop-actions`, `launch-action`, `search`, `find-settings`, `recent-items`, `open-path`, `bridge-endpoint`, `hold-view`, `release-view` |
| R2 | `dock/…/apps_scanner.py`, `trash_helper.py` | `list`, `launch`, `--refresh`; the trash check every 15 s, `--empty`, `--open`, `--open-folder`, `--default-launchers` |
| R3 | `notifications/…/widgets_helper.py` | `weather`, `kdeconnect`, `tzoffsets` |
| R3 | `controlcenter/…/theme_switcher.py`, `suite_glass_sync.py` | `status`, `dark`, `light`, `toggle` with `--style` and `--cursor`; glass sync |
| R4 | `visualintelligence/…/vi_engine.py`, `qr_decoder.py` | `capture` (with its modes), `analyze`, `ask`, `copy-text`, `copy-image`, `save-image`, `langs`, `--request-file`; QR decoding |

## 10. Roles

| Role | Who | Notes |
|---|---|---|
| Orchestrator, project owner, final review and acceptance | Claude (Opus 5.6) | Confirms RED and GREEN, runs bench and real-machine checks, commits when the owner says so. |
| Code and tests | Claude Sonnet 5.6, high effort | TDD, never commits or pushes. Fallback: Gemini Helium xhigh (`gemini-helium-xhigh`). |
| Review | Gemini Neon xhigh (`gemini-4-neon-xhigh`) | Reviews each plan before coding and each slice before acceptance: correctness, leaks, performance. |

Rules carried over:
- `agy` turns run serially.
- `useG1Credits:false`, so no paid credits.
- Antigravity terms are respected: agents never read or copy credential files.
- Agents never commit, push or run `rm -rf`.

## 11. Backlog (deferred; do not forget)

- **(C) `island-ai/` Go → Rust rewrite.** Revisit after R8.
- Bluetooth HFP call audio on the PC.
- **Real Liquid Glass refraction:** a KWin effect in C++ (lens edges, specular, refraction of what lies behind). It is a separate project with crash gates of its own, because a crash in the compositor ends the session, and it must be rebuilt against each KWin release. It is not written in Rust (D10).
- Event-driven active output was moved into R5. P1b uses on-demand queries.

## 12. Risks and open points

- `org.kde.plasma.workspace.dbus` is confirmed on Plasma 6.7.6. The minimum Plasma version the suite supports must be checked in R1. If it is older, document the floor or keep a fallback.
- ANCS in Rust (`bluer`) has to reach parity with the current Python BLE stack, including the peripheral advertising role. Validate this early in R5 with the real iPhone.
- OCR parity in R4 depends on crate availability. A component with no Rust equivalent may stay as a documented exception, with the owner's agreement.
- The wrong-screen cause is proven on virtual outputs, not yet on the owner's screens. The 10 real cold starts in P1 close that gap.
- **Packaging the daemon:** R1 builds with `cargo` during `install.sh` when a toolchain is present and otherwise keeps the Python helpers, so nobody loses a feature. A prebuilt binary per release (needs a release pipeline and checksums) is the owner's decision before the first release that contains the agent.
- **PipeWire without `pipewire-rs`:** the crate needs `clang` and `pipewire-devel` on every machine that builds the agent. One resident `pw-dump --monitor` gives the same events with neither. Measured on the owner's machine: 6.6 MB RSS and no CPU tick in 12 s idle. If a release shows it to be unreliable, the source can be replaced behind the same internal interface.
- A probe that hangs is never reaped today, and hung probes add up. R1 and R6 remove the probes; until then this is a known limit.
- Since the hotfix, each instance runs its own probes instead of sharing the other instance's result. That costs 3–4 % of a core until R1 and R6.
- The glass look is subjective. Tuning is accepted through a blind A/B by the owner, not through GPU numbers alone.
- The glass matrix changes `~/.config/kwinrc` on the owner's machine. The script backs the file up first, restores it on exit (including Ctrl-C), and runs only with the owner's OK.

## 13. Revision log

**2026-12-22**
- Shipped before P0, on local `main`:
  - `698739a`: freeze hotfix (§2)
  - `0f46964`, `76419a9`: the Visual Intelligence API key, prompts and screen text no longer appear on command lines
- Proved the wrong-screen cause (§2). P1 no longer needs a debugging task or a lazily created popup window.
- Added the UI/UX phase (D11, P2U), which the first version had missed.
- "Off" for phone sync now covers all three notification paths (D4, §6).
- Added a stall budget (§7): CPU and memory numbers alone did not show the freeze.
- Replaced the two-head VM by the private two-output session (D12).
- Continuity has no full dual-run (§8). The Rust packaging choice is listed as open (§12).
- After two reviews by Astra: one shared owner for calls, banners and animations (§5), call ids (§4), the table of switch combinations (§6), the Notification Center work split between P2 and P5 (§6), and the list of every Python entry point with its phase (§9).

**2026-12-22, evening (owner's decision: Rust refactor first)**
- New order R1 → R8 with N1, P1b and P2 (§9), new roles (§10), adoption by presence on the bus instead of a config flag (D9, §8), `pw-dump --monitor` instead of `pipewire-rs` (§4, §12).
- Measured since the last revision:
  - Suite against stock Plasma, idle, two screens: +49 MB, +0.5 % of a core in `plasmashell`, 6.2 % of a core in helper processes. On the owner's machine the helpers take about 8 %, the shell about 1 %.
  - CPU per run: `system_services_probe.py` 112 ms (every 5 s, per screen), `privacy_probe.py` 70 ms (every 4 s, per screen), `trash_helper.py status` 46 ms (every 15 s).
  - 200 notifications in 10 s with the suite: freezes of 4.0–4.4 s, 355 → 2,388 MB, the UI thread still 98 % busy afterwards. Stock Plasma: 26 ms. The Notification Center alone reproduces it. With cards created only while the panel is open (trial): 36 ms and normal memory. This is N1.
  - Owner's machine, 6 h 15 min after the last restart: 376 MB, no crash.

**2026-12-22, night (N1 done)**
- Cause: `NotificationManager.Notifications` with grouping emits `layoutChanged` for every message. A QML view treats that as a reset and rebuilds every card, also in the closed window of each screen.
- 200 notifications in 10 s, Notification Center alone, two screens: longest block 5-48 ms (before 4.0-7.0 s), about +10 MB (before about +1,700 MB). Cases: panel closed, open, a group expanded, opened afterwards, twice in a row.
- Whole suite, panel open: 36 ms (before 4.7 s), 407 → 487 → 470 MB; the UI thread was still at 6.8 % right after the burst. Measured before the last changes of the slice.

**2026-12-23 (notification history)**
- The owner asked for a paged Notification Center with bounded memory. R5 is split: R5a is the history, R5b the phone service. Gate 7 (benchmark in the READMEs) is new.
