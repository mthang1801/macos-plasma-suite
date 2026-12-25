# Island AI on the owner's desktop: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax. The coder never commits; the orchestrator runs KVM and commits.

**Goal:** the finished AI chat runs as a user service on one real desktop, with the sign-in `agy` already has, and goes on answering when the tab is closed.

**Architecture:** the helper moves out of the test folder into `internal/broker` (what the tab talks to) and `internal/worker` (what runs in the sandbox). `cmd/island-ai` joins them for the desktop; `tests/agyvm` joins the same packages for the VM. A supervisor in the broker starts and ends CLI runs as needed.

**Tech stack:** Go 1.27, godbus, bubblewrap, xdg-dbus-proxy, systemd user units, QML (Qt 6, Plasma 6), bash.

**Spec:** `docs/superpowers/specs/2026-12-25-island-ai-real-desktop-design.md`. It decides wherever this plan is silent.

## Global constraints

- Steps 1 to 3 of the spec only. Nothing is installed on the host, no account is used, no message leaves. Step 0 passed on 25 December 2026.
- Never read, copy or list the owner's `~/.gemini` or password store. Never call `agy logout`. Run `agy` only as `--help` or `--version`.
- Paid credits stay off: `"useG1Credits":false` in Island's settings.
- RED first, for the right reason, then the code. No test is weakened to pass.
- `GOWORK=off GOPROXY=off`; no new dependency.
- User texts are Vietnamese with full accents, comments English and short.
- Limits: helper alone at most 40 MiB; service `MemoryHigh=640M MemoryMax=1G TasksMax=256 CPUQuota=50%`; plasmashell at most 128 KiB more per opening.
- Temporary files go to a folder of one's own under `/var/tmp` and are deleted at the end.

## Review focus

1. A message pressed while the CLI is just being let go: it is sent once, never lost, never twice.
2. The tab closed and opened again in the middle of an answer: all text there, in order, once.
3. Suspend in the middle of an answer: the 3 minutes of silence must not count the time asleep as an answer lost if data comes on.
4. KWallet locked or its question refused: the tab says so and a later try works.
5. `agy` replaced on disk while a CLI run uses the old file: the run goes on, the next start checks the new file.

---

### Task 1: The helper as packages (spec step 1)

**Files:** create `island-ai/internal/broker/`, `island-ai/internal/worker/`, `island-ai/internal/tunnel/` (moved from `tests/internal/tunnel`); modify `island-ai/tests/agyvm/*.go`; tests move with their code.

| From `tests/agyvm` | To |
|---|---|
| `compose.go`, `history.go`, `panel.go`, `markdown.go`, the broker half of `interactive.go`, the catalogue checks of `manual.go` it needs | `internal/broker` |
| the session half of `manual.go`, `live.go` (`liveExchange`), `linkCheck`'s relay, `checkProfile`, the settings text | `internal/worker` |
| `init`, kernel words, `kde`, `demo`, `media`, `recovery`, `load`, `mcp`, `discovery`, `tools`, `historyrun`, `voicecheck`, `groups`, serial links | stay |

**Interfaces produced:**

```go
package broker
type Config struct {
    BusName, StateDir, RuntimeDir string
    Limit int                       // 0: no limit
    Now   func() time.Time
    Log   func(line string)         // fixed words only
    Start func(ctx context.Context, model, effort string) (*Run, error)
}
type Run struct{ Pipe *os.File; Wait func() error }
func New(bus *dbus.Conn, c Config) *Broker
func (b *Broker) Serve(ctx context.Context) int

package worker
type Message struct{ Kind, Text, Value string; Items []acp.Attachment; /* as workerMsg today */ }
type Event struct{ Kind, Value string }
func Relay(ctx context.Context, socket string) (addr string, err error)
func Session(ctx context.Context, in io.Reader, out io.Writer, args []string, state ModelState) error
```

Names inside the packages may stay as they are; no renaming for its own sake. The wire between tab, broker and worker does not change by one byte in this task.

- [ ] Move with `git mv` where a whole file moves, so that history follows. No behaviour changes.
- [ ] New test `TestNoVMInPackages` in `internal/broker` and `internal/worker`: no file of the packages contains `/run/island`, `/proc/cmdline`, `ISLAND_TRIAL`, `ttyS`, `island.` kernel words. RED: point it at the old files first.
- [ ] `test-offline.sh` tests and covers the new packages; coverage of `internal/` is reported again with a note, because more code counts now.
- [ ] Every present Go test passes, the count before and after is reported. `-race` too.
- [ ] Gate (orchestrator): Go gate, 13 history steps in the VM, overlay, modes.

### Task 2: The tab out of the test folder (spec step 1)

**Files:** `git mv island-ai/tests/agyvm/kde/interactive/{TrialChat,AgentPanel,Ai*,DrawingCheck}.qml, *.js, tst_*.qml` and `overlay-ui.sh` to `island-ai/ui/`. Update every path: `run.sh`, `prep-cycles`, `prep-variant`, `record.sh`, `history-check`, `drawing.sh`, `shots`, `test-modes.sh`, READMEs, and the hook scripts of the bench (orchestrator).

- [ ] First, from the review of Task 1: `TestGuestPanel` and every other test behind the build tag `guestcycle` that opens the session bus refuses to run outside the VM or a private test bus (it took a name on the owner's real bus once). The refusal has its own test. `test-offline.sh` vets the code behind the tag and does not run it.

- [ ] `island-ai/ui/files.txt` lists the files that belong to the tab. New test `island-ai/ui/files_test.sh`: every listed file exists, every `Ai*.qml`, `Ai*.js` is listed, no `tst_*` is. `overlay-ui.sh` and the runners copy by this list. RED: a file missing from the list.
- [ ] `prep_history_test.sh` takes its files from the new places and compares with an old commit through a path map.
- [ ] Gate: whole QML suite (sum unchanged: 19,980), overlay, modes, VM history, 40 memory cycles with and without `--history`.

### Task 3: Long answers (spec part 7)

**Files:** `internal/worker` (turn loop), `internal/history/{store,export,index}.go`, `internal/broker` (paging), `ui/{TrialChat,AgentPanel,AiAnswerActions}.qml`.

- [ ] First: `const replyLimit = 32 << 10` in `broker` caps D-Bus replies, in the code and in the tests that compare with `OutputLimit` today. Otherwise a larger answer raises every reply, and no test turns red.

- [ ] `const answerLimit = 512 << 10`, `const silenceLimit = 3 * time.Minute` in `worker`. `TestAnswerRunsPastSixtyFiveSeconds` (fake clock), `TestSilenceEndsTurnKeepsText`, `TestSuspendIsNotSilence` (silence is measured on the monotonic clock that stops in suspend, `CLOCK_MONOTONIC`), `TestAnswerAtLimitKeepsSession`: at the limit the turn ends as `limit`, the text stays, the next prompt works on the same session.
- [ ] History: `maxText = 512 << 10`; files written before stay readable; `TestOldFileStillOpens`, `TestLongestAnswerRoundTrip`, paging never sends more than `trialPageBytes` a page.
- [ ] One conversation that is too large no longer fails a zip: it is left out and named in the strip and in the archive's note. `TestZipSkipsOversized`.
- [ ] Tab: status `limit` shows **Câu trả lời quá dài nên đã dừng.** and a button **Tiếp tục**, which sends the text `Tiếp tục` like a typed message. No button on a stored answer that is not the last.
- [ ] Copying a long answer works up to 512 KiB (`maxCopyBytes`).
- [ ] Measure 32 KiB, 256 KiB, 1 MiB: time per page, frame gaps while streaming and scrolling, growth. If 1 MiB is not smooth (a gap over 100 ms while scrolling), report the largest size that is. Measured offscreen: at 1 MiB the end of the answer still holds the tab for 140 to 160 ms and grows it by 90 MiB, and no model of today writes that much in one turn, so the limit is 512 KiB.

### Task 4: Many CLI runs in one helper (spec part 1)

**Files:** create `internal/broker/supervisor.go` with test; modify `history.go`, `interactive`'s successor, `ui/TrialChat.qml`.

**Interfaces:** `type supervisor struct` with `need(ctx) error`, `touch()`, `release()`; states `off`, `starting`, `on`, `ending`. View state `idle` means "ready, CLI not started".

- [ ] `WatchScreenLock` is called once per broker, not once per run.

- [ ] `Session.Worker` holds an ID of the CLI's home, made once in `StateDir/island-ai/cli.id`, instead of a random ID per run. `TestConversationOpensAfterRestart`: two helpers, two runs, the second message of an old conversation is preceded by `open` with the stored ACP ID.
- [ ] Sending, typing (`warm` request, at most one per 5 s), the model list and continuing call `need`. Reading, renaming, deleting, exporting do not: `TestReadingStartsNothing`.
- [ ] `releaseAfter = 30 * time.Minute` from the last use; a turn, recording, staged attachment or export holds it. `TestReleaseWaitsForTurn`, `TestSendDuringReleaseIsSentOnce`, `TestReleaseKeepsPageAndDrafts`.
- [ ] A run that dies: the running answer is stored as interrupted, the page stays, the next message starts a run. Three deaths within a minute stop further starts until the owner presses **Thử lại**.
- [ ] `Limit: 0` removes the count in broker and tab; kept answers are limited to 32, oldest first, with a notice.
- [ ] Tab: `idle` looks like ready; while a start is running the message shows as waiting. When the bus name goes away and comes back the page stays: `test_helper_gone_keeps_page`, `test_reopens_same_conversation`.

### Task 5: The program (spec parts 1, 2, 4, 5)

**Files:** create `island-ai/cmd/island-ai/main.go` (`serve`, `check`, `version`, and `worker` for use inside the sandbox), `internal/sandbox/{sandbox,agy,door}.go` with tests; `island-ai/dist/{macos-island-ai.service,com.macosglass.IslandAI1.service}`.

**Interfaces:**

```go
package sandbox
type Paths struct{ Self, Agy, CA, Home, Egress string }
func Command(ctx context.Context, p Paths, door bool, args ...string) *exec.Cmd
func Door(ctx context.Context, busAddr, socket string) (stop func(), err error)
func Verify(ctx context.Context, p Paths, last string) (id string, err error) // id: version and SHA-256
```

- [ ] First: the mapping from errors to `session_failure` words moves from `tests/agyvm/live.go` to `internal/worker`. The sample words of the VM (`sampleMarks`, logs `saw=`) go back to `tests/agyvm` as an optional function of `Config`: a log line derived from an answer must not exist on the desktop. `smoke-pass`, the model "fixture" and the test modes of `tunnel.Channel` leave the packages, and `TestNoVMInPackages` covers `internal/tunnel` and these words.

- [ ] Bus name and interface `com.macosglass.IslandAI1`, errors `com.macosglass.IslandAI1.Error.*`; the VM trial takes the same names. One constant in Go, one in QML, `TestNamesAgree` reads the QML file.
- [ ] `Door` starts `xdg-dbus-proxy ADDR SOCKET --filter --talk=org.freedesktop.secrets`. `TestDoorLetsOnlySecretsThrough`: private bus with four names, only the store answers. `TestDoorGoneStopsWorker`.
- [ ] Egress folder `$XDG_RUNTIME_DIR/island-ai/egress/`, made after the bus name is owned; previews of attachments are not visible in the sandbox: `TestSandboxSeesNoPreviews`.
- [ ] Proxy connections end after 5 minutes without a byte in either direction: `TestIdleTunnelFreesSlot`.
- [ ] The home persists: owner, rights, no links that lead out; no limit on entries. `TestLargeHomeStarts` with 5,000 files.
- [ ] `agy` comes from the path stored by setup (`StateDir/island-ai/agy.path`), is opened once, hashed and bound through that same descriptor. A changed file runs `Verify`: containment, settings read, `sign-in required` with the door closed, abilities image, load session. `TestReplacedAgyIsChecked`, `TestFailedCheckLocksSending`.
- [ ] Before a start: `MemAvailable` under 1.5 GiB refuses with **Máy đang thiếu bộ nhớ, chưa mở được Gemini.**
- [ ] Tool calls: `TurnReport` is logged per turn as `turn tools=N kind=K asked=N`, nothing else. No stop yet.
- [ ] The service logs fixed words only: `TestLogHasNoContent` sends marked text through a whole turn and searches the log.

### Task 6: Background and connection in the tab (spec parts 1, 2, 6)

**Files:** `internal/broker/notify.go` with test, `ui/TrialChat.qml`, `ui/AiHeader.qml`.

- [ ] The tab reports `seen:1` or `seen:0` as it comes into view or leaves it; no poll for 10 s counts as 0. An answer that ends unseen sends one `org.freedesktop.Notifications.Notify` with the fixed text **Gemini đã trả lời xong** or **Câu trả lời bị ngắt**, never the title or text. Its action **Mở** opens the Island at the AI tab. Another end replaces the notification. `TestNotifiesOnlyWhenUnseen`.
- [ ] States: not signed in → page **Chưa đăng nhập agy** with **Đăng nhập với Google**, which starts `konsole -e <agy path> login` outside the service, in a transient service of its own (`systemd-run --user --wait --collect`); wallet locked → **Đang chờ mở khóa KWallet**; check failed → **agy X chưa dùng được với Island** with **Thử lại**.
- [ ] **Đăng xuất** becomes **Ngắt kết nối** everywhere, with **Kết nối lại**. It ends the run, removes the CLI home and `cli.id`, locks the history. `TestDisconnectNeverCallsLogout`.
- [ ] Texts without "lượt thử", "máy ảo", "Konsole" steps of the trial, and without the count. A test searches the tab's files for them.
- [ ] Asking twice from the gear menu puts the focus into the question; Escape closes it.
- [ ] Pictures light and dark of every new state for the owner.

### Task 7: Deleting for good (spec part 3)

**Files:** `internal/broker/history.go`, `internal/sandbox/clean.go` with test, `ui/AiHistoryBar.qml`, `docs/island-ai/privacy.md`.

- [ ] After a conversation is deleted, `agy conversations clean --yes <ACP id>` runs in the sandbox without network and with the door closed. That command takes no `--gemini-dir`/`--app-data-dir` (agy 1.6.4 refuses them) and looks only in `$HOME/.gemini/antigravity-cli`, so the folder `.gemini/island` is bound there, over an empty home. `agy` takes an ID as a prefix, so it runs only for an ID that is a full UUID. It leaves other files that carry the ID: Island removes those names (nothing read, no link followed), unless the command failed and still has the conversation. Then the home is searched for names that contain the ID. What is left is reported by count.
- [ ] IDs wait in `StateDir/island-ai/clean.json` until it worked, also across restarts: `TestCleanIsRetried`. Undo of an archive never triggers it.
- [ ] If something is left, the tab says **Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ.** Whether the real `agy` accepts these options and leaves nothing is proven in spec step 4; until then the privacy page says so.

### Task 8: Switch on, switch off (spec part 6)

**Files:** create `scripts/setup-island-ai.sh`, `island-ai/tests/setup_test.sh`; modify `scripts/{install,uninstall}.sh` by one call each, after agreement with the session that owns them.

- [ ] `setup-island-ai.sh [--yes] [--no-restart]`, `--remove [--delete-history]`, `--status`. State file `StateDir/island-ai/installed` lists what was put where, with SHA-256. Only listed files are removed.
- [ ] Order: check programs (`go bwrap xdg-dbus-proxy agy konsole wl-paste pw-record`), build to a temporary folder, patch a copy of the Island, then stop the service, put everything in place, reload units and the bus configuration. A fault before "put in place" changes nothing; one after it puts the old files back.
- [ ] `setup_test.sh` with a home, bus and `kpackagetool6` stand-in of its own: install, install again, update, a fault at each step, remove, remove twice, remove without Plasma, `install.sh island` afterwards. After `--remove`: no file, unit or bus entry left but the history.

Agreed with the session that owns the installer on 25 December 2026 (one call each):

- [ ] `install.sh`: a small function called once after the closing `esac` and before the last "Done!" line, only for `all` and `island`, only if the state file exists. `uninstall.sh`: directly before `case "$TARGET" in`, only for `all` and `island`.
- [ ] Both scripts run with `set -euo pipefail`: `${XDG_STATE_HOME:-$HOME/.local/state}`, and `if ! …; then` around the call, so that a failure stops neither installation nor removal. The reason goes to stderr, because `install-suite.sh` filters stdout.
- [ ] On this path the script calls neither `install.sh island` nor `install.sh all`, and does not build: it puts the tab back only if the installed helper is of the same version as the tab, else five tabs and the reason. A test with a stand-in that counts calls.
- [ ] `uninstall.sh` keeps history and sign-in and says where the history is. One line for the AI tab in the `--dry-run` list of `install-suite.sh`.

### Task 9: The installed product in the VM (spec step 3)

**Files:** create `island-ai/tests/agyvm/kde/installed/{run.sh,session.sh,fake-agy.go}`.

- [ ] A stand-in `agy` (ACP on stdin and stdout, `--version`, `login --status`, `conversations clean`, needs an item in the password store) is installed at `~/.local/bin/agy` in the VM. The real setup script installs the product. No kernel words reach the product.
- [ ] Scripted run, each step with a fixed line of result: first start without a new login; answer with the tab closed and its notification; helper killed in a turn, a recording, an export; full disk; network off and on; suspend; home with 5,000 files; `agy` replaced; wallet locked; release after a shortened time; remove; install again.
- [ ] 40 memory cycles, helper alone, CLI released: numbers against the targets.

Also from the reviews of Tasks 6 to 8: KWallet locked, with its service running and not yet started; **Mở** with two screens opens one Island; the notification with Do Not Disturb and after a restart of plasmashell in an answer; a browser started from the sign-in window outlives Konsole; closing the tab starts no helper that was stopped; Fusion and scales 1.5 and 2; setup and removal with real `kpackagetool6`, a masked unit, `kill -9` and power-off half way, a full disk, and removal from a text console.

Spec step 4, with the owner, before the first deletion of a real conversation: the ID in the history file is a full UUID and `cli/.gemini/island/conversations/<ID>.db` (or `.pb`) exists; list all names with that ID. After the deletion: none left, no `clean=unseen` in the log (if there is one: delete nothing more until it is clear how `agy` names its files), a rare word of the conversation is nowhere in the CLI home, the other conversation goes on. Also: what `agy login` does when already signed in and how it opens the browser.

### Task 10: Documents and report

- [ ] `docs/island-ai/*.md`, `island-ai/README.md`, both root READMEs: that this is for one computer and how to switch it on and off, what is stored, what the shared sign-in means, benchmarks. The clips stay.
- [ ] Final review of the whole branch, then the report to the owner with the questions of spec step 4: install, Plasma restart, at most 6 messages.
