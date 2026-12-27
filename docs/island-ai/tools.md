# Tools

[Island AI](README.md). The same holds for the switched-on tab and the trial VM.

## Today

**The agent has no tools. It is chat only.** You can chat and send the files you attach, and nothing else. The switched-on tab says **Chạy trong môi trường cách ly, không dùng công cụ.** (runs isolated, uses no tools).

* Island connects no MCP server.
* The CLI is set to deny reading and writing files, running commands and opening URLs.
* The working folder of the CLI is empty.
* Every permission request from the CLI is refused.
* It gets no access to system information, logs or any file of yours that you did not attach. It cannot open applications or change your files.
* How many tools an answer asked for is written to the helper's log, as a number. Nothing is stopped yet on that account.

What the CLI may do on Google's side without asking for a permission has not been measured.

One thing to know: `agy` itself can reach KWallet through its [sandbox](privacy.md#the-shared-sign-in). That is how it gets your sign-in. It is not a tool that Gemini is given, but it is the one place where the sandbox lets `agy` change something of yours.

On the desktop, the scope bar sits above the message box. Select **Máy này** (This computer) to see the limits of isolated chat. **Project** and **Remote** show a lock. Select either to see why it is unavailable. Opening an explanation sends no request and grants no permissions. Press Escape to close it. While recording, Escape finishes the recording.

The bar makes room for blocking messages and for edits in short windows. It also hides at widths of 260 logical pixels or less. In a compact window, attachments can scroll in one row to keep queued messages in reach.

The lock beside **Auto / Ask Review** on the desktop means both modes are unavailable in isolated chat. The separate trial interface simulates the selector. Neither grants permission to modify files or run commands.

## Earlier design proposals

The ideas below describe an earlier design. They are unavailable in the desktop app. Any future Agent integration must follow the permissions and approval options provided by Antigravity. The source is the [design](../specs/2026-12-16-island-ai.html) (Vietnamese).

### Ask Review and Auto

* **Ask Review**, the default: you approve each change and each command.
* **Auto**: you approve the scope of one task (goal, folder, files, actions, commands) once. At most 12 steps or 5 minutes, then back to Ask Review.
* Reading something on the computer and sharing it with Google are separate permissions. Auto never grants sharing.
* No changes to the core system.

### Tools

| Tool | What it would do |
| --- | --- |
| `system_info` | Read chosen facts about the system and hardware |
| `find_files` | Find files, at most 100 results in 5 seconds |
| `read_excerpt` | Read part of a file, at most 64 KiB |
| `read_user_log`, `measure_load` | Read at most the last 200 lines of a chosen user service's log, or measure CPU and memory load |
| `open_app`, `reveal_folder` | Open an application or show a folder |
| `propose_patch`, `apply_patch` | Propose a change and apply it after review |
| `run_command` | Run an approved command |
| `share_excerpt`, `share_image` | Send a chosen piece of text or picture to Gemini |

### Links with the suite

* Send what Visual Intelligence captured to Island AI.
* Ask about files on the Drop Shelf.

### Not planned for the first version

Free control of the screen, two-way voice, watching your context all the time, unattended automation, deleting files, installing packages, changing boot or system policy, restarting services, and committing or pushing code.
