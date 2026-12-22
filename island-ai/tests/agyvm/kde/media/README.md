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
- `ISLAND_MEDIA <image|pdf|audio>=pass|miss|<failure stage>`

## Status

Not run yet (Task 2 Step 7 has not been executed).
