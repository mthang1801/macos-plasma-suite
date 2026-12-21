# Island AI open/close cycle harness

Measures total **`plasmashell` private memory (`Private_Dirty`, fallback `Anonymous`)** across repeated open/stream/collapse/release cycles inside a disposable Fedora 43 KDE KVM snapshot. Because metrics are read from `/proc/<plasmashell-pid>/smaps_rollup` and `/proc/<plasmashell-pid>/smaps`, every figure covers all of `plasmashell` (KDE shell, Qt scene graph, allocator arenas, and the Island plasmoid), not only the AI panel.

> **Why `Private_Dirty` instead of `PSS`:** At ~300 s guest uptime, another KDE process starts sharing large libraries (`libLLVM`, `libQt6ShaderTools`, `libjxl`, `libQt6Core`, `libtaskmanager`), dropping `plasmashell` `Pss_File` by ~6.7–7.7 MiB while `Rss` and `Private_Dirty` do not decrease. `cycles-verdict` therefore judges on `Private_Dirty` (fallback `Anonymous`), prints `PSS` strictly as informational reference, and falls back to `PSS` with an explicit note only on older status logs that lack `SMAPS` lines.

## Prerequisites

- Non-root host account with writable `/dev/kvm`, `qemu-system-x86_64`, `isoinfo`, `cpio`, `blkid`, `go`, `python3`, `awk`, and `>= 7864320 KiB` `MemAvailable` (`>= 2097152 KiB` reserve while running).
- The pinned Fedora 43 KDE Live ISO (`sha256: 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab`, same pin as `../interactive/run.sh`).
- An `ISLAND43` guest raw disk image built by `../../../baseline/render/prepare43.sh` (used with `snapshot=on`, never modified).
- A writable staging directory `WORK_DIR` (created per run).

`prep-cycles` stages the plasmoid from this repository, copies `TrialChat.qml` and `AgentPanel.qml` from `../interactive/` (override with `--qml-dir` / `QML_DIR`), and builds the guest broker binary from `island-ai/tests/agyvm` using the `guestcycle` build tag (`guest_panel_test.go`, `TestGuestPanel`).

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

### Diagnostic variants

`prep-variant` calls `prep-cycles` and applies one reversible QML patch and/or `plasmashell` systemd environment drop-in (`overlay/fixture/plasmashell.env`, installed into `/run/systemd/user/plasma-plasmashell.service.d/99-island-variant.conf` by `vm-cycles` and verified from `/proc/<pid>/environ` by `guest-cycles`):

- Baseline/ablation variants: `notab`, `nostream`, `unload`, `plaintext`, `staticrender`, `prewarm`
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

- `verdict_metric`: `Private_Dirty` (default), `Anonymous` (fallback), or `Pss` (legacy logs only, with `metric_note`).
- `baseline_kib`: baseline before cycle 1 (after a non-AI warmup open/collapse).
- `cycle1_released_kib`, `cycle1_step_kib`: released private memory after cycle 1 and its step from baseline.
- `released_<N-2>_<N>_median_kib`, `released_delta_kib`: median of the final 3 released readings and its delta from `baseline_kib`. Must be `<= 10240 KiB`; values above `20480 KiB` emit `WARN`.
- `released_delta_vs_c1_kib`: post-warmup drift from cycle 1 released to the final-3 median.
- `max_released_delta_kib` / `max_released_delta_cycle`: peak released delta over cycles `1..N` and where it occurred.
- `max_closed_delta_kib` / `max_closed_delta_cycle`: peak closed delta (while the AI tab is still active in the hidden window) over cycles `1..N`.
- `closed_<N-2>_<N>_median_kib`, `closed_minus_released_kib`: final-3 closed median and memory dropped on switching off AI + `gc()`.
- `slope_2_<N>_kib_per_cycle`, `closed_slope_2_<N>_kib_per_cycle`: whole-run OLS slopes (cycles `2..N`).
- `slope_<N/2>_<N>_kib_per_cycle`, `closed_slope_<N/2>_<N>_kib_per_cycle`: last-half OLS slopes printed when `N >= 20`.
- `verdict_slope_window`: slope window checked against `slope_limit_kib_per_cycle` (`128 KiB/cycle` for `N >= 10`, `256` below `10`). Uses `N/2..N` when `N >= 20`, otherwise `2..N`.
- `pss_info`, `pss_*`: informational PSS reference metrics (including `pss_file_delta_kib` to spot shared-library sharing shifts); never used for the pass/fail verdict when `SMAPS` lines are present.
- `poller_samples`, `max_pollers_at_closed`: count of running `Timer` / `FrameAnimation` objects inside `aiTrialLoader.item` when collapsed. Must be `0` on every cycle.
