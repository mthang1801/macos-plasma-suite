# Island AI

Island AI is a chat tab in Dynamic Island. You talk to Gemini through the Antigravity CLI.

**It runs only in a disposable virtual machine for now.** The suite installer adds neither the tab nor an AI service. The installed Dynamic Island has five tabs. The interface text is Vietnamese.

![A question, a streamed answer, an attached file, the model menu, the history list and going on with an earlier conversation](../media/demo-island-ai.webp)

The clips and pictures on these pages show the real tab (the project's QML in a private Plasma session) with a scripted stand-in for the service. The conversations and answers are invented. No account and no network are used.

## Features

| Feature | Page |
| --- | --- |
| Attach pictures, PDF and text files, paste or drop them, find files with `@`, stop an answer | [Composer](composer.md) |
| Saved conversations: search, rename, pin, archive, delete, download as Markdown or zip | [History](history.md) |
| Choose the Gemini model and effort, record voice clips | [Models and voice](models-voice.md) |
| What is sent to Google, what is stored, deletion, the sandbox | [Privacy](privacy.md) |
| What the agent can do today, and what is planned | [Tools](tools.md) |

## Reading an answer

The answer appears as it arrives. Your messages and Gemini's are kept apart. While it arrives it is plain text; headings, lists, tables, code and diffs are formatted when it is complete.

| On screen | What it does |
| --- | --- |
| **Sao chép** on a code or diff box | Copies the box. It then reads **Đã sao chép** (copied). |
| **Sao chép** under an answer | Copies the whole answer as Markdown. |
| **Hữu ích** / **Chưa hữu ích** (helpful / not helpful) | Rates an answer. The rating stays in Island and is not sent to Google. |
| **Tin mới** (new text) | Shown when you have scrolled up while an answer arrives. Takes you to the end. |
| Time under an answer | When it ended and how long it took, for example `14:32 · 8 giây` (8 seconds). For an earlier day it shows the date instead of the time. |

With the keyboard focus in the conversation, `↑` `↓`, `Page Up`, `Page Down`, `Home`, `End`, `Space` and `Shift+Space` scroll it. `Tab` and `Shift+Tab` move within the answers.

The header has **Lịch sử** (history), **Cuộc mới** (new chat) and a gear, **Cài đặt** (settings). The gear is hidden in a very narrow tab. Its menu shows the number of messages used and the state, and has **Đăng xuất** (sign out), or **Thử lại** (try again) while the service is not reachable. An empty page then has **Thử lại** too, under its text.

| State | Meaning |
| --- | --- |
| Mở Konsole | Not started. Open the terminal in the VM. |
| Đăng nhập | Sign-in is in progress. |
| Đang mở | Connecting. |
| Chọn mô hình | Choose a model first. |
| Sẵn sàng | Ready. |
| Đang trả lời | Answering. |
| Bị ngắt | Interrupted. Start a new conversation to go on. |
| Đã dừng | The session stopped: **Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp.** Closing and reopening the trial discards the VM and its conversations. |
| Đủ lượt | All messages of this session are used. |
| Đã kết thúc | The session has ended. |

## Limits of the trial

* One session allows five messages. A message counts when it is sent, also if it fails. Nothing is sent again by itself.
* A question is at most 4,096 bytes. An answer is at most 32 KiB and has 65 seconds. Beyond that it is interrupted.
* The Gemini session ends after 40 minutes. The saved conversations can still be read until you sign out, close the Konsole window or the VM closes.
* The VM closes by itself about two hours after it is started, or earlier if the host runs low on memory. Everything in it is lost then, downloads included.
* Island asks the CLI to use no paid credits. It cannot check that your account follows this, so turn off paid credits in the account first.
* Sign-in uses the official CLI in a terminal (Konsole) and Firefox inside the VM.

## Size and themes

The colors follow the light or dark Plasma theme.

| Light | Dark |
| --- | --- |
| ![A conversation in the light theme](../media/island-ai-light.png) | ![The same conversation in the dark theme](../media/island-ai-dark.png) |

Drag the left, right or bottom edge, or a bottom corner, to resize the tab. The content reflows and the composer stays at the bottom. The other tabs keep their size.

![The tab at 600 by 800](../media/island-ai-600x800.png)

* The smallest size is the tab's natural size. The largest is 600 × 800 logical pixels, or the free screen area if that is smaller.
* Dynamic Island on a panel grows evenly on both sides and keeps the size until Plasma restarts. An ordinary Plasma popup keeps the size Plasma saved.

## What is not there yet

* It is not in the installer and has not been used on a real desktop. The release criteria in the [design](../specs/2026-12-16-island-ai.html) (Vietnamese) are not met.
* The agent has no tools. **Ask Review / Auto** can be opened and changes nothing yet. See [Tools](tools.md).
* The interface has no English text.
* A real microphone has not been tried.
* Reopening a conversation after the CLI restarts was tried with the scripted agent only.
* Dragging files in, Vietnamese input methods, pasting a picture and screen readers were tested offscreen or by the test harness only.

Tried with real accounts in the VM: text, a picture, a note, a PDF, two synthetic voice clips, a model change, stop, and on 25 December 2026 going back to an earlier conversation. Gemini still knew the earlier message, also after a model change.

## More

* [Approved drawing of the look](../specs/assets/2026-12-23-island-ai-v2.html)
* [Design](../superpowers/specs/2026-12-23-island-ai-ui-v2-history-design.md) and [plan](../superpowers/plans/2026-12-23-island-ai-ui-v2-history.md) of the new look and history
* [Design and release criteria](../specs/2026-12-16-island-ai.html), in Vietnamese
* [Test record and measurements](../../island-ai/README.md), including [how to run the trial VM](../../island-ai/README.md#p05m)
