#!/usr/bin/env python3
"""Harmless stand-in for the Dock's trash_helper.py and apps_scanner.py in the staged test copy.

It writes down its arguments in CONTROL/log, waits while CONTROL/hold is there, and prints
CONTROL/python.json with its "action", or what the tests of other widgets need: nothing.
"""

import json
import os
import sys
import time

CONTROL = "/tmp/macosglass-test-dock"
HOLD_LIMIT_S = 20.0


def main():
    args = sys.argv[1:]
    if not os.path.isdir(CONTROL):
        return 0
    with open(os.path.join(CONTROL, "log"), "a", encoding="utf-8") as f:
        f.write("python " + json.dumps(args) + "\n")
    deadline = time.monotonic() + HOLD_LIMIT_S
    while os.path.exists(os.path.join(CONTROL, "hold")) and time.monotonic() < deadline:
        time.sleep(0.02)
    with open(os.path.join(CONTROL, "python.json"), encoding="utf-8") as f:
        answers = json.load(f)
    print(json.dumps(answers.get(args[0].lstrip("-") if args else "status", {})))
    return 0


if __name__ == "__main__":
    sys.exit(main())
