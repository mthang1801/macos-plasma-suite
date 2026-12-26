# Editing a sent message: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkboxes.

**Goal:** a sent message can be taken back into the composer, corrected, and sent as a new message; the old one is marked "Đã sửa".

**Architecture:** the helper owns the edit (which message, which waiting files were put aside), because it already owns the staged files and checks them at every turn. The history stores on the new message which one it replaces; the mark on the old one is derived. The tab holds only the text put aside.

**Tech stack:** Go (`island-ai/internal/history`, `internal/broker`), QML (`island-ai/ui`).

**Spec:** `docs/superpowers/specs/2026-12-26-island-ai-edit-message-design.md`; drawing `docs/specs/assets/2026-12-26-edit-message.html`.

## Global constraints
- Texts, exactly: `Sửa tin`, `Đang sửa tin đã gửi`, `Đang sửa tin đã gửi · tệp cũ không gửi kèm`, `Hủy`, `Đã sửa`; in an export `*Đã sửa.*`.
- One press is at most one turn. Nothing is added to the owner's text. No file is read again.
- Colours, sizes and fonts only from `AiTheme`; glyph `pencil`; strip `AiStrip`; tooltip as under an answer.
- Test first, seen failing for the right reason. No "Binding loop". History files stay 0600 and readable by the installed version.
- Starts after the round "Enter, delay, running Markdown" is reviewed and merged into the branch: same files.

## Review focus
- Edit a message, then the CLI refuses it or it cannot be written to the CLI: text in the composer, edit still on, no mark, files put aside not lost.
- Press the pencil of another message while editing one: the first draft put aside is kept, not the half-edited text.
- Leave the conversation, start a new one, delete it, or sign out while editing: no text of one conversation lands in another.
- The helper ends while editing: the text in the composer stays as a draft; the text put aside comes back under it, not lost.
- A message with `📎` lines or one split in several blocks: the composer gets the text as typed, once, without file names.

### Task 1: history and export
**Files:** `internal/history/store.go`, `export.go`, their tests.
**Produces:** `Message.Edited bool`; `record.Edits int` (`json:"edits,omitempty"`); `func (s *Store) BeginEdit(chat, model, effort, text string, items []Item, edits int) (string, int, error)`; `BeginTurn` stays as it is and calls the same code with 0.
- [x] Tests: `TestEditMarksTheOldMessage` (after reopening the store `msgs[0].Edited == true`, the new one false, texts unchanged); `TestEditOfUnknownMessageIsRefused` (0 with an empty chat, a number of an answer, a number not there: `ErrInvalid`, nothing written); `TestStrayEditsIsIgnored` (a file whose `edits` names an answer or a later message reads without damage and without mark); `TestEditTwice` (editing the replacement marks it too); `TestExportSaysEdited` (Markdown and zip contain `*Đã sửa.*` once, under the old text).
- [x] RED, then code, then green with `-race`.

### Task 2: helper
**Files:** `internal/broker/history.go`, `compose.go`, `panel.go`, dispatch, their tests.
**Consumes:** `BeginEdit`, `Message.Edited`.
**Produces:** requests `edit:{"Chat":string,"Message":int}` and `edit-end`; view field `Editing *struct{ Message int; Text string; Files bool }` (`omitempty`; `Text` only in the reply to `edit:`); `trialBlock.Edited bool` (`omitempty`) and `trialBlock.Editable bool` (`omitempty`, on the last block of a sent message with text: it never changes); view field `CanEdit bool` (`omitempty`, only in answers to `poll:edit:`): the conversation takes edits now. The pencil shows where both are true. `turn:` carries `Edits int`; if it is not the message being edited (0 when none), the turn is refused and the edit stays.
Rules: `edit:` refuses (`InvalidEdit`) another conversation than the shown one, an unknown message, one without text, a locked or archived conversation. It moves the staged files aside; a second `edit:` changes the message and keeps what is aside. `edit-end`, and every change of the conversation, puts them back. A turn taken while editing calls `BeginEdit`, marks the old block, ends the edit and puts the files back once the new message has gone out; a refused turn leaves the edit as it was. A message that moves to a new run of the CLI keeps its `edits`. `BeginEdit` answers `ErrInvalid` also where the conversation is gone or was changed from outside, which `mayHaveChanged` takes for "nothing changed": the list is refreshed after any refused edit.
- [ ] Tests: `TestEditTakesTheTextAsTyped`, `TestEditPutsFilesAside`, `TestSecondEditKeepsWhatIsAside`, `TestRefusedEditLeavesNoMark`, `TestEditIsOneTurn`, `TestLeavingEndsTheEdit` (open another, new, carry, delete, sign out), `TestEditRefusals`, `TestMarkReachesAPageAlreadyShown` (cursor of a page read before the edit).
- [ ] RED, then code, then green with `-race`.

### Task 3: tab
**Files:** `ui/AgentPanel.qml`, `ui/TrialChat.qml`, `ui/AiDraft.js`, tests in `tst_ComposerDraft.qml`, `tst_AnswerActions.qml`, new `tst_EditMessage.qml`.
**Consumes:** the fields and requests of Task 2.
**Produces:** `AiDraft` state `aside`, one entry `{ message, text, cursor }` per conversation, functions `beginEdit(prev, chat, message, text)`, `endEdit(prev, chat, keepText)`; pencil `objectName: "editMessage"`, mark `"editedMark"`, strip `"aiEditStrip"`.
Rules for the text put aside (from the review of the draft machine, 2026-12-26): it has a slot of its own, never `drafts[key]`, which `beginTurn` deletes; it stays aside until the turn is "sent", not until the press; the turn carries the number of the edited message through question, lost and waiting, and whatever gives the text back also restores the edit; it is known to `emptyState`, `cloneState`, `exportState`, `apply`, `clearAll`, `dropDeleted`. `test_message_conservation` gets the events "edit" and "cancel edit" before any code.
Left from that review, to be closed here: a text held while its turn is `lost` or `question` keeps its bubble, marked as not confirmed (today it can be shown nowhere until the helper is back); `dropDeleted` also drops an open turn of the deleted conversation; one comment each at `withdraw` and where `beginTurn` deletes the draft; `given` has two meanings, give the second one its own name.
Rules: the pencil shows on hover of the message row or with keyboard focus, left of the bubble, 28 px, without moving anything; Tab reaches it in reading order; its accessible name is "Sửa tin". Escape order: an open menu or @ list, then the edit. The strip follows `AiStrip` "info" with the colour `bubble`. A message on which the pencil was pressed scrolls nowhere. After sending the page follows the new message as for any message.
- [ ] Tests: the five points of "Review focus"; `test_pencil_moves_nothing`; `test_escape_and_cancel_give_the_draft_back`; `test_enter_sends_the_edit_once`; `test_shift_enter_breaks_the_line`; `test_no_pencil` (voice clip, archived, read-only); `test_drawing` (366 and 600 wide, dark and light).
- [ ] RED, then code, then the whole QML suite.

### Task 4: numbers and documents
- [ ] Benchmark in `internal/history`: opening a conversation of 1,000 messages with 0 and with 100 edits; bound: 5 % over the version before.
- [ ] Test plan of the VM: one step "edit" in the group `desktop` (edit, send, restart the helper, mark still there).
- [ ] `island-ai/README.md`, `docs/island-ai/` : how to edit, what Gemini remembers.
