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
- `ISLAND_MEDIA turn=<kind> text=<bytes> tools=<n> tool=<ACP tool kind> asked=<n> said=<empty|unseen|number|text>`:
  how a turn went. `asked` counts permission requests, which this probe always rejects. The reply is never recorded.
- `ISLAND_MEDIA <image|pdf|audio>=pass|miss|<failure stage>`

If no Gemini model is offered, the probe opens a fresh CLI process, at most
three times, without a new sign-in. This sends no turn. The run stops at the
first `miss`.

## Results

CLI 1.6.1, 2026-12-22. The user signed in. 3 of the 8 approved real turns are spent.

| Run | Turns sent | Result |
| --- | --- | --- |
| 1 | 0 | `session=model`. No Gemini model option was reported. Cause unknown. |
| 2 | 3 | Session opened at the first attempt. `image=miss`, `pdf=miss`, `audio=miss`. |

Catalogue in run 2: `model` with `gemini-helium` and `gemini-4-hydrogen`, a
separate `thought_level` with `low`, `medium`, `high` and `xhigh`, and a `mode`
option with three values. The probe used `gemini-4-hydrogen` with `medium`.

All three turns ended normally, but no reply contained its marker. **This is not a
pass, and it does not yet show that Gemini cannot read the files.** Run 2 did
not record the turn report, which was added afterwards. Checked offline: the
probe recognises a marker split over two chunks, and the samples are valid.
One untested explanation is that the CLI hands attachments to the model through
a file tool, which the deny rules in `check.go` reject.

Task 9 (voice) stays closed until a real `audio=pass`.
