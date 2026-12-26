# Privacy

[Island AI](README.md). This page describes the tab as `scripts/setup-island-ai.sh` [switches it on](README.md#switch-it-on-and-off). On a real desktop only text chat and correcting a message have been tried with the real `agy`; the rest was tried in a virtual machine with a stand-in. Where the developers' trial VM differs, see [the end](#in-the-trial-vm).

Island AI is chat only. Gemini gets [no tools](tools.md): it is not meant to read your files or run anything.

## What goes to Google, and when

| What | When |
| --- | --- |
| Your sign-in | When you sign in with `agy` |
| `agy`'s own traffic, such as the list of models | While `agy` is loaded: from when you type, open the model list, send, start a recording, change the model or effort, press **Thử lại** after the tab said it cannot work or close the sign-in window, until 30 minutes after the last use. Island does not look into it. |
| The text of your message | When you send it |
| Attached pictures, PDF files, text files and voice clips | When you send the message they are attached to |
| The names of attached text and PDF files | With those files |

Opening the tab and reading old conversations send nothing.

Gemini keeps the context of a session, so earlier messages of a conversation stay part of it. Google may store and review what you send, depending on your account and its settings, and it cannot be taken back after sending.

[Editing a message](composer.md#edit-a-sent-message) sends the correction as a new message in that session. Gemini still has the original and its answer. Island does not send the old attachments again.

Never sent by Island: folder paths, the lists of files in your folders, files you did not attach, ratings, and the history files. Pictures are encoded again without their metadata. PDF files are sent as they are, metadata included.

**Use for training:** by Google's [terms](https://antigravity.google/terms/), it uses your interactions to improve its products, and you change that in Antigravity's settings; the [FAQ](https://antigravity.google/docs/faq/) also speaks of opting out there (both read 26 December 2026). So it is on unless you turn it off. Whether that switch reaches `agy`'s folder inside Island was not checked.

**Paid credits:** by Google's [plans page](https://antigravity.google/docs/plans/) (read 26 December 2026), personal AI Pro and Ultra accounts can use AI credits. They are used only after the plan's own quota has run out, and only when overages are on. With overages off, a request waits until the quota is back.

Island writes `useG1Credits: false` in `agy`'s folder inside Island. The page shows only the value `true`, so that `false` means off is what Island relies on. Island cannot check that it is followed. Turn overages off yourself too, as a second protection:

* In the CLI: in `agy`, type `/config` (or `/settings`) and set **Use AI Credits** to off. It is stored as `useG1Credits` in `~/.gemini/antigravity-cli/settings.json`. `/credits` shows the balance.
* In the Antigravity desktop app, if you use it: **Settings > Usage > Model Credits**, turn **Enable AI credit overages** off.

Whether these two switches of yours reach Island's `agy` was not checked. The page names no switch in the Google account itself. Our conclusion, not Google's words: an account that holds no credits has none to spend. Look again after an update of `agy`.

## Consent

Before the first files or clips leave, the tab asks **Gửi tệp tới Google?** and says what will be sent. The choice is stored and not asked again. A text file that looks as if it holds a key or password is asked about every time (**Vẫn gửi …?**). Typed text is sent without a question: pressing send is the choice.

## The shared sign-in

Island has no sign-in of its own. It uses the one `agy` already keeps in KWallet, the same as your terminal and IDE.

* Island's own code never reads, copies or stores it. `agy` fetches it itself, from inside its [sandbox](#the-sandbox).
* The helper asks KWallet only whether it is running and locked, so that the tab can say so.
* **Đăng nhập với Google** opens a Konsole window that runs your ordinary `agy login`. That window is not sandboxed.
* If you sign out or change the account in the terminal, Island follows the next time it loads `agy`. Island cannot see which account it is.
* [Disconnecting](#disconnecting) Island does **not** sign `agy` out in the terminal or IDE.

**The price of sharing:** KWallet does not separate programs. Through the one door it has to KWallet, `agy` could read, create, change or delete **any** item in it, just as `agy` in your terminal can.

## What is stored on disk

`$XDG_STATE_HOME` is `~/.local/state` unless you set it.

| Where | What | How long |
| --- | --- | --- |
| `$XDG_STATE_HOME/island-ai/history/` | For each conversation: title, your text, Gemini's answers, names and kinds of attachments (not the files), model, effort, times, state, rating, pin and archive marks, and the ID of the CLI session. Plus an index. | Until you delete it. No automatic expiry. At most 50 MiB. |
| `$XDG_STATE_HOME/island-ai/cli/` | `agy`'s own folder inside Island: **its own copy of your conversations**, its settings and logs, and maybe files you sent | Until you delete the conversation, disconnect or remove Island AI |
| `$XDG_STATE_HOME/island-ai/trial.json` | Model, effort, your consent and the full paths of the `@` folders | Until `--remove` |
| Other small files in `$XDG_STATE_HOME/island-ai/` | What setup installed, where `agy` is, the result of its check, IDs. No text of yours. | Until `--remove` |
| `$XDG_RUNTIME_DIR/island-ai/` | Small previews of attached pictures, and the sockets of the sandbox | While in use |
| Where you save it | Downloaded Markdown or zip files | Until you delete them |

Attachments waiting to be sent are held in memory.

**Who can read it:** your user only. The history folders are `0700` and its files `0600`, and `agy`'s folder is closed to other users too. **The files are plain text, not encrypted.** Anyone who can read your files or a copy of the disk can read the conversations.

The helper's log and the notifications hold no text of your conversations. The log has fixed words and numbers, such as how many tools a turn asked for.

**No crash dumps.** A dump of a crashed program could hold your conversations. The service forbids it: if the helper or the `agy` it runs crashes, `systemd-coredump` stores no dump. It still writes an entry to the journal, with details of the process such as its command line and environment.

## Deleting

* Delete one, several or all conversations in the [history](history.md). Island's file is removed at once. It is not overwritten first.
* Deleting also removes `agy`'s own copy, as described below.
* Deleting does not touch downloaded files or Google. To remove data at Google, use your Google account.
* The question for one conversation is short: **Xóa cuộc này khỏi Island?** The one for all of them says more: **Gồm cả cuộc đã ghim và đã lưu trữ. Xóa cả bản sao của agy trên máy này; dữ liệu ở Google có thể vẫn còn. Không thể hoàn tác.** (pinned and archived included; `agy`'s copies on this computer go too; data at Google may remain; cannot be undone).

## The CLI's own copy

`agy` keeps a copy of every conversation in its folder inside Island. Deleting in Island also removes that copy.

**How far this is proven:** tried with `agy` 1.6.4 and **made-up files**: `agy` removes the conversation it is given, and Island removes the rest that carries its name. **It has not been tried with a real conversation.** Until it has, expect that a copy may stay.

What is deleted:

1. Island's own file, at once.
2. Then, once `agy` is not loaded, Island runs `agy conversations clean` for that conversation, in a sandbox with no network, with the password store closed, and with `agy`'s folder as the only part of its home. So the copy can stay for half an hour or more after you press delete, while you go on using the tab. It does so only for an ID that is a full UUID, as `agy` takes anything shorter as the beginning of an ID and could remove another conversation. A message you send goes first: the removal is stopped and done later.
3. `agy` leaves some files. Island then removes every file and folder in `agy`'s folder **whose name** contains the ID. It does not open them. It leaves them where `agy` failed and still has the conversation.
4. Island looks once more for names that contain the ID.

What may stay:

* If a name with that ID is still there, or the removal could not be tried, the tab says **Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ.** Island tries again after 1 minute, 10 minutes, 1 hour and then every 6 hours while its helper runs, and when the helper starts next. It does not start the helper for this. **Đóng** hides the notice; it does not remove anything.
* Text inside a database, a log or any other file that other conversations share, or whose name does not carry the ID. A search of names cannot see it.
* Google's copy, and files you have downloaded.

**Ngắt kết nối** removes the whole folder of `agy` inside Island, and with it everything above except Google's copy and your downloads.

The IDs that are waiting are kept in `$XDG_STATE_HOME/island-ai/clean.json` (mode `0600`): the ID of the CLI session and of Island's conversation, no text. The file is removed when nothing waits.

## Disconnecting

**Ngắt kết nối** in the gear menu asks **Ngắt kết nối?**

| Deleted | Kept |
| --- | --- |
| `agy`'s whole folder inside Island, with every copy it made | Your conversations in Island |
| Attachments you have not sent | Your model, consent and `@` folders |
| The list of copies waiting to be removed | The sign-in of `agy`, in the terminal and IDE too |

* The tab then says **Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi trong cuộc mới.** (your conversations are still on this computer; connect again to read them and to ask in a new one).
* Until you press **Kết nối lại**, the tab does not show your conversations. They stay on disk. This holds after a restart too.
* After connecting again, you can read the old conversations but not go on with them: Gemini no longer remembers them.
* Island does not ask Google to revoke any access. Use your Google account for that.
* If the folder could not be removed, the tab says **Chưa ngắt kết nối xong**. Press **Xóa lại**.

## Removing Island AI

`scripts/setup-island-ai.sh --remove` deletes the helper, the service, the tab, `agy`'s folder inside Island and the settings. It keeps your conversations, unless you add [`--delete-history`](README.md#the-command). It never touches the sign-in of `agy`, or the settings and conversations of `agy` in your terminal. After a new setup you can read the kept conversations but not go on with them.

## The sandbox

`agy` runs in a `bubblewrap` sandbox.

**It sees:** its own program, Island's program, system libraries, a made-up user list, a certificate file, an empty temporary folder and an empty working folder, its own folder inside Island, a way out to the network and the door to KWallet.

**It does not see:** your home folder or your files, your screen, windows or clipboard, the previews of your attachments, the other services of your desktop session, or the kernel's keyrings. It can tell the name of your home folder.

* It has no network of its own. It reaches the outside only through a proxy that allows port 443 to seven Google hosts: `oauth2.googleapis.com`, `accounts.google.com`, `daily-cloudcode-pa.googleapis.com`, `aicode.googleapis.com`, `cloudcode-pa.googleapis.com`, `businessaicode.googleapis.com` and `www.googleapis.com`. Private addresses are refused. The proxy does not decrypt the traffic.
* It has its own settings, which deny reading and writing files, running commands and opening URLs. It gets no MCP server, and none of the settings, rules or plugins of your terminal. Island refuses every permission it asks for.
* The door to KWallet lets through the password store and nothing else of your desktop's message bus. What that means is told [above](#the-shared-sign-in).

This is not a proven security boundary: the [release criteria](../specs/2026-12-16-island-ai.html) (Vietnamese) are not met.

## In the trial VM

The [trial VM](README.md#limits-of-the-trial) is for developers. Use a test account and invented content.

* You sign in inside the VM, with a browser there that can reach any public website. The CLI has a temporary home, discarded with the session.
* The gear menu has **Đăng xuất** (sign out). It warns that you will not be able to open the current history again: it is **not deleted** but stays on the VM's disk, unencrypted. If you want it gone, delete it before you sign out. Firefox in the VM can stay signed in to Google; sign out there too, or close the VM.
* If the lock cannot be written, the tab says **Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại.** (press sign out again).
* A firewall in the VM stands behind the proxy as a second guard. A real desktop has the proxy only.
* All is lost when the VM closes, files you saved inside it too.
