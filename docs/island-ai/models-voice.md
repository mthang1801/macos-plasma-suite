# Models and voice

[Island AI](README.md).

![The model and effort menu, then a voice clip being recorded, played and removed](../media/demo-island-ai-models-voice.webp)

The clip uses a scripted stand-in for the service and invented content.

## Choose a model

1. Press the model name in the composer. If `agy` has not been asked yet, this loads it and fetches the list.
2. Choose under **Mô hình** (model) and **Mức suy luận** (effort).
3. The change applies from the next message. The conversation goes on.

**Đặt lại mặc định** (reset to default) asks for `gemini-4-hydrogen` with medium effort. The list comes from the CLI and your account, so names differ.

With the keyboard, `Enter`, `Space` or `Alt+↓` opens the menu, the arrows move, `Tab` changes between the parts, `Enter` or `Space` chooses and `Esc` closes. The choice is remembered.

| Message | Meaning |
| --- | --- |
| Chờ Gemini trả lời xong để đổi mô hình. | Wait for the answer to end. |
| Đang kết nối, chờ xong để đổi mô hình. | Wait until connected. |
| Đã đủ 5 lượt, không thể đổi mô hình. | Trial VM only: no messages are left. |
| Cần chọn lại mô hình. | Choose a model again, for example when the saved one is not offered. |
| Không đổi được sang …. Hãy chọn lại mô hình. | The change failed. Choose again. |
| Không đổi được mô hình. Bắt đầu cuộc mới để tiếp tục. | Start a new conversation. |

## Record a voice clip

A clip is a file that goes with your message. It is not a live voice conversation.

1. Press the microphone (**Ghi âm**, record). The tab shows **Đang ghi** (recording), the time and level bars.
2. **Xong** (done) or `Esc` keeps the clip. **Hủy** (cancel) discards it. If the microphone is not open yet, `Esc` drops the start and nothing is recorded.
3. On the card, **Nghe lại** (listen) plays it, **Dừng nghe** stops playing, **Gỡ** removes it.
4. Send it like any file. The first time, the tab asks for [consent](composer.md#the-first-files-consent).

A clip sent on its own has no pencil. If you sent text with the clip, you can [edit the text](composer.md#edit-a-sent-message). The clip does not go along with the correction.

The microphone button appears only when the PipeWire tools exist and a microphone is found. The check does not open the microphone. It goes away if `agy` turns out not to take audio; a clip then gets **Gemini này không nhận ghi âm.**

## Limits

* A clip is 16 kHz mono WAV, at most 2 minutes and at least half a second. A shorter one is not added: **Đoạn ghi quá ngắn, chưa được thêm.**
* A clip is one of the 5 items and counts toward the [20 MiB of unsent files](composer.md#attach-files). Recording needs room for a full two-minute clip.
* A silent clip is marked **Không nghe thấy tiếng** (no sound heard).
* Recording also ends when you leave the tab, open the history, lock the screen or unplug the microphone, and when the panel stops responding. None starts while the screen is locked.
* Playing a clip goes on when you leave the tab.
* Without a microphone: **Không thể ghi âm vì không tìm thấy micro.**

Gemini was tried with two clips of a synthetic voice. **A real microphone and Bluetooth headsets have not been tried.**
