# Suite performance P0 (baseline) + P1 (multi-screen) · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> In this repository the plan runs through the existing orchestration:
> - Gemini Helium xhigh writes the RED test and the code. If it cannot finish a fix completely, a Claude Sonnet 5.6 agent at high effort takes over.
> - Gemini Neon xhigh debugs and reviews.
> - GPT 6.3 Astra high (`codex`, fallback Claude Opus 5.5 high) reviews for performance and leaks.
> - Claude confirms RED and GREEN, runs the bench and the real machine, and commits.

> **Status 2026-12-22 (evening): reference only, do not run it from top to bottom.** The order is now in §9 of the spec, the roles in §10.
> - Done: Task 4 (as `tests/bench/`), Task 8 (`30cd9fb`; the overlays followed in `17572d2`), the comparison part of Task 5 (`tests/bench/measure.sh`).
> - Dropped: Tasks 1 and 2. Moved: the 24 h run to R8, Task 6 and Task 7 to P2, Tasks 9–11 to P1b (after Island AI).

**Goal:**
- Record a trustworthy performance baseline of the suite, including UI-thread stalls and the cost of each widget (P0).
- Audit the UI/UX of every widget, without code changes (P0).
- Make the Island popup always open on the clicked pill's screen, with banners and continuous animations on one screen only (P1).

**Architecture:**
- **P0** adds a dependency-free sampler (`/proc` reader, CSV), a report, a stall probe and a two-screen bench: a private KWin session with two virtual outputs that runs the real `plasmashell`. The bench compares stock Plasma, each widget alone and the full suite. The 24 h run and the Liquid Glass matrix (spec D10) use the owner's machine, because the bench renders in software.
- **P1** fixes the proven wrong-screen cause (spec §2) with two assignments, guarded by a bench test. One Island at a time owns calls, banners and continuous animations. All Islands share that choice, and it follows KWin's `activeOutputName`.

**Tech Stack:**
- bash, awk and `python3` with `gi` (test tools only; nothing here ships to users)
- Qt 6.10 Quick Test (`qmltestrunner`, offscreen, Basic/Fusion), Plasma 6.7.6, `org.kde.layershell`, `org.kde.plasma.workspace.dbus`
- `bwrap`, `kwin_wayland --virtual`, `kscreen-doctor`, `gdbus`

**Spec:** [`docs/superpowers/specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§2 findings, §5 multi-screen rules, §7 budgets, §8 gates, §13 what changed).

## Global Constraints

- Start only after Island AI is merged to `main`. **Exception:** Tasks 4 and 8 may run earlier as a hotfix on their own branch from `main`, if the owner asks.
- Branches: `perf/p0-baseline` for Tasks 1–7, `perf/p1-multiscreen` for Tasks 8–11, each in its own worktree (superpowers:using-git-worktrees).
- Order on the owner's machine: the 24 h run (Task 5) finishes first. Only then the glass matrix (Task 6) and the cold starts of Task 8, because both disturb it. Bench work can run at any time.
- Tests live under the repo-level `tests/`, never inside `plasmoids/*`, because the plasmoid directories are installed as-is.
- QML tests are staged with `tests/qml/stage.sh DEST` and run with
  `QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QUICK_CONTROLS_STYLE=<Basic|Fusion> dbus-run-session -- qmltestrunner -input DEST`.
  Both styles must pass with 0 `QWARN`.
- QML rules from the freeze hotfix: command names come from `CommandSlots.acquire`; bookkeeping that adds and removes keys uses `Map`, `Set` or arrays. `tests/qml/check_command_names.sh` must pass.
- The sampler must cost ≤ 0.1 % of one core at a 60 s interval: it only reads `/proc` and starts no process per sample.
- Production QML changes must be inert on single-screen setups: same geometry, same behaviour.
- Hard rule (spec §3): no feature regression, no crash, no memory leak. The P1 leak gate is the existing `cycles-verdict` (slope ≤ 128 KiB/cycle at N ≥ 10, no growth in the last 10 cycles). It arrives on `main` with Island AI.
- Agents never commit or push and never run `rm -rf`. `agy` turns run serially with `useG1Credits:false`.
- Starting anything on the owner's live desktop (the 24 h sampler, the glass matrix that changes `kwinrc`, installing, restarting `plasmashell`) needs the owner's OK at that moment.

## Review Focus

1. **A popup that already exists moves to another screen:** open on one screen, unplug it or change the layout, then open again. The next open must land on the clicked pill's screen. Owned by Task 8 (`layout-change`).
2. **Screen unplugged or re-plugged while the popup is open or hidden:** no crash and no popup on a dead output. Owned by Task 8 (`hot-unplug`).
3. **A panel that does not span the whole screen:** the popup must still sit at the pill. The code that adds the panel offset reads `panelWin.x`, and no test has covered it. Owned by Task 8 (`short-panel`).
4. **KWin D-Bus unavailable or slow when a banner arrives, or the call ends before KWin answers:** exactly one screen shows a live event, and an ended one never appears. Owned by Task 9 (`test_always_exactly_one_owner`, `test_event_ended_before_answer`).
5. **The machine is suspended during the 24 h run:** the report must not show a false CPU or growth spike across the gap. Owned by Task 2 (`test_gap_starts_segment`).

---

## P0 · Baseline

### Task 1: `/proc` sampler

**Files:**
- Create: `tests/perf/sampler.sh`
- Create: `tests/perf/fixtures/make-fake-proc.sh` (builds a fake `/proc` tree for tests)
- Test: `tests/perf/test_sampler.sh`

**Interfaces:**
- Produces:
  - CLI `tests/perf/sampler.sh --out FILE [--interval SEC=60] [--count N] [--proc-root DIR=/proc] [--gpu-busy FILE]`. Processes in a nested PID namespace are ignored for every role: their `NSpid` line in `status` has more numbers than the sampler's own. So a bench session never mixes with the live desktop, and inside a bench only the bench is seen. `--count` defaults to unlimited. `--gpu-busy` defaults to the first existing `/sys/class/drm/card*/device/gpu_busy_percent` (amdgpu, readable without root), and to none if there is no such file.
  - It appends CSV rows with the header `ts,pid,role,rss_kib,pss_kib,private_dirty_kib,utime,stime,cutime,cstime,main_ticks,render_ticks,threads,fds,forks_total,gpu_busy_pct`.
  - `main_ticks` is utime+stime of the thread whose id equals the pid; `render_ticks` is a running total over all threads named `QSGRenderThread` (`task/*/stat`): the sampler remembers each thread's last value and adds the difference, so the total never falls when a thread ends. Both are filled for `plasmashell` only.
  - `forks_total` counts the whole host, so it is context and never a suite number.
  - One `_system` row per sample carries only `ts`, `forks_total` (from the `processes` line of `<proc-root>/stat`) and `gpu_busy_pct`. `gpu_busy_pct` is empty when there is no GPU file.
  - CPU fields are clock ticks (`getconf CLK_TCK` is written once to `FILE.meta`, together with the kernel release, the screen count and the start time of `plasmashell`, from field 22 of its `stat`).
- Role matching:
  - `comm` == `plasmashell` → `plasmashell`
  - `kwin_wayland` → `kwin`
  - `kdeconnectd` → `kdeconnectd`
  - cmdline contains `continuity/daemon.py` → `continuity`
  - cmdline contains `appmenu_bridge.py` → `appmenu_bridge`
  - basename of the first cmdline element == `macosglass-agent` → `agent` (`comm` is cut to 15 characters, the name has 16)
  - Anything else is ignored.
- Unreadable fields stay empty, the row is kept. `kwin_wayland` has `cap_sys_nice`, so its `smaps_rollup` and `fd/` are not readable by the user, while `stat` and `status` are.

- [ ] **Step 1: Write the failing tests** in `tests/perf/test_sampler.sh`. Each test builds a fake proc root with `make-fake-proc.sh` and runs the sampler with `--count 1 --proc-root "$fake"`.
  - `test_plasmashell_row`: pid 6083, comm `plasmashell`, `VmRSS: 833184 kB`, `smaps_rollup` with `Pss: 700000 kB` and `Private_Dirty: 650000 kB`, a `stat` with utime 9000, stime 1000, cutime 4000, cstime 500, `Threads: 42`, 3 entries in `fd/` and `task/` with 6083 (900 + 100 ticks) and two `QSGRenderThread` threads (300 and 200 ticks) → one row `…,6083,plasmashell,833184,700000,650000,9000,1000,4000,500,1000,500,42,3,,`
  - `test_role_by_cmdline`: pid 1972 comm `python3`, cmdline `/usr/bin/python3\0-B\0/x/continuity/daemon.py` → role `continuity`; pid 6893 cmdline containing `appmenu_bridge.py` → role `appmenu_bridge`.
  - `test_nested_namespace_ignored`: a second `plasmashell` with `NSpid: 7001 12` → one row, for 6083.
  - `test_render_thread_ends`: two samples; one render thread (200 ticks) is gone in the second, the other grew from 300 to 350 → `render_ticks` 500, then 550.
  - `test_two_appmenu_bridges`: two pids with `appmenu_bridge.py` → two rows.
  - `test_unrelated_process_ignored`: pid 50 comm `bash` → no row.
  - `test_system_row`: `stat` contains `processes 123456` → a `_system` row with `forks_total=123456`.
  - `test_gpu_busy_in_system_row`: `--gpu-busy "$fake/gpu_busy_percent"` containing `37` → the `_system` row ends with `,123456,37`.
  - `test_no_gpu_file_leaves_empty`: `--gpu-busy /nonexistent` → the `_system` row ends with `,123456,`, exit code 0, nothing on stderr.
  - `test_unreadable_smaps_keeps_row`: pid 5736 comm `kwin_wayland`, `VmRSS: 174276 kB`, `smaps_rollup` and `fd/` with mode 000 → a `kwin` row with `rss_kib=174276`, `utime`/`stime` filled, and `pss_kib`, `private_dirty_kib` and `fds` empty.
  - `test_process_vanishes_mid_sample`: pid dir without `stat` → row skipped, exit code 0, nothing on stderr.
  - `test_no_child_process_per_sample`: `--count 5 --interval 1` against the real `/proc`, under `strace -f -e trace=clone,clone3,fork,vfork` if `strace` exists (otherwise skipped) → no process is created after the first sample.
  - `test_header_once`: run twice into the same file → exactly one header line.
- [ ] **Step 2: Run** `bash tests/perf/test_sampler.sh` → FAIL (`sampler.sh: No such file`).
- [ ] **Step 3: Implement** `tests/perf/sampler.sh`. Read files with bash builtins and `read`. Parse `stat` fields after the last `)`, because comm may contain spaces. Count fds with a glob array. It waits with `read -rt "$interval"` on a file descriptor that never delivers data, because `sleep` would start a process per sample.
- [ ] **Step 4: Run** `bash tests/perf/test_sampler.sh` → all PASS. Also run `--count 3 --interval 1` against the real `/proc` → 3 sample groups, and `/usr/bin/time` reports ≤ 20 ms CPU per sample.
- [ ] **Step 5: Commit** `git add tests/perf && git commit -m "test(perf): add a /proc sampler for the suite baseline"`

### Task 2: Baseline report

**Files:**
- Create: `tests/perf/report.awk`
- Create: `tests/perf/report.sh` (wrapper: reads `FILE.meta` for `CLK_TCK`, runs the awk)
- Test: `tests/perf/test_report.sh`, fixtures `tests/perf/fixtures/*.csv`

**Interfaces:**
- Consumes: the CSV and `.meta` from Task 1.
- Produces: `tests/perf/report.sh FILE.csv [--warmup-min 30] [--from EPOCH] [--to EPOCH]`. Windows that are already warm, as in Tasks 5 (bench) and 6, are reported with `--warmup-min 0`. `--from`/`--to` keep only rows with `from ≤ ts < to`; this is how one phase or one glass configuration is reported. Warm-up is counted from the first kept row. It prints one `key=value` block per role:
  - `role`, `samples`, `hours`
  - `cpu_mean_pct`: (Δutime+Δstime)/CLK_TCK/Δts × 100
  - `child_cpu_mean_pct`: from Δcutime+Δcstime
  - `main_cpu_mean_pct` and `render_cpu_mean_pct` (`plasmashell` only)
  - `rss_first_kib`, `rss_last_kib`
  - `pd_slope_kib_per_hour`: least squares on `private_dirty_kib` after warm-up, the same estimator as `cycles-verdict` `calc_slope`
  - `pd_growth_kib`
  
  A series is one `(role, pid)` pair. Several pids of one role at the same time (two `appmenu_bridge.py`) are reported one by one, plus a `role=… total=1` block with their sum.

  It also prints `forks_per_min` (whole host) and `gpu_busy_mean_pct` (empty if there are no GPU values) from the `_system` rows. PID changes, such as a restarted `plasmashell`, and gaps longer than 3 sample intervals (suspend) start a new segment, and each segment is reported separately with `segment=N`.

- [ ] **Step 1: Write the failing tests:**
  - `test_cpu_mean`: 61 rows at 60 s, utime +6 ticks per row, CLK_TCK 100 → `cpu_mean_pct=0.10`.
  - `test_slope_after_warmup`: private_dirty flat for 30 min, then +1024 KiB per hour for 10 h → `pd_slope_kib_per_hour` within 1024 ± 1. With `--warmup-min 0` the slope is lower, which proves warm-up is excluded.
  - `test_concurrent_pids_are_not_segments`: two `appmenu_bridge` pids in every sample → two blocks with `segment=1` and one total block.
  - `test_main_and_render_cpu`: main +60 and render +120 ticks per 60 s → `main_cpu_mean_pct=1.00`, `render_cpu_mean_pct=2.00`.
  - `test_child_cpu`: cutime +30 ticks per 60 s → `child_cpu_mean_pct=0.50`.
  - `test_pid_restart_segments`: plasmashell pid changes at row 20 → two blocks `segment=1`, `segment=2`, no negative deltas.
  - `test_gap_starts_segment`: a gap of more than 3 sample intervals between two rows → a new `segment`, and no rate is computed across the gap.
  - `test_forks_per_min`: forks_total +270 per 60 s → `forks_per_min=270.0`.
  - `test_gpu_busy_mean`: `_system` gpu values 10, 20, 30, 40 → `gpu_busy_mean_pct=25.0`. With every value empty → `gpu_busy_mean_pct=`.
  - `test_empty_memory_fields`: a `kwin` series with empty `private_dirty_kib` → `cpu_mean_pct` is reported, `pd_slope_kib_per_hour=` is empty, no awk warning.
  - `test_window_filters_rows`: 100 rows at 10 s with `--from` at row 20 and `--to` at row 50 → `samples=30` for each role.
- [ ] **Step 2: Run** `bash tests/perf/test_report.sh` → FAIL.
- [ ] **Step 3: Implement** `report.awk`/`report.sh`.
- [ ] **Step 4: Run** `bash tests/perf/test_report.sh` → PASS.
- [ ] **Step 5: Commit** `git commit -m "test(perf): report CPU, child CPU and memory slope from sampler CSV"`

### Task 3: UI-thread stall probe

CPU and memory averages did not show the freeze; the length of single UI-thread stalls did.

**Files:**
- Create: `tests/perf/stalls.py`
- Test: `tests/perf/test_stalls.py`

**Interfaces:**
- Produces: `tests/perf/stalls.py --pid PID [--seconds 30] [--min-ms 20]`. It prints one line `seconds=30 stalls=N borderline=B longest_ms=M total_ms=T children=K`, then one `stall at=S.SS ms=M` line per stall.
- Method: read the run time of the main thread from `/proc/PID/task/PID/schedstat` every 5 ms. Consecutive windows in which the thread ran ≥ 80 % of the time form one stall. The length is accurate to about ±5 ms. `borderline` counts stalls of 15–25 ms and 45–55 ms. If a budget verdict depends on a borderline stall, take the sample twice more and use the majority. `children` counts the direct child processes seen in `/proc/PID/task/PID/children`; this is an indicator only, because very short processes and grandchildren are missed.
- Known limit, to be printed by `--help`: a thread that waits (blocking I/O) uses no CPU, so such a stall is not seen.

- [ ] **Step 1: Write the failing tests** (`unittest`, each starts its own helper process):
  - `test_busy_thread_is_reported`: a helper spins for 100 ms every second for 5 s; `--seconds 5` → 4 to 6 stalls, `longest_ms` between 80 and 140.
  - `test_boundaries`: helpers that spin 10, 30, 40 and 60 ms, each run started at a different offset (0 to 4 ms) to the sampling → 10 ms is never a stall, 30 and 40 ms always are and stay below 50, 60 ms is always ≥ 50.
  - `test_borderline_is_marked`: 20 ms and 50 ms spins → every reported stall counts as `borderline`.
  - `test_idle_thread_has_no_stall`: a sleeping helper → `stalls=0 longest_ms=0 total_ms=0`, exit code 0.
  - `test_process_exits_during_sample`: the helper exits after 1 s → exit code 3 and `process ended after` on stderr.
  - `test_children_counted`: the helper starts 3 processes of 100 ms each → `children=3`.
- [ ] **Step 2: Run** `python3 -m unittest tests/perf/test_stalls.py` → FAIL (`stalls.py` missing).
- [ ] **Step 3: Implement** `stalls.py`.
- [ ] **Step 4: Run** the tests → PASS.
- [ ] **Step 5: Commit** `git commit -m "test(perf): measure UI-thread stalls of plasmashell"`

### Task 4: Two-screen bench

**Files:**
- Create: `tests/bench/session.sh`, `tests/bench/bus.conf`, `tests/bench/kwin-windows.js`, `tests/bench/mpris_mock.py`, `tests/bench/README.md`
- Test: `tests/bench/test_session.sh`

**Interfaces:**
- Produces: `tests/bench/session.sh --out DIR [--widgets "island topbar …"|none|all] [--layout stacked|swapped|single] [--driver FILE.qml] [--run SCRIPT]`
  - `--layout stacked` (default) mirrors the owner's machine: `Virtual-1` at `0,0`, scale 1; `Virtual-0` at `0,1080`, scale 1.25, priority 1. `swapped` exchanges the two positions. `single` uses one output.
  - The widgets come from the real installer: copy `plasmoids/`, `shared/`, `scripts/`, `continuity/`, `tests/bench/` and `tests/perf/` from the worktree to `DIR/src`, inject the driver, and only then run `DIR/src/scripts/install.sh` inside the session. Do not use `tests/qml/stage.sh`: it leaves out two widgets and replaces the audio helper.
  - The session makes one top panel per screen with the given widgets, stops `plasmashell`, then starts it again, so that panels load from disk as after a login. It then counts the `com.macosglass.*` widgets on every panel and exits with 2 if one is missing. The return value of `addWidget` proves nothing: it reports success for packages that do not exist.
  - `SCRIPT` runs after that cold start with `BENCH_SHELL_PID` and `BENCH_DIR` set.
  - `--driver` appends the QML file's content before the last `}` of `DIR/src/plasmoids/island/contents/ui/main.qml`. Files in the worktree are never edited. The session waits for the line `DRIVER ready` from every Island before it runs `SCRIPT`.
  - `DIR/windows.log` has one line per event of a `plasmashell` window from `kwin-windows.js`: `t=<ms since epoch> event=added|removed|output|geometry id=<internalId> output=NAME x= y= w= h= layer=`. The popup is destroyed on close at compositor level, so every open gives a new `added` line.
  - `DIR/shell.log` is the shell's stderr. The exit code is 1 if `plasmashell` died.
- Drivers write their lines with the same `t=<ms since epoch>` clock, so an open and its window event can be matched by time.
- `mpris_mock.py`: `org.mpris.MediaPlayer2.benchmock`, `PlaybackStatus=Playing`, a new `xesam:title` every `--track-seconds` (default 180).
- **Isolation (proven in a trial run; all of it is required):**
  ```
  bwrap --ro-bind / / --dev-bind /dev /dev --proc /proc \
    --tmpfs /tmp --tmpfs /run/user/$UID --tmpfs /run/dbus \
    --bind DIR/home "$HOME" --bind DIR DIR \
    --unshare-net --unshare-pid --die-with-parent --setenv XDG_RUNTIME_DIR DIR/run \
    dbus-run-session --config-file=DIR/bus.conf -- kwin_wayland --virtual …
  ```
  - Unset `WAYLAND_DISPLAY`, `DISPLAY`, `DBUS_SESSION_BUS_ADDRESS`, `QT_QPA_PLATFORM` and all `XDG_*_HOME` first.
  - `bus.conf` names no service directory. With the default bus, KDE Connect starts inside the session and announces itself on the network.
  - Start `/usr/libexec/kactivitymanagerd` by hand before `plasmashell`.
  - The continuity daemon needs `aiohttp`, which may be installed only in the user's own site-packages, and those are hidden with the real home. If `python3 -c 'import aiohttp'` finds it below `$HOME`, bind that `site-packages` directory read-only to `DIR/site` and set `PYTHONPATH=DIR/site` for the daemon only.

- [ ] **Step 1: Write the failing tests** in `test_session.sh`:
  - `stacked_layout`: `windows.log` has one panel at `0,0` on `Virtual-1` and one at `0,1080` on `Virtual-0`.
  - `all_widgets_loaded`: `--widgets all` → 12 widgets on 2 panels, and no line in `shell.log` with `macosglass` and `Error`.
  - `missing_widget_fails`: `--widgets "island nosuch"` → exit code 2.
  - `isolated`: a canary file in the real `$HOME`, a canary socket in the real `/run/user/$UID` and `/run/dbus/system_bus_socket` are not visible inside; writing to `/usr` and to the worktree fails; a connection to `127.0.0.1:18765` is refused; `gdbus` lists no `org.kde.kdeconnect` name.
  - `nothing_left`: after exit, no process has `BENCH_DIR=DIR` in its environment, the pid of the live `plasmashell` is unchanged, and no file under the real `~/.local/share/plasma` or `~/.config` is newer than the start of the test.
  - `reports_crash`: a `--run` script that sends `SEGV` to `BENCH_SHELL_PID` → exit code 1.
  - `mpris_mock_changes_track`: with `--track-seconds 1`, two different titles within 3 s.
- [ ] **Step 2: Run** `bash tests/bench/test_session.sh` → FAIL.
- [ ] **Step 3: Implement.** Set `KSCREEN_BACKEND_INPROCESS=1` for `kscreen-doctor`. Give each session its own `--socket` name so sessions can run in parallel.
- [ ] **Step 4: Run** → PASS. One session takes about 25 s; the tests run their sessions in parallel, at most 4 at a time.
- [ ] **Step 5: Commit** `git commit -m "test(bench): run the real shell on two private virtual screens"`

### Task 5: Run the baselines and write the report

**Files:**
- Create: `tests/perf/bench-baseline.sh`, `tests/perf/burst.py`, `tests/perf/frames.awk`
- Test: `tests/perf/test_burst.py`, `tests/perf/test_frames.sh`
- Create: `docs/perf/2026-12-baseline.md` (date set when it runs)

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces:
  - `tests/perf/burst.py --route island|plasma|both [--count 200] [--seconds 10] [--apps N=1] [--pre-existing]`.
    - `island` sends `POST /local/mock` to a `continuity/daemon.py --mock --no-mdns` started in the same session, with `{"kind":"android_notification","uid":4294968000+N,"externalId":"burst-N","title":"perf-burst-NNN","preExisting":…}`. The kind `android` is only a device status update and creates no notification.
    - `plasma` calls `org.freedesktop.Notifications.Notify`, the way KDE Connect's own plugin does. `--apps` spreads the messages over that many application names, because Plasma groups by application.
  - `tests/perf/frames.awk` reads `shell.log` and prints per window `frames=N p95_ms= max_ms=` from the lines `[window 0x…][render thread 0x…] syncAndRender: frame rendered in Nms`. With no such line it prints `frames=0` and exits with 1.
  - `tests/perf/bench-baseline.sh --out DIR`. Per configuration: 60 s warm-up, 60 s idle, 60 s media (`mpris_mock.py`), with `sampler.sh --interval 1` and `stalls.py` in each phase. The table takes main and render CPU from the sampler, reported with `--warmup-min 0`. Spawns are counted in a separate 60 s idle pass per configuration with `strace -f -qq -e trace=execve -p BENCH_SHELL_PID`, which also sees grandchildren such as `pw-dump`. That pass is not used for CPU numbers. `strace` is not installed on the owner's machine: ask the owner to install it first. Configurations: `none`, each of the six widgets alone (`island`, `topbar`, `controlcenter`, `dock`, `notifications`, `visualintelligence`), and the full suite. At most two sessions run at once.
- The bench gives numbers for comparing configurations. Absolute rendering cost comes only from the real machine.

- [ ] **Step 1: Write the failing tests:**
  - `test_burst.py`, `test_island_route_reaches_the_daemon`: against the real `continuity/daemon.py --mock` on a free port with a private config, 200 items in 10 ± 1 s → `/local/state` holds the 12 newest titles.
  - `test_burst.py`, `test_island_consumes_the_burst` (one bench session): both Islands log the final `rev` of the daemon and the same 12 titles.
  - `test_burst.py`, `test_plasma_route`: against a fake `org.freedesktop.Notifications` on a private bus → 200 calls with different titles; with `--apps 20`, 20 different application names.
  - `test_frames.sh`: a fixture log with 100 frames, of which 6 take 40 ms and 1 takes 120 ms → `frames=100 p95_ms=40 max_ms=120`; an empty log → exit code 1.
- [ ] **Step 2: Run** both → FAIL. **Step 3:** implement. **Step 4:** run → PASS.
- [ ] **Step 5 (Claude): attribution.** Run `bench-baseline.sh`. The report lists, per widget: main-thread CPU, render-thread CPU, child CPU, forks per minute, `Private_Dirty`. Expected first result to confirm or refute: with media playing, the Island's visualizer explains most of the render-thread cost.
- [ ] **Step 6 (Claude): growth.** Run `none` and the full suite side by side for 60 min idle. Report `pd_slope_kib_per_hour` for both.
- [ ] **Step 7 (Claude): burst.** With the full suite and `QT_LOGGING_RULES=qt.scenegraph.time.renderloop=true`, run: `island`, `plasma` with 1 app, `plasma` with 20 apps, `both`, and `island --pre-existing`. Run the two `plasma` cases with the Notification Center closed, open, and open with a group expanded. For each: p95 and maximum frame time, the longest stall, and RSS and `Private_Dirty` every 10 s for 5 min after the burst.
- [ ] **Step 8 (Claude, owner's OK first): 24 h on the real machine.**
  ```bash
  systemd-run --user --unit=suite-perf-sampler -p RuntimeMaxSec=90000 "$PWD/tests/perf/sampler.sh" --interval 60 --out "$HOME/.local/state/macos-plasma-suite/perf/baseline.csv"
  ```
  Start it within 5 min of a fresh login or shell start, so that the 1 h sample is valid. It runs 25 h: 30 min of warm-up and at least 24 h of measurement. Run `stalls.py` for 30 s at 1 h, 4 h and 24 h of shell uptime. The 24 h budget needs one segment of at least 24 h after warm-up. Any restart of `plasmashell` or suspend splits the segment, so the run is repeated. Nothing else on this plan touches the live desktop until the run has ended.
- [ ] **Step 9 (Claude):** write `docs/perf/2026-12-baseline.md`: the table per widget, suite minus stock, the growth pair, both bursts, the 24 h block with the three stall samples, and whether the freeze hotfix also removed the memory growth. Astra reviews it and returns a ranked P2 hit-list (≤ 10 items, each with evidence and expected gain). Three candidates go in from the review, all in `plasmoids/notifications/contents/ui`: the cards that `clockTickTimer` updates every second while the panel is closed (`main.qml`), the `Repeater` in `NotificationCenterContent.qml`, and `recount()` over the ungrouped model in `NotificationsController.qml`.
- [ ] **Step 10: Commit** `git commit -m "docs(perf): record the suite baseline and the P2 hit-list"`

### Task 6: Liquid Glass matrix (real machine, spec D10)

**Files:**
- Create: `tests/perf/glass-matrix.sh`
- Test: `tests/perf/test_glass_matrix.sh` (puts stub `kwriteconfig6`, `kreadconfig6` and `qdbus-qt6` first on `PATH`; the two config stubs really read and change the fixture file, and all stubs log their arguments)

**Interfaces:**
- Consumes:
  - `sampler.sh --interval 1 --gpu-busy …` (Task 1)
  - `report.sh --from --to` (Task 2)
  - `mpris_mock.py` (Task 4)
- Produces: `tests/perf/glass-matrix.sh --out DIR [--kwinrc FILE=$HOME/.config/kwinrc] [--seed N]`. It writes:
  - `DIR/samples.csv`
  - `DIR/windows.csv` (`config,scenario,from,to`)
  - `DIR/ratings.csv` (`config,label,rating`)
  - `DIR/order.txt`
- Configurations (exact):

  | Id | `[Effect-blur] BlurStrength` | `[Effect-blurplus] BlurMenus` / `BlurDecorations` |
  |---|---|---|
  | `G0` | 14 | true / true (today) |
  | `G1` | 10 | true / true |
  | `G2` | 8 | true / true |
  | `G3` | 14 | false / false |
  | `G4` | 10 | false / false |

  All other keys stay unchanged.
- Per configuration:
  1. Write the keys with `kwriteconfig6 --file <kwinrc>`.
  2. Reload every loaded effect whose id starts with `blur`. The ids come from `qdbus-qt6 org.kde.KWin /Effects org.kde.kwin.Effects.loadedEffects`, and each is reloaded with `…reconfigureEffect <id>`.
  3. Wait 5 s.
  4. Run three scenarios:
     - `idle`: 120 s
     - `visualizer`: 120 s, with `mpris_mock.py` playing
     - `popup`: 60 s. The script tells the owner: "Click the Island pill to open and close it 10 times now."
  5. Ask the owner for a smoothness rating from 1 to 5.
- **Blind A/B:**
  - The configurations run in a shuffled order (`--seed`).
  - The owner only ever sees `Config #1…#5`. No owner-facing line contains `BlurStrength`, `blurplus` or a `G` id.
  - The mapping is written to `order.txt`, which is read only after all the ratings are in.
- **Safety:** the matrix runs for about 25 min, and the owner or Plasma may change other KWin settings meanwhile. So the script restores its three keys, never the whole file.
  - Before the first write it saves, for `BlurStrength`, `BlurMenus` and `BlurDecorations`, the old value or "absent" to `DIR/original.txt`, and a full copy to `DIR/kwinrc.backup` for manual recovery.
  - Before every write it compares each key with the value it wrote last (at the start: the original). If a key differs, someone else changed it: the script stops the experiment, writes nothing more and runs the cleanup.
  - One cleanup function, run exactly once by a `trap` on `EXIT INT TERM`, handles each key: if the current value is the one the script wrote last, it puts the old value back (`kwriteconfig6 --delete` if it was absent). If someone else changed the key meanwhile, it leaves it and prints a warning. Then it reloads the blur effects and ends the experiment.
  - The script refuses to start if `DIR/kwinrc.backup` already exists.
  - A failed write or reload stops the experiment and runs the cleanup.

- [ ] **Step 1: Write the failing tests:**
  - `test_each_config_applied_and_reloaded`: with all scenario durations set to 0 through the test-only env `GLASS_MATRIX_FAST=1`, the stub log shows the five key sets, and a reconfigure follows every set.
  - `test_restores_keys_on_exit`: the fixture file really differs from the original during the run, and equals it afterwards, for a key that existed and for one that was absent.
  - `test_keeps_unrelated_edits`: another key is changed during the second configuration → it survives the restore.
  - `test_conflict_between_configurations`: `BlurStrength` is changed by someone else after configuration 2 → configuration 3 is never written, the foreign value stays, the other two keys are restored, a warning is printed, the exit code is non-zero.
  - `test_write_fails_midway`: the second of the three writes fails → the first key is restored too.
  - `test_restores_on_signal`: `INT` and `TERM` during the second configuration → the keys are restored, the cleanup ran once, no third configuration starts, the exit code is non-zero.
  - `test_failed_write_stops` and `test_failed_reload_stops`: the stub returns 1 → keys restored, exit code non-zero.
  - `test_refuses_existing_backup`: a pre-existing `DIR/kwinrc.backup` → exit code 2, `kwinrc` untouched.
  - `test_blind_labels_hide_config_ids`: the captured stdout has no `BlurStrength`, `blurplus` or `G[0-4]`.
  - `test_ratings_mapped_back`: fed the ratings `5 4 3 2 1` on stdin → `ratings.csv` has five rows, each with its real `G` id, and the ids agree with `order.txt`.
- [ ] **Step 2: Run** `bash tests/perf/test_glass_matrix.sh` → FAIL.
- [ ] **Step 3: Implement** `glass-matrix.sh`.
- [ ] **Step 4: Run** `bash tests/perf/test_glass_matrix.sh` → PASS.
- [ ] **Step 5 (Claude, owner's OK first, owner at the keyboard, only after the 24 h run of Task 5 has ended):** run `tests/perf/glass-matrix.sh --out "$HOME/.local/state/macos-plasma-suite/perf/glass-$(date +%F)"`. Afterwards compare the three keys with `original.txt` to confirm the restore.
- [ ] **Step 6 (Claude):** append a "Liquid Glass" section to `docs/perf/2026-12-baseline.md`:
  - per configuration and scenario: `gpu_busy_mean_pct`, `kwin` `cpu_mean_pct`, the owner's rating
  - the cheapest configuration rated the same as `G0`
  
  Astra adds the glass items to the P2 hit-list:
  - the default strength
  - a fixed blur region during the morph
  - no blur for hidden or off-screen surfaces
  - the `blurplus` scope
- [ ] **Step 7: Commit** `git commit -m "test(perf): measure the Liquid Glass blur matrix on real hardware"`

### Task 7: UI/UX audit (no code changes)

**Files:**
- Create: `docs/ux/2026-12-review.md` and `docs/ux/2026-12/*.png`

**Interfaces:**
- Consumes: the bench (Task 4).
- Produces: a ranked list for phase P2U. Each item has an id `UX-NN`, the widget, a screenshot, what is wrong, the proposed change, the effort (S/M/L) and the risk.

- [ ] **Step 1 (Claude): screenshots.** Take every popup, settings page, empty state and error state of the six widgets, on both bench screens (scale 1 and 1.25), light and dark, English and Vietnamese. If the bench cannot take a screenshot, ask the owner before capturing the real desktop.
- [ ] **Step 2 (Claude and Neon, separately):** check each screen against this list:
  - text contrast ≥ 4.5:1 on the glass, measured over a light and a dark wallpaper
  - click targets ≥ 24 × 24 logical px
  - keyboard: every control reachable, focus visible, Esc closes
  - no cut-off or overlapping text in Vietnamese at scale 1.25
  - loading, empty, error and "service not running" states say what to do next
  - the same radius, spacing, font size and icon size for the same role in all widgets
  - animations follow the system animation speed, including "off" (`AnimationDurationFactor=0`)
- [ ] **Step 3 (Claude):** merge both lists, drop anything without a screenshot or a measured value, and rank by how often a user meets it.
- [ ] **Step 4:** the owner marks each item do, later or no. Only "do" items enter the P2U plan.
- [ ] **Step 5: Commit** `git commit -m "docs(ux): audit the suite's screens"`

---

## P1 · Multi-screen

### Task 8: Open the popup on the clicked screen on first use

Cause (spec §2): the popup window has no position, so its first show moves it to the screen that contains `0,0`.

**Files:**
- Modify: `plasmoids/island/contents/ui/IslandMorphWindow.qml` (`openFromAnchor`)
- Create: `tests/bench/drivers/open_popup.qml`, `tests/bench/leak.sh`
- Test: `tests/bench/test_popup_screen.sh`

**Interfaces:**
- Consumes: `session.sh` (Task 4).
- Produces:
  - `openFromAnchor(targetScreen, …)` keeps its signature. Right after `morphWin.screen = targetScreen` it sets `morphWin.x = targetScreen.virtualX` and `morphWin.y = targetScreen.virtualY`.
  - `resolvePanelScreen()` is not changed. Its first branch reads `compactInstance.Window.window.screen`, which a `PanelView` does not have, so it never runs in a panel. It is harmless there.
  - `open_popup.qml`: calls `root.openTab("media")` on the instance of the screen named in `BENCH_OPEN_ON` 5 s after start, closes it 2 s later and opens it again 2 s after that. Before each open it logs `OPEN n pill=<centre x in panel coordinates>`.
  - `tests/bench/leak.sh --cycles N --driver FILE`: reads `Private_Dirty` 1 s after every cycle and prints `slope_kib_per_cycle=` (least squares, first 5 cycles dropped) and `last10_growth_kib=`. PASS means slope ≤ 128 and last-10 growth ≤ 128.

- [ ] **Step 1: Write the failing test** `test_popup_screen.sh`. It reads the popup's output and geometry from `windows.log`, never from QML. Every `OPEN n` must be followed by its own new `added` line of a layer-9 window, and the test uses the last geometry of that `id`; an older line never counts. Cases:
  - `first-open-lower` (stacked, open on `Virtual-0`): the first popup is on `Virtual-0`, at `y ≥ 1080`.
  - `first-open-upper` (stacked, open on `Virtual-1`).
  - `first-open-swapped` (swapped, open on the lower screen, `Virtual-1`).
  - `centred-on-pill`: panel x + pill centre and popup centre differ by ≤ 1 logical px, for each of the cases above.
  - `short-panel`: a right-aligned panel of 600 px with the pill in it. Expected left edge: `max(0, min(screenW − popupW, round(pillCentre − popupW / 2)))`, the formula of `openFromAnchor`, with `pillCentre` in screen coordinates taken from the panel's geometry in `windows.log`.
  - `single`: one output; geometry identical to the one recorded from today's code (store the numbers in the test).
  - `layout-change`: open and close on `Virtual-0`, exchange the two positions with `kscreen-doctor`, open again → on `Virtual-0`.
  - `hot-unplug`: `kscreen-doctor output.Virtual-0.disable` with the popup open, and again with it hidden, then enable → same `plasmashell` pid, no window on a dead output, next open correct.
- [ ] **Step 2: Run** `bash tests/bench/test_popup_screen.sh` → `first-open-lower` and `first-open-swapped` FAIL with the popup on the screen at `0,0`. The other cases may pass already; report each result.
- [ ] **Step 3: Implement** the two assignments.
- [ ] **Step 4: Run** → all cases PASS. If `short-panel`, `layout-change` or `hot-unplug` still fails, that is a separate defect: Neon finds its cause with superpowers:systematic-debugging before anyone changes code.
- [ ] **Step 5 (Claude): repeat.** 20 cold starts on `Virtual-0` and 20 on `Virtual-1`, in 4 parallel sessions → 40/40.
- [ ] **Step 6 (Claude): leak gate.** If the Island AI harness is on `main`: `CYCLES=15 prep-cycles … morph` and `cycles-verdict` → PASS. `prep-variant` patches `main.qml` by exact text; if a patch no longer matches, update it in the same commit. If this task ships earlier as a hotfix, run `leak.sh --cycles 30` on the code before and after the change instead: both numbers are reported, and the new one must PASS.
- [ ] **Step 7 (Claude, owner's OK first): real machine.** Install the Island, then 10 cold starts, each followed by a click on the `eDP-1` pill → 10/10.
- [ ] **Step 8: Commit** `git commit -m "fix(island): open the popup on the clicked screen on first use"`

### Task 9: Banners and calls on one screen only

At any moment exactly one Island is the owner (spec §5). A single shared owner needs no bookkeeping per event: a late or lost answer can only leave the previous owner in place, so an event is never shown twice and never lost.

**Files:**
- Create: `plasmoids/island/contents/ui/ActiveScreen.js` (`.pragma library`)
- Create: `plasmoids/island/contents/ui/ActiveOutput.qml`
- Modify: `plasmoids/island/contents/ui/main.qml`, `IslandCompact.qml`
- Not modified: `ContinuityController.qml`, `LiveActivityController.qml`. They keep the true state of calls and banners, so the call controls in the popup keep working on both screens and expiry stays in one place.
- Test: `tests/qml/tst_ActiveOutput.qml`, `tests/qml/tst_CompactOwner.qml`, `tests/bench/test_banner_screen.sh`

**Interfaces:**
- `ActiveScreen.js`: one copy for all Islands of the shell (proven for `CommandSlots.js`; the bench test checks it again). It uses `Map` and `Set` only.
  - A participant is `{screenName, isPrimary, canShow, onOwner(isOwner), ask(n)}`. `join(p) → id`, `update(id, {screenName, isPrimary, canShow})`, `leave(id)`.
  - `refresh(id)`: an event started on that Island. With one participant, or while a query is open, it does nothing. Otherwise it opens query number `n` and calls that participant's `ask(n)`.
  - `finish(n, outputName)`: ignored unless `n` is the open query. It closes the query, remembers `outputName` and chooses the owner.
  - Choice of owner: only participants with a non-empty `screenName` and `canShow` count. First the one on `outputName`, else the primary one, else the one that joined first. If none counts, the owner stays as it is, or the one that joined first takes over if the owner has left. The first to join is the owner from the start.
  - `join`, `update` and `leave` choose again at once from the remembered `outputName`. If the Island that ran the open query leaves, the query ends as `finish(n, "")`.
  - `onOwner` is called only when the value changes for that participant, the loser first.
- `ActiveOutput.qml`, exactly one per Island:
  - `property string screenName`, `property bool isPrimary`, `property bool canShow`, `property int timeoutMs: 300`, `readonly property bool isOwner`, `function eventStarted()`
  - `property var askKWin: function(resolve, reject)`. The default makes one `SessionBus.asyncCall(message, resolve, reject)` to `org.kde.KWin /KWin org.kde.KWin.activeOutputName`. Use the three-argument form: the one-argument form returns a reply object that would have to be destroyed.
  - The two callbacks capture only the number `n` and call `ActiveScreen.finish`. They never refer to the QML object, so an answer that arrives after its destruction is harmless.
  - Its only timer runs while its own query is open and calls `finish(n, "")`. It never polls. `Component.onDestruction` leaves.
- `main.qml`:
  - `screenName` is the name of the screen that matches `root.screenGeometry`, or empty if none matches or the pill is not in a visible window. It does not use `resolvePanelScreen()`, which falls back to the first screen.
  - `isPrimary` is `Plasmoid.containment.screen === 0`; `canShow` is `Plasmoid.configuration.enableLiveActivityModule`.
  - It calls `eventStarted()` when an incoming call, a phone banner or a live banner starts. Task 10 adds the other events.
- `IslandCompact` gets `property bool isOwner: true`. `activeActivities` contains `call`, `continuity_banner` and `banner` only while `isOwner`. Otherwise, while one of the three is live, the pill shows a 5 px dot in the accent colour of that event. There is no such indicator today. If the pill is auto-hidden, it stays hidden.
- Accepted: if the user has changed screens since the last event, the new event can appear on the old screen for the few milliseconds until KWin answers.

- [ ] **Step 1: Write the failing tests** in `tst_ActiveOutput.qml`, with two `ActiveOutput` instances (`eDP-1` primary, `HDMI-A-1`) and `askKWin` replaced:
  - `test_active_output_owns`: KWin answers `"HDMI-A-1"` → it owns, `eDP-1` does not.
  - `test_one_query_for_both`: both call `eventStarted()` in the same tick → `askKWin` ran once.
  - `test_always_exactly_one_owner`: 300 random steps with a fixed seed (events, answers in any order, late answers, errors, timeouts, `canShow` and `screenName` changes) → after every step exactly one of the two is owner.
  - `test_timeout` and `test_error`: no answer, or a rejected one → the primary owns within 400 ms.
  - `test_late_answer_ignored`: the answer to query 1 arrives while query 2 is open → no change.
  - `test_not_eligible`: KWin answers `"HDMI-A-1"`, whose Island has `canShow: false` or an empty `screenName` → `eDP-1` owns.
  - `test_owner_destroyed` and `test_asker_destroyed`: the other one owns; the late answer changes nothing and logs no error.
  - `test_single_instance_never_asks`.
  - `test_nothing_left_behind`: create an `ActiveOutput` in a `Loader`, start an event, destroy it before the answer, 200 times → 200 destructions counted, no participant left except the fixed two, no open query, no running timer.
- [ ] **Step 2: Write the failing tests** in `tst_CompactOwner.qml`: a live call with `isOwner: false` → `primaryKind !== "call"` and the dot is visible; the call ends → no dot; `isOwner: true` → exactly today's list; `isOwner` changes during a call → the call moves in or out.
  - `test_event_ended_before_answer`: a call starts and ends, then KWin answers → no pill shows a call or a dot.
- [ ] **Step 3: Write the failing bench test** `test_banner_screen.sh`. The driver logs `owner=` and `dot=` of both Islands every 200 ms.
  - Focus a window on one screen, send one `android_notification` and one `android_call` → one owner, on that screen; one dot, on the other. The same after focusing the other screen.
  - Disable the owner's output during the call → the remaining Island owns it, and there is no dot.
  - After the events end, there is no dot.
- [ ] **Step 4: Run** all three → FAIL.
- [ ] **Step 5: Implement.**
- [ ] **Step 6: Run** all three, plus all of `tests/qml` → PASS on both styles, 0 `QWARN`.
- [ ] **Step 7: Commit** `git commit -m "fix(island): show banners and calls on the active screen only"`

### Task 10: Continuous animations on one screen only

**Files:**
- Modify: `plasmoids/island/contents/ui/IslandCompact.qml` (the three `Animation.Infinite` blocks: call dot, privacy dot, media visualizer), `main.qml`
- Test: `tests/qml/tst_CompactAnimationOwner.qml`

**Interfaces:**
- Consumes: the one `ActiveOutput` and `isOwner` (Task 9). No second instance: a call on one screen and an animation on the other would break spec §5.
- `main.qml` also calls `eventStarted()` when playback starts, when the track changes while playing, and when a privacy activity starts. P5 replaces this with the daemon's event-driven active output.
- `IslandCompact` gets `readonly property bool animating` (true while any of the three blocks runs). Each block adds `&& compactRoot.isOwner` to its `running` condition.
- **Resting state:** when an animation stops, its item goes to a fixed value: visualizer bars to height 7 (today a stopped bar keeps the height it had, and the binding rests at `modelData.hi`), both dots to opacity 1.0.

- [ ] **Step 1: Write the failing tests:**
  - `test_visualizer_rests_when_not_owner`: media playing, then `isOwner` false → `animating === false`, every bar at height 7. Back to true → `animating === true`, and the heights change within 500 ms.
  - `test_privacy_dot_rests_when_not_owner`: the same, resting at opacity 1.0.
  - `test_call_dot_rests_when_not_owner`.
  - `test_starts_as_not_owner`: created with media already playing and `isOwner` false → never animates.
  - `test_setting_off_unchanged`: `animateVisualizer` false → height 7, as today.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** all of `tests/qml` → PASS on both styles, 0 `QWARN`.
- [ ] **Step 5 (Claude): bench.** Media playing with the Island on both screens: the driver logs `animating` of both instances every second for 60 s → exactly one is true. Then a call arrives after the focus moved to the other screen → the call and all animation move there, still exactly one. On `single`: always true, and `askKWin` never runs. Render-thread CPU before and after goes into the P1 section of `docs/perf/2026-12-baseline.md`.
- [ ] **Step 6: Commit** `git commit -m "perf(island): run continuous animations only on the active screen"`

### Task 11: Accept P1 as a whole

Tasks 9 and 10 add callbacks, timers and shared state after the leak gate of Task 8, so the gates run again on the finished branch.

**Files:**
- Create: `tests/bench/drivers/p1_cycles.qml`
- Modify: `docs/perf/2026-12-baseline.md` (P1 section), `CHANGELOG.md`

- [ ] **Step 1 (Claude): leak gate.** `leak.sh --cycles 40` with `p1_cycles.qml`; one cycle is popup open and close on both screens, one phone banner, one call that ends before KWin answers, one track change. Every tenth cycle also disables and enables `Virtual-0`. → PASS. Then the Island AI harness as in Task 8, Step 6 → PASS.
- [ ] **Step 2 (Claude): object check.** After the run, the driver logs the participants (2), open queries (0) and running timers of `ActiveOutput` (0). `test_nothing_left_behind` covers destroyed instances.
- [ ] **Step 3 (Claude): memory before and after.** The same 40 cycles on `main` and on the branch, side by side → `Private_Dirty` at the end differs by less than 10 MiB, and the slope of the branch is not higher than that of `main` by more than 32 KiB per cycle.
- [ ] **Step 4 (Claude): regression.** All of `tests/qml` on both styles, `tests/bench/test_popup_screen.sh`, `test_banner_screen.sh`, the Island AI panel tests → PASS. No line with `macosglass` and `Error` in any `shell.log`.
- [ ] **Step 5:** Astra reviews the whole P1 diff for leaks and performance, Neon reviews the code. Fix findings with TDD, then repeat Steps 1–4.
- [ ] **Step 6 (Claude, owner's OK first): real machine.** Back up the installed Island, install the branch, restart Plasma. Check: 10/10 first opens on the clicked screen, one banner, one animated pill, `stalls.py` for 30 s with no stall ≥ 50 ms, and no crash in the journal after one hour.
- [ ] **Step 7:** superpowers:verification-before-completion, then `git commit -m "docs(perf): record the P1 acceptance"`.
