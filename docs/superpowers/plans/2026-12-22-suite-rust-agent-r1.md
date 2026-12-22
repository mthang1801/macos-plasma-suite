# R1: Rust agent with the System Services module · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.
>
> - Claude Sonnet 5.6 (high) writes the RED tests, then the code. Fallback: Gemini Helium xhigh.
> - Gemini Neon xhigh reviews this plan before Task 1, and the finished slice before acceptance.
> - Claude confirms every RED and GREEN with its own run, does Task 6, and commits after the owner's OK.

**Status 2026-12-22:** Tasks 1-6 are done and reviewed. Open: `--uninstall` stops and disables the service but does not delete its two files yet (owner's decision; 5 tests in `tests/agent/test_setup.sh` stay red until then), and the checks with a real microphone, camera and screen share.

**Goal:** The Control Center shows camera, microphone, screen capture, sleep blockers, location and Night Light exactly as today, but a small resident Rust service tells it about changes, instead of a Python script every 5 s per screen.

**Architecture:** One user service, `macosglass-agent`. Each source (PipeWire, camera devices, PowerDevil, KWin Night Light, GeoClue) is a supervised task that waits for events and sends its newest facts to one `services` module. That module builds the same JSON document the Python probe prints and publishes it as one D-Bus property. The applet reads the property. If the service is missing or not ready, the applet uses the Python probe exactly as today.

**Tech Stack:** Rust 2024 (toolchain on the owner's machine: 1.100), `tokio`, `zbus` 5 (feature `tokio`), `serde_json`, `inotify`. No C headers, no `clang`. QML: `org.kde.plasma.workspace.dbus`. Tests: `cargo test`, `python3` with `gi`, `qmltestrunner`, `tests/bench`.

**Spec:** [`../specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§4 contract, §7 budgets, §8 gates, §9 order, §12 packaging).

## Global Constraints

- Branch `rust/agent-r1` from `main`, own worktree. Nothing under `plasmoids/island`, `island-ai/` or `continuity/` is edited.
- Hard rule (spec §3): features stay the same or better, no crash, no hidden regression, no memory leak.
- The agent is optional. Without it, or with it stopped, killed or broken, the Control Center behaves as today.
- No `unsafe` (`#![forbid(unsafe_code)]`), no `unwrap`/`expect`/indexing that can panic on external input, `clippy -D warnings`, `Cargo.lock` committed.
- Everything is bounded: channels ≤ 16, one `pw-dump` document ≤ 16 MiB, at most 256 services in the document, strings from outside cut to 256 characters.
- Budgets: agent RSS ≤ 30 MB including its `pw-dump` child, idle CPU ≤ 0.5 % of a core, 0 processes started per minute while nothing changes.
- The agent never starts another service: it reads a D-Bus name only while that name has an owner. (Today the probe wakes GeoClue every 5 s.)
- Agents never commit, push or run `rm -rf`. Nothing touches the owner's live session: tests use private buses and the bench.

## Review Focus

1. **The agent dies while the popup is open:** the applet shows live data again within one poll interval, and no stale "camera in use" remains. Owned by Task 4 (`test_agent_lost`).
2. **PipeWire restarts** (`pw-dump` ends or prints half a document): no stale microphone entry, the source reconnects. Owned by Task 2 (`pipewire_restart_clears`).
3. **A program opens `/dev/video0` directly, without PipeWire,** and closes it or is killed: the camera dot appears and disappears. Owned by Task 2 (`v4l2_open_close`).
4. **KWin, PowerDevil or GeoClue is missing at start and appears later, or restarts:** the values follow. Owned by Task 3 (`name_appears_later`).
5. **A burst of PipeWire changes** (an app creating and destroying streams): at most 10 published updates per second, and the last state is always published. Owned by Task 3 (`burst_is_coalesced`).

## Contract

- Bus: session. Name `org.macosglass.Agent`. The process exits with code 3 if the name is taken.
- Object `/org/macosglass/Agent/Services`, interface `org.macosglass.Agent.Services1`:

  | Member | Type | Meaning |
  |---|---|---|
  | `Ready` | `b`, emits change | `true` once every source has reported once or given up its first attempt, at the latest 3 s after start |
  | `State` | `s`, emits change | the JSON document of `system_services_probe.py`: same keys and values after parsing (key order and `\u` escapes do not matter) |
  | `LastError` | `s`, emits change | newest error of a source, `""` when all work |
  | `Refresh()` | method | reads the D-Bus sources and `/proc` again (PipeWire is always current, no second `pw-dump`), publishes and returns; at the latest after 2 s. Calls that arrive during a run share one following run |

- `State` is always published before `Ready` turns true.
- One property with the whole document, because the applet must never see half of a change. `State` is published only when it differs from the last one.
- **Intended differences from the Python probe,** and nothing else:
  - PipeWire objects are visited in ascending `id`, so the order of entries is stable.
  - GeoClue is not started by the check.
  - Strings from outside longer than 256 characters are cut (at a character boundary) before texts are composed from them; at most 256 services are listed, and `activeCount` counts the listed ones.
  - The probe fails as a whole on `"info": null` or `"props": null` of an object it needs. The agent treats them as empty.
  - The kernel cuts process names to 15 bytes, so the probe never recognises `xdg-desktop-portal*` in its ignore list. The agent compares the cut names and does ignore them.
  - D-Bus failures no longer delay the answer by up to 2.2 s.

## File Structure

```
agent/
├── Cargo.toml, Cargo.lock, rust-toolchain.toml (channel only), clippy.toml
├── src/main.rs            arguments, runtime, signals, exit codes
├── src/supervisor.rs      runs a source, restarts it with backoff
├── src/services/mod.rs    collects facts, coalesces, publishes
├── src/services/model.rs  pure: Facts → State document
├── src/services/pipewire.rs  pw-dump --monitor: stream parser, object store, child process
├── src/services/camera.rs    inotify on /dev, scan of /proc
├── src/services/dbus_sources.rs  PowerDevil, Night Light, GeoClue
├── src/bus.rs             the D-Bus interface
└── tests/                 golden.rs, sources.rs, agent.rs
scripts/setup-agent.sh     build, install, enable, status, uninstall; writes the unit
tests/agent/golden.py      records the Python probe's answer for each fixture
tests/agent/fixtures/*.json, tests/agent/golden/*.json
tests/agent/parity.py      running agent against running probe
plasmoids/controlcenter/contents/ui/SystemServicesController.qml   (modified)
plasmoids/controlcenter/contents/ui/AgentServicesSource.qml        (new, the only file that imports the D-Bus module)
tests/qml/tst_SystemServicesController.qml
```

---

### Task 1: Same document as the Python probe (pure logic)

**Files:** `agent/` skeleton, `src/services/model.rs`, `tests/golden.rs`, `tests/agent/golden.py`, fixtures and goldens.

**Interfaces — produces:**

```rust
pub struct Facts {
    pub pipewire: Vec<PwObject>,                 // only running Nodes and Clients, only the needed properties, ascending id
    pub video_users: Vec<(String, String)>,      // (comm, device path), already filtered
    pub inhibitions: Vec<Inhibition>,            // what, app, reason
    pub night_light: Option<NightLight>,         // None: not available
    pub location_in_use: bool,
}
pub fn build_state(facts: &Facts) -> State;   // #[derive(Serialize)] structs
```

`tests/agent/golden.py [--check]` imports the unchanged probe, replaces only its inputs (`subprocess.run`, `/proc` access, `Gio` calls) with a fixture and writes `golden/<name>.json`. `--check` fails if a golden file differs from what the probe prints now.

- [ ] **Step 1: Write the fixtures and the failing tests.** One fixture per line, each compared as a whole parsed document:
  - `idle`: nothing active; Night Light available and off
  - `mic_stream`, `mic_two_streams_same_app`, `mic_ignored_monitors` (every name in `IGNORED_MONITOR_APPS`, a `peak` node of `plasmashell`), `loopback_capture` (`stream.capture.sink` as `true`, `"true"`, `"1"`, `1`, `"yes"`), `peak_ignored` (`pipewire-pulse`, `plasmashell`)
  - `mic_hardware_only`: three running `Audio/Source`, only two appear
  - `camera_stream`, `camera_hardware_only`, `screen_cast` (each of the five rules; `kwin_wayland` is shown as "Screen Cast"), `plasmashell_screencast_ignored`
  - `camera_v4l2_only`, `camera_v4l2_ignored_when_pipewire_has_camera` (a stream, and a running `Video/Source` alone)
  - `app_name_fallbacks`: from the node, the client, the binary, the node name, none
  - `inhibitions`: with path, reverse-DNS name (`org.kde.PowerDevil` → `Powerdevil`), no reason, duplicate. The two-field form is not carried over: the real signature is `a(ssssu)`
  - `night_light_missing`, `night_light_running`, `location`
  - `dot_priority`: all categories at once; `one_service_label`; `many_services_label`
  - `malformed`: objects without `info`, `props: null`, numbers where strings are expected, Vietnamese and emoji names
  - The fixtures hold raw input (`pw-dump` objects, `(comm, path)` pairs, D-Bus tuples and property maps), so the parsers from raw input to `Facts` are covered too, for example `currentTemperature` → `temperature`.
  - Not golden, because they are intended differences: `long_strings_are_cut`, `more_than_256_services`
- [ ] **Step 2: Run** `python3 tests/agent/golden.py --check` → PASS (the goldens are the probe's own answers). `cargo test --test golden` → FAIL, `build_state` is `todo!()`.
- [ ] **Step 3: Implement** `model.rs`.
- [ ] **Step 4: Run** `cargo test --test golden` → PASS. A property test with 2,000 random JSON values as objects never panics.

### Task 2: PipeWire and camera sources

**Interfaces — produces:**

```rust
// One tokio::sync::watch channel per source: the newest fact replaces the older one, nothing queues up.
pub struct ObjectStore; // apply(document) → bool changed; objects() → ascending id; ≤ 4,096 entries
pub async fn supervise(name: &str, make: impl Fn() -> SourceFuture, errors: ErrorSink);
```

- `pw-dump --monitor --no-colors` is started once with `kill_on_drop`. It prints JSON arrays one after another. The first holds everything, later ones hold changed objects; `"info": null` means removed. Documents are cut by a small state machine over bytes (strings and escapes respected), and each one is parsed with `serde_json`. `stderr` goes to `/dev/null`, because an unread pipe would block the child.
- The store keeps only the needed fields of `Client` and `Node` objects. Ports, links and the rest are dropped while reading, and a document that changes nothing kept publishes nothing.
- After an oversized or broken document the store cannot be trusted (a removal may be lost): it is emptied and `pw-dump` is started again.
- While the socket `$XDG_RUNTIME_DIR/pipewire-0` does not exist (and `PIPEWIRE_REMOTE` is not set), no process is started; the path is checked again at each backoff step.
- Backoff of `supervise`: 1, 2, 4 … 60 s, back to 1 s after 60 s without a fault. When the PipeWire source ends, it first sends an empty list.
- `camera.rs`:
  - Watches `/dev` for `CREATE | DELETE | ATTRIB | MOVED_TO` and every `/dev/video*` for `OPEN | CLOSE`. `udev` grants access only after the node exists, so a watch that fails with `EACCES` is tried again on `ATTRIB`.
  - Scans at start, after each new watch, after `Q_OVERFLOW`, and on open and close: a camera that was open before the agent started gives no event.
  - One scan reads `/proc/*/fd` of the user's own processes, in `spawn_blocking`, at most once per 250 ms and always once after the last event.
  - If the `inotify` limit is reached, it scans every 5 s and sets `LastError`.
- Paths (`/proc`, `/dev`), the user id and the `pw-dump` command are parameters, so tests can replace them.

- [ ] **Step 1: Write the failing tests** (`tests/sources.rs`), with a fake `pw-dump` script:
  - `split_documents_any_chunking`: the recorded stream cut at every byte position gives the same documents
  - `delta_add_change_remove`, `oversized_or_broken_document_restarts` (a removed microphone inside it does not stay), `irrelevant_objects_publish_nothing`, `chatty_stderr_does_not_block` (1 MB)
  - `pipewire_restart_clears`: the child exits → an empty list, then the content of the second start
  - `pw_dump_missing`: no such program → an error, no busy loop: ≤ 2 starts in 2 s; `no_socket_no_process`
  - `child_killed_with_source`: dropping the source leaves no child
  - `v4l2_already_open_at_start`, `v4l2_watch_after_eacces`
  - `v4l2_open_close`: with a temporary `/dev` and `/proc` tree; `v4l2_killed_holder`
  - `camera_hotplug`: `video1` appears and is watched
  - `ignored_daemons` (names cut to 15 bytes), `foreign_uid_ignored` (by passing another user id)
- [ ] **Step 2: Run** `cargo test --test sources` → FAIL.
- [ ] **Step 3: Implement.** **Step 4: Run** → PASS, 20 times in a row.

### Task 3: D-Bus sources, the interface and the process

- PowerDevil, Night Light and GeoClue (system bus): follow `NameOwnerChanged`; while a name has an owner, read once and follow `PropertiesChanged` (merge what the signal carries, read all again for invalidated ones); when it goes away, send the empty value. Calls carry the no-auto-start flag and time out after 800 ms.
- `services/mod.rs` keeps the newest fact of each source, rebuilds the document at most every 100 ms and always once after the last change.
- Watchdog: a hung agent keeps its bus name, so the applet cannot see that it hangs (proven with `SIGSTOP`). The agent sends `READY=1` when it owns its bus name, then `WATCHDOG=1` every 3 s from the task that publishes `State`, and `systemd` restarts it when that stops.
- Command line: `--version`, `--help`, and for tests and `parity.py` `--bus-name NAME`, `--proc-root DIR`, `--dev-root DIR`, `--pw-dump PROGRAM`. The two buses follow `DBUS_SESSION_BUS_ADDRESS` and `DBUS_SYSTEM_BUS_ADDRESS`.
- `SIGTERM` and `SIGINT`: release the name, stop the child, exit 0 within 2 s. Loss of the session bus: exit 0.

- [ ] **Step 1: Write the failing tests** (`tests/agent.rs`; each starts the real binary with its own session bus **and its own system bus**, never the real ones, with `python3`/`gi` fakes for the three services):
  - `state_matches_model`, `ready_within_3s_with_nothing_running`
  - `name_appears_later`, `service_restarts`, `slow_service_does_not_block_others` (a fake that never answers)
  - `geoclue_is_not_started`: an activatable GeoClue file on the bus is never activated
  - `burst_is_coalesced`: 500 changes in 1 s → ≤ 12 `State` signals and the last one is right
  - `no_signal_without_change`, `refresh_returns_new_state`, `refresh_calls_share_one_run` (20 at once), `refresh_with_dead_source_within_2s`
  - `partial_night_light_change`: only `currentTemperature` in the signal → the other fields stay
  - `state_before_ready`, `watchdog_pings` (a fake `NOTIFY_SOCKET`)
  - `second_instance_exits_3`, `sigterm_is_clean`: no child left, exit 0
- [ ] **Step 2: Run** `cargo test --test agent` → FAIL. **Step 3: Implement. Step 4: Run** → PASS, 10 times in a row.

### Task 4: The Control Center uses the agent

- `AgentServicesSource.qml`: `readonly property bool ready`, `readonly property string state`, `signal lost()`, `function refresh()`. It uses `DBusServiceWatcher` and `Properties`. It is loaded through a `Loader`, so a Plasma without this QML module keeps the Python path.
  - Proven in a trial on Plasma 6.7.6: `Properties` follows change signals, but it does **not** read the values when the service appears after the applet, and it keeps the old values when the service is gone. So: call `updateAll()` each time `registered` becomes true; `ready` is true only while `registered` is true, a `refreshed` signal has arrived since then, and `Ready` is true. `state` is `""` while `ready` is false.
- `SystemServicesController.qml`: its public properties and functions do not change. New: `readonly property bool usingAgent`. While it is true, `backgroundTimer` is off, no command is started, `refreshNow()` calls `refresh()`, and each new `state` goes through the unchanged `applyProbeResult`. When it turns false: `refreshNow()` at once, and the timer runs again.
- Gate `wantsUpdates = popupOpen || (pollEnabled && pollSeconds > 0)`, today's condition of `backgroundTimer`. Agent values are applied only while it is true. When it, or `usingAgent`, turns true, the current `state` is applied at once: the agent sends nothing if nothing changed meanwhile. Losing the agent starts a probe only while it is true.
- A `state` that is not valid JSON or not `ok`, or a `Refresh()` without an answer after 2.5 s, sets `usingAgent` to false until the service registers again.
- `refresh()` uses the three-argument `SessionBus.asyncCall(message, resolve, reject)`; the one-argument form leaks a reply object.
- Taking over clears `loading`. A probe answer that arrives later is still disconnected and its command slot released, but not applied.
- The "recent" list shows when an entry was last active. Today each poll renews that time. The agent sends nothing while nothing changes, so before a new `state` is applied, every entry with `activeNow` gets the current time. An app that used the microphone from 10:00 to 11:00 shows 11:00, not 10:00.
- The single probe at applet start stays as it is today.

- [ ] **Step 1: Write the failing tests** `tests/qml/tst_SystemServicesController.qml` with a fake source object:
  - `test_agent_ready_starts_no_command`, `test_agent_state_is_applied` (same fixture through both paths gives the same public properties)
  - `test_agent_lost`: a command starts at once and the timer runs
  - `test_agent_starts_after_applet` and `test_old_values_after_loss` (against a real fake service on a private bus, not a fake object)
  - `test_agent_returns`, `test_no_dbus_module`, `test_broken_state_falls_back` (not JSON, `ok:false`), `test_refresh_timeout_falls_back`
  - `test_late_probe_answer_ignored_after_switch`: a Python answer that arrives after the agent took over changes nothing
  - `test_poll_disabled_keeps_quiet` (`pollEnabled: false`, and `pollSeconds: 0`), `test_reopen_applies_current_state`, `test_loading_cleared_on_takeover`, `test_recent_time_is_the_end` (with a clock the test can set)
  - `test_create_destroy_200`: no object, connection or command slot left
- [ ] **Step 2: Run** on Basic and Fusion → FAIL. **Step 3: Implement. Step 4: Run** all of `tests/qml` → PASS, 0 `QWARN`; `check_command_names.sh` → OK.

### Task 5: Packaging

- `scripts/setup-agent.sh --install|--status|--uninstall [--dry-run]`:
  - `--install` needs `cargo`. Without it: one clear line, exit 0, nothing changed. With it: `cargo build --release --locked` with the target directory in `${XDG_CACHE_HOME:-~/.cache}/macos-plasma-suite`, install to `${XDG_DATA_HOME:-~/.local/share}/macos-plasma-suite/bin/macosglass-agent` (write next to it, then rename), write the unit, `daemon-reload`, `enable`, `restart`, so an upgrade really runs the new binary.
  - `--uninstall` stops and removes exactly these files.
- Unit: `PartOf=` and `After=graphical-session.target`, `WantedBy=graphical-session.target`, `Type=notify`, `TimeoutStartSec=15`, `WatchdogSec=10`, `Restart=on-failure`, `RestartSec=2`, `StartLimitBurst=5` within `StartLimitIntervalSec=180` (longer than five hangs, so an agent that always hangs is given up), `MemoryMax=128M`, `NoNewPrivileges=yes`.
- `install-suite.sh` calls it (`--skip-agent` to leave it out), also when it ends early because no Plasma session is running; its `--uninstall` calls `--uninstall`. Both honour `--dry-run`. A failed build is a warning, never a failed suite install.

- [ ] **Step 1: Write the failing tests** `tests/agent/test_setup.sh` with stub `cargo` and `systemctl` and a temporary home: `installs`, `no_cargo_changes_nothing`, `build_fails_keeps_old_binary`, `dry_run_changes_nothing`, `uninstall_removes_only_its_files`, `reinstall_restarts_new_binary`, `dry_run_uninstall_changes_nothing`, `respects_xdg_data_home`, `suite_installs_when_agent_fails`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement. Step 4: Run** → PASS. README (both languages) and CHANGELOG get a short section.

### Task 6: Acceptance (Claude)

- [ ] **Bench support:** `session.sh --agent BINARY` binds the built binary read-only and starts it inside the session. There is no PipeWire there, so `SIGSTOP` without `systemd` is only checked with the popup open.
- [ ] **Parity:** `tests/agent/parity.py` compares agent and probe on the owner's session, read-only, on a private bus name, over 10 min with real changes (microphone, screen share, a sleep blocker) → no difference outside the list in "Contract".
- [ ] **Cost:** `measure.sh` with and without the agent. The Control Center starts 0 processes while idle; agent within its budgets; helper CPU of the suite falls by the probe's share (expected: from about 6 % to about 2 %).
- [ ] **Leaks:** agent, 100,000 generated PipeWire and D-Bus changes → `Private_Dirty` after 10,000 and after 100,000 differs by < 1 MB. `plasmashell`, 30 min with the agent and one change per second against the same without the agent → slope not higher.
- [ ] **Faults in a real shell:** `SIGKILL`, `SIGSTOP` for 30 s, a restart every 2 s for 2 min, and an agent that publishes rubbish → no crash, no freeze ≥ 50 ms, the panel shows right values within 6 s, or within 15 s after `SIGSTOP` (watchdog).
- [ ] **Regression:** `test_popup_screen.sh`, `test_overlay_screen.sh`, `tests/qml`, `tests/visualintelligence`.
- [ ] **Neon reviews the slice.** Findings are fixed with TDD and the affected gates run again.
- [ ] **Owner:** report, then ask for commit, merge and install.
