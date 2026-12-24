#!/usr/bin/python3
"""Soak test of macosglass-agent.

    tests/agent/soak.py AGENT [--changes N]
    tests/agent/soak.py AGENT --history [--messages N]

The agent runs on a private session bus and a private system bus, with a fake
pw-dump and fake PowerDevil, Night Light and GeoClue (agent/tests/fake) and a
temporary /dev and /proc. Its environment is cleared: nothing of the real
session is reachable.

It gets N changes: PipeWire deltas, PropertiesChanged of the three services, new
owners, cameras opening, closing and being replugged, and Refresh(). After N/10
and after N of them the tool brings everything to a known state, checks State,
waits until the agent is idle and samples it. PASS: memory (Private_Dirty plus
Swap) grew by less than 1 MB and no count grew.

With --history the agent gets N notifications from a fake of Plasma, half of
them replacements or closed again, with deletions and Undo in between. PASS:
resident memory at most 30 MB, no growth in the second half, the database at
most 10 MB, two threads and at most 1 clock tick in 10 s of silence once idle.

Growth is the lowest of three samples of the second half over the lowest of
three of the first, at most 256 kB: from about 11 bytes kept of each of 50,000
notifications it fails. For samples that steady, glibc is told to give back what
is freed, and the notifications come in batches of 250, so that how far the
agent falls behind does not show in its memory. The resident size printed is
that of this setting.
"""

import argparse
import json
import os
import random
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from gi.repository import Gio, GLib

FAKES = Path(__file__).resolve().parents[2] / "agent/tests/fake"
AGENT_NAME = "org.macosglass.Agent"
OBJECT = "/org/macosglass/Agent/Services"
INTERFACE = "org.macosglass.Agent.Services1"

MEMORY_LIMIT = 1024  # kB
BATCH = 1000  # changes between two checks that the agent keeps up
HISTORY_OBJECT = "/org/macosglass/Agent/History"
HISTORY_INTERFACE = "org.macosglass.Agent.History1"
RSS_LIMIT = 30 * 1024  # kB
DATABASE_LIMIT = 10 * 1024 * 1024  # bytes
LIMIT = 240  # seconds for the whole run
HISTORY_BATCH = 250  # notifications between two checks
HISTORY_SAMPLES = 3  # in each half
HISTORY_MEMORY_LIMIT = 256  # kB
# Fixed, and low: by itself glibc raises these as large blocks are freed and
# then keeps them, and single samples differ by more than a megabyte.
ALLOCATOR = {"MALLOC_MMAP_THRESHOLD_": "32768", "MALLOC_TRIM_THRESHOLD_": "32768",
             "MALLOC_TOP_PAD_": "0"}
STEP = 0.01

POOL = ["Zoom", "Firefox", "OBS", "Teams", "Ünïcode Ápp", "kwin_wayland"]
CLASSES = ["Stream/Input/Audio", "Stream/Output/Video", "Stream/Input/Video",
           "Audio/Source", "Video/Source"]
NIGHT = {"available": True, "enabled": True, "running": True, "inhibited": False,
         "currentTemperature": 4000}


class Failure(Exception):
    pass


def until(what, check, limit=20):
    end = time.monotonic() + limit
    while True:
        value = check()
        if value:
            return value
        if time.monotonic() > end:
            raise Failure(f"timed out waiting for {what}")
        time.sleep(STEP)


class Processes:
    """Everything that is started here; it also dies if this tool is killed."""

    def __init__(self):
        self.running = []

    def start(self, args, **options):
        process = subprocess.Popen(["/usr/bin/setpriv", "--pdeathsig", "KILL", *args], **options)
        self.running.append(process)
        return process

    def stop(self, process):
        process.kill()
        process.wait()
        self.running.remove(process)

    def stop_all(self):
        # Newest first, so the agent goes before its buses; asked to stop, it
        # takes pw-dump with it.
        for process in reversed(list(self.running)):
            process.terminate()
            try:
                process.wait(5)
            except subprocess.TimeoutExpired:
                pass
            self.stop(process)


def stop_pw_dump(directory):
    """Ends what an agent that did not stop it has left behind."""
    try:
        starts = (directory / "starts").read_text().splitlines()
    except OSError:
        return
    for line in starts:
        pid = json.loads(line)["pid"]
        try:
            # Only if the number still belongs to our pw-dump.
            if os.fsencode(directory) in Path(f"/proc/{pid}/cmdline").read_bytes():
                os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


class Fake:
    """One fake service, see agent/tests/fake/services.py."""

    def __init__(self, processes, role, address, values):
        self.processes, self.role, self.address = processes, role, address
        self.values = dict(values)
        self.start()

    def start(self):
        self.process = self.processes.start(
            ["/usr/bin/python3", "-I", "-W", "ignore::DeprecationWarning",
             str(FAKES / "services.py"), self.role, self.address,
             json.dumps({"values": self.values})],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.reply()

    def restart(self):
        self.processes.stop(self.process)
        self.process.stdin.close()
        self.process.stdout.close()
        self.start()

    def reply(self):
        if not select.select([self.process.stdout], [], [], 20)[0]:
            raise Failure(f"the fake {self.role} does not answer")
        line = self.process.stdout.readline()
        if not line:
            raise Failure(f"the fake {self.role} has ended")
        return json.loads(line)

    def send(self, **command):
        self.process.stdin.write(json.dumps(command) + "\n")
        self.process.stdin.flush()
        return self.reply()

    def set(self, **values):
        self.values.update(values)
        self.send(do="set", values=values)

    def burst(self, name, values):
        """One signal per value, as fast as they can be sent."""
        self.values[name] = values[-1]
        self.send(do="burst", name=name, values=values, seconds=0)


def node(ident, media_class, app, media="", state="running", client=None):
    props = {"media.class": media_class, "application.name": app, "media.name": media,
             "node.name": f"node-{ident}", "node.description": f"Device {ident % 3}"}
    if client is not None:
        props["client.id"] = client
        del props["application.name"]
    return {"id": ident, "type": "PipeWire:Interface:Node",
            "info": {"state": state, "props": props}}


def client(ident, app):
    return {"id": ident, "type": "PipeWire:Interface:Client",
            "info": {"props": {"application.name": app}}}


class PipeWire:
    """Documents for the fake pw-dump, which forwards what comes through a FIFO."""

    def __init__(self, directory):
        directory.mkdir()
        (directory / "pw-dump").symlink_to(FAKES / "pw-dump")
        (directory / "behaviour.py").write_text(
            "with open(path('feed')) as feed:\n"
            "    for line in feed:\n"
            "        write(line)\n")
        os.mkfifo(directory / "feed")
        self.program = directory / "pw-dump"
        self.path = directory / "feed"
        self.feed = None
        self.nodes, self.clients, self.noise = set(), set(), set()
        self.pending = []

    def open(self):
        def reader():
            try:
                return os.open(self.path, os.O_WRONLY | os.O_NONBLOCK)
            except OSError:
                return None
        descriptor = until("pw-dump to start", reader)
        os.set_blocking(descriptor, True)
        self.feed = os.fdopen(descriptor, "w", encoding="utf-8")

    def emit(self, *objects):
        self.pending.append(json.dumps(list(objects), ensure_ascii=False) + "\n")

    def flush(self):
        self.feed.write("".join(self.pending))
        self.feed.flush()
        self.pending.clear()

    def change(self, random):
        """One document: a node or client is added, changed or removed."""
        kind = random.random()
        if kind < 0.25:  # playback: nothing of it is listed
            ident = random.randrange(500, 520)
            if ident in self.noise and random.random() < 0.4:
                self.noise.remove(ident)
                self.emit({"id": ident, "info": None}, {"id": ident + 100, "info": None})
            else:
                self.noise.add(ident)
                self.emit(client(ident + 100, "Player"),
                          node(ident, random.choice(["Stream/Output/Audio", "Audio/Sink"]),
                               "Player", f"song {random.randrange(1000)}",
                               random.choice(["running", "idle"]), client=ident + 100))
        elif kind < 0.40:  # clients come and go
            ident = random.randrange(1000, 1030)
            if ident in self.clients and random.random() < 0.5:
                self.clients.remove(ident)
                self.emit({"id": ident, "info": None})
            else:
                self.clients.add(ident)
                self.emit(client(ident, f"{random.choice(POOL)} {random.randrange(50)}"))
        else:
            ident = random.randrange(100, 140)
            if ident in self.nodes and random.random() < 0.35:
                self.nodes.remove(ident)
                self.emit({"id": ident, "info": None})
            else:
                self.nodes.add(ident)
                owner = random.randrange(1000, 1030) if random.random() < 0.5 else None
                self.emit(node(ident, random.choice(CLASSES), random.choice(POOL),
                               f"media {random.randrange(1000)}",
                               "running" if random.random() < 0.85 else "suspended", owner))

    def marker(self, text):
        self.emit(node(50, "Stream/Input/Audio", "Marker", text))

    def clear(self):
        everything = sorted(self.nodes | self.clients | self.noise
                            | {ident + 100 for ident in self.noise})
        self.emit(*({"id": ident, "info": None} for ident in everything))
        self.nodes.clear()
        self.clients.clear()
        self.noise.clear()


class Cameras:
    """Temporary device nodes and the processes that hold them."""

    def __init__(self, root):
        self.dev, self.proc = root / "dev", root / "proc"
        self.dev.mkdir()
        self.proc.mkdir()
        self.holders = {}
        for number in range(4):
            (self.dev / f"video{number}").touch()

    def touch(self, number):
        with open(self.dev / f"video{number}", "rb"):
            pass

    def hold(self, pid, comm, number):
        directory = self.proc / str(pid)
        (directory / "fd").mkdir(parents=True)
        (directory / "comm").write_text(comm + "\n")
        (directory / "fd/3").symlink_to(self.dev / f"video{number}")
        self.holders[pid] = number
        self.touch(number)

    def release(self, pid):
        number = self.holders.pop(pid)
        shutil.rmtree(self.proc / str(pid))
        self.touch(number)

    def change(self, random):
        pid = random.randrange(100, 106)
        if pid in self.holders:
            self.release(pid)
        else:
            self.hold(pid, f"app{pid}", random.randrange(4))

    def replug(self):
        path = self.dev / "video3"
        path.unlink()
        path.touch()

    def clear(self):
        for pid in list(self.holders):
            self.release(pid)


class Bus:
    def __init__(self, processes, directory, name):
        config = directory / f"{name}.conf"
        config.write_text(
            f"<busconfig><type>session</type><listen>unix:path={directory / name}</listen>"
            "<auth>EXTERNAL</auth><policy context='default'>"
            "<allow send_destination='*' eavesdrop='true'/><allow eavesdrop='true'/>"
            "<allow own='*'/></policy></busconfig>")
        daemon = processes.start(
            ["/usr/bin/dbus-daemon", f"--config-file={config}", "--nofork", "--print-address=1"],
            stdout=subprocess.PIPE, text=True)
        self.address = daemon.stdout.readline().strip()
        self.connection = Gio.DBusConnection.new_for_address_sync(
            self.address,
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
            | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)

    def call(self, name, path, interface, method, arguments=None):
        return self.connection.call_sync(name, path, interface, method, arguments, None,
                                         Gio.DBusCallFlags.NONE, 10000, None).unpack()

    def daemon(self, interface, method, arguments=None):
        return self.call("org.freedesktop.DBus", "/org/freedesktop/DBus", interface, method,
                         arguments)

    def match_rules(self, pid):
        rules = 0
        for name in self.daemon("org.freedesktop.DBus", "ListNames")[0]:
            if not name.startswith(":"):
                continue
            argument = GLib.Variant("(s)", (name,))
            try:
                owner = self.daemon("org.freedesktop.DBus", "GetConnectionUnixProcessID", argument)
            except GLib.Error:
                continue
            if owner[0] == pid:
                stats = self.daemon("org.freedesktop.DBus.Debug.Stats", "GetConnectionStats",
                                    argument)[0]
                rules += stats["MatchRules"]
        return rules


class Soak:
    def __init__(self, agent, root, processes):
        self.root, self.processes = root, processes
        self.random = random.Random(1)
        self.changes = self.batches = self.asked = self.answered = 0
        self.errors = []

        run = root / "run"
        run.mkdir()
        self.socket = socket.socket(socket.AF_UNIX)  # says that PipeWire runs
        self.socket.bind(str(run / "pipewire-0"))
        self.socket.listen()
        self.session = Bus(processes, root, "session")
        self.system = Bus(processes, root, "system")
        self.pipewire = PipeWire(root / "pw")
        self.cameras = Cameras(root)
        self.power = Fake(processes, "powerdevil", self.session.address,
                          {"ActiveInhibitions": []})
        self.night = Fake(processes, "nightlight", self.session.address, NIGHT)
        self.geoclue = Fake(processes, "geoclue", self.system.address, {"InUse": False})

        self.log = root / "agent.log"
        environment = {"PATH": "/usr/bin:/bin", "HOME": str(root), "XDG_RUNTIME_DIR": str(run),
                       "DBUS_SESSION_BUS_ADDRESS": self.session.address,
                       "DBUS_SYSTEM_BUS_ADDRESS": self.system.address}
        with open(self.log, "wb") as log:
            self.agent = processes.start(
                [agent, "--proc-root", str(self.cameras.proc), "--dev-root", str(self.cameras.dev),
                 "--pw-dump", str(self.pipewire.program)],
                env=environment, stderr=log)
        self.pipewire.open()
        self.pipewire.marker("start")
        self.pipewire.flush()
        until("Ready", self.ready)

    def get(self, name):
        arguments = GLib.Variant("(ss)", (INTERFACE, name))
        return self.session.call(AGENT_NAME, OBJECT, "org.freedesktop.DBus.Properties", "Get",
                                 arguments)[0]

    def ready(self):
        if self.agent.poll() is not None:
            raise Failure(f"the agent ended with {self.agent.returncode}")
        try:
            return self.get("Ready")
        except GLib.Error:
            return False

    def state(self):
        return json.loads(self.get("State"))

    def refresh(self):
        def done(connection, result):
            try:
                connection.call_finish(result)
                self.answered += 1
            except GLib.Error as error:
                self.errors.append(f"Refresh: {error.message}")

        self.asked += 1
        self.session.connection.call(AGENT_NAME, OBJECT, INTERFACE, "Refresh", None, None,
                                     Gio.DBusCallFlags.NONE, 10000, None, done)

    def dispatch(self):
        while GLib.MainContext.default().iteration(False):
            pass
        if self.errors:
            raise Failure(self.errors[0])
        return True

    def batch(self, size):
        """About `size` changes, then a wait until the agent shows the last."""
        random = self.random
        self.batches += 1
        signals = size // 10
        for _ in range(size * 6 // 10):
            self.pipewire.change(random)
        self.pipewire.flush()
        self.night.burst("currentTemperature",
                         [random.randrange(2000, 6000) for _ in range(signals)])
        self.refresh()
        self.power.burst("ActiveInhibitions",
                         [[["sleep", random.choice(POOL), f"reason {random.randrange(100)}",
                            "block", 1]] for _ in range(signals)])
        self.geoclue.burst("InUse", [random.random() < 0.5 for _ in range(signals // 2)])
        for _ in range(signals * 3 // 2):
            self.cameras.change(random)
        self.night.send(do="invalidate", values={"enabled": True})
        self.refresh()
        owner = (self.power, self.night, self.geoclue)[self.batches % 3]
        owner.send(do="reown")
        if self.batches % 5 == 0:
            (self.power, self.night, self.geoclue)[self.batches // 5 % 3].restart()
            self.cameras.replug()
        self.changes += size * 6 // 10 + signals * 2 + signals // 2 + signals * 3 // 2 + 4

        temperature = 10000 + self.batches
        self.night.set(currentTemperature=temperature)
        marker = f"batch {self.batches}"
        self.pipewire.marker(marker)
        self.pipewire.flush()

        def caught_up():
            self.dispatch()
            state = self.state()
            return (state["nightLight"]["temperature"] == temperature
                    and any(s["detail"] == marker for s in state["services"]))

        until(f"the agent to follow batch {self.batches}", caught_up)

    def expected(self, phase):
        def entry(ident, category, label, app, detail, color):
            return {"id": ident, "category": category, "categoryLabel": label, "appName": app,
                    "detail": detail, "color": color, "active": True}

        return {
            "ok": True, "dotCategory": "camera", "dotColor": "#30D158",
            "pillLabel": "System Services (4)", "activeCount": 4,
            "nightLight": {"available": True, "enabled": True, "running": True,
                           "inhibited": False, "temperature": 3000 + phase},
            "services": [
                entry("pw:microphone:Marker", "microphone", "Microphone", "Marker",
                      f"phase {phase}", "#FF9F0A"),
                entry("v4l2:cheese", "camera", "Camera", "cheese",
                      str(self.cameras.dev / "video0"), "#30D158"),
                entry("inh:sleep:vlc", "inhibition", "Preventing Sleep", "vlc",
                      f"phase {phase} (sleep)", "#0A84FF"),
                entry("geoclue:inuse", "location", "Location Services", "Location Services",
                      "GeoClue2 active", "#0A84FF"),
            ],
        }

    def settle(self, phase):
        self.pipewire.clear()
        self.pipewire.marker(f"phase {phase}")
        self.pipewire.flush()
        self.cameras.clear()
        self.cameras.hold(200, "cheese", 0)
        self.power.set(ActiveInhibitions=[["sleep", "vlc", f"phase {phase}", "block", 1]])
        self.night.set(**{**NIGHT, "currentTemperature": 3000 + phase})
        self.geoclue.set(InUse=True)
        self.refresh()
        until("every Refresh to return",
              lambda: self.dispatch() and self.answered == self.asked)
        expected = self.expected(phase)
        try:
            until("the final state", lambda: self.state() == expected, limit=10)
            until("LastError to be empty", lambda: self.get("LastError") == "", limit=10)
        except Failure as failure:
            raise Failure(f"{failure}: State {json.dumps(self.state(), ensure_ascii=False)}, "
                          f"LastError {self.get('LastError')!r}") from None
        self.cameras.release(200)

    def threads(self):
        return len(os.listdir(f"/proc/{self.agent.pid}/task"))

    def sample(self):
        # Idle: the threads for blocking work leave after 10 s without any.
        # The second one that stays is that of the history.
        time.sleep(1)
        try:
            until("two threads", lambda: self.threads() == 2, limit=15)
        except Failure:
            pass  # the count is compared all the same
        pid = self.agent.pid
        memory = 0
        for line in Path(f"/proc/{pid}/smaps_rollup").read_text().splitlines():
            if line.startswith(("Private_Dirty:", "Swap:")):
                memory += int(line.split()[1])
        watches = 0
        for entry in os.listdir(f"/proc/{pid}/fdinfo"):
            try:
                info = Path(f"/proc/{pid}/fdinfo/{entry}").read_text()
            except OSError:
                continue
            watches += sum(line.startswith("inotify ") for line in info.splitlines())
        return {"memory_kB": memory,
                "files": len(os.listdir(f"/proc/{pid}/fd")),
                "threads": self.threads(),
                "watches": watches,
                "session_rules": self.session.match_rules(pid),
                "system_rules": self.system.match_rules(pid)}


def write_back(path):
    """Until a freshly built program is on disk, its pages count as
    Private_Dirty: megabytes that would hide a leak."""
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def run(agent, total, root, processes):
    write_back(agent)
    started = time.monotonic()
    soak = Soak(agent, root, processes)
    samples = []
    for phase, target in enumerate((total // 10, total), start=1):
        while soak.changes < target:
            soak.batch(min(BATCH, max(20, target - soak.changes)))
        soak.settle(phase)
        sample = soak.sample()
        samples.append(sample)
        counts = " ".join(f"{name}={value}" for name, value in sample.items())
        print(f"after {soak.changes} changes ({time.monotonic() - started:.0f} s, "
              f"{soak.asked} Refresh): state=ok {counts}", flush=True)
    first, last = samples
    grown = [f"{name} {first[name]} -> {last[name]}" for name in first
             if name != "memory_kB" and last[name] > first[name]]
    memory = last["memory_kB"] - first["memory_kB"]
    if memory >= MEMORY_LIMIT:
        grown.insert(0, f"memory grew by {memory} kB")
    if grown:
        raise Failure(", ".join(grown))
    print(f"PASS: memory grew by {memory} kB, no count grew")


class History:
    """The notification history under a flood of messages."""

    def __init__(self, agent, root, processes):
        self.root = root
        self.random = random.Random(1)
        run = root / "run"
        run.mkdir()
        self.session = Bus(processes, root, "session")
        self.plasma = Fake(processes, "plasma", self.session.address, {})
        self.log = root / "agent.log"
        environment = {"PATH": "/usr/bin:/bin", "HOME": str(root), "XDG_RUNTIME_DIR": str(run),
                       "DBUS_SESSION_BUS_ADDRESS": self.session.address,
                       "DBUS_SYSTEM_BUS_ADDRESS": self.session.address, **ALLOCATOR}
        with open(self.log, "wb") as log:
            self.agent = processes.start(
                [agent, "--proc-root", str(root / "proc"), "--dev-root", str(root / "dev"),
                 "--pw-dump", "/usr/bin/true", "--history-dir", str(root / "history"),
                 "--plasma-config", str(root / "config")],
                env=environment, stderr=log)
        until("Ready", self.ready)
        self.number = self.sent = self.markers = self.replaced = self.closed = 0

    def get(self, name):
        arguments = GLib.Variant("(ss)", (HISTORY_INTERFACE, name))
        return self.session.call(AGENT_NAME, HISTORY_OBJECT, "org.freedesktop.DBus.Properties",
                                 "Get", arguments)[0]

    def call(self, method, arguments=None):
        return self.session.call(AGENT_NAME, HISTORY_OBJECT, HISTORY_INTERFACE, method,
                                 arguments)

    def ready(self):
        if self.agent.poll() is not None:
            raise Failure(f"the agent ended with {self.agent.returncode}")
        try:
            return self.get("Ready")
        except GLib.Error:
            return False

    def message(self):
        """One notification: new, or a new version of a recent one, at times
        closed again right away. Half are replacements or closed."""
        random = self.random
        kind = random.random()
        message = {"app": f"App {random.randrange(40)}",
                   "summary": f"title {random.randrange(10_000)}",
                   "body": "word <b>bold</b> & " * random.choice([1, 5, 20, 20, 250]),
                   "hints": {"urgency": random.randrange(3)}}
        if kind < 0.25 and self.number:
            message["id"] = message["replaces"] = random.randrange(
                max(1, self.number - 50), self.number + 1)
            self.replaced += 1
        else:
            self.number += 1
            message["id"] = self.number
            if kind > 0.75:
                message["close"] = True
                self.closed += 1
        return message

    def batch(self, size):
        messages = [self.message() for _ in range(size)]
        self.sent += size
        self.markers += 1
        self.number += 1
        marker = f"batch {self.markers}"
        messages.append({"id": self.number, "app": "Marker", "summary": marker})
        self.plasma.send(do="notify", messages=messages)

        def caught_up():
            arguments = GLib.Variant("(sttbbu)", ("Marker\n", 0, 0, False, False, 1))
            try:
                page = json.loads(self.call("ListMessages", arguments)[0])
            except GLib.Error as error:
                if "Error.Busy" in error.message:
                    return False
                raise
            return [m["summary"] for m in page["messages"]] == [marker]

        until(f"the agent to store batch {self.markers}", caught_up)
        # What the Center does: read, delete, clear and take back.
        app = f"App {self.random.randrange(40)}\n"
        groups = json.loads(self.call("ListGroups", GLib.Variant("(u)", (500,)))[0])
        page = json.loads(self.call("ListMessages", GLib.Variant(
            "(sttbbu)", (app, 0, 0, False, False, 50)))[0])
        if page["messages"]:
            self.call("Delete", GLib.Variant("(t)", (page["messages"][0]["id"],)))
        token = self.call("DeleteGroup", GLib.Variant("(s)", (app,)))[0]
        if token and self.markers % 2:
            self.call("Undo", GLib.Variant("(t)", (token,)))
        if self.markers % 20 == 0:
            token = self.call("DeleteAll")[0]
            self.call("Undo", GLib.Variant("(t)", (token,)))
        return groups["messages"]

    def status(self, name):
        for line in Path(f"/proc/{self.agent.pid}/status").read_text().splitlines():
            if line.startswith(name + ":"):
                return int(line.split()[1])
        raise Failure(f"no {name}")

    def threads(self):
        return len(os.listdir(f"/proc/{self.agent.pid}/task"))

    def ticks(self):
        fields = Path(f"/proc/{self.agent.pid}/stat").read_text().rpartition(") ")[2].split()
        return int(fields[11]) + int(fields[12])

    def switches(self):
        """How often a thread of the agent went to sleep, so was woken before."""
        total = 0
        for task in os.listdir(f"/proc/{self.agent.pid}/task"):
            text = Path(f"/proc/{self.agent.pid}/task/{task}/status").read_text()
            for line in text.splitlines():
                if line.startswith("voluntary_ctxt_switches:"):
                    total += int(line.split()[1])
        return total

    def wal(self):
        try:
            return (self.root / "history/history.db-wal").stat().st_size
        except FileNotFoundError:
            return 0

    def sample(self):
        # Past the Undo time, the settling and the threads for blocking work.
        time.sleep(8)
        # Nothing that was deleted may stay in the WAL; it is emptied at the
        # latest 30 s after the first change.
        until("an empty WAL", lambda: self.wal() == 0, limit=45)
        # A thread for blocking work leaves 10 s after its last; soon after the
        # start, the restarts of the fake pw-dump keep one busy for 25 s.
        until("two threads", lambda: self.threads() == 2, limit=30)
        memory = 0
        for line in Path(f"/proc/{self.agent.pid}/smaps_rollup").read_text().splitlines():
            if line.startswith(("Private_Dirty:", "Swap:")):
                memory += int(line.split()[1])
        files = {p.name: p.stat().st_size for p in (self.root / "history").iterdir()}
        return {"memory_kB": memory, "rss_kB": self.status("VmRSS"),
                "peak_rss_kB": self.status("VmHWM"), "messages": self.get("Messages"),
                "database_B": sum(files.values()), "wal_B": files.get("history.db-wal", 0),
                "files": len(os.listdir(f"/proc/{self.agent.pid}/fd")),
                "threads": self.threads()}


def run_history(agent, total, root, processes):
    write_back(agent)
    started = time.monotonic()
    soak = History(agent, root, processes)
    samples = []
    for part in range(1, 2 * HISTORY_SAMPLES + 1):
        target = total * part // (2 * HISTORY_SAMPLES)
        while soak.sent < target:
            soak.batch(min(HISTORY_BATCH, target - soak.sent))
        sample = soak.sample()
        samples.append(sample)
        counts = " ".join(f"{name}={value}" for name, value in sample.items())
        print(f"after {soak.sent} notifications ({soak.replaced} replaced, {soak.closed} closed, "
              f"{time.monotonic() - started:.0f} s): {counts}", flush=True)
    ticks, switches = soak.ticks(), soak.switches()
    time.sleep(10)
    ticks, switches = soak.ticks() - ticks, soak.switches() - switches
    wal = soak.wal()
    print(f"10 s of silence: {ticks} clock ticks, {switches} voluntary context switches, "
          f"WAL {wal} B")
    if soak.get("LastError"):
        raise Failure(f"LastError {soak.get('LastError')!r}")
    first, last = samples[0], samples[-1]
    failures = []
    for name, limit in (("rss_kB", RSS_LIMIT), ("peak_rss_kB", RSS_LIMIT),
                        ("database_B", DATABASE_LIMIT), ("messages", 5000)):
        most = max(sample[name] for sample in samples)
        if most > limit:
            failures.append(f"{name} is {most}, over {limit}")
    # The lowest of several: what the allocator holds on to comes and goes,
    # what leaks stays in all of them.
    lowest = [min(sample["memory_kB"] for sample in half)
              for half in (samples[:HISTORY_SAMPLES], samples[HISTORY_SAMPLES:])]
    growth = lowest[1] - lowest[0]
    if growth >= HISTORY_MEMORY_LIMIT:
        failures.append(f"memory grew by {growth} kB in the second half")
    if last["files"] > first["files"]:
        failures.append(f"files {first['files']} -> {last['files']}")
    if ticks > 1:
        failures.append(f"{ticks} clock ticks while idle")
    if wal:
        failures.append(f"the WAL holds {wal} B")
    if failures:
        raise Failure(", ".join(failures))
    print(f"PASS: memory grew by {growth} kB in the second half")


def too_long(*_):
    raise Failure(f"not done after {LIMIT} s")


def stop(*_):
    # Once: a second signal must not cut the cleanup short.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("agent", help="the macosglass-agent binary")
    parser.add_argument("--changes", type=int, default=100_000, metavar="N")
    parser.add_argument("--history", action="store_true",
                        help="soak the notification history instead")
    parser.add_argument("--messages", type=int, default=50_000, metavar="N")
    arguments = parser.parse_args()
    if arguments.changes < 1000:
        parser.error("--changes must be at least 1000")

    root = Path(os.path.realpath(tempfile.mkdtemp(prefix="mga-soak-")))
    processes = Processes()
    signal.signal(signal.SIGALRM, too_long)
    signal.signal(signal.SIGTERM, stop)
    signal.alarm(LIMIT)
    try:
        agent = os.path.abspath(arguments.agent)
        if arguments.history:
            run_history(agent, arguments.messages, root, processes)
        else:
            run(agent, arguments.changes, root, processes)
        return 0
    except (Failure, GLib.Error, OSError) as error:
        print(f"FAIL: {error}")
        log = root / "agent.log"
        if log.exists() and log.stat().st_size:
            print(log.read_text(errors="replace")[-2000:], file=sys.stderr)
        return 1
    finally:
        signal.alarm(0)
        processes.stop_all()
        stop_pw_dump(root / "pw")
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
