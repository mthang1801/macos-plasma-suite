# Island AI: editing a message already sent

Status: approved by the owner, 2026-12-26 ("Duyệt, bắt đầu"). Drawing: `docs/specs/assets/2026-12-26-edit-message.html`.

## Why
On the first day of real use the owner sent a message with a mistake and found no way to correct it.

## What it does
- A pencil ("Sửa tin") stands left of a sent message while the pointer is on that message or the keyboard focus is on the pencil. Every message with text has it, not only the last one.
- Pressing it puts the old text into the composer, cursor at the end, with a strip above: "Đang sửa tin đã gửi" and "Hủy". Escape does what "Hủy" does.
- Text and files that were waiting in the composer are put aside and come back after sending or "Hủy". A file attached while editing is not thrown away by "Hủy": it stays, after the ones that come back.
- Sending makes a new message at the end of the same conversation. It counts as one turn like any other. Enter sends, Shift+Enter makes a line break.
- Once the helper has taken the new message, the old one carries "Đã sửa". It and its answer stay where they are and readable. A refused message leaves no mark, and the text stays in the composer. "Taken" means what it means for any message: written to the run of the CLI. If the CLI dies after that, the new message stands on the page as interrupted and the old one keeps its mark.

## What it does not do
- Gemini does not forget the old message. agy 1.6.4 announces `fork` over ACP without a cursor, and its documents name no way over ACP to go back before a chosen message.
- Nothing is added to what the owner wrote: Gemini is not told that it is a correction.
- Files of the old message are not sent again: history keeps only their names. If it had files, the strip says "Đang sửa tin đã gửi · tệp cũ không gửi kèm".
- No pencil: a voice clip without text, a conversation that is read-only or archived.

## Approaches
1. **New message in the same conversation (chosen by the owner, 2026-12-26).** Cheap and predictable; the old message stays in Gemini's memory.
2. New session with the earlier conversation sent again as text. Gemini forgets the mistake, but it uses more quota and may lose what pictures and files gave it. Not chosen.

## How
- `internal/history`: the record of a user message may carry `edits`, the number of the message it replaces; `Message.Edited` is derived when a conversation is read. Older files read as before; an older version ignores the field. An `edits` that names no user message of the conversation is ignored. An edit that was recorded but could not be sent gets the optional field `unsent` on the record that ends it; reading and exporting then leave the old message without a mark. After a crash between the two records the mark stays.
- `internal/broker`: the turn request carries `Edits` while editing (two screens may show the same conversation); it is checked against the named conversation (`InvalidTurn` otherwise) and written with the message, so that mark and message cannot part. Blocks of a sent message carry their message number, `Edited`, and whether there were files.
- Export: an edited message has "*Đã sửa.*" under its text.
- `ui`: pencil and mark in `AgentPanel.qml`; the edit state (which message, the draft put aside) in `AiDraft.js`, so that closing the tab or changing the conversation loses nothing. Leaving the conversation ends the edit as "Hủy" does.

## Left to the builder
While an answer is running the pencil works, but sending waits until the answer has ended or was stopped, as for any message.

## Done when
Tests seen failing first for: one turn per edit; refused edit; draft and files put aside and back; mark after a restart of the helper; old history files; export; keyboard and screen reader names; both sizes, both colour schemes; no "Binding loop". Benchmark: opening a conversation of 1,000 messages is not measurably slower. Both READMEs at the next push.
