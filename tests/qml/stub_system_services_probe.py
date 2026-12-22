#!/usr/bin/env python3
"""Stands in for system_services_probe.py so a test can count, hold and answer its runs.

/tmp/macosglass-test-services/probe.json  the document to print (idle without it)
/tmp/macosglass-test-services/probe.hold  while it exists the answer waits (at most 10 s)
/tmp/macosglass-test-services/probe.log   "run" at each start, "answered" after the answer
"""
import os
import time

CONTROL = "/tmp/macosglass-test-services"
IDLE = ('{"ok":true,"dotCategory":"none","dotColor":"transparent","pillLabel":"System Services",'
        '"activeCount":0,"nightLight":{"available":false,"enabled":false,"running":false,'
        '"inhibited":false,"temperature":6500},"services":[]}')


def log(line):
    if os.path.isdir(CONTROL):
        with open(os.path.join(CONTROL, "probe.log"), "a", encoding="utf-8") as f:
            f.write(line + "\n")


log("run")
deadline = time.monotonic() + 10
while os.path.exists(os.path.join(CONTROL, "probe.hold")) and time.monotonic() < deadline:
    time.sleep(0.02)
try:
    with open(os.path.join(CONTROL, "probe.json"), encoding="utf-8") as f:
        answer = f.read()
except OSError:
    answer = IDLE
print(answer, flush=True)
log("answered")
