# R2: Dock and Control Center audio in the Rust agent · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.
>
> - Claude Opus 5.6 writes tests and code in this session (owner's choice while Sonnet's quota is used up).
> - GPT-6.3 Astra (high) reviews this plan before Task 1, and the finished branch before acceptance. If its quota is used up, a Claude Opus 5.6 agent (high) does it (owner, 2026-12-24).
> - Nothing is committed, merged, installed or pushed without the owner's yes.

**Goal:** The Dock and the Control Center start no process while nothing happens, show the trash and the volume the moment they change, and no longer need Python when the agent runs.

**Architecture:** Three parts, each for the kind of work it does.
(1) *State that changes by itself* goes to the resident agent as D-Bus properties: the number of files in the trash (inotify) and the audio state. For audio, the `pw-dump --monitor` that already runs only says *that* something changed; the values still come from `wpctl` and `pactl`, as today. Only they know the rules of WirePlumber (device routes, profiles, scalar volumes), so the answers cannot differ from today's.
(2) *Audio actions* are D-Bus methods of the agent. Each answers with the state after the action, as each Python command does.
(3) *Opening and starting things* are one-shot subcommands of the same program, run by the widget exactly as the Python helper is today. An app started by the resident service would live in the service's control group: its memory would count against the agent's 128 MB, and it would be killed when the agent restarts.

**Tech Stack:** as R1 and R5a. No new crate.

**Spec:** [`../specs/2026-12-21-suite-performance-design.md`](../specs/2026-12-21-suite-performance-design.md) (§4 modules, §7 budgets, §8 gates, §9 order and entry points).

**Honest expectation:** the only periodic process outside the Island is the trash check: 46 ms of CPU every 15 s, about 0.3 % of one core. R2 removes it. What the owner notices is speed: no Python start (50-100 ms) before a volume step, a folder or an app.

## Global Constraints

- **TDD for every task (owner's rule):** the test first, seen failing for the stated reason, then the code.
- **Benchmark (owner's rule):** Task 8 measures; both READMEs get the numbers in the same push as the feature.
- Hard rule: features stay the same or better, no crash, no hidden bug, no memory leak.
- Branch `feat/rust-r2` from `main`. Nothing under `plasmoids/island`, `island-ai/` or `continuity/` changes.
- The agent is optional. Without it, or with it stopped, killed, older or broken, both widgets behave as today through the Python helpers, which stay unchanged.
- Rust lints of the crate stay: no `unsafe`, no `unwrap`, `expect` or indexing outside tests.
- Everything is bounded: output of a tool ≤ 1 MiB, 2 s for each tool, at most 16 waiting audio calls, and none starts after it has waited 2 s. Names of sinks and the program's path are never cut: they are identifiers.
- Budgets: agent and `pw-dump` together ≤ 30 MB, idle CPU ≤ 0.5 % of a core, 0 processes started per minute by Dock and Control Center.
- Tests never touch the owner's session: private buses, a private PipeWire, temporary directories, stub programs in `PATH`.

## Review Focus

1. **The volume slider is dragged while older states arrive:** the slider never jumps back, also in the 60 ms before the first call. Task 5 `test_drag_never_jumps_back`.
2. **A microphone toggle fails:** the widget shows the truth, never "muted" while it records, and does not toggle twice. Task 5 `test_failed_toggle_shows_the_truth`.
3. **`Trash` does not exist yet, is renamed, or is deleted and made again:** the count follows. Task 2 `follows_directories_that_come_and_go`.
4. **The agent is older than the widgets,** or its program was deleted: Python serves, without a warning in the log. Tasks 5 and 6 `test_older_agent`, `test_program_is_gone`.
5. **WirePlumber, PipeWire or the agent restarts:** no wrong volume, actions work again. Task 1 `follows_a_restart`, Task 5 `test_agent_goes_during_a_call`.

## Contract

Bus name `org.macosglass.Agent`, as before. Every new interface has `Ready b` and `LastError s` (spec §4), both emit changes.

**`/org/macosglass/Agent/Audio`, `org.macosglass.Agent.Audio1`**

| Member | Type | Meaning |
|---|---|---|
| `Ready` | `b` | a state has been read, `ok: false` included |
| `State` | `s`, emits change | the document of `audio_bridge.py status`, `ok: false` included. Published before `Ready` turns true; read again 30 ms after a change in PipeWire, one reading at a time, the last change always |
| `Status() → s` | method | reads now, publishes, returns the document |
| `SetVolume(u percent) → s` | method | 0-100, more is cut |
| `ToggleMute() → s`, `ToggleMicMute() → s`, `SetSink(s name) → s` | methods | act, then as `Status()` |
| `ToggleNightLight() → s` | method | the document of `toggle-nightlight` |

One worker runs the calls in the order they arrive, and the readings after a change in PipeWire. Waiting calls go first, and the reading of a call covers a pending one, so no state older than an answer is ever published after it.

A tool that fails is treated as Python treats it: the state as it is. When a tool cannot be started or runs out of its 2 s, Python prints nothing; here nothing is published, `LastError` says why, and a call gets the error `Failed`. After that, and after a `pactl` that failed, the state is read again after 1, 2 and 4 s, then not until the next change or call.

A call that was certainly not carried out (queue full, waited more than 2 s, a sink name that is empty or begins with `-`) gets the error `org.freedesktop.DBus.Error.LimitsExceeded` or, for the name, `InvalidArgs`.

A change in PipeWire is: a node of class `Audio/Sink`, `Audio/Source`, `Audio/Source/Virtual` or `Audio/Duplex`, or an audio device, is new, gone, or has another name, description, volume, mute, profile or route; or a document has the metadata object `default`. A node that only starts or stops playing is none.

**`/org/macosglass/Agent/Dock`, `org.macosglass.Agent.Dock1`**

| Member | Type | Meaning |
|---|---|---|
| `Ready` | `b` | the trash has been counted |
| `TrashCount` | `u`, emits change | entries of `$XDG_DATA_HOME/Trash/files` |
| `Program` | `s`, constant | path of the running agent program, read at its start; `""` if unknown. The Dock runs its subcommands |

**Subcommands.** Same JSON and exit code as the Python call on the right:

| `macosglass-agent …` | Python |
|---|---|
| `apps list [--refresh]` | `apps_scanner.py list [--refresh]` |
| `apps launch TARGET` | `apps_scanner.py launch TARGET` |
| `dock status`, `dock open`, `dock empty`, `dock default-launchers` | `trash_helper.py`, `--open`, `--empty`, `--default-launchers` |
| `dock open-folder downloads\|home\|documents` | `trash_helper.py --open-folder …` |

**Intended differences, and nothing else:**
- `apps list` keeps no cache file and always scans, so `cached` is always `false` (the widget does not read it). A changed `.desktop` file is seen although its directory did not change.
- A directory link that leads back to a directory above it is not followed again (Python lists the same apps up to 40 levels deep under other ids).
- Names are sorted by lower case instead of Python's `casefold` (differs for `ß` and the like).
- Started programs get their own process group instead of their own session: a new session needs `unsafe`. Neither has a terminal, both survive the widget.
- Started programs keep file descriptors above 2 that the agent's program was given; Python closes them. `plasmashell` hands none on; closing them needs `unsafe` or another dependency.
- An `Exec` line that contains the text `__PCT_LIT__` keeps it; Python turns its own placeholder into `%`.

## File Structure

| File | Responsibility |
|---|---|
| `agent/src/services/pipewire.rs` (change) | hands every document also to the audio trigger |
| `agent/src/audio/trigger.rs` (new) | pure: does this document change anything the audio state shows |
| `agent/src/audio/tools.rs` (new) | runs `wpctl`, `pactl`, `kwriteconfig6`; their output → document |
| `agent/src/audio/mod.rs`, `audio/bus.rs` (new) | worker, publication, `Audio1` |
| `agent/src/dock/trash.rs`, `dock/bus.rs` (new) | inotify on the trash, counting, `Dock1` |
| `agent/src/dock/apps.rs`, `dock/folders.rs`, `dock/run.rs` (new) | the subcommands; `run.rs` finds and starts programs |
| `agent/src/main.rs` (change) | starts the modules, runs the subcommands |
| `shared/AgentObject.qml` (new) | one object of the agent on D-Bus: properties and calls, after the pattern of `HistorySource.qml` (signatures, `GetAll` with error handling, owner generations, limits) |
| `plasmoids/controlcenter/contents/ui/AudioController.qml` (change) | agent first, Python otherwise |
| `plasmoids/dock/contents/ui/TrashController.qml`, `AppGridController.qml`, `main.qml` (change) | the same for the Dock |
| `tests/agent/dock_golden.py`, `tests/agent/audio_parity.py` (new) | the Python helpers' answers, compared with the agent's |
| `tests/bench/session.sh`, `test_r2.sh` (change, new) | both widgets at once, private audio |
| `tests/qml/stage.sh`, `fake_agent.py` (change) | stage the Dock with stub helpers; `Audio1` and `Dock1` |

---

### Task 1: Audio

**Files:** `agent/src/audio/*`, `services/pipewire.rs`, `services/mod.rs`, `main.rs`. Tests: in `trigger.rs`, `tools.rs`, and `agent/tests/audio.rs` with a private bus and stub `wpctl`, `pactl`, `kwriteconfig6` in a `--tool-dir` (test option) that log their arguments and answer from files.

**Produces:** `Trigger::apply(&mut self, &Value) -> bool`; `pipewire::run(config, objects, audio: watch::Sender<u64>)`, a counter that also grows when `pw-dump` ends; the contract above.

- [x] RED `trigger.rs`: volume, mute, route, profile, description, new, gone, id used again, metadata `default` → `true`; stream nodes, clients, other metadata, state `running`/`suspended`, the same again, odd values → `false`; at most 4096 objects.
- [x] RED `tools.rs`: the documents of `audio_bridge.py` for recorded outputs (`tests/agent/audio_golden.py` runs the Python helper with the same stubs): normal, muted, `Volume: 1.53`, no source, no sink, `pactl` failing, broken JSON, empty description.
- [x] RED `audio.rs`: `publishes_state_before_ready`; `follows_a_change`; `a_burst_is_read_a_few_times` (200 changes in 1 s → ≤ 40 readings, last state right); `a_missing_tool_is_said_and_tried_again`; `a_failed_pactl_is_tried_again`; `an_old_reading_never_follows_an_answer`; `idle_starts_nothing`; `follows_a_restart` (`Some(A)`, `pw-dump` ends, `Some(B)`).
- [x] RED `actions_run_in_order_and_answer_with_the_state`, `volume_above_100_is_cut`, `sink_names_are_exact`, `a_name_like_an_option_is_refused`, `a_hanging_tool_ends_after_2_s`, `a_call_that_waited_too_long_does_not_run`, `the_queue_is_bounded`, `night_light_turns_over` (KWin fake gets `reconfigure`).
- [x] GREEN; `cargo test`, `clippy -D warnings`, `fmt`.

### Task 2: Trash count and `Dock1`

**Files:** `agent/src/dock/{mod,trash,bus}.rs`, `main.rs`. Tests: `agent/tests/dock.rs`.

Three watches: the data directory (only the name `Trash`), `Trash` (only `files`), `files`. After an event that concerns a directory, a lost watch or an overflow all three are made again, then the path is looked up once more and compared, then counted. Only a watch held at that moment can be lost: `IN_IGNORED` of one the program removed itself counts for nothing. Counting: 100 ms after the first event, not after the last, and at least ten times the duration of the last count apart. If inotify cannot start or has no watches left (`EMFILE`, `ENOSPC`), or the data directory is missing: count every 15 s, as the widget does today, and try again.

- [x] RED `counts_at_start`, `follows_new_deleted_and_moved_files`, `follows_directories_that_come_and_go` (made late, `files` removed, `Trash` renamed away and another one renamed in, already filled), `a_burst_is_counted_a_few_times` (2,000 files → ≤ 25 counts), `steady_traffic_does_not_hold_the_count`, `counts_on_a_timer_without_inotify`, `other_files_beside_the_trash_wake_nothing`, `one_rename_rebuilds_a_few_times`, `names_its_own_program`.
- [x] GREEN, all checks.

### Task 3: `apps list` and `apps launch`

**Files:** `agent/src/dock/{apps,run}.rs`, `main.rs`, `tests/agent/dock_golden.py`. Tests: `agent/tests/apps.rs`.

- [x] RED `lists_what_the_python_helper_lists` for `LANG` unset, `C`, `en_US.UTF-8`, `vi_VN.UTF-8`; `a_linked_loop_ends`.
- [x] RED `launch_…`: by path, `file://`, `applications:`, id, id of a subdirectory; order `kioclient`, `kioclient6`, `kioclient5`, `gtk-launch`, `Exec` with field codes, quotes and `%%`. An unknown id is `ok` when `gtk-launch` starts, as today, and `ok: false` with exit code 1 when nothing can be started. Against golden answers of the Python helper.
- [x] RED `launch_leaves_the_program_running` (own process group, no open pipe to the caller), `a_wrong_subcommand_exits_2`, `a_subcommand_does_not_need_the_bus`.
- [x] GREEN, all checks.

### Task 4: `dock …`

**Files:** `agent/src/dock/folders.rs`, `main.rs`. Tests: `agent/tests/folders.rs`, stub programs, a fake Dolphin on a private bus.

- [x] RED `status`, `default_launchers`, `user_folders` against golden answers.
- [x] RED `opens_a_tab_in_the_best_window` (address already open, active, not minimized; its title and pid), `the_next_window_is_tried`, `opening_may_take_3_s` (discovery 2 s, `openDirectories` 3 s, as today: a slow success opens no second window).
- [x] RED `starts_a_new_window_when_tabs_are_off`, `uses_another_file_manager`, `falls_through_the_programs`, `empties_the_trash` (`kioclient`, `kioclient6`, `gio`; 8 s each; `ok` and `count` as Python).
- [x] GREEN, all checks.

### Task 5: Control Center

**Files:** `shared/AgentObject.qml`, `AudioController.qml`. Tests: `tests/qml/tst_AgentObject.qml`, `tst_AudioController.qml`; `tst_SystemServicesController.qml` allows the second importer.

`AudioController` keeps its properties, functions and signal. Rules:
- *Which serves:* the agent while `Ready` with a document that can be read. At the start up to 500 ms are waited for it before Python is asked. With each change of the owner, answers of the other side no longer count.
- *Calls:* one at a time, in order. A volume that waits is replaced by a newer one if nothing else came after it.
- *State:* a reply or a new `State` is applied only when no own call and no volume is under way or waiting; with the last one the newest document is applied. This holds from the moment `setVolume()` runs.
- *`ok: false`* is a document like any other and the agent goes on serving. Volume, mute and sinks keep what the last good one said (as today), which also takes back an optimistic mute; the microphone is applied, since it does not depend on a sink.
- *`refresh()`* (each opening of the popup) calls `Status()`, at most one waiting: `State` stands still while `pw-dump` is away.
- *`LimitsExceeded`:* the action did not run, so Python runs it once, and the agent goes on serving.
- *Another error, or 9 s without an answer* (the worst case of four tools and an action): the action is not repeated, it may have run. Python's `status` is read. The agent serves again with its next `State` or answer.
- *The agent goes:* a call under way counts as unanswered; calls not sent yet go to Python, in order.

- [x] RED `test_shows_the_agent_state`, `test_no_python_with_agent` (cold start too), `test_drag_never_jumps_back`, `test_change_of_the_microphone_during_a_drag`, `test_toggle_is_shown_at_once`, `test_failed_toggle_shows_the_truth`, `test_no_sink_keeps_the_agent`, `test_no_sink_takes_back_a_mute`, `test_opening_asks_the_agent`, `test_refused_action_runs_in_python_once`, `test_silent_agent_serves_again`, `test_waiting_calls_are_not_lost`, `test_night_light_signal`, `test_agent_goes_during_a_call`, `test_late_python_answer_is_dropped`, `test_broken_document`, `test_older_agent` (no warning), `test_without_dbus_module`.
- [x] GREEN, all of `tests/qml` on a private bus.

### Task 6: Dock

**Files:** `TrashController.qml`, `AppGridController.qml`, `main.qml`, `tests/qml/stage.sh`. Tests: `tst_TrashController.qml`, `tst_AppGridController.qml`.

With `Ready` the count is `TrashCount` and the 15 s timer stands still. At the start both first commands wait up to 500 ms for the agent, as in Task 5. A command is `if [ -x PROGRAM ]; then exec PROGRAM …; else exec python3 -B …; fi`: one of the two runs, never both. The count in an answer (`--empty`) is applied only while Python serves.

- [x] RED `test_no_python_with_agent` (cold start), `test_default_launchers_without_agent`, `test_count_follows_the_agent`, `test_no_poll_with_agent`, `test_polls_again_when_the_agent_goes`, `test_late_python_count_is_dropped`, `test_older_agent`, `test_commands_use_the_program`, `test_program_with_space_and_quote`, `test_program_is_gone`, `test_python_without_agent`, `test_app_list_is_the_same_from_both`.
- [x] GREEN, all of `tests/qml`.

### Task 7: Parity, benchmark, documents

- [x] `tests/agent/audio_parity.py`: private PipeWire, WirePlumber and `pipewire-pulse` in their own runtime directory, `PIPEWIRE_RUNTIME_DIR` and `PULSE_SERVER` set; the script checks that the server is its own before it changes anything, and stops otherwise. Two null sinks; volume, unequal channels, mute, default sink, sink removed, WirePlumber restarted: `State` equals `audio_bridge.py status` after every step.
- [x] On the owner's machine, read-only (temporary `XDG_CACHE_HOME`): `apps list` against `apps_scanner.py list --refresh`, `dock status`, `dock default-launchers`, `Status()` against `audio_bridge.py status`.
- [x] `tests/bench/test_r2.sh`: Dock and Control Center loaded on two screens, private audio working, both interfaces serving. Starts of the R2 helpers and tools in 60 s: more than 0 with the old widgets (the count works), 0 with the new ones; then a volume change and a new file in the trash are shown.
- [x] `plasmashell` CPU; on the owner's machine the starts of `wpctl` and `pactl` in 60 idle seconds; memory and CPU of the agent with its `pw-dump`.
- [x] Time from call to effect: volume step, `apps list`, `dock status`, Python against Rust, 20 runs, median and slowest.
- [x] Soak: 5,000 volume changes and 20,000 trash events; agent memory after warm-up grows ≤ 1 MB; the leak and crash gates of spec §8 for both widgets.
- [x] README.md, README.vi.md, CHANGELOG, spec §4 and §9; Astra reviews the branch.
