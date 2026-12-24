#!/usr/bin/env python3
"""Menus through the agent and through appmenu_bridge.py, on a private session bus.

    menu_bench.py AGENT             20 runs of each question: through the process that
                                    appmenu_bridge.py keeps, through one started for
                                    the question, and through the agent
    menu_bench.py AGENT --soak N    N questions about menus of 500 entries and N/20
                                    menu bars that come and go: memory of the agent

The environment of all programs is cleared and their home is temporary: nothing
of the running desktop is reachable. PASS of the soak: private memory grew by at
most 1 MB after the first tenth, no more open files or threads, and nobody holds the
view at the end.
"""

import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from gi.repository import Gio, GLib

import menu_golden
import soak

OBJECT, INTERFACE = "/org/macosglass/Agent/Menu", "org.macosglass.Agent.Menu1"
VIEW = "org.kde.kappmenuview"
RUNS = 20
FLAGS = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)

# Five menus of 100 entries.
TREE = menu_golden.root(*(menu_golden.item(m, f"Menu {m}", *(
    menu_golden.item(m * 1000 + i, f"Entry {i} of {m}") for i in range(1, 100))) for m in range(1, 6)))


class Quick(menu_golden.Application):
    """Answers with what it has built before, so that its own time counts little."""

    def __init__(self, connection):
        super().__init__(connection)
        self.menu, self.built, self.clicks = {"tree": TREE}, {}, 0

    def called(self, _connection, _sender, _path, _interface, method, arguments, invocation):
        if method == "GetLayout":
            number, depth, _ = arguments.unpack()
            if (number, depth) not in self.built:
                self.built[number, depth] = GLib.Variant(
                    "(u(ia{sv}av))", (1, self.layout(self.find(number), depth)))
            invocation.return_value(self.built[number, depth])
        elif method == "AboutToShow":
            invocation.return_value(GLib.Variant("(b)", (False,)))
        else:
            self.clicks += arguments.unpack()[1] == "clicked"
            invocation.return_value(None)


class Bench:
    def __init__(self, program, root, processes):
        soak.write_back(program)
        self.root, self.processes = root, processes
        (root / "run").mkdir(mode=0o700)
        self.bus = soak.Bus(processes, root, "session")
        self.environment = {
            "PATH": "/usr/bin:/bin", "HOME": str(root), "XDG_RUNTIME_DIR": str(root / "run"),
            "DBUS_SESSION_BUS_ADDRESS": self.bus.address, "DBUS_SYSTEM_BUS_ADDRESS": self.bus.address,
            "LANG": "C.UTF-8", **soak.ALLOCATOR}
        # On a connection and a thread of its own, like an application.
        self.application = Quick(self.connect())
        Gio.bus_own_name_on_connection(self.application.connection, menu_golden.NAME,
                                       Gio.BusNameOwnerFlags.NONE, None, None)
        threading.Thread(target=GLib.MainLoop().run, daemon=True).start()
        self.agent = processes.start(
            [program, "--proc-root", str(root / "proc"), "--dev-root", str(root / "dev"), "--pw-dump",
             "/usr/bin/true", "--history-dir", str(root / "history"), "--plasma-config", str(root / "config")],
            env=self.environment, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        soak.until("the agent", lambda: self.owned(soak.AGENT_NAME))

    def connect(self):
        connection = Gio.DBusConnection.new_for_address_sync(self.bus.address, FLAGS, None, None)
        connection.set_exit_on_close(False)
        return connection

    def owned(self, name):
        return self.bus.daemon("org.freedesktop.DBus", "NameHasOwner", GLib.Variant("(s)", (name,)))[0]

    def ask(self, method, *more, connection=None):
        signature = {"SubMenu": "(sss)", "Trigger": "(sss)", "Search": "(sssu)"}.get(method, "(ss)")
        connection = connection or self.bus.connection
        answer = connection.call_sync(
            soak.AGENT_NAME, OBJECT, INTERFACE, method,
            GLib.Variant(signature, (menu_golden.NAME, menu_golden.PATH, *more)), None,
            Gio.DBusCallFlags.NONE, 10000).unpack()[0]
        return checked(json.loads(answer))

    # ---- appmenu_bridge.py ----

    def bridge(self, *words):
        done = subprocess.run(["/usr/bin/python3", "-B", str(menu_golden.BRIDGE), *map(str, words)],
                              env=self.environment, capture_output=True, text=True, timeout=10, check=True)
        return checked(json.loads(done.stdout))

    def hold(self):
        self.processes.start(["/usr/bin/python3", "-B", str(menu_golden.BRIDGE), "hold-view", "bench"],
                             env=self.environment, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        file = self.root / "run/macosglass-appmenu-view/bench.json"
        self.server = json.loads(soak.until("the bridge", lambda: file.exists() and file.read_text()))

    def post(self, endpoint, **values):
        body = {"service": menu_golden.NAME, "path": menu_golden.PATH, **values}
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.server['port']}/{endpoint}", json.dumps(body).encode(),
            {"X-Bridge-Token": self.server["token"], "Content-Type": "application/json"})
        with urllib.request.urlopen(request, timeout=10) as answer:
            return checked(json.load(answer))


def checked(answer):
    if not answer.get("ok"):
        raise soak.Failure(f"answer {answer}")
    return answer


def times(run):
    run()
    taken = []
    for _ in range(RUNS):
        start = time.perf_counter()
        run()
        taken.append((time.perf_counter() - start) * 1000)
    return f"{statistics.median(taken):.1f} / {max(taken):.1f} ms"


def measure(bench):
    bench.hold()
    name, path = menu_golden.NAME, menu_golden.PATH
    rows = [
        ("top level", lambda: bench.post("toplevel"), lambda: bench.bridge("toplevel", name, path),
         lambda: bench.ask("TopLevel")),
        ("submenu, 100 entries", lambda: bench.post("submenu", parentId="2"),
         lambda: bench.bridge("submenu", name, path, 2), lambda: bench.ask("SubMenu", "2")),
        ("search in 500 entries", lambda: bench.post("search", query="entry 7"),
         lambda: bench.bridge("search", name, path, "entry 7"), lambda: bench.ask("Search", "entry 7", 12)),
        ("click", lambda: bench.post("trigger", itemId="2005"),
         lambda: bench.bridge("trigger", name, path, 2005), lambda: bench.ask("Trigger", "2005"))]
    print(f"{'median / slowest of ' + str(RUNS):24}{'Python, kept':>20}{'Python, started':>20}{'agent':>20}")
    for what, *ways in rows:
        print(f"{what:24}" + "".join(f"{times(way):>20}" for way in ways), flush=True)
    if bench.post("submenu", parentId="2")["items"] != bench.ask("SubMenu", "2")["items"]:
        raise soak.Failure("the answers differ")
    if bench.application.clicks != 3 * (RUNS + 1):
        raise soak.Failure(f"{bench.application.clicks} clicks arrived")


def sample(bench):
    directory = f"/proc/{bench.agent.pid}"
    # Threads for blocking work leave 10 s after their last.
    time.sleep(1)
    soak.until("two threads", lambda: len(os.listdir(f"{directory}/task")) == 2, limit=30)
    memory = sum(int(line.split()[1]) for line in Path(f"{directory}/smaps_rollup").read_text().splitlines()
                 if line.startswith(("Private_Dirty:", "Swap:")))
    peak = next(line.split()[1] for line in Path(f"{directory}/status").read_text().splitlines()
                if line.startswith("VmHWM:"))
    return {"memory_kB": memory, "peak_rss_kB": int(peak), "files": len(os.listdir(f"{directory}/fd")),
            "rules": bench.bus.match_rules(bench.agent.pid)}


def run_soak(bench, total):
    questions = [("TopLevel",), ("SubMenu", "1"), ("SubMenu", "4"), ("Search", "entry 9", 12), ("FindSettings",),
                 ("Trigger", "3003"), ("SubMenu", "5"), ("Search", "of 3", 99)]
    bars, first = [], None
    started = time.monotonic()
    for number in range(1, total + 1):
        bench.ask(*questions[number % len(questions)])
        if number % 20 == 0:
            bar = bench.connect()
            bar.call_sync(soak.AGENT_NAME, OBJECT, INTERFACE, "HoldView", GLib.Variant("(s)", (f"t{number}",)),
                          None, Gio.DBusCallFlags.NONE, 10000)
            bars.append((bar, f"t{number}"))
            if len(bars) > 3:
                old, token = bars.pop(0)
                # Half say goodbye, half are just gone.
                if number % 40 == 0:
                    old.call_sync(soak.AGENT_NAME, OBJECT, INTERFACE, "ReleaseView",
                                  GLib.Variant("(s)", (token,)), None, Gio.DBusCallFlags.NONE, 10000)
                old.close_sync()
            if not bench.owned(VIEW):
                raise soak.Failure("nobody holds the view")
        if number in (total // 10, total):
            for bar, _ in bars:
                bar.close_sync()
            bars.clear()
            soak.until("the view to be free", lambda: not bench.owned(VIEW))
            now = sample(bench)
            print(f"after {number} questions, {number // 20} menu bars ({time.monotonic() - started:.0f} s): "
                  + " ".join(f"{key}={value}" for key, value in now.items()), flush=True)
            first = first or now
    grown = now["memory_kB"] - first["memory_kB"]
    worse = [key for key in ("files", "rules") if now[key] > first[key]]
    if grown > soak.MEMORY_LIMIT or worse:
        raise soak.Failure(f"memory grew by {grown} kB, more {worse}")
    print(f"PASS: memory grew by {grown} kB")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("agent")
    parser.add_argument("--soak", type=int, metavar="N")
    options = parser.parse_args()
    root = Path(os.path.realpath(tempfile.mkdtemp(prefix="mga-menu-")))
    processes = soak.Processes()
    try:
        bench = Bench(str(Path(options.agent).resolve()), root, processes)
        if options.soak:
            run_soak(bench, options.soak)
        else:
            measure(bench)
        return 0
    except soak.Failure as failure:
        print(f"FAIL: {failure}")
        return 1
    finally:
        processes.stop_all()
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
