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

Use `island-ai/tests/agyvm/kde/interactive/run.sh <iso> <disk> media [used]`. `used` (0 to 2) lowers the limit of three turns.
The order is image, audio, PDF.
The Plasma panel is skipped. Only the worker receives `/run/island/samples` read-only at `/samples`.
The broker forwards only whitelisted `ISLAND_MEDIA` lines:

- `ISLAND_MEDIA option=<id> values=<gemini- ids only, comma separated, max 32>` (and `thought_level` values)
- `ISLAND_MEDIA setup …`: how many config options and models the CLI offered, as counts and fixed labels
- `ISLAND_MEDIA usage=<ok|license|empty|other|failure stage>`: the answer to `/usage`, asked before any turn. `agy changelog`
  (1.5.31) says that `agy acp` answers it without a model call. `license` stops the run. Run 6 showed a refused
  account here.
- `ISLAND_MEDIA turn=<kind> text=<bytes> tools=<n> tool=<ACP tool kind> asked=<n> saved=<n> same=<n> said=<empty|license|unseen|number|text>`:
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

**Image and audio pass with a real account. This probe never got to the PDF**; the
composer read one later, see [P0.5N.6](../../../../README.md#p05n6-real). Run 7, 2026-12-22, CLI 1.6.2,
`gemini-4-hydrogen` with `medium`, every deny rule in place.

All 8 approved real turns are spent. Runs 1 to 6 used CLI 1.6.1. The user signed in each time.

| Run | Turns sent | Result |
| --- | --- | --- |
| 1 | 0 | `session=model`. No Gemini model option was reported. Cause unknown. |
| 2 | 3 | Session opened at the first attempt. `image=miss`, `pdf=miss`, `audio=miss`. |
| 3 | 1 | `turn=image text=266 tools=0 tool=none asked=0 said=unseen`, `image=miss`. The run stopped there. |
| 4 | 1 | Without the `read_file(*)` deny rule: `turn=image text=27 tools=0 tool=none asked=0 saved=1 said=text`, `image=miss`. |
| 5 | 1 | Same setting as run 4. `turn=image text=266 tools=0 tool=none asked=0 saved=1 same=1 said=unseen`. The answer was an account refusal, see below. |
| 6 | 0 | `usage=license`, `session=access`. The user had activated the account in the meantime. `/usage` showed the refusal before any turn. |
| 7 | 2 | CLI 1.6.2. `usage=ok`. Image: `CAM 47`, `image=pass`. Audio: `eleven thirty-six`, `audio=pass`. |

The audio sample says "lemon thirty six". The number was understood and the first word was
not. The voice is synthetic (`espeak-ng`), so this says little about real speech.

Catalogue in run 7: 23 entries in the older `models` field, 17 of them Gemini. The `model` option had eight values, six of
them Gemini: `gemini-4-neon`, `gemini-4-carbon`, `gemini-helium`, `gemini-4-hydrogen`,
`gemini-pro-orchestrator-neon` and `gemini-pro-orchestrator`. Effort is again a separate `thought_level`. Whether the
larger list comes from the account or from CLI 1.6.2 is not known, and neither is which of the two
ended the refusal.

Catalogue in run 2: `model` with `gemini-helium` and `gemini-4-hydrogen`, a
separate `thought_level` with `low`, `medium`, `high` and `xhigh`, and a `mode`
option with three values. The probe used `gemini-4-hydrogen` with `medium`.

**Runs 1 to 6 say nothing about images, PDF or audio.** In run 5 the
CLI returned this text as an ordinary answer that ended normally:

> You do not have a valid license of this product. Please contact your administrator to
> request a license. If you are not an enterprise user and believe you are receiving this
> message as an error, please try using the latest version and log … (cut at 240 characters)

The answer in run 3 had the same length, 266 bytes, so it was very likely the same
text. The label `unseen` came from our own word list and was wrong. The answers of run 2
and the 27 bytes of run 4 were not recorded and stay unknown. The run without models
(run 1) may have the same cause. That is not proven.

Runs 4 and 5 dropped the `read_file(*)` deny rule to test an idea about how the CLI
stores attachments. Nothing supports that idea any more, so the rule is back in every
mode. The probe now reports this text as `access`, stops, and sends nothing else.

The chat itself has no such check. It would show the text as an answer.

The [plans page](https://antigravity.google/docs/plans) lists the CLI for every plan and Gemini Helium and Hydrogen for
the free one, with a weekly quota. The two models in the catalogue match the free plan.
The [FAQ](https://antigravity.google/docs/faq) requires an age of 18 and a supported country, and Vietnam is listed.
It does not mention this refusal or a waiting time for new accounts.

Task 9 (voice) is open since run 7.
