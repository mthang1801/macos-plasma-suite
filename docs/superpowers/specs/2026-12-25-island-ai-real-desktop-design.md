# Island AI on the owner's own desktop: chat first

Status: approved by the owner on 25 December 2026. The choices marked *owner* were made on 25 December 2026, one question at a time. The others are the builder's calls and are listed at the end.

## Why

The AI tab works, but only in a VM that throws everything away. The owner wants to use it every day. The aim is an agent that works on the computer: reads a project, edits files, runs commands. This design is the first step to it. It brings the finished chat to one real computer, so that sign-in, isolation, storage and memory are proven while Gemini cannot touch a file yet.

## Goals

* The AI tab in the Island of this one computer, with attachments, `@`, model choice, voice clips and history (*owner*).
* One command switches it on, one removes it. The shared installer still gives everybody five tabs (*owner*).
* It works on in the background and is as safe as Claude Desktop and Antigravity (*owner*); see part 9.

## Not in this step

* Tools: reading a project folder, editing files, running commands. They come right after, in that order (*owner*), each with its own design. The rules Ask Review and Auto of the [16 December design](../../specs/2026-12-16-island-ai.html) stay valid.
* A release for others: packages, signing, ARM, gate G4 (*owner*: later).

## What would make it a failure

* The owner's `agy` in the terminal is signed out, or its settings and conversations in `~/.gemini` are read or changed.
* An error in the tab freezes or stops Plasma.
* A message is sent that the owner did not send.

## Decisions of the owner

| Topic | Decision |
|---|---|
| Account | The main account, with the sign-in that `agy` already has on this computer. No second sign-in (changed by the owner the same day; the first choice was a sign-in of Island's own) |
| Number of messages | No limit of its own. When Google says the quota is used up, Island says so and stops. It does not resend, change the model or use paid credits |
| History | Plain text, readable by this user only. The disk of this computer is not encrypted; the owner knows |
| CLI version | Always the installed, newest `agy`. No pinned copy |
| Long answers | As in Claude Desktop: no fixed time, stop by button, **Tiếp tục** when one is too long |
| Features | All that the VM has now |

## Approaches

| | What | For and against |
|---|---|---|
| **A, chosen by the builder** | Move the code of the helper out of the test folder into a program of its own. The VM trial and the desktop use the same code | One code, and everything proven in the VM stays proven. The move itself is a large change without anything new to see |
| B | Give the test program a desktop mode | Fast. But a program full of fault switches and VM checks would run every day |
| C | Write a new helper | Cleanest, and all tests and fixes of the last two weeks start over |

## The parts

### 1. The helper

* A new program `island-ai/cmd/island-ai`. The broker, the worker and the sandbox move from `island-ai/tests/agyvm` to `island-ai/internal/`. The VM trial keeps its scripted agent, fault switches and kernel words, and calls the same packages.
* The bus name becomes `com.macosglass.IslandAI1`, as in the 16 December design. Error names change with it.
* It is a systemd user service `macos-island-ai.service`, started by D-Bus when the tab asks for it. It is not enabled at login and does not restart by itself.
* Limits as measured in the VM: `MemoryHigh=640M`, `MemoryMax=1G`, `TasksMax=256`, `CPUQuota=50%`.
* The CLI starts with the first need: typing, the model list, or continuing a conversation. Reading the history does not start it. Today the history is refused until the CLI is ready, so this needs a new state, "ready, CLI not started".
* **Closing the tab stops nothing.** An answer goes on when the Island is closed or another tab is shown, and is there when the tab opens again. If the tab is not in view when it ends or fails, a Plasma notification says so, without any text of the conversation; a click opens it. **Dừng** is the only thing that ends an answer early.
* The helper stays until the owner logs out of the computer. It is small. The CLI is the large part: it stays loaded for 30 minutes after the last use and is then let go to give the memory back. The next message loads it again. A turn, a recording, an unsent attachment and a download count as use. The 40 minutes of the trial go away.
* Nothing starts at login. The first opening of the AI tab starts the helper.
* **New: several runs of the CLI in one helper.** Today a helper has one run, and stored conversations can be continued only within it. From now on a conversation belongs to the CLI's home, and the next message opens its session again in a new run. With a real account this was never tried; step 4 does.
* If the session cannot be opened, the tab says that Gemini no longer has the earlier messages, as today.
* If the helper ends while the tab is open, by a fault or a stop, the page stays as it is. The next action starts the helper and reopens that conversation. Today the page would be cleared.
* A helper crash during the very first message of a new conversation can leave that message in a conversation of its own, and a second press then makes another.
* Before the CLI starts, the helper looks at the free memory. If one start does not fit, it says so and starts nothing.
* Its socket goes to `$XDG_RUNTIME_DIR/island-ai/egress/`, a folder with nothing else in it, because the sandbox sees that folder. It is made, and a stale one replaced, only after the helper owns its bus name.
* Connections through the proxy lost their end with the 40 minutes. They get an idle limit, so that dead ones after suspend or a change of network do not keep their places. There are 32 places; one more connection waits for a free one. An upstream connection that leaves sent data unanswered for 30 seconds is ended.
* The number of answers kept in memory because the disk refused them gets a fixed limit; so far the five messages limited it.

### 2. The shared sign-in

Checked on this computer, without reading anything secret: `agy login --status` says "signed in", and "not signed in" when it cannot reach the desktop's password store. So the sign-in is **not a file**. It lies in KWallet, as Google's documentation says for Linux, and App, IDE and CLI share it there.

* The sandbox gets one door to the desktop: `xdg-dbus-proxy`, which lets through the password store `org.freedesktop.secrets` and nothing else of the session bus. The official `agy` fetches its own sign-in there. The helper asks the store whether it is there and whether it is locked, never for anything stored in it, and Island never sees the sign-in.
* Only the objects of the store can be called and heard, `/org/freedesktop/secrets` and below. On Plasma the program that keeps the store has other objects on the same connection, among them its wallet interface and one that can tell it to quit. Those are closed.
* **The door is not read-only:** through it the CLI could also create, change or delete wallet items, just as `agy` in the terminal can.
* **What this costs:** the password store does not separate programs. Behind that door `agy` could ask for any password kept in KWallet. Every program of the owner can do that today, `agy` in the terminal included, so it is no new power on this computer, but the sandbox is weaker by this one point.
* The CLI still gets a home of its own for conversations and settings, `$XDG_STATE_HOME/island-ai/cli/`, folders `0700`, files `0600`. Settings, rules, plugins and MCP servers of the terminal do not reach Island, and Island's do not reach the terminal. Paid credits are off in Island's settings, whatever the terminal uses.
* The present worker demands a signed-out, almost empty home and always signs in. Both demands go. The limit of 1,024 files goes too, or a home that grows would lock the owner out.
* If nobody is signed in, the tab says so with **Đăng nhập với Google**, which opens Konsole with the ordinary `agy login`. If KWallet is locked, KDE asks for its password as for any program, and the tab says what it waits for. Where no password store is running at all, the tab says so and offers **Đăng nhập với Google** beside **Thử lại**.
* **Đăng xuất** in Island becomes **Ngắt kết nối**: it ends the CLI, deletes Island's CLI home and locks the history, with the question asked today. It never runs `agy logout`, so terminal and IDE stay signed in. **Kết nối lại** takes one click.
* If the owner signs out or changes the account in the terminal, Island follows at the next start of the CLI. Island cannot see which account it is.

**Tried first, on 25 December 2026, with `agy` 1.6.4 and no message:** with the door closed `agy acp` in the sandbox answered "sign-in required"; with it open it opened a session in 1.4 seconds and listed six Gemini models. Of six programs on the session bus only the password store could be reached, and no folder of the owner. The terminal stayed signed in.

### 3. What the CLI itself keeps

The CLI keeps its own copy of every conversation in its home, and in one test also a file that had been sent. In the VM all of it vanished with the run; now it would stay after **Xóa**. So deleting a conversation must also delete the CLI's copy, with its attachments and logs. `agy conversations clean <id>` exists; whether it works for this home, and what it leaves behind, is **not yet checked** and is the first thing to find out. The question for deleting one conversation is short; what may remain at Google is said in the question for deleting all and on the privacy page, and **Ngắt kết nối** removes the whole home.

### 4. A new `agy` version

The owner chose the newest version, so Island must notice a change by itself.

* Setup stores where `agy` is, because a service does not find `~/.local/bin` by itself. At each start the helper opens that file, checks it and gives this very file to the sandbox.
* If it differs from the last one that passed, a check runs first, in a fresh empty home, with the door to the password store closed and without a message: the sandbox holds, the CLI reads Island's settings, answers "sign-in required", and reports the expected abilities.
* The check also sees that every setting Island wrote is still as written. A key that `agy` adds of its own beside them is let be, but nothing may be added to or changed in the permissions. A version text without a number does not fail it by itself.
* If the check fails, sending is locked and the tab says **agy 1.x.y chưa dùng được với Island**, with **Thử lại**. The history stays readable. The terminal is not affected.
* A check that does not end in time says nothing about `agy`. Nothing is locked; the tab says **Máy đang bận, chưa kiểm tra xong agy. Thử lại sau.** and the next message checks again. The third time in a row for the same file, sending is locked as for a failed check, so that no further message waits for it; **Thử lại** and a new file count from the start.
* If an update replaces `agy` while it is being checked, the new file is opened and checked, once.
* **The check cannot prove that the CLI obeys the ban on tools**, because that shows only in a real conversation. The sandbox covers this: it shows the CLI no file of the owner, and every permission it asks for is refused, as today.
* What to do at a tool call is **decided after measuring**. Today a call is counted but never shown, and nobody knows whether an ordinary answer makes one; ending the turn at the first call might break ordinary chat. So the first real messages run with counting only, by number and kind, without content. If they show none, the first call ends the turn from then on, with **Đã dừng vì Gemini định dùng công cụ**. If they show some, the owner decides.

### 5. Isolation

* The same sandbox as in the VM: no home, no desktop, no network of its own, and of the session bus only the password store (part 2). The way out is Island's proxy to the seven Google hosts on port 443. Private addresses are refused.
* That is one layer fewer than in the VM, where a firewall stood behind the proxy. The proxy's own check of addresses is the only guard, so its tests are part of every step. That the sandbox has no network card is checked at each start.
* The sandbox cannot use the kernel's keyrings, which bubblewrap does not separate: a filter refuses the three system calls, and also sockets of the kernel's cryptography (`AF_ALG`), which can use such a key by its number, and `io_uring`, which makes sockets past the filter. It also cannot make user namespaces of its own, its root is read-only, and it has a host name of its own.
* The command line of its first process names no path of the owner. The list of mounts inside, `/proc/self/mountinfo`, still shows where the bound files and folders lie, and so the name of the owner's home folder.
* The check at start asks for the right owner and rights of the home instead of an empty one, and works for any user ID, not only 1000. What it can put right it puts right: it opens closed folders to the owner, takes others' rights away and removes links that lead out or go round. It refuses only another user's file, or a file that also has a name outside the home.

### 6. The tab

* `scripts/setup-island-ai.sh` builds the helper, installs the service, and puts the tab into a copy of the Island with the patches that exist (`overlay-ui.sh`). Either all patches apply or nothing changes. It creates the folder for D-Bus services if there is none and makes the session bus read it, so that no new login is needed. It lists what is missing instead of installing it, and asks before it restarts Plasma. The unit goes to `~/.local/share/systemd/user`, not to `~/.config/systemd/user`: a unit there is stronger than a runtime mask, so the emergency stop below would not work.
* `scripts/setup-island-ai.sh --remove` stops the service, removes program, service and tab, and deletes Island's CLI home and settings (model, consent, paths of the `@` folders). The sign-in of `agy` stays, and so do the conversations. Only with `--delete-history` they go too: it asks first, and the answer it assumes is no; with `--yes` as well it deletes them without asking, as the owner has then said both. It also works from a text console without Plasma.
* `scripts/install.sh island` would take the tab away again. When Island AI is switched on, it puts the tab back at its end. It does not build the helper again: if the installed helper is of another version than the tab, it leaves five tabs and says to run the setup script, because an old helper and a new tab do not understand each other. `uninstall.sh` calls `--remove`. These lines are agreed with the session that owns the installer.
* The words "lượt thử", "máy ảo" and the count "2/5" go. The gear menu shows the state only.
* Emergency stop: `systemctl --user mask --now --runtime macos-island-ai.service`. It holds until the next login, also when the open tab asks for the service again. A fault of the tab inside Plasma needs `--remove`.

### 7. Limits of one message

The owner wants this as in Claude Desktop: an answer runs until it is finished or the owner presses **Dừng**.

| | Trial | Now |
|---|---|---|
| Time for an answer | 65 seconds, then it is cut | No limit while something arrives. After 3 minutes without any sign from the CLI the connection counts as lost; what came is kept |
| Length of an answer | 32 KiB, then the session breaks off | 512 KiB, only as a guard for memory and disk. What came is kept, the session goes on, and a button **Tiếp tục** asks for the rest |
| Length of a question | 4 KiB; longer text goes in as a file | stays |

The history, the paging to the tab and the download must carry answers of that size. Step 2 measures drawing, scrolling and memory with answers of 32 KiB, 256 KiB and 1 MiB. If 1 MiB is not smooth, the guard is lowered to the largest size that is, and the owner is told. It is 512 KiB: in the offscreen test an answer of 1 MiB still held the tab for 140 to 160 ms as it ended and grew it by 90 MiB (512 KiB: under 100 ms and 50 MiB), and no model of today writes that much in one turn.

### 8. Older faults to fix first

* One conversation file that is too large makes a whole zip fail.
* Asking **Đăng xuất** twice from the gear menu leaves the focus on the gear, so Escape does not close the question.

### 9. Compared with Claude Desktop and Antigravity

From their public documentation, read on 25 December 2026, and from watching them on this computer. That Claude Desktop goes on in the tray after its window is closed comes from user reports, not from its documentation.

| | Claude Desktop | Antigravity | Island AI |
|---|---|---|---|
| Window closed | Goes on in the tray | Not found in its documentation | Answers go on, a notification at the end |
| Sign-in | Its own | One for App, IDE and CLI, in the password store | The same one as Antigravity |
| Default | Asks before each edit and command | "Request Review": commands in a sandbox without network, everything else asks | This step: no tools at all. Agent step: **Ask Review**, the same idea |
| More freedom | Accept edits, Plan, Auto | Auto | Agent step: **Auto**, for one task and one scope |
| No questions at all | Bypass, meant for VMs | Turbo | Not offered |
| The program itself | Runs with the rights of the user | Runs with the rights of the user; only commands are in the sandbox | In a sandbox as a whole |

For the agent step this fixes the direction: the project folder becomes visible in the sandbox, first for reading, then for writing; commands run in it without network unless asked; `~/.ssh`, `.env` files and stored Git passwords stay closed, as in Antigravity's sandbox. Its details get a design of their own.

## How it is proven

Each step ends with tests seen red first, a review and a report. The next begins only when it passes.

| Step | What | Where |
|---|---|---|
| 0 | The shared sign-in through the door: `agy acp` opens a session and lists its models. No message | The owner's desktop, no installation |
| 1 | Move the code. Nothing changes to see: all present tests, the 13 history steps and the memory runs pass as before | VM |
| 2 | Service, own home, shared sign-in, answers in the background, notification, letting the CLI go, version check, long answers, new texts, both older faults | VM, scripted agent |
| 3 | Install, use, update, remove, install again. Kill the helper in a turn, in a recording and in a download. A full disk, no network, suspend, a change of network, a CLI home with many files, the first start without a new login. 40 memory cycles. After removal nothing of it is left except the conversations, if kept | VM, installed as on the desktop |
| 4 | Read the Antigravity terms again. Then, with the owner present: the owner confirms that AI credit overages are off in their CLI and desktop app, install, a clip recorded and played back without sending, and at most 6 real messages: answer, picture with a PDF chosen by `@`, voice clip, a request to read a file (must be refused), after a restart of the CLI and a change of model, after a new login to the computer. Tool calls are counted in each | The owner's desktop |
| 5 | One day of ordinary use. Passed if Plasma did not stop or freeze, no message was lost or sent twice, an answer finished with the tab closed, the CLI was let go after 30 minutes, the terminal stayed signed in, and the memory targets hold | The owner's desktop |

Step 4 needs the owner's yes for the installation, the Plasma restart and the messages, asked at that time.

Targets: no process before the first use after login; the helper alone at most 40 MiB; at most 1 GiB with the CLI running; plasmashell at most 128 KiB more per opening. The first opening adds about 19 to 32 MiB to plasmashell, which stay until Plasma restarts; first answer after an idle stop measured and reported, no target yet. *Measured on 26 December 2026 in the VM, on the installed product with a stand-in for `agy`: the first opening added about 59 MiB of private memory to `plasmashell` (51 MiB in an earlier run), more than expected above; the first words after the real 30-minute idle stop came in 759 ms (one measurement).*

## Differences from the 16 December design

* That design wants no daily account before G4. The owner decided on the main account, for one computer.
* It keeps the desktop's password store away from the CLI. Here the CLI reaches it, because the owner wants one sign-in for all.
* It limits the processor per process group. Here one limit covers all, as measured in the trial.
* It lets the helper go after five minutes. Here it stays until logout, as Claude Desktop does, and only the CLI is let go.
* It wants the helper to start only with a message. Here opening the tab starts it, because the history is read by the helper. The CLI still waits for need, but typing is enough.
* An unsent attachment keeps the helper alive, because it is held in its memory.

## Calls made by the builder

1. Approach A. 2. The door to the password store with `xdg-dbus-proxy`. 3. The CLI starts on need and not when the tab opens. 4. Tool calls are counted first and stopped later. 5. Removing keeps conversations unless told otherwise, and always deletes Island's settings and CLI home, never the sign-in. 6. `install.sh` puts the tab back. 7. No real message before step 4. 8. The helper stays until logout, the CLI for 30 minutes. 9. The 3 minutes and 512 KiB of part 7.
