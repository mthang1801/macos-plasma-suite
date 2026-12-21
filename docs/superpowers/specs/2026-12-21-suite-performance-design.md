# Suite performance, multi-screen and phone-sync overhaul · Design

**Status:** decisions agreed with the owner on 2026-12-21 (grill session). Work starts **after Island AI is finished and merged**.
**Plans:** P0 + P1 in [`../plans/2026-12-21-suite-perf-p0-p1.md`](../plans/2026-12-21-suite-perf-p0-p1.md). Every later phase gets its own plan when it starts, written from this design and from the P0 measurements.

## 1. Problems reported by the owner

1. **Wrong screen.** With two screens, the first time the Island on the primary screen is opened, the popup appears on the secondary screen and is offset. After closing and reopening, it is correct.
2. **Long-uptime lag.** After the machine has run a long time, the top bar, panels and the Island stutter and sometimes freeze for a long time.
3. **Phone sync.** There are no settings to switch off phone notifications or phone calls/video calls on KDE. When the phone has many pending messages, the first sync makes the UI stutter.

## 2. What the review found (2026-12-21, owner's machine)

- **Screens:** `HDMI-A-1` at `0,0` 1920×1080, scale 1, priority 2. `eDP-1` at `0,1080` 2458×1536 logical, scale 1.25, priority 1 (primary). The screens are stacked vertically and have different scales. KWin `activeOutputName` answers over D-Bus.
- **Two of everything:** each screen's top bar hosts its own Island, Control Center, Notifications and Visual Intelligence instance. Each Island has its own `IslandMorphWindow` (LayerShell, `wantsToBeOnActiveScreen: false`). Every poller, banner and animation runs twice.
- **Screen choice:** `resolvePanelScreen()` (`plasmoids/island/contents/ui/main.qml:70`) uses the panel window's screen, then the containment geometry, then `screens[0]`. `openFromAnchor()` sets `morphWin.screen` before the first show. A layer surface binds its output when it is created. Root cause is **not yet proven** (see P1).
- **`plasmashell`:** 833 MB RSS after 2 h 13 min, about 12 % of one core averaged over its lifetime. The RSS was stable over one minute, so the growth rate is unknown. The QML error spam in the journal is negligible.
- **Python pollers:**
  - `privacy_probe.py` runs every 4 s.
  - `system_services_probe.py` runs every 5 s.
  - Each run spawns `python3`, runs `pw-dump` (213 KB of JSON) and walks the fds of about 724 processes.
  - One run costs 60–100 ms of CPU and 16–31 MB peak RSS.
  - There are two instances, so together they cost about 7 % of a core, permanently.
  - Two `appmenu_bridge.py hold-view` processes stay resident (about 23 MB each).
- **Continuity:**
  - The daemon (`continuity/`, Python, aiohttp) already caps the list at 12 notifications and fetches at most 10 pre-existing notifications.
  - The real cost is elsewhere: every change bumps `rev`, and **each Island instance** long-polls `/local/events` and receives the **whole snapshot**, which includes the clipboard history.
  - Each instance then re-parses it and reassigns `notifications`, which rebuilds the views.
  - A connect burst therefore produces one full snapshot per notification, per screen.
  - Banners are shown on both screens.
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
| D4 | **Phone sync switches live in the daemon and are shared by both screens.** They are stored in the daemon config and exposed as D-Bus properties `NotificationSync` and `CallSync`. The Island settings page ("Live Activity" section) reads and writes them over D-Bus, and a change on one screen updates the other at once. **Off means unsubscribe:** the daemon drops the KDE Connect `notifications`/`telephony` signal subscriptions or the ANCS Notification Source and frees the held list. Default: both on. |
| D5 | **Calls:** a call Live Activity for voice and video showing name, number and app. Accept, Decline and Mute ringer act **on the phone**. Messaging-app video calls are detected from notifications with Answer/Decline-style actions plus a known-app list. A missed call becomes a normal notification. Audio on the PC (Bluetooth HFP) is backlog. |
| D6 | **Multi-screen:** (1) the popup opens on the screen whose pill was clicked, at the pill. (2) Automatic banners and Live Activities show on **one** screen only, the active output (KWin `activeOutputName`), falling back to the primary screen. The other screen shows only a small dot on its pill. (3) Both instances read one shared state from the daemon. (4) Continuous animations run only on the screen showing the banner/activity; the other screen is static. |
| D7 | **Budgets:** see §7. |
| D8 | **Phase order:** P0 → P8 (§9). The screen bug and the QML/`plasmashell` review come before the Rust work. |
| D9 | **Safety mechanism:** characterization tests before each rewrite, dual-run with a per-module `backend=python|rust` flag, Python removed only in P8, plus leak and crash gates (§8). |
| D10 | **Liquid Glass smoothness is a GPU/compositor matter, not a language matter.** Rust does not go into the render path. A Rust KWin effect would need FFI to KWin's unstable C++ effect API and a rebuild on every Plasma update, and a crash there kills the whole session. Instead: (1) P0 measures what glass costs (GPU busy, `kwin_wayland` CPU, the owner's smoothness rating) across a blur matrix on the real machine. (2) P2 tunes it from those numbers without losing the glass look: the default blur strength, a fixed blur region during the morph instead of one per frame, no blur work for surfaces that are hidden or off the active screen, and the `blurplus` scope. (3) Settings sync moves into the Rust daemon's `theme` module (P6), so there is no `qdbus` spawn. (4) Real macOS-26-style refraction (lens edges, specular) needs a **KWin effect in C++**. It is a separate backlog project with its own crash gates (§11). |
| Hard rule | Features stay the same or get better. No crash, no hidden regression and **no memory leak**. |

## 4. Architecture (target, after P5)

```
plasmashell (2 screens × applets, pure QML/JS)
   │  org.kde.plasma.workspace.dbus: DBusPropertyMap / SignalWatcher / asyncCall
   ▼
macosglass-agent (Rust, systemd --user, one process)
   ├─ supervisor: one tokio task per module, restart with backoff, panics contained
   ├─ privacy      PipeWire registry events (pipewire-rs) + /proc v4l2 scan only on PipeWire change
   ├─ services     same event source, the Control Center view
   ├─ audio        PipeWire volume/default-sink events
   ├─ media        MPRIS (zbus) incl. xesam:url
   ├─ continuity   KDE Connect (zbus signals), iPhone ANCS (bluer), clipboard, QR, LAN HTTP (axum)
   ├─ activeoutput KWin script → SetActiveOutput (event-driven active screen for D6)
   ├─ appmenu      replaces appmenu_bridge hold-view processes
   ├─ dock         app list (inotify on .desktop dirs), launch, trash (inotify)
   ├─ widgets      weather (cached), KDE Connect devices, time-zone offsets
   ├─ theme        theme switch, glass sync
   └─ vi           OCR/QR for Visual Intelligence (one-shot method)
```

**Draft D-Bus contract** (the P3 plan finalises it; Astra reviews it before any code):

- Bus name `org.macosglass.Agent`. One object per module, at `/org/macosglass/Agent/<Module>` with interface `org.macosglass.Agent.<Module>1`.
- Every interface has the properties `Ready b` and `LastError s`.
- Continuity interface:
  - Properties: `NotificationSync b` (rw), `CallSync b` (rw), `UnreadCount u`, `Revision t`, `Call a{sv}`, `Devices aa{sv}`.
  - Methods: `ListNotifications(t cursor, u limit) → (aa{sv} items, t next_cursor)`, `Dismiss(t uid)`, `Reply(t uid, s text)`, `CallAction(s action)` with `accept|decline|mute`, `ClearNotifications()`.
  - Signals: `NotificationAdded(a{sv})`, `NotificationRemoved(t uid)`, `Banner(a{sv})`.
  - QML loads the first page and then applies deltas. It never receives a full snapshot after start-up. Older items load on scroll.
- Bounded everything: notification store cap (≥ the current 12, final value set in P5), bounded channels, and burst coalescing (≤ 1 `Banner` per 250 ms, the rest only update the counter).
- The daemon is optional at runtime. Each applet watches the bus name (`DBusServiceWatcher`) and degrades to "not available" UI. It must never block or spam when the service is missing.

## 5. Multi-screen rules (D6), testable form

- `popup.screen == clicked pill's screen` and `|popup centre x − pill centre x| ≤ 1 logical px` (unless clamped at a screen edge), for every cold start, on screens with different scales and vertical stacking.
- For one banner event exactly one instance shows it: the one whose screen name equals KWin's `activeOutputName`. If the call fails or returns `""`, it is the primary screen's instance (Plasma screen 0).
- The non-showing instance runs no continuous animation.

## 6. Phone sync (D4, D5)

- Settings UI: Island config "General & Modules" → "Live Activity" section, with two switches: "Sync phone notifications" and "Sync phone calls". They are bound to the daemon properties, not to `Plasmoid.configuration`.
- While the daemon is missing, the switches are disabled with the hint "Phone service not running".
- Before P5 these switches cannot exist (the daemon has no D-Bus yet). They ship in P5.
- KDE Connect notification actions (`sendAction`) and the telephony plugin must be **introspected with a connected phone** at the start of P5 (the review ran with the phone disconnected).

## 7. Budgets (D7)

| Metric | Acceptance budget | Stretch target |
|---|---|---|
| Process spawns by the suite while idle | ≤ 1 per minute, no periodic polling | 0 |
| Rust daemon RSS / idle CPU | ≤ 30 MB / ≤ 0.5 % | 15 MB / 0.2 % |
| `plasmashell` idle CPU (no media) | ≤ 2 % mean over 1 h | 1 % |
| `plasmashell` RSS growth, 24 h soak after 30 min warm-up | ≤ 50 MB | 20 MB |
| Suite RSS overhead vs stock Plasma (VM) | −25 % vs P0 | −40 % |
| Burst of 200 phone notifications in 10 s | p95 frame ≤ 33 ms, no frame > 100 ms; RSS back to baseline within 5 min | max 50 ms, 2 min |
| First popup open on primary, 2 screens with different scales | **20/20 correct screen and position** | — |
| Open/close leak (existing `cycles-verdict`) | slope ≤ 128 KiB/cycle (N ≥ 10), no growth in the last 10 cycles | — |
| Liquid Glass (D10), real machine | The new default glass setting has GPU busy and `kwin_wayland` CPU no higher than P0 in every scenario (idle, visualizer, popup open/close), and the owner rates its look the same as today in a blind A/B and its smoothness ≥ 4/5, with no visible stutter | GPU busy −30 % in the animation scenarios |

Budgets may be revised once P0 numbers exist. Any revision needs the owner's agreement.

## 8. Quality gates (D9), required for every merge

1. **Characterization first.** Before a helper is rewritten, a parity matrix lists its arguments, outputs, D-Bus calls and error behaviour. Golden tests are recorded against the Python version, and the Rust version must pass the same tests. Every intended difference (for example snapshot → delta) is listed in that phase's plan.
2. **Dual-run.** The Rust module runs in shadow mode next to Python and logs every divergence. A per-module flag `backend=python|rust` (daemon config) selects the live one, so rollback is one flip. Python is deleted only in P8, after the soak passes.
3. **Leak gates.**
   - Rust: bounded collections and channels, a `dhat` test proving no monotonic allocation growth over N cycles per module, a heaptrack soak of the daemon, `clippy -D warnings`, `cargo-deny`, and no `unsafe` without a written reason.
   - QML: `qmltestrunner` open/close and Loader cycles counting destroyed objects, a check for dangling `Connections` and JS closures, and a `plasmashell` heaptrack/`Private_Dirty` comparison before and after each phase.
4. **Crash gates.**
   - `cargo-fuzz` on every parser of external input: ANCS BLE frames, LAN HTTP bodies, KDE Connect payloads.
   - A supervisor per module and systemd `Restart=on-failure`.
   - QML degrade tests that kill the daemon mid-stream.
5. **Process.**
   - TDD: Helium writes the RED test, Claude confirms RED, then GREEN, then independent verification.
   - Neon and Astra review every phase.
   - Claude runs superpowers verification-before-completion on the VM and on the real machine before acceptance.

## 9. Phases (D8)

| # | Phase | Exit criterion |
|---|---|---|
| P0 | Baseline: 24 h sampler on the real machine (background during P1), plus a KVM comparison of stock Plasma against Plasma + suite (idle, media, notification burst), plus a Liquid Glass blur matrix on the real machine (D10). The VM renders in software, so the glass is measured only on the real machine. | Baseline report committed and reviewed by Astra, with a P2 hit-list |
| P1 | Wrong-screen bug (root cause proven first), single-screen banners and animations (D6) | 20/20 on KVM with 2 heads and on the real machine; leak verdict PASS |
| P2 | `plasmashell`/QML leak and CPU review (heaptrack, QML profiler, executable dataengine use, bindings, animations), plus Liquid Glass tuning from the P0 matrix (D10): default blur strength, a fixed blur region during the morph, no blur for hidden or off-screen surfaces, `blurplus` scope | Measured improvement against P0, no new leak; Liquid Glass budget met |
| P3 | Rust daemon skeleton: D-Bus contract, supervisor, config, shared QML client component, degrade path, packaging in `scripts/install.sh` and `uninstall.sh` | Contract reviewed by Astra, fuzz/leak CI gates running |
| P4 | Move the pollers: privacy, system services, audio, MPRIS URL | 0 periodic spawns; parity golden tests pass; dual-run clean for 3 days |
| P5 | Continuity in Rust: deltas and lazy load, two switches, calls, banner on active screen via the event-driven active output, ANCS via `bluer`, LAN HTTP | Burst budget met; parity incl. iPhone and Android; dual-run clean |
| P6 | Remaining helpers: appmenu hold-view, dock apps/trash, widgets, theme/glass sync | Parity golden tests pass; no resident Python |
| P7 | Visual Intelligence OCR/QR | Parity on the existing sample images |
| P8 | 24 h soak, burst test, acceptance against §7, delete Python and the flags | All budgets met, owner sign-off |

## 10. Roles

| Role | Who | Notes |
|---|---|---|
| Orchestrator, project owner, final review and acceptance | Claude (Opus 5.5) | Confirms RED and GREEN, runs KVM and real-machine checks, commits. |
| Code and tests | Gemini Helium xhigh (`agy`, `gemini-helium-xhigh`) | TDD, never commits or pushes. |
| Debug and review | Gemini Neon xhigh (`gemini-4-neon-xhigh`) | Systematic debugging (P1), code review. |
| Review, optimisation, memory leak and system performance | GPT 6.3 Astra high (`codex` CLI) | Fallback: Claude Opus 5.5 high subagent. |

Rules carried over:
- `agy` turns run serially.
- `useG1Credits:false`, so no paid credits.
- Antigravity terms are respected: agents never read or copy credential files.
- Agents never commit, push or run `rm -rf`.

## 11. Backlog (deferred; do not forget)

- **(C) `island-ai/` Go → Rust rewrite.** Revisit after P8.
- Bluetooth HFP call audio on the PC.
- **Real Liquid Glass refraction:** a KWin effect in C++ (lens edges, specular, refraction of what lies behind). It is a separate project with crash gates of its own, because a crash in the compositor ends the session, and it must be rebuilt against each KWin release. It is not written in Rust (D10).
- Event-driven active output was moved into P5. P1 uses on-demand queries (see the P1 plan).

## 12. Risks and open points

- `org.kde.plasma.workspace.dbus` is confirmed on Plasma 6.7.6. The minimum Plasma version the suite supports must be checked in P3. If it is older, document the floor or keep a fallback.
- ANCS in Rust (`bluer`) has to reach parity with the current Python BLE stack, including the peripheral advertising role. Validate this early in P5 with the real iPhone.
- OCR parity in P7 depends on crate availability. A component with no Rust equivalent may stay as a documented exception, with the owner's agreement.
- The root cause of P1 is unproven. The P1 plan branches on evidence and does not guess.
- The glass look is subjective. Tuning is accepted through a blind A/B by the owner, not through GPU numbers alone.
- The glass matrix changes `~/.config/kwinrc` on the owner's machine. The script backs the file up first, restores it on exit (including Ctrl-C), and runs only with the owner's OK.
