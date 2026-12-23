# Island AI: new look and conversation history · Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax. In this repository the plan runs through the existing orchestration: **Gemini Helium xhigh** writes the failing test and the code from Task 4 on, with **Claude Sonnet high** as the fallback (Sonnet did Tasks 1 to 3 and 5 to 7), **Gemini Neon xhigh** reviews and debugs, **GPT-6.3 Astra high** does the final UI review, and **Claude** confirms RED and GREEN itself, runs the VM and commits.

**Goal:** The AI tab looks exactly like the approved drawing in light and dark, and every conversation is recorded, listed, reopened, continued, organised and downloadable.

**Architecture:** A new Go package `internal/history` keeps one append-only JSONL file per conversation plus an index that can be rebuilt. The guest broker is its only user. It separates the conversation that is *viewed* from the one that is *live*, and asks the sandboxed worker to open a CLI session only on the first send or model change. QML gets one theme file, one menu component, a history page and a row under each answer.

**Tech Stack:** Go 1.27 (standard library, godbus, x/sys), ACP v1 with `agy` 1.6.2, Qt 6.10 Quick and Controls, qmltestrunner, headless Firefox (only to measure the drawing), the KVM harness in `island-ai/tests/agyvm/kde/`.

**Spec:** [`docs/superpowers/specs/2026-12-23-island-ai-ui-v2-history-design.md`](../specs/2026-12-23-island-ai-ui-v2-history-design.md). **Drawing:** [`docs/specs/assets/2026-12-23-island-ai-v2.html`](../../specs/assets/2026-12-23-island-ai-v2.html). Read both before any task.

## Global Constraints

- VM trial only. Nothing is installed on the host. The other five tabs do not change. Nothing is added to the suite installer.
- The unmodified `agy` CLI over ACP. No token files, no paid credits, no automatic retry, one turn at a time. Never touch `agy` processes that this work did not start.
- No turn with a real account without a new budget from the owner. Tests use a scripted agent.
- Go module dependencies stay exactly `godbus/dbus/v5` and `golang.org/x/sys`. `CGO_ENABLED=0` must build.
- Opening the tab, the history or an old conversation starts no process, sends nothing to the worker and uses no turn.
- Folders 0700, files 0600, `O_NOFOLLOW`, regular files only. Limit 50 MiB. Nothing is removed automatically.
- Session IDs, worker IDs, message text, titles and file names never go to logs, argv or D-Bus signals. Session and worker IDs never go to QML.
- Colours and sizes come only from the token and size tables in the drawing. UI texts are copied from the drawing character by character. The "disabled" ink is never used on `code` or `hover`. State is never shown by colour alone.
- Menus sit 4 px from their button, the `@` list 4 px above the composer.
- One D-Bus reply stays at or below `trialOutput` (32 KiB). List pages hold at most 50 rows.
- KVM memory limit: 128 KiB per cycle.
- TDD: the failing test is written first and seen to fail for the reason given in the step. The orchestrator confirms RED and GREEN.
- An existing test may change only where it asserts something the approved drawing or design contradicts. Each such change is listed in the task report with the old and the new assertion. No test is deleted to become green.
- Agents never commit, push or run `rm -rf`. Pushing and merging need the owner's word.

## Review Focus

1. **Going back to a conversation while its answer is still arriving:** the text received meanwhile is there once, in order, and continues. Task 7, `TestReturnToLiveChatShowsWholeAnswer`.
2. **Disk full, or the 50 MiB limit reached, when Send is pressed:** nothing goes to Google, no turn is counted, the draft and the attachments stay. Task 7, `TestSendStopsWhenHistoryCannotBeWritten`.
3. **Titles with `/`, `..`, line breaks, bidi characters, 300 emoji, or two equal titles in one zip:** safe, distinct file names. Task 11, `TestZipNamesAreSafeAndUnique`.
4. **Midnight passes, or the time zone changes, while the history is open:** the groups are right on the next load. Task 5, `TestGroupFollowsLocalDay`.
5. **Vietnamese input method in the rename and search fields:** Enter that ends a composition does not save, and Esc that cancels one does not close. Task 9, `test_ime_enter_does_not_commit`.

## Commands

| Name in the steps | Command |
| --- | --- |
| Go, one test | `cd island-ai && ./test-offline.sh` runs everything. While working: the same sandbox with `go test -run <name> -count=1 <package>` |
| QML, one file | `TEST_DIR=<copy> STYLE=Basic SCALE=1 ./test <function>` in the bench folder |
| Offline gate | `accept.sh <name>`: Go tests, race detector, vet, build |
| QML gate | `qml9.sh <name>`: all QML tests in 3 styles × 3 scales |
| VM gate | `vmcheck.sh <name>`. Never at the same time as the offline gate |

Every task ends with the offline gate (if Go changed), the QML gate (if QML changed), a Neon review and a commit by the orchestrator.

## Files

| File | Responsibility |
| --- | --- |
| `island-ai/internal/history/store.go` (new) | Open and lock a profile, append, read, recover |
| `island-ai/internal/history/index.go` (new) | Metadata, rebuild, list, search, groups |
| `island-ai/internal/history/export.go` (new) | Markdown and zip |
| `island-ai/internal/text/fold.go` (new) | `Fold`, moved from `internal/folders` |
| `island-ai/internal/acp/client.go` | `sessionCapabilities`, `Resume`, `NewSession` |
| `island-ai/tests/agyvm/history.go` (new) | History requests, viewed and live conversation, export progress |
| `island-ai/tests/agyvm/{interactive,manual,panel,compose}.go` | Lifetime, worker messages, page format, turn order |
| `island-ai/tests/agyvm/agent_test.go` (new) | Scripted ACP agent that remembers its sessions |
| `…/kde/interactive/AiTheme.qml`, `AiMenu.qml`, `AiHeader.qml`, `AiStrip.qml` (new) | Tokens; menu; header row; strips for warnings, errors and "answering elsewhere" |
| `…/kde/interactive/AiHistory.qml`, `AiHistoryRow.qml`, `AiAnswerActions.qml` (new) | History page and its rows; row under each answer |
| `…/kde/interactive/TrialChat.qml`, `AgentPanel.qml` and the other `Ai*.qml`, `AiDraft.js`, `AiGlyph.qml` | Moved to the new look and to drafts per conversation |
| `…/kde/interactive/drawing.json`, `drawing.sh`, `tst_Drawing.qml` (new) | Measured drawing and the comparison with it |
| `…/kde/overlay-ui.sh` (new) | The patches of the Island for the trial, used by `interactive/run.sh` and `cycles/prep-cycles`, which hold two copies today |
| `…/kde/interactive/{run,session}.sh`, `check.go` | Longer manual session, end of the worker, scripted mode |

---

## Slice 1: the look

### Task 1: Measured drawing, theme and icons

**Files:** Create `AiTheme.qml`, `drawing.sh`, `drawing.json`, `tst_Drawing.qml`. Modify `AiGlyph.qml`.

**Interfaces, produces:**
- `drawing.json`: `{ "<state>-<light|dark>-<366|600>": { "<name>": {"x","y","w","h","fg","bg","text","size"} } }`, positions relative to `.ap-panel`, in logical pixels. Names are fixed in `drawing.sh`: `head`, `title`, `history`, `new`, `gear`, `notice`, `question`, `gemini`, `reply`, `actions`, `time`, `composer`, `draft`, `add`, `model`, `review`, `mic`, `send`, `menu`, `menuRow0…`, `search`, `group0…`, `row0…`, `rowMenu`, `shelf`, `strip`, `dialog`, `thumb`.
- `AiTheme { property bool dark; property int panelWidth; readonly property bool wide: panelWidth >= 520 }` with one `color` per token (`panel`, `raised`, `bubble`, `code`, `hover`, `warnTint`, `errTint`, `hairline`, `outline`, `text`, `secondary`, `disabled`, `accent`, `accentText`, `selection`, `warning`, `error`, `success`) and one `int` per size (`pad`, `control`, `composer`, `inset`, `step`, `modelWidth`, `reviewWidth`, `search`, `item`, `group`, `target`, `icon`, `unit`, `gutter`, `thumb`, `round`, `radius`, `button`).
- `tst_Drawing.qml`: `function matches(item, state, name)` compares x, y, width and height within 1 px, colours exactly, and `Text` widths within 3 px, because Firefox and Qt shape text differently.

- [ ] **Step 1:** Write `drawing.sh`. It serves a temporary copy of the drawing on `127.0.0.1`, removes the copy's Content-Security-Policy, which blocks scripts, adds a script that posts `getBoundingClientRect()` and computed colours, opens it in headless Firefox with a temporary profile, and writes `drawing.json` with sorted keys. The six samples of `#overview` are left out. Run it twice. Expected: identical files, 184 entries (46 states × 2 themes × 2 sizes).
- [ ] **Step 2:** Write the failing tests:

```qml
function test_theme_equals_drawing_tokens() {   // both themes, from the drawing's token table
    theme.dark = false; compare(String(theme.panel), "#f5f7fa"); compare(String(theme.accent), "#005cc5")
    theme.dark = true;  compare(String(theme.panel), "#161a22"); compare(String(theme.accent), "#6bb4ff")
}
function test_sizes_change_at_520() {
    theme.panelWidth = 519; compare(theme.control, 28); compare(theme.pad, 12); compare(theme.modelWidth, 140)
    theme.panelWidth = 520; compare(theme.control, 32); compare(theme.pad, 16); compare(theme.modelWidth, 196)
}
function test_every_icon_of_the_drawing_exists()  // archive arrow back caret checkboxOff checkboxOn copy download error gear history image info more pencil pin search spark thumbDown thumbDownFilled thumbUp thumbUpFilled trash unarchive unpin
```

- [ ] **Step 3:** Run them. Expected: FAIL, `AiTheme is not a type`.
- [ ] **Step 4:** Write `AiTheme.qml` with all 18 colours in both themes. Add the missing icon paths from the drawing's `<symbol>` elements to `AiGlyph.qml`. Each path keeps the drawing's stroke width and fill: `spark`, `more` and the filled thumbs are filled. `PathSvg` knows no `transform`, so the two rotated thumbs get turned coordinates.
- [ ] **Step 5:** Run them. Expected: PASS. Run the contrast check on the tokens: text at least 4.5:1, outlines and icons at least 3:1, on every surface where they are used.
- [ ] **Step 6:** QML gate, review, commit `feat(island-ai): add the theme and the measured drawing`.

### Task 2: Header, menus and the AI tab button

**Files:** Create `AiHeader.qml`, `AiMenu.qml`. Modify `TrialChat.qml` (header and settings menu), `AiModelMenu.qml`, `AiMentionPopup.qml`, `AiFolderPopup.qml`, `run.sh`, `cycles/prep-cycles`. Create `kde/overlay-ui.sh`. Test: `tst_Drawing.qml`, `tst_SpecLayout.qml`.

**Interfaces:**
- Consumes: `AiTheme`, `AiGlyph`, `matches()`.
- Produces: `AiHeader { property AiTheme theme; property string title; property bool showsChat; signal historyClicked(); signal newClicked(); property alias settingsMenu }`. With `showsChat` below 520 px, history and new are icons only.
- Produces: `AiMenu { property Item anchorItem; property bool above; property list<QtObject> entries; function openAt(item) }`. An entry is `{ text, icon, checked, enabled, danger, separator, note, triggered() }`. The menu is a child of the panel, not of the list, so nothing moves.

- [ ] **Step 1:** Failing tests, for both themes and both sizes:

```qml
function test_menu_sits_4px_from_its_button_data()  // gear, plus, model, review (header and row ⋯ follow in Task 9)
function test_menu_sits_4px_from_its_button(d) {
    const gap = d.above ? top(d.button) - bottom(d.menu) : top(d.menu) - bottom(d.button)
    compare(gap, 4)
    verify(left(d.menu) >= theme.pad && right(d.menu) <= panel.width - theme.pad)
}
function test_mention_list_sits_4px_above_composer()
function test_header_matches_drawing()          // states empty, opened, settings-menu
function test_long_title_is_elided_and_leaves_the_buttons()   // 80 characters at 366: title right edge <= history left edge - 4
function test_menu_keys()                       // Down/Up skip disabled entries, Enter triggers, Esc closes and returns focus to the button
```

- [ ] **Step 2:** Run. Expected: FAIL. Measured today: `＋` and model about 54 px, review 2 px, gear 0 px. Tests that use `AiMenu` itself fail with `AiMenu is not a type`, so they live in their own file.
- [ ] **Step 3:** Implement. `Lịch sử` does nothing until Task 9 but already has the drawing's ink. The old colour names stay as aliases on `TrialChat.theme` until Task 4 has moved `AgentPanel`. `⚙` keeps its status line and `Đăng xuất`.
- [ ] **Step 4:** Move the Island patches of `run.sh` and `prep-cycles` into `kde/overlay-ui.sh <ui folder>`, called by both. Expected first: the patched folder is byte for byte the same as before. Then add the AI button: `GlassTile` always draws a translucent, glossy surface, so the selected button with `modelData.id === "ai"` gets an opaque `#005CC5` pill above it and white 12 px text. Each patch has a `grep -q` guard. Expected: a run against a file without the anchor stops with a message.
- [ ] **Step 5:** Run the tests again. Expected: PASS. Gate, review, commit `feat(island-ai): redraw the header and anchor every menu`.

### Task 3: Composer, attachments, consent and recorder

**Files:** Modify `TrialChat.qml` (dock), `AiAttachmentStrip.qml`, `AiShareNotice.qml`, `AiRecorder.qml`, `AiModelMenu.qml`. Create `AiStrip.qml`. Test: `tst_Drawing.qml` and the existing files for these parts.

**Interfaces, produces:** `AiStrip { property string kind /* info | warning | error */; property string text; property var actions /* [{text, primary, danger, run}] */ }`.

- [ ] **Step 1:** Failing tests: `test_composer_matches_drawing` for the states `empty`, `focused`, `streaming`, `stopped`, `error`, `attachments`, `model-effort`, `mention-results`, `recording`, `consent-first`, `attach-menu`, `review-menu`; and `test_toolbar_never_overflows_data` for widths 260, 320, 366, 440, 519, 520 and 600 with the longest model name of the catalogue.
- [ ] **Step 2:** Run. Expected: FAIL on position and colour in every state.
- [ ] **Step 3:** Implement. The composer is the only permanent outline: 1 px `outline`, 2 px `accent` with focus. All behaviour of `P0.5N.6` stays.
- [ ] **Step 4:** Run. Expected: PASS, and the existing 71 recorder, 17 attachment, 17 mention and 14 model menu tests still pass, apart from listed look assertions.
- [ ] **Step 5:** Gate, review, commit `feat(island-ai): redraw the composer`.

### Task 4: Conversation area

**Files:** Modify `AgentPanel.qml`, `TrialChat.qml`. Test: `tst_Drawing.qml`, `tst_AgentFootprint.qml`, `tst_AgentLifecycle.qml`.

- [ ] **Step 1:** Failing tests: `test_conversation_matches_drawing` for `empty`, `conversation`, `streaming`, `stopped`, `error`; `test_thumb_is_honest` (thumb height = viewport² ÷ content, minimum 32, and hidden when nothing scrolls); `test_notice_shows_once` (one line at the top that scrolls away); `test_header_line_only_when_scrolled`.
- [ ] **Step 2:** Run. Expected: FAIL on colours and on the thumb.
- [ ] **Step 3:** Implement: bubble with one 4 px corner, code on `code` without a border, 12 px gutter, 6 px thumb, 8 px when hovered.
- [ ] **Step 4:** Run. Expected: PASS. Take real Island screenshots in both themes with `shots.sh` and compare the five states with the drawing side by side.
- [ ] **Step 5:** Gate, VM gate, review, commit `feat(island-ai): redraw the conversation`. **Show the owner real screenshots of slice 1.**

---

## Slice 2: history

### Task 5: History store

**Files:** Create `island-ai/internal/history/{store,index}.go` and tests, `island-ai/internal/text/fold.go`. Modify `internal/folders/folders.go` and `folders_test.go` to use it. Add both packages to `test-offline.sh`.

**Interfaces, produces:**

```go
package history

var ErrBusy, ErrUnsafe, ErrFull, ErrNotFound, ErrDamaged, ErrInvalid, ErrLocked error
const Limit = 50 << 20

type Item struct{ Name, Kind string }                       // Kind: image, text, pdf, audio
type Message struct {
    ID      int
    Role    string                                          // user, assistant
    Text    string
    Items   []Item
    At      time.Time                                       // UTC. For an answer: when it ended
    Millis  int64                                           // answers: how long it took
    Status  string                                          // answers: done, empty, stopped, interrupted
    Rating  string                                          // answers: "", up, down
}
type Meta struct {
    ID, Title, Model, Effort string
    Pinned, Archived, Damaged bool
    Updated time.Time
}
type Session struct{ Worker, ACP string }
type Query struct{ Search string; Archived bool; Cursor string; Limit int }
type Page struct{ Rows []Meta; Next string; Archived, Total int }

func Open(dir string, now func() time.Time) (*Store, error)
func (s *Store) Close() error
func (s *Store) LockProfile() error                         // sign-out: waits for a running write, then every call gives ErrLocked; the next Open starts a clean profile
func (s *Store) BeginTurn(chat, model, effort, text string, items []Item) (chatID string, msg int, err error) // chat "" creates one
func (s *Store) EndTurn(chat string, answer Message) (msg int, err error)
func (s *Store) SetSession(chat string, v Session) error
func (s *Store) Session(chat string) (Session, error)
func (s *Store) Read(chat string) (Meta, []Message, error)
func (s *Store) List(q Query) (Page, error)
func (s *Store) Rename(chat, title string) error
func (s *Store) SetPinned(chat string, on bool) error
func (s *Store) SetArchived(chats []string, on bool) error
func (s *Store) Delete(chats []string) error
func (s *Store) DeleteAll() error
func (s *Store) Rate(chat string, msg int, value string) error
func Group(updated, now time.Time) string                   // today, yesterday, week, month, 2026-11

package text
func Fold(s string) string
```

- [ ] **Step 1:** Failing tests for writing and recovery:

```go
func TestConversationSurvivesReopen(t *testing.T)        // BeginTurn + EndTurn, Close, Open: same text, items, model, times, status
func TestFilesArePrivate(t *testing.T)                   // folders 0700, files 0600; a symlinked folder, chat or index gives ErrUnsafe
func TestTornLastLineIsCut(t *testing.T)                 // truncate at every byte of the last line: all earlier messages stay, the next append is readable
func TestDamagedMiddleLineAffectsOneChat(t *testing.T)   // Damaged true, readable messages returned, append gives ErrDamaged, other chats fine
func TestUnknownTypeIsSkipped(t *testing.T)              // a later "type" survives reading and is not rewritten
func TestQuestionWithoutAnswerIsInterrupted(t *testing.T) // Read adds Status "interrupted" with empty text
func TestSecondWriterIsRefused(t *testing.T)             // ErrBusy
func TestFullStoreRefusesBeforeWriting(t *testing.T)     // used + line + 256 KiB reserve > Limit: ErrFull, file unchanged; EndTurn still succeeds
func TestLockedProfileStartsClean(t *testing.T)          // LockProfile, Open: empty list, the old files still exist
func TestLockProfileStopsConcurrentAppends(t *testing.T) // with -race: no line is written after it returns
func TestDiskErrorLeavesNoHalfLine(t *testing.T)         // injected write error: file restored to its old length
func TestDeletedChatLeavesNoText(t *testing.T)           // no file and no index entry holds its title or messages
```

- [ ] **Step 2:** Run `go test ./internal/history`. Expected: FAIL to build, `undefined: Open`.
- [ ] **Step 3:** Implement `store.go`. A line is `{"v":1,"seq":n,"at":"…Z","type":"…",…}`. Types: `chat`, `title`, `pin`, `archive`, `session`, `user`, `answer`, `rate`. Append = one `write`, then `fsync`; a new file also `fsync`s its folder. IDs are 16 random bytes in hex and are the only accepted form in paths. Expected: PASS.
- [ ] **Step 4:** Failing tests for the list:

```go
func TestIndexIsRebuilt(t *testing.T)                    // missing, damaged, older than a chat: same list as before
func TestListOrderAndPages(t *testing.T)                 // 120 chats: pinned first, then newest; pages 50, 50, 20; no repeat after a rename between pages
func TestSearchIgnoresCaseAndAccents(t *testing.T)       // "da lat" finds "Lịch đi Đà Lạt cuối tuần"
func TestTitleFromFirstMessage(t *testing.T)             // first line, 80 characters, never inside a character; file name if there is no text
func TestRenameRules(t *testing.T)                       // 1 to 80 characters, control and bidi characters removed, Updated unchanged
func TestGroupFollowsLocalDay(t *testing.T)              // 23:59/00:01, 7/8 and 30/31 days, a time zone change, daylight saving
func TestArchiveKeepsPin(t *testing.T)
```

- [ ] **Step 5:** Run. Expected: FAIL. Implement `index.go`; the cursor is the last row's sort key, not a position. Expected: PASS.
- [ ] **Step 6:** Benchmarks in `bench_test.go`: `BenchmarkListFirstPage1000`, `BenchmarkOpen1MiB`, `BenchmarkBeginTurnFsync`, `BenchmarkRebuild50MiB`. The offline sandbox has only a RAM disk, so the `fsync` benchmark runs separately in its own empty folder on the real disk. Record the numbers next to the design's targets.
- [ ] **Step 7:** Gate, review, commit `feat(island-ai): store conversations on disk`.

### Task 6: Resume in the ACP client and the worker

**Files:** Modify `internal/acp/client.go`, `tests/agyvm/manual.go`. Create `tests/agyvm/agent_test.go`. Test: `tests/acp_test.go`, `tests/agyvm/manual_test.go`.

**Interfaces, produces:**

```go
// Capabilities gains Resume bool, from agentCapabilities.sessionCapabilities.resume.
func (c *Client) NewSession(ctx context.Context) error
func (c *Client) Resume(ctx context.Context, session string) error // session/resume; session/load without Resume; ErrSessionGone if neither
func (c *Client) SessionID() string
```

Worker message `workerMsg{Kind: "open", Value: "<ACP id>"}`, with an empty value for a new session. Events: `opened` with the session ID, or `open-failed` with `gone`, `sign-in`, `quota` or `denied`. An `open` with an empty value reuses the session made at sign-in as long as it has had no turn. The worker finds the methods through `type sessionOpener interface { NewSession(context.Context) error; Resume(context.Context, string) error; SessionID() string }`. `echoSession` answers `open` with a fixed ID, so the existing VM smoke run keeps working.

- [ ] **Step 1:** Failing tests:

```go
func TestResumeSendsNoPromptAndKeepsID(t *testing.T)
func TestResumeFallsBackToLoadAndDropsReplay(t *testing.T)
func TestUnknownSessionLeavesTheConnectionUsable(t *testing.T) // -32002, then NewSession and a prompt work on the same connection
func TestResumeWithoutConfigKeepsTheKnownModels(t *testing.T)  // and the model must be set again before a prompt
func TestWorkerOpensThenSends(t *testing.T)                    // open A, send, open B, send, open A: the scripted agent sees resume(A) and A's first message
func TestOpenDoesNotCountATurn(t *testing.T)
func TestFailedOpenKeepsTheWorkerAlive(t *testing.T)
```

- [ ] **Step 2:** Run. Expected: FAIL, `c.Resume undefined`.
- [ ] **Step 3:** Implement. Move "apply the wanted model and effort" out of `manualSessionIO` into `applyModel(ctx, c, state) (chooseReason string, err error)` and use it after every open. Three things in the code work against this today: `call` clears the model list on every error, so keep it for `ErrSessionGone`; `openSession` overwrites it with an empty reply and leaves `confirmed` set, so keep the list and clear `confirmed`; `workerInput` refuses `open`, and the worker exits on any error before the first turn, so `open-failed` is an event and not an error. Expected: PASS.
- [ ] **Step 4:** Probe the real CLI offline, without an account: `initialize` of `agy` 1.6.2 still lists `resume`. Expected: yes. This does not prove that Gemini remembers anything (Task 14).
- [ ] **Step 5:** Gate, review, commit `feat(island-ai): resume CLI sessions`.

### Task 7: Broker, viewed and live conversation

**Files:** Create `tests/agyvm/history.go`, `history_test.go`. Modify `interactive.go`, `panel.go`, `compose.go`.

**Interfaces:**
- Consumes: Tasks 5 and 6.
- Produces, new fields in every reply: `View int`, `Chat string`, `Title string`, `Live string` (conversation being answered), `Access string` (`open`, `ended`, `failed`, `damaged`), `Rev int` (grows whenever the list changes).
- The request may be `poll:<view>:<n>:<k>`; the old `poll:<n>:<k>` means the current view and keeps the QML of Task 4 working. `Next` stays `<n>:<k>`. If `<view>` is old, the reply starts at `0:0` of the current view, and QML clears its rows.
- Blocks gain `Message int`. The last block of a finished answer carries `Ended` (Unix ms), `Millis`, `Status` and `Rating`. An answer without text still gives one block: `Lượt bị ngắt.` when interrupted.
- New requests: `chat-open:<id>`, `chat-new`, `chat-carry` (new conversation with the current draft's attachments).
- `turn:` gains `Token string` and `Chat string` and replaces `send:` for QML. Every reply carries `Turn {Token, State, Reason}` for the last turn: State `opening`, `sent` or `refused`; Reason `history`, `full`, `open`, `worker` or `cancelled`. Every new request answers with the whole view plus its own fields, because `parseReply` rejects anything else.

**How a turn runs.** `Dispatch` never waits for the worker: opening may take 35 s, longer than a D-Bus call may.

1. `Dispatch` checks state, text, items, consent and secrets as today, stores a `pendingTurn{chat, token, text, items, cancelled, gen}`, sets the state to `connecting` and returns. Items and thumbnails stay staged.
2. If the worker holds another session, send `open`. `opened` or `open-failed` arrives as an event. Otherwise go on at once in a goroutine.
3. Outside `mu`: `BeginTurn`, then `SetSession`. An error gives `refused` with `history` or `full`.
4. Under `mu`, check `gen`, `cancelled` and that the worker lives. Only then remove the items from staging, count the turn, set `streaming` and `sent`. Write to the worker outside `mu`.
5. If step 4 or the write fails after `BeginTurn`: `EndTurn` with `interrupted`, the turn is not counted, the draft and the items stay.
6. On `done`, `empty`, `cancelled` or `interrupted`: the state stays `streaming` until `EndTurn` has returned the message number. Then the row appears and the state changes. If `EndTurn` fails, the answer stays visible with the notice that it was not saved.

`connecting` and `streaming` exclude any other turn, model change and `chat-delete` of that conversation, so no extra lock is needed. The lock order stays `voiceMu`, then `mu`; the store is never called under `mu`. `cancel` during `connecting` sets `cancelled`. `logout` and the end of the worker raise `gen` and end a pending turn at once. A model change in a conversation without a session uses the same path with a `pendingModel` instead of a turn.

- [ ] **Step 1:** Failing tests:

```go
func TestMessageIsOnDiskBeforeTheWorkerGetsIt(t *testing.T)
func TestSendStopsWhenHistoryCannotBeWritten(t *testing.T)      // read-only folder and full store: no worker message, Used unchanged, items still staged, Turn refused with its reason
func TestReturnToLiveChatShowsWholeAnswer(t *testing.T)         // open B during A's answer, 3 deltas, back to A: the text once and in order, then more deltas
func TestDeltasNeverReachAnotherConversation(t *testing.T)
func TestOneAnswerAtATime(t *testing.T)                         // a send in B while A is answered: InvalidTurn, B's draft stays
func TestOpeningOldChatSendsNothingToTheWorker(t *testing.T)
func TestFirstSendResumesOnce(t *testing.T)                     // open(A), then send; the second send has no open
func TestEndedWhenWorkerDiffers(t *testing.T)                   // other worker ID: Access "ended" at once, sending refused
func TestFailedResumeKeepsDraftAndTurn(t *testing.T)
func TestStagedItemsBelongToOneConversation(t *testing.T)       // 20 MiB over all conversations together
func TestCarryMovesItemsOnlyIntoAnEmptyDraft(t *testing.T)
func TestModelChangeOpensTheSessionFirst(t *testing.T)
func TestInterruptedChatReconnectsOnlyOnUserAction(t *testing.T)
func TestOldCursorRestartsTheView(t *testing.T)
func TestCancelWhileOpeningSendsNothing(t *testing.T)
func TestLogoutWhileOpeningEndsAtOnce(t *testing.T)             // and nothing is written after LockProfile
func TestWorkerDeathAtEveryStepOfATurn(t *testing.T)            // before open, after opened, after BeginTurn, during the write, during the answer: Used, disk and draft agree
func TestNextTurnWaitsForTheStoredAnswer(t *testing.T)          // slow disk: no second BeginTurn before EndTurn
func TestDispatchReturnsWhileOpening(t *testing.T)              // below 100 ms with a worker that never answers
func TestUnsavedAnswerIsShownWithANotice(t *testing.T)
func TestIDsNeverReachRepliesOrLogs(t *testing.T)               // session and worker ID, over all replies and stdout of the run
```

- [ ] **Step 2:** Run. Expected: FAIL, unknown requests give `InvalidAction`.
- [ ] **Step 3:** Implement. `trial.panel` holds the viewed conversation. A new `liveTurn{chat string; msg int; text strings.Builder; started time.Time}` collects the answer and also feeds the panel when both are the same. Store calls that write to disk run outside `t.mu`. Expected: PASS, also with `-race`.
- [ ] **Step 4:** Lifetime. Today one context ends the worker, the network bridge and the broker, and `failSendLocked` cancels it too. Failing tests `TestHistoryReadableAfterWorkerEnds`, `TestHistoryReadableAtTurnLimit`, `TestWorkerEndSavesTheLiveAnswer`, `TestLogoutLocksHistory`, `TestSignalClosesTheStore`. Then split it:
  - `workerCtx`: 40 minutes, owns the sandbox and the bridge. A pipe error cancels only this one. At its end a live answer is stored as `interrupted`, and open conversations become `ended`.
  - `brokerCtx`: ends on `logout`, `SIGINT`, `SIGTERM` or `SIGHUP`, and closes the store.
  - `session.sh` prints that the CLI session has ended and that the history stays readable, and restores the terminal's echo.
  - `run.sh` closes the VM after 3,000 s. In `manual` mode this becomes 7,200 s, so the history can be read after the worker's 40 minutes. The other modes keep their limit.

  Expected: PASS.
- [ ] **Step 5:** Gate, VM gate (the existing smoke run with its three turns), review, commit `feat(island-ai): record and reopen conversations`.

### Task 8: Drafts, opening and strips in QML

**Files:** Modify `TrialChat.qml`, `AiDraft.js`, `AiHeader.qml`, `AgentPanel.qml`. Test: new `tst_History.qml`, `tst_ComposerDraft.qml`, `tst_Drawing.qml`.

**Interfaces, produces:** `AiDraft.get(chat) → {text, cursor}`, `AiDraft.set(chat, text, cursor)`, `AiDraft.move(from, to) → bool`, `AiDraft.drop(chat)`, `AiDraft.clearAll()`. A conversation that has no ID yet uses the key `new`. In `TrialChat`: `property string viewedChat`, `function openChat(id)`, `function newChat(carry)`.

- [ ] **Step 1:** Failing tests:

```qml
function test_drafts_belong_to_their_conversation()   // type in A, open B, type, back to A: text and cursor of A
function test_draft_survives_tab_change_and_plasma_reload_of_the_tab()
function test_sent_text_clears_only_its_own_draft()    // also when another conversation is open once the reply arrives
function test_new_chat_is_local()                      // clicking ＋ sends "chat-new" only, enabled in every signed-in state
function test_strips_match_drawing_data()              // opened, ended, resume-failed, waiting, elsewhere
function test_start_new_carries_the_draft_and_does_not_send()
function test_back_and_stop_in_the_waiting_strip()     // "chat-open:<live>" and "cancel"
function test_mode_returns_to_ask_review()
function test_refused_turn_keeps_the_draft_data()      // each Reason with its text and strip; none leads to "disconnected"
function test_damaged_chat_is_read_only()              // strip: "Cuộc trò chuyện này bị hỏng một phần. Bạn vẫn đọc được phần còn lại."
function test_reading_works_when_failed_or_at_the_limit()   // history and chat-open are still sent, sending is locked
function test_sign_out_clears_every_draft()
```

- [ ] **Step 2:** Run. Expected: FAIL, drafts are global.
- [ ] **Step 3:** Implement with `AiStrip`. The clearing rule by usage counter goes; a draft is cleared when a reply shows `sent` for its own `Token`. Texts for a refused turn: `history` → `Không lưu được lịch sử. Tin nhắn chưa được gửi.`; `full` → `Lịch sử đã đầy 50 MiB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.`; `open` → the drawing's `resume-failed` strip; `worker` → today's text for an ended session; `cancelled` → no strip. Expected: PASS.
- [ ] **Step 4:** Gate, review, commit `feat(island-ai): keep a draft for each conversation`.

### Task 9: History page

**Files:** Create `AiHistory.qml`, `AiHistoryRow.qml`. Modify `history.go`, `AiHeader.qml`, `TrialChat.qml`. Test: `tst_History.qml`, `tst_Drawing.qml`, `history_test.go`.

**Interfaces, produces:**
- `history:{"Search","Archived","Cursor"}` → `{Rows:[{ID,Title,Model,Time,Group,Pinned,State}], Next, Archived, Total, Rev}`. `Time` is `14:32` in local time, `State` is `""`, `current` or `live`. The model is its short name, `Hydrogen`.
- `chat-rename:{ID,Title}`, `chat-pin:{ID,On}`, `chat-archive:{IDs,On}`, `chat-delete:{IDs}`, `chat-delete-all`. For the live conversation, archive and delete give `org.example.ChatBusy`.

- [ ] **Step 1:** Failing Go tests: `TestHistoryPagesFitTheReply` (50 rows with 80-character titles in 4-byte characters stay below 32 KiB), `TestLiveChatCannotBeArchivedOrDeleted` (alone, in a selection, and by delete-all: nothing is deleted then), `TestDeletingTheOpenChatShowsAnEmptyOne`, `TestDeleteFreesStagedItemsAndThumbnails`, `TestHistoryWorksWhenFailedOrAtTheLimit`, `TestHistoryStartsNoProcess`.
- [ ] **Step 2:** Failing QML tests: `test_history_matches_drawing` for `history`, `row-menu`, `pinned-menu`, `running-menu`, `rename`, `rename-empty`, `archived`, `delete-one`, `history-older`, `history-search`, `no-results`, `history-empty`, `loading`, `history-error`, `history-menu`, `archive`, `archive-menu`, `elsewhere`, with the 4 px gap of the header and row ⋯ menus; and

```qml
function test_row_menu_opens_by_hover_button_right_click_and_menu_key()
function test_rename_enter_saves_esc_restores_empty_disabled()
function test_ime_enter_does_not_commit()              // Enter and Esc while inputMethodComposing
function test_undo_strip_lasts_6s_and_waits_while_hovered()
function test_undo_restores_place_and_pin()
function test_scroll_loads_next_page_and_keeps_position()
function test_search_waits_150ms_and_ignores_late_replies()
function test_keyboard_reaches_every_action()          // Tab order, arrows in the list, focus returns after each dialog
function test_100_open_close_leave_no_objects()
```

- [ ] **Step 3:** Run both. Expected: the Go tests FAIL with `InvalidAction`, the QML tests because `Lịch sử` does nothing.
- [ ] **Step 4:** Implement. The page replaces the conversation inside the panel. The list keeps at most 150 rows (3 pages) and reloads what scrolls out. `parseReply` checks the new fields, and `isSlow` learns the new requests, so Stop and sign-out never wait for them. Deleting a conversation also drops its QML draft. Expected: PASS.
- [ ] **Step 5:** Gate, VM gate, real screenshots in both themes, review, commit `feat(island-ai): add the history page`. **Show the owner real screenshots of slice 2.**

---

## Slice 3: answers and downloads

### Task 10: Row under each answer

**Files:** Create `AiAnswerActions.qml`. Modify `AgentPanel.qml`, `history.go`. Test: `tst_History.qml`, `tst_Drawing.qml`, `history_test.go`.

**Interfaces, produces:** `answer:{Chat,Message,Offset}` → `{Text, Offset, More}`, the original Markdown in parts of at most 16 KiB cut between characters; `rate:{Chat,Message,Value}` with `up`, `down` or `""`.

- [ ] **Step 1:** Failing tests: Go `TestAnswerReturnsOriginalMarkdown` (a full 32 KiB answer comes in parts), `TestRatingIsStoredAndExclusive`; QML `test_answer_row_matches_drawing` (`answer-copied`, `answer-useful`, `answer-not-useful`, `stopped`), `test_no_row_while_answering_or_after_failure`, `test_time_formats` with these exact cases:

```qml
{ ended: today1432, ms: 8000,  text: "14:32 · 8 giây" }
{ ended: dec21,     ms: 8000,  text: "21/12 · 8 giây" }
{ ended: today1432, ms: 400,   text: "14:32 · 1 giây" }
{ ended: today1432, ms: 72000, text: "14:32 · 1 phút 12 giây" }
{ ended: dec21of2025, ms: 8000, text: "21/12/2025 · 8 giây" }
```

- [ ] **Step 2:** Run. Expected: FAIL, `AiAnswerActions is not a type`.
- [ ] **Step 3:** Implement. The check mark lasts 2 s and announces `Đã sao chép câu trả lời`. Tooltips: `Sao chép`, `Hữu ích · chỉ lưu trong Island`, `Chưa hữu ích · chỉ lưu trong Island`. One timer per panel, stopped when hidden. Expected: PASS.
- [ ] **Step 4:** Gate, review, commit `feat(island-ai): add copy, rating and time under answers`.

### Task 11: Export in Go

**Files:** Create `internal/history/export.go`, `export_test.go`. Modify `tests/agyvm/history.go`.

**Interfaces, produces:**

```go
func (s *Store) ExportMarkdown(ctx context.Context, chat, path string) error
func (s *Store) ExportZip(ctx context.Context, chats []string, path string, progress func(done, total int)) error // nil = all, with pinned and archived
```

Requests: `export:{IDs|All, Format: "md"|"zip", Path}`, `export-cancel`, `export-close`. While one runs, replies carry `Export {State: running|done|failed, Done, Total, Name, Folder}`.

Markdown: `# <title>`, a line with model and dates, then `## Bạn` and `## Gemini` with the time. Attachments appear as `📎 <name>`. A stopped or interrupted answer says so. Names in the zip: `YYYY-MM-DD <title>.md`, at most 120 bytes.

- [ ] **Step 1:** Failing tests: `TestMarkdownKeepsCodeBlocks`, `TestZipNamesAreSafeAndUnique`, `TestCancelLeavesNoFile`, `TestFailedExportKeepsTheOldFile` (target exists, disk error), `TestExportRefusesSymlinkAndFolderTargets`, `TestExportOfARunningChatHasItsFinishedMessages`, `TestZipStreams` (50 MiB of chats, heap growth at most 8 MiB), `TestExportNeverHoldsIDs`.
- [ ] **Step 2:** Run. Expected: FAIL, `undefined: ExportZip`.
- [ ] **Step 3:** Implement with `archive/zip`: write to a temporary file of mode 0600 beside the target, `fsync`, rename. Expected: PASS.
- [ ] **Step 4:** `BenchmarkZip50MiB`. Gate, review, commit `feat(island-ai): export conversations`.

### Task 12: Selection and downloads in QML

**Files:** Modify `AiHistory.qml`, `AiHistoryRow.qml`, `TrialChat.qml`. Test: `tst_History.qml`, `tst_Drawing.qml`.

- [ ] **Step 1:** Failing tests: `test_download_states_match_drawing` for `select-none`, `select-many`, `delete-many`, `zip-progress`, `zip-done`, `download-failed`, `delete-all`; `test_selection_survives_paging_and_search`; `test_live_chat_in_selection_locks_archive_and_delete` (download stays possible, the note is `Dừng câu trả lời trước.`); `test_save_dialog_keeps_the_island_usable` (the same layer rule as the file dialog); `test_no_request_when_the_dialog_is_cancelled`; `test_download_all_includes_pinned_and_archived`; `test_esc_leaves_selection_first`.
- [ ] **Step 2:** Run. Expected: FAIL, `Chọn nhiều…` does nothing.
- [ ] **Step 3:** Implement with the existing `FileDialog` in save mode. Suggested names: `<title>.md` and, as drawn, `island-ai-YYYY-MM-DD.zip`. `Mở thư mục` calls `Qt.openUrlExternally` with the folder. Downloads also work after the worker has ended and at the turn limit. Expected: PASS.
- [ ] **Step 4:** Gate, VM gate, real KWin check of the save dialog, review, commit `feat(island-ai): select and download conversations`.

---

## Acceptance

### Task 13: VM run, memory and benchmarks

**Files:** Modify `kde/cycles/*`, `kde/interactive/{run,session}.sh`, `interactive.go`, `check.go`, `manual.go`; `island-ai/README.md` (new section `P0.5N.7`).

- [ ] **Step 1:** Add a scripted agent mode for the VM, `island.demo=1`: fixed answers that arrive in pieces, no CLI and no account. It accepts `open`. In this mode `interactive.go` skips its network checks, `session.sh` skips the network, browser and consent steps, and `run.sh` does not need `ISLAND_AGY`. Failing check first: the VM run asks for `history` and expects two conversations. Expected: FAIL without the mode, PASS with it.
- [ ] **Step 2:** VM run: two conversations, rename, archive and undo, restart `plasmashell`, open the first one, continue it, download a zip, delete one. The VM's disk changes are thrown away, so the guest itself checks the zip's names and contents before it reports. Expected: `trial PASS`.
- [ ] **Step 3:** 40 cycles with 200 stored conversations: open the tab, the history and a conversation, close. Expected: at most 128 KiB per cycle, three runs each for the panel and the popup version. Report before and after.
- [ ] **Step 4:** Collect all benchmark results in one table: target, before, after, how to repeat. A missed target is reported, not hidden.
- [ ] **Step 5:** Commit `test(island-ai): accept history in the VM`.

### Task 14: Final reviews and real turns

- [ ] **Step 1:** Neon reviews the whole branch. Findings are fixed test first.
- [ ] **Step 2:** Real screenshots of every state that can be reached, in both themes and both sizes, next to the drawing. Astra reviews them against the 46 states. Repeat until no difference is left or the owner accepts it.
- [ ] **Step 3:** **Ask the owner** for 4 real turns and to sign in: tell Gemini a made-up word; start a second conversation; go back and ask for the word; change the model in the old conversation and ask again. Expected: the word comes back. If not, stop and report: continuing old conversations then needs a new decision.
- [ ] **Step 4:** The owner tries it by hand in the VM.
- [ ] **Step 5:** Commit the results. Merge and push only when the owner says so.

### Task 15: README, pictures and demo

Starts only after Task 14 is accepted.

- [ ] **Step 1:** Merge `main` into the branch. Run all gates again. List what `main` has gained since `802a322`, and which Island plans of the suite session (R5a, R5, R6) are in it. Only those are documented.
- [ ] **Step 2:** Check every picture and clip in `docs/media/` for an Island without the AI tab. Give the owner the list of files to replace.
- [ ] **Step 3:** Record `docs/media/demo-island-ai.webp` from the running tab in the scripted mode, both themes: question, streamed answer, attachments, `@`, model, clip, history, continue, zip. Target: at most 5 MB. The caption says that the answers are scripted and that the tab runs in the VM for now. The other clips replace the outdated ones.
- [ ] **Step 4:** Write `docs/island-ai/{README,composer,history,models-voice,privacy,tools}.md`. `tools.md` separates what exists from what is planned; the current tab runs without tools.
- [ ] **Step 5:** Update `README.md` and `README.vi.md` together: Island AI as a leading section with the clip, links to the pages and to the drawing, and the benchmark table of Task 13. Check every link and picture.
- [ ] **Step 6:** Neon checks each claim against the code. Show the owner the result. Push only when the owner says so.

## Texts that are not in the drawing

Four texts, in strips the drawing already has: history not saved, history full, damaged conversation (Task 8), and answer not saved (Task 7: `Câu trả lời này chưa được lưu vào lịch sử.`). The owner confirms them with this plan.

## Order and size

Tasks 1 to 4, then 5 and 6 side by side (they share no files), then 7 to 15 in order. After slices 1 and 2 the owner sees real screenshots and can stop or change course.
