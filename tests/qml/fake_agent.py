#!/usr/bin/env python3
"""Fake org.macosglass.Agent for the tests. It only runs on a private session bus.

Usage: fake_agent.py CONTROL_DIR

CONTROL_DIR/agent.json  {"seq": 1, "ready": true, "state": "...", "get_delay_ms": 0,
                         "refresh": "reply"|"hang"|"error", "refresh_delay_ms": 0,
                         "registration": 0};
                        read at start and on SIGHUP. A new "registration" number makes the same
                        process release the name and own it again.
CONTROL_DIR/agent.pid   written once the bus name is owned
CONTROL_DIR/agent.seq   the "seq" of the control file last applied
CONTROL_DIR/agent.log   one line per event: "getall", "refresh" (the call), "replied" (its answer)

fake_agent.py --match-rules   prints the number of match rules on the bus, without its own
"""
import json
import os
import signal
import sys

from gi.repository import Gio, GLib

NAME = "org.macosglass.Agent"
PATH = "/org/macosglass/Agent/Services"
IFACE = "org.macosglass.Agent.Services1"
XML = f"""
<node>
  <interface name="{IFACE}">
    <property name="Ready" type="b" access="read"/>
    <property name="State" type="s" access="read"/>
    <property name="LastError" type="s" access="read"/>
    <method name="Refresh"/>
  </interface>
</node>
"""
MAX_LIFETIME_S = 90


def call_bus(bus, iface, method, args=None):
    return bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", iface, method,
                         args, None, Gio.DBusCallFlags.NONE, 2000, None).unpack()[0]


def private_bus():
    """The session bus, or exit: a fake agent on a desktop would feed the real applet."""
    address = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
    if not address or address.startswith("unix:path=/run/user/"):
        sys.exit("fake_agent: refusing to use the user's session bus; use dbus-run-session")
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    for desktop in ("org.kde.plasmashell", "org.kde.KWin"):
        if call_bus(bus, "org.freedesktop.DBus", "NameHasOwner", GLib.Variant("(s)", (desktop,))):
            sys.exit(f"fake_agent: {desktop} is on this bus, this is a real session")
    return bus


def write(path, text):
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


class FakeAgent:
    def __init__(self, bus, control_dir):
        self.bus = bus
        self.dir = control_dir
        self.control = {}
        self.reregister = None
        self.load()

    def load(self):
        with open(os.path.join(self.dir, "agent.json"), encoding="utf-8") as f:
            self.control = json.load(f)

    def values(self):
        return {
            "Ready": GLib.Variant("b", bool(self.control.get("ready", True))),
            "State": GLib.Variant("s", self.control.get("state", "")),
            "LastError": GLib.Variant("s", ""),
        }

    def reload(self):
        before = self.values()
        registration = self.control.get("registration", 0)
        self.load()
        changed = {k: v for k, v in self.values().items() if v != before[k]}
        if changed:
            self.bus.emit_signal(None, PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                 GLib.Variant("(sa{sv}as)", (IFACE, changed, [])))
        if self.control.get("registration", 0) != registration:
            self.reregister()  # acknowledged once the name is owned again
        else:
            self.ack()
        return GLib.SOURCE_CONTINUE

    def ack(self):
        write(os.path.join(self.dir, "agent.seq"), str(self.control.get("seq", 0)))

    def log(self, line):
        with open(os.path.join(self.dir, "agent.log"), "a", encoding="utf-8") as f:
            f.write(line + "\n")

    def answer_refresh(self, invocation, how):
        if how == "error":
            invocation.return_dbus_error(IFACE + ".Error", "a source failed")
        else:
            invocation.return_value(None)
        self.log("replied")

    def on_call(self, _bus, _sender, _path, iface, method, args, invocation):
        if iface == IFACE and method == "Refresh":
            self.log("refresh")
            how = self.control.get("refresh", "reply")
            delay = int(self.control.get("refresh_delay_ms", 0))
            if how != "hang" and delay > 0:
                GLib.timeout_add(delay, self.answer_refresh, invocation, how)
            elif how != "hang":
                self.answer_refresh(invocation, how)
            return
        # Without property closures GDBus hands org.freedesktop.DBus.Properties to us,
        # which lets a test delay the first read.
        if method == "GetAll":
            self.log("getall")
            reply = GLib.Variant("(a{sv})", (self.values(),))
        else:
            reply = GLib.Variant("(v)", (self.values()[args.unpack()[1]],))
        delay = int(self.control.get("get_delay_ms", 0))
        if delay > 0:
            GLib.timeout_add(delay, lambda: invocation.return_value(reply))
        else:
            invocation.return_value(reply)


def main():
    bus = private_bus()
    if sys.argv[1] == "--match-rules":
        rules = call_bus(bus, "org.freedesktop.DBus.Debug.Stats", "GetAllMatchRules")
        print(sum(len(r) for name, r in rules.items() if name != bus.get_unique_name()))
        return 0

    control_dir = sys.argv[1]
    agent = FakeAgent(bus, control_dir)
    node = Gio.DBusNodeInfo.new_for_xml(XML)
    bus.register_object(PATH, node.interfaces[0], agent.on_call, None, None)

    loop = GLib.MainLoop()
    failed = []

    def acquired(_bus, _name):
        agent.ack()
        write(os.path.join(control_dir, "agent.pid"), str(os.getpid()))

    def lost(_bus, _name):
        failed.append("name not owned")
        loop.quit()

    def own():
        return Gio.bus_own_name_on_connection(bus, NAME, Gio.BusNameOwnerFlags.DO_NOT_QUEUE, acquired, lost)

    owner = [own()]

    def reregister():
        Gio.bus_unown_name(owner[0])
        owner[0] = own()

    agent.reregister = reregister
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGHUP, agent.reload)
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, loop.quit)
    GLib.timeout_add_seconds(MAX_LIFETIME_S, loop.quit)
    bus.connect("closed", lambda *_: loop.quit())
    bus.set_exit_on_close(False)
    loop.run()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
