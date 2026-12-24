#!/usr/bin/env python3
"""Harmless stand-in for audio_bridge.py in the staged test copy. Never touches audio."""

import fcntl
import hashlib
import json
import os
import sys
import tempfile
import time

TAG = hashlib.sha1(os.path.abspath(__file__).encode()).hexdigest()[:12]
# A held toggle gives up after this long, so a failed test cannot leave it hanging.
HOLD_LIMIT_S = 20.0


def state_path(name):
    return os.path.join(tempfile.gettempdir(), "stub-audio-%s-%s" % (TAG, os.path.basename(name)))


def counter(command, step):
    """Add step to the number of real executions of command and return it."""
    with open(state_path(command), "a+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        f.seek(0)
        count = int(f.read() or 0) + step
        f.seek(0)
        f.truncate()
        f.write(str(count))
    return count


def main():
    args = sys.argv[1:]
    command = args[0] if args else "status"
    if command == "runs":
        print(counter(args[1], 0))
        return 0
    if command == "hold":
        open(state_path("hold-" + args[1]), "w").close()
        print("ok")
        return 0
    if command == "release":
        try:
            os.remove(state_path("hold-" + args[1]))
        except FileNotFoundError:
            pass
        print("ok")
        return 0

    if command == "answer":
        # What the next runs of args[1] print; without args[2] the usual again.
        path = state_path("answer-" + args[1])
        if len(args) > 2:
            with open(path, "w") as f:
                f.write(args[2])
        elif os.path.exists(path):
            os.remove(path)
        print("ok")
        return 0

    run = counter(command, 1)
    deadline = time.monotonic() + HOLD_LIMIT_S
    while os.path.exists(state_path("hold-" + command)) and time.monotonic() < deadline:
        time.sleep(0.02)
    if os.path.exists(state_path("answer-" + command)):
        with open(state_path("answer-" + command)) as f:
            print(f.read())
        return 0
    print(json.dumps({
        "ok": True,
        "run": run,
        "enabled": True,
        "volume": 40,
        "muted": False,
        "micAvailable": True,
        "micMuted": False,
        "defaultSink": "stub",
        "defaultSinkLabel": "Stub Output",
        "sinks": [],
    }, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
