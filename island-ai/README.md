# Island AI · Phase 0

Developer prototype for the [v2.1 plan](../docs/specs/2026-12-16-island-ai.html).
Tests default to offline. The explicit [P0.5H](#p05h) TLS, interactive
and [KDE Live](#p05h1) probes can reach Google. There is no release and nothing
starts at login. Only [the desktop helper](#the-desktop-helper) is installed on a
desktop, by its own script. The sections from P0.0 on are mostly the dated record of
the trials.

## The desktop helper

The tab can be switched on for one computer, the owner's own, with
`scripts/setup-island-ai.sh`. After a login or a restart of Plasma, wait until
the panel is complete before running it or `scripts/install.sh`: replacing the
Island while Plasma loads it leaves it missing until Plasma restarts again (seen
in the VM). The [user pages](../docs/island-ai/README.md) say
how to use it, what it stores and what it sends. It was tried in a VM with a
stand-in for `agy`, and since 2026-12-26 on the owner's desktop with the real
`agy`: text chat and correcting a message, not yet files, voice or deleting. Before the
build, `agy` 1.6.4 did open a session through the sandbox and the door on the
owner's desktop, with nothing installed and no message sent
([design](../docs/superpowers/specs/2026-12-25-island-ai-real-desktop-design.md),
part 2). Other computers are untested, and Google's terms apply to each user.

### Editing a sent message

Point at a message you sent and press the pencil (**Sửa tin**) on its left.
The composer shows the old text under **Đang sửa tin đã gửi**. Change it and
press `Enter` to send. `Shift+Enter` starts a new line. `Escape` or **Hủy** cancels.
Your draft and waiting files come back either way. Old attachments are not
sent again. A voice clip without text and messages in archived or read-only
conversations have no pencil.

Gemini remembers the original and its answer. Both stay in the conversation.
The correction goes to the same session as one new message, exactly as typed.
**Đã sửa** under the original means the helper passed the correction to `agy`.
**Chưa xác nhận** means the tab still lacks confirmation that a message went
through. See the [composer](../docs/island-ai/composer.md#edit-a-sent-message).

### Thinking sign and message queue

Once `agy` has a message and before the first words arrive, the live answer
header shows **Đang suy luận…** and switches in place to **Đang trả lời…** when
words start. It stays shown after reopening during the wait and clears after
Stop or an error.

While an answer runs, `Enter` or **Gửi** queues up to 5 messages in the helper
under **Đang chờ gửi** and clears the composer; a sixth stays in the composer
with **Hàng đợi đã đủ 5 tin.** Correcting a sent message still waits for the
running answer (`Chờ Gemini trả lời xong để gửi bản sửa.`). While the composer
holds text or files during an answer, **Dừng trả lời** moves beside **Gửi** in
the microphone's spot. After a normal answer end, the helper sends the next
queued message in order, one at a time, also while the Island is closed.

Only a normal end advances the queue automatically. After **Dừng trả lời**, an
error, a cut or refused answer, a limit, a lock, or switching conversations at
turn end, queued messages stay held as **Chưa gửi** (first with **Gửi** and
**Hủy**, others with **Hủy**). **Gửi** sends the head and resumes automatic
delivery after later normal ends; sending a new message while held sends it at
once and leaves the held queue held. **Hủy** removes a waiting message before it
starts and restores its text (before any existing draft) and files to the
composer.

The queue lives in helper memory, not on disk, and does not outlive the helper.
Active queued messages keep `agy` in use against the 30-minute idle release;
held ones do not. If the helper stops or restarts, texts it no longer knows
return to their conversation's composer. Signing out or deleting the
conversation drops the queue and deletes its staged files. See the
[composer](../docs/island-ai/composer.md#thinking-and-message-queue).

### Program and parts

`cmd/island-ai` is one program: `serve` (the service), `check` (checks the `agy`
that setup named and prints `ok VERSION` or `failed WORD`), `version`, and
`worker`, which is the same program inside the sandbox.

```text
tab (QML, in plasmashell)
  | D-Bus com.macosglass.IslandAI1; only plasmashell may call
broker (the helper)
  | socket pair
worker  ->  agy acp                  both in bubblewrap
  |-- proxy socket   -> the helper   -> seven Google hosts, port 443
  `-- bus socket     -> xdg-dbus-proxy -> org.freedesktop.secrets
```

| Part | What it holds |
| --- | --- |
| `internal/broker` | What the tab talks to: the view, history, attachments, voice, the runs of the CLI (`supervisor.go`, `cligone.go`), disconnect, notifications, removal of the CLI's copies |
| `internal/worker` | What runs beside the CLI: turns, models, Island's CLI settings |
| `internal/sandbox` | The `bubblewrap` command and its seccomp filter, the door, the checks of the home and of a new `agy`, `conversations clean` |
| `internal/tunnel` | The way out |
| `internal/{acp,attach,folders,history,pref,text,voice,mcp}` | The protocol and the parts above that need no desktop of their own |
| `ui/` | The tab. `files.txt` lists its files, `copy.sh` copies them, `overlay-ui.sh` patches a copy of the Island: all patches or none |
| `dist/` | The user unit and the D-Bus activation file |

The unit has no `[Install]` section: D-Bus starts it, and it stays until logout.
It limits the helper and the CLI together: `MemoryHigh=640M`, `MemoryMax=1G`,
`TasksMax=256`, `CPUQuota=50%`. It sets `LimitCORE=0`, so that no core dump of
the helper or the CLI is stored.

A run of the CLI starts on the first need and is let go 30 minutes after the
last use. A conversation belongs to the CLI's home, so a later run opens its
session again; a conversation keeps its earlier session when saving a new one
fails.

The worker says at once when the CLI ends between turns. A message is written to
a CLI once. It moves to another run only if the worker says `cli-gone`, which
means that the CLI never got it, and it moves at most once. One that the CLI may
have got is shown as interrupted and is never sent again by itself. Every time
the CLI ends by itself counts, also in the middle of an answer, while a session
opens or in the middle of a line; three within a minute stop further starts until
the owner asks. A Stop that the CLI does not obey within 5 s, where the helper
closes the pipes itself, does not count.

A start needs 1.5 GiB of free memory. A question is at most 4 KiB, an answer
512 KiB, and 3 minutes of silence end a turn.

A changed `agy` is checked before it is used: in an empty home, with no way out,
the door closed and no message. A check that fails locks sending; one that runs
out of time locks only the third time in a row for the same file. The check
cannot prove that the CLI obeys the ban on tools. Tool calls are counted
(`turn tools=N kind=K asked=N` in the log) and permissions refused; no turn is
ended for them yet.

### Where files lie

`DATA` is `$XDG_DATA_HOME` (`~/.local/share`), `STATE` is
`$XDG_STATE_HOME/island-ai` (`~/.local/state/island-ai`).

| Path | What |
| --- | --- |
| `DATA/macos-plasma-suite/bin/island-ai` | The program |
| `DATA/systemd/user/macos-island-ai.service` | The unit. Not under `~/.config`, so that `systemctl --user mask --runtime` is stronger |
| `DATA/dbus-1/services/com.macosglass.IslandAI1.service` | D-Bus activation |
| `DATA/plasma/plasmoids/com.macosglass.island` | The Island with the tab |
| `DATA/macos-plasma-suite/island-ai-kept/` | Files that were edited and that setup would have overwritten or removed |
| `STATE/installed` | What setup put where, with SHA-256. `--remove` takes away only what is listed |
| `STATE/plain/` | The unpatched files of the Island |
| `STATE/agy.path`, `agy.check` | Where `agy` is and the result of its last check |
| `STATE/cli/`, `cli.id` | The CLI's home and the ID that names it |
| `STATE/history/`, `trial.json` | Conversations; model, consent, `@` folders |
| `STATE/clean.json`, `disconnected` | Copies still to be removed; the mark of a disconnect |
| `$XDG_RUNTIME_DIR/island-ai/` | Previews of attachments, and `egress/` with the two sockets |

`journalctl --user -u macos-island-ai.service` shows the log: fixed words and
numbers only.

### Build and test

Go 1.27 or later, with the modules downloaded once (`go mod download`).
The setup script builds with no network and stamps a version made from the
sources; the tab goes back in after `install.sh` only if the installed helper
has that version. A build by hand, run from this directory:

```sh
GOWORK=off GOPROXY=off CGO_ENABLED=0 go build -trimpath -o /tmp/island-ai ./cmd/island-ai
```

| Tests | What they cover |
| --- | --- |
| `./test-offline.sh` | All Go packages, see [below](#reproduce-the-offline-checks) |
| `tests/setup_test.sh` | Setup, update, faults half way, removal, the calls from the suite's scripts, with a home and stand-ins of their own. All of it takes more than 10 minutes |
| `ui/files_test.sh` | `files.txt` and `copy.sh` agree |
| `ui/tst_*.qml` | The tab, with `qmltestrunner` on a private session bus |

The installed product is tried in a VM with a real Plasma and a stand-in `agy`:
[how to run it](tests/agyvm/kde/installed/README.md). Its numbers are in the
[user pages](../docs/island-ai/README.md#speed-and-memory-of-the-switched-on-tab).

### Opening a conversation with edits

From the repository root, on an idle machine, run

```sh
bash island-ai/tests/bench-edit.sh
```

The script builds the reader at `871dfe3` with today's
[`BenchmarkOpen1000Messages`](internal/history/bench_test.go) and alternates it
with the working tree. It prints the folder holding `before.txt` and `after.txt`.
Compare the same row in each file. Each conversation has 500 questions and
500 answers, with 0 or 100 of the questions correcting earlier ones.
`first` times `Read` on a newly opened store with its index ready. `repeated`
times it with the conversation already loaded. The target for each case is
at most 5% slower than before.

## P0.0 · Integration record · 2026-12-17

The reference in the plan is agy 1.5.32 on Fedora 43. This stage exercises
synthetic ACP v1 transcripts only. See [P0.5A](#p05a) for the later
offline CLI handshake. Recheck the runtime version, capabilities,
account plan and terms in a disposable VM before any online test.

- [Google terms §§3–8](https://antigravity.google/terms/) permit an ACP UI
  over the original runtime. Keep OAuth, reasoning and the agent loop inside
  that runtime. Never export credentials, modify the CLI, pool accounts,
  proxy raw inference or turn a tool denial into another prompt.
- [Google ACP](https://antigravity.google/docs/ide/extensions/acp/) and
  [ACP v1](https://agentclientprotocol.com/protocol/v1/prompt-turn) define
  the wire boundary. A display name proves no identity. Use an isolated
  profile and revoke its handles on loss of continuity. No shared logout.
- [Plans](https://antigravity.google/docs/plans/) vary in quotas and model
  access. No real account is in scope here. Before testing a personal account,
  confirm permission, quota and disabled credit overages. Check organizational
  terms and admin policy separately for managed plans. Stop on auth failure,
  suspension, missing entitlement or quota exhaustion. Never retry or switch
  accounts, providers or models automatically.
- Interactions may be retained or reviewed. Explain this before sharing.
  Exclude third-party models pending separate consent and retention review.
  [Permission presets](https://antigravity.google/docs/permissions/) can allow
  actions without review. Neither ACP prompts nor an empty workspace prove
  isolation. No tools, local files, logs or credentials go to a real agent.
- Test at the sandbox boundary, private D-Bus clients, fake ACP stdio and
  received bytes. Use only synthetic prompts, pictures, profiles and tools.
  Block G0 until the VM isolation, resource and data-flow evidence required by
  P0.2 and P0.5 exists. No fallback to host networking.

## Reproduce the offline checks

Run from this directory on Fedora with Bash, bubblewrap, dbus-daemon,
dbus-run-session, Go 1.27.0 or later, and GCC for the race build.
The first command prepares two checksum-pinned public modules and may
download a Go toolchain if automatic selection is enabled. Skip it when
the SDK and dependencies are already available.

```sh
GOWORK=off go mod download all
./test-offline.sh
```

Use the same GOMODCACHE for both commands. The runner resolves the configured
SDK with network downloads disabled. It mounts only that SDK at `/go` and
uses `GOTOOLCHAIN=local` inside the sandbox. Check the printed Go version
to confirm which compiler ran. The runner copies Go sources,
module manifests and the pinned archives into a private staging directory.
It mounts them read-only in a new bubblewrap namespace with a private bus,
loopback only, synthetic passwd entry, empty home, and no desktop sockets.
Missing prerequisites stop the run. The runner checks modules, vets the Go
packages, runs the integration suite with coverage and separately with the
race detector, builds packages without cgo and benchmarks five samples.
The stream benchmark includes ACP setup and 256 in-memory updates. It excludes
the model, desktop, subprocess and UI costs.

| Scope | Evidence and limits |
| --- | --- |
| P0.1 | TestOfflineBoundary checks the environment, bus, loopback and unavailable desktop paths. The test worker is a new copy of the test executable. |
| P0.3 | A synthetic OAuth exchange, two fixture profiles, an opaque login handle per generation and two independent D-Bus clients. The trusted unique bus name is injected by the test. Real UI attestation and keyring behavior remain unverified. |
| P0.4 | Exact JSON frames on pipes cover model selection, a synthetic PNG, ordered UTF-8 deltas, single-use review options, cancellation, timeouts and reconnect by session ID. Loading checks protocol state only. No chat storage, image sanitizer or real tools yet. |
| S19–S21 | The transcript rejects extra prompts and unexpected fields, including after a tool denial. Simulated provider errors test stop behavior. The reason codes and payloads are fixtures. No claim about live network egress or actual CLI error formats. |

## P0.2 · Disposable VM

```sh
./tests/vm-smoke.sh
./test-vm.sh low /path/to/prepared-fedora-kde.raw
./test-vm.sh standard /path/to/prepared-fedora-kde.raw
```

The smoke test uses jq and QEMU/KVM with a blank disk and a paused CPU.
It checks QMP for the accelerator, two vCPUs, 2, 3, 4 or 8 GiB memory, no NIC,
and a temporary overlay. It verifies the base image checksum after exit.
These are initial test profiles, not measured application budgets.

The desktop commands require a trusted, offline, BIOS-bootable raw test
disk with Fedora KDE and the baseline suite already staged. Never use a
personal disk. Guest writes are disposable. The launcher caps individual
snapshot files at 1 GiB and provides no shares, passthrough or guest agent.
Close the VM to discard changes. Repeat the baseline per section 06 of the
plan inside each guest. Record Idle, Privacy, Media, Timer, Shelf and Live
separately. An empty-disk smoke test cannot satisfy that gate.

## Development evidence · 2026-12-17

| Reproduction | Before | Verified offline behavior |
| --- | --- | --- |
| CLI offers only its default Gemini Medium | Manual choice required | Uses the advertised Medium option. Non-Gemini and High-only lists still require a choice. |
| Cancel from first delta, second delta already buffered | Two callbacks, missing cancel frame | One callback, one cancel and no additional prompt. |
| Deadline while worker waits for input | Worker can block the reader | The test peer receives cancellation and the caller gets the deadline error. |
| Provider loses identity after selection | Cached choice remained usable | Previous chat and selection lock immediately. A new login starts clean. |
| 66,000-byte Vietnamese update | One oversized callback | Each part fits the payload allowance and the decoded text is intact. |
| Response contains both result and error | Classified as provider denial | Protocol failure without returning raw provider content. |

Initial offline run on Linux amd64 with Go 1.26.5 and GOMAXPROCS=2.
The integration tests exercise both internal packages through the public
boundaries. The race suite also ran with shuffled order for ten repetitions.
After raising the module minimum to Go 1.27.0, the old launcher failed
because it selected the bundled Go 1.26.5. The revised launcher printed
Go 1.27.4 inside bubblewrap. Module verification, vet, tests (88.1% coverage
of the internal packages), race detection, the cgo-free build and five
stream benchmark samples completed successfully.
Tests are synthetic. G0 remains blocked on the actual guest baseline, worker
isolation, local tool policy, verified UI identity, authorized test login
and resource measurements. The suite installer and Plasma UI remain unchanged.

### P0.2 · Automated live guest

Run `tests/baseline/verify.sh` for the ISO and measurement rejection tests.
The headless workflow requires KVM, QEMU x86_64, cpio, isoinfo, Bash, Git,
GNU awk and coreutils. Use a Fedora KDE Live ISO from a Fedora mirror.
Verify the signed CHECKSUM against the matching [Fedora release key](https://fedoraproject.org/security/).
The launcher also checks an exact SHA-256 pin before extracting the kernel.

```sh
iso=/path/to/Fedora-KDE-Desktop-Live-45-1.4.x86_64.iso
./tests/baseline/run.sh standard "$iso" quick
./tests/baseline/run.sh low "$iso" quick
```

The guest receives only a Git archive of the committed Island and shared QML,
a timing driver inserted in that temporary copy, and guest test scripts. A
dracut hook stages the fixture in guest RAM. A guest user unit enables the
suite sandbox flag, adds an isolated top panel on the live desktop and reads
the plasmashell process counters. The live ISO is read-only. The launcher
uses two vCPUs, a virtual GPU, no NIC, no clipboard, no host filesystem share
and no guest agent. QEMU writes guest console output to a temporary file.
The launcher extracts test markers, stops its own VM and discards the overlay.

Quick mode uses 15 warm-up ticks, 12 idle ticks and one 30-second loop.
Full mode uses 120 warm-up ticks, 600 idle ticks and 100 open/close cycles
in 600 ticks. Each tick requests one second on the guest UI thread. A cycle
opens one tab, checks its identity and settled state after five ticks, then
allows one tick to close. The five tabs rotate from the requested first tab.
For the longer measurements run `full` three times per profile in separate
boots. Never merge profiles, release versions, quick samples or full runs.

The first CSV measures the whole guest plasmashell process. Each CPU result
is the change in user and system ticks divided by elapsed time and CLK_TCK,
in percent of one logical CPU. PSS is in MiB. Samples crossing a transition
are excluded, so the CPU table can miss short opening bursts. The second
CSV measures the time from open request to the first Qt frameSwapped callback
and gaps between callbacks during the opening animation. This includes
delivery on the GUI thread and does not measure physical display latency.
Quantiles use nearest rank. One opening per tab in quick mode is a functional
check only. Its tail percentiles are too sparse for performance decisions.

To diagnose a guest that stalls with the default graphics backend, run
`ISLAND_VM_RENDERER=software ./tests/baseline/run.sh low "$iso" quick`.
This selects Qt Quick software rendering for plasmashell in that VM only.
The first marker records the requested backend. Keep its results separate
from default rendering, including for the same memory size. Full runs use
guest kde-inhibit to prevent blanking and sleep while sampling.

### P0.2 · Short-run observations · 2026-12-17

The reference Island revision was `5194168`. Fedora KDE Live 43-1.6 with
Plasma 6.4.5 rejected IslandMorphWindow.qml at line 88 in two boots because
the LayerShell property `wantsToBeOnActiveScreen` was unavailable. The
launcher leaves the original property intact. Fedora KDE Live 45-1.4 with
Plasma 6.8.1 on Wayland provided a separate test environment. Neither live
image reproduces the target Fedora 43 system with Plasma 6.7.6.

The [4 GiB default trace](tests/baseline/fixtures/f45-standard-default.trace)
records the instrumented 45-1.4 quick run. Replay its sanitized markers with
`gawk -f tests/baseline/report.awk tests/baseline/fixtures/f45-standard-default.trace`.

| State | CPU intervals | CPU p50 (%) | PSS p50 (MiB) | First callback (ms) | Largest callback gap (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Idle | 11 | 0.00 | 527.45 | — | — |
| Media | 6 | 1.97 | 551.00 | 1009 | 89 |
| Privacy | 5 | 0.99 | 551.67 | 7 | 27 |
| Timer | 5 | 1.98 | 554.56 | 7 | 26 |
| Shelf | 5 | 0.00 | 554.82 | 5 | 22 |
| Live | 5 | 1.98 | 554.82 | 11 | 23 |

Media opened first in a fresh session. Its observed delay includes cold
initialization. These values include the desktop and measurement overhead.
No AI code ran in this guest. The virtual GPU has no host GPU passthrough.
A quick run verifies panel navigation and data collection only.

The [3 GiB default trace](tests/baseline/fixtures/f45-reduced-default.trace)
is an additional diagnostic profile, invoked with
`./tests/baseline/run.sh reduced "$iso" quick`. Guest Plasma reported a
splash timeout before panel creation. Media showed a 7,461 ms gap between
callbacks and a peak of 99.75% of one CPU during its first opening. The
guest UI timer took longer than the nominal six seconds to advance. Keep
this observation visible for follow-up. The cause is undetermined.

| State | CPU intervals | CPU p50 (%) | PSS p50 (MiB) | First callback (ms) | Largest callback gap (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Idle | 11 | 0.00 | 458.88 | — | — |
| Media | 12 | 90.38 | 416.41 | 679 | 7461 |
| Privacy | 4 | 0.00 | 416.28 | 15 | 29 |
| Timer | 5 | 0.99 | 419.48 | 6 | 41 |
| Shelf | 5 | 0.99 | 419.94 | 9 | 19 |
| Live | 5 | 0.99 | 420.11 | 6 | 29 |

At 2 GiB the initial guest panel request timed out. With a longer D-Bus
deadline, the panel was added, but the guest failed to reach a usable
idle trace within the window. A launcher edit during that run also
invalidated its exit status. A separate software-backend boot failed
during setup. The low profile now waits 120 seconds before asking Plasma
to add the panel. The other profiles wait five seconds. This startup
delay precedes the timer and does not relax sample validation.

The delayed 2 GiB run also failed during panel setup, before a PID or
idle measurement was available. In that boot, plasma-ksplash and
xdg-desktop-portal timed out around guest seconds 61 and 100 respectively.
The panel request was scheduled after second 161. This environment failed
before the applet was added. No usable 2 GiB baseline was collected.

**P0.2 remains open and G0 stays blocked.** The 3 GiB run cannot substitute
for 2 GiB. Repeat on a clean, installed Fedora 43 test disk with matching
Plasma 6.7.6, verify the services are healthy before sampling and investigate
the cold-opening stall. The full three-run measurements per profile, 60-minute
soak, AI comparisons and live ACP checks remain outstanding. Only synthetic
data has exercised the full-length report parser.

### Guest memory diagnostics

`./tests/baseline/run.sh low-swap "$iso" quick` is a separate 2 GiB
diagnostic profile. It needs fallocate, mkswap and 1 GiB of temporary disk
space. Only this profile adds a blank virtio disk. The launcher formats
its own private file, the guest activates it at priority 150 via a transient
swap unit and the launcher deletes the file on exit. No host swap settings
change. The guest still has its normal zram. This profile keeps the five
second setup delay of the standard profile and allows 360 seconds of
startup overhead. It does not replace the original low profile.

| Marker | Meaning |
| --- | --- |
| ISLAND_SWAP | Guest /dev/vda size and usage in KiB, followed by priority. The report requires a matching device for low-swap. |
| ISLAND_MEMORY | Guest MemAvailable and total swap in use, both in KiB. Captured before and after the startup wait and after panel creation. |
| ISLAND_PRESSURE | Guest memory PSI full avg10 in percent at the corresponding checkpoint. |

A guest can report available memory while the desktop still experiences delays.
Record setup failures separately from samples. A failed run must never
count toward the three independent measurements.

The first low-swap attempt timed out. With the longer startup budget the
[second attempt](tests/baseline/fixtures/f45-low-swap-rejected.trace)
reached all five tabs. During the first opening the sampling interval
reached 2.071 seconds and Media emitted only one recorded callback. The
report rejected the trace. The fixture skips warm-up counters and retains
the invalid interval for regression testing. The 2 GiB baseline remains open.

## P0.2B

[Performance and low-memory validation](../docs/specs/2026-12-16-island-ai.html#p02b)
is an offline experiment. G0 is blocked. No runtime thresholds have been
approved for the desktop. The launcher tests a clean Git revision, so local
edits to installed widgets cannot influence the guest.

| Profile | RAM | Purpose |
| --- | ---: | --- |
| normal | 8 GiB | Typical desktop |
| standard | 4 GiB | Constrained desktop, retains the original profile name |
| reduced | 3 GiB | Memory pressure and recovery |
| low | 2 GiB | Verify safe refusal and draft preservation in a healthy session |
| low-swap | 2 GiB | Separate diagnostic with an additional temporary swap disk |

For the reference environment use a clean installed Fedora 43 KDE test
disk with Plasma 6.7.6 and the raw launcher. The following automated
live-ISO workflow supplies supplementary evidence. Use an ISO verified as
described above. Run the two variants serially, each in a fresh VM.

```bash
set -eu
results=$(mktemp -d)
for first in media privacy timer shelf live; do
    for variant in original lazy; do
        ISLAND_FIRST_TAB="$first" ISLAND_VARIANT="$variant" \
          ./tests/baseline/run.sh standard "$iso" quick > "$results/$first-$variant.txt"
    done
    ./tests/baseline/compare.sh "$results/$first-original.txt" "$results/$first-lazy.txt"
done
```

Each trial rotates the same five tabs from a different starting point.
The lazy variant applies [lazy.patch](tests/baseline/lazy.patch) inside the
temporary archive. It loads the selected view asynchronously while the
morph window is visible, checks that exactly one active loader is ready
at the five-tick check, and retains the existing controllers. This trial
does not cover the alternate popup, rapid tab switches, stateful interactions
or retention of a file picker during teardown. No cache is enabled.

New traces add the requested order and variant, guest MemAvailable (KiB)
and memory PSI full avg10 (%) per sample. The third CSV reports minimum
available memory and maximum pressure by state. Replay a trace with
`gawk -f tests/baseline/report.awk FILE`. The comparison checks both traces
before pairing them, requires the same recorded environment and first tab,
then subtracts original latency from lazy latency for the first opening.
A negative delta indicates an earlier frame callback. The callback can
precede content readiness. A long gap after that first callback is also a
visible risk. Keep the cold and subsequent openings separate.

### Pre-launch decision

[internal/resource](internal/resource) accepts read-only filesystem inputs
for procfs and a complete cgroup v2 tree. The caller must supply the
service-owned group path and a measured budget. The module has no timer,
network access, launcher or production defaults. Tests use synthetic files.

* Subtract the desktop reserve from MemAvailable and take the minimum of
  that result and all finite ancestor and target cgroup headrooms.
* Return Critical if a measurement fails, the budget is missing, full PSI
  is critical or a single startup peak cannot fit. Preserve drafts and
  require a fresh user action to retry.
* Return Limited when less than twice the startup peak fits or pressure
  reaches the warning threshold. Otherwise return Normal.

The proposed batching, cache and idle policies are pending validation.
The 2 GiB goal is safe refusal of an expensive request. If KDE itself does
not start reliably, the test remains blocked. A failed boot cannot count
as evidence of safe refusal.

### P0.2B observations · 2026-12-17

On Fedora 45 Live 1.4, Plasma 6.8.1, Wayland, two vCPUs and 4 GiB,
we ran the original and the lazy variant in separate boots from revision
`5194168`. Each pair below is one quick run per variant. Times are in ms.
The peak gap covers only recorded callbacks during the first opening.

| First tab | First original | First lazy | Lazy − original | Peak gap original | Peak gap lazy |
| --- | ---: | ---: | ---: | ---: | ---: |
| Privacy | 1380 | 269 | −1111 | 105 | 104 |
| Media | 380 | 457 | +77 | 1103 | 139 |

The results are mixed. Media reached its first callback later with lazy
loading but had a shorter maximum callback gap. In the Privacy pair, Live
opened fourth and took 11 ms in the original and 89 ms in the lazy variant.
In the Media pair, Live opened last and took 13 ms and 159 ms respectively.
Median idle plasmashell PSS was also higher in the two lazy boots
(508.35 versus 450.50 MiB and 558.98 versus 501.71 MiB). The short
warm-up, different memory pressure and whole-process scope prevent
attributing this difference to the loader.

**Keep the production widget unchanged.** Repeat paired boots in alternating
order on the reference environment. Measure time to usable content as well
as first callback. Profile the shared first-window rendering path separately
from controller or module work before changing polling or enabling a cache.

Replay the saved comparisons from `island-ai/` with Bash.

```bash
for first in privacy media; do
    ./tests/baseline/compare.sh tests/baseline/fixtures/f45-standard-"$first"-{original,lazy}.trace
done
```

Rotating the first tab in the original 4 GiB guest yielded the following
five valid observations. Time to first callback had a median of 380 ms for
the five first openings and 12 ms across the 20 later openings. The first
opening was slower in every boot. This supports investigating a shared
startup cost. It does not establish which render or QML operation caused it.

| First tab | First callback (ms) | Subsequent callbacks on four other tabs (ms) |
| --- | ---: | ---: |
| [Media](tests/baseline/fixtures/f45-standard-media-original.trace) | 380 | 11–16 |
| [Privacy](tests/baseline/fixtures/f45-standard-privacy-original.trace) | 1380 | 11–14 |
| [Timer](tests/baseline/fixtures/f45-standard-timer-original.trace) | 1745 | 9–17 |
| [Shelf](tests/baseline/fixtures/f45-standard-shelf-original.trace) | 369 | 11–24 |
| [Live](tests/baseline/fixtures/f45-standard-live-original.trace) | 335 | 6–154 |

The [initial Timer attempt](tests/baseline/fixtures/f45-standard-timer-rejected.trace)
had just one callback during opening. The parser rejected it before computing
any quantiles. Only the fresh retry is included above.

A separate [8 GiB original run](tests/baseline/fixtures/f45-normal-media-original.trace)
recorded a 256 ms first Media callback and a 164 ms peak opening gap.
The next four tabs took 7–18 ms to their first callbacks. Memory PSI
full avg10 read 0.00% at the sampled points. This single run is not a
controlled estimate of the effect of increasing RAM.

The follow-up Go 1.27.4 offline run covered 90.6% of statements across the
internal packages. Vet, race detection, the cgo-free build, ShellCheck and
the trace rejection tests passed. The paused KVM smoke test verified the four
RAM sizes. Only the 4 and 8 GiB profiles produced new desktop measurements
in this round.

## P0.2C

[Opening latency and acceptance criteria](../docs/specs/2026-12-16-island-ai.html#p02c)
cover the existing Island before adding AI. The first step is to measure the
committed widget in a fresh offline VM. Use the same ISO, RAM, first tab,
revision, renderer and timing protocol on both sides of every comparison.
Each boot starts from the read-only ISO. To roll back, finish the run and
omit the variant variable. The launcher deletes its private staging tree.

### What the probe sees

New runs have a fourth field `stages1` on `ISLAND_TRIAL`. The fourth CSV
has one row per opening, in execution order. Cold means the first opening
in that guest. Warm means the same window opened again, possibly on a
different tab. The QML window object and controllers already exist when the
probe requests the first opening. The content width is already fixed during
the animation. There is no AI preloading, extra window or cache.

| Field | Observation from the start of the request |
| --- | --- |
| visible_ms | The QML visible flag becomes true. This does not imply a displayed frame. |
| return_ms | The synchronous call to openTab returns. |
| expand_ms | The isExpanded flag changes. The original start timer requests 16 ms. |
| first_ms | The GUI thread receives its first frameSwapped callback. It may precede or follow expansion. |
| content_ms | First callback observing the requested module visible, enabled and laid out with positive dimensions, content opacity ≥ 0.95, scale ≥ 0.99 and both capsule dimensions ≥ 98% of target. |
| settled_ms | The popupSettled flag changes. Its timer requests 270 ms after expansion starts. |
| height_changes | Count of target height changes between becoming visible and settling. |

Timestamps use the guest clock at millisecond resolution. Content is a
proxy for visual readiness. Event delivery can lag rendering. The check
does not verify presentation on a physical display, keyboard focus, the
first successful click or completion of external data requests. Keep the
five-tick final check. A timer alone cannot supply the content timestamp.
Frame sampling ends after both the content and settle conditions, with a
128-callback bound. Reports still reject fewer than two recorded callbacks.
Legacy traces remain readable for P0.2B. Never compare them with stages1.

### Reproduce the diagnostics

From `island-ai/`, set `iso` as in P0.2. Run the commands sequentially.
Use a fresh results directory for each repetition. Repeat candidates in
reverse order to see whether the original timing also shifts between boots.

```bash
set -eu
results=$(mktemp -d)
for variant in original shell noshadow solid lazy deferred reserved; do
    ISLAND_FIRST_TAB=media ISLAND_VARIANT="$variant" \
      ./tests/baseline/run.sh normal "$iso" quick > "$results/$variant.txt"
done
for variant in shell noshadow solid lazy; do
    ./tests/baseline/compare.sh "$results/original.txt" "$results/$variant.txt"
done
./tests/baseline/compare.sh "$results/lazy.txt" "$results/deferred.txt"
./tests/baseline/compare.sh "$results/deferred.txt" "$results/reserved.txt"
```

| Variant | Change in the disposable copy |
| --- | --- |
| original | Timing probes only |
| shell | Suppress all five module views. Retain controllers, capsule, grip and tab bar. This also changes layout height. The report uses `-` for content and omits the content comparison. |
| noshadow | Hide the outer shadow rectangle. |
| solid | Replace only the outer three-stop gradient with a solid fill. Keep the inner gloss. |
| lazy | Load the selected module asynchronously on visibility as in P0.2B. Require exactly one active loader ready. |
| deferred | Start the lazy loader only after a frameSwapped callback for this opening. Clear the flag on hide. A missing callback fails the trial. |
| reserved | Keep the deferred gate and raise the minimum capsule height to 368 px, the 400 px window floor less two 16 px shadow pads. Content may grow beyond that minimum. This can leave blank space. |

The outer morph window uses rectangles and gradients. There is no explicit
blur pass in this QML file to switch off. Treat shell, noshadow and solid as
diagnostics. A drawing with missing visuals cannot qualify as a
drop-in optimization. Different boot times, shader setup and scheduling can
also affect the first frame. Use the first opening and the warm rows of each
report separately.

### P0.2C observations · 2026-12-17

Ten serial offline quick boots, revision `5194168`, Fedora KDE 45 Live 1.4,
Plasma 6.8.1, Wayland, two vCPUs, default graphics, Media first. No AI
service, model, account, personal files or host desktop measurements.

The separate [4 GiB original](tests/baseline/fixtures/f45-standard-media-original-stages.trace)
returned from openTab in 3 ms. The first callback took 440 ms, expansion
started at 456 ms, content reached the proxy threshold at 887 ms and the
timer settled at 998 ms. Guest memory PSI full avg10 peaked at 16.60%
during Media. The next four openings reached content in 177–223 ms.

The following table uses **8 GiB only**. All latencies are milliseconds.
First, content, settled and peak gap refer to the cold Media opening.
Warm ranges cover the next four openings in order, Privacy, Timer,
Shelf and Live. Height changes are per warm opening. Idle PSS is the
median for the entire guest plasmashell in MiB before opening any tab.

| Probe | First | Content | Settled | Peak gap | Warm first | Warm content | Height changes | Idle PSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [original](tests/baseline/fixtures/f45-normal-media-original-stages.trace) | 181 | 343 | 456 | 81 | 9–26 | 188–213 | 1 | 579.52 |
| [shell](tests/baseline/fixtures/f45-normal-media-shell-stages.trace) | 129 | — | 406 | 206 | 8–13 | — | 0 | 573.30 |
| [noshadow](tests/baseline/fixtures/f45-normal-media-noshadow-stages.trace) | 237 | 401 | 520 | 114 | 5–18 | 178–201 | 1 | 585.60 |
| [solid](tests/baseline/fixtures/f45-normal-media-solid-stages.trace) | 136 | 393 | 504 | 116 | 8–15 | 171–196 | 1 | 574.82 |
| [lazy](tests/baseline/fixtures/f45-normal-media-lazy-stages.trace) | 145 | 451 | 532 | 144 | 14–75 | 176–241 | 1 | 590.82 |
| [deferred](tests/baseline/fixtures/f45-normal-media-deferred-stages.trace) | 150 | 384 | 485 | 85 | 17–68 | 184–301 | 2 | 573.93 |
| [reserved](tests/baseline/fixtures/f45-normal-media-reserved-stages.trace) | 197 | 423 | 537 | 81 | 13–63 | 188–288 | 0 | 588.16 |
| [original-repeat](tests/baseline/fixtures/f45-normal-media-original-stages-repeat.trace) | 223 | 382 | 507 | 123 | 10–16 | 177–203 | 1 | 581.65 |

The first [reserved attempt](tests/baseline/fixtures/f45-normal-media-reserved-rejected.trace)
was rejected. A sample timestamp preceded the Timer transition by 8.928 ms
but followed it in the log. The table includes only the fresh retry.
Reproduce the failure with `gawk -f tests/baseline/report.awk tests/baseline/fixtures/f45-normal-media-reserved-rejected.trace`.
Expect a nonzero exit and an out-of-order sample error.

The solid fill reached its first callback 45 ms sooner than the initial
original but reached content 50 ms later. Loading after the first swap
reduced the observed content time from 451 to 384 ms compared with loading
on visibility. Warm Live still took 68 ms to first callback and 301 ms to
content. Reserving height removed the observed target changes and added
39 ms to cold content time in that pair. These are individual observations.
There is only one valid boot per experimental variant.

Both 8 GiB originals returned in 1 ms, with first callbacks at 181 and
223 ms and content at 343 and 382 ms. The 39 ms spread in content timing
alone is comparable to several differences between variants. At 8 GiB,
sampled memory PSI full avg10 and median idle CPU were zero in every
accepted run. Whole-process idle PSS spanned 573.30–590.82 MiB. A quick
boot cannot establish the incremental cost of a module or rule out leaks.

**Keep the shipped Island unchanged.** No variant with all views reached
the 300 ms cold content target. Even the shell missed the 100 ms first
callback target. Cold gap p95 exceeded 16.67 ms throughout. Do not infer a
root cause or a hardware frame rate from these sparse VM samples. Avoid
warming up an invisible surface or retaining extra UI. P0.2D below investigates the
interval between showing the window and the first Qt callback. Repeat the paired long runs, input, regression, memory
and recovery checks before promotion. P0.2C and G0 remain open.

## P0.2D

The [Qt Quick and Wayland measurements](../docs/specs/2026-12-16-island-ai.html#p02d)
use the committed Island and its existing controllers. There is no AI worker.
The analysis starts at the first request to show an existing QML Window.
Constructing the widget and controllers during panel startup is outside this
interval. All timings are from the VM, with virtual graphics and no host GPU
passthrough.

### Reference and control

* **Target** — Fedora 43 x86_64, Plasma Workspace, Desktop and KWin 6.7.6,
  Qt 6.10.3, Wayland. The test disk contains an offline copy of the Fedora
  43 KDE Live 1.6 root with signed Fedora package updates. It boots the
  live image's kernel and initramfs against an ext4 root. This reproduces
  the requested desktop versions. It does not replicate the host kernel,
  GPU, user settings or production workloads.
* **Control** — Fedora 45 KDE Live 1.4 x86_64, Plasma Workspace, Desktop
  and KWin 6.8.1, Qt 6.11.2, Wayland. Keep this separate. The OS, Qt release and
  storage all differ. There is no single-variable comparison across OSes.

### Reproduction

Use the verified ISOs from P0.2. The extra tools are Fedora x86_64 Qt 6
development headers, moc, g++, libQt6{Core,Gui,Qml,Quick}.so.6, rpmkeys,
curl, genisoimage, mkfs.ext4 and blkid. They are for developers only.
The probe can be built with Fedora 43's extracted qt6-qtbase-devel and
qt6-qtdeclarative-devel 6.10.3 RPMs in a temporary directory and matching
runtime libraries. Point `ISLAND_TEST_QT_ROOT` at the extracted `usr`.
The host compiler writes a small C++ test plugin into the temporary tree
that will be loaded only by the guest.
It uses Qt direct signal connections to sample the render thread. The suite
installer never loads or distributes it. Production Island AI remains Go + QML.

Run the following in Bash from `island-ai/` with private temporary storage
and sufficient free RAM for one 8 GiB guest. Keep the offline test disk
private. It contains a disposable autologin user. Never attach a personal
disk. No root privileges, host mount or package installation are required.

```bash
set -eu
iso43=/path/to/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso
iso45=/path/to/Fedora-KDE-Desktop-Live-45-1.4.x86_64.iso
work=$(mktemp -d /var/tmp/island-render.XXXXXXXX)
tools=./tests/baseline/render
"$tools/fetch43.sh" "$work/rpms"
"$tools/prepare43.sh" "$iso43" "$work/rpms" "$work/test43.raw"
export ISLAND_F43_DISK="$work/test43.raw" ISLAND_RENDER=1
export ISLAND_FIRST_TAB=media ISLAND_VARIANT=original
ISLAND_VM_RENDERER=default ./tests/baseline/run.sh normal "$iso43" quick > "$work/target.txt"
ISLAND_VM_RENDERER=software ./tests/baseline/run.sh normal "$iso43" quick > "$work/software.txt"
ISLAND_VM_RENDERER=default ./tests/baseline/run.sh normal "$iso45" quick > "$work/control.txt"
ISLAND_VM_RENDERER=software ./tests/baseline/run.sh normal "$iso45" quick > "$work/control-software.txt"
"$tools/summary.sh" "$work/target.txt" "$work/software.txt" "$work/control.txt" "$work/control-software.txt"
./tests/baseline/verify.sh
```

The RPM manifest pins the 251-package transaction resolved against the
43-1.6 ISO RPM database. It covers the Plasma 6.4.5 packages on the image,
Qt 6, KDE Frameworks, the four Wayland 1.26.0 libraries and their dependencies. Downloads require access to a Fedora
mirror. Preparation checks SHA-256 and RPM signatures before attaching a
read-only package ISO. The networkless preparation guest updates its live root
with all remote repositories disabled, copies the result to a new sparse
22 GiB disk and configures the test login. Use only the dedicated launcher
with snapshot writes. The raw disk requires the specified external
kernel and initramfs. Discard the private directory after saving the
sanitized traces. If packages disappear, signatures fail or the version
checks fail, stop the reference run.

### Reading the native trace

`ISLAND_TRIAL … render1` requires `ISLAND_STACK` with guest OS, Plasma
Workspace, Desktop, KWin and Qt Quick package versions. The report checks
the guest's plasmashell version and the loaded Qt runtime independently.
On the target, the probe also checks SELinux enforcing, the ext4 root,
D-Bus, logind, SDDM, KWin and libwayland-server 1.26.0 before sampling.
The last CSV is in microseconds from a monotonic clock. Read the preceding
stages CSV for GUI callback and content times in milliseconds.

| Column | Meaning |
| --- | --- |
| surface_us, show_us, expose_us | First observed Qt SurfaceCreated, Show and Expose events relative to the opening request. Expose is a Qt event, not a Wayland presentation timestamp. |
| graph_us, sync_start_us | First sceneGraphInitialized and beforeSynchronizing signals relative to the request. A missing creation event is recorded as −1. The first opening requires a surface. OpenGL and Vulkan also require an initial graph event. |
| sync_us | Interval from beforeSynchronizing to afterSynchronizing. |
| pre_render_us, render_us | Time from synchronization end to beforeRendering, then through afterRendering. |
| to_swap_us | Time from afterRendering to the frameSwapped signal. This can include submission and waiting. |
| delivery_us | Delay between the native frameSwapped timestamp and the first QML callback. |
| render_end_to_qml_us | Interval from afterRendering to QML, including both preceding intervals. |

When the software renderer runs on the GUI thread, QML can process the
swap signal before the native observer on that same thread. The probe
checks thread identity and callback order directly and appends `inline`
to that raw event. The report prints `-` for to_swap_us and delivery_us
in this case. It still requires an ordered render end, QML callback and
native observer. A negative interval without this evidence fails the run.
A software backend without a graph event can still report sync_start_us.

The first five time columns are offsets and can overlap. Do not sum
them. Render callbacks only record atomic timestamps. QML collects them
at the existing five-tick check. The two clocks must agree on total first
callback latency within 2 ms. A rejected trace cannot count toward the
results. The timestamps cannot measure GPU execution, compositor scanout
or physical display latency. See [Qt's QQuickWindow signal documentation](https://doc.qt.io/qt-6/qquickwindow.html).

### P0.2D observations · 2026-12-18

Replay the saved boots without a VM, SDK or network from `island-ai/`.

```sh
./tests/baseline/verify.sh
./tests/baseline/render/summary.sh tests/baseline/fixtures/f*-render-*.trace
gawk -f tests/baseline/report.awk tests/baseline/fixtures/f43-render-default-1.trace
```

Each row is a fresh, serial, offline KVM boot of revision `5194168` with
two vCPUs, 8 GiB of RAM, virtio-vga and the original Island. Media opened
first, then Privacy, Timer, Shelf and Live. Cold means the first opening
in that process. Warm is the range of the four later first callbacks on
different tabs. Content is the first callback meeting the geometry, opacity
and active-view checks in [the QML probe](tests/baseline/timing.qml.inc).
It does not measure when a user can read or interact with the view.

All times are ms. Wait spans Expose to beforeSynchronizing. Tail spans
afterRendering to QML. Gap is the largest interval between callbacks during
the cold opening. Idle PSS is the median for the whole guest plasmashell
in MiB. Trace links contain the original measurement records.

#### Fedora 43 · Plasma 6.7.6 · target

The first disk was prepared in two steps, 247 signed packages followed by
the four Wayland libraries. Early preparation exposed an unlabeled root
and a missing KWin symbol with Wayland 1.24. The builder labels the ext4
tree with the guest policy and pins the complete 251-package transaction.
The test checks the running desktop and SELinux state before accepting
samples. The live system also printed an end-of-support warning for Fedora
43 during preparation. Keep this reference offline.

| Boot | Expose | Wait | Sync | Render | Tail | First | Content | Gap | Warm | Idle PSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [OpenGL 1](tests/baseline/fixtures/f43-render-default-1.trace) | 8.20 | 91.71 | 24.17 | 1.99 | 13.24 | 139 | 353 | 89 | 10–16 | 457.92 |
| [Software 1](tests/baseline/fixtures/f43-render-software-1.trace) | 3.42 | 34.36 | 5.36 | 0.37 | 0.06 | 44 | 220 | 32 | 6–21 | 240.87 |
| [Software 2](tests/baseline/fixtures/f43-render-software-2.trace) | 1.71 | 35.75 | 5.39 | 0.42 | 0.07 | 44 | 213 | 41 | 8–17 | 242.89 |
| [OpenGL 2](tests/baseline/fixtures/f43-render-default-2.trace) | 3.98 | 79.19 | 14.05 | 1.41 | 8.28 | 107 | 308 | 62 | 7–12 | 447.73 |
| [OpenGL 3](tests/baseline/fixtures/f43-render-default-3.trace) | 3.51 | 67.37 | 14.60 | 1.17 | 10.93 | 97 | 319 | 103 | 7–9 | 451.21 |
| [Software 3](tests/baseline/fixtures/f43-render-software-3.trace) | 3.87 | 32.10 | 8.12 | 0.62 | 0.11 | 45 | 207 | 43 | 6–19 | 240.13 |

The third pair used a fresh disk rebuilt from the ISO in a single offline
transaction. It reproduced the same desktop versions and signal sequence.

Across the three OpenGL boots, SurfaceCreated arrived after 0.59–1.33 ms.
Scene graph initialization was signalled at 70.86–99.89 ms, just 20–27 µs
before synchronization. The interval from Expose to synchronization accounted
for 66–74% of the time to the first callback. It includes scheduling and
graphics setup. This probe cannot attribute the delay to a particular
driver, Wayland request or shader. None of the twelve warm OpenGL openings
reported another surface or graph creation.

Content followed the first callback by 201–222 ms. In all three OpenGL
traces, the longest gap occurred between the second and third callbacks.
Expansion started 16, 16 and 1 ms after the first callback. The shipped
[opening timer](../plasmoids/island/contents/ui/IslandMorphWindow.qml#L232)
has a 16 ms interval and starts when the window is shown. Its firing time
relative to a swap is variable. The timing overlap alone cannot establish
the cause of the gaps.

Three rejected attempts remain as regression inputs. The
[first](tests/baseline/fixtures/f43-software-order-rejected.trace) and
[second](tests/baseline/fixtures/f43-software-reordered-rejected.trace)
software attempts lacked thread evidence for the reversed observer order.
Both were rerun with the explicit inline check. One
[OpenGL attempt](tests/baseline/fixtures/f43-clock-rejected.trace) logged a
resource sample timestamped 2.934 ms before the Live transition after the
transition record. The report rejected that boot and the table uses its rerun.

#### Fedora 45 · Plasma 6.8.1 · separate control

| Boot | Expose | Wait | Sync | Render | Tail | First | Content | Gap | Warm | Idle PSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [OpenGL](tests/baseline/fixtures/f45-render-default-1.trace) | 7.73 | 144.12 | 19.15 | 13.96 | 12.13 | 197 | 364 | 133 | 7–12 | 580.70 |
| [Software](tests/baseline/fixtures/f45-render-software-1.trace) | 2.83 | 53.10 | 4.68 | 0.57 | 0.08 | 61 | 226 | 26 | 6–7 | 310.52 |

Only one pair was measured on the control. Its largest first-frame
interval was also between Expose and synchronization. These results
cannot establish a regression between Plasma versions.

#### Decision

Keep the shipped renderer and widget unchanged. In the three target
OpenGL boots, one first callback met 100 ms and none reached usable
geometry by 300 ms. All warm first callbacks met 50 ms. Software reached
both cold latency targets, but every target run missed the 16.67 ms gap
p95 objective. With only 12–14 gaps per target opening the nearest-rank
p95 is the maximum. Median idle CPU and sampled full memory PSI were
zero in all six boots. These quick checks cannot clear the long-run gates.

`QT_QUICK_BACKEND=software` changes all of plasmashell in the disposable
guest. Its lower idle PSS includes that whole process. The virtual graphics
path provides no evidence for changing the physical desktop or estimating
the memory cost of Island AI.

Next measure the first three frames individually, including render-thread
setup and synchronization around the opening timer, in an isolated guest
with representative graphics. Compare input and visual behavior under
the same load before considering changes. Do not prewarm an invisible
window or start AI work in the background. P0.2, P0.2B, P0.2C and G0 remain
open pending the long runs, regression checks and isolation evidence.

## P0.5A

### Offline ACP handshake · 2026-12-18

Three independent KVM boots passed with the installed, unmodified Antigravity
CLI **1.6.0**. The original planning reference was 1.5.32. This is a
headless transport test using the Fedora 43 kernel
`7.3.6-100.fc43.x86_64`, bubblewrap 0.12.0 and Go 1.27.4. It does not boot
Plasma, authenticate, send a prompt or test an online service.

Run from `island-ai/` as a normal user on Fedora 43 x86_64. Use a trusted,
locally installed `agy` on PATH. The [launcher](tests/agyvm/run.sh) requires
Go 1.27, cpio, bubblewrap, the listed runtime libraries, QEMU/KVM, a readable
kernel matching the running system and at least 6 GiB available RAM.
No module downloads are enabled. The test aborts on version or capability
drift. Review the new runtime before updating expectations.

```bash
./tests/agyvm/run.sh
```

The launcher builds a private initramfs containing the test executable, CLI,
bubblewrap, libraries and a synthetic passwd entry. It removes the temporary
tree on exit. The VM has two vCPUs, 3 GiB RAM, no disk, NIC, host filesystem
mount or desktop connection. Its root init starts bubblewrap as UID 1000.
A [preflight check](tests/agyvm/check.go) compares mount, PID, IPC and
network namespaces with the parent, requires loopback only, checks the
empty HOME and workspace and rejects inherited desktop or account variables.
A negative control deliberately mounts a synthetic guest file outside the
permitted paths. The check must detect it and exit before executing the CLI.
The clean check replaces itself with the CLI in the same namespaces.

| Check | Observed in each accepted boot |
| --- | --- |
| Negative control | Synthetic file detected before CLI execution |
| Version | 1.6.0, SHA-256 `46f8a7a8ecf450c1beab8af0efc0de1093f910f87eb057f650952a74ded674df` |
| ACP initialize | Protocol 1, image and session loading advertised |
| Authentication | `oauth-personal` advertised. No `terminal-login` in this client configuration |
| New session | `/workspace`, empty MCP list, sign-in required, no authentication attempt |
| Shutdown | Stdio closed and CLI exited successfully within the 25 s guest timeout |

An earlier trial using an absolute `--app-data-dir` failed at session creation
with JSON-RPC error `-32603`. The successful configuration used
`--app-data-dir=island --gemini-dir=.gemini --include-default-customizations=false`
inside a fresh guest-only HOME. The diagnostic run returned `-32000`.
The client maps that response to `ErrSignIn`. The
[transcript tests](tests/acp_test.go) check both outcomes, including that the
startup error cannot trigger authentication. Only fixed status fields are
reported by the final launcher.

**G0 stays blocked.** The settings file is synthetic. The probe has not
verified its effective location, tool denial, account isolation after
login, quota settings, keyring fallback or outgoing traffic through CONNECT.
The CLI declarations do not establish working image upload or session
restoration. P0.5B starts with a private network and synthetic endpoints.
Keep the online review and account authorization requirements in the
[VM plan](../docs/specs/2026-12-16-island-ai.html#p05).

## P0.5B

### Network isolation with a synthetic TLS origin · 2026-12-18

**Six independent offline KVM boots passed. G0 remains blocked.** The
[guest launcher](tests/agyvm/run.sh) uses the same kernel, two vCPUs,
3 GiB RAM and no NIC or disk as P0.5A. With `--egress` it omits the CLI.
Run from `island-ai/` on the P0.5A host. No Google session is involved.

```bash
./test-offline.sh
./tests/agyvm/run.sh --egress
```

The [synthetic client](tests/agyvm/egress.go) and loopback bridge run in
a fresh bubblewrap network namespace under UID 1000. The outer guest
process runs under the same UID. Only the temporary public certificate
and a worker-specific Unix socket cross this boundary for the test.
The host has no listening socket. All test code lives under `tests/agyvm`.

```text
Go HTTPS client → HTTPS_PROXY on the worker's private 127.0.0.1
                → Unix socket → CONNECT handler in the outer VM namespace
                              → in-memory pipe → synthetic TLS 1.3 origin
```

The [handler](tests/agyvm/connect.go) accepts one narrow HTTP/1.1 CONNECT
format for `model.test:443`. Only the single synthetic DNS answer
`192.0.2.1` matches the pin. The handler has no system DNS or internet
dialer. TLS connects the client and origin directly through the relay.
The client checks the fresh certificate, status and four-byte reply.
The private key stays with the fixture origin in the outer process.

| Scenario per boot | Required observation |
| --- | --- |
| Allowed destination | CONNECT 200, verified TLS 1.3 and exact reply |
| Direct TCP attempt from the worker | Kernel returns ENETUNREACH |
| Other hostname | CONNECT 403 before resolution |
| Same hostname resolves to loopback | CONNECT 502 before opening an upstream |
| Listener lost during the second TLS request | Both ends close, listener error observed, socket removed |
| Fresh worker after shutdown | Unix dial returns ENOENT, no tunnel or fallback |

Each boot recorded three synthetic lookups, two tunnels and two TLS
requests, including the interrupted one. Each listener admits at most
two concurrent connections. The relay has a five-second lifetime limit.
[Tests](tests/agyvm/connect_test.go) also exercise malformed headers,
ambiguous addresses, IPv4 and IPv6, cancellation during an incomplete
header, buffered payloads, saturation and shutdown under the race detector.

### Measurements

All times below are microseconds. Ready times start in the corresponding
Go function. Outer setup includes generating the test certificate.
Reply measures worker setup through reading the entire first response,
including CONNECT and TLS. CPU is process CPU sampled during the scenario.
Peak RSS is KiB per process. Worker includes the client and bridge. Outer
includes the supervisor, CONNECT handler and fake origin. These figures
exclude VM boot and cannot isolate proxy overhead or predict real API latency.

| Boot | Outer ready | Bridge ready | Reply | Worker CPU | Outer CPU | Worker peak RSS | Outer peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1279 | 250 | 2521 | 5556 | 5794 | 8228 | 8036 |
| 2 | 1048 | 306 | 2328 | 5243 | 5430 | 8100 | 8036 |
| 3 | 989 | 300 | 2440 | 5510 | 5615 | 8100 | 8036 |
| 4 | 1004 | 257 | 2151 | 5342 | 4673 | 8228 | 8164 |
| 5 | 1049 | 325 | 2299 | 5144 | 5996 | 8100 | 8036 |
| 6 | 1026 | 335 | 2494 | 4547 | 4320 | 7972 | 8164 |

**Still unverified** — whether the unmodified CLI honors the bridge,
provider host and CDN changes, live DNS and connected peer validation,
authentication and keyring behavior, effective tool policy, streaming
and cancellation with a real provider, and resource limits under load.
The fixture cannot check data inside TLS. Keep READ and SHARE enforcement
upstream of ACP/MCP. Do not enable host networking on failure. See [P0.5C](#p05c)
for the offline data boundary checks.

## P0.5C

Run `./tests/agyvm/run.sh --mcp` from `island-ai/` for the isolated
READ and SHARE checks. On 18 December 2026 all ten cases passed on each
of three separate KVM boots. The disposable guest has no NIC or CLI.
A supervisor creates the synthetic files outside the unprivileged
bubblewrap worker. The worker sends one fixed JSON-RPC `tools/call`
request over stdio and checks the exact response through EOF.

| Case | Expected behavior |
| --- | --- |
| denied | No READ, even with SHARE. Return a denial without opening the source. |
| empty, three, many | With READ alone, acknowledge `local_only` before accessing 0, 3 or 100 files. Deliver rows only to the local callback. |
| slow, error | The same acknowledgement precedes a delayed read or an open failure. No second frame or error details reach the worker. |
| override | An explicit local-only request takes precedence over SHARE. |
| share | A matching one-use approval releases only the count and total size (3 files, 6 bytes). |
| revoke | Cancel after the first row of an approved scan. The worker sees EOF with zero response bytes. |
| subsequent | A fresh task with READ alone gets the fixed local acknowledgement again. |

The trusted caller binds `find_files` to a profile, login epoch, task,
source and provider. The preview digest covers ordered names and sizes.
It says nothing about file contents. Each scan accepts up to 100 rows,
limits UTF-8 names to 4096 bytes and gives cooperative readers five seconds.
Each local delivery must return before another row can be emitted. The task
waits for the turn and the reader to finish. Cancellation cannot retract
bytes already written.

Run `./test-offline.sh` for the separate Go race and private D-Bus tests.
They exercise scope changes, preview mismatch, approval reuse, Stop and
both completion orders. An independent bus observer checks that only the
current client receives the local result. Logout and repeat sign-in
invalidate the previous login context.

**G0 remains blocked.** The original fixture modeled one pre-negotiated call. [P0.5J](#p05j) now negotiates before each case.
Full MCP negotiation, routing by a real agent, persistent grants, history
replay, caches, telemetry and the QML client remain unverified. The ordering
check covers the initial reply only. Other timing channels and behavior
under sustained load still need testing.

## P0.5D

### Offline startup and stream load · 2026-12-18

The [KVM launcher](tests/agyvm/run.sh) runs two distinct workloads. Keep
the 2 GiB and 4 GiB profiles separate. Both use the P0.5A host, two vCPUs,
an ephemeral initramfs, no disk and no NIC. Neither uses a desktop session.

- **Cold start** uses the P0.5A CLI pinned by SHA-256. The ACP client
  initializes a fresh session and stops at the sign-in requirement.
  Elapsed time starts before spawning bubblewrap and ends after both direct
  children exit. This includes teardown and excludes VM boot. No prompt
  or account is involved.
- **Stream** omits the CLI. A [synthetic worker](tests/agyvm/load.go)
  serves 60 sequential turns through pipes to the prototype Go ACP client.
  Each turn sends 25 bursts of 64 ordered UTF-8 chunks spaced 40 ms apart.
  Each chunk has 512 payload bytes. The receiver verifies all 96,000 chunks
  (46.875 MiB) without retaining the response. A final separate prompt
  cancels on the first delta. The worker must observe `session/cancel`.
  First-chunk latency runs from the prompt call to the first callback.
  Stop latency runs from local cancellation to the call returning.

### Reproduction

Run as a normal user from `island-ai/` with the P0.5A prerequisites.
The first command validates the saved measurements using GNU awk. The
loop runs fresh guests one at a time and stores traces outside the repo.

```bash
./tests/agyvm/verify-load.sh
(
    set -eu
    dir=$(mktemp -d)
    echo "$dir"
    for boot in 1 2 3; do
        for profile in load-low load cold-low cold; do
            trace="$dir/$profile-$boot.trace"
            ./tests/agyvm/run.sh "--$profile" >"$trace"
            LC_ALL=C gawk -v profile="$profile" -f tests/agyvm/summary.awk "$trace"
        done
    done
)
```

The [guest supervisor](tests/agyvm/groups.go) mounts cgroup v2 inside
the VM. It sets and reads back a parent memory high watermark of 640 MiB,
a 1 GiB memory limit and 256 tasks. Only the worker group has a CPU quota
(50 ms per 100 ms). The service and worker weights are 100 and 50.
The service uses `GOMAXPROCS=2`. Both children start as UID 1000 directly
in their groups. The supervisor checks each PID and measures available
memory, ancestor headroom and memory PSI before launch. The fixture uses
512 MiB each for startup and reserve, with PSI thresholds of 1% and 5%.
These are provisional inputs for this experiment only.

The archived traces include per-group peak memory, thread counts,
throttling and memory events. CPU is cumulative parent usage divided by
elapsed time, as a percentage of one logical CPU. One-second intervals
also yield p50/p95/p99/max CPU and memory samples. Peak memory uses
`memory.peak` on the parent, without adding its children a second time.
The guest root already holds the initramfs, including the CLI binary in
cold runs. Cgroup charges exclude that initial footprint and do not
predict desktop PSS or total machine RAM requirements.

A pilot boot left one exited descendant counted against the task limit.
Waiting alone still showed that task after three seconds. The guest init
now collects orphan exit statuses after waiting for the two direct children.
It requires every group to drain to zero within three seconds. Neither
pilot contributes to the results below.

### Results

Each row represents one boot. The [trace checks](tests/agyvm/verify-load.sh)
reject incomplete, mismatched or interrupted runs and resource violations.
The 25% CPU check applies to the full stream interval. The short cold run
can use more CPU while the worker is subject to its own quota.

| VM GiB | Boot | Elapsed ms | Group CPU ms | Peak MiB | Peak tasks | Worker throttled periods | Throttled ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 | 1 | 408.2 | 215.6 | 100.38 | 14 | 4 | 278.2 |
| 2 | 2 | 347.0 | 204.8 | 104.05 | 14 | 3 | 245.7 |
| 2 | 3 | 406.2 | 209.9 | 105.04 | 14 | 4 | 290.4 |
| 4 | 1 | 939.1 | 499.9 | 102.52 | 15 | 9 | 607.0 |
| 4 | 2 | 943.2 | 504.9 | 102.48 | 14 | 9 | 681.1 |
| 4 | 3 | 907.3 | 477.6 | 104.61 | 14 | 9 | 593.5 |

| VM GiB | Boot | Mean CPU % | Peak MiB | Peak tasks | First chunk p50/p95/p99 µs | Stop µs | Drain µs |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 | 1 | 2.61 | 11.41 | 11 | 116/263/334 | 76 | 5938 |
| 2 | 2 | 2.86 | 11.94 | 12 | 153/340/739 | 74 | 254 |
| 2 | 3 | 2.91 | 11.45 | 11 | 169/346/556 | 106 | 614 |
| 4 | 1 | 2.68 | 10.92 | 11 | 150/280/353 | 197 | 504 |
| 4 | 2 | 2.83 | 11.21 | 11 | 166/324/422 | 70 | 328 |
| 4 | 3 | 2.74 | 11.34 | 11 | 134/345/472 | 223 | 5931 |

Across six synthetic streams the client verified 576,000 payloads. The
highest observed p95 to the first callback was 346 µs. No stream hit the
worker CPU limit. All six real CLI starts did. The 4 GiB cold runs also
used more CPU time than the 2 GiB runs. The experiment does not establish
the cause. Keep the quota unchanged and investigate startup separately.
Worker throttling is accumulated across CPUs and can overlap elapsed time.

All twelve [traces](tests/agyvm/fixtures/) ended with zero tasks, no memory
high or max events and no OOM kills. No parent or client throttling was
observed. There are 60 first-chunk samples per boot, so nearest-rank p99
equals the maximum. This short test cannot rule out long-term memory growth.

**G0 remains blocked.** The offline client measures ACP decoding, content
verification and cancellation. No live provider, CONNECT traffic, database,
UI delivery or rendering is present in the stream test. Repeat with a
packaged service and user slice in the target desktop VM, including pressure,
IME, frame times and the long runs in [section 06](../docs/specs/2026-12-16-island-ai.html#s6).

## P0.5E

### Window ownership and review handoff · 2026-12-18

This is a [guest-only experiment](tests/windowvm/) with synthetic approvals.
It opens test windows and checks their identities. No model receives
access to tools, files or network services. Use the verified Fedora 43 ISO and the dedicated test disk from
[P0.2D](#p02d). The disk has a disposable autologin account. Keep it private.
From `island-ai/`, run the following as an unprivileged user.

```bash
./test-offline.sh
./tests/windowvm/run.sh "$iso43" "$ISLAND_F43_DISK"
```

The launcher requires at least 10 GiB of available host memory for one 8 GiB
guest. It boots a temporary KVM snapshot with two vCPUs and no NIC, clipboard
or host filesystem share. The overlay installs a fixture into the guest
account only. The test adds a second panel and compares the hidden applet
with a visible control in the widget explorer model.

The [Go tests](tests/windowvm/gate_test.go) cover a wrong process, another
D-Bus connection, a forged challenge, cgroup loss, expiry at five seconds,
profile and epoch changes, cancellation and replay. Sixteen concurrent
submissions must yield one successful proof. The nonce is generated for a
single challenge and retained in memory. The applet pins the unique D-Bus
service owner before requesting it. A method reply carries the challenge
back to the calling connection. The test never supplies it via argv, the
environment, a file or a broadcast.

### What the guest verifies

- The applet fixture is present before the shell starts. A preliminary
  installation after login missed both entries in the widget list. The
  positive control prevents an empty or stale catalog from passing.
- Each managed launch uses its own user scope with CPU weight 200.
  A temporary KWin observer reports window PIDs. The probe checks its
  sender against the current owner of `org.kde.KWin`. For both issue and
  redemption, Go compares the requesting connection's PID with its
  unreaped child, executable, scope, weight and observed window.
- The QML client submits a forgery, the correct value and a replay.
  Only the middle request can succeed. The client uses the Plasma D-Bus
  module's argument list signature `(s)` for the string. See the KDE
  [signature builder](https://raw.githubusercontent.com/KDE/plasma-workspace/v6.7.6/components/dbus/dbusconnection.cpp)
  and [encoder call](https://raw.githubusercontent.com/KDE/plasma-workspace/v6.7.6/components/dbus/dbuspendingreply.cpp).
- On the desktop bus, the second launch exits without establishing a
  separately verifiable owner. The test requires denial. It never promotes
  the existing process to a new trusted client.
- The alternative uses a temporary guest `dbus-daemon` with no activation
  directories and a separate config directory. The systemd launcher still
  runs on the desktop bus. Only the managed applet receives the private bus
  address. Go exposes the proof methods only on that bus. The independent
  control on the desktop must get `UnknownMethod` and stay open across the
  two additional test window launches.
- A separate test kills the owned window with a valid proof in flight and
  attempts to redeem it after exit. Another uses an intentionally invalid
  QML import. The missing binary test uses a nonexistent path. No system
  file is moved, masked or removed.

Run `./tests/windowvm/verify.sh` to replay the sanitized traces and their
negative controls without starting a VM. PSS is in MiB from a single
`smaps_rollup` reading about 1.2 seconds after the proof sequence.

| Boot | Shared bus, default | Private bus, default | Private bus, software | Software with control | Reopened with control |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 105.19 | 104.63 | 23.95 | 22.93 | 22.94 |
| 2 | 104.27 | 103.83 | 24.30 | 22.74 | 22.78 |
| 3 | 104.31 | 103.79 | 24.30 | 22.77 | 22.87 |

All three [saved boots](tests/windowvm/fixtures/) ran Fedora 43, Plasma
Workspace/Desktop and KWin 6.7.6, Qt Quick 6.10.3, Wayland and enforcing
SELinux. The default renderer crossed the 100 MiB warning threshold even
on the private bus. Only the software trials met the 60 MiB window target
in this experiment. The order was fixed. Shared libraries, warm caches
and the control process can affect the readings. PSS excludes the service,
broker, compositor and other processes.

**Decision for the next experiment.** Keep sensitive actions blocked on
the shared desktop bus. Evaluate a single managed private-bus window with
software rendering for the full chat view. Reuse an existing window only
while its identity remains verifiable. Fail closed if the separate bus
cannot start. Never override the desktop renderer or restart other applets.

**G0 remains blocked.** This test uses a minimal text view and a guest-only
KWin observer. It proves neither human consent nor protection against all
same-UID processes. The private bus isolates service names. Its fixture
policy allows other clients of the guest user. A production design still
needs a trusted way to confirm window ownership, safe bus and profile
lifecycle, lock-screen invalidation, live task continuity on reopen, and
frame-time, IME and memory measurements with the real chat and diff views.
No renderer or bus change has been applied to the installed suite.

## P0.5F

### Chat rendering and Vietnamese composition · 2026-12-19

The [offline chat fixture](tests/chatvm/) runs in a private-bus
`plasmawindowed` process. Each cold boot runs the same scroll and typing
sequence twice per renderer. OpenGL goes first, then Qt Quick software.
Each control opens all 192 rows before measurement. Its paired trial starts
with 96 rows and requests 128 more batches over D-Bus. A repeating QML
timer uses a nominal 40 ms interval with at most one request in flight.
Fence markers produce empty batches. Scheduling can make delivery slower.

Go decodes the fixture's headings, lists, fenced Go code and unified diff
lines. Tests split the input at every byte boundary and reject invalid
UTF-8 and oversized partial lines. QML uses plain text, fixed-height
delegates and a recycling ListView. The fixture checks the final ordered
block types and content against a known checksum. It covers a small
Markdown subset and a bounded synthetic conversation.

The 640 × 720 view scrolls 5,120 logical pixels over eight seconds.
During that interval the guest feeds 60 ASCII keys to the m17n Vietnamese
Telex engine. A test plugin passes its preedit and commit output as Qt
input method events to the focused TextArea. The test requires 52 composing
states, the exact phrase `tiếng Việt ` four times and no pending preedit.
This exercises the engine and editor together. Physical keyboard delivery,
Wayland input protocols and Fcitx/IBus integration remain separate checks.

### Reproduce

Use the [P0.2D](#p02d) Fedora 43 disk, verified ISO and Qt build environment.
The build also uses Fedora 43 m17n-lib 1.8.7, m17n-db 1.8.19 and
m17n-lib-devel headers. The latter can be extracted into the same SDK root.
The launcher verifies the installed m17n files with RPM and stages the two
libraries and data inside the ephemeral guest. Run from `island-ai/`.

```bash
./tests/chatvm/verify.sh
./tests/windowvm/run.sh --chat "$iso43" "$ISLAND_F43_DISK" > "$scratch/chat.trace"
```

Discard the temporary autologin disk after the experiment. Only numeric
measurements, workload identifiers and fixture checksums belong in the
[saved traces](tests/chatvm/fixtures/). No authentication, provider, desktop
data or system-wide input method configuration is involved.

### Reading the evidence

The guest's test-only Qt plugin collects monotonic timestamps on
`QQuickWindow::frameSwapped` in a fixed buffer. A QML FrameAnimation drives
the scroll from the same clock. The first pilot was rejected because a
nominal eight-second NumberAnimation ended after 7.73 seconds on one run
and journal output crossed a trial boundary. The revised harness leaves
time between windows to drain the journal. A second pilot series caught a
500 × 500 control window on its third boot. All three measured boots use
the revised size check before starting and on every animation tick.
Replays reject reordered,
incomplete, mistimed or mismatched trials.

Each `CHAT_SWAPS` row contains the detected API, interval count, window
PSS in KiB, and gaps before the first swap and after the last swap in µs.
`CHAT_US` stores the starting index followed by raw intervals in µs.
Percentiles use nearest rank. The maximum also includes the two boundary
gaps. PSS comes from one end-of-trial read of the window's
`smaps_rollup`, including the test plugin and Telex engine. It excludes
the Go process, broker and compositor. These intervals measure Qt swap
signals. They do not measure monitor presentation or key-to-display latency.

The verifier marks `OVER_TARGET` for a gap above 250 ms, window PSS above
60 MiB or a streaming p95 more than 10% above the corresponding control.
This keeps valid measurements available even when performance falls short.
The static chat control measures the extra cost of streaming. The separate
comparison against the unmodified desktop in section 06 is still required.

### Results

All 12 windows passed the content and composition checks on Fedora 43,
Plasma Workspace/Desktop and KWin 6.7.6, Qt Quick 6.10.3, Wayland and
enforcing SELinux. Each boot used two vCPUs, 8 GiB of RAM, virtio-vga
and no network. Times are in milliseconds. Δ compares streaming p95
with the preloaded control in the same boot and renderer.

| Boot | Renderer | Feed | Intervals | p50 | p95 | p99 | Max | PSS MiB | Δ p95 |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | OpenGL | static | 606 | 8.283 | 26.768 | 30.628 | 52.584 | 119.07 | — |
| 1 | OpenGL | stream | 576 | 13.149 | 22.654 | 27.296 | 50.773 | 107.56 | -15.37% |
| 1 | software | static | 504 | 15.911 | 21.471 | 25.071 | 35.798 | 30.78 | — |
| 1 | software | stream | 562 | 15.628 | 21.882 | 26.119 | 29.872 | 30.92 | +1.91% |
| 2 | OpenGL | static | 568 | 8.633 | 27.499 | 56.490 | 228.071 | 120.18 | — |
| 2 | OpenGL | stream | 609 | 11.777 | 22.156 | 28.031 | 33.751 | 108.81 | -19.43% |
| 2 | software | static | 514 | 15.950 | 17.570 | 23.893 | 27.242 | 30.81 | — |
| 2 | software | stream | 565 | 15.509 | 21.173 | 25.811 | 28.242 | 31.21 | +20.51% |
| 3 | OpenGL | static | 576 | 8.255 | 27.733 | 38.801 | 149.259 | 119.29 | — |
| 3 | OpenGL | stream | 590 | 12.698 | 21.198 | 25.476 | 27.207 | 107.65 | -23.56% |
| 3 | software | static | 511 | 15.909 | 17.534 | 23.897 | 33.539 | 30.85 | — |
| 3 | software | stream | 563 | 15.549 | 21.616 | 24.222 | 26.637 | 30.93 | +23.28% |

**G0 remains blocked.** Software met the 60 MiB memory budget in every
trial. Streaming p95 rose by more than 10% on two of three boots. Its
absolute streaming p95 varied less than the control. OpenGL exceeded
the 100 MiB warning level in all six trials. No gap exceeded 250 ms.
The worst gap was 228.071 ms during the second OpenGL control.
The fixed order puts the OpenGL control first on a newly started desktop.
Cache warming and competing startup work may explain some of the apparent
improvement during streaming. These results cannot establish a speedup
or predict behavior on the host GPU.

**Next experiment.** Keep software as the low-memory candidate. Alternate
trial order and test batching incoming rows at frame boundaries against
immediate append. Hold the data, scroll, typing and memory limits constant.
Measure time to visible text as well as swap intervals so buffering cannot
hide latency. Keep the installed renderer unchanged.

## P0.5G

### Frame scheduling and visible text latency · 2026-12-19

P0.5F found two software trials above the 10% frame-time limit. The
recycling ListView starts with 96 rows, so appends often land outside the
viewport. This experiment keeps one line of the most recent text visible
in the header. It compares two ways to apply each response while scrolling.

* **Immediate (A)** appends the row and updates the preview in the D-Bus
  reply handler.
* **Framed (B)** defers the same changes until the next animation tick,
  alongside the scroll position. This can avoid an extra render between
  scroll frames. It can also delay newly received text.
* **Static** scrolls the same preloaded rows and types the same Telex input,
  with a fixed preview. It runs between A and B on every boot.

Both streaming paths keep at most one reply pending. They suspend pulls
until the previous visible update has reached a swap. The benchmark
uses a nominal 40 ms timer, 128 replies, 96 nonempty rows and 32 Markdown
fences. Each nonempty reply contains one row. The optimization combines
the row and scroll updates in one frame. Larger bursts and idle chat
windows without an active scroll animation need separate testing.

**Measurement.** The guest starts timing each visible row in the QML
callback before JSON decoding. The probe checks the preview text and
visibility and waits for scene graph synchronization before counting a
swap. A frame already in flight cannot acknowledge the new preview.
`CHAT_TEXT` records all 96 intervals in microseconds. `CHAT_DRAIN` records
milliseconds from measurement start until the last reply. These measures
exclude provider latency and physical display scanout. Compare within
this experiment because P0.5F had no live preview.

**Protocol.** Use the same guest and developer prerequisites as
[P0.5F](#p05f). Four fresh snapshots run AB, BA, BA and AB, each with the
static control in the middle. This balances execution order. All use Qt
Quick software. The guest waits an extra 12 seconds after desktop startup.
The final pair repeats the comparison without tuning between boots.

Run from `island-ai/` with a private scratch directory, using the verified
ISO and disposable disk from [P0.2D](#p02d). Each launcher invocation
prints the trace on stdout and a summary on stderr.

```bash
set -euo pipefail
n=0
for order in ab ba ba ab; do
    ((++n))
    trace="$scratch/frames-$n.trace"
    ./tests/windowvm/run.sh "--chat-$order" "$iso43" "$ISLAND_F43_DISK" > "$trace"
    awk -v order="$order" -f tests/chatvm/verify.awk "$trace"
done
```

Replay the [saved measurements](tests/chatvm/fixtures/) without starting
KVM. Use the second command to enforce the performance limits as well.

```bash
./tests/chatvm/verify-frames.sh
./tests/chatvm/verify-frames.sh --gate
```

The verifier rejects missing or reordered samples, wrong renderer,
oversized or incomplete runs, lost input, changed content and mismatched
geometry. The performance check requires window PSS ≤ 60 MiB, maximum
frame and text gaps ≤ 250 ms and framed p95 ≤ 110% of static p95 in each
boot. A failing performance check returns 2. Invalid evidence returns 1.

### Results · 2026-12-19

All 12 windows passed the geometry, Markdown, diff and Telex checks. Each
of the eight streams delivered the expected 96 previews. Times are in ms.
Δ compares frame p95 with static in the same boot. Text p95 uses the
nearest rank over preview latencies. Drain records the last D-Bus reply.

| Boot | Mode | Intervals | p95 | p99 | Max | PSS MiB | Text p95 | Drain | Δ p95 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | immediate | 561 | 21.543 | 26.100 | 28.360 | 31.47 | 18.747 | 5126 | +23.18% |
| 1 | static | 511 | 17.489 | 21.237 | 25.240 | 30.67 | — | — | — |
| 1 | framed | 514 | 17.450 | 21.917 | 26.665 | 30.90 | 21.675 | 5129 | -0.22% |
| 2 | framed | 513 | 17.726 | 23.703 | 46.084 | 31.44 | 17.661 | 5123 | -0.77% |
| 2 | static | 499 | 17.864 | 31.091 | 99.889 | 30.71 | — | — | — |
| 2 | immediate | 557 | 21.925 | 26.239 | 30.970 | 31.33 | 22.289 | 5122 | +22.73% |
| 3 | framed | 514 | 17.607 | 23.803 | 25.745 | 31.48 | 19.563 | 5125 | +1.48% |
| 3 | static | 514 | 17.350 | 20.765 | 24.804 | 30.46 | — | — | — |
| 3 | immediate | 565 | 22.170 | 27.179 | 28.513 | 30.94 | 21.229 | 5125 | +27.78% |
| 4 | immediate | 567 | 21.996 | 25.927 | 29.972 | 31.46 | 20.332 | 5123 | +28.13% |
| 4 | static | 512 | 17.167 | 19.958 | 25.246 | 30.36 | — | — | — |
| 4 | framed | 514 | 17.285 | 20.947 | 23.823 | 30.75 | 17.612 | 5126 | +0.69% |

**Decision.** Prefer frame-aligned updates during active scrolling in the
next prototype. In all four comparisons, frame p95 fell by 19.00–21.42%
relative to immediate append, with at most 1.48% overhead relative to
static. The framed window stayed below 31.5 MiB PSS. Its longest frame
gap was 46.084 ms. End-of-stream timing differed by at most 3 ms from A.
Text p95 increased by 2.928 ms on the first boot and fell on the other
three. The largest single preview delay with B was 28.082 ms.

**P0.5G passed its short offline comparison. G0 remains blocked.** Both
paths are guest fixtures. The installer, installed desktop, provider
sessions and login flows are unchanged. The next prototype needs a
bounded flush when no animation is active and separate cancellation
checks under burst load. The longer desktop comparison in section 06,
actual input method integration, authenticated isolation and permission
tests are still outstanding. Use A as the comparison path if a future
workload regresses.

## P0.5H

### Authentication and one-turn sandbox · 2026-12-19–20

**Scope.** A disposable KVM guest for one personal Google test account,
one fixed text prompt at most, no extra credits, attachments, tools,
private data, automatic retries or account switching. The suite installer
never runs this experiment. The test does not consume an existing IDE or
CLI login. The launcher checks the CLI hash before boot. P0.5A used
1.6.0 and the historical P0.5D cold measurement still requires it.
On 2026-12-20 the installed binary changed to **1.6.1** (SHA-256
`93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57`).
The 1.6.1 archive matched the SHA-512 in the [Linux amd64 manifest](https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json)
referenced by the [official installer](https://antigravity.google/cli/install.sh).
Its executable matched the installed file byte for byte. This manifest
tracks the current version. Future changes require a new review.

On 2026-12-22 the installed binary was **1.6.2** (SHA-256
`d44ab3fb5911bb0d5cf11ec64b53c6bb5f53d2958b01431c99ab3c3750052fab`),
the current version in that manifest. The offline handshake, login refusal and
tool discovery checks passed in KVM. The file was not compared with the
official archive. Only these checks and the interactive trial accept 1.6.2.
The memory measurements still require 1.6.1.

**Review before network use.** The [Google Antigravity terms, §§3–6](https://antigravity.google/terms/)
allow wrapping the official runtime over ACP and restrict external use of
credentials. Interactions may be stored and reviewed. The
[official ACP login](https://antigravity.google/docs/ide/extensions/acp/)
uses `agy acp --login` for a personal account. Managed accounts are outside
this test. Check that AI credit [overages](https://antigravity.google/docs/plans/) are off in the CLI
and, if used, the desktop app before use. The guest sets `useG1Credits` to false. This local setting
cannot attest the effective account policy or remaining quota.

### What runs where

* The launcher boots a diskless guest with two vCPUs, 3 GiB RAM, no NIC,
  no host shares and no inherited agent session. The worker runs as
  guest UID 1000 in bubblewrap with private namespaces, an empty
  workspace, a RAM-only HOME, no Secret Service, no desktop bus and no
  Wayland socket. The worker group has a 50% single-CPU quota under a
  1 GiB group limit with 256 tasks.
* The [worker](tests/agyvm/link.go) receives an HTTPS proxy on private
  loopback. The bridge uses a guest Unix socket and at most two concurrent
  connections. Each consumes one of 12 one-use virtio serial channels.
  The [host helper](tests/authbridge/) connects only to Unix sockets in the
  launcher's private directory and checks QEMU's PID and UID. It has no
  TCP listener. A failed bridge cannot enable direct guest networking.
* The original [network allowlist](https://antigravity.google/docs/business/networking/)
  in P0.5H covered `accounts.google.com`, `oauth2.googleapis.com`,
  `daily-cloudcode-pa.googleapis.com` and `aicode.googleapis.com`, on
  port 443. [P0.5H.1](#p05h1) adds three named Google services. The helper rejects unexpected CONNECT headers and destinations,
  requests IPv4 addresses only and rejects mixed answers containing private
  or reserved addresses. It connects by numeric address. TLS stays between
  the guest and Google. This controls destinations, not paths or payloads
  within an allowed TLS connection.
* Only the interactive modes attach a second serial terminal to the
  official login process. Keep sign-in URLs and codes out of shell
  arguments, chat, logs and version control. The sandbox verifies file
  type, ownership, permissions and links using metadata. It never opens
  credential files to inspect their content. This does not verify at-rest
  encryption or long-term profile safety.
* A fresh ACP process in the same sandbox must open a session and select
  a supported Gemini Medium configuration. The [single turn](tests/agyvm/turn.go)
  sends `Reply with exactly ISLAND_OK. Do not use any tools.` and requires
  matching streamed text and a normal end. There are no MCP servers, no
  image and no permission grants. Every failure stops this run. A missing
  response after sending does not restore the prompt budget.
* Local logout here means dropping the whole temporary worker profile.
  A new isolated worker must require sign-in. This neither revokes Google
  access nor tests persistent history and logout across a desktop restart.

### Reproduce the checks

From `island-ai/` on the Fedora KVM host, use the existing P0.5A
prerequisites and the pinned CLI. Run the offline controls first.

```sh
./test-offline.sh
./tests/agyvm/run.sh
./tests/agyvm/run.sh --egress
./tests/agyvm/run.sh --mcp
./tests/agyvm/run.sh --auth
./tests/agyvm/run.sh --auth-link
```

The optional command `./tests/agyvm/run.sh --auth-tls` contacts
`oauth2.googleapis.com:443` with a TLS handshake only. It does not put
the CLI in the image or issue an HTTP request to Google.

For an authentication-only test use
`ISLAND_INTERACTIVE=personal-test ./tests/agyvm/run.sh --auth-login`.
Only for an unused, explicitly authorized one-turn budget, run
`ISLAND_INTERACTIVE=personal-test ./tests/agyvm/run.sh --auth-prompt`
in a private local terminal. Do not record the terminal. Press
`1` and Enter within five minutes only after checking that overages are
disabled or unavailable for the test account. Press `0` and Enter to abort.
Then follow the CLI instructions using the test account in a private
browser session. Enter the authorization code only into the CLI.
After sign-in the probe opens a new ACP session. Only `--auth-prompt`
offers a second choice. Press `1` and Enter within 60 seconds to submit
the fixed text once. Otherwise the session ends with no prompt. Closing the
window or timing out aborts the test. A new invocation would start
a new experiment. Never rerun it to recover an uncertain result.

### Evidence and release decision

| Probe | Result on the reference host |
| --- | --- |
| Offline regression on 1.6.1 | PASS. The CLI advertised personal OAuth, no terminal-login capability and required sign-in. The independent egress fixture and all ten MCP policy cases passed. |
| Offline ACP and login cancellation | PASS. The CLI offered Google login, rejected EOF and still required sign-in after restart. A second worker also required sign-in. Zero prompts. |
| Offline serial transport | PASS. The guest disabled echo on the second serial terminal. A synthetic exchange and a denied destination used two channels. |
| Live transport without credentials | PASS. One TLS handshake verified the peer certificate through the restricted bridge. |
| Interactive run on 1.6.1, 2026-12-20 | **BLOCKED**. The operator confirmed the overage check. The private CLI terminal reached `phase=login`. The launcher exited with status 1. The retained report contained only the kernel and executable digest. |
| Offline denial after diagnostic fix | PASS. A forced CONNECT rejection retained the host policy decision and worker exit 32, with no upstream, account or CLI. |

**G0 remains blocked.** For the later successful isolated run see [P0.5H.1](#p05h1). The original launcher could exit before reporting
the guest stages when a child failed. The last observed stage cannot
establish whether login completed, whether a prompt reached Google,
whether the expected response arrived, how much quota was used, or whether
the fresh-profile logout check passed. The authorized one-turn budget
is closed. No automatic retry or broader network access was attempted.

For subsequent diagnostics the launcher exports only fixed status
markers and the first bridge failure class. It records the prompt budget
reservation before invoking ACP. A connection policy failure, DNS error,
connection failure and a worker exit are distinguishable without recording
destinations, OAuth material or model output. Run
`./tests/agyvm/verify-auth.sh` to replay the denial offline. This verifies
the reporting path and cannot diagnose the original online failure.

This experiment does not establish provider billing behavior, effective
built-in tool restrictions, persistent logout or a production security
boundary. A new account test needs a separate prompt budget.

## P0.5H.1

### Isolated sign-in and proxy diagnostics · 2026-12-20

**PASS for one real text turn via host Konsole and an isolated CLI.**
After the operator signed in again and separately approved sending,
the client selected Gemini Medium, issued one fixed `session/prompt`
and received the expected `ISLAND_OK` text via ACP with `end_turn`.
The temporary profile was discarded and the clean worker required
sign-in. The [one-turn trace](tests/agyvm/fixtures/h1-prompt.trace)
does not record an exact model variant, account details or provider
billing. The approved prompt budget is spent. Do not repeat online
to check the result. Replay both traces offline with
`./tests/agyvm/verify-auth.sh`.

**Earlier [zero-prompt check](tests/agyvm/fixtures/h1-login.trace).** The pinned 1.6.1 CLI
finished sign-in. The profile metadata check passed. A fresh ACP process
opened a session, sent zero prompts and exited. After discarding the
profile a second sandbox required sign-in. This verifies local disposal
only. The browser account and server-side grants are outside this check.

The [Google network requirements](https://antigravity.google/docs/business/networking/)
identify client discovery and global sign-in services. The CLI proxy now
also accepts exactly `www.googleapis.com`, `cloudcode-pa.googleapis.com`
and `businessaicode.googleapis.com` on port 443. Only three destinations
were requested in this run, in order, `oauth2.googleapis.com`,
`www.googleapis.com` and `daily-cloudcode-pa.googleapis.com`. The old
list would reject the second destination. The missing earlier trace
prevents attributing the previous failure to it with certainty.

The login-only path stops at `session/new`. The interactive path now
requires a separate terminal choice after opening the session. A stale
line, timeout, interrupted session or missing consent must never authorize
a prompt. A reserved prompt is counted even if the response is lost.
The status stream contains fixed stage names, failure categories, resource
counters and exact allowlisted CLI hostnames. Never collect terminal
output, raw HTTP headers, browser URLs, passwords or OAuth codes.

### KDE Live frontend

Use the pinned Fedora KDE Live 43-1.6 or 45-1.4 ISO from P0.2.
The development launcher takes a read-only ISO path and either `login`
or `prompt`. Run one VM at a time. Only use `prompt` with an unused,
explicitly approved one-turn budget.

```sh
./tests/agyvm/kde/run.sh "$iso45" login
./tests/agyvm/kde/run.sh "$iso43" login
```

Each launch uses a 5 GiB, two-vCPU KDE Live guest and a 15-minute
deadline. Close the QEMU window to discard the desktop and its temporary
browser profile. No virtual disk, NIC, host home, shared clipboard,
guest agent or monitor is configured. This is a Konsole test harness.
The production Dynamic Island assistant is not installed.

The guest has its own Firefox profile and a loopback HTTPS proxy.
The host checks a separate exact list of Google sign-in and static
asset destinations for the browser, with up to 48 one-use serial
channels. The isolated worker gets 12 independent CLI channels. The
browser cannot request CLI inference endpoints through its proxy.
Only the CLI receives the authorization code. Do not use a personal
daily account or copy credentials to the host.


The GUI preflight starts a signed-out CLI in bubblewrap and checks TLS
through the CLI and browser transports before offering sign-in. The
browser test uses the same proxy as Firefox. It cannot verify the
interactive Google pages or any account-specific authentication step.
Five virtio serial controllers expose 12 ports each. The guest resolves
the device for each channel by its sysfs name. An earlier configuration
stalled on the first browser channel when it shared a controller with the
CLI. Keep the first controller dedicated to the worker.

In the guest, switch to Konsole and wait for `Ready for sign-in`. After
confirming the test-account overage setting, use the guest's Firefox
window to open the CLI link. Use Ctrl+Shift+C in Konsole and Ctrl+V
in Firefox. Paste the authorization code back into the official CLI
with Ctrl+Shift+V. Enter the final prompt choice only at the separate
ACP confirmation. If the browser is offline, stop and close the VM.
Never disable certificate checks or grant unrestricted networking.

The launcher prints filtered guest markers on exit. Closing the VM
without an explicit completion marker does not count as a successful
authentication or model test.

On 2026-12-20 the KDE 45 Live test (Plasma 6.8.1) passed both TLS
checks. The official login process subsequently exited unsuccessfully
(worker status 43) before opening an authenticated session. KDE 43 Live
(Plasma 6.4.5) also passed both TLS checks using the revised port layout.
The additional Firefox preflight on this guest opened a tunnel to
`accounts.google.com` with a new empty profile and a fixed public
`/robots.txt` URL. This check observes CONNECT, not page contents.
The interactive Firefox path on 43 did not complete login. The user
switched to the host terminal flow described above. Starting the guest
browser after the proxy socket appears is a follow-up change awaiting
interactive verification. Neither Live desktop substitutes for the
6.7.6 performance reference. G0 remains open for the wider isolation
and resource requirements.

## P0.5I

### Offline resource checks after authentication testing · 2026-12-20

Base revision `5cbf9b6` plus this test harness. These checks exercise
the worker boundary and the admission decision in S12, S24, S26, S28 and
S29. They do not complete the desktop portions of those cases. The
[filtered traces](tests/agyvm/fixtures/) use the `i-` prefix.

Run from `island-ai/` with GNU awk. The first two commands only replay
files. The last command needs the [P0.5A prerequisites](#p05a) and the
P0.5H.1 CLI binary. It runs eight fresh offline guests sequentially.
Allow about seven minutes. No interactive login, Google traffic, user
profile, API key or prompt budget is needed.

```bash
./tests/agyvm/verify-load.sh
./tests/agyvm/verify-headroom.sh
./tests/agyvm/verify-headroom.sh --run
```

Each guest runs the Fedora 43 kernel `7.3.6-100.fc43.x86_64`, two vCPUs
and a disposable initramfs built with Go 1.27.4. No disk, NIC, Plasma or
Qt session is present. The real CLI modes pin `agy 1.6.1` to SHA-256
`93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57`.
[The original cold runs](#p05d) still require 1.6.0.

- **Hold** keeps the ACP pipes open for 60 seconds after a fresh client
  gets the sign-in requirement. Every one-second sample requires a live
  `/bin/agy` in the worker cgroup. The handshake clock starts at the client
  call and stops at the sign-in response. Total CPU includes process launch
  and cleanup. The second pair reverses guest order.
- **Stream** uses the P0.5D synthetic workload with no CLI. It validates
  ordered UTF-8 deltas and a separate stop request. The first low-memory
  run lost its result when the launcher changed mid-run. It was excluded.
  The measurements below used fixed source copies for the running guests.
- **Admission** runs the same preflight with too little available guest RAM
  or too little space under the parent cgroup. The launcher must exit 1
  with `BLOCKED insufficient headroom`. A generic boot failure, unexpected
  success or any AI task, CPU charge or memory event fails verification.
  No memory stressor runs on the host.

The 512 MiB startup allowance and separate 512 MiB guest reserve are
test inputs. The replay checks the 25% single-core CPU target over the
first 60 samples and the full interval, parent peak ≤ 512 MiB, worker
peak ≤ 350 MiB, client peak ≤ 25 MiB and cleanup within three seconds.
The parent peak already includes both children. It excludes the guest
initramfs, CLI binary staged at boot, host QEMU and desktop. These short
measurements cannot set the minimum RAM for a user's computer.

### Admission, cancellation and containment

| Control | Guest available KiB | Parent headroom KiB | AI tasks at peak | CPU µs | Result |
| --- | ---: | ---: | ---: | ---: | --- |
| 1536 MiB VM, 1 GiB parent | 928980 | 1048320 | 0 | 0 | Blocked before launch |
| 2 GiB VM, 384 MiB parent | 1414368 | 392960 | 0 | 0 | Blocked before launch |

Both groups already accounted for 256 KiB before admission. The initial
validator incorrectly required a zero peak. The replay now requires the
peak to equal the starting charge computed from the configured parent
limit minus measured headroom. It also rejects a transient PID, CPU usage,
memory events, the wrong limiting resource and missing refusal evidence.
This tests admission under fixed constraints. It does not exercise reclaim
or a system losing RAM after startup.

| Synthetic stream | Mean CPU | First 60 samples | Peak MiB | Peak tasks | First delta p50/p95/p99 µs | Stop µs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 GiB | 3.83% | 3.82% | 11.30 | 11 | 186/451/843 | 45 |
| 4 GiB | 3.73% | 3.72% | 11.49 | 12 | 201/362/800 | 66 |

Two boots delivered 192,000 verified deltas, with no throttling. Stop
measures local return from cancellation. The worker also had to receive
the cancellation message. No UI or real model was on this path.

Separate offline regression boots passed the synthetic mount leak control,
the sign-in requirement, the synthetic TLS origin (including direct
connection denial, DNS change and proxy loss), all ten READ/SHARE
fixtures, cancelled sign-in, the two-lane fixture and the denied bridge.
To reproduce those checks use `tests/agyvm/run.sh` with no arguments,
then individually with `--egress`, `--mcp`, `--auth` and `--auth-link`.
Run `tests/agyvm/verify-auth.sh` for the denied bridge and P0.5H.1 replay.

### Signed-out worker

| VM | Order | Handshake ms | Mean CPU | First 60 samples | Peak MiB | Peak tasks | Worker throttled periods / ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 GiB | 1 | 789.8 | 0.89% | 0.87% | 114.73 | 15 | 8 / 539.3 |
| 4 GiB | 2 | 2244.6 | 2.15% | 2.19% | 114.16 | 15 | 23 / 1462.9 |
| 4 GiB | 3 | 1750.9 | 1.63% | 1.66% | 112.21 | 14 | 18 / 1076.4 |
| 2 GiB | 4 | 452.7 | 0.53% | 0.50% | 109.72 | 14 | 4 / 359.8 |

**Eight offline checks passed. G0 remains blocked.** The four signed-out
boots stayed below the group budgets. The worker was throttled on all four.
Neither the parent nor the client was throttled. Both 4 GiB boots took
longer to reach sign-in than either 2 GiB boot, including after reversing
the order. Two observations per guest size do not establish a cause.
Keep the worker quota and the provisional startup allowance unchanged.
In the six runs with tasks, the longest wait for the group to drain after
the direct children exited was 6.441 ms. All eight runs ended with zero
AI tasks and no high, max or OOM events.

The harness samples an intentionally open signed-out CLI. The future
desktop must still start with zero AI processes. These results do not
cover a logged-in worker under load, live proxy costs, actual built-in
tool restrictions, data replay or impact on Plasma and KWin. Before
P0.6, complete the remaining isolation and desktop comparisons in
[sections 05–07](../docs/specs/2026-12-16-island-ai.html#p05), including
resource loss during work, repeated open/close and sustained usage.

## P0.5J

### Tool permissions and stdio discovery · 2026-12-20

**Offline probes passed. Authenticated MCP and built-in enforcement remain
BLOCKED.** The [Ask Review / Auto selector](../docs/specs/2026-12-16-island-ai.html#modes)
is a mockup. Neither mode grants desktop access in this prototype.

From `island-ai/`, run `./tests/agyvm/verify-tools.sh` with the same host
requirements and pinned 1.6.1 binary as [P0.5I](#p05i). Each invocation
boots two separate diskless, offline KVM guests with 3 GiB and two vCPUs.
No account, prompt, real source files or host sockets are required.
The three pairs used Go 1.27.4, the Fedora 43 kernel recorded in each
trace and the harness changes on top of `c7c99dc`. No desktop was loaded.
See [pair 1](tests/agyvm/fixtures/j-1.trace), [pair 2](tests/agyvm/fixtures/j-2.trace)
and [pair 3](tests/agyvm/fixtures/j-3.trace).

| Boundary | Observation across three pairs |
| --- | --- |
| Settings | Inotify observed access to Island's private settings and no access to the sibling Auto settings. Both files were synthetic. The Island file still matched the fixture after exit. |
| Discovery control | The exact stdio helper offered to the CLI initialized and listed one tool when started by the control. |
| Signed-out CLI | The probe sent ACP initialize and session/new with one fixed local MCP server. All three returned sign-in required. No helper marker was observed during the exchange. |
| Synthetic MCP | All 30 READ/SHARE cases negotiated before dispatch and checked the exact output through EOF, including the zero-byte response after revocation. |

The [worker configuration](internal/worker/settings.go) adds `unsandboxed(*)`
to the deny rules for file, command and URL access, following the
[CLI permission categories](https://antigravity.google/docs/permissions.md).
The read observation cannot establish which rules the CLI enforces.
The [signed-out probe](tests/agyvm/tools.go) uses the
[ACP session setup](https://agentclientprotocol.com/protocol/session-setup)
field for stdio servers. It accepts only the expected sign-in error and
never answers tool requests. A missing marker does not establish whether
the CLI supports this server after sign-in.

The second guest contains no CLI. Its [discovery fixture](tests/agyvm/discovery.go)
uses a bounded subset of the [MCP lifecycle](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle)
with integer IDs, a 32 KiB line limit and a fixed tool list. Only the
exact synthetic `find_files` call can reach the existing policy handler.
Tests reject out-of-order discovery, oversized input, an alternate tool
or source, duplicate source keys, a caller-supplied share flag and a
truncated request. This deliberately narrow fixture cannot serve arbitrary
MCP clients. The two guest paths never connect to one another.

G0 still requires a separately authorized, isolated test of authenticated
tool routing, actual built-in denials and local-only data handling across
history, caches and telemetry. The previous one-prompt budget is spent.

## P0.5K

Runtime memory pressure, crash, timeout and recovery. Measured on
2026-12-20 against `b4d634f` plus the [recovery harness](tests/agyvm/recovery.go).
Run from `island-ai/` with the offline toolchain and KVM prerequisites of
[P0.5D](#p05d). Recovery guests do not need an Antigravity binary.

```bash
./tests/agyvm/verify-recovery.sh --replay
./tests/agyvm/verify-recovery.sh
./test-offline.sh
```

Replay checks the six [recorded traces](tests/agyvm/fixtures/) named
`k-recovery[-low]-{1,2,3}.trace` and rejects ten intentionally corrupted
variants. The second command boots a 2 GiB guest followed by a 4 GiB
guest. The table covers three such pairs on Fedora kernel
`7.3.6-100.fc43.x86_64`, two vCPUs and Go 1.27.4. Each diskless guest
has no NIC, CLI, account, desktop or shared home. Its own AI cgroup has
a 640 MiB soft limit, 1 GiB hard limit and 256-task cap. Only the worker
has a CPU quota of half a logical CPU.

| Injected event | Runs | Pair elapsed (ms) | Cleanup (ms) | Required observation |
| --- | ---: | ---: | ---: | --- |
| Memory pressure after one chunk | 6 | 25.015–110.724 | 14.248–55.754 | Kernel high counter advances, client cancels, worker exits |
| Worker exits after one chunk | 6 | 4.553–10.116 | 0.485–1.187 | Exit 43, client rejects incomplete turn |
| Service exits after one chunk | 6 | 5.080–15.468 | 1.307–7.158 | Exit 44, worker sees EOF |
| Timeout before first chunk | 6 | 509.215–515.542 | 2.626–7.158 | 500 ms test deadline, worker accepts cancel |
| Worker ignores cancel after one chunk | 6 | 3512.390–3518.117 | 3006.435–3010.398 | Cancel received, only worker subtree killed after 3 s |
| Fresh synthetic request after each fault | 30 | 4.666–17.863 | 0.563–8.286 | Clean home, one expected chunk, end of turn |

Elapsed time starts before launching both peers and ends when their
cgroup drains. Cleanup starts when the supervisor finishes waiting for
the client. It excludes the subsequent 100 ms quiet period and resource
preflight. Each pair must finish within 5 s. The test uses short deadlines
to verify behavior independently of production timeout settings.

Only the first case lowers the guest worker's `memory.high` to 16 MiB,
then touches at most 24 MiB of private pages. The client checks
`memory.events` every 5 ms during this injection. The supervisor restores
the worker threshold before the fresh turn. Each boot registered 17–18
high events, with a parent peak of 18,833,408–19,107,840 bytes and zero
max, OOM or OOM-kill events. This probes throttling without exhausting RAM.

All 30 faults left zero AI tasks. The same unprivileged echo process
outside the AI group answered before the series and after every fault
and fresh request. The supervisor's open descriptor count stayed flat.
A surviving client rejects reuse of the broken session. The supervisor
starts a new pair explicitly after the quiet period and preflight.
The test never retries the failed request.

Two pilot failures exposed blocking in the harness. The worker now
accepts cancellation while a separate goroutine touches pages under
throttling. The client wraps its inherited input as a pollable pipe so
cancellation interrupts a pending read. A separate 2 GiB synthetic
load control passed the existing 60 s checks after the shared process
launch and cleanup changes.

**G0 remains blocked.** These are synthetic ACP and guest supervisor
results. The echo process cannot establish Plasma or KWin responsiveness.
Real service restart policy, authenticated agent load, persistent history
and desktop recovery still need independent verification.

## P0.5L

### KDE window lifetime and sustained streaming · 2026-12-20

**Passed the offline prototype checks in one complete run.** The
[recorded trial](tests/chatvm/fixtures/soak.trace) covers 100 window
lifetimes, an eight-second scroll without incoming data, 60 minutes of
synthetic streaming and a final minute at rest. The starting revision
was `3d93011` plus the P0.5L harness. The guest used Fedora 43, Plasma
and KWin 6.7.6, Qt 6.10.3, Wayland, Qt Quick software, 2 vCPUs and
8 GiB RAM. It had no NIC, provider, credentials or shared home.

From `island-ai/`, replay the evidence and its 14 negative controls.
The second command enforces the same thresholds on a separate full trace.

```bash
./tests/chatvm/verify-soak.sh
LC_ALL=C gawk -v order=soak -v gate=1 -f tests/chatvm/soak.awk tests/chatvm/fixtures/soak.trace
```

For fresh measurements, use the verified ISO and dedicated disposable
disk from [P0.2D](#p02d) and the SDK with m17n headers from [P0.5F](#p05f).
Keep the scratch directory private. The host requires at least 10 GiB
available before launch and stops the guest below 2 GiB available.
Allow about 68 minutes for the full run. Each command starts a fresh
snapshot. The pilot checks the wiring in two opens and 12 seconds of
streaming. It cannot satisfy the full gate.

```bash
set -euo pipefail
./tests/windowvm/run.sh --chat-pilot "$iso43" "$ISLAND_F43_DISK" > "$scratch/pilot.trace"
./tests/windowvm/run.sh --chat-soak "$iso43" "$ISLAND_F43_DISK" > "$scratch/full.trace"
LC_ALL=C gawk -v order=soak -v gate=1 -f tests/chatvm/soak.awk "$scratch/full.trace"
```

The [guest script](tests/chatvm/soak.sh) warms the desktop for two
minutes and measures one minute of idle CPU on either side of the trial.
It starts a Go feed and a 640 × 720 plasmawindowed test applet for
each cycle. Each must exit before the next launch. The AI slice has
640 MiB memory.high, 1 GiB memory.max and 256 tasks. The observer and
private bus run separately. An unchanged guest user must be able to
read the counters. The sampler records the selected memory source for
each desktop process, using RSS when PSS is unavailable.

The [Go fixture](tests/chatvm/burst.go) sends the ACP client a fixed
in-memory transcript per pull. One turn has 64 ordered synthetic IDs.
Every 250th turn starting at turn 126 cancels after ID 13 of that turn.
The client must send one cancel, reject reuse and begin a fresh turn.
The [QML fixture](tests/chatvm/Soak.qml) checks every delivered ID,
including the expected jump over the 51 cancelled IDs. It displays one
preview per batch above 192 preloaded rows. With one outstanding reply,
a nominal 40 ms timer waits for a synchronized swap before pulling
again. The first eight seconds of each minute scroll the diff and
exercise 60 Telex keys. For the remainder, the preview updates without
a scroll animation. The swap buffer holds at most 2,048 timestamps.
The probe uses 64-bit microseconds throughout the hour.

| Observation | Result |
| --- | --- |
| Open/close | 100/100 drained. Mean UI PSS for first and last ten opens was 30.15 and 30.04 MiB. |
| Streaming | 3,600,005 ms, 89,994 batches, 5,741,256 expected IDs delivered, 360 cancellations and no sequence errors. |
| Scroll | 30,741 swap intervals across 60 windows of eight seconds, 64.03 swaps/s. Control p95 18.211 ms. Highest window p95 19.672 ms (+8.02%), highest p99 28.159 ms. All 60 within +10%. |
| Delays | Largest scroll gap 54.519 ms, longest interval between replies 90 ms, longest observed receipt-to-swap 49 ms at millisecond resolution. |
| AI group | Peak 38.88 MiB and 14 tasks. No hard-limit or OOM events. CPU averaged 6.39% of one logical CPU, with a maximum of 7.75% across approximately 60 s rolling windows. |
| Memory trend | UI PSS 31.13 MiB at minute 1, 31.90 MiB at minute 60. Median group memory 38.33 MiB in the first ten minutes and 38.55 MiB in the last ten. |
| Desktop | Plasma averaged 0.07% and KWin 14.09% of one CPU during streaming. Plasma idle CPU measured 0.083% before and after. |
| Shutdown | Zero AI tasks and unchanged group CPU usage across the final 60 s. The empty slice still accounted for about 4.84 MiB. |

**Interpretation.** These are chat window swaps, not physical display
FPS or a measurement of all compositor frames. Plasma PSS finished
8,058 KiB above its initial idle value and KWin RSS 8,136 KiB higher.
KWin denied access to smaps_rollup. Its RSS includes shared pages.
Neither difference can be attributed to the AI alone from a single
boot. The measurements do not establish zero desktop cost or exclude
slow leaks. Compare repeated clean boots with an unmodified desktop
before setting release budgets.

**Earlier failures.** An initial run stopped making progress around
guest second 620. The harness now waits for PowerDevil before requesting
idle inhibition inside the guest and aborts after 90 seconds without a
streaming checkpoint. A single QML Connections target releases the last
reply instead of retaining a new closure per call. These changes were
tested together. The incomplete run is excluded from the table.

**G0 remains blocked.** The exercise covers the separate chat window.
It does not exercise production Island open/close, real agent memory,
MCP routing, permission enforcement, a real Stop button or daemon idle
timers. The fixture exits immediately after a trial. Full comparative
desktop testing and authenticated isolation remain separate work.

## P0.5M

**Interactive KDE sandbox**

This is a temporary test of the Island entry and a manual ACP text session.
It adds a sixth tab to a staged copy of the project plasmoid and syncs the
shared QML. Only the guest receives the panel, applet and trial service.
Use a clean Fedora 43 disk built by `tests/baseline/render/prepare43.sh`
and the corresponding pinned live ISO. The launcher checks the ISO and
local CLI digest. Only use your own trusted base disk.

The original Firefox 143.0.3 in the Live image exited with code 11 on
KWin 6.7.6 while processing a Wayland `wp_image_description_v1` event.
The interactive launcher caches nine pinned Fedora 43 browser RPMs in
`browser/` alongside the clean disk. It verifies their hashes and signatures,
then upgrades Firefox to 161.0 and installs matching dependencies inside
the disposable snapshot before Plasma starts. The original disk, host
browser and offline benchmarks stay unchanged.

From `island-ai/`, run the check before the interactive session.

```bash
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" check
tests/agyvm/kde/interactive/run.sh "$iso" "$disk" manual 0
```

The last argument to `manual` is the number of prompts already reserved
in the approved trial, from 0 through 4. For example, use `manual 1`
after a first attempt failed. Both the UI broker and worker start at
one of five used, leaving four. This is a test operator input. No account
state is read to infer how many prompts have already been sent.

Both modes use a disposable KVM snapshot with 2 vCPUs and 5,632 MiB RAM.
The guest sees virtual Ethernet via QEMU NAT, including when the host
uses Wi-Fi. No USB Wi-Fi passthrough, host directory, clipboard sharing
or forwarded ports are required. Guest output filtering allows loopback,
DHCP, QEMU DNS and public IPv4 HTTPS. The CLI runs in a separate network
namespace with only the restricted CONNECT path. The browser has wider
public HTTPS access than the CLI. The original no-NIC probes stay separate.

* **Check** verifies a public Google URL with curl, starts Firefox on that
  URL and checks for a live browser and content process after 12 seconds.
  It also verifies a signed-out CLI profile and worker TLS. A local worker with
  neither CLI nor proxy attached interrupts its first Vietnamese reply.
  QML must open a new session, receive two more replies and still display the partial first reply.
* **Manual** requires a dedicated personal test account. Verify extra
  credit overages are off in the CLI and, if used, the desktop app before
  entering 1 in Konsole.
  The private profile requests `useG1Credits=false`. This harness cannot
  independently verify account-level billing. Finish the official CLI
  flow inside the guest. Use Alt+Tab to return from Firefox to Konsole
  and open the CLI link in Firefox. Keep Konsole open, minimize it and
  click the top Island, then AI. Use synthetic text only. Never paste credentials
  in Island or in developer chat.
* The trial starts on Gemini Medium. The guest's home holds a folder `Mau` with
  an image, a PDF and a note to attach, and a virtual microphone repeats a
  spoken sample. Ask Review and Auto demonstrate the dropdown only.
  No MCP servers are registered, ACP permission requests are rejected
  and the existing CLI deny settings remain in effect.
* The worker accepts at most five manual turns per run, one at a time,
  up to 4 KiB UTF-8 each and 512 KiB of reply per turn. A send counts even
  on failure. No input is automatically retried. For a broken ACP stream
  use **Cuộc mới** to start a fresh conversation in the same isolated
  CLI profile. The old text stays visible locally. The new conversation
  receives no previous messages. Authentication, access and quota failures
  stop the trial. Stop or Exit ends the local worker.
  Closing the VM discards the browser profile and desktop changes.
  The worker ends after 40 minutes and the VM after two hours.
  Do not restart to replenish an agreed test budget.

The manual trace contains fixed stages, approved CLI destination names
and counters. No OAuth URL, terminal input, prompt or reply is exported
by the broker. The headless check additionally collects guest QML
diagnostics. The trial keeps bounded history in the guest broker and
polls while visible. The trial now has stored history, model choice and a
stop button. MCP and Auto execution remain outside this experiment.

**First manual failure.** Login and session selection succeeded. After
one reservation the worker returned a generic protocol error and exited
with code 46. The original trace cannot identify the offending frame.
An offline transcript reproduced that error with an array in an
[ACP tool update](https://agentclientprotocol.com/protocol/v1/tool-calls).
Only agent message chunks in the active session are shown as chat
text. The interactive connection lifetime is bounded by the trial instead
of a fixed 75-second tunnel age. Each prompt then timed out after 65
seconds; today a turn ends after 3 minutes without any sign from the CLI. Fixed failure labels distinguish transport, RPC and decoding
errors without recording prompts or raw responses.

**Manual retest, 20 December 2026.** The replacement session inherited
one spent turn. Login succeeded and turns 2–5 reached the completion
marker. This exhausts the five-turn budget. An empty response can also
produce that marker. The VM was shut down and the temporary session
discarded. The tester reported a plain transcript, height overflow,
white text on white and refusals on some OS and hardware questions.
The trial has no system information tool. The trace cannot attribute a
refusal to any specific proxy decision.

**Offline experiments.** See the
[Agent panel preview and S33–S37 plan](../docs/specs/2026-12-16-island-ai.html#agent-panel).
P0.5N starts with fixed geometry and contrast before structured messages,
keyboard navigation and separate diff drafts. P0.5O uses a fake read-only
system information source to test separate READ and SHARE decisions.
Live MCP calls need a separate scope and budget. G0 remains blocked.

## P0.5N.1

**Quick Chat geometry and contrast · 21 December 2026.** Only the
[VM trial view](ui/TrialChat.qml) changed.
The popup measures an outer item capped at 350 logical pixels. The trial
reserves 150 pixels for the desktop panel, tabs, padding and shadow.
The transcript takes the remaining space above a separately scrolling
prompt. Paired, opaque light and dark colors keep both fields readable
over a mismatched background.

Run [the Qt Quick regression](ui/tst_TrialGeometry.qml)
inside a disposable Fedora 43 test environment with Qt 6 Quick Test,
the Plasma D-Bus QML module and a Qt 6 test runner. From this directory
use a private session bus with no trial service. The test uses synthetic
text and requires no network, agent or login.

```bash
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QUICK_CONTROLS_STYLE=Basic \
  dbus-run-session -- qmltestrunner -input ui/tst_TrialGeometry.qml
python3 tests/agyvm/kde/interactive/test_morph_geometry.py
```

* The fixture uses a Loader in an implicitly sized ColumnLayout. Forcing
  the view to fill a fixed rectangle masked the original failure.
  The previous build grew to 17,619 px with a 32 KiB transcript and a
  4 KiB draft in the 260 px fixture. Its white-on-white ratio was 1.00:1.
* Tests cover 300, 368 and 440 px widths, a 260 px allocation, the
  350 px cap, both scroll regions, Send/Stop visibility, selection and
  placeholder colors, and rendered field borders. The first color fix
  left a 1.98:1 border on white. The reviewed colors exceed 3:1 for
  borders and 4.5:1 for text.
* The regression passed on Qt 6.10.3 Basic and Fusion offscreen, then
  Breeze Light and Dark on Wayland at 100%, 150% and 200% scale. The
  runner used the Qt Quick Test library through a temporary launcher.
  Breeze emitted the same TextArea-to-QQuickTextInput warning in both
  baseline and updated runs. The test checks the Stop label and bounds
  synchronously with the injected state to avoid racing an offline poll.
  It does not test cancellation against a live backend.
* In separate no-NIC Fedora 43 Plasma 6.7.6 Wayland snapshots, the
  visible IslandPopup and IslandMorphWindow stayed at 411 and 468 px
  respectively, including their surrounding chrome. The chat stayed
  at 350 px during long text, interruption and recovery. A temporary
  probe injected synthetic content into the guest copy with polling off.
* This baseline rendered plain text. Smaller
  work areas, Expanded/Pinned, a dedicated high-contrast theme
  and full S33–S34 release checks remain open. G0 remains blocked.

## P0.5N.2

**Agent panel in Quick Chat · 21 December 2026.** The interactive VM
loads [AgentPanel.qml](ui/AgentPanel.qml) beside
the composer. The screenshots below show synthetic messages rendered
by the Qt Quick test view at 368 × 350 logical pixels.

| Light · Markdown | Dark · Go snippet |
| --- | --- |
| ![A heading and two list items](../docs/media/island-ai-panel-light.png) | ![Code with a copy button](../docs/media/island-ai-panel-dark.png) |

The trial keeps one in-memory transcript. Each message has a conversation
number, a message ID and a role. Go buffers at most 32 KiB of response
text per turn. QML displays plain preview chunks of up to 512 UTF-16 units.
At completion or interruption Go replaces the preview with typed blocks.
Only assistant prose, headings and list items accept generated formatting
for emphasis, inline code and line breaks. Raw HTML and links stay inert.
Unfinished fences remain readable. Fenced code and diffs have a copy
button. Tables and diffs use plain monospaced text and horizontal scrolling.
This is a Markdown subset. Above 256 blocks the answer falls back to literal
text. Large code blocks split into 4 KiB sections with copy per section.

### Incremental delivery

* The existing guest D-Bus method checks the owner of
  `org.kde.plasmashell`. Action replies carry status. The client starts
  with `poll:0:0` and continues with `poll:<Next>`. The two cursor fields
  count committed blocks and preview bytes. A new committed block
  invalidates the previous preview offset. A fresh Loader can read back
  the transcript without resending prompts.
* A page contains at most 20 new blocks, up to 4 KiB of unseen preview
  and at most 32 KiB of JSON after escaping. `More` delays the next send
  until the panel catches up. Polls are serialized, 40 ms apart during
  streaming and 900 ms during login or recovery. Hidden and idle panels
  stop polling. Scrolling up suspends following until the reader returns
  to the end or selects **Tin mới**.
* The sandbox has the same five-turn cap, disabled tools and demonstration
  mode selector. The system information tool and new conversation
  shortcuts are separate work. No desktop installation changes.

### Offline checks

Run `./test-offline.sh` from this directory and the Qt Quick command
under [P0.5N.1](#p05n1). The Go tests start a private D-Bus daemon.
[Panel tests](internal/broker/panel_test.go) cover pagination, replay,
interruption and recovery. [Markdown tests](internal/broker/markdown_test.go)
exercise split fences, UTF-8, hostile markup, empty previews, lists,
tables and diffs. The UI test clicks Copy, pastes into the guest composer,
checks long stream scrolling, duplicate delivery and the original
geometry and contrast cases.

| Synthetic test | Measured result |
| --- | --- |
| Qt 6.10.3 Basic and Fusion offscreen, Breeze Light and Dark on Fedora 43 Plasma 6.7.6 Wayland, each at 100%, 150% and 200% | All 12 configurations passed |
| Private bus, five 32 KiB answers, 128 updates of 256 bytes each | 53,763,055 → 394,672 bytes of JSON replies, including send and finalization |
| One additional poll at the end | 164,075 → 89 bytes |

The comparison used identical synthetic prompts and an empty model label
on both builds. These are response payloads before D-Bus framing.
`TestPanelWireBudget` uses a nonempty fixture model and checks the total
stays below three times the raw answer bytes. The Wayland test runner
reported a Breeze TextArea warning and a portal registration warning.

### Short integrated VM check

A temporary guest harness connected the real Plasma widget and the Go
Dispatch method to a synthetic worker in two no-NIC Fedora 43 KVM
snapshots (2 vCPUs, 5 GiB RAM). Both views recovered from an interrupted
reply, started a fresh session without retrying the prompt, and displayed
two subsequent completions. The last response included 100 text chunks
spaced 49 ms apart. Chat height stayed at 350 logical pixels.

| View | Samples | Animation interval p95 / p99 | Shell PSS before / during / after stream |
| --- | ---: | ---: | ---: |
| IslandMorphWindow | 443 | 15.00 / 16.81 ms | 449.6 / 503.0 / 504.0 MiB |
| IslandPopup | 443 | 14.96 / 16.18 ms | 458.5 / 519.6 / 520.5 MiB |

These are short, single-run observations. A guest-only Qt FrameAnimation
probe sampled the animation clock during streaming. It cannot measure
actual display presentation latency. PSS covers all of plasmashell,
including popup and graphics allocations. The final sample was taken
with the panel open. A matched desktop baseline, repeated open/close
cycles and a long stream are still needed to judge the idle memory
budget and complete S35. G0 remains blocked.

## P0.5N.3

**Repeated open and close · 21 December 2026.** This round measured the
memory left in plasmashell after the AI tab is closed. It fixed one leak
and two lifecycle defects. The Quick Chat budget in section 06 of the
specification is still not met in IslandPopup.

### Changes

* [TrialChat.qml](ui/TrialChat.qml) issued each
  D-Bus request with the one-argument `asyncCall` and connected a closure
  that captured the reply. The reply object was never collected. A probe on
  Qt 6.10.3 collected 0 of 20 such replies after unload and `gc()`, and 20
  of 20 with the three-argument form. Dispatch now uses
  `asyncCall(message, received, received)` and destroys the reply on every
  path.
* A reply that arrived after the Loader unloaded the chat raised a
  `TypeError`, because `deleteLater` leaves the item reachable while its
  context is gone. The chat sets `disposed` on destruction and ignores late
  replies.
* [AgentPanel.qml](ui/AgentPanel.qml) could fire
  its zero-interval `tailLayout` timer after destruction, in about 1 of 20
  Fusion 200% runs. It now stops `tailLayout` and the copy-label timer on
  destruction and refuses to restart them.

### Offline checks

[tst_DbusReplyLifecycle.qml](ui/tst_DbusReplyLifecycle.qml)
drives the real dispatch path. Its unload-before-reply case failed 5 of 5
times before the fix. A separate contract case checks reply collection on
`DBus.SessionBus` directly. It cannot observe the reply inside TrialChat,
so the leak itself is covered by the probe and the KVM runs below.
[tst_AgentLifecycle.qml](ui/tst_AgentLifecycle.qml)
checks that hidden panels stop timers and polls, that 20 load and unload
cycles destroy every panel, and that replay after reopening adds no
duplicates. All three Qt Quick test files passed 21 of 21 cases on Qt
Basic and Fusion offscreen at 100%, 150% and 200%. The flaky case passed
20 of 20 repeated Fusion 200% runs after the timer change, against 19 of
20 before. `./test-offline.sh` passed.

### Repeated open and close in KVM

A temporary guest harness ran in no-NIC Fedora 43 Plasma 6.7.6 Wayland
snapshots (2 vCPUs, 5 GiB RAM). Each cycle opened the AI tab, streamed
three synthetic replies, collapsed the view and sampled PSS, then switched
to Timer, called `gc()` and sampled again. The baseline is the median of
five samples on Timer before the AI tab was first opened. Values cover all
of plasmashell and come from a single run each.

| Run | First cycle step | Growth after release | Released, last 3 cycles vs baseline |
| --- | ---: | ---: | ---: |
| Timer only, 15 cycles | 0.4 MiB | 60 KiB/cycle | +1.9 MiB |
| IslandMorphWindow, previous code, 15 cycles | 9.4 MiB | 441 KiB/cycle | +16.8 MiB |
| IslandMorphWindow, fixed, 15 cycles | 10.1 MiB | 204 KiB/cycle | +12.9 MiB |
| IslandMorphWindow, fixed, 40 cycles | 9.4 MiB | 96 KiB/cycle (cycles 20–40) | +7.7 MiB |
| IslandPopup, fixed, 15 cycles | 10.8 MiB | 246 KiB/cycle | +15.4 MiB |

* In the 40-cycle run plasmashell returned about 7.8 MiB between cycles 19
  and 20. The cause is unknown. The whole-run slope is negative because of
  that drop, so the table uses cycles 20–40.
* In IslandPopup and in a run that opened the tab without replies, PSS
  with the panel collapsed stayed nearly flat, at 62 and 64 KiB per cycle.
  Released PSS rose towards that level and did not exceed it. This looks
  like memory freed by the panel and kept by the allocator rather than a
  second leak. It still counts against the budget.
* The first opening costs about 10 MiB, roughly 3 MiB without replies.
  Markdown, code fonts and text controls add the rest. Preloading fonts and
  controls before the baseline moved about 3 MiB of that step into the
  baseline and left the later growth unchanged. These single runs vary by
  up to ±100 KiB per cycle.

The D-Bus leak and the two lifecycle defects are fixed. After this round
IslandPopup kept about 15 MiB after use, above the 10 MiB Quick Chat
budget. [P0.5N.4](#p05n4) reduced the panel footprint.

## P0.5N.4

**Lighter panel · 21 December 2026.** This round reduced the memory of the
open AI panel while keeping the Breeze controls, so the composer keeps
spell checking, its context menu and the system theme.

### Changes

* Three glyphs pulled in fallback fonts on Fedora 43. The fullwidth `＋`
  loaded a CJK font of about 2.3 MiB, `✦` and `↓` loaded two more. The
  attach button now shows `+` with the same accessible name, the sparkle is
  a 6 × 6 drawn diamond ignored by screen readers, and the new-messages
  button reads **Tin mới**.
* [AgentPanel.qml](ui/AgentPanel.qml) chooses row
  delegates with `DelegateChooser` instead of a Loader per row. User,
  notice and error rows use `Text`, so they are no longer selectable. Code,
  diff and table blocks keep selectable text and copy buttons. The
  transcript `cacheBuffer` is 64 instead of 320. The streaming preview keeps
  settled 2,048-character chunks plus one active chunk, still capped at
  64 KiB, instead of up to 128 rows of 512 characters. Chunk boundaries do
  not split surrogate pairs, CRLF or Vietnamese combining marks.
* Review found two regressions in the first version: a stream could stop
  following the tail on an overflowing transcript without showing **Tin
  mới**, and a code block taller than the view could loop on layout. Both
  are fixed and covered by tests.

Measured alternatives that were not adopted: replacing Breeze controls with
Qt Quick Templates saved about 0.8 MiB in IslandPopup. Unloading the panel
on collapse and releasing window resources raised the collapsed level.

### Checks

[tst_AgentFootprint.qml](ui/tst_AgentFootprint.qml)
checks that no visible label uses the three glyphs, that every delegate
kind is instantiated and scanned, the row types, the cache buffer, the
preview row bound, chunk boundaries and the 64 KiB cap, and following the
tail with tall code. It failed 6 of 6 cases on the N.3 files and 2 cases on
the first N.4 version. All four Qt Quick test files passed 29 of 29 cases
on Basic and Fusion at 100%, 150% and 200%. The Breeze style offscreen
fails cases that count running timers, because the Breeze scroll bar keeps
a one-second hide timer without a pointer. The functional and contrast
cases passed when that timer was excluded.

### 40 cycles in KVM

Same harness and timeline as [P0.5N.3](#p05n3), with the final files.
Values cover all of plasmashell and come from a single run per view.

| View | First cycle step | Highest released | Growth, cycles 20–40 | Released, last 3 cycles vs baseline |
| --- | ---: | ---: | ---: | ---: |
| IslandMorphWindow | 10.0 MiB | +14.4 MiB | 83 KiB/cycle | +8.5 MiB |
| IslandPopup | 10.7 MiB | +15.9 MiB | 59 KiB/cycle | +9.4 MiB |

* **Corrected on 22 December 2026.** These numbers are PSS, and the first
  reading of them was wrong. The 7 to 8 MiB returned about six minutes after
  the first opening is not memory freed by plasmashell: another guest process
  starts sharing the Qt libraries, so the shared pages are divided by one more
  process. Private_Dirty and RSS stay flat at that point, and it happens
  without the AI tab too. Do not use the table as proof that the views fit the
  10 MiB budget. [P0.5N.5](#p05n5) has the Private_Dirty results.
* The unreviewed N.4 version measured +5.8 and +9.8 MiB. Runs of the same
  build differ by up to about 3 MiB.

The open items of this round were closed in [P0.5N.5](#p05n5). G0 remains
blocked.

## P0.5N.5

**Resizable AI tab and leak check · 22 December 2026.** The AI tab follows the
mockup in the [spec](../docs/specs/2026-12-16-island-ai.html#agent-panel) and
can be resized. The other five tabs keep their size. The AI tab still exists
only in the VM trial.

| Smallest size | Dragged to 600 × 800 |
| --- | --- |
| ![AI tab at its natural size](../docs/media/island-ai-resize-min.png) | ![AI tab resized, stopped above the bottom panel](../docs/media/island-ai-resize-max.png) |

### Changes

* Header, composer, tool row, colours and message rows match the mockup. The
  `✦`, `＋` and `↑` glyphs are back, with explicit symbol fonts.
* The window can be dragged between its natural size and 600 × 800 logical
  pixels, less when the screen has less room. IslandMorphWindow grows on both
  sides of the pill and remembers the size until Plasma restarts. IslandPopup
  uses the resizing of Plasma popups, and Plasma stores that size itself.
* A reply that is not valid JSON shows an error instead of throwing.
* With the KDE desktop style the review selector raised a `TypeError` each time
  the tab opened. It is fixed, and the harness now prints such errors instead
  of dropping them.

### Memory

Since 21 December 2026 only growth fails a run: more than 128 KiB per cycle of
Private_Dirty over cycles 20–40 or over the last ten, released or closed. The
level is reported, with a warning above 20 MiB. The rules are in the
[harness README](tests/agyvm/kde/cycles/README.md).

**The growth came from command names, not from the AI tab.** Plasma keeps every
distinct command string of an `executable` data source for good, and the widgets
numbered theirs. In an allocation trace of the old build, 91% of the tracked
main-heap memory still held at cycle 40 was these names. Commit `698739a` reuses
the names, and the same trace then showed none. All values below include that
fix. Level is Private_Dirty over the last three cycles, against the start.

| Run, 40 cycles unless noted | Level | Growth, second half | Result |
| --- | ---: | ---: | --- |
| IslandMorphWindow, no resizing | +8.8 MiB | 28 KiB/cycle | pass |
| IslandMorphWindow, no resizing | +10.3 MiB | 35 KiB/cycle | pass |
| IslandMorphWindow, no resizing | +8.5 MiB | 42 KiB/cycle | pass |
| IslandMorphWindow, 10 resizes per cycle | +10.0 MiB | 39 KiB/cycle | pass |
| IslandMorphWindow, 10 resizes per cycle | +8.5 MiB | 41 KiB/cycle | pass |
| IslandMorphWindow, 10 resizes per cycle | +8.3 MiB | 32 KiB/cycle | pass |
| IslandMorphWindow, 10 resizes per cycle | +8.6 MiB | 36 KiB/cycle | pass |
| IslandMorphWindow, 10 resizes, 80 cycles | +9.6 MiB | 12 KiB/cycle | pass |
| IslandMorphWindow, 50 resizes, 30 cycles | +11.0 MiB | 2 KiB/cycle | pass |
| IslandPopup, 10 resizes per cycle | +14.3 MiB | −11 KiB/cycle | pass |
| IslandPopup, 10 resizes per cycle | +14.2 MiB | 31 KiB/cycle | pass |

* **Corrected on 22 December 2026.** An earlier version of this section listed
  13 other runs, two of them failed. Plasma had locked the VM after five minutes
  and then turned the display off, so from about cycle 18 on they measured a
  hidden panel. None of them counts. The harness now keeps the session unlocked
  and fails any run that was locked or blanked.
* The two failures did not recur. They were a 2.5 MiB step at cycle 28 and a
  1.1 MiB rise over the last ten cycles. What allocated that memory behind the
  lock screen was not traced.
* Resizing does not leak in these runs. Growth is the same with and without it,
  and 1,500 resizes did not add more.
* Most 40-cycle runs still rise by about 30 to 40 KiB per cycle, with or without
  resizing. Over the second half of the 80-cycle run this was 12 KiB per cycle.
  In that run the native heap grew by 12 KiB in total after cycle 20. The level
  moves up and down by up to 1 MiB with the JavaScript heap.
* Two runs were discarded because the harness failed, not the tab. A broken pipe
  in the guest script ended one at cycle 15, which is fixed. The other VM stalled
  while booting, before the widget was installed.

### Checks

128 of 128 Qt Quick cases pass on Basic, Fusion and the KDE desktop style at
100%, 150% and 200%. The geometry test for the other five tabs and the 21
verdict checks pass.

The KDE style exposed three defects, now fixed. A quick second click on the
settings button was lost while its menu faded out, the review menu stayed
visible for a moment on a narrow tab, and the highlight did not fill the row.

### Limits

* Resizing was driven by the harness. Dragging with a real mouse was tested only
  offscreen.
* The VM renders in software. A real GPU driver was not measured.
* plasmashell on a real desktop, without the AI tab, still grew from 306 to
  507 MB in four hours with the fix. The source is unknown.

G0 remains blocked.

## P0.5N.6

**Context, models and voice in the composer · 23 December 2026.** The composer
takes images, text files, PDFs, files found with `@` and voice clips, and lets
the user choose a Gemini model and its effort. It follows the
[composer drawing](../docs/specs/assets/2026-12-22-composer-mockup.html) and the
[decisions](../docs/specs/2026-12-16-island-ai.html#composer-context) of
22 December. At that date it existed only in the VM trial.

**The five acceptance turns with a real account are done**, see
[Real account](#p05n6-real). What was not tried is under [Limits](#p05n6-limits).

### How content travels

* The broker reads files, the clipboard and the microphone outside the sandbox,
  only after an action of the user, and passes the content on through ACP. The
  CLI gets no real path and no file tool. Every deny rule stays in place.
* A message holds up to 5 items and 20 MiB. Images are decoded and encoded
  again, which removes their metadata. Text that looks like it holds a key or a
  password needs a second confirmation.
* `@` searches the added folders only. Hidden and key files are never listed.
  The kernel refuses links in the call that opens a file (`openat2`), so
  swapping a file or folder for a link leads nowhere.
* 🎙 appears only when the CLI accepts audio, the PipeWire tools exist and a
  microphone is present. The check opens no microphone. A recording ends after
  two minutes, when the tab is left, when the screen is locked, when the panel
  stops asking, or when the microphone is unplugged. None starts while the
  screen is locked.
* ■ ends only the current answer. A model change that breaks the connection
  keeps the transcript, the items and the sign-in.

### Reviews

A fresh Claude and Gemini Neon each read the whole branch before the final
runs. Both found defects that the tests had missed. The worst: **＋ → Thêm tệp…
attached nothing**, because the tests passed a JavaScript array where the real
dialog returns a `list<url>`. The confirmed defects got tests that failed before
the fix, except two small ones: the keyboard focus of the settings menu, and a
screen that is locked before the broker starts.

One text of the approved drawing changed. The `@` list said that only the first
50,000 files were searched, but it also says so when time or folder depth was
the limit. It now reads "Mới tìm trong một phần thư mục".

### Checks

* 330 of 330 Qt Quick results pass in each of nine configurations: Basic, Fusion
  and the KDE desktop style at 100%, 150% and 200%.
* The offline suite passes, with the race detector. Statement coverage of
  `internal/` is 87.8%.
* The headless VM run passes. The voice run in the VM passes 13 of 13 steps with
  a virtual microphone, among them unplugging, locking and unlocking.
* An early run with a real account read a test image correctly. Of a synthetic
  clip saying "lemon thirty six" it understood the number. See the
  [probe results](tests/agyvm/kde/media/README.md).

<a id="p05n6-real"></a>
### Real account

On 23 December the user signed in inside the VM, on two sessions, and sent five
turns with CLI 1.6.2, the first three with `gemini-helium`. The files came from
the project, the microphone was virtual. The broker's trace names the markers found in a reply,
and the user's screen recordings show all five.

| Turn | Sent | Result |
| --- | --- | --- |
| 1 | an image, a note, a PDF and two voice clips in one message | pass: `CAM 47`, `KIWI 58`, `LAM 82` and "lemon 36" for both clips |
| 2 | a PDF found with `@` | pass: `LAM 82` |
| 3 | a long answer, to be stopped with ■ | ended by itself before ■ was pressed |
| 4 | the model changed to `gemini-4-hydrogen`, effort High, in the same conversation, then a question about the earlier PDF | pass: `LAM 82` |
| 5 | a long answer, stopped with ■ after it had begun | pass: the text stayed, followed by "[Đã dừng.]" |

In both sessions the model was also changed before the first message, and the share
notice appeared before the first files left the VM. In turn 3 the trace also
says `saw=voice`. That is a false match on the 36 streets of old Hanoi.

**A KDE file dialog locked the Island.** The user found it before the first turn.
The dialog was modal, so the Island took no key or click while its caret went on
blinking, and the Island covered the dialog's title and path. The dialogs are now
not modal, the folder dialog has a title and a clear button, and the Island steps
behind a dialog until it gets the keyboard back. This was reproduced and checked
with the real dialog on a virtual screen, and in the second session the user added
a folder with it. The offscreen tests had missed it: they use Qt's own dialog.

### Memory

Each cycle streams the fixture answers, attaches two images, a PDF and a text
file, records a short clip, opens and closes the ＋ menu, the folder list, the
model menu, the `@` list and the settings, and removes all 5 items. It does not
play the clip or open the share notice. The limit is that of
[P0.5N.5](#p05n5): 128 KiB per cycle over cycles 20–40 and over the last ten,
released and closed.

| Run, 40 cycles | Level | Growth, cycles 20–40 | Growth, last ten | Result |
| --- | ---: | ---: | ---: | --- |
| IslandMorphWindow 1 | +21.3 MiB | 43 KiB/cycle | 50 KiB/cycle | pass, level warning |
| IslandMorphWindow 2 | +21.5 MiB | 41 KiB/cycle | 59 KiB/cycle | pass, level warning |
| IslandMorphWindow 3 | +20.9 MiB | 29 KiB/cycle | 40 KiB/cycle | pass, level warning |
| IslandPopup 1 | +23.7 MiB | 41 KiB/cycle | 42 KiB/cycle | pass, level warning |
| IslandPopup 2 | +26.4 MiB | 46 KiB/cycle | 77 KiB/cycle | pass, level warning |
| IslandPopup 3 | +22.9 MiB | 35 KiB/cycle | 0 KiB/cycle | pass, level warning |

* The table shows the released values. The closed ones stay below 64 KiB per
  cycle. No timer ran in a closed tab and no staged file was left.
* **The level is higher than before the composer**, when it was 8 to 14 MiB.
  17 to 20 MiB of it come with the first cycle, which loads every new part once.
  All runs are above the 20 MiB at which the harness warns. A warning does not
  fail a run.
* Growth is about the same as in P0.5N.5, 30 to 50 KiB per cycle in the second
  half. Why it does not reach zero was not traced here either.
* The microphone and the model list are fixtures in these runs, so they say
  nothing about PipeWire.
* The runs used the code before the file dialog fix, which these cycles do not
  reach. A run before the review fixes also passed and is not listed.

<a id="p05n6-limits"></a>
### Limits

* Turn 5 was the last one, so no message was sent to the real service after a
  stop. All approved turns are spent.
* The file dialog fix has tests and was tried by the user, but no second reviewer
  has read it.
* No real microphone was used, and no Bluetooth headset, whose delay before the
  first sound is unknown.
* These were tested only offscreen or by the harness: dragging files in, typing Vietnamese with an input method, pasting an image, and
  screen readers.
* Playback of a clip goes on when the tab is left.
* While files are read or searched, a running answer pauses on screen for up to
  a few seconds. ■ and sign-out do not wait.
* The VM renders in software.

G0 remains blocked.

## P0.5N.7

**New look and conversation history · 25 December 2026.** The tab follows the
[approved drawing](../docs/specs/assets/2026-12-23-island-ai-v2.html), and
conversations are stored on disk, so they survive a restart of Plasma. The
trial throws the VM's disk away at its end, and the conversations with it. The
decisions are in the
[design](../docs/superpowers/specs/2026-12-23-island-ai-ui-v2-history-design.md).
At that date it existed only in the VM trial.

### Checks

* 19,980 Qt Quick results pass, none fail, over Basic, Fusion and the KDE desktop
  style at 100%, 150% and 200%.
* The offline suite passes. Statement coverage of `internal/` is 89.9%.
* The headless VM run passes 13 of 13 steps: two conversations, rename, archive
  and undo, a restart of `plasmashell`, opening and continuing the first one, a
  zip, a deletion. The answers in it are scripted; no account is used.

### Benchmarks

There is no "before" for the first five rows: nothing was stored until now.

| What | Target | Measured | Result |
| --- | --- | --- | --- |
| First list page, 1,000 conversations | p95 ≤ 50 ms | 0.50 ms, search 0.69 ms, with opening the store 4.1 ms | met |
| Open a 1 MiB conversation, first page | p95 ≤ 50 ms | 1.9 and 4.2 ms (two kinds of text) | met |
| Record a message, with `fsync` | p95 ≤ 20 ms | question 4.5, new conversation 9.2, answer 8.2 ms | met |
| Rebuild the index, 50 MiB | ≤ 2 s | slowest 0.23 and 0.36 s, file cache warm | met |
| Zip of 50 MiB | ≤ 5 s, ≤ 8 MiB extra memory | repeated text 0.24 s, random text 1.84 s; 1.2 MiB | met |
| Growth in the VM, 40 cycles | ≤ 128 KiB per cycle | see [Memory](#p05n7-memory) | met |

The disk was an NVMe drive, with 300 samples for each p95. These rows time the
store alone, without the request over D-Bus, the conversion of the Markdown and
the drawing; "record a message" leaves out the small separate write that notes
the CLI session. In the panel tests the first 50 of 1,000 simulated rows stood
after 20 to 26 ms, and 11 rows were kept alive.

To repeat, from `island-ai/`, with an empty folder on a real disk:

```bash
ISLAND_BENCH_DIR=/path/to/empty/folder go test ./internal/history -run '^$' -bench . -benchtime 300x
```

`BenchmarkRebuild50MiB` and `BenchmarkZip50MiB` are slow: run them alone with
`-benchtime 5x`. The memory runs are described in the
[cycles README](tests/agyvm/kde/cycles/README.md).

<a id="p05n7-memory"></a>
### Memory

Each cycle opens the tab and the history with 200 stored conversations, scrolls
through all of them, opens a row menu and another conversation of about 40 KiB,
then closes. The limit is that of [P0.5N.5](#p05n5). Measured on 25 December 2026
with commit `d252b0d`. The only later change to the panel measures the room
after the last answer once more.

| Run, 40 cycles | Level | Growth, cycles 20–40 | Growth, last ten | Result |
| --- | ---: | ---: | ---: | --- |
| IslandMorphWindow 1 | +23.4 MiB | 17 KiB/cycle | 37 KiB/cycle | pass, level warning |
| IslandMorphWindow 2 | +24.9 MiB | −7 KiB/cycle | 43 KiB/cycle | pass, level warning |
| IslandMorphWindow 3 | +25.2 MiB | 25 KiB/cycle | 46 KiB/cycle | pass, level warning |
| IslandPopup 1 | +30.1 MiB | 27 KiB/cycle | 13 KiB/cycle | pass, level warning |
| IslandPopup 2 | +27.0 MiB | 8 KiB/cycle | 12 KiB/cycle | pass, level warning |
| IslandPopup 3 | +31.8 MiB | 13 KiB/cycle | −74 KiB/cycle | pass, level warning |

* All 240 cycles showed the 200 rows, the menu and the conversation. No timer of
  the closed tab was running at the one sample taken in each cycle.
* **The level is higher than in [P0.5N.6](#p05n6)**, when it was 21 to 26 MiB.
  21 to 28 MiB of it come with the first cycle, which loads every part once.
  All runs are above the 20 MiB at which the harness warns.
* Growth over cycles 20–40 is at most 27 KiB per cycle; in P0.5N.6 it was 29 to
  46. The two cycles do different things, so this compares levels of growth and
  not the same work.
* These cycles send no message and make no zip.
* After the eight small interface changes (commit `b034a62`) four more runs of 40
  cycles passed. Growth over cycles 20–40 was 20 KiB per cycle in IslandMorphWindow
  and −1 in IslandPopup with the history cycle, 12 and 13 KiB with the plain
  cycle. One further VM stalled while starting and gave no numbers; it was run
  again. The level was 19 to 27 MiB.

### Limits

* In the VM trial a broker that is killed leaves its folder `/tmp/egress` behind,
  and the next one does not start until the VM is started again. The stored
  conversations are not affected. A restart of Plasma does not end the broker.
* Reopening a conversation was tried with a real account on 25 December 2026, in
  four turns: a word was sent, a second conversation was held, and the first was
  opened again. Gemini knew the word, and knew it again after the model was
  changed. This was within one run of the VM. Reopening after a restart of the
  CLI was tried with the scripted agent only.
