#!/usr/bin/env python3
"""Records what system_services_probe.py prints for each fixture.

    golden.py          write tests/agent/golden/<name>.json
    golden.py --check  fail if a golden file differs from what the probe prints now

The probe is imported unchanged. Only its inputs are replaced, so the state of
this machine is never read: no pw-dump, no /proc, no D-Bus.
"""

import contextlib
import importlib.util
import io
import json
import os
import sys
import types
from pathlib import Path

sys.dont_write_bytecode = True  # importing the probe must not write into plasmoids/

HERE = Path(__file__).resolve().parent
PROBE = HERE.parents[1] / "plasmoids/controlcenter/contents/code/system_services_probe.py"
FIXTURES = HERE / "fixtures"
GOLDEN = HERE / "golden"
UID = 1000
FIRST_PID = 1000


class Value:
    """The parts of a GLib.Variant the probe uses."""

    def __init__(self, value):
        self.value = value

    def get_child_value(self, index):
        return Value(self.value[index])

    def get_variant(self):
        return Value(self.value)

    def unpack(self):
        return self.value


def fake_gi(case, calls):
    answers = {
        "org.kde.Solid.PowerManagement.PolicyAgent": case["inhibitions"],
        "org.kde.KWin.NightLight": case["night_light"],
        "org.freedesktop.GeoClue2": case["location"],
    }

    class Bus:
        def call_sync(self, name, path, interface, method, *args):
            calls.append(name)
            value = answers[name]
            if value is None:
                raise RuntimeError(f"{name} has no owner")
            if name == "org.kde.Solid.PowerManagement.PolicyAgent":
                return Value((([tuple(row) for row in value]),))
            return Value((value,))

    repository = types.ModuleType("gi.repository")
    repository.Gio = types.SimpleNamespace(
        BusType=types.SimpleNamespace(SESSION=1, SYSTEM=2),
        DBusCallFlags=types.SimpleNamespace(NONE=0),
        bus_get_sync=lambda bus_type, cancellable: Bus(),
    )
    repository.GLib = types.SimpleNamespace(
        Variant=lambda signature, value: value,
        VariantType=lambda signature: signature,
    )
    gi = types.ModuleType("gi")
    gi.repository = repository
    return {"gi": gi, "gi.repository": repository}


def fake_os(users):
    """A /proc with one process per (comm, device path) pair."""
    pids = {str(FIRST_PID + i): pair for i, pair in enumerate(users)}

    def listdir(path):
        if path == "/proc":
            return ["self", *pids]
        return ["3"]  # /proc/<pid>/fd

    return types.SimpleNamespace(
        path=os.path,
        getuid=lambda: UID,
        listdir=listdir,
        stat=lambda path: types.SimpleNamespace(st_uid=UID),
        readlink=lambda path: pids[path.split("/")[2]][1],
    ), lambda path, *args, **kwargs: io.StringIO(pids[path.split("/")[2]][0] + "\n")


def run_probe(case):
    spec = importlib.util.spec_from_file_location("system_services_probe", PROBE)
    probe = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(probe)

    def run(command, **kwargs):
        assert command == ["pw-dump"], command
        return types.SimpleNamespace(returncode=0, stdout=json.dumps(case["pipewire"]))

    probe.subprocess = types.SimpleNamespace(run=run)
    probe.os, probe.open = fake_os(case["video_users"])

    calls = []
    fakes = fake_gi(case, calls)
    saved = {name: sys.modules.get(name) for name in fakes}
    sys.modules.update(fakes)
    try:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            probe.main()
    finally:
        for name, module in saved.items():
            if module is None:
                del sys.modules[name]
            else:
                sys.modules[name] = module
    # The probe swallows D-Bus errors, so make sure the fake was really asked.
    assert len(calls) == 3, f"the probe did not use the fake Gio: {calls}"
    return json.loads(out.getvalue())


def record(fixture):
    cases = json.loads(fixture.read_text(encoding="utf-8"))["cases"]
    for case in cases:
        ids = [obj["id"] for obj in case["pipewire"]]
        # The agent visits objects in ascending id; the probe keeps the given order.
        assert ids == sorted(set(ids)), f"{fixture.name}: ids must ascend: {ids}"
    return [run_probe(case) for case in cases]


def main():
    check = "--check" in sys.argv[1:]
    fixtures = sorted(FIXTURES.glob("*.json"))
    if not fixtures:
        print("FAIL: no fixtures")
        return 1
    failed = []
    for fixture in fixtures:
        answer = record(fixture)
        golden = GOLDEN / fixture.name
        if not check:
            text = json.dumps(answer, indent=1, ensure_ascii=False) + "\n"
            golden.write_text(text, encoding="utf-8")
        elif not golden.exists() or json.loads(golden.read_text(encoding="utf-8")) != answer:
            failed.append(fixture.stem)
    orphans = {p.name for p in GOLDEN.glob("*.json")} - {p.name for p in fixtures}
    failed.extend(f"{name} (no fixture)" for name in sorted(orphans))
    if failed:
        print("FAIL:", ", ".join(failed))
        return 1
    print(f"PASS: {len(fixtures)} fixtures {'match' if check else 'recorded'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
