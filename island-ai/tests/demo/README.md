# Recording the Island AI clips and pictures

The clips in `docs/media/` show the real tab (the QML of
`tests/agyvm/kde/interactive`) in a private headless KWin and Plasma, with its
own home and no network. The service behind it is a stand-in with invented
conversations and answers: no account, nothing is sent anywhere. The timing of
answers, model changes, recording and export is the stand-in's, not Gemini's.

## Run a scene

```bash
work=...   # a new empty folder of your own, outside /home, /tmp and /run (the session hides them)
bash island-ai/tests/demo/record.sh "$work" main dark
python3 -B island-ai/tests/demo/encode.py "$work/out-main-dark/frames/main" \
    docs/media/demo-island-ai.webp
```

| Scene | Screen | Result |
| --- | --- | --- |
| `main` | default | `demo-island-ai.webp` |
| `composer` | default | `demo-island-ai-composer.webp` |
| `history` | default | `demo-island-ai-history.webp` |
| `models` | default | `demo-island-ai-models-voice.webp` (frames folder `models`) |
| `pictures dark`, `pictures light` | 1x | `shots/island-ai-{dark,light}.png`, `shots/island-ai-history-{dark,light}.png` |
| `large dark` | 1x | `shots/island-ai-600x800.png` |

The default screen is 1920×1200 at scale 1.25. The stills are taken at scale 1:

```bash
SCALE=1 SCREEN_W=1536 SCREEN_H=960 bash island-ai/tests/demo/record.sh "$work" pictures light
```

Record on a quiet machine (load below about 6), then look at the result:

```bash
python3 -B island-ai/tests/demo/encode.py "$work/out-main-dark/frames/main" --sheet "$work/sheet.png"
```

`encode.py` cuts a picture that stands still for more than 1.8 s (`--idle`);
it changes nothing else about time or content. Delete `$work` afterwards.

It needs KWin, Plasma and `bwrap` as `tests/bench` does, Python with Pillow and
dbus-python, `wl-copy`, and the archives in `public/`.

## Files

| File | What it does |
| --- | --- |
| `record.sh` | Copies the tree, puts the tab into the Island, sets up the session, runs a scene |
| `scenes.py` | The steps of each clip and picture |
| `service.py`, `content.py` | The stand-in service and what it "says" |
| `stage.py`, `keymap.py` | Pointer and keyboard through KWin's fake input, with Vietnamese letters |
| `Probe.qml` | Added to the private copy of the tab so the pointer can find things |
| `recorder.py`, `encode.py` | Frames from KWin's screenshot interface, then WebP |
| `theme.py` | The suite's theme, wallpaper and cursor in the private home |

If the tab's object names or `tests/bench/session.sh` change, a scene stops;
`record.sh` then prints the last lines of its logs and where they are.
