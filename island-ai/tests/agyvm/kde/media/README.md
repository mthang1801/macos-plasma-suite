# Media Probe (Task 2)

Synthetic 3-turn go/no-go probe for image, PDF and audio ACP content blocks.

## Samples

Generate the three synthetic samples into a destination directory:

```bash
./make-samples.sh /tmp/island-media-samples
```

- `sample.png` — displays `CAM 47` (`image/png`, <= 5 MiB, <= 8,000,000 pixels).
- `sample.pdf` — minimal valid PDF 1.4 containing `LAM 82` (`application/pdf`, <= 10 MiB).
- `sample.wav` — 16 kHz mono s16 PCM speaking `lemon thirty six` (`audio/wav`, <= 10 MiB).

## Running the Probe

Use `island-ai/tests/agyvm/kde/interactive/run.sh <iso> <disk> media`.
The Plasma panel is skipped. Only the worker receives `/run/island/samples` read-only at `/samples`.
The broker forwards only whitelisted `ISLAND_MEDIA` lines:

- `ISLAND_MEDIA option=<id> values=<gemini- ids only, comma separated, max 32>` (and `thought_level` values)
- `ISLAND_MEDIA setup …`: how many config options and models the CLI offered, as counts and fixed labels
- `ISLAND_MEDIA turn=<kind> text=<bytes> tools=<n> tool=<ACP tool kind> asked=<n> saved=<n> same=<n> said=<empty|unseen|number|text>`:
  how a turn went. `asked` counts permission requests, which this probe always rejects. `saved` counts files
  in the disposable profile that look like the sample, by extension or size only, and `same` those of
  exactly its size.
- `ISLAND_MEDIA reply=<kind> <words>`: the answer about our own sample, at most 240 plain characters. Slashes, `@` and
  everything else become `_`. Added after run 4. Never use this line with user content.
- `ISLAND_MEDIA <image|pdf|audio>=pass|miss|<failure stage>`

If no Gemini model is offered, the probe opens a fresh CLI process, at most
three times, without a new sign-in. This sends no turn. The run stops at the
first `miss`.

## Results

CLI 1.6.1, 2026-12-22. The user signed in. 5 of the 8 approved real turns are spent.

| Run | Turns sent | Result |
| --- | --- | --- |
| 1 | 0 | `session=model`. No Gemini model option was reported. Cause unknown. |
| 2 | 3 | Session opened at the first attempt. `image=miss`, `pdf=miss`, `audio=miss`. |
| 3 | 1 | `turn=image text=266 tools=0 tool=none asked=0 said=unseen`, `image=miss`. The run stopped there. |
| 4 | 1 | Without the `read_file(*)` deny rule: `turn=image text=27 tools=0 tool=none asked=0 saved=1 said=text`, `image=miss`. |

Catalogue in run 2: `model` with `gemini-helium` and `gemini-4-hydrogen`, a
separate `thought_level` with `low`, `medium`, `high` and `xhigh`, and a `mode`
option with three values. The probe used `gemini-4-hydrogen` with `medium`.

In run 3 Gemini said that it could not see an image. There was no tool call and no
permission request, so the CLI did not ask the model to open a file. The samples and
the probe were checked offline.

**Likely cause, not proven.** `agy changelog` says that prompt media is stored as
files and read back when the turn is sent, and that unreadable media becomes a
text description (1.5.32). It also says that `agy acp` applies the saved deny
rules (1.5.30). Our settings deny `read_file(*)`. Run 4 therefore dropped only
that rule, only in media mode. Strict permissions and all other deny rules stay, and
the probe still rejects every permission request.

In run 4 the answer changed: Gemini no longer said that it could not see an image, but
the 27 bytes held no digit, so `CAM 47` was not read. One turn per setting does not
prove the cause. The answer itself was not recorded, so the next run records it.

Task 9 (voice) stays closed until a real `audio=pass`.
