# Island AI: a sign of thinking, and messages that wait their turn

Status: asked for by the owner on 2026-12-26 after the live test of `1d3f4c9`. The texts and rules marked (call) are the orchestrator's and may be corrected by the owner.

## Why
1. After a message has gone out nothing shows that Gemini has it and is working. "Đang gửi…" goes when the CLI has the message, "Đang trả lời…" comes with the first words. In the live test 3 to 17 seconds passed between taking a message and the end of its answer, most of it with nothing on the page.
2. While message A is being answered, message B cannot be sent; the owner has to wait and press again.

## 1. The sign of thinking
From the moment the CLI has the message until the first words of the answer, the header of the coming answer stands under the message with the status "Đang suy luận…"; it becomes "Đang trả lời…" in the same place when words come.

    [ Hà Nội ở đâu? ]          Đang gửi…           not yet with the CLI (as now)
    ✦ Gemini  Đang suy luận…                       the CLI has it, no words yet (new)
    ✦ Gemini  Đang trả lời…    Hà Nội nằm ở …      words come (as now)

It also shows after the Island was closed and opened again during the wait. It is never shown for another conversation, after Stop, or after an error. It says only what is known: the CLI has the message and has not answered. No thoughts of the model are shown, no new animation.

## 2. The queue
Enter or Send while an answer runs puts the message in the queue; the composer is empty at once. When the answer has ended normally, the helper sends the next one by itself, in order, one at a time, also while the Island is closed.

    ✦ Gemini  Đang trả lời…    …
                               [ Prompt B ]   Đang chờ gửi · Hủy
                               [ Prompt C ]   Đang chờ gửi · Hủy

- **Hủy** takes that message out; its text and files return to the composer, before what is typed there (the present rule for text that is given back). (call)
- **Only a normal end goes on (call).** After Stop, an error, a cut or refused answer, a limit, a lock, or when another conversation is on the page as the answer ends, nothing is sent by itself. The messages stay as "Chưa gửi", the first with "Gửi" and "Hủy", the others with "Hủy". "Gửi" sends the first; the rest follow again after normal ends.
- **A new message while the queue is held** goes out at once; the held ones stay held. One press is at most one message. (call)
- **At most 5 messages wait (call).** One more keeps its text in the composer and says "Hàng đợi đã đủ 5 tin."
- **Files** wait with their message. The questions about sharing and secrets are asked before a message enters the queue.
- **Stop stays in reach.** With an empty composer the round button is Stop, as now. With text or files it is Send, and Stop stands in the place of the microphone, which cannot be used during an answer anyway. (call)
- **Correcting a sent message** during an answer still waits, as decided before. Enter then says "Chờ Gemini trả lời xong để gửi bản sửa." instead of doing nothing. (call)
- **Nothing typed is lost.** The queue is in the memory of the helper, not on disk; the tab keeps the texts too. If the helper ended, texts it no longer knows return to the composer of their conversation. Signing out and deleting the conversation drop them.

## Approaches
1. **Queue in the helper (chosen).** It goes on with the Island closed, and there is one place that knows when an answer has ended.
2. Queue in the tab. Less code in Go, but the tab does not poll while the Island is closed, so B would wait until the owner opens it.
3. Hand B to the CLI at once. ACP has one prompt per session at a time; what the CLI does with a second is not promised.

## Not part of this
The state of the closed (compact) Island, reordering or editing waiting messages, a queue over several conversations, a queue that outlives the helper.

## Done when
Every rule above has a test that was seen failing first; the real input method trials pass with a message queued during an answer; closing the Island during A still sends B once; no "Binding loop". Benchmark: a poll while 5 long messages wait costs no more than 5 % over one with none.
