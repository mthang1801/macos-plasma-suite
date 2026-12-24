#!/usr/bin/python3
"""The agent's Audio1 against audio_bridge.py on a real, private PipeWire.

    tests/agent/audio_parity.py AGENT             the same document after every step
    tests/agent/audio_parity.py AGENT --time      a volume step through each, 20 times
    tests/agent/audio_parity.py AGENT --soak N    N volume changes and 4 N changes in the trash: memory

PipeWire, WirePlumber, pipewire-pulse, the session bus and the agent run in a bwrap sandbox with an empty
/run, /tmp and home, without sound devices and without the network: the real audio cannot be reached. The
script checks that too, and stops when there is any server before it has started its own.
"""

import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

from gi.repository import Gio, GLib

REPOSITORY = Path(__file__).resolve().parents[2]
BRIDGE = REPOSITORY / "plasmoids/controlcenter/contents/code/audio_bridge.py"
NAME, OBJECT, INTERFACE = "org.macosglass.Agent", "/org/macosglass/Agent/Audio", "org.macosglass.Agent.Audio1"
DOCK = ("/org/macosglass/Agent/Dock", "org.macosglass.Agent.Dock1")
INSIDE = "AUDIO_PARITY_INSIDE"
MEMORY_LIMIT = 1024  # kB


def enter(arguments):
    """Runs this script again in the sandbox."""
    runtime = f"/run/user/{os.getuid()}"
    os.execvp("bwrap", [
        "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/run", "--tmpfs", "/tmp",
        "--dir", runtime, "--dir", "/tmp/home", "--unshare-all", "--die-with-parent", "--clearenv",
        "--setenv", "PATH", "/usr/bin:/bin", "--setenv", "HOME", "/tmp/home", "--setenv", "LANG", "C.UTF-8",
        "--setenv", "XDG_RUNTIME_DIR", runtime, "--setenv", INSIDE, "1",
        "dbus-run-session", "--", "/usr/bin/python3", "-B", os.path.abspath(__file__), *arguments])


def until(what, check, limit=10.0):
    end = time.monotonic() + limit
    while True:
        value = check()
        if value:
            return value
        if time.monotonic() > end:
            sys.exit(f"FAIL  timed out waiting for {what}")
        time.sleep(0.01)


def run(*command):
    return subprocess.run(command, capture_output=True, text=True, timeout=10, check=False)


def start(*command):
    return subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def sinks():
    found = run("pactl", "--format=json", "list", "sinks")
    return {s["name"]: s for s in json.loads(found.stdout or "[]")} if found.returncode == 0 else {}


def bridge(*arguments):
    return json.loads(run("/usr/bin/python3", "-B", str(BRIDGE), *arguments).stdout)


class Agent:
    def __init__(self, program):
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.process = subprocess.Popen([program], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        until("the agent", lambda: self.get(OBJECT, INTERFACE, "Ready"))

    def get(self, path, interface, name):
        try:
            return self.bus.call_sync(NAME, path, "org.freedesktop.DBus.Properties", "Get",
                                      GLib.Variant("(ss)", (interface, name)), None, 0, 5000).unpack()[0]
        except GLib.Error:
            return None

    def state(self):
        return json.loads(self.get(OBJECT, INTERFACE, "State"))

    def call(self, method, arguments=None):
        answer = self.bus.call_sync(NAME, OBJECT, INTERFACE, method, arguments, None, 0, 10000).unpack()[0]
        return json.loads(answer)

    def memory(self):
        text = Path(f"/proc/{self.process.pid}/smaps_rollup").read_text(encoding="ascii")
        rows = dict(line.split(":", 1) for line in text.splitlines()[1:])
        return sum(int(rows[k].split()[0]) for k in ("Private_Dirty", "Swap"))


def parity(agent, servers):
    failed = []

    def same(what):
        """State follows by itself, without a question."""
        end = time.monotonic() + 5
        while (shown := agent.state()) != (told := bridge("status")) and time.monotonic() < end:
            time.sleep(0.05)
        print(("PASS" if shown == told else "FAIL"), "", what)
        if shown != told:
            print("      agent:", shown, "\n      python:", told)
            failed.append(what)
        return shown

    def expect(what, good):
        print(("PASS" if good else "FAIL"), "", what)
        if not good:
            failed.append(what)

    same("two sinks")
    for volume in ("35%", "0%", "100%", "130%", "7%"):
        run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", volume)
        same(f"volume {volume}")
    run("pactl", "set-sink-volume", "@DEFAULT_SINK@", "20%", "70%")
    same("unequal channels")
    run("pactl", "set-sink-mute", "@DEFAULT_SINK@", "1")
    expect("muted is shown", same("mute")["muted"] is True)
    run("pactl", "set-sink-mute", "@DEFAULT_SINK@", "0")
    same("unmute")
    run("pactl", "set-source-mute", "@DEFAULT_SOURCE@", "1")
    same("microphone muted")
    other = next(s["name"] for s in agent.state()["sinks"] if not s["active"])
    run("pactl", "set-default-sink", other)
    expect("the other sink is active", same("default sink")["defaultSink"] == other)

    for method, arguments, action in (
            ("SetVolume", GLib.Variant("(u)", (42,)), ("set-volume", "42")),
            ("SetVolume", GLib.Variant("(u)", (300,)), ("set-volume", "300")),
            ("ToggleMute", None, ("toggle-mute",)), ("ToggleMicMute", None, ("toggle-mic",)),
            ("SetSink", GLib.Variant("(s)", (other,)), ("set-sink", other))):
        run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "50%")
        answered = agent.call(method, arguments)
        expect(f"{method} answers with the new state", answered == bridge("status"))
        # The same action through Python from the same start gives the same state.
        if method.startswith("Toggle"):
            agent.call(method)
        run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "50%")
        expect(f"{method} does what {action[0]} does", bridge(*action) == answered)
        same(f"after {action[0]}")

    ident = run("pactl", "load-module", "module-null-sink", "sink_name=third").stdout.strip()
    expect("a new sink is listed", len(same("a third sink")["sinks"]) == 3)
    run("pactl", "set-default-sink", "third")
    same("the third is the default")
    run("pactl", "unload-module", ident)
    expect("a removed sink is gone", len(same("default sink removed")["sinks"]) == 2)

    servers["wireplumber"].terminate()
    servers["wireplumber"].wait()
    time.sleep(0.5)
    servers["wireplumber"] = start("wireplumber")
    until("wireplumber", lambda: run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@").returncode == 0)
    same("WirePlumber restarted")
    run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "61%")
    same("volume after that")
    return not failed


def timing(agent):
    def measure(action):
        taken = []
        for step in range(20):
            begin = time.monotonic()
            action(30 + step)
            taken.append((time.monotonic() - begin) * 1000)
        return f"median {statistics.median(taken):.0f} ms, slowest {max(taken):.0f} ms"

    print("python set-volume:", measure(lambda v: bridge("set-volume", str(v))))
    print("agent SetVolume:  ", measure(lambda v: agent.call("SetVolume", GLib.Variant("(u)", (v,)))))
    print("wpctl alone:      ", measure(lambda v: run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{v}%")))
    return True


def soak(agent, changes):
    files = Path("/tmp/home/.local/share/Trash/files")
    files.mkdir(parents=True)

    def work(count):
        for step in range(count):
            volume = step % 100
            if step % 5 == 0:
                agent.call("SetVolume", GLib.Variant("(u)", (volume,)))
            else:
                # From outside, as by a volume key: only the trigger sees it.
                run("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{volume}%")
            for name in ("a", "b"):
                (files / name).write_text("")
                (files / name).unlink()

    def settle():
        (files / "last").write_text("")
        until("the count", lambda: agent.get(*DOCK, "TrashCount") == 1)
        until("the state", lambda: agent.state() == bridge("status"))
        (files / "last").unlink()
        until("the count", lambda: agent.get(*DOCK, "TrashCount") == 0)
        time.sleep(1)
        return min(agent.memory() for _ in range(3))

    work(changes // 5)
    first = settle()
    half = settle()
    work(changes - changes // 5)
    last = settle()
    threads = len(os.listdir(f"/proc/{agent.process.pid}/task"))
    grown = last - min(first, half)
    good = grown <= MEMORY_LIMIT
    print(f"{'PASS' if good else 'FAIL'}  {changes} volume changes, {changes * 4} changes in the trash:"
          f" {first}, {half} -> {last} kB private, {threads} threads")
    return good


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("agent", type=os.path.abspath)
    parser.add_argument("--time", action="store_true")
    parser.add_argument("--soak", type=int)
    options = parser.parse_args()
    if os.environ.get(INSIDE) != "1":
        if not shutil.which("bwrap"):
            sys.exit("bwrap is needed")
        enter([options.agent, *sys.argv[2:]])
    runtime = Path(os.environ["XDG_RUNTIME_DIR"])
    if list(runtime.glob("pipewire*")) or (runtime / "pulse").exists() or run("wpctl", "status").returncode == 0:
        sys.exit("there is an audio server already: this is not the sandbox")

    servers = {name: start(name) for name in ("pipewire", "wireplumber", "pipewire-pulse")}
    until("pipewire-pulse", lambda: run("pactl", "info").returncode == 0)
    for name in ("first", "second"):
        run("pactl", "load-module", "module-null-sink", f"sink_name={name}", f"sink_properties=device.description=The-{name}")
    until("the sinks", lambda: len(sinks()) >= 2)
    until("a default sink", lambda: run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@").returncode == 0)
    agent = Agent(options.agent)
    try:
        good = timing(agent) if options.time else soak(agent, options.soak) if options.soak else parity(agent, servers)
        if agent.process.poll() is not None:
            print("FAIL  the agent has ended")
            good = False
    finally:
        for process in (agent.process, *servers.values()):
            process.terminate()
        for process in (agent.process, *servers.values()):
            process.wait(5)
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
