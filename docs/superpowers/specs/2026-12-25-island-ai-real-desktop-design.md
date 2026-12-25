# Island AI on the owner's own desktop: chat first

Status: written for approval by the owner. The choices marked *owner* were made on 25 December 2026, one question at a time. The others are the builder's calls and are listed at the end.

## Why

The AI tab works, but only in a VM that throws everything away. The owner wants to use it every day. The aim is an agent that works on the computer: reads a project, edits files, runs commands. This design is the first step to it. It brings the finished chat to one real computer, so that sign-in, isolation, storage and memory are proven while Gemini cannot touch a file yet.

## Goals

* The AI tab in the Island of this one computer, with attachments, `@`, model choice, voice clips and history (*owner*).
* One command switches it on, one removes it. The shared installer still gives everybody five tabs (*owner*).
* Nothing runs in the background while the tab is not used.

## Not in this step

* Tools: reading a project folder, editing files, running commands. They come right after, in that order (*owner*), each with its own design. The rules Ask Review and Auto of the [16 December design](../../specs/2026-12-16-island-ai.html) stay valid.
* A release for others: packages, signing, ARM, gate G4 (*owner*: later).

## What would make it a failure

* The owner's `agy` in the terminal, `~/.gemini` or its sign-in is read, changed or signed out.
* An error in the tab freezes or stops Plasma.
* A message is sent that the owner did not send.

## Decisions of the owner

| Topic | Decision |
|---|---|
| Account | The main account. Island keeps its own sign-in, made once by the owner. The sign-in of the terminal is not copied or shared |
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
* The CLI ends after 180 seconds without use, the helper after 300 seconds. A turn, a recording, an unsent attachment, a download or an open sign-in counts as use. The 40 minutes of the trial go away.
* **New: several runs of the CLI in one helper.** Today a helper has one run, and stored conversations can be continued only within it. From now on a conversation belongs to the CLI's home, and the next message opens its session again in a new run. With a real account this was never tried; step 4 does.
* If the session cannot be opened, the tab says that Gemini no longer has the earlier messages, as today.
* When the helper ends for lack of use while the tab is open, the page stays as it is. The next action starts the helper and reopens that conversation. Today the page would be cleared.
* Before the CLI starts, the helper looks at the free memory. If one start does not fit, it says so and starts nothing.
* Its socket goes to `$XDG_RUNTIME_DIR/island-ai/egress/`, a folder with nothing else in it, because the sandbox sees that folder. It is made, and a stale one replaced, only after the helper owns its bus name.
* Connections through the proxy lost their end with the 40 minutes. They get an idle limit, so that dead ones after suspend or a change of network do not fill the four places.
* The number of answers kept in memory because the disk refused them gets a fixed limit; so far the five messages limited it.

### 2. Sign-in and sign-out

* The CLI gets a home of its own, `$XDG_STATE_HOME/island-ai/cli/`, folders `0700`, files `0600`. It is the only folder of the computer the sandbox can write to. Today that home is thrown away with each run; now it stays.
* Without a sign-in the tab shows **Đăng nhập với Google**. The button opens a Konsole window with `island-ai login`. That runs the official login of `agy` **in Island's sandbox, home and proxy, never plain `agy`**, whose default folder is the terminal's own sign-in. The owner opens its link in the browser and pastes the code into that window. Island never sees the code. The chat CLI is stopped meanwhile, and Konsole does not count against the limits of the service.
* The present worker demands a signed-out, almost empty home and always signs in. Both demands go. The limit of 1,024 files goes too, or a home that grows would lock the owner out.
* No keyring is reachable from the sandbox. The sign-in must be assumed to lie unencrypted in that folder. Island checks owner and rights of the files and never opens them.
* When Google ends the sign-in, the same button signs in again, and conversations stay. Island cannot see which account was used, so the window says: the same account as before; for another one, sign out first.
* **Đăng xuất** ends the CLI, deletes that folder and locks the history, with the question asked today. It does not touch the terminal's sign-in and does not revoke the access at Google.

### 3. What the CLI itself keeps

The CLI keeps its own copy of every conversation in its home, and in one test also a file that had been sent. In the VM all of it vanished with the run; now it would stay after **Xóa**. So deleting a conversation must also delete the CLI's copy, with its attachments and logs. `agy conversations clean <id>` exists; whether it works for this home, and what it leaves behind, is **not yet checked** and is the first thing to find out. What cannot be removed is named in the delete question and on the privacy page, and signing out removes the whole home.

### 4. A new `agy` version

The owner chose the newest version, so Island must notice a change by itself.

* Setup stores where `agy` is, because a service does not find `~/.local/bin` by itself. At each start the helper opens that file, checks it and gives this very file to the sandbox.
* If it differs from the last one that passed, a check runs first, in a fresh empty home, without an account and without a message: the sandbox holds, the CLI reads Island's settings, answers "sign-in required", and reports the expected abilities.
* If the check fails, sending is locked and the tab says **agy 1.x.y chưa dùng được với Island**, with **Thử lại**. The history stays readable. The terminal is not affected.
* **The check cannot prove that the CLI obeys the ban on tools**, because that shows only in a real conversation. The sandbox covers this: it shows the CLI no file of the owner, and every permission it asks for is refused, as today.
* What to do at a tool call is **decided after measuring**. Today a call is counted but never shown, and nobody knows whether an ordinary answer makes one; ending the turn at the first call might break ordinary chat. So the first real messages run with counting only, by number and kind, without content. If they show none, the first call ends the turn from then on, with **Đã dừng vì Gemini định dùng công cụ**. If they show some, the owner decides.

### 5. Isolation

* The same sandbox as in the VM: no home, no desktop, no session bus, no network of its own. The way out is Island's proxy to the seven Google hosts on port 443. Private addresses are refused.
* That is one layer fewer than in the VM, where a firewall stood behind the proxy. The proxy's own check of addresses is the only guard, so its tests are part of every step. That the sandbox has no network card is checked at each start.
* The check at start asks for the right owner and rights of the home instead of an empty one, and works for any user ID, not only 1000.

### 6. The tab

* `scripts/setup-island-ai.sh` builds the helper, installs the service, and puts the tab into a copy of the Island with the patches that exist (`overlay-ui.sh`). Either all patches apply or nothing changes. It creates the folder for D-Bus services if there is none and makes the session bus read it, so that no new login is needed. It lists what is missing instead of installing it, and asks before it restarts Plasma.
* `scripts/setup-island-ai.sh --remove` stops the service, removes program, service and tab, and deletes the sign-in and the settings (model, consent, paths of the `@` folders). It asks whether the conversations are to go too; the default is to keep them. It also works from a text console without Plasma.
* `scripts/install.sh island` would take the tab away again. When Island AI is switched on, it rebuilds the helper and puts the tab back at its end, or leaves five tabs and says why: an old helper and a new tab do not understand each other. `uninstall.sh` calls `--remove`. These lines are agreed with the session that owns the installer.
* The words "lượt thử", "máy ảo" and the count "2/5" go. The gear menu shows the state only.
* Emergency stop: `systemctl --user mask --now --runtime macos-island-ai.service`. It holds until the next login, also when the open tab asks for the service again. A fault of the tab inside Plasma needs `--remove`.

### 7. Limits of one message

The owner wants this as in Claude Desktop: an answer runs until it is finished or the owner presses **Dừng**.

| | Trial | Now |
|---|---|---|
| Time for an answer | 65 seconds, then it is cut | No limit while something arrives. After 3 minutes without any sign from the CLI the connection counts as lost; what came is kept |
| Length of an answer | 32 KiB, then the session breaks off | 1 MiB, only as a guard for memory and disk. What came is kept, the session goes on, and a button **Tiếp tục** asks for the rest |
| Length of a question | 4 KiB; longer text goes in as a file | stays |

The history, the paging to the tab and the download must carry answers of that size. Step 2 measures drawing, scrolling and memory with answers of 32 KiB, 256 KiB and 1 MiB. If 1 MiB is not smooth, the guard is lowered to the largest size that is, and the owner is told.

### 8. Older faults to fix first

* One conversation file that is too large makes a whole zip fail.
* Asking **Đăng xuất** twice from the gear menu leaves the focus on the gear, so Escape does not close the question.

## How it is proven

Each step ends with tests seen red first, a review and a report. The next begins only when it passes.

| Step | What | Where |
|---|---|---|
| 1 | Move the code. Nothing changes to see: all present tests, the 13 history steps and the memory runs pass as before | VM |
| 2 | Service, own home, start and stop on need, version check, tool stop, new texts, both older faults | VM, scripted agent |
| 3 | Install, use, update, remove, install again. Kill the helper in a turn, in a recording and in a download. A full disk, no network, suspend, a change of network, a CLI home with many files, the first start without a new login. 40 memory cycles. After removal nothing of it is left except the conversations, if kept | VM, installed as on the desktop |
| 4 | Read the Antigravity terms again. Then, with the owner present: the owner confirms that paid credits are off at Google, install, sign-in by the owner, a clip recorded and played back without sending, and at most 6 real messages: answer, picture with a PDF chosen by `@`, voice clip, a request to read a file (must be refused), after a restart of the CLI and a change of model, after a new login to the computer. Tool calls are counted in each | The owner's desktop |
| 5 | One day of ordinary use. Passed if Plasma did not stop or freeze, no message was lost or sent twice, no process was left after the idle time, and the memory targets hold | The owner's desktop |

Step 4 needs the owner's yes for the installation, the Plasma restart and the messages, asked at that time.

Targets: no process of Island AI when unused; at most 1 GiB with the CLI running; plasmashell at most 128 KiB more per opening. The first opening adds about 19 to 32 MiB to plasmashell, which stay until Plasma restarts; first answer after an idle stop measured and reported, no target yet.

## Differences from the 16 December design

* That design wants no daily account before G4. The owner decided on the main account, for one computer.
* It wants a locked sign-in where storage cannot be shown to be safe. Here the folder's rights are the only protection.
* It limits the processor per process group. Here one limit covers all, as measured in the trial.
* It wants the helper to start only with a message. Here opening the tab starts it, because the history is read by the helper. The CLI still waits for need, but typing is enough.
* An unsent attachment keeps the helper alive, because it is held in its memory.

## Calls made by the builder

1. Approach A. 2. Sign-in in a Konsole window instead of in the tab. 3. The CLI starts on need and not when the tab opens. 4. Tool calls are counted first and stopped later. 5. Removing keeps conversations unless told otherwise, and always deletes sign-in and settings. 6. `install.sh` puts the tab back. 7. No real message before step 4. 8. Signing in again after an expired sign-in keeps the conversations. 9. The 3 minutes and 1 MiB of part 7.
