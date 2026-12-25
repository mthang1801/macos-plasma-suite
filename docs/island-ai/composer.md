# Composer

[Island AI](README.md) · VM trial only.

![The + menu, attached files, the consent question, searching with @ and stopping an answer](../media/demo-island-ai-composer.webp)

The clip uses a scripted stand-in for the service. Files and answers are invented.

## Write and send

1. Type in the box **Nhập câu hỏi…** (type a question). In a conversation it reads **Nhập câu hỏi tiếp theo…** (next question).
2. Press `Enter` or the send button (**Gửi**). `Shift+Enter` starts a new line. With a Vietnamese input method, the message is sent after the word is composed.

A box that reads **Chỉ đọc** means you cannot write here now: the [conversation is read-only](history.md#go-on-with-a-conversation), the messages are used up, or the session was interrupted or has stopped.

While an answer arrives, the send button stops it (**Dừng trả lời**). The text received so far stays, followed by **Đã dừng.** (stopped).

The text and files you have not sent stay with their conversation when you move to another one. They are not saved to disk.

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
| Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại. | The answer was interrupted. The message counts and is not sent again. |

After an interruption, **Cuộc mới** or **Bắt đầu cuộc mới** (start a new conversation) connects again. A file dialog does not lock the Island: the Island steps behind it until it has the keyboard again.
