# Composer

[Island AI](README.md).

![The + menu, attached files, the consent question, searching with @ and stopping an answer](../media/demo-island-ai-composer.webp)

The clip uses a scripted stand-in for the service. Files and answers are invented.

## Write and send

To undo the last change to your draft, press `↑` on the first line. To redo it, press `↓` on the last line. Both work anywhere in a single line. Wrapped lines count, so you can still move between lines with the arrow keys. The `@` menu and the input method take priority. These shortcuts only affect the text in the box.

1. Type in the box **Nhập câu hỏi…** (type a question). In a conversation it reads **Nhập câu hỏi tiếp theo…** (next question).
2. Press `Enter` (also on the number pad) or **Gửi** (send). `Shift+Enter` starts a new line. If you are composing a Vietnamese word, Island finishes the word and sends on the same press. If the input method takes that key itself and the text stays in the box, press `Enter` again.

A box that reads **Chỉ đọc** means you cannot write here now: the [conversation is read-only](history.md#go-on-with-a-conversation), the session was interrupted or has stopped, or, in the [trial VM](README.md#limits-of-the-trial), the messages are used up.

While Gemini answers, you can write or edit. After a message reaches `agy` and before the first words come back, the answer header shows **Đang suy luận…** (thinking) and changes in place to **Đang trả lời…** (answering) when words arrive. No model thoughts are shown. It stays shown if you close and reopen the Island during the wait, and clears after Stop or an error.

Pressing `Enter` (also on the number pad) or **Gửi** while Gemini answers queues the message below the answer and clears the box at once. With an empty box the round button is **Dừng trả lời** (stop answering); with text or files in the box it becomes **Gửi**, and **Dừng trả lời** moves into the microphone's place beside it. If you stop the answer, the text received so far stays, followed by **Đã dừng.** (stopped). Closing the tab lets the answer and waiting queue [go on](README.md#how-it-behaves).

The text and files you have not sent stay with their conversation when you move to another one. They are not saved to disk.

## Thinking and message queue

Messages queued during an answer appear below it with **Đang chờ gửi** (waiting to send) and **Hủy** (cancel). When the answer ends normally, the helper sends the next queued message in order, one at a time, also while the Island is closed.

* **Limit:** at most 5 messages wait in the queue. A sixth keeps its text in the box and says **Hàng đợi đã đủ 5 tin.**
* **Files:** attached files wait with their message. The [consent and secret checks](#the-first-files-consent) are asked before the message enters the queue.
* **Cancel:** pressing **Hủy** removes a waiting message before it starts and returns its text and files to the box: its text goes before the current draft (separated by a blank line), and its files follow any files already attached. If there is no room for all of its files, the message stays in the queue.
* **Stop and interruptions:** only a normal end advances the queue automatically. After **Dừng trả lời**, an error, a cut or refused answer, a limit, a lock, or switching to another conversation when the answer ends, waiting messages stay held as **Chưa gửi** (not sent) and nothing goes out by itself. The first waiting message shows **Gửi** and **Hủy**; the others keep **Hủy**. Pressing **Gửi** sends the first message, and the rest follow again after normal ends. Sending a new message from the box while the queue is held sends that new message at once and leaves the held ones held.
* **Lifetime:** the queue lives in the helper's memory, not on disk, and does not outlive the helper. Active (non-held) queued messages keep `agy` from idle release; held ones do not. If the helper stops or restarts, texts it no longer knows return to their conversation's composer. Signing out or deleting the conversation drops the queued messages and removes their waiting files.

## Edit a sent message

1. Point at any message you wrote. Press the pencil **Sửa tin** (edit message) on its left. You can also reach it with `Tab` and press `Enter`.
2. The strip **Đang sửa tin đã gửi** (editing a sent message) appears above the box. The old text is in the box, with the cursor at the end. If the message had files, the strip reads **Đang sửa tin đã gửi · tệp cũ không gửi kèm**. The history keeps only their names. Attach any files you want to send again.
3. Change the text and press **Gửi lại** (resend) or `Enter`. Use `Shift+Enter` for a new line. If Gemini is answering, Island requests a stop and waits for the current turn to finish before sending the correction once. If you change the draft, cancel the edit or leave the chat during that wait, Island cancels the automatic resend. Check any waiting messages before resending.

**Dừng** (stop) above the desktop composer stops the answer and keeps your edit open. **Hủy sửa** (cancel edit) discards the correction and lets the answer continue. You can also press `Escape` to cancel the edit. If a menu or the `@` list is open, the first `Escape` closes it.

The draft and files you had waiting come back after you send or cancel. If you cancel, files you added while editing stay with the draft too. Moving to another conversation while editing cancels the edit: the waiting draft comes back and the unfinished correction is dropped. A voice clip without text has no pencil. Neither do messages in archived or [read-only conversations](history.md#go-on-with-a-conversation).

**Gemini remembers the old message and its answer.** Your correction appears at the end of the same conversation. The desktop folds the original pair when the correction is accepted. Choose **Xem bản cũ** (show previous version) to read it and **Thu gọn** (collapse) to fold it again. Island sends only the correction. If it matters which words you meant to correct, say so in the message.

**Đã sửa** (edited) appears under the old message once the helper has passed the correction to `agy`. It stays even if the answer is cut off. If the helper refuses the correction, the old message gets no mark and you can still change the text in the box.

## Sent once

**Chưa xác nhận** (unconfirmed) under a message means the tab cannot yet tell whether it was sent. Check the conversation when the helper is back before sending the same text again.

A message is sent once. Island never sends it again by itself: not after a failure, not when the quota is used up, not after a restart. A message that could not be sent stays in the box, and you send it again yourself. If an answer is cut off, your message stays in the conversation and is not sent again.

If `agy` ends between two answers, your next message starts it again. If `agy` ends before it has got your message, Island starts it again and hands the message over, at most once. If that does not work either, the tab says so, and the next try is yours.

If `agy` may have got the message when it ended, Island does not hand it over again. The message stays in the conversation, and the answer is marked as cut off.

## Limits of one message

* A question is at most 4,096 bytes. Put longer text in a file and attach it.
* An answer has no time limit while something arrives. After 3 minutes without any sign from `agy` it counts as cut off, and what came is kept. Time the computer sleeps does not count.
* An answer is at most 512 KiB. Then it stops with **Câu trả lời quá dài nên đã dừng.** (too long), and **Tiếp tục** (continue) asks for the rest. It sends the word `Tiếp tục` as a message of yours. The button is not offered while text or files wait to be sent.
* The switched-on tab does not count your messages. The [trial VM](README.md#limits-of-the-trial) allows five.

## Attach files

* **+** (**Thêm tệp**, add files) → **Thêm tệp…** opens the KDE file dialog.
* Or drag files onto the tab. It shows **Thả tệp để đính kèm** (drop to attach).
* Or paste a picture with `Ctrl+V`. Text is pasted as text. The clipboard is read only when you paste.

Each file becomes a card with its name, kind and size. **Gỡ** (remove) takes it away. With the keyboard, `Enter`, `Space` or `↓` opens the **+** menu, the arrows move in it, `Enter` chooses and `Esc` closes.

| Kind | Accepted | Limit | What is sent |
| --- | --- | --- | --- |
| Picture | PNG, JPEG | 25 MiB and 50 million pixels as a file (half the pixels for 16-bit PNG) | Encoded again without metadata, at most 8 million pixels and 5 MiB |
| PDF | PDF | 10 MiB | The file as it is, metadata included |
| Text | UTF-8 text | 256 KiB | The file as it is |
| Voice clip | from the recorder only | 2 minutes | See [Models and voice](models-voice.md) |

One message holds at most 5 items. All unsent files together, also those waiting in other conversations, may take 20 MiB. A file over a limit is refused. It is never cut short. Archives, GIF, WebP, audio and video files are not accepted.

## The first files: consent

Before the first message with a file or clip, the tab asks **Gửi tệp tới Google?** (send files to Google?). Choose **Đồng ý và gửi** (agree and send) or **Hủy** (cancel). The answer is remembered.

If a text file looks as if it holds a key or password, the card says **Có thể có mật khẩu**. The tab asks **Vẫn gửi …?** (send anyway?) each time such a file is in a message. The **Vẫn gửi** button is red: what is sent cannot be taken back. To fix it, edit the file, remove the card and attach it again.

The check looks for private keys, some common key formats and lines such as `password=`. It can miss secrets. Pictures, PDF files and clips are not checked.

## Find a file with `@`

1. Add a folder: **+** → **Thư mục cho @…** (folders for @) → **Thêm thư mục…**. You can also choose one when `@` asks for the first folder (**Chọn thư mục…**).
2. Type `@` and part of a name. Vietnamese accents and capitals do not matter.
3. Move with `↑` `↓`, pick with `Enter` or `Tab`, close with `Esc`. The file is attached to the message.

* At most 8 folders. The whole file system, your home folder and the folders above it are refused.
* The list shows at most 20 names. Folders are read to a depth of 12, up to 50,000 entries in all and for at most 5 seconds. **Mới tìm trong một phần thư mục** means only part of a folder was searched.
* Only known picture, PDF, text and code files are listed, and names such as `Makefile` or `README`.
* Hidden files and folders, `node_modules`, links, `.env*`, `id_*`, `*.pem`, `*.key` and `*.kdbx` are never listed.

## When something goes wrong

| Message | Meaning |
| --- | --- |
| Không hỗ trợ … | The kind of file is not supported. |
| … vượt quá giới hạn 256 KB. / 10 MB. | A text file or PDF is too large. |
| … quá lớn để xử lý. | A picture is too large to process. |
| Nếu thêm …, tổng dung lượng của lượt này sẽ vượt quá 20 MB. | Over the 20 MiB for all unsent files. |
| Không thể thêm … vì mỗi lượt chỉ được đính kèm tối đa 5 mục. | Already 5 items. |
| Không đọc được … | The file could not be read. |
| Không có ảnh trong bộ nhớ tạm. | No picture in the clipboard. |
| Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi. | The items changed. Check them and send again. |
| Không thể thêm thư mục này. Hãy chọn một thư mục nhỏ hơn bên trong. | Choose a smaller folder inside. |
| Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại. | The message is empty or too long. |
| Hàng đợi đã đủ 5 tin. | Already 5 messages waiting in the queue; the new text stays in the box. |
| Chờ Gemini trả lời xong để gửi bản sửa. | Island could not stop and resend safely. Keep the draft and try again when the current turn ends. |
| Câu trả lời bị ngắt. Tin nhắn không tự gửi lại. | The answer was cut off. The message is not sent again. In the trial VM it reads **Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại.** (it also counts). |
| Chưa mở được Gemini. Tin nhắn chưa được gửi và vẫn còn ở dưới. | `agy` could not be started. The message is still in the box. |
| Phiên Gemini đã dừng. Gửi lại để tiếp tục. | `agy` stopped before it could take the message. Send it again. |

When the session itself is interrupted, **Bắt đầu cuộc mới** (start a new conversation) goes on. A file dialog does not lock the Island: the Island steps behind it until it has the keyboard again.
