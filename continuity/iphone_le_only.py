#!/usr/bin/python3 -I
"""Keep paired iPhones on Bluetooth LE. Runs as root, once after each start of bluetoothd.

An iPhone that comes in over classic Bluetooth tells of new notifications but never answers the
request for their text; over LE it does. BlueZ puts every paired phone on the kernel's list of
devices that may call in over classic Bluetooth when it starts, and an iPhone then prefers that.
Taken off the list, it is turned away and comes in over LE by itself.

The price: the iPhone cannot use this computer for sound or calls. `--undo` puts it back.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
import time
from typing import Callable

BTMGMT = "/usr/bin/btmgmt"
BUSCTL = "/usr/bin/busctl"
ANCS_SERVICE_UUID = "7905f431-b5ce-4e99-a40f-4b1e122d00d0"
ADDRESS = re.compile(r"[0-9A-F]{2}(:[0-9A-F]{2}){5}")

EVERY = 0.5
LIMIT = 30.0  # for BlueZ to list the phones, which takes it about a second
NO_PHONE_AFTER = 5.0  # with the adapter up and no iPhone known


def run_command(args: list[str]) -> str:
    done = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=5, check=True)
    return done.stdout + done.stderr


def look(run: Callable[[list[str]], str]) -> tuple[bool, list[str]]:
    """Whether an adapter is there, and the addresses of the paired iPhones."""
    # --auto-start=no: asking must not start a Bluetooth service that was stopped.
    answer = run([BUSCTL, "--system", "--auto-start=no", "--json=short", "call", "org.bluez", "/",
                  "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"])
    adapter, phones = False, []
    for interfaces in json.loads(answer)["data"][0].values():
        adapter = adapter or "org.bluez.Adapter1" in interfaces
        device = {name: value["data"] for name, value in interfaces.get("org.bluez.Device1", {}).items()}
        uuids = [str(uuid).lower() for uuid in device.get("UUIDs", [])]
        address = str(device.get("Address", "")).upper()
        if device.get("Paired") and ANCS_SERVICE_UUID in uuids and ADDRESS.fullmatch(address):
            phones.append(address)
    return adapter, sorted(phones)


def main(
    args: list[str],
    *,
    run: Callable[[list[str]], str] = run_command,
    sleep: Callable[[float], None] = time.sleep,
) -> int:
    undo = args == ["--undo"]
    if args and not undo:
        print("usage: iphone-le-only [--undo]")
        return 2

    done: set[str] = set()
    phones: list[str] = []
    waited = 0.0
    error = ""
    while True:
        adapter = False
        try:
            adapter, phones = look(run)
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError):
            pass  # BlueZ is not up yet
        for phone in phones:
            if phone in done:
                continue
            command = ["add-device", "-a", "1", "-t", "0", phone] if undo else ["del-device", "-t", "0", phone]
            try:
                # The exit code is 0 either way; "failed" means that the phone is not listed (yet).
                answer = run([BTMGMT, *command])
                if undo or "failed" not in answer:
                    done.add(phone)
                    print(f"{phone} {'may use classic Bluetooth again' if undo else 'is kept on Bluetooth LE'}", flush=True)
                error = ""
            except (OSError, subprocess.SubprocessError) as exc:
                error = f"btmgmt does not work: {exc}"
        if phones and done.issuperset(phones):
            return 0
        if undo or waited >= LIMIT or (adapter and not phones and waited >= NO_PHONE_AFTER):
            break
        sleep(EVERY)
        waited += EVERY

    if error:
        print(error)
        return 1
    print("The iPhone is off the classic list already." if phones else "There is no paired iPhone, so nothing to do.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
