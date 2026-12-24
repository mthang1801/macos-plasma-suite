#!/usr/bin/env python3
"""Records what the Control Center's audio helper prints for given tool outputs.

audio_bridge.py runs unchanged with stub `wpctl` and `pactl` in PATH, so it never
reaches a real audio server. Usage:

    audio_golden.py --write    store tests/agent/audio_golden/*.json
    audio_golden.py --check    compare them with the helper of today
"""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
STORE = HERE / "audio_golden"
HELPER = HERE.parents[1] / "plasmoids/controlcenter/contents/code/audio_bridge.py"

SPEAKER = {"index": 57, "name": "speaker", "description": "The speaker", "mute": False}
TV = {"index": 60, "name": "tv", "description": "TV", "mute": True}


def info(name):
    return json.dumps({"server_name": "x", "default_sink_name": name})


# Each tool: (output, exit code), or None when the program is missing.
NORMAL = {"sink": ("Volume: 0.30\n", 0), "source": ("Volume: 1.00\n", 0),
          "info": (info("speaker"), 0), "sinks": (json.dumps([SPEAKER, TV]), 0)}
CASES = {
    "normal": {},
    "muted": {"sink": ("Volume: 0.40 [MUTED]\n", 0), "source": ("Volume: 0.00 [MUTED]\n", 0)},
    "loud": {"sink": ("Volume: 1.53\n", 0)},
    "above-one": {"sink": ("Volume: 1.25\n", 0)},
    "half-percent": {"sink": ("Volume: 0.125\n", 0)},
    "whole-number": {"sink": ("Volume: 1\n", 0)},
    "odd-volume": {"sink": ("Something else\n", 0)},
    "no-source": {"source": ("", 1)},
    "no-sink": {"sink": ("", 1), "info": (info(""), 0), "sinks": ("[]", 0)},
    "no-default-name": {"info": ("{}", 0)},
    "null-name": {"info": ('{"default_sink_name": null}', 0)},
    "unknown-default": {"info": (info("gone"), 0)},
    "info-fails": {"info": ("", 1)},
    "info-broken": {"info": ('{"default_sink', 0)},
    "sinks-fail": {"sinks": ("", 1)},
    "sinks-broken": {"sinks": ("[{", 0)},
    "sinks-empty": {"sinks": ("[]", 0)},
    "sinks-no-list": {"sinks": ('{"a": 1}', 0)},
    # What came before the odd entry stays.
    "sinks-odd-entry": {"sinks": (json.dumps([SPEAKER, 7, TV]), 0)},
    "no-description": {"sinks": (json.dumps([{"name": "speaker"},
                                             {"name": "tv", "description": ""},
                                             {"name": None, "description": "Nameless"},
                                             {"description": 5}]), 0)},
    "unicode": {"info": (info("loa"), 0),
                "sinks": (json.dumps([{"name": "loa", "description": "Loa \u0110i\u1ec7n \U0001f50a"}],
                                     ensure_ascii=False), 0)},
}

STUB = """#!/bin/sh
case "$*" in
  "get-volume @DEFAULT_AUDIO_SINK@") n=sink ;;
  "get-volume @DEFAULT_AUDIO_SOURCE@") n=source ;;
  "--format=json info") n=info ;;
  "--format=json list sinks") n=sinks ;;
  *) echo "unexpected: $*" >&2; exit 99 ;;
esac
while IFS= read -r line || [ -n "$line" ]; do printf '%s\\n' "$line"; done < "${0%/*}/$n.out"
read -r code < "${0%/*}/$n.code"
exit "$code"
"""


def record(case):
    tools = NORMAL | case
    with tempfile.TemporaryDirectory(prefix="mga-audio-") as directory:
        for program in ("wpctl", "pactl"):
            path = Path(directory, program)
            path.write_text(STUB)
            path.chmod(0o755)
        for name, (output, code) in tools.items():
            Path(directory, f"{name}.out").write_text(output, encoding="utf-8")
            Path(directory, f"{name}.code").write_text(f"{code}\n")
        run = subprocess.run([sys.executable, "-B", str(HELPER), "status"], capture_output=True,
                             env={"PATH": directory, "LANG": "C.UTF-8"}, timeout=20, check=True)
    tools = {name: {"output": output, "code": code} for name, (output, code) in tools.items()}
    return {"tools": tools, "answer": json.loads(run.stdout)}


def main():
    if sys.argv[1:] not in (["--write"], ["--check"]):
        sys.exit(__doc__)
    STORE.mkdir(exist_ok=True)
    stale = []
    for name, case in CASES.items():
        text = json.dumps(record(case), indent=1, ensure_ascii=False, sort_keys=True) + "\n"
        path = STORE / f"{name}.json"
        if sys.argv[1] == "--write":
            path.write_text(text, encoding="utf-8")
        elif not path.exists() or path.read_text(encoding="utf-8") != text:
            stale.append(name)
    if stale:
        sys.exit(f"not current: {', '.join(stale)}")
    print(f"{len(CASES)} answers")


if __name__ == "__main__":
    main()
