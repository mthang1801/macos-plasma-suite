# Tools

[Island AI](README.md) · VM trial only.

## Today

**The agent has no tools.** You can chat and send the files you attach, and nothing else.

* Island connects no MCP server.
* The CLI is set to deny reading and writing files, running commands and opening URLs.
* The working folder of the CLI is empty.
* Every permission request from the CLI is refused.
* It cannot read system information, logs or any file you did not attach. It cannot open applications or change anything on the computer.

What the CLI may do on Google's side without asking for a permission has not been measured.

The composer has a box **Chế độ duyệt** (review mode) with **Ask Review** and **Auto**. **It changes nothing yet.** Choosing **Auto** only shows **Auto chỉ minh họa · Công cụ bị khóa** (Auto is for show, tools are locked).

## Planned

None of this is built. The order and the dates are not promised. The source is the [design](../specs/2026-12-16-island-ai.html) (Vietnamese).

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
