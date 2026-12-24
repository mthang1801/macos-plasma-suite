#!/usr/bin/env python3
"""Compares what R3 moved into the agent with the Python helpers, on this desktop.

Read-only: menus are only searched (TopLevel and SubMenu tell an application that
its menu opens; tests/agent/menu_golden.py compares those on a private bus), theme and
glass only run with --dry-run, and no menu view is held. The second agent runs
under a temporary bus name and stores its history in a temporary directory.
Usage:

    r3_parity.py AGENT           list every difference
    r3_parity.py AGENT --time    how long 20 runs of each take, instead
"""

import argparse
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time
import zoneinfo
from pathlib import Path

from gi.repository import Gio, GLib

CODE = Path(__file__).resolve().parents[2] / "plasmoids"
BRIDGE = CODE / "topbar/contents/code/appmenu_bridge.py"
WIDGETS = CODE / "notifications/contents/code/widgets_helper.py"
THEME = CODE / "controlcenter/contents/code/theme_switcher.py"
GLASS = CODE / "controlcenter/contents/code/suite_glass_sync.py"
QUERIES = ["e", "file", "Open", "set", "ê", "a b", "zzzz", "&"]
APPLICATIONS = [Path.home() / ".local/share/applications",
                Path.home() / ".local/share/flatpak/exports/share/applications",
                Path("/var/lib/flatpak/exports/share/applications"), Path("/usr/share/applications")]
RUNS = 20


def output(*command):
    done = subprocess.run([str(word) for word in command], capture_output=True, text=True, timeout=30,
                          check=False)
    try:
        return json.loads(done.stdout)
    except ValueError:
        return {"no JSON": done.stdout[:200], "exit": done.returncode}


def python(script, *words):
    return output("/usr/bin/python3", "-B", script, *words)


class Agent:
    def __init__(self, program, history):
        self.name = f"org.macosglass.AgentParity{os.getpid()}"
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.process = subprocess.Popen([program, "--bus-name", self.name, "--history-dir", history],
                                        stdin=subprocess.DEVNULL)
        end = time.monotonic() + 5
        while True:
            try:
                self.bus.call_sync(self.name, "/org/macosglass/Agent/Menu", "org.freedesktop.DBus.Properties",
                                   "Get", GLib.Variant("(ss)", ("org.macosglass.Agent.Menu1", "Ready")), None,
                                   Gio.DBusCallFlags.NO_AUTO_START, 1000)
                return
            except GLib.Error:
                if time.monotonic() > end:
                    self.process.kill()
                    sys.exit("FAIL  the agent did not start")
                time.sleep(0.05)

    def menu(self, method, signature, *arguments):
        if method not in ("Search", "FindSettings"):
            raise ValueError(f"{method} is not read-only")
        answer = self.bus.call_sync(self.name, "/org/macosglass/Agent/Menu", "org.macosglass.Agent.Menu1",
                                    method, GLib.Variant(signature, arguments), None,
                                    Gio.DBusCallFlags.NO_AUTO_START, 5000)
        return json.loads(answer.unpack()[0])


def menus(bus):
    """(service, path, process) of every menu that Qt applications export."""
    def call(name, path, interface, method, arguments=None):
        return bus.call_sync(name, path, interface, method, arguments, None, Gio.DBusCallFlags.NO_AUTO_START,
                             300).unpack()[0]

    found = []
    for name in call("org.freedesktop.DBus", "/", "org.freedesktop.DBus", "ListNames"):
        if not name.startswith(":"):
            continue
        try:
            xml = call(name, "/MenuBar", "org.freedesktop.DBus.Introspectable", "Introspect")
            node = Gio.DBusNodeInfo.new_for_xml(xml)
            process = call("org.freedesktop.DBus", "/", "org.freedesktop.DBus", "GetConnectionUnixProcessID",
                           GLib.Variant("(s)", (name,)))
        except GLib.Error:
            continue
        found += [(name, f"/MenuBar/{child.path}", process) for child in node.nodes]
    return found


def compare(program, agent):
    different, counts = 0, {}

    def same(what, one, other, detail=""):
        nonlocal different
        counts[what] = counts.get(what, 0) + 1
        # An error in both is the same; its words may differ.
        if one != other and not (one.get("ok") is False and other.get("ok") is False):
            different += 1
            print(f"DIFFERENT  {what} {detail}\n  python {json.dumps(one, ensure_ascii=False)[:600]}"
                  f"\n  agent  {json.dumps(other, ensure_ascii=False)[:600]}", flush=True)

    def both(what, script, words, own):
        """Asks Python before and after the agent: something may change between them."""
        before, answer = python(script, *words), output(program, *own)
        if before != answer:
            before = python(script, *words)
        same(what, before, answer, " ".join(map(str, own)))

    registered = menus(agent.bus)
    processes = {process for _, _, process in registered}
    for service, path, _ in registered:
        for query in QUERIES:
            same("search", python(BRIDGE, "search", service, path, query, 12),
                 agent.menu("Search", "(sssu)", service, path, query, 12), f"{path} {query!r}")
        same("find-settings", python(BRIDGE, "find-settings", service, path),
             agent.menu("FindSettings", "(ss)", service, path), path)
    both("recent", BRIDGE, ["recent-items", 25], ["menu", "recent", 25])
    files = sorted({file for directory in APPLICATIONS for file in directory.glob("*.desktop")})
    for file in files:
        both("actions", BRIDGE, ["desktop-actions", file], ["menu", "actions", file])
    both("devices", WIDGETS, ["kdeconnect"], ["devices"])
    zones = sorted(zoneinfo.available_timezones())
    both("zones", WIDGETS, ["tzoffsets", ",".join(zones)], ["zones", ",".join(zones)])
    both("theme", THEME, ["status"], ["theme", "status"])
    for words in (["toggle"], ["dark"], ["light"], ["dark", "--style", "kvantum", "--cursor", "mactahoe"]):
        both("theme", THEME, [*words, "--dry-run"], ["theme", *words, "--dry-run"])
    for level, tint in ((0, -1), (30, 0), (59, 1), (60, 2), (100, 3)):
        words = ["apply", level, tint, "--dry-run"]
        both("glass", GLASS, words, ["glass", *words])
    print(f"{len(registered)} menus of {len(processes)} applications, {len(zones)} zones; compared: "
          + ", ".join(f"{count} {what}" for what, count in counts.items()))
    if not registered:
        print("FAIL  no application shows a menu: open one")
    return different + (not registered)


def measure(program, agent):
    def times(run):
        run()
        taken = []
        for _ in range(RUNS):
            start = time.perf_counter()
            run()
            taken.append((time.perf_counter() - start) * 1000)
        return f"{statistics.median(taken):6.1f} / {max(taken):6.1f} ms"

    zones = "Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"
    rows = [("recent files", BRIDGE, ["recent-items", 10], ["menu", "recent", 10]),
            ("zones", WIDGETS, ["tzoffsets", zones], ["zones", zones]),
            ("devices", WIDGETS, ["kdeconnect"], ["devices"]),
            ("theme status", THEME, ["status"], ["theme", "status"]),
            ("theme dry run", THEME, ["toggle", "--dry-run"], ["theme", "toggle", "--dry-run"]),
            ("glass dry run", GLASS, ["apply", 30, 1, "--dry-run"], ["glass", "apply", 30, 1, "--dry-run"])]
    print(f"{'median / slowest of ' + str(RUNS):24}{'Python':>20}{'agent':>20}")
    for what, script, words, own in rows:
        slow = times(lambda script=script, words=words: python(script, *words))
        print(f"{what:24}{slow:>20}{times(lambda own=own: output(program, *own)):>20}", flush=True)
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("agent")
    parser.add_argument("--time", action="store_true")
    options = parser.parse_args()
    program = str(Path(options.agent).resolve())
    with tempfile.TemporaryDirectory(prefix="mga-parity-") as history:
        agent = Agent(program, history)
        try:
            different = (measure if options.time else compare)(program, agent)
        finally:
            agent.process.terminate()
            code = agent.process.wait(5)
    if not options.time or code:
        print(f"{'FAIL' if different or code else 'PASS'}: {different} different, exit {code}")
    return 1 if different or code else 0


if __name__ == "__main__":
    sys.exit(main())
