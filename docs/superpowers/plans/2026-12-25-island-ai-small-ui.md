# Island AI small interface changes: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The eight changes of the design, in the trial VM's AI tab.

**Architecture:** The history store counts damaged conversations while it writes an export; the broker passes the number on; the history page shows it. Everything else is in the QML of the tab.

**Tech stack:** Go 1.27, Qt 6 Quick, Qt Quick Test.

**Spec:** `docs/superpowers/specs/2026-12-25-island-ai-small-ui-design.md` (read it whole; the numbers below are its numbers).

## Global constraints

- Texts exactly as in the design, Vietnamese as written there.
- `history.Limit` stays `50 << 20`. Measurements in documents keep MiB.
- Every colour and size from `AiTheme`; no new number where a token exists.
- Test first, seen to fail for the right reason. No test is weakened: one that pins the old behaviour is changed only where the design changes it.
- Checked at 366×350 and 600×472, styles Basic, Fusion, org.kde.desktop, scales 1, 1.5, 2.
- The drawing (`drawing.js`) is not edited. A place where the design now differs from it is an exception in the test, with the design's file name.

## Review focus

1. A strip that closes itself while the pointer or the focus is on it, or that the user never saw: it must wait. (Task 1)
2. A result that arrives again in the next poll after the strip closed itself: it must not come back. (Task 1)
3. A last line cut off by a crash: not "damaged"; a file with nothing readable: "damaged". (Task 1)
4. Escape pressed twice, or together with "Hủy" or "Xong": one end is sent, and the second Escape does not close the Island by surprise while the first is on its way. (Task 2)
5. The "Đăng xuất" button under an old notice after a later one, or after signing in again: gone. (Task 2)

---

### Task 1: Downloads and deletion (changes 3, 4, 5, 8)

**Files:**
- Modify: `island-ai/internal/history/export.go`, `island-ai/tests/agyvm/history.go`
- Modify in `island-ai/tests/agyvm/kde/interactive/`: `AiExportStrip.qml`, `AiHistoryBar.qml`, `AiHistory.qml`, `AiHistory.js`, `TrialChat.qml` (line 159 only)
- Test: `island-ai/internal/history/export_test.go`, `island-ai/tests/agyvm/history_test.go`, `tst_HistoryPage.qml`, `tst_History.qml`

**Interfaces (produces):**
- `func (s *Store) ExportMarkdown(ctx context.Context, chat, path string) (damaged int, err error)`
- `func (s *Store) ExportZip(ctx context.Context, chats []string, path string, progress func(done, total int)) (damaged int, err error)`
- `chatHead.damaged bool`, set by `scanChatHead` by the rule of `parse` in `store.go`: a whole line that is too long, does not decode or is out of order, or no valid line at all
- `exportView.Damaged int` with the tag `json:",omitempty"`, set only together with the state `done`
- `AiExportStrip.damagedCount: int`, `AiExportStrip.format` as today

- [ ] **Step 1: Go tests, failing.** `TestExportSaysWhatIsDamaged` with rows: whole (0, no line in the file), one unreadable line in the middle (1), a line over the limit (1), a line out of order (1), nothing readable (1), a cut last line (0), a running conversation (0). The file has, directly after the subtitle and a blank line, `> Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn.` and a blank line before the first message. A zip of two damaged and one whole gives 2 and marks only those two files. In the broker: `TestExportReportsTheDamaged`: `Damaged` is 2 when done, absent while running, after a failure and when nothing is damaged.
- [ ] **Step 2: Run them; they fail on the missing number and line.**
- [ ] **Step 3: Implement.** The broker's `write` callback returns `(int, error)`; `runExport` stores the number under `mu`.
- [ ] **Step 4: QML tests, failing.**
  - `test_a_saved_strip_closes_itself`: gone after 6,000 ms (a property `savedDurationMs`, shortened in the test), `closeRequested` once, not shown again when the same result is sent again. Rows that stay: running, failed, `Damaged: 1`.
  - `test_the_saved_strip_waits`: pointer on it, focus by key on "Mở thư mục", strip not visible; the time left goes on afterwards.
  - `test_a_damaged_download_is_told`: md `Cuộc này bị hỏng một phần, có thể thiếu tin nhắn.`; zip with 2 `2 cuộc bị hỏng một phần, có thể thiếu tin nhắn.`; not cut at 366 and 600; "Không gồm tệp đính kèm." still there; both announced, once.
  - `test_deleting_several_says_it_is_final`: second line `Không thể hoàn tác.` in `metaSize`, `secondary`; bar taller by `metaLine` only while it asks; gone first when the page is too low; nothing when one row is deleted.
  - The rows that hold "50 MiB" become "50 MB" (QML and the notice in Go).
- [ ] **Step 5: Run them; they fail. Step 6: implement. Step 7: run them, `tst_HistoryPage`, `tst_History` and `tst_Drawing` in three styles at 1 and 2; Go gate.**

### Task 2: Chat page (changes 1, 2, 6, 7)

**Files:** `AiShareNotice.qml`, `TrialChat.qml`, `AgentPanel.qml`; tests `tst_History.qml`, `tst_Recorder.qml`, `tst_Attachments.qml`, `tst_SpecLayout.qml`

**Interfaces (produces):** `AgentPanel.placeholderAction: var` (null or `{ text, enabled, run }`), object name of its button `aiEmptyAction`.

- [ ] **Step 1: Tests, failing.**
  - Change 1: `secretBtn` has `destructive: true` and `primary: false`, the colours of "Đăng xuất"; "Đồng ý và gửi" stays primary. Focus and keys as before.
  - Change 2: `noticeActions` is `[{ text: "Đăng xuất", danger: true, run }]` exactly when the last error notice is `signOutUnfinishedText`; pressing it, by pointer and by key, opens the question `signout` and sends nothing; "Hủy" brings the focus back to a place that exists; gone after a later notice, a lost broker and a new sign-in.
  - Change 6: `test_escape_cancels_only_the_recording` becomes "keeps": Escape sends `rec-stop` once and the clip is staged; "Hủy" sends `rec-cancel`; before the broker answers, the queued start is dropped as today; a second Escape while the end is on its way sends nothing and closes nothing.
  - Change 7: offline, the button "Thử lại" is under the text, does what the menu entry does, is off while `pending`, is reached by Tab; at low height the text goes first; absent in every other phase.
- [ ] **Step 2: Run them; they fail for these reasons. Step 3: implement. Step 4: run the four files and `tst_Drawing` in three styles at 1 and 2.**

### Task 3: Documents

**Files:** `docs/island-ai/{history,models-voice,privacy,README}.md`, the table "Texts added after the review" in the earlier design, `island-ai/README.md`, `README.md` and `README.vi.md` where they describe one of the eight.

- [ ] Escape keeps the clip (`models-voice.md` line 33); the full history is "50 MB" (`history.md` line 80); the strip closes itself, the warning about damaged conversations, the final deletion, the two buttons. Only what the code does.

### After the tasks

Whole QML suite, Go gate, overlay, test-modes, VM history, one memory run of 40 cycles, the zip benchmark alone on a quiet machine, pictures light and dark, final review.
