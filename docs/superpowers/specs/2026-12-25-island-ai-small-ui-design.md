# Island AI: eight small interface changes

Status: written for approval by the owner. Choices 1 to 6 were made by the owner on 25 December 2026, one question at a time. Choices 7 and 8 were announced to the owner as the builder's calls.

It changes [the UI v2 and history design](2026-12-23-island-ai-ui-v2-history-design.md) only where a line below says so. Everything still runs in the trial VM only.

## Why

The tab is finished, but in a few places it says too little about what cannot be undone, or hides the one useful button. These are fixed before the tab goes to the real desktop, where the conversations will be real ones.

## The changes

| No. | Where | Today | After |
|---|---|---|---|
| 1 | Question before sending a file that may hold a key or password | "Vẫn gửi" is blue, like an ordinary step | Red, like "Đăng xuất". Words, place and keys stay |
| 2 | Notice "Chưa khóa được lịch sử nên chưa đăng xuất xong…" | No button; "Đăng xuất" is in the gear menu | A red "Đăng xuất" under the notice. It opens the same question as the menu |
| 3 | Question before deleting several conversations | "Xóa 5 cuộc trò chuyện khỏi Island?" | A second, smaller line: "Không thể hoàn tác." Deleting one stays as it is |
| 4 | Strip "Đã lưu …" after a download | Stays until "Mở thư mục", the next action or leaving the page | Closes itself after 6 seconds |
| 5 | Download of a conversation damaged in part | Nothing says that messages may be missing | The strip and the head of the file say it |
| 6 | Escape while recording | Discards the clip | Stops and keeps the clip, like "Xong". "Hủy" still discards |
| 7 | Page without a connection | The text says "nhấn Thử lại", the button is in the gear menu | "Thử lại" is also on the page, under the text |
| 8 | Notices of a full history | "50 MiB" | "50 MB" |

## Rules

**2.** The button is there only for this notice and only while it is the last one. The menu entry stays.

**3.** The bar grows by one small line while it asks and shrinks back afterwards. In a window too low for both, the second line goes first; the question and its buttons are never cut.

**4.** The time stands still while the pointer is on the strip or a button in it was reached by key, as for "Hoàn tác". It runs only while the strip can be seen. A failed download, a running one and a strip with the warning of change 5 never close themselves.

**5.**
- "Damaged" means what the list and the open conversation already call damaged: a whole line that cannot be read, is too long or is out of order. A last line cut off by a crash is not damage.
- Head of the file, under the date: `> Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn.`
- Strip, one conversation: `Cuộc này bị hỏng một phần, có thể thiếu tin nhắn.`
- Strip, zip: `2 cuộc bị hỏng một phần, có thể thiếu tin nhắn.`, with the number found while writing.
- The line comes in addition to "Không gồm tệp đính kèm." and wraps instead of being cut. A screen reader hears it with the rest.
- The broker adds the number of damaged conversations to the state of the export. The names of the conversations are not sent.

**6.** If the microphone is not open yet, Escape still drops the start, as today. Nothing is sent before "Gửi"; the card of the clip can be removed.

**7.** It does what the menu entry does and is off while a try is running. In a low window the text goes before the button.

**8.** Only the words change; the limit stays 52,428,800 bytes. Measurements in the documents keep MiB.

## Approaches

| | For | Against |
|---|---|---|
| **One round for all eight (chosen)** | One full test run and one set of pictures; most of them touch the same three files | A mistake in one holds up the others |
| One round for each | Each can go to `main` alone | Eight full runs of the suite for changes of a few lines |

For change 5, marking only the file or only the strip was weighed. The owner chose both: the strip is seen at once, the file still says it when it is opened later or passed on.

## Not included

A button that closes the "Đã lưu" strip, a setting for the place or size of the history, repairing damaged conversations, and everything that belongs to the real desktop.

## Proof

- Each change begins with a test that fails for the right reason. Every text is checked at 366×350 and 600×472, in Basic, Fusion and the KDE style, at 100, 150 and 200 %.
- Change 5 is also tested in Go: one damaged conversation, a zip of damaged and whole ones, a cut last line, a file with nothing readable.
- Benchmarks: a zip of 50 MiB stays within 5 seconds and 8 MiB of extra memory; "Đã lưu" is gone 6 seconds after it appears, within half a second; the memory run of 40 cycles stays within its limit of 128 KiB per cycle.
- Real pictures of changes 1, 2, 3, 5 and 7, light and dark, go to the owner before a push.
- `docs/island-ai/`, the table of texts in the earlier design, and both READMEs where they describe one of these are updated in the same round.
