# Suite performance P0 (baseline) + P1 (multi-screen) · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> In this repository the plan runs through the existing orchestration:
> - Gemini Helium xhigh writes the RED test and the code.
> - Gemini Neon xhigh debugs (Task 4) and reviews.
> - GPT 6.3 Astra high (`codex`, fallback Claude Opus 5.5 high) reviews for performance and leaks.
> - Claude confirms RED and GREEN, runs KVM and the real machine, and commits.
>
> P1 uses superpowers:systematic-debugging: **no fix before the root cause is proven.**

**Goal:**
- Record a trustworthy performance baseline of the suite (P0).
- Make the Island popup always open on the clicked pill's screen, with banners and continuous animations on one screen only (P1).

**Architecture:**
- **P0** adds a dependency-free sampler (`/proc` reader, CSV) and an awk report, both unit-tested against a fake `/proc`. It then runs them for 24 h on the owner's machine and in KVM, comparing stock Plasma with Plasma + suite.
- **P0** also measures a Liquid Glass blur matrix on the real machine (spec D10), using GPU busy, `kwin_wayland` CPU and a blind smoothness rating by the owner. The VM renders in software, so glass is not measured there.
- **P1** first proves the wrong-screen root cause with a permanent, off-by-default logging category. It then moves screen and anchor decisions into a pure JS library (`ScreenPolicy.js`) covered by `qmltestrunner`, and fixes the morph window according to the proven cause. Banner/animation ownership is decided per event from KWin's `activeOutputName`.

**Tech Stack:**
- bash + awk (P0 tools)
- Qt 6.10 Quick Test (`qmltestrunner`, offscreen, Basic/Fusion), Plasma 6.7.6, `org.kde.layershell`, `org.kde.plasma.workspace.dbus`
- the Fedora 43 KVM harness in `island-ai/tests/agyvm/kde/cycles/`
- Go + `github.com/godbus/dbus/v5` (already in `island-ai/go.mod`) for the in-guest MPRIS mock

**Spec:** [`docs/superpowers/specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§2 findings, §5 multi-screen rules, §7 budgets, §8 gates).

## Global Constraints

- Start only after Island AI is merged to `main`. Branch `perf/p0-baseline` for Tasks 1–3b and `perf/p1-multiscreen` for Tasks 4–7, each in its own worktree (superpowers:using-git-worktrees).
- Tests live under the repo-level `tests/`, never inside `plasmoids/*`, because the plasmoid directories are installed as-is.
- QML tests run in the disposable Fedora 43 test environment exactly as `island-ai/README.md` describes:
  `QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QUICK_CONTROLS_STYLE=<Basic|Fusion> dbus-run-session -- qmltestrunner -input <file>`
  Both styles must pass with 0 `QWARN`.
- Shell tools target bash ≥ 5 and POSIX awk (gawk-compatible). They need no root and add no runtime dependency to the suite.
- The sampler must cost ≤ 0.1 % of one core at a 60 s interval: it only reads `/proc` and spawns no child process per sample.
- Production QML changes must be inert on single-screen setups: same geometry, same behaviour.
- The logging category name is `macosglass.island.screen`, off by default (`defaultLogLevel: LoggingCategory.Warning`). Enable it with `QT_LOGGING_RULES="macosglass.island.screen.debug=true"`.
- Hard rule (spec §3): no feature regression, no crash, no memory leak. The P1 leak gate is the existing `cycles-verdict` (slope ≤ 128 KiB/cycle at N ≥ 10, no growth in the last 10 cycles).
- Agents never commit or push and never run `rm -rf`. `agy` turns run serially with `useG1Credits:false`.
- Starting anything on the owner's live desktop (24 h sampler unit, the glass matrix that changes `kwinrc`, restarting `plasmashell`) needs the owner's OK at that moment.

## Review Focus

1. **Panel window not yet mapped on the first open** (`compactInstance.Window.window` or its `screen` is null): the popup must still pick the clicked screen, never `screens[0]`. Owned by Task 4 (`test_null_panel_screen_uses_containment_geometry`).
2. **Screens reported in a different order** (`Qt.application.screens[0]` is the secondary): the choice must not depend on order. Owned by Task 4 (`test_order_independent`).
3. **Mixed scale with vertical stacking** (1.0 above, 1.25 below at `y=1080`): the anchor must be computed in the target screen's local logical coordinates, with no 1080 px or scale offset. Owned by Task 4 (`test_anchor_local_to_target_screen`).
4. **Screen unplugged or re-plugged while the popup is hidden or open:** there must be no stale `QScreen` reference, no crash and no popup on a dead output. Owned by Task 5 (Step 6, hot-unplug VM check).
5. **KWin D-Bus unavailable or slow when a banner arrives:** exactly one screen (the primary) shows it, with no duplicate and no lost banner. Owned by Task 6 (`test_banner_dbus_failure_falls_back_to_primary`, `test_banner_timeout_falls_back_to_primary`).

---

## P0 · Baseline

### Task 1: `/proc` sampler

**Files:**
- Create: `tests/perf/sampler.sh`
- Create: `tests/perf/fixtures/make-fake-proc.sh` (builds a fake `/proc` tree for tests)
- Test: `tests/perf/test_sampler.sh`

**Interfaces:**
- Produces:
  - CLI `tests/perf/sampler.sh --out FILE [--interval SEC=60] [--count N] [--proc-root DIR=/proc] [--gpu-busy FILE]`. `--count` defaults to unlimited. `--gpu-busy` defaults to the first existing `/sys/class/drm/card*/device/gpu_busy_percent` (amdgpu, readable without root), and to none if there is no such file.
  - It appends CSV rows with the header `ts,pid,role,rss_kib,pss_kib,private_dirty_kib,utime,stime,cutime,cstime,threads,fds,forks_total,gpu_busy_pct`.
  - One `_system` row per sample carries only `ts`, `forks_total` (from the `processes` line of `<proc-root>/stat`) and `gpu_busy_pct`. `gpu_busy_pct` is empty when there is no GPU file.
  - CPU fields are clock ticks (`getconf CLK_TCK` is written once to `FILE.meta`, together with the hostname-free kernel release and the screen count).
- Role matching:
  - `comm` == `plasmashell` → `plasmashell`
  - `kwin_wayland` → `kwin`
  - `kdeconnectd` → `kdeconnectd`
  - cmdline contains `continuity/daemon.py` → `continuity`
  - cmdline contains `appmenu_bridge.py` → `appmenu_bridge`
  - `comm` == `macosglass-agent` → `agent`
  - Anything else is ignored.

- [ ] **Step 1: Write the failing tests** in `tests/perf/test_sampler.sh`. Each test builds a fake proc root with `make-fake-proc.sh` and runs the sampler with `--count 1 --proc-root "$fake"`.
  - `test_plasmashell_row`: pid 6083, comm `plasmashell`, `VmRSS: 833184 kB`, `smaps_rollup` with `Pss: 700000 kB` and `Private_Dirty: 650000 kB`, a `stat` with utime 9000, stime 1000, cutime 4000, cstime 500, `Threads: 42`, 3 entries in `fd/` → one row `…,6083,plasmashell,833184,700000,650000,9000,1000,4000,500,42,3,`
  - `test_role_by_cmdline`: pid 1972 comm `python3`, cmdline `/usr/bin/python3\0-B\0/x/continuity/daemon.py` → role `continuity`; pid 6893 cmdline containing `appmenu_bridge.py` → role `appmenu_bridge`.
  - `test_unrelated_process_ignored`: pid 50 comm `bash` → no row.
  - `test_system_row`: `stat` contains `processes 123456` → a `_system` row with `forks_total=123456`.
  - `test_gpu_busy_in_system_row`: `--gpu-busy "$fake/gpu_busy_percent"` containing `37` → the `_system` row ends with `,123456,37`.
  - `test_no_gpu_file_leaves_empty`: `--gpu-busy /nonexistent` → the `_system` row ends with `,123456,`, exit code 0, nothing on stderr.
  - `test_process_vanishes_mid_sample`: pid dir without `smaps_rollup` → row skipped, exit code 0, nothing on stderr.
  - `test_header_once`: run twice into the same file → exactly one header line.
- [ ] **Step 2: Run** `bash tests/perf/test_sampler.sh` → FAIL (`sampler.sh: No such file`).
- [ ] **Step 3: Implement** `tests/perf/sampler.sh`. Read files with bash builtins and `read`. Parse `stat` fields after the last `)`, because comm may contain spaces. Count fds with a glob array. The script loops with `sleep "$interval"`.
- [ ] **Step 4: Run** `bash tests/perf/test_sampler.sh` → all PASS. Also run `--count 3 --interval 1` against the real `/proc` → 3 sample groups, and `/usr/bin/time` reports ≤ 20 ms CPU per sample.
- [ ] **Step 5: Commit** `git add tests/perf && git commit -m "test(perf): add a /proc sampler for the suite baseline"`

### Task 2: Baseline report

**Files:**
- Create: `tests/perf/report.awk`
- Create: `tests/perf/report.sh` (wrapper: reads `FILE.meta` for `CLK_TCK`, runs the awk)
- Test: `tests/perf/test_report.sh`, fixtures `tests/perf/fixtures/*.csv`

**Interfaces:**
- Consumes: the CSV and `.meta` from Task 1.
- Produces: `tests/perf/report.sh FILE.csv [--warmup-min 30] [--from EPOCH] [--to EPOCH]`. `--from`/`--to` keep only rows with `from ≤ ts < to`; this is how one phase or one glass configuration is reported. Warm-up is counted from the first kept row. It prints one `key=value` block per role:
  - `role`, `samples`, `hours`
  - `cpu_mean_pct`: (Δutime+Δstime)/CLK_TCK/Δts × 100
  - `child_cpu_mean_pct`: from Δcutime+Δcstime
  - `rss_first_kib`, `rss_last_kib`
  - `pd_slope_kib_per_hour`: least squares on `private_dirty_kib` after warm-up, the same estimator as `cycles-verdict` `calc_slope`
  - `pd_growth_kib`
  
  It also prints `forks_per_min` and `gpu_busy_mean_pct` (empty if there are no GPU values) from the `_system` rows. PID changes, such as a restarted `plasmashell`, start a new segment, and each segment is reported separately with `segment=N`.

- [ ] **Step 1: Write the failing tests:**
  - `test_cpu_mean`: 61 rows at 60 s, utime +6 ticks per row, CLK_TCK 100 → `cpu_mean_pct=0.10`.
  - `test_slope_after_warmup`: private_dirty flat for 30 min, then +1024 KiB per hour for 10 h → `pd_slope_kib_per_hour` within 1024 ± 1. With `--warmup-min 0` the slope is lower, which proves warm-up is excluded.
  - `test_child_cpu`: cutime +30 ticks per 60 s → `child_cpu_mean_pct=0.50`.
  - `test_pid_restart_segments`: plasmashell pid changes at row 20 → two blocks `segment=1`, `segment=2`, no negative deltas.
  - `test_forks_per_min`: forks_total +270 per 60 s → `forks_per_min=270.0`.
  - `test_gpu_busy_mean`: `_system` gpu values 10, 20, 30, 40 → `gpu_busy_mean_pct=25.0`. With every value empty → `gpu_busy_mean_pct=`.
  - `test_window_filters_rows`: 100 rows at 10 s with `--from` at row 20 and `--to` at row 50 → `samples=30` for each role.
- [ ] **Step 2: Run** `bash tests/perf/test_report.sh` → FAIL.
- [ ] **Step 3: Implement** `report.awk`/`report.sh`.
- [ ] **Step 4: Run** `bash tests/perf/test_report.sh` → PASS.
- [ ] **Step 5: Commit** `git commit -m "test(perf): report CPU, child CPU and memory slope from sampler CSV"`

### Task 3: Run the baselines and write the report

**Files:**
- Create: `tests/perf/vm/prep-perf`, `tests/perf/vm/guest-perf`, `tests/perf/vm/mprismock/main.go`, `tests/perf/vm/README.md`
- Create: `docs/perf/2026-12-baseline.md` (date set when it runs)

**Interfaces:**
- Consumes: Tasks 1–2; boot code of `island-ai/tests/agyvm/kde/cycles/vm-cycles` (`-device virtio-vga`, snapshot disk).
- Produces:
  - `prep-perf --work DIR --variant stock|suite`. It stages the guest. `stock` installs nothing from this repo. `suite` runs `scripts/install-suite.sh` non-interactively and starts `continuity/daemon.py --mock`.
  - `guest-perf` runs inside the guest and keeps this exact timeline:
    1. 30 min warm-up
    2. 60 min idle
    3. 30 min media: `mprismock` exposes `org.mpris.MediaPlayer2.perfmock` with `PlaybackStatus=Playing` and a track change every 3 min
    4. burst: 200 `POST /local/mock` with `{"kind":"android", …}` over 10 s, sequential titles `perf-burst-NNN`
    5. 10 min cool-down
  
  The sampler runs at `--interval 10` for the whole timeline. Phase boundaries are written to `phases.log` as `ts phase`.

- [ ] **Step 1:** Helium implements `mprismock` (godbus; properties `PlaybackStatus`, `Metadata` with `xesam:title`, `mpris:length`; a `Seeked` signal is not needed) and adds a Go test `TestMetadataChangesOnTrackSwitch` in `tests/perf/vm/mprismock/main_test.go`. RED → GREEN with `go test ./tests/perf/vm/mprismock/`.
- [ ] **Step 2:** Helium writes `prep-perf`/`guest-perf`. They reuse `vm-cycles` boot by calling it with a staged guest script. If `vm-cycles` cannot take a custom guest script, copy only its qemu invocation into `prep-perf` and mark the copied range with a comment naming the source lines.
- [ ] **Step 3 (Claude):** run `stock` and `suite` once each in KVM and collect the CSV files and `phases.log`. Run `report.sh` per phase.
- [ ] **Step 4 (Claude, owner's OK first):** start the 24 h real-machine sampler as a user unit. It runs in the background during P1.
  ```bash
  systemd-run --user --unit=suite-perf-sampler tests/perf/sampler.sh --interval 60 --out "$HOME/.local/state/macos-plasma-suite/perf/baseline.csv"
  ```
  Stop it after 24 h with `systemctl --user stop suite-perf-sampler`.
- [ ] **Step 5 (Claude):** write `docs/perf/2026-12-baseline.md`:
  - a table per phase and per variant: CPU %, child CPU %, RSS, Private_Dirty slope, forks per minute
  - suite overhead = suite − stock
  - the real-machine 24 h block
  
  If heaptrack is available in the guest (`dnf install heaptrack` as guest root), add one heaptrack capture of `plasmashell` during the burst phase. Astra reviews the report and returns a ranked P2 hit-list (≤ 10 items, each with evidence and expected gain).
- [ ] **Step 6: Commit** `git commit -m "docs(perf): record the suite baseline and the P2 hit-list"`

### Task 3b: Liquid Glass matrix (real machine, spec D10)

**Files:**
- Create: `tests/perf/glass-matrix.sh`
- Test: `tests/perf/test_glass_matrix.sh` (puts stub `kwriteconfig6`, `kreadconfig6` and `qdbus-qt6` first on `PATH`; the stubs log their arguments)

**Interfaces:**
- Consumes:
  - `sampler.sh --interval 1 --gpu-busy …` (Task 1)
  - `report.sh --from --to` (Task 2)
  - `mprismock` (Task 3)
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
     - `visualizer`: 120 s, with `mprismock` playing
     - `popup`: 60 s. The script tells the owner: "Click the Island pill to open and close it 10 times now."
  5. Ask the owner for a smoothness rating from 1 to 5.
- **Blind A/B:**
  - The configurations run in a shuffled order (`--seed`).
  - The owner only ever sees `Config #1…#5`. No owner-facing line contains `BlurStrength`, `blurplus` or a `G` id.
  - The mapping is written to `order.txt`, which is read only after all the ratings are in.
- **Safety:**
  - The script copies `kwinrc` to `DIR/kwinrc.backup` before the first write.
  - A `trap` on `EXIT INT TERM` restores the file byte for byte and reloads the blur effects.
  - The script refuses to start if `DIR/kwinrc.backup` already exists, so it never overwrites a backup.

- [ ] **Step 1: Write the failing tests:**
  - `test_each_config_applied_and_reloaded`: with all scenario durations set to 0 through the test-only env `GLASS_MATRIX_FAST=1`, the stub log shows the five key sets, and a reconfigure follows every set.
  - `test_restores_kwinrc_on_exit`: afterwards the fake `kwinrc` is byte-identical to the original (`cmp`).
  - `test_restores_on_sigint`: send `INT` during the second configuration → the file is restored and the exit code is non-zero.
  - `test_refuses_existing_backup`: a pre-existing `DIR/kwinrc.backup` → exit code 2, `kwinrc` untouched.
  - `test_blind_labels_hide_config_ids`: the captured stdout has no `BlurStrength`, `blurplus` or `G[0-4]`.
  - `test_ratings_mapped_back`: fed the ratings `5 4 3 2 1` on stdin → `ratings.csv` has five rows, each with its real `G` id, and the ids agree with `order.txt`.
- [ ] **Step 2: Run** `bash tests/perf/test_glass_matrix.sh` → FAIL.
- [ ] **Step 3: Implement** `glass-matrix.sh`.
- [ ] **Step 4: Run** `bash tests/perf/test_glass_matrix.sh` → PASS.
- [ ] **Step 5 (Claude, owner's OK first, owner at the keyboard):** run `tests/perf/glass-matrix.sh --out "$HOME/.local/state/macos-plasma-suite/perf/glass-$(date +%F)"`. Afterwards `cmp` the backup against `~/.config/kwinrc` to confirm the restore.
- [ ] **Step 6 (Claude):** append a "Liquid Glass" section to `docs/perf/2026-12-baseline.md`:
  - per configuration and scenario: `gpu_busy_mean_pct`, `kwin` `cpu_mean_pct`, the owner's rating
  - the cheapest configuration rated the same as `G0`
  
  Astra adds the glass items to the P2 hit-list:
  - the default strength
  - a fixed blur region during the morph
  - no blur for hidden or off-screen surfaces
  - the `blurplus` scope
- [ ] **Step 7: Commit** `git commit -m "test(perf): measure the Liquid Glass blur matrix on real hardware"`

---

## P1 · Multi-screen

### Task 4: Prove the root cause and add the pure screen policy

**Files:**
- Modify: `plasmoids/island/contents/ui/main.qml` (logging only in Steps 1–3)
- Modify: `plasmoids/island/contents/ui/IslandMorphWindow.qml` (logging only in Steps 1–3)
- Create: `plasmoids/island/contents/ui/ScreenPolicy.js` (`.pragma library`)
- Create: `tests/island/vm/vm-screens` (KVM with `-device virtio-vga,max_outputs=2`)
- Test: `tests/island/tst_ScreenPolicy.qml`

**Interfaces:**
- Produces, from `ScreenPolicy.js`. A screen is a plain object `{name, virtualX, virtualY, width, height, devicePixelRatio}`; a real `QScreen` has these fields too.
  - `pickScreen(screens, panelScreen, containmentRect) → screen|null`
    1. `panelScreen`, if it is in `screens` (matched by `name`).
    2. Otherwise the screen containing the centre of `containmentRect` (global logical coordinates).
    3. Otherwise `null`. **Never `screens[0]`.** The caller then defers the open by one frame and retries once.
  - `anchorFor(screen, panelWinPos, pillPoint, pillSize) → {pillCenterX, pillTopY, screenW}` in `screen`-local logical px. `panelWinPos` may be global (`≥ screen.virtualY`) or local. The function normalises both.
  - `shouldShowBanner(ownScreenName, activeOutputName, ownIsPrimary) → bool`: true iff `activeOutputName !== ""` and the two names are equal, or `activeOutputName === ""` and `ownIsPrimary`.

- [ ] **Step 1 (Neon, debugging): instrument.**
  - Add `LoggingCategory { id: screenLog; name: "macosglass.island.screen"; defaultLogLevel: LoggingCategory.Warning }` in `main.qml`.
  - Log with `console.debug(screenLog, …)` at these points:
    - every branch taken in `resolvePanelScreen()`
    - the values used in `measureCompactAnchor()`
    - `morphWin.screen.name` before and after `visible = true`
    - `onScreenChanged` (old → new)
    - `anchorTopY`/`anchorLeftX`/`lastScreenW` at the first frame
  - No behaviour change.
- [ ] **Step 2 (Claude): reproduce on KVM.**
  1. Boot `vm-screens` with two heads.
  2. In the guest, run: `kscreen-doctor output.Virtual-1.position.0,0 output.Virtual-2.position.0,1080 output.Virtual-2.scale.1.25 output.Virtual-2.priority.1`. This mirrors the owner's layout.
  3. 10 times: restart `plasmashell`, then click the pill on `Virtual-2` once.
  4. Record which output the popup lands on with a KWin script that prints the `output.name` and `frameGeometry` of the plasmashell windows in `workspace.stackingOrder`.
  
  If the layer surface is not listed there, or the second head stays disconnected with `-display none`, use per-output `spectacle` screenshots instead, or move this step to the owner's machine with the owner's OK.
- [ ] **Step 3 (Neon): root-cause report** with log evidence, mapped to exactly one row, or a new row with its own evidence:

  | Hypothesis | Evidence that confirms it | Fix used in Task 5 |
  |---|---|---|
  | H1: `resolvePanelScreen()` falls back to geometry/`screens[0]` on the first open | The log shows the fallback branch with the wrong screen | Use `pickScreen()`, and defer one frame on `null` |
  | H2: the layer surface was already created on the default output before `morphWin.screen` was set | The log shows the correct target before show, but the surface lands on the other output; `onScreenChanged` fires after show | Create `IslandMorphWindow` lazily (Component with `screen` as an initial property) on the first open. Destroy and recreate the hidden window whenever the target screen differs |
  | H3: the right screen, but anchor offsets computed in another screen's coordinates | Correct output, popup shifted by about `virtualY` or the scale ratio | Use `anchorFor()` only |

  Claude confirms the evidence before Task 5 starts.
- [ ] **Step 4: Write the failing tests** `tests/island/tst_ScreenPolicy.qml` (`TestCase`, importing `../../plasmoids/island/contents/ui/ScreenPolicy.js`). Fixture screens:
  - `HDMI = {name:"HDMI-A-1", virtualX:0, virtualY:0, width:1920, height:1080, devicePixelRatio:1}`
  - `EDP = {name:"eDP-1", virtualX:0, virtualY:1080, width:2458, height:1536, devicePixelRatio:1.25}`

  Tests:
  - `test_panel_screen_wins`: `pickScreen([HDMI,EDP], EDP, rect on HDMI)` → `EDP`.
  - `test_null_panel_screen_uses_containment_geometry`: `pickScreen([HDMI,EDP], null, {x:0,y:1080,width:2458,height:32})` → `EDP`.
  - `test_order_independent`: the same call with `[EDP,HDMI]` and with `[HDMI,EDP]` → `EDP` both times.
  - `test_never_falls_back_to_first`: `pickScreen([HDMI,EDP], null, null)` → `null`.
  - `test_stale_panel_screen_ignored`: `panelScreen = {name:"DP-9", …}`, which is not in the list → resolved by geometry.
  - `test_anchor_local_to_target_screen`: `anchorFor(EDP, {x:0,y:1080}, {x:1200,y:3}, {width:68,height:24})` → `{pillCenterX:1234, pillTopY:3, screenW:2458}`. The same call with local `{x:0,y:0}` gives the same result.
  - `test_banner_active_output`: `shouldShowBanner("eDP-1","eDP-1",true)` → true, and `("HDMI-A-1","eDP-1",false)` → false.
  - `test_banner_fallback_primary`: `("eDP-1","",true)` → true, and `("HDMI-A-1","",false)` → false.
- [ ] **Step 5: Run** `qmltestrunner -input tests/island/tst_ScreenPolicy.qml` (Basic and Fusion) → FAIL (`ScreenPolicy.js` missing).
- [ ] **Step 6: Implement** `ScreenPolicy.js`.
- [ ] **Step 7: Run** → PASS on both styles, 0 `QWARN`.
- [ ] **Step 8: Commit** (Claude) `git commit -m "fix(island): add a tested screen policy and screen logging"`

### Task 5: Fix the morph window from the proven cause

**Files:**
- Modify: `plasmoids/island/contents/ui/main.qml`
- Modify: `plasmoids/island/contents/ui/IslandMorphWindow.qml`
- Test: `tests/island/tst_MorphScreenHost.qml` (a stub host, because `org.kde.layershell` is unavailable offscreen, following `tst_AiResizeHost.qml`)

**Interfaces:**
- Consumes: `pickScreen`, `anchorFor` (Task 4), and the root-cause row from Task 4 Step 3.
- Produces: `main.qml` functions `resolvePanelScreen()` and `measureCompactAnchor()` keep their names and return shapes, but delegate to `ScreenPolicy.js`. Under H2 there is one new function, `ensureMorphWindow(targetScreen) → IslandMorphWindow`, the only place that creates or destroys the window. Every former `morphOverlay.` use goes through it or a `morphOverlay` property that it keeps updated.

- [ ] **Step 1: Write the failing tests** in `tst_MorphScreenHost.qml`:
  - `test_first_open_uses_clicked_screen`: the host holds two fake screens. The panel screen is `null` on the first call and `EDP` afterwards. The first open targets `EDP`, and no window is ever created with `HDMI`.
  - `test_recreate_when_screen_differs_while_hidden` (H2 only): opening on `EDP`, closing, then opening from an `HDMI` pill → the old window is destroyed. Check it with `Component.onDestruction` counters: created 2, destroyed 1, alive 1.
  - `test_no_recreate_same_screen`: 20 open/close cycles on `EDP` → created 1.
  - `test_single_screen_unchanged`: with one screen, the geometry (`anchorLeftX`, `anchorTopY`, width, height) equals the values captured from today's code for the five tabs. Store the expected numbers in the test.
- [ ] **Step 2: Run** → FAIL. Claude pastes the RED lines into the turn log.
- [ ] **Step 3: Implement** the fix for the confirmed row of the Task 4 table. Under H2, the `IslandMorphWindow` declaration in `main.qml` becomes a `Component` that is instantiated by `ensureMorphWindow()`. Bindings that read `morphOverlay.*` (`popupSettled`, `fileDialogOpen`, `visible`, `isExpanded`) must tolerate `null` before the first open.
- [ ] **Step 4: Run** `tst_MorphScreenHost.qml`, `tst_ScreenPolicy.qml`, `tst_AiResizeHost.qml` and `tst_AiResizeModel.qml` → PASS, 0 `QWARN`.
- [ ] **Step 5 (Claude): KVM verification.** Repeat the Task 4 Step 2 protocol 20 times from cold start → 20/20 on `Virtual-2`, popup centre within 1 px of the pill centre. Then 20 times on `Virtual-1` → 20/20.
- [ ] **Step 6 (Claude): hot-unplug check.** In `vm-screens`, run `kscreen-doctor output.Virtual-2.disable` with the popup open, then again with it hidden, then re-enable. There must be no crash (`plasmashell` pid unchanged), no popup on a dead output, and the next open lands on the clicked screen.
- [ ] **Step 7 (Claude): leak gate.** Run `CYCLES=15 prep-cycles … morph` and `cycles-verdict` → PASS (spec §7). Under H2, also run 15 cycles that alternate screens, so that each cycle recreates the window → PASS.
- [ ] **Step 8 (Claude, owner's OK first): real machine.** Run 10 cold starts (`systemctl --user restart plasma-plasmashell`), each followed by a click on the `eDP-1` pill → 10/10.
- [ ] **Step 9: Commit** `git commit -m "fix(island): open the morph popup on the clicked screen on first use"`

### Task 6: Banners on one screen only

**Files:**
- Create: `plasmoids/island/contents/ui/ActiveOutput.qml`
- Modify: `plasmoids/island/contents/ui/main.qml`, `ContinuityController.qml`, `LiveActivityController.qml`
- Test: `tests/island/tst_ActiveOutput.qml` (uses a fake `org.kde.KWin` service on the private `dbus-run-session` bus, implemented as a small Go test helper `tests/island/kwinmock/main.go` using godbus)

**Interfaces:**
- Consumes: `shouldShowBanner` (Task 4).
- Produces `ActiveOutput.qml`:
  - `Item { property string ownScreenName; property bool ownIsPrimary; signal decided(var token, bool show); function query(token) }`
  - `query()` makes one `SessionBus.asyncCall` to `org.kde.KWin /KWin org.kde.KWin.activeOutputName`, with a 300 ms timeout. It emits `decided(token, shouldShowBanner(...))` exactly once per token. On a D-Bus error or timeout it emits with `activeOutputName = ""`.
  - It never polls.
- `ownIsPrimary` = `Plasmoid.containment.screen === 0`.
- `ownScreenName` = the `name` of the panel window's screen.

- [ ] **Step 1: Write the failing tests:**
  - `test_banner_shows_on_active_output` (mock returns `"eDP-1"`, own `eDP-1`) → `show=true`.
  - `test_banner_hidden_on_other_output` → `show=false`.
  - `test_banner_dbus_failure_falls_back_to_primary` (no mock on the bus) → primary `true`, other `false`.
  - `test_banner_timeout_falls_back_to_primary` (mock sleeps 1 s) → decided within 400 ms, primary `true`.
  - `test_one_decision_per_token`: a late reply after the timeout does not emit a second time.
  - `test_burst_one_call_per_banner`: 50 `query()` calls → the mock counts ≤ 50 calls, and no timer remains running afterwards.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** `ActiveOutput.qml`, then gate the banner display in `ContinuityController`/`LiveActivityController` on `decided(...).show`. The "dot on the pill" for the non-showing screen reuses the existing unread indicator in `IslandCompact.qml`. Do not add a new visual.
- [ ] **Step 4: Run** → PASS, 0 `QWARN`.
- [ ] **Step 5: Commit** `git commit -m "fix(island): show phone and live banners on the active screen only"`

### Task 7: Continuous animations on one screen only

**Files:**
- Modify: `plasmoids/island/contents/ui/IslandCompact.qml` (the three `Animation.Infinite` blocks at the call dot, the privacy dot and the media visualizer), `main.qml`
- Test: `tests/island/tst_CompactAnimationOwner.qml`

**Interfaces:**
- Consumes: `ActiveOutput.query` (Task 6).
- Produces: `IslandCompact` gets a `property bool ownsActivity: true`. Each infinite animation adds `&& compactRoot.ownsActivity` to its `running` condition.
- `main.qml` sets `ownsActivity` from `ActiveOutput` decisions taken at these events only: playback start, track change, call start, privacy activity start, and any banner. P5 replaces this with the daemon's event-driven active output (spec §11).
- When `ownsActivity` is false, the visualizer bars rest at height 7, which is today's non-animated height.

- [ ] **Step 1: Write the failing tests:**
  - `test_visualizer_stops_when_not_owner`: playing media with `ownsActivity:false` → the bar animations' `running === false` and the heights are 7.
  - `test_visualizer_runs_when_owner`.
  - `test_single_screen_always_owner`: with one screen, `ownsActivity` stays true and no D-Bus call is made.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** all `tests/island/tst_*.qml` → PASS.
- [ ] **Step 5 (Claude):** with media playing in `vm-screens` for 10 min, `kwin_wayland` CPU (from `tests/perf/sampler.sh`) is lower than the P0 media phase on 2 heads. Record both numbers in the P1 section of `docs/perf/2026-12-baseline.md`.
- [ ] **Step 6 (Claude):** request an Astra review of the whole P1 diff for leaks and performance, and a Neon code review. Fix findings with TDD. Finish with superpowers:verification-before-completion.
- [ ] **Step 7: Commit** `git commit -m "perf(island): run continuous animations only on the active screen"`
