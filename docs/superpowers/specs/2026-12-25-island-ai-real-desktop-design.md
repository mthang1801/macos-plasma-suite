# Island AI on the owner's own desktop: chat first

Status: draft, not yet approved. The choices marked *owner* were made on 25 December 2026, one question at a time. The others are the builder's calls and are listed at the end.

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
* The CLI starts with the first need: typing, the model list, or continuing a conversation. Reading the history does not start it. It ends after 180 seconds without use, the helper after 300 seconds. A turn, a recording, an unsent attachment or a download counts as use. The 40 minutes of the trial go away.
* After the CLI has ended, the next message opens the stored session again. If that fails, the tab says that Gemini no longer has the earlier messages, as it does today.
* Its socket folder moves from `/tmp/egress` to `$XDG_RUNTIME_DIR/island-ai/`. A folder left by a killed helper is replaced.

### 2. Sign-in and sign-out

* The CLI gets a home of its own, `$XDG_STATE_HOME/island-ai/cli/`, folders `0700`, files `0600`. It is the only folder of the computer the sandbox can write to. Today that home is thrown away with each run; now it stays.
* Without a sign-in the tab shows **Đăng nhập với Google**. The button opens a Konsole window with the official `agy acp --login`. The owner opens its link in the browser and pastes the code into that window. Island never sees the code.
* No keyring is reachable from the sandbox. The sign-in must be assumed to lie unencrypted in that folder. Island checks owner and rights of the files and never opens them.
* **Đăng xuất** ends the CLI, deletes that folder and locks the history, with the question asked today. It does not touch the terminal's sign-in and does not revoke the access at Google.

### 3. What the CLI itself keeps

The CLI keeps its own copy of every conversation in its home. In the VM it vanished with the run; now it would stay after **Xóa**. So deleting a conversation must also delete the CLI's copy. `agy conversations clean` exists for that; that it works for this home and one single conversation is **not yet checked** and is the first thing to find out. If it does not, the delete question and the privacy page say so plainly, and signing out remains the way to remove the copies.

### 4. A new `agy` version

The owner chose the newest version, so Island must notice a change by itself.

* Before the CLI starts, Island compares the program file with the last one that passed. If it changed, it runs a check without an account and without a message: the sandbox holds, the CLI reads Island's settings, opens a session as far as "sign-in required", and offers no surprise. This takes seconds.
* If the check fails, sending is locked and the tab says **agy 1.x.y chưa dùng được với Island**, with **Thử lại**. The history stays readable. The terminal is not affected.
* **The check cannot prove that the CLI obeys the ban on tools**, because that shows only in a real conversation. Two things cover this. The sandbox shows the CLI no file of the owner. And Island watches every turn: today it only counts tool calls; from now on the first one ends the turn, and the tab says **Đã dừng vì Gemini định dùng công cụ**. Every permission the CLI asks for is still refused.

### 5. Isolation

* The same sandbox as in the VM: no home, no desktop, no session bus, no network of its own. The way out is Island's proxy to the seven Google hosts on port 443. Private addresses are refused.
* In the VM a firewall stood behind the proxy. On the desktop there is none. The network namespace without a card takes its place and is checked at each start.
* The check at start no longer asks for an empty home but for the right owner, rights and no links.

### 6. The tab

* `scripts/setup-island-ai.sh` builds the helper, installs the service, and puts the tab into a copy of the Island with the patches that exist (`overlay-ui.sh`). Either all patches apply or nothing changes. It lists what is missing instead of installing it, and asks before it restarts Plasma.
* `scripts/setup-island-ai.sh --remove` stops the service, removes program, service and tab, and deletes the sign-in. It asks whether the conversations are to go too; the default is to keep them.
* `scripts/install.sh island` would take the tab away again. When Island AI is switched on, it puts the tab back at its end. This line is agreed with the session that owns the installer.
* The words "lượt thử", "máy ảo" and the count "2/5" go. The gear menu shows the state only.
* Emergency stop, also with a broken tab: `systemctl --user stop macos-island-ai.service`.

### 7. Older faults to fix first

* One conversation file that is too large makes a whole zip fail.
* Asking **Đăng xuất** twice from the gear menu leaves the focus on the gear, so Escape does not close the question.

## How it is proven

Each step ends with tests seen red first, a review and a report. The next begins only when it passes.

| Step | What | Where |
|---|---|---|
| 1 | Move the code. Nothing changes to see: all present tests, the 13 history steps and the memory runs pass as before | VM |
| 2 | Service, own home, start and stop on need, version check, tool stop, new texts, both older faults | VM, scripted agent |
| 3 | Install, use, update, remove, install again. Kill the helper in a turn, in a recording and in a download. Two users' folders, a full disk, no network. 40 memory cycles. After removal nothing of it is left except what the owner kept | VM, installed as on the desktop |
| 4 | Read the Antigravity terms again. Then, with the owner present: install, sign-in by the owner, and at most 6 real messages: answer, picture, PDF, a request to read a file (must be stopped or refused), continuing after a restart of the CLI, continuing after a new login to the computer | The owner's desktop |
| 5 | One day of ordinary use. Memory, processor and processes before, during and after | The owner's desktop |

Step 4 needs the owner's yes for the installation, the Plasma restart and the messages, asked at that time.

Targets: 0 processes of Island AI when unused; at most 1 GiB with the CLI running; plasmashell at most 128 KiB more per cycle; first answer after an idle stop measured and reported, no target yet.

## Differences from the 16 December design

* That design wants no daily account before G4. The owner decided on the main account, for one computer.
* It wants a locked sign-in where storage cannot be shown to be safe. Here the folder's rights are the only protection.
* It limits the processor per process group. Here one limit covers all, as measured in the trial.

## Calls made by the builder

1. Approach A. 2. Sign-in in a Konsole window instead of in the tab. 3. The CLI starts on need and not when the tab opens. 4. The first tool call ends the turn. 5. Removing keeps conversations unless told otherwise, and always deletes the sign-in. 6. `install.sh` puts the tab back. 7. No real message before step 4.
