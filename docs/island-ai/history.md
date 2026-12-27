# Conversation history

[Island AI](README.md).

![The history list, search, rename, pin, choosing several conversations and making a zip](../media/demo-island-ai-history.webp)

| Light | Dark |
| --- | --- |
| ![The history list in the light theme](../media/island-ai-history-light.png) | ![The history list in the dark theme](../media/island-ai-history-dark.png) |

The clip and pictures show invented conversations with a scripted stand-in for the service.

Conversations are stored on the machine that runs the tab, so they are there after Plasma restarts and after you log in again. Reading them does not start `agy`. **In the trial VM the conversations are lost when the [VM closes](README.md#limits-of-the-trial), which it also does by itself.**

## Open and search

1. Press **Lịch sử** (history) in the header.
2. The list is grouped: **Đã ghim** (pinned), **Hôm nay** (today), **Hôm qua** (yesterday), **7 ngày trước**, **30 ngày trước** (last 7 and 30 days), then by month, **Tháng MM/YYYY**.
3. Type in **Tìm theo tiêu đề…** (search titles). Accents and capitals do not matter. The text of the messages is not searched.
4. Open a conversation. **Quay lại** (back) leaves the list.

The list loads 50 rows at a time. A title is the first line of the first message, up to 80 characters, or the first file name.

## Go on with a conversation

Open it and type. The message goes to the same CLI session, so Gemini knows what came before. This is so also after `agy` was let go or the computer was restarted, but that case was tried with a stand-in only. A conversation stays readable but cannot be continued in these cases:

| Message | Meaning |
| --- | --- |
| Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này. | The session is over. For example, you [disconnected](privacy.md#disconnecting) since, or removed Island AI with `scripts/setup-island-ai.sh --remove` and set it up again. In the trial VM it also belonged to an earlier start of the service. |
| Không tiếp tục được phiên này. Tin nhắn chưa được gửi và vẫn còn ở dưới. | The CLI could not resume it. Your message was not sent and is still in the box. |
| Cuộc trò chuyện này bị hỏng một phần. Bạn vẫn đọc được phần còn lại. | Part of the file is damaged. |
| Đã dùng hết 5/5 lượt. Bạn vẫn đọc được lịch sử. | Trial VM only: all messages of this session are used. |

While one conversation is answering, another shows **Gemini đang trả lời ở cuộc khác** with **Quay lại** (go to it) and **Dừng** (stop).

**Đã sửa** (edited) under a message means you sent a [correction](composer.md#edit-a-sent-message) later in the same conversation. The original and its answer stay in the history and in Gemini's context. On the desktop, **Xem bản cũ** shows the original pair and **Thu gọn** folds it again. Reopening the conversation folds old versions and keeps their marks. Archived and read-only conversations have no pencil.

## Manage one conversation

Each row has a menu:

| Item | What it does |
| --- | --- |
| **Ghim** / **Bỏ ghim** | Pin or unpin. |
| **Đổi tên** | Rename, 1 to 80 characters. `Enter` saves (**Lưu tên**), `Esc` cancels. |
| **Lưu trữ** / **Bỏ lưu trữ** | Archive or bring back. After archiving, **Hoàn tác** (undo) or `Ctrl+Z` is offered for 6 seconds. |
| **Tải xuống…** | Download as one Markdown file. |
| **Xóa…** | Delete, after **Xóa cuộc này khỏi Island?** |

Deleting also removes `agy`'s own copy of the conversation, once `agy` is no longer loaded. That has been tried with made-up files only. If something is left, the tab says **Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ.** See [Privacy](privacy.md#the-clis-own-copy).

A conversation that is still answering cannot be archived or deleted. Stop the answer first. Nothing can be deleted while a download is running. In the archive a row cannot be pinned, and the menu at the top is not available.

## Manage several

The menu at the top (**Tùy chọn lịch sử**) has:

* **Chọn nhiều…** (choose several), then **Chọn tất cả** (all) or single rows, then **Tải .zip**, **Lưu trữ** or **Xóa**, at most 1,000 at a time. Archiving several has no **Hoàn tác**; bring them back from **Đã lưu trữ**. **Xóa** asks first, with **Không thể hoàn tác.** (cannot be undone) under the question if the window is high enough.
* **Đã lưu trữ (N)**: the archived conversations.
* **Tải tất cả (.zip)…**: download everything.
* **Xóa toàn bộ lịch sử…**: delete everything, pinned and archived included. `agy`'s own copies on this computer go too; data at Google may remain. It cannot be undone. It is disabled while an answer or a download is running.

## Download

The KDE save dialog opens, first in Downloads and then in the last folder used. One conversation becomes a `.md` file, several become `island-ai-YYYY-MM-DD.zip`. The file holds the title, model, date, your messages and Gemini's. Attached files are not included, only their names (**Không gồm tệp đính kèm.**).

In both kinds of download, `*Đã sửa.*` appears under the original text. The correction comes later, in the order you sent it.

While a zip is made, the tab shows **Đang tạo tệp zip…** with a count and **Hủy** (cancel). Then **Đã lưu** (saved) and **Mở thư mục** (open folder). One download runs at a time. If it fails: **Không lưu được tệp. Kiểm tra dung lượng hoặc chọn thư mục khác.** with **Thử lại** (try again).

The **Đã lưu** strip closes itself after 6 seconds. The time stands still while the pointer is on the strip, while its button has the focus from the keyboard, and while the strip cannot be seen. A failed download stays.

If a conversation in the download is damaged in part, messages may be missing from its file. The file says so under the date: `> Cuộc trò chuyện này bị hỏng một phần nên có thể thiếu tin nhắn.` The strip says **Cuộc này bị hỏng một phần, có thể thiếu tin nhắn.**, or for a zip how many, for example **2 cuộc bị hỏng một phần, có thể thiếu tin nhắn.** A strip with this warning does not close itself.

## Keyboard

| Key | In the list |
| --- | --- |
| `↑` `↓` | Previous and next row |
| `Page Up`, `Page Down`, `Home`, `End` | Jump |
| `Enter` | Open |
| `→`, `←` | To the row's menu button and back |
| `Menu` | Open the row menu |
| `Ctrl+Z` | Undo archiving while the offer is shown |
| `Esc` | One step back: close a menu or question, stop choosing, clear the search, leave the archive, close the history |

## Limits and errors

* At most 50 MiB per profile. Nothing is removed by itself. When it is full, a message is not sent: **Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.**
* A message is written to disk before it is sent. If that fails, it is not sent: **Không lưu được lịch sử. Tin nhắn chưa được gửi.**
* An answer that could not be written says **Câu trả lời này chưa được lưu vào lịch sử.** It is kept only until you disconnect or sign out, or the helper ends, and at most 32 such answers are kept. Copy it if you need it.
* If the list cannot be read: **Không đọc được lịch sử trên máy.** with **Thử lại**.

The files are not encrypted. See [Privacy](privacy.md).
