# The installed product in a VM with real Plasma

Plan task 9, design step 3. `scripts/install.sh island` and
`scripts/setup-island-ai.sh` install the product in a throwaway guest, as its
user would. A stand-in `agy` (`fake-agy.go`, no network, no account) is installed as
`~/.local/bin/agy`. The product gets no test switch and no test code.

## Run

```sh
cd island-ai/tests/agyvm/kde/installed
B=/var/tmp/island-interactive.O9NNvZAG   # the guest of the interactive run; only read

ISLAND_PREPARE_ONLY=1 ./run.sh $B/target.iso $B/guest.raw life   # no VM: are the inputs sound?
./run.sh $B/target.iso $B/guest.raw life      # A
./run.sh $B/target.iso $B/guest.raw desktop   # B
./run.sh $B/target.iso $B/guest.raw setup     # C, including an ordinary second login
./run.sh $B/target.iso $B/guest.raw broken    # C, three boots and two power cuts
./run.sh $B/target.iso $B/guest.raw numbers   # D
./run.sh $B/target.iso $B/guest.raw slow      # two real 30-minute releases
./run.sh $B/target.iso $B/guest.raw all       # all six, numbers alone

./run.sh $B/target.iso $B/guest.raw desktop wallet-locked wallet-stopped   # single steps
./run.sh $B/target.iso $B/guest.raw desktop edit
./run.sh $B/target.iso $B/guest.raw desktop queue
./run.sh $B/target.iso $B/guest.raw desktop resize
./run.sh --list                                                            # every step
```

`C` runs `setup` and `broken`. A single step still runs `install` and
`qml-errors`. Every group, including `slow`, is required before installing on
the owner's computer. `all` runs up to three VMs at once and waits for them
before starting `numbers`. Keep the host otherwise idle for those measurements.

Use a non-root account with access to `/dev/kvm`. The host needs QEMU, `isoinfo`,
`cpio`, `mkfs.ext4`, `debugfs`, Go with `godbus/dbus` v5.2.4 and `x/sys` v0.27.0
in its module cache, 6 GiB free memory and a few GiB under `/var/tmp` per VM.
`run.sh` builds a tools disk for the guest. Nothing is downloaded.

| Group | Estimated minutes | What to check |
| --- | ---: | --- |
| life | 9–12 | Streaming, cancel, files, model, disconnect, deaths, limits, emergency stop, disk and suspend |
| desktop | 6–9 | Both screens, notifications, KWallet, sign-in, Fusion and scaling |
| setup | 8–12 | Update, toggle, removal, deletion, uninstall and a fresh login |
| broken | 5–8 | Interrupted setup and recovery across three boots |
| numbers | 6–8 | First words, helper memory and 40 openings |
| slow | 65–70 | Idle cleanup and sending during a second release |

The default `LIMIT` per boot is 1,500 s, or 4,600 s for `slow`. The host waits
up to 60 s for power off after the end, since suspend can prevent shutdown.

## Results

`$RESULTS` defaults to a new `/var/tmp/island-results.*` directory. The
`ISLAND_PRODUCT` line in `lines` and `verdict` records the commit, whether the
tree was dirty, and SHA-256 of the staged overlay including setup, drivers,
stand-ins and boot hook. The per-boot selection is excluded. Combined runs
must agree on this line. Keep the serial log `status1`, each boot's journal,
pictures and failure evidence with the verdict.

`ISLAND_STEP` records the result of each step. `ISLAND_VERDICT` fails on any
failure, missing or extra step, duplicate or missing product identity.
`qml-errors` checks the journal for Island paths, applet load errors and
Plasma or helper deaths. A stop timeout gets a counted note only when systemd
aborts that PID and its complete dump shows the main thread waiting in
KDE's WaylandClipboard destructor, with no Island frame or path in any thread.
A requested helper kill needs systemd confirmation. Each planned worker or CLI
termination allows one transport failure from the same helper within five
seconds. The rehearsal has only plain stderr and checks the count. Any extra
failure or OOM kill fails the run.

The first power cut of `broken` leaves no package of the Island. Until the
repair, the Plasma of the next boot says that `com.macosglass.island does not
exist`. That exact message from that Plasma is a counted note, and only if the
package's `metadata.json` was absent before the repair.

The verdict includes notes from `numbers.*` and `qml-errors`. Dirty runs carry
a warning on the last line. Set `ISLAND_FINAL=1` to fail them. For separate
runs, pass all six `lines` files to `--compare` in any order. The `verdict`
files lack the individual step records needed for comparison. The check
requires every step in `steps.list`, one clean commit and matching fixture hashes.

```bash
./verdict.sh --compare "$RESULTS"/{life,desktop,setup,broken,numbers,slow}/lines
```

Review `not-tried.txt` and the pictures with the verdict.

## Interpreting the measurements

- A complete answer needs exactly one head and end, in order, the expected
  `lượt` and one prompt at that turn in the stand-in's conversation files.
- `desktop.edit` saves `edit-strip.png` and `edit-mark.png` under `pictures/`.
  Its `n` counts new prompts across all sessions since the first answer.
  Enter must add just the corrected text to the original session. Only the old
  bubble gets **Đã sửa**, also after restarting the helper and reopening it
  from history. Escape must leave the Island open with the draft back and
  the count unchanged.
- `desktop.queue` saves `queue-thinking.png`, `queue-waiting.png` and
  `queue-held.png` under `pictures/`. Its `n` counts new prompts across all
  sessions for the step (4: A, B, C and D). It checks **Đang suy luận…**,
  queuing B under **Đang chờ gửi** with the composer cleared, delivering B once
  while the Island is closed before reopening, holding D and E as **Chưa gửi**
  after Stop without automatic delivery, sending head D once with **Gửi**,
  cancelling E with **Hủy** before D finishes so E's text returns before the
  existing draft and is never delivered, and clearing the draft afterwards.
- `desktop.do-not-disturb` requires silence through the picture before “Mở”.
  With the switch off, the same KWin observer must see a popup for a second answer.
- `desktop.resize` saves `resize-morph-play.png`, `resize-morph-ai.png`,
  `resize-morph-persisted.png`, `resize-classic-ai.png` and
  `resize-classic-reopen.png` under `pictures/`. Its `n` counts verified
  rendered-size checks across tabs, reopen and shell restart (14). In default
  Wayland Morph mode it checks active handles, resizes Play to `500 × 600`
  logical body pixels via the resize model, verifies stable rendered
  `bodyWidth`/`bodyHeight` across Play, Live, Timer, Privacy, Shelf, loaded AI
  (without Gemini requests), back to Play, close/reopen on Timer and a
  `plasmashell` restart reopening on Privacy. It then switches the widget to
  Classic (`expandStyle=1`), simulates a native popup resize to `520 × 610`
  (including frame padding), checks tab switches and close/reopen without
  overwriting Morph's saved size, and restores Morph mode with reset size.
- `life.model` checks the selected model in the tab and the stand-in's reply
  in a fresh conversation after restarting the helper.
- `life.disk-full` fills the disk during a slow answer so the question can
  be saved first. It requires the unsaved-answer warning once, a refused
  second send with its draft intact, zero free space and recovery.
- `life.suspend` requests 210 s, requires at least 200 s asleep and over
  180 s from sending to the answer.
- `numbers.first-answer` times the stand-in. Its second time starts at send
  after killing the worker. Only `slow` tests real idle release. Both
  waits require one release log from the same helper, 1,740–1,919 s after
  use. The first wait checks that the helper is alone and the deleted copy
  is gone. For the second, guest files prolong cleanup. The click must
  land after the bus socket disappears and before the old directory is gone.
  Missing that interval fails the step.
- `numbers.cycles` requires 41 positive readings of Private_Dirty in KiB,
  each the median of three. Opening 1 may exceed the baseline by at most
  80 MiB. Opening 40 may exceed opening 1 by at most 8 MiB. This allows
  39 × 128 KiB plus about 3 MiB for the observed spread in `numbers5`.
  Both fitted slopes over 11–40 and 20–40 must be at most 128 KiB per opening
  before rounding. The verdict reports 31–40 for diagnosis only. That short
  window is noisy (about ±110 KiB per opening).

## Without a VM

`bash journal_test.sh /path/to/archive` also replays the journals under
`r9/setup4`, `r9/numbers5`, `r10/setup-a` and `r10/life-a`. The selftest uses
small examples and runs `bash cycles_test.sh` on 200 shuffles of the saved
`r9/numbers5` readings with seed 42, with and without 190 KiB of added growth
per opening.

`./selftest.sh`: syntax, shellcheck, the stand-ins' tests, `steps.list` against
the functions, a dry run of every step in bwrap, the packing of the guest's
initrd (`pack_test.sh`: the guest's user can read all of it) and the opening of
KWallet with this computer's `ksecretd` in a sandbox (`wallet_test.sh`). Also the
full disk (`fill_test.sh`), the cut network (`net_test.sh`), the host's watching
of a guest (`watch_test.sh`), the taking away of the second panel
(`panel_test.sh`), the draft, marks and prompt files (`edit_step_test.sh`),
the thinking sign, closed queue delivery, hold, resume and cancel checks (`queue_step_test.sh`),
what the wallet steps demand (`wallet_step_test.sh`), and,
with `ISLAND_QMLTESTRUNNER`, two driver widgets on one
screen (`driver_test.sh`).
`trial secret …` changes a password store only in the guest or such a sandbox.
The same guard applies to stand-in login, serve, notifyd and fakestore.

`ISLAND_QMLTESTRUNNER=/path/to/qmltestrunner ./rehearse.sh [STEP...]`: the steps
that need no plasmashell and no systemd, against the real tab, helper and
sandbox, in a sandbox of their own. Its session bus starts nothing.
The rehearsal checks quiet mode and the notification action. KWin popup
observation and screenshots require the VM.
