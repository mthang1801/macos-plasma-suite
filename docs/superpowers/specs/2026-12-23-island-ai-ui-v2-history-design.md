# Island AI: new look and conversation history · Design

**Status:** the owner approved the drawing and this design on 2026-12-23. No code exists yet.
**Drawing (binding):** [`docs/specs/assets/2026-12-23-island-ai-v2.html`](../../specs/assets/2026-12-23-island-ai-v2.html), 46 states, light and dark, 366 × 350 and 600 × 472.
**Parent spec:** [`docs/specs/2026-12-16-island-ai.html`](../../specs/2026-12-16-island-ai.html). Where the two disagree on storage or on the look of the AI tab, this document wins.

Items marked **(call)** were settled by the author, not by the owner.

## 1. Why

- The owner clicked `Lịch sử` in the last VM session and nothing happened. The button is a disabled placeholder, and no conversation is recorded. Closing the VM or the session loses everything.
- The owner finds the AI tab unclear and not attractive, above all in light and dark mode.
- Island AI is the part of the suite the owner values most. It needs a demo of matching quality in the README.

## 2. Goals and non-goals

**Goals**

1. Every conversation is recorded, listed, reopened and, where the CLI session still exists, continued.
2. Rename, pin, archive, delete, download one conversation, download several or all as a zip.
3. The AI tab matches the drawing in both themes and at every size from 366 × 350 to 600 × 800.
4. Copy, thumbs up, thumbs down and time under each finished answer.
5. README, its Vietnamese version, all outdated Island pictures and a full demo (§9).

**Non-goals now**

- Running on the real desktop. That is go-live (G0). Survival after power-off is reviewed and tested there, but the storage format must not need to change for it.
- Search inside message text, sync between machines, import, forking a conversation.
- Sending ratings to Google. The CLI's ACP interface has no method for it.
- Reading or cleaning the CLI's own conversation files.

**It fails if** a message is shown as sent but was not recorded, an old conversation is silently continued without its context, or a conversation disappears without the user deleting it.

## 3. Limits

- VM trial only. Nothing is installed on the host. The other five tabs do not change.
- The test VM runs in RAM, so history and downloaded files last as long as the VM does. Nothing in the storage relies on that.
- The unmodified `agy` CLI over ACP. No token files, no paid credits, no automatic retry, one turn at a time.
- Opening the tab, the history or an old conversation starts no CLI process and uses no turn.
- QML never touches history files. The broker does.
- Any further turn with a real account needs a new budget from the owner. Until then a fake `agy` is used.
- Memory growth in the VM stays at or below 128 KiB per cycle.

## 4. Approaches

### Storage

| Option | For | Against |
| --- | --- | --- |
| **A. One append-only JSONL file per conversation, plus an index that can be rebuilt (chosen)** | Go standard library only. A damaged file costs one conversation. Deleting a conversation deletes one file. Export is one file in, one file out | No queries. The index must be kept in step |
| B. SQLite | Queries, transactions, full-text search later | The Go module has two dependencies and no cgo; a pure Go SQLite adds a large one. One damaged file can cost everything. Deleted text stays in free pages until vacuum |
| C. Read the CLI's own files | No storage of our own | Undocumented format, mixes in conversations that are not from Island, vanishes with the worker's temporary home. Outside the supported interfaces |

The parent spec named SQLite, and I agreed with it at first. Both reviewers argued for A, because the history needs only a list, a title search and whole conversations. The code sits behind a `Store` interface, so B remains possible.

### Continuing an old conversation

| Option | For | Against |
| --- | --- | --- |
| **A. `session/resume` on the first send (chosen)** | No turn used, no replayed messages, the CLI holds the real context | Works only while the CLI still has the session |
| B. `session/load` | Older and widely supported | Replays the whole conversation, which has to be discarded. Used only if the CLI does not offer resume |
| C. Send the old text again as a new prompt | Always possible | Costs quota, changes the context and pretends to be the same conversation |

### Implementation order

One plan in three slices, each usable by itself: (1) the new look without history, (2) history, (3) downloads and answer actions. Then the acceptance and the documentation (§9). A single large change was rejected because `TrialChat.qml` already has 3,301 lines and could not be reviewed in one piece.

## 5. Behaviour

### Recording

- A conversation is created on its first accepted send. An empty new conversation leaves no file.
- Order for every send: write the user's message and `fsync`, then hand the turn to the worker. If the write fails, nothing is sent, no turn is counted, the draft stays, and the error strip says `Không lưu được lịch sử. Tin nhắn chưa được gửi.` **(call)**
- The answer is written once it ends: finished, stopped or interrupted, with end time and duration. If the machine dies during an answer, that answer is lost; on the next open the message shows `Lượt bị ngắt.` **(call)**
- Attachments: only the file name and kind. Never the bytes, the path, a recording or raw CLI events.
- Title: the first line of the first message, at most 80 characters; the first file name if there is no text. No turn is spent on titles. **(call)**

### List

- Groups: Đã ghim, Hôm nay, Hôm qua, 7 ngày trước, 30 ngày trước, Tháng MM/YYYY, by local date of the last message, newest first. Renaming, pinning and archiving do not change that date. **(call)**
- Title search ignores case and Vietnamese accents, with the folding already used by `@`.
- A conversation that is archived leaves the list and moves to `Đã lưu trữ`. The undo strip stays for 6 seconds, and longer while the pointer is on it. **(call)**

### Opening and continuing

- Opening shows the stored text at once, with the normal composer. The first send resumes the CLI session, then sends.
- Each worker run has a random ID, stored with each conversation. If the ID differs from the running worker's, the CLI session no longer exists. The conversation is then read-only from the start, with `Bắt đầu cuộc mới`.
- If resuming fails, nothing is sent and no turn is counted. The draft stays, and `Bắt đầu cuộc mới` carries it over without sending it.
- One answer runs at a time. In other conversations the strip `Gemini đang trả lời ở cuộc khác` offers `Quay lại` and `Dừng`; Send is locked.
- Drafts and attachments belong to a conversation and live in RAM only. The mode returns to Ask Review whenever a conversation is opened.
- History stays readable when the worker has ended, the trial turns are used up, or Plasma restarts.
- `Đăng xuất` locks the history and does not delete it, as the parent spec requires. A later sign-in starts a clean profile, because Island cannot prove that it is the same person. How to unlock the old one is a G0 question.

### Actions

| Action | Rule |
| --- | --- |
| Rename | In the row. Enter saves, Esc cancels, 1 to 80 characters |
| Delete | Confirmed in the row. Removes the file. Copies at Google are not affected |
| Delete all | Includes pinned and archived conversations. Needs its own confirmation |
| Download | One `.md` file, place chosen in the KDE save dialog |
| Download several or all | One `.zip` with one `.md` per conversation. "All" includes pinned and archived. `Hủy` leaves no partial file |
| While an answer is running | That conversation can be downloaded, renamed and pinned, but not archived or deleted, alone or in a selection |
| Copy an answer | The whole answer as Gemini wrote it, in Markdown. A check mark for 2 seconds |
| Thumbs up, down | One or neither. Stored in Island only, and the tooltip says so |
| Time | `14:32 · 8 giây` today, `21/12 · 8 giây` earlier, `1 phút 12 giây` from one minute **(call)** |

Menus sit 4 px from their button. The `@` list sits 4 px above the composer.

### Texts added after the review

Approved by the owner on 24 December 2026. They are not in the drawing. Signing out now asks first (7).

| No. | When | Text |
|---|---|---|
| 1 | Turn limit reached | Đã dùng hết 5/5 lượt thử. Bạn vẫn đọc được lịch sử. |
| 2 | Session failed | Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp. |
| 3 | Session interrupted | Phiên bị ngắt. Bắt đầu cuộc mới để hỏi tiếp. (with the button "Bắt đầu cuộc mới") |
| 4 | Answer interrupted | Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại. |
| 5 | Model change failed | Không đổi được mô hình. Bắt đầu cuộc mới để tiếp tục. |
| 6 | Sign-out not finished | Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại. (with the button "Đăng xuất") |
| 7 | Question before sign-out (content approved by the owner 2026-12-25; the last sentence is left out when the history cannot be opened) | Đăng xuất? Bạn sẽ không mở lại được lịch sử hiện tại. Lịch sử này không bị xóa mà vẫn nằm trên đĩa, không mã hóa. Nếu muốn xóa, hãy bấm Hủy rồi xóa lịch sử trước khi đăng xuất. (buttons "Hủy" and "Đăng xuất") |
| 8 | Another export is running | Đang tạo tệp khác. |
| 9 | Empty archive page | Chưa có cuộc nào được lưu trữ. |
| 10 | Message empty or too long | Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại. |
| 11 | Action refused | Chưa thực hiện được. Hãy thử lại. |
| 12 | Copy failed | Không sao chép được. |
| 13 | Question before deleting several conversations, second line | Không thể hoàn tác. |
| 14 | Head of the downloaded file of a damaged conversation, under the date | > Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn. |
| 15 | Download of one damaged conversation, on the strip | Cuộc này bị hỏng một phần, có thể thiếu tin nhắn. |
| 16 | Zip with damaged conversations, on the strip (2 stands for the number) | 2 cuộc bị hỏng một phần, có thể thiếu tin nhắn. |
| 17 | History full, message not sent | Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại. |
| 18 | History full, action refused | Lịch sử đã đầy 50 MB. |

Rows 13 to 18 come from the [design of 25 December 2026](2026-12-25-island-ai-small-ui-design.md).

## 6. Storage

```
$XDG_STATE_HOME/island-ai/history/<profile uuid>/      0700
    profile.json                                       locked, epoch, format version
    chats/<chat uuid>.jsonl                            0600
    index.json                                         0600, can be rebuilt
    lock                                               held by the one writer
```

- Each line has `v`, `seq`, `at` (UTC) and `type`: `chat`, `title`, `pin`, `archive`, `session`, `user`, `answer`, `rate`. Readers skip unknown types, so later versions can add some.
- `session` holds the ACP session ID and the worker ID. Neither goes to QML or to logs.
- A torn last line is cut off on open. A damaged line elsewhere makes that one conversation read-only with a notice; the others are not affected.
- Files are opened with `O_NOFOLLOW`; only regular files are accepted. New files are followed by an `fsync` of the folder.
- Limit 50 MiB in total. When it is reached, sending stops with a message that asks the user to delete or download conversations. Nothing is ever removed automatically.
- The index is written to a temporary file and renamed. If it is missing, damaged or older than a conversation, it is rebuilt from the files.

## 7. Parts

| Part | Task |
| --- | --- |
| `internal/history` (new) | `Store`: create, append, list, read, rename, pin, archive, delete, rate; recovery and index |
| `internal/history` export | Markdown and zip, file names made safe and unique, written beside the target and renamed |
| `internal/acp` | Read `sessionCapabilities`, add `session/resume`, keep `load` as the fallback |
| `tests/agyvm/history.go` (new) | D-Bus requests for history, paging, grouping, export progress and cancel |
| `tests/agyvm/interactive.go`, `manual.go` | Worker messages to open and create sessions; the broker outlives the 40-minute worker |
| `AiTheme.qml`, `AiMenu.qml` (new) | Colours and sizes from the drawing; one menu for all buttons |
| `AiHistory.qml`, `AiAnswerActions.qml` (new) | History page; row under each answer |
| `TrialChat.qml`, `AgentPanel.qml`, `AiModelMenu.qml` and the other AI files | Moved to the new theme and layout. Parts are split out where they are changed |
| `plasmoids/island` | Only the look of the AI tab button, in the trial overlay |

The list is sent in pages of 50, a conversation in the pages the panel already uses (20 rows, 20 KiB). Only one conversation is held in the broker's panel at a time.

Two rules from the contrast check: the "disabled" ink is never used on code or hover surfaces, and state is never shown by colour alone.

## 8. Tests and benchmarks

Every task starts with a failing test that is seen to fail for the right reason. The fake `agy` covers resume, unknown session, a CLI without resume, and an answer that is running while another conversation is open.

The drawing is checked in three ways: measured positions and sizes in QML tests, real screenshots of the Island in both themes compared with the drawing state by state, and Astra's final review.

| Benchmark | Target **(call)** |
| --- | --- |
| First list page with 1,000 conversations | p95 ≤ 50 ms |
| Opening a 1 MiB conversation, first page | p95 ≤ 50 ms |
| Recording a message, including `fsync` | p95 ≤ 20 ms on the test disk |
| Rebuilding the index for 50 MiB | ≤ 2 s |
| Zip of 50 MiB | ≤ 5 s, extra memory ≤ 8 MiB |
| Opening the tab and the history | 0 CLI processes |
| 40 cycles in the VM, now with history | ≤ 128 KiB per cycle |

These are targets, not measurements. Before-and-after numbers go into both READMEs.

`session/resume` has only been seen in the CLI's list of capabilities. Whether Gemini really remembers the earlier messages after it must be tested with a real account, after the fake runs pass and the owner grants turns.

## 9. Last phase: README and demo

Requested by the owner on 2026-12-23. It starts only when the parts above are accepted.

1. Bring `main` into the branch, so that the performance work and the Island plans of the suite session are included. Document only what is on `main` at that moment. The notification history (R5a) and the phases R5 and R6 are mentioned only if they have been merged.
2. Update `README.md` and `README.vi.md` together. Island AI becomes a leading section.
3. Replace every picture and clip that shows the Island without its AI tab. Candidates: `preview-dark.png`, `preview-light.png`, `preview-continuity.png`, the five `demo-island*.webp`, and the four `island-ai-*.png`. The others are checked one by one.
4. `docs/media/demo-island-ai.webp`: one complete demo, recorded from the running tab in both themes, with synthetic content. Shows a question, a streamed answer, attachments, `@`, model choice, a voice clip, history, continuing and downloading.
5. Detailed pages under `docs/island-ai/`, linked from the README: overview, composer and context, history, models and voice, privacy and safety, and the AI tools and their status.
6. The approved drawing is linked as the design reference and may supply still pictures. Each picture says whether it is a drawing or a capture.

**One open point for this phase.** Island AI runs only in the VM and is not in the installer. A user who installs the suite today does not get the tab. The main pictures therefore need a visible note until go-live. The pages must also say plainly which AI tools exist and which are planned: the current tab runs without tools.

## 10. Left for go-live (G0)

Persistence after power-off on a real disk, proof of the same account before unlocking old history, the lifetime of the CLI profile, retention settings, encryption at rest, and packaging.

## 11. Left to the builder

Names of D-Bus requests, how QML files are split beyond §7, test fixtures, and animation details within the existing reduced-motion rule.
