# Thinking sign and message queue: implementation plan

> **For agentic workers:** steps use checkboxes. Test first, seen failing for the right reason. One task after the other; each ends with its own patch and report.

**Goal:** the page shows that Gemini has a message and is thinking; messages sent during an answer wait in a queue that can be cancelled.

**Architecture:** the sign is derived in the tab from the state it already polls. The queue lives in the helper (`internal/broker`), which starts the next message when a turn ends with "done". It has a request of its own, `queue:`, so that the draft machine for the one open turn (`AiDraft.sent`) stays as it is.

**Spec:** `docs/superpowers/specs/2026-12-26-island-ai-thinking-queue-design.md`

## Global constraints
- Texts, exactly: `Đang suy luận…`, `Đang chờ gửi`, `Chưa gửi`, `Gửi`, `Hủy`, `Hàng đợi đã đủ 5 tin.`, `Chờ Gemini trả lời xong để gửi bản sửa.`
- One press is at most one message, and a message goes at most once. A message moves to a new run of the CLI at most once, as now. Turns stay strictly serial.
- Colours, sizes, fonts only from `AiTheme`; reuse `AssistantHeader`, the bubble of `pendingUserBubble`, `AiAction`, `AiStrip`. No new animation.
- "Composing" means `preeditText` is not empty; never read `inputMethodComposing`. Waiting for a word goes through `AiWordCommit.qml`.
- Do not hold `mu` across disk or D-Bus work; `histMu` comes before `mu`. No text of a message in a log.
- An older tab with this helper, and this tab with an older helper (no `Queue` support seen), work as today.

## Review focus
- A ends in the same moment as B is sent: B goes exactly once, never stays behind without an answer running.
- B is sent before the new conversation of A has its number.
- "Hủy" in the moment the helper starts B: either it is sent and stays, or it comes back; never both, never neither.
- Files: those of B do not go with A or C, nor are files staged later taken along; no file is left behind on disk after Hủy, sign-out, deletion or the end of the helper.
- Stop, then the queue: nothing is sent without a press.

### Task 1: the sign of thinking (ships alone)
**Files:** `ui/AgentPanel.qml`, `ui/TrialChat.qml` if needed, new `ui/tst_Thinking.qml`.
**Now:** `sendingStatus` (~2605) shows until `pendingTaken`; the live header needs `hasPreview` (~865, 2620) or `liveHeaderRow >= 0` (~1645).
**Produces:** `readonly property bool thinking` in `AgentPanel`: the shown conversation's own turn is with the CLI, state `streaming`, and there is no preview and no live header row. One `AssistantHeader` serves both states, so nothing jumps when words come.
- [ ] Tests: `test_thinking_from_taken_to_first_words`, `test_not_while_sending`, `test_not_for_another_conversation`, `test_gone_after_stop_error_empty`, `test_shown_after_reopening`, `test_no_jump_when_words_come` (y of the header is equal before and after), `test_follow_up_and_correction`, `test_reader_scrolled_up_is_not_moved`, `test_said_once_to_the_screen_reader`; 366 and 600 wide, dark and light.
- [ ] RED, code, green; `task1.diff`.

### Task 2: the queue in the helper
**Files:** new `internal/broker/queue.go`, `queue_test.go`; hooks in `compose.go` (dispatch, `handleTurn` checks shared, not copied), `history.go` (`finishTurnEvent`, `startTurnLocked`, `endSessionLocked`, leaving and deleting a conversation), `supervisor.go` (`inUseLocked`), `panel.go`.
**Produces:**
- `queue:{"Text","Items","Confirm","Token","Chat","After"}`: checks as for `turn:`. `After` is the token of the running turn the tab saw; it names the conversation when `Chat` is still empty. If nothing runs any more and the queue is not held, it starts at once as that turn. Errors: those of `turn:`, and `QueueFull` at 5.
- `queue-drop:TOKEN`: the reply carries `Dropped {Token, Text}` and its files are staged again behind the present ones; if there is no room for all, `QueueNoRoom` and nothing changes. An unknown token is `QueueGone`.
- `queue-send`: starts the first of a held queue; `InvalidTurn` while a turn runs.
- View fields, `omitempty`: `CanQueue bool`, `Queue []{Token string; Text string; Files int; Names []string}`, `QueueHeld bool`. `Text` and `Names` only in a reply that resets the page or in the first one after the queue changed, never in every poll.
**Rules:** entries take the staged files out of `staged`, as an edit puts files aside. Next one starts only after event `done` is on disk, with the same conversation shown and `canSendLocked`; every other end sets held. Leaving the conversation does not stop the running answer and does not drop the queue; coming back shows it. A non-empty queue counts in `inUseLocked` unless it is held. The end of the helper, sign-out and deletion remove the files.
- [ ] Tests, with `-race`: `TestQueueGoesInOrder`, `TestQueueOneAtATime`, `TestQueueRacesTheEnd` (100 rounds), `TestQueueBeforeTheConversationHasANumber`, `TestQueueHeldAfter` (cancelled, interrupted, limit, refused, empty, lock, another conversation), `TestHeldQueueNeedsAPress`, `TestNewMessageLeavesHeldQueue`, `TestDropGivesTextAndFilesBack`, `TestDropRacesTheStart`, `TestQueueKeepsFilesApart`, `TestQueueFull`, `TestQueueEndsWith` (sign-out, deletion, helper), `TestQueueTextIsNotInEveryPoll`, `TestOldTabUnchanged`, `TestQueueSurvivesARestartedCLI`.
- [ ] RED, code, green; benchmark `BenchmarkPollWithQueue` (0 and 5 messages of 16 KiB; bound 5 %); `task2.diff`.

### Task 3: the queue in the tab
**Files:** `ui/TrialChat.qml`, `ui/AgentPanel.qml`, `ui/AiDraft.js`, new `ui/tst_Queue.qml`, `tests/ime/tst_RealIme.qml`.
**Produces:** `AiDraft.queued`, `[{ token, chat, text, run }]`, known to `emptyState`, `cloneState`, `exportState`, `apply`, `clearAll`, `dropDeleted`; rows `objectName: "queuedMessage"`, `"queueCancel"`, `"queueSend"`; Stop beside Send `"aiStopBeside"`.
**Rules:** a queued message is not a turn: it never enters `AiDraft.sent`. Its bubble shows at the press, before the reply; a refusal gives text and files back. When its token becomes the running turn, its bubble becomes the ordinary one without appearing twice. A click aimed at Stop must not land on Send or on the microphone when they change places (`pressedOn`, `aiSwapGuard`).
- [ ] Extend `test_message_conservation` with the events queue, start, drop, hold, helper gone, before any code.
- [ ] Tests: `test_enter_and_send_queue_while_answering`, `test_queue_while_opening`, `test_order_and_no_double_bubble`, `test_cancel_returns_text_before_draft`, `test_held_after_stop`, `test_sixth_stays_in_composer`, `test_stop_stays_in_reach`, `test_swap_does_not_misfire`, `test_correction_waits_with_words`, `test_helper_gone_gives_text_back`, `test_old_helper_blocks_as_today`, `test_keyboard_and_names`, `test_questions_before_queue`; 366 and 600, dark and light. In `tests/ime`: Enter, number pad Enter and Send during an answer, word committed and underlined, all three kinds of input method.
- [ ] RED, code, green; `task3.diff`.

### Task 4: documents and the installed product
- [ ] VM step `queue` in the group `desktop`: A slow, B queued, Island closed, B answered once; Stop, held, "Gửi"; "Hủy". The fake agy counts the prompts.
- [ ] `island-ai/README.md`, `docs/island-ai/composer.md`: thinking, queue, what Stop does to it. `task4.diff`.

### Task 5: known bugs, after Task 4
Found while the branch was reviewed and tried before it went to `main` on 2026-12-26. None loses a message. Each: a test that fails first, then the fix; one patch per point. The most noticeable comes first.

- [ ] **5.1 A held or double Enter in rename closes the history page.** `ui/AiHistoryRow.qml`, `enterRename`. History, rename, type a name, hold Enter for a second or press it twice quickly: the name is saved once, then the next Enter goes to the row, opens the conversation and the page closes. Escape held in rename or search closes the page in the same way. With the real input method repeated keys mostly come with `isAutoRepeat == false`, so that flag alone does not help. Expected: one press, one effect; Enter and Escape are ignored by the row and the page until the key was released, or for a short time after the rename or search ended. Tests: `tst_History.qml`, and a row in `tests/ime` with several key presses that are not marked as repeats.
- [ ] **5.2 Enter needs two presses after `@` with a word still underlined.** Type `@báo` and press Enter while `báo` is underlined: the first press only ends the word and starts the search, the second picks the file. Expected: the first press picks the first match once the search has answered, or sends if there is none, never both. If that cannot be done without a surprise, leave it and say why. `ui/TrialChat.qml`, `handleMentionKey`.
- [ ] **5.3 Test missing for the picture check.** `ui/AiWordCommit.qml`, `commitWord`, the branch without a word: `if (after && allowAction && picture === screenPicture())`. Taking the check out fails no test. It keeps Enter from sending the draft of another conversation when the view changed under an underlined word. Write the test with a draft waiting in the other conversation.
- [ ] **5.4 Two open copies of the tab (rare).** With the tab open on two screens, a correction begun in one and ended in the other, and a word half typed in the first: the draft from before the correction can be lost when that tab is hidden or "Hủy" is pressed. An open Island closes when it loses the focus, so this hardly happens. A first sketch is in `/var/tmp/island-edit/SMALL-I1.diff`; it is older than `AiWordCommit.qml` and must be adapted. A larger attempt was refused because it could lose the draft with a single tab: any fix must pass `test_message_conservation` for one tab first.
- [ ] **5.5 Benchmark still to run.** `island-ai/tests/bench-edit.sh` on a quiet computer: opening a conversation of 1,000 messages with 100 corrections costs at most 5 % more than with none. Write the numbers into `island-ai/README.md`.

Known and left as it is: a click on Send with a word underlined sends the word as the screen shows it (`ưindows`), while Enter lets Unikey restore `windows` first.

Not yet tried on the owner's desktop: a picture and a PDF, a file through `@`, a real voice clip, going on after the CLI was let go, deleting a conversation. These need the owner, who sends the messages.

## Before the owner's desktop
Whole QML suite, Go gate, `tests/ime/run.sh` in three styles, the trial with the real fcitx5, VM steps `edit` and `queue`, an independent review. Installing, restarting Plasma, merging and pushing need the owner's word each time.
