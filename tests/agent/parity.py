#!/usr/bin/env python3
"""Compares a running agent with the Python probe on this machine.

Read-only. Starts AGENT under a temporary bus name, runs the probe again and
again, and lists every difference that the R1 plan does not allow. The agent
also follows the notifications of this session; it stores them in a temporary
directory that is removed at the end. Usage:

    parity.py AGENT [--seconds N] [--every N]
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from gi.repository import Gio, GLib

PROBE = (Path(__file__).resolve().parents[2]
         / "plasmoids/controlcenter/contents/code/system_services_probe.py")
PATH = "/org/macosglass/Agent/Services"
INTERFACE = "org.macosglass.Agent.Services1"


def get(bus, name, member):
    reply = bus.call_sync(name, PATH, "org.freedesktop.DBus.Properties", "Get",
                          GLib.Variant("(ss)", (INTERFACE, member)), None,
                          Gio.DBusCallFlags.NO_AUTO_START, 2000, None)
    return reply.unpack()[0]


def comparable(state):
    """Order by PipeWire id is an allowed difference."""
    services = sorted(json.dumps(s, sort_keys=True) for s in state["services"])
    return {**state, "services": services}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("agent")
    parser.add_argument("--seconds", type=float, default=60)
    parser.add_argument("--every", type=float, default=2)
    options = parser.parse_args()

    name = f"org.macosglass.AgentParity{os.getpid()}"
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    # Nothing is added to the history of the user.
    history = tempfile.TemporaryDirectory(prefix="mga-parity-")
    agent = subprocess.Popen([options.agent, "--bus-name", name,
                              "--history-dir", history.name])
    rounds = different = 0
    seen = set()
    try:
        end = time.monotonic() + 5
        while True:
            try:
                if get(bus, name, "Ready"):
                    break
            except GLib.Error:
                pass
            if time.monotonic() > end:
                sys.exit("FAIL: the agent is not ready after 5 s")
            time.sleep(0.05)
        end = time.monotonic() + options.seconds
        while time.monotonic() < end:
            before = json.loads(get(bus, name, "State"))
            probe = json.loads(subprocess.run(
                [sys.executable, str(PROBE)], capture_output=True, text=True,
                check=True, timeout=20).stdout)
            time.sleep(0.2)
            after = json.loads(get(bus, name, "State"))
            rounds += 1
            seen.add(json.dumps(comparable(after), sort_keys=True))
            # Something may change while the probe runs.
            if comparable(probe) not in (comparable(before), comparable(after)):
                different += 1
                print("DIFFERENT\n probe", json.dumps(probe, ensure_ascii=False),
                      "\n agent", json.dumps(after, ensure_ascii=False), flush=True)
            time.sleep(options.every)
        error = get(bus, name, "LastError")
    finally:
        agent.terminate()
        code = agent.wait(5)
    print(f"{'FAIL' if different or code or error else 'PASS'}: {rounds} rounds, "
          f"{different} different, {len(seen)} distinct states, exit {code}, "
          f"LastError {error!r}")
    return 1 if different or code or error else 0


if __name__ == "__main__":
    sys.exit(main())
