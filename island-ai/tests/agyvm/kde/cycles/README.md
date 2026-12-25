# Island AI open/close cycle harness

Measures total **`plasmashell` private memory (`Private_Dirty`, fallback `Anonymous`)** across repeated open/stream/collapse/release cycles inside a disposable Fedora 43 KDE KVM snapshot. Because metrics are read from `/proc/<plasmashell-pid>/smaps_rollup` and `/proc/<plasmashell-pid>/smaps`, every figure covers all of `plasmashell` (KDE shell, Qt scene graph, allocator arenas, and the Island plasmoid), not only the AI panel.

> **Why `Private_Dirty` instead of `PSS`:** At ~300 s guest uptime, another KDE process starts sharing large libraries (`libLLVM`, `libQt6ShaderTools`, `libjxl`, `libQt6Core`, `libtaskmanager`), dropping `plasmashell` `Pss_File` by ~6.7–7.7 MiB while `Rss` and `Private_Dirty` do not decrease. `cycles-verdict` therefore judges on `Private_Dirty` (fallback `Anonymous`), prints `PSS` strictly as informational reference, and falls back to `PSS` with an explicit note only on older status logs that lack `SMAPS` lines.

## Prerequisites

- Non-root host account with writable `/dev/kvm`, `qemu-system-x86_64`, `isoinfo`, `cpio`, `blkid`, `go`, `python3`, `awk`, and `>= 7864320 KiB` `MemAvailable` (`>= 2097152 KiB` reserve while running).
- The pinned Fedora 43 KDE Live ISO (`sha256: 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab`, same pin as `../interactive/run.sh`).
- An `ISLAND43` guest raw disk image built by `../../../baseline/render/prepare43.sh` (used with `snapshot=on`, never modified).
- A writable staging directory `WORK_DIR` (created per run).

`prep-cycles` stages the plasmoid from this repository, copies the files of the tab, as [`files.txt`](../../../../ui/files.txt) names them, from `island-ai/ui/` (override with `--qml-dir` / `QML_DIR`, a folder of the tab with a `files.txt` of its own), and builds the guest broker binary from `island-ai/tests/agyvm` using the `guestcycle` build tag (`guest_panel_test.go`, `TestGuestPanel`). It fails loudly if any of those named files is missing.

## Commands

Set paths once:

```bash
HARNESS=island-ai/tests/agyvm/kde/cycles
WORK=/path/to/work-dir
DISK=/path/to/guest.raw
ISO=/path/to/Fedora-KDE-Live-43.iso
```

### CYCLES=15 (morph and popup)

```bash
CYCLES=15 "$HARNESS/prep-cycles" --work "$WORK" morph
CYCLES=15 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=15 "$HARNESS/cycles-verdict" "$WORK/status"

CYCLES=15 "$HARNESS/prep-cycles" --work "$WORK" popup
CYCLES=15 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=15 "$HARNESS/cycles-verdict" "$WORK/status"
```

### CYCLES=40 (morph and popup)

```bash
CYCLES=40 "$HARNESS/prep-cycles" --work "$WORK" morph
CYCLES=40 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=40 "$HARNESS/cycles-verdict" "$WORK/status"

CYCLES=40 "$HARNESS/prep-cycles" --work "$WORK" popup
CYCLES=40 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=40 "$HARNESS/cycles-verdict" "$WORK/status"
```

### Attachments and voice clips

`prep-cycles --attach` adds a stage to every cycle. After the third answer it attaches an image, a PDF, a text file and a second image, records a clip of about 0.7 s, opens and closes the `＋` menu, the folder popup, the model menu, the `@` list and the settings menu, then removes all five items and leaves the tab.

```bash
CYCLES=40 "$HARNESS/prep-cycles" --work "$WORK" --attach morph
CYCLES=40 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=40 "$HARNESS/cycles-verdict" "$WORK/status"
```

The broker stages real files under `$XDG_RUNTIME_DIR/island-ai`. The microphone and the model list are fixtures: `fake-record` writes noise, so this run says nothing about PipeWire (use `../interactive/run.sh ... voice` for that). A cycle takes about 20 s instead of 12 s.

### Stored conversations

`prep-cycles --history` (not with `--attach`) asks whether the Island grows when the history is used. The guest script stores 200 conversations once, before the baseline, each with four answers (about 40 KiB of Markdown with lists and code blocks). The broker is started again every cycle on the same folder, without a worker and with no agent turn. A cycle opens the AI tab, opens "Lịch sử", scrolls through all 200 rows and back, opens the row menu once, opens another conversation and waits until its blocks stand, then closes and releases as every cycle does.

```bash
CYCLES=40 "$HARNESS/prep-cycles" --work "$WORK" --history morph
CYCLES=40 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=40 "$HARNESS/cycles-verdict" "$WORK/status"
```

Each cycle logs `QA_HISTORY <cycle> rows=<n> blocks=<n> menu=<0|1> left=<0|1>`; a stuck one adds `stuck: step=...` with the state of the tab. In the VM a cycle takes about 18 s, some 5 s longer than a plain one (3 cycles in both views: 92 s a run), so 40 cycles take about 13 minutes. With `CYCLES=3` the slope covers two points only, so take such a run as a check of the harness, not of the memory.

### Diagnostic variants

`prep-variant` calls `prep-cycles` and applies one reversible QML patch and/or `plasmashell` systemd environment drop-in (`overlay/fixture/plasmashell.env`, installed into `/run/systemd/user/plasma-plasmashell.service.d/99-island-variant.conf` by `vm-cycles` and verified from `/proc/<pid>/environ` by `guest-cycles`):

- Baseline/ablation variants: `notab`, `nostream`, `unload`, `plaintext`, `staticrender`, `prewarm`, `resize` (one-shot cycle 1), `resize-cycles` (every cycle resizes `min -> 600x800 -> min` five times, waiting 2 frames per step, and logs `QA_RESIZE_CYCLE <cycle> steps=10`)
- Private-memory isolation variants:
  - `empty-ai`: opens the AI tab with an empty 350 px `Item` instead of `TrialChat.qml` (isolates window/Wayland-shm resize cost from chat cost).
  - `renderloop-basic`: sets `QSG_RENDER_LOOP=basic` (isolates threaded `QSGRenderThread` per-thread glibc arena and render-thread pools).
  - `malloc-trim`: sets `MALLOC_ARENA_MAX=2`, `MALLOC_MMAP_THRESHOLD_=131072`, `MALLOC_TRIM_THRESHOLD_=131072` (isolates glibc `[anon]` arena retention vs live allocations).
  - `qv4-tune`: sets `QV4_FORCE_INTERPRETER=1` and runs double `gc()` + `window.releaseResources()` at release (isolates QV4 JIT + deferred JS/QML chunk & scene-graph retention).
  - `nodf-text`: sets `QML_DISABLE_DISTANCEFIELD=1` and `Text.NativeRendering` / `TextEdit.NativeRendering` on panel text (isolates distance-field glyph atlases and DF shaders).
  - `lazy-panel`: defers `AgentPanel` behind a `Loader` until first transcript content arrives (idle `smoke: false`; pair with `nostream` to isolate `AgentPanel` instantiation cost).

Example:

```bash
CYCLES=15 "$HARNESS/prep-variant" --work "$WORK" empty-ai morph
CYCLES=15 "$HARNESS/vm-cycles" --work "$WORK" --disk "$DISK" --iso "$ISO"
CYCLES=15 "$HARNESS/cycles-verdict" "$WORK/status"
```

## Reading `guest-cycles` and `cycles-verdict` output

`guest-cycles` emits `SMAPS <cycle> <stage> uptime=... Rss=... Pss=... Anon=... File=... Shmem=... PrivDirty=... Anonymous=...` (median of 5 samples 1 s apart for `base`, median of 3 samples 0.25 s apart for `closed` / `released`) plus `PSS_BASE` / `PSS_CYCLE`, and emits `MAP` (top 25 mappings by `Pss`) and `MAP_PRIV` (top 15 mappings by `Private_Dirty`, preserving `/memfd:<name>`) at `0 base` and `released` cycles `1`, `15`, `20`, and `N`.

All primary `cycles-verdict` values are KiB of total `plasmashell` `Private_Dirty` (or `Anonymous` if `PrivDirty` is absent; `Pss` fallback with a note on legacy logs without `SMAPS`):

- `verdict_metric`: `Private_Dirty` (default), or `Anonymous` / `Pss` fallback (each with `metric_note`).
- `baseline_kib`: baseline before cycle 1 (after a non-AI warmup open/collapse).
- `cycle1_released_kib`, `cycle1_step_kib`: released private memory after cycle 1 and its step from baseline.
- `released_<N-2>_<N>_median_kib`, `level_delta_kib`, `peak_delta_kib`: final-3 released median, its delta from `baseline_kib`, and peak released delta over `1..N`. **Informational only** (Decision 5, 2026-12-21: the old `10240 KiB` budget no longer fails a run). Values with `level_delta_kib > 20480` emit `WARN_LEVEL=over_20480` (and `WARN`).
- `released_delta_kib`, `released_delta_limit_kib` (with `released_delta_limit_note=informational_only`), `released_delta_warn_kib`, `max_released_delta_kib` / `max_released_delta_cycle`: retained legacy names for the same informational level/peak metrics.
- `released_delta_vs_c1_kib`: post-warmup drift from cycle 1 released to the final-3 median.
- `max_closed_delta_kib` / `max_closed_delta_cycle`: peak closed delta (while the AI tab is still active in the hidden window) over cycles `1..N`.
- `closed_<N-2>_<N>_median_kib`, `closed_minus_released_kib`: final-3 closed median and memory dropped on switching off AI + `gc()`.
- `slope_2_<N>_kib_per_cycle`, `closed_slope_2_<N>_kib_per_cycle`: whole-run OLS slopes (cycles `2..N`).
- `slope_<N/2>_<N>_kib_per_cycle`, `closed_slope_<N/2>_<N>_kib_per_cycle`: last-half OLS slopes printed when `N >= 20`.
- `slope_<N-9>_<N>_kib_per_cycle`, `slope_last10_kib_per_cycle`, `closed_slope_<N-9>_<N>_kib_per_cycle`, `closed_slope_last10_kib_per_cycle`, `verdict_last10_window`: last-10 OLS slopes (cycles `N-9..N`, printed and checked when `N >= 12`).
- `verdict_slope_window`: primary slope window checked against `slope_limit_kib_per_cycle` (`128 KiB/cycle` for `N >= 10`, `256` below `10`). Uses `N/2..N` when `N >= 20`, otherwise `2..N`. A run fails only on growth (primary or last-10 window exceeding the limit on `released` or `closed`), running pollers at collapse (`max_pollers_at_closed > 0`), or missing baseline/cycle/poller samples. Plateaus that settle before `N/2` pass; a large step inside `N/2..N` (e.g. +5 MiB at cycle 25) fails the half-run slope because a 40-cycle run cannot distinguish it from a stepwise leak.
- `pss_info`, `pss_*`: informational PSS reference metrics (including `pss_file_delta_kib` to spot shared-library sharing shifts); never used for the pass/fail verdict when `SMAPS` lines are present.
- `session_missing`, `session_locked_cycles`, `display_off_cycles`: from the `SESSION <cycle> locked=<no|yes|unknown> dpms=<On|...>` line printed after every `released` stage. Any cycle without `locked=no dpms=On` fails the run, because the panel was not on screen. `vm-cycles` turns off auto-lock, dimming and display-off in the guest. **Runs from before 22 December 2026 have no such line and were locked from about cycle 18 on (Plasma locks after 5 minutes), so their second-half slopes do not count.**
- `attach_incomplete_cycles`, `staging_missing`, `staging_left_cycles`: only for `--attach` runs. A run fails when a cycle did not reach 5 items, 5 popups and 0 items left (`QA_ATTACH`), when its `STAGING <cycle> files=N` line is missing, or when a staged file was left behind. A stuck cycle prints the tab state after `stuck:`.
- `history_incomplete_cycles`: only for `--history` runs. A run fails when a cycle did not log `rows=200`, `blocks` above 0, `menu=1` and `left=0` without `stuck:`.
- `poller_samples`, `max_pollers_at_closed`: count of running `Timer` / `FrameAnimation` objects inside `aiTrialLoader.item` when collapsed. Must be `0` on every cycle.

The names `kernel`, `initrd` and `baseinit` in `WORK_DIR` belong to `vm-cycles`: it makes them from the ISO for each run, over any file of that name, and removes them (about 1 GB) when it ends, also after a failure or a signal. `status` stays.

Without a VM: `./prep_history_test.sh` (without `--history` the staged files are those of `BASE=<revision>`, default `d75d632`, the commit that brought the layer rule of `IslandMorphWindow.qml`), `./vm_cycles_test.sh` (stand-in programs), and `ISLAND_QMLTESTRUNNER=<qmltestrunner> ./history_test.sh` (the driver, the tab and a broker per cycle; about 1 minute).

Run `./verdict_test.sh` to verify `cycles-verdict` against the synthetic fixtures in `testdata/`.

Run `./overlay_test.sh` to verify that `../../../../ui/overlay-ui.sh`, the Island patches of `../interactive/run.sh` and `prep-cycles`, applies to this tree and stops with a message when an anchor is gone.
