# Island AI

Island AI is a chat tab in Dynamic Island. You talk to Gemini through the Antigravity CLI, `agy`. It is chat only: Gemini gets [no tools](tools.md). The interface text is Vietnamese.

**The tab is optional, and so far it is meant for one computer: the project owner's own.** One command [switches it on](#switch-it-on-and-off). The suite installer alone gives you the Island with five tabs.

What has been tried, and where:

* The switched-on tab was tried **in a virtual machine only**, with a stand-in for `agy`.
* It has **not yet been used with the real `agy` on a real desktop**.
* It is **not supported for other people**. It has not been tried on any other computer, and [Google's terms](https://antigravity.google/terms/) for `agy` apply to each user.

![A question, a streamed answer, an attached file, the model menu, the history list and going on with an earlier conversation](../media/demo-island-ai.webp)

The clips and pictures on these pages show the real tab (the project's QML in a private Plasma session) with a scripted stand-in for the service. The conversations and answers are invented. No account and no network are used.

## Features

| Feature | Page |
| --- | --- |
| Correct a message you sent | [Edit a sent message](composer.md#edit-a-sent-message) |
| Attach pictures, PDF and text files, paste or drop them, find files with `@`, stop an answer | [Composer](composer.md) |
| Saved conversations: search, rename, pin, archive, delete, download as Markdown or zip | [History](history.md) |
| Choose the Gemini model and effort, record voice clips | [Models and voice](models-voice.md) |
| What is sent to Google, what is stored, deletion, the sandbox | [Privacy](privacy.md) |
| What the agent can do today, and what is planned | [Tools](tools.md) |

## Switch it on and off

### What you need

* KDE Plasma 6, with the Dynamic Island of this suite installed (`scripts/install.sh island`). Only x86_64 has been tried.
* `agy`, Google's Antigravity CLI, installed and signed in. You can also [sign in from the tab](#when-it-cannot-work). KWallet keeps the sign-in.
* These programs (Fedora package in brackets): `go` 1.27 or later (`golang`), `bwrap` (`bubblewrap`), `xdg-dbus-proxy`, `konsole`, `wl-paste` (`wl-clipboard`), `pw-record` (`pipewire-utils`), `kpackagetool6` (`kf6-kpackage`), `systemctl` and `busctl` (`systemd`), `flock` (`util-linux-core`).
* The Go modules, downloaded once: `go -C island-ai mod download`. The setup script downloads nothing.

The script installs none of these. It lists what is missing and stops. It does not check that you are signed in.

### Before the first time

The first setup also brings **the Island itself, with all its tabs,** to the version in your project folder. `--remove` takes only the AI tab out again: that Island stays, and no older one comes back. So:

1. If you may want your present Island back, first keep a copy of the folder `~/.local/share/plasma/plasmoids/com.macosglass.island`.
2. Run `scripts/install.sh island`, restart Plasma (`systemctl --user restart plasma-plasmashell`) and look at the five tabs.
3. Turn AI credit overages off in your `agy` and, if you use it, in the Antigravity app ([paid credits](privacy.md#what-goes-to-google-and-when)).
4. Then run the setup script.

### The command

**After a login or a restart of Plasma, wait until the panel is complete** before you start this script or `scripts/install.sh`. If the script replaces the Island while Plasma is still loading it, the Island is missing until the restart at the end of setup (a few seconds). With `--no-restart`, or if you answer No, it is missing until Plasma next restarts. This was seen in the VM.

Run it from the project folder, as yourself, not with `sudo`:

```bash
scripts/setup-island-ai.sh
```

It builds a small helper program, adds a service for your user, and puts the AI tab into your Island. Then it asks **Restart Plasma now?** Open the Island and choose **AI**.

Restarting Plasma takes a few seconds, and the panel is away during that time. In the test VM, after several restarts in a row, Plasma once hung for about 40 seconds while stopping, and came back by itself. The trace ends in KDE's clipboard library; nothing of this project is in it.

**It replaces your installed Island as a whole** with the one of this project. Changes you made in the Island's files are lost. Changed files of the AI tab are kept aside in `~/.local/share/macos-plasma-suite/island-ai-kept/`. If setup fails half way, it puts the old files back.

**If the power fails in the middle of a setup,** the Island can be missing from the panel at your next login. Run `scripts/setup-island-ai.sh` again, or `scripts/setup-island-ai.sh --remove`: either one puts it right. Both were seen to work in the VM.

After you update the project, run the same command again. An answer that is in progress ends then.

| Command | What it does |
| --- | --- |
| `scripts/setup-island-ai.sh` | Switch on, or update |
| `scripts/setup-island-ai.sh --status` | Show what is installed. Changes nothing. |
| `scripts/setup-island-ai.sh --remove` | Switch off: five tabs, no helper. **Your conversations stay.** |
| `scripts/setup-island-ai.sh --remove --delete-history` | Switch off and delete the conversations too. It asks first; the answer it assumes is no. |
| add `--no-restart` | Do not restart Plasma. The script prints the command instead. |
| add `--yes` | Answer every question with yes. **With `--delete-history` this deletes the conversations without asking.** |

`--remove` also deletes `agy`'s folder inside Island and Island's settings: the model, your consent and the `@` folders. It does **not** sign `agy` out. It also works from a text console. If you set Island AI up again afterwards, you can read your old conversations but not go on with them.

**Keep your project folder at the version you installed from.** The switch-off is a script in it. An older version of the project (an older branch) has no `--remove`, and its `scripts/install.sh island` replaces the Island with one without the AI tab and says nothing.

The suite scripts know about the tab:

* `scripts/install.sh island` (or `all`) installs the Island again and puts the AI tab back. It does not build the helper. If the helper and the tab are of different versions, you get five tabs and a message to run the setup script.
* `scripts/uninstall.sh island` (or `all`) removes Island AI as `--remove` does. Your conversations stay.

## How it behaves

* **Nothing starts at login.** A small helper starts when the AI tab needs it, and stays until you log out.
* **`agy` is loaded only when needed:** when you type, open the model list, send, start a recording or change the model or effort, when you press **Thử lại** after the tab said it cannot work, and when you close the sign-in window. Reading old conversations does not start it.
* **`agy` is let go 30 minutes after the last use**, to give the memory back. An answer in progress, a recording, a file waiting to be sent and a download count as use. Your next message loads it again.
* **If `agy` ends by itself,** your next message loads it again too. See [Composer](composer.md#sent-once).
* **Answers go on when you close the tab** or the Island. When an answer ends while you are not looking, a notification says **Gemini đã trả lời xong** (Gemini has answered) or **Câu trả lời bị ngắt** (the answer was cut off). A message that could not be sent usually gives **Tin nhắn chưa được gửi** (your message was not sent). One that had already moved to a newly started `agy` and was still not taken gives **Câu trả lời bị ngắt**, and one whose writing to `agy` failed is shown in the tab without a notification. No notification holds text of the conversation. **Mở** opens the tab. An answer you stopped yourself gives no notification.
* **A message is sent once.** Island never sends it again by itself. See [Composer](composer.md#sent-once).

## Reading an answer

Island formats the answer as it arrives, including headings, lists, tables, code and diffs. The last part can change as more text comes in.

In paragraphs, headings and lists, a Markdown source link shows its label, such as **AccuWeather**. Click the label to open the original HTTP or HTTPS address in your browser. Island makes no request to the site while displaying the answer. **Sao chép** keeps the full address in the Markdown. Links in code and tables stay literal.

| On screen | What it does |
| --- | --- |
| **Sao chép** on a code or diff box | Copies the box. It then reads **Đã sao chép** (copied). |
| **Sao chép** under an answer | Copies the whole answer as Markdown. |
| **Hữu ích** / **Chưa hữu ích** (helpful / not helpful) | Rates an answer. The rating stays in Island and is not sent to Google. |
| **Tin mới** (new text) | Shown when you have scrolled up while an answer arrives. Takes you to the end. |
| **Tiếp tục** (continue) | Under the last answer, when it was [too long](composer.md#limits-of-one-message) and stopped. |
| Time under an answer | When it ended and how long it took, for example `14:32 · 8 giây` (8 seconds). For an earlier day it shows the date instead of the time. |

With the keyboard focus in the conversation, `↑` `↓`, `Page Up`, `Page Down`, `Home`, `End`, `Space` and `Shift+Space` scroll it. `Tab` and `Shift+Tab` move between the pencils on your messages and the buttons on answers.

The header has **Lịch sử** (history), **Cuộc mới** (new chat) and a gear, **Cài đặt** (settings). The gear is hidden in a very narrow tab. Its menu shows the state and has **Ngắt kết nối** (disconnect) or **Kết nối lại** (connect again), or **Thử lại** (try again) while the helper is not reachable. See [Disconnecting](privacy.md#disconnecting).

| State | Meaning |
| --- | --- |
| Sẵn sàng | Ready. `agy` may not be loaded yet. |
| Đang mở | Connecting. |
| Chọn mô hình | Choose a model first. |
| Đang trả lời | Answering. |
| Bị ngắt | Interrupted. If you cannot type, start a new conversation. |
| Đã dừng | Stopped after repeated failures, or the session ended. |
| Đã ngắt kết nối | Disconnected. |
| Đang tắt | The helper is not running and could not be started. |

## When it cannot work

The tab says why, on an empty page or in a strip above the composer. Old conversations can usually be read meanwhile, but not after a disconnect or while the helper is not running.

| The tab says | What to do |
| --- | --- |
| **Chưa đăng nhập agy** (not signed in) | Press **Đăng nhập với Google**. A Konsole window runs `agy login`. Close it when you are done. |
| **Đang chờ mở khóa KWallet** | Type your KWallet password in the window that appeared. |
| **KWallet đang khóa hoặc chưa chạy** (KWallet is locked or not running) | Gemini takes its sign-in from KWallet. Open KWallet, then **Thử lại**. Where no password store is running at all, **Đăng nhập với Google** stands beside **Thử lại**. |
| **agy … chưa dùng được với Island** | A new `agy` did not pass Island's check. **Thử lại** checks again. `agy` in your terminal is not affected. |
| **Chưa tìm thấy agy** | Install `agy`, then run the setup script again. |
| **Thư mục của Gemini không an toàn** | `agy`'s folder in Island is not safe to use. **Ngắt kết nối** removes it. Conversations stay. |
| **Thiếu chứng chỉ hệ thống** | The system's certificates were not found. |
| **Máy đang bận** | The check of `agy` did not finish in time. Try again later. |
| **Thiếu bộ nhớ** | Less than 1.5 GiB of memory is free. Close something and try again. |
| **Tài khoản Google đã hết lượt. Thử lại sau.** | Google's quota is used up. Island does not send again, change the model or use paid credits. |
| **Gemini đã dừng nhiều lần liên tiếp.** | `agy` ended three times within a minute. **Thử lại** starts it again. Stopping an answer yourself does not count. |
| **Island AI đang tắt. Nhấn Thử lại.** | The helper is not running. Press **Thử lại**. |

To stop the helper at once, until your next login:

```bash
systemctl --user mask --now --runtime macos-island-ai.service
```

To allow it again: `systemctl --user unmask --runtime macos-island-ai.service`. If Plasma itself misbehaves because of the tab, use `--remove`. The helper's log holds fixed words only, no text of yours: `journalctl --user -u macos-island-ai.service`.

## Limits of the trial

The developers also have a [trial VM](../../island-ai/README.md#p05m). It is thrown away when it closes, and it has limits that the switched-on tab does not have:

* One session allows five messages. A message counts when it is sent, also if it fails.
* The Gemini session ends after 40 minutes. The saved conversations can still be read until you sign out, close the Konsole window or the VM closes.
* The VM closes by itself about two hours after it is started, or earlier if the host runs low on memory. Everything in it is lost then, downloads included.
* Sign-in uses the official CLI in a terminal (Konsole) and Firefox inside the VM. The gear menu has **Đăng xuất** (sign out) instead of **Ngắt kết nối**.

In both, Island asks `agy` to use no paid credits. It cannot check that this is followed, so [turn AI credit overages off](privacy.md#what-goes-to-google-and-when) yourself first, and look again after an update of `agy`.

Tried with real accounts in the trial VM: text, a picture, a note, a PDF, two synthetic voice clips, a model change, stop, and on 25 December 2026 going back to an earlier conversation. Gemini still knew the earlier message, also after a model change.

## Speed and memory of the switched-on tab

| What | Value |
| --- | --- |
| Time until the tab is ready, from opening it with nothing running | 0.35 s (earlier run: 0.47 s) |
| Time to the first words of an answer from nothing, counted from opening the tab | 1.2 to 2.3 s |
| Time from sending to the first words, with the helper running and `agy` not loaded | 1.6 to 1.7 s |
| Memory of the helper alone | 10 MiB |
| Growth of `plasmashell` per opening, over 40 openings | no steady growth shown: after the 40th, 3.7 MiB more than after the first (earlier run: 2.0 MiB) |
| Growth of `plasmashell` at the first opening | about 59 MiB (earlier run: 51 MiB) |
| Steps passed in the VM | 69 of 69 |

**The first opening costs more than the design expected,** which was 19 to 32 MiB. The memory was still there after 40 openings.

Per opening, the fitted growth over openings 11 to 40 and 20 to 40 was 9.5 and 25.9 KiB, and in the earlier run −0.8 and −15.0 KiB. The signs differ, so no steady growth is shown, and this holds for 40 openings only. The limit of the test is 128 KiB.

How they were measured: on 26 December 2026, on the installed product, in a virtual machine with 2 processors and software rendering, with a stand-in for `agy`. Where two values are given, the earlier run used a slightly older build. Each time is a single measurement per run. So they hold **no network, none of Google's time and none of the real CLI's memory**. The real numbers follow after the first use.

## Size and themes

The colors follow the light or dark Plasma theme.

| Light | Dark |
| --- | --- |
| ![A conversation in the light theme](../media/island-ai-light.png) | ![The same conversation in the dark theme](../media/island-ai-dark.png) |

Drag the left, right or bottom edge, or a bottom corner, to resize the expanded Island. The composer stays at the bottom of the AI tab. All tabs share the size you choose, even after you close and reopen the Island. If a tab needs more room for its controls, the Island grows to fit them.

![The tab at 600 by 800](../media/island-ai-600x800.png)

* The smallest size is the active tab's natural size. The largest is 600 × 800 logical pixels, or the free screen area if that is smaller.
* Dynamic Island on a panel grows evenly on both sides and saves the size per widget across Plasma restarts. An ordinary Plasma popup keeps the size Plasma saved.

## What is not there yet

* It has not been used with the real `agy` on a real desktop. The release criteria in the [design](../specs/2026-12-16-island-ai.html) (Vietnamese) are not met.
* The desktop scope bar shows **Máy này · Project · Remote** above the message box. Select an item to see its limits. File edits and command execution are disabled. See [Tools](tools.md).
* The interface has no English text.
* A real microphone has not been tried.
* Going on with a conversation after `agy` was let go or restarted was tried with a stand-in only.
* Removing `agy`'s copy of a deleted conversation was tried with made-up files only. See [Privacy](privacy.md#the-clis-own-copy).
* Dragging files in, Vietnamese input methods, pasting a picture and screen readers were tested offscreen or by the test harness only.
* Updating an older installed version of Island AI has not been tried on a real Plasma.
* These limits have not been tried with the real `agy`: memory of the helper and `agy` together (slowed down above 640 MiB, never more than 1 GiB), half of one processor, 20 seconds to check a new `agy` and 2 minutes to start it.

## More

* [Approved drawing of the look](../specs/assets/2026-12-23-island-ai-v2.html)
* [Design](../superpowers/specs/2026-12-23-island-ai-ui-v2-history-design.md) and [plan](../superpowers/plans/2026-12-23-island-ai-ui-v2-history.md) of the new look and history
* [Design](../superpowers/specs/2026-12-25-island-ai-real-desktop-design.md) of the tab on a real desktop
* [Design and release criteria](../specs/2026-12-16-island-ai.html), in Vietnamese
* [The program, its tests and measurements](../../island-ai/README.md), including [the helper](../../island-ai/README.md#the-desktop-helper) and [how to run the trial VM](../../island-ai/README.md#p05m)
