# Privacy

[Island AI](README.md) · VM trial only. This page describes the trial as it is built today.

## What goes to Google, and when

| What | When |
| --- | --- |
| Your sign-in | When you sign in, in the VM's browser and the CLI |
| The CLI's own traffic, such as the list of models | While the CLI runs. Island does not look into it. |
| The text of your message | When you send it |
| Attached pictures, PDF files, text files and voice clips | When you send the message they are attached to |
| The names of attached text and PDF files | With those files |

Gemini keeps the context of a session, so earlier messages of a conversation stay part of it. Google may store and review what you send, depending on your account and its settings, and it cannot be taken back after sending.

Never sent by Island: folder paths, the lists of files in your folders, files you did not attach, ratings, and the history files. Pictures are encoded again without their metadata. PDF files are sent as they are, metadata included.

## Consent

Before the first files or clips leave, the tab asks **Gửi tệp tới Google?** and says what will be sent. The choice is stored and not asked again. A text file that looks as if it holds a key or password is asked about every time (**Vẫn gửi …?**). Typed text is sent without a question: pressing send is the choice.

## What is stored on disk

`$XDG_STATE_HOME` is `~/.local/state` unless you set it.

| Where | What | How long |
| --- | --- | --- |
| `$XDG_STATE_HOME/island-ai/history/` | For each conversation: title, your text, Gemini's answers, names and kinds of attachments (not the files), model, effort, times, state, rating, pin and archive marks, and the ID of the CLI session. Plus an index. | Until you delete it. No automatic expiry. At most 50 MiB per profile. |
| `$XDG_STATE_HOME/island-ai/trial.json` | Model, effort, your consent and the full paths of the `@` folders | Until removed |
| `$XDG_RUNTIME_DIR/island-ai/` | Small previews of attached pictures | While they are attached |
| Where you save it | Downloaded Markdown or zip files | Until you delete them |

Attachments waiting to be sent are held in memory. The history folders are readable by your user only (folders `0700`, files `0600`). **The files are not encrypted.** Anyone who can read your files or a copy of the disk can read the conversations.

In the trial VM, all of this is lost when the [VM closes](README.md#limits-of-the-trial), and so are files you save inside it.

## Deleting

* Delete one, several or all conversations in the [history](history.md). The file is removed at once. It is not overwritten first.
* Deleting does not touch downloaded files or Google. To remove data at Google, use your Google account.
* In the trial it does not touch the CLI either: the CLI's temporary home goes with the session.

## The CLI's own copy (real desktop, not released yet)

On the real desktop `agy` has a home of its own, `$XDG_STATE_HOME/island-ai/cli`, and keeps a copy of every conversation in it. Deleting in Island also removes that copy.

**How far this is proven:** tried with `agy` 1.6.4 and **made-up files**: `agy` removes the conversation it is given, and Island removes the rest that carries its name. **It has not been tried with a real conversation.** Until it has, expect that a copy may stay.

What is deleted:

1. Island's own file, at once.
2. Then, once no run of the CLI is on, Island runs `agy conversations clean` for that conversation, in a sandbox with no network, with the password store closed, and with `agy`'s folder as the only part of its home. It does so only for an ID that is a full UUID, as `agy` takes anything shorter as the beginning of an ID and could remove another conversation. A message you send goes first: the removal is stopped and done later.
3. `agy` leaves some files. Island then removes every file and folder in the CLI's home **whose name** contains the ID. It does not open them. It leaves them where `agy` failed and still has the conversation.
4. Island looks once more for names that contain the ID.

What may stay:

* If a name with that ID is still there, or the removal could not be tried, the tab says **Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ.** Island tries again after 1 minute, 10 minutes, 1 hour and then every 6 hours while its helper runs, and when the helper starts next. It does not start the helper for this. **Đóng** hides the notice; it does not remove anything.
* Text inside a database, a log or any other file that other conversations share, or whose name does not carry the ID. A search of names cannot see it.
* Google's copy, and files you have downloaded.

**Ngắt kết nối** removes the whole home of the CLI, and with it everything above except Google's copy and your downloads.

The IDs that are waiting are kept in `$XDG_STATE_HOME/island-ai/clean.json` (mode `0600`): the ID of the CLI session and of Island's conversation, no text. The file is removed when nothing waits.

## Signing out

**Đăng xuất** in the gear menu asks **Đăng xuất?** and warns that you will not be able to open the current history again: it is **not deleted** but stays on disk, unencrypted. If you want it gone, delete it before you sign out. The question says so too, unless the history cannot be opened at that moment.

* The trial session ends, and the CLI's temporary home with its sign-in is discarded.
* Firefox in the VM can stay signed in to Google. Sign out there too, or close the VM.
* Text and files you have not sent are lost. Your consent, model and `@` folders stay in `trial.json`.
* The history is locked. The next start of the service gets a new, empty history.
* Island does not ask Google to revoke the access. Use your Google account for that.
* If the lock cannot be written, the tab says **Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại.** (press sign out again). A red **Đăng xuất** button under this notice asks the same question as the menu.

## The sandbox

The CLI runs in a `bubblewrap` sandbox inside the VM:

* It sees its program, system libraries, the user list, a certificate file, empty temporary folders and an empty working folder. Not your home.
* It has no network of its own. It reaches the outside only through a proxy that allows port 443 to seven Google hosts: `oauth2.googleapis.com`, `accounts.google.com`, `daily-cloudcode-pa.googleapis.com`, `aicode.googleapis.com`, `cloudcode-pa.googleapis.com`, `businessaicode.googleapis.com` and `www.googleapis.com`. The proxy does not decrypt the traffic.
* The CLI is set to deny reading and writing files, running commands and opening URLs, and gets no MCP server. Island refuses every permission it asks for.

Island asks the CLI to use no paid credits. It cannot check that your account follows this, so turn off paid credits in the account first.

The browser used for sign-in runs in the VM, outside this sandbox. It can reach any public website.

This is a trial set-up. It is not a proven security boundary: the [release criteria](../specs/2026-12-16-island-ai.html) (Vietnamese) are not met. Use a test account and invented content.
