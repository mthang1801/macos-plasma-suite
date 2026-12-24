"""Tests for iphone_le_only.py with a pretended btmgmt and BlueZ: no real Bluetooth is touched."""

from __future__ import annotations

import contextlib
import io
import json
import subprocess
import unittest

from continuity import iphone_le_only as le

PHONE = "AA:BB:CC:DD:EE:01"
SECOND = "AA:BB:CC:DD:EE:02"
HEADSET = "AA:BB:CC:DD:EE:03"
ANCS = "7905F431-B5CE-4E99-A40F-4B1E122D00D0"
AUDIO = "0000110b-0000-1000-8000-00805f9b34fb"


def device(address: str, uuids: list[str], paired: bool = True) -> dict:
    return {
        "org.bluez.Device1": {
            "Address": {"type": "s", "data": address},
            "Paired": {"type": "b", "data": paired},
            "UUIDs": {"type": "as", "data": uuids},
        }
    }


class FakeSystem:
    """What the two commands answer. `listed` holds the phones that may call in over classic Bluetooth."""

    def __init__(self, *devices: dict, powered: bool = True) -> None:
        self.objects = {f"/org/bluez/hci0/dev_{i}": d for i, d in enumerate(devices)}
        self.objects["/org/bluez/hci0"] = {"org.bluez.Adapter1": {"Powered": {"type": "b", "data": powered}}}
        self.listed: set[str] = set()
        self.at: dict[int, callable] = {}  # by look
        self.looks = 0
        self.calls: list[list[str]] = []
        self.hang = False
        self.slept = 0.0

    def run(self, args: list[str]) -> str:
        if args[0] == le.BUSCTL:
            self.looks += 1
            self.at.pop(self.looks, lambda: None)()
            if self.objects is None:
                raise subprocess.CalledProcessError(1, args)
            return json.dumps({"type": "a{oa{sa{sv}}}", "data": [self.objects]})
        self.calls.append(args[1:])
        if self.hang:
            raise subprocess.TimeoutExpired(args, 1)
        if args[1] == "del-device":
            address = args[-1]
            if address in self.listed:
                self.listed.discard(address)
                return f"Removing device with {address} (BR/EDR)\n"
            # The real one tells of a failure in its text only, not in its exit code.
            return f"Removing device with {address} (BR/EDR)\nRemove device failed with status 0x0d (Invalid Parameters)\n"
        return ""

    def sleep(self, seconds: float) -> None:
        self.slept += seconds


class IphoneLeOnlyTests(unittest.TestCase):
    def go(self, system: FakeSystem, *args: str) -> tuple[int, str]:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = le.main(list(args), run=system.run, sleep=system.sleep)
        return code, out.getvalue()

    def test_a_paired_iphone_is_taken_off_the_classic_list(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS, AUDIO]))
        system.listed = {PHONE}
        code, out = self.go(system)
        self.assertEqual((code, system.listed), (0, set()))
        self.assertEqual(system.calls, [["del-device", "-t", "0", PHONE]])
        self.assertIn(PHONE, out)

    def test_other_devices_are_left_alone(self) -> None:
        system = FakeSystem(device(HEADSET, [AUDIO]), device(SECOND, [ANCS], paired=False), device(PHONE, [ANCS]))
        system.listed = {HEADSET, SECOND, PHONE}
        self.go(system)
        self.assertEqual(system.listed, {HEADSET, SECOND})

    def test_every_paired_iphone_is_handled(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS]), device(SECOND, [ANCS]))
        system.listed = {PHONE, SECOND}
        self.go(system)
        self.assertEqual(system.listed, set())

    def test_it_waits_until_bluez_has_listed_the_phone(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS]))
        system.at[4] = lambda: system.listed.add(PHONE)
        code, _ = self.go(system)
        self.assertEqual((code, system.listed, system.looks), (0, set(), 4))

    def test_it_waits_for_bluez_and_for_the_adapter(self) -> None:
        system = FakeSystem()
        ready = FakeSystem(device(PHONE, [ANCS])).objects
        system.objects = None

        def arrive() -> None:
            system.objects = ready
            system.listed.add(PHONE)

        system.at[6] = arrive
        code, _ = self.go(system)
        self.assertEqual((code, system.listed), (0, set()))

    def test_without_an_iphone_it_ends_quietly_and_soon(self) -> None:
        system = FakeSystem(device(HEADSET, [AUDIO]))
        code, out = self.go(system)
        self.assertEqual((code, system.calls), (0, []))
        self.assertLessEqual(system.slept, 10)
        self.assertIn("no paired iPhone", out)

    def test_a_phone_that_is_never_listed_ends_quietly(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS]))
        code, out = self.go(system)
        self.assertEqual(code, 0)
        self.assertLessEqual(system.slept, le.LIMIT)
        self.assertIn("already", out)

    def test_a_hanging_btmgmt_is_reported(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS]))
        system.hang = True
        code, out = self.go(system)
        self.assertEqual(code, 1)
        self.assertIn("btmgmt", out)

    def test_undo_lets_every_iphone_call_in_again(self) -> None:
        system = FakeSystem(device(PHONE, [ANCS]), device(HEADSET, [AUDIO]))
        code, _ = self.go(system, "--undo")
        self.assertEqual((code, system.calls), (0, [["add-device", "-a", "1", "-t", "0", PHONE]]))

    def test_an_address_that_is_none_never_reaches_a_command(self) -> None:
        system = FakeSystem(device("-x; reboot", [ANCS]))
        self.go(system)
        self.assertEqual(system.calls, [])


if __name__ == "__main__":
    unittest.main()
