#!/usr/bin/env python3
"""Fake org.macosglass.Agent for the tests. It only runs on a private session bus.

Usage: fake_agent.py CONTROL_DIR
       fake_agent.py --history CONTROL_DIR
       fake_agent.py --objects CONTROL_DIR

CONTROL_DIR/agent.json  {"seq": 1, "ready": true, "state": "...", "get_delay_ms": 0,
                         "refresh": "reply"|"hang"|"error", "refresh_delay_ms": 0,
                         "registration": 0};
                        read at start and on SIGHUP. A new "registration" number makes the same
                        process release the name and own it again.
CONTROL_DIR/agent.pid   written once the bus name is owned
CONTROL_DIR/agent.seq   the "seq" of the control file last applied
CONTROL_DIR/agent.log   one line per event: "getall", "refresh" (the call), "replied" (its answer)

With --history it serves org.macosglass.Agent.History1 instead, from a store in memory that pages
and deletes like the agent's. CONTROL_DIR/agent.json then holds:
    "seq", "object" (false: an older agent without this object), "ready" (without it the agent takes
    its name not ready and says Ready a moment later, as the real one does), "days",
    "data": a new number replaces the store with "messages" (each a message of the agent) and
        "generate": {"app", "appName", "count", "timeMs"}, count messages, one a second apart,
    "hang": [method], "delay_ms": {method: ms}, "fail": {method: error name},
    "garbage": [method] (its text cannot be read), "undo": false (what Undo answers, instead of
    restoring), "old": true (an agent without Missing and Add), "clock_ms" (what Missing and Add
    take for now), "purge_ms" (after a Clear, 6000), "closed_kept_ms" (60000)
agent.log then has one line per call: the method and its arguments, as JSON; "getall" as above.
Missing is logged with its numbers, Add as [numbers, characters of its text], both again as
"Answered <method>" when the answer goes. A notification closed with reason 2 or 3 is deleted, as
by the agent, and logged as "Closed [number, reason]".
As the agent it remembers for a minute what it has lost, whatever Plasma still holds: the closed,
the deleted, the purged after a Clear ("Purged") and what was hidden when it last ended
(CONTROL_DIR/hidden.json). Missing and Add leave those out until a Notify with that number comes.

With --objects it serves org.macosglass.Agent.Audio1, .Dock1, .Menu1 and .Tools1. CONTROL_DIR/agent.json
then holds:
    "seq", "registration", "audio", "dock", "menu", "tools": the properties of each (absent: an older agent
        without it), "get_delay_ms",
    "replies": {method, or "method argument…": {"value": text, "error": D-Bus name, "hang": true,
        "die": true (it ends, without an answer), "delay_ms": 0}}
agent.log has one line per call: [method, arguments] as JSON; "getall" as above.

fake_agent.py --match-rules   prints the number of match rules on the bus, without its own
"""
import json
import os
import signal
import sys
import time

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

HISTORY_PATH = "/org/macosglass/Agent/History"
HISTORY_IFACE = "org.macosglass.Agent.History1"
HISTORY_XML = f"""
<node>
  <interface name="{HISTORY_IFACE}">
    <property name="Ready" type="b" access="read"/>
    <property name="LastError" type="s" access="read"/>
    <property name="RetentionDays" type="u" access="read"/>
    <property name="Messages" type="u" access="read"/>
    <method name="ListGroups"><arg type="u" direction="in"/><arg type="s" direction="out"/></method>
    <method name="ListMessages">
      <arg type="s" direction="in"/><arg type="t" direction="in"/><arg type="t" direction="in"/>
      <arg type="b" direction="in"/><arg type="b" direction="in"/><arg type="u" direction="in"/>
      <arg type="s" direction="out"/>
    </method>
    <method name="CountNewer">
      <arg type="t" direction="in"/><arg type="t" direction="in"/><arg type="u" direction="out"/>
    </method>
    <method name="Delete"><arg type="t" direction="in"/></method>
    <method name="DeleteGroup"><arg type="s" direction="in"/><arg type="t" direction="out"/></method>
    <method name="DeleteAll"><arg type="t" direction="out"/></method>
    <method name="Undo"><arg type="t" direction="in"/><arg type="b" direction="out"/></method>
    <method name="SetRetentionDays"><arg type="u" direction="in"/></method>
    <method name="Missing"><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
    <method name="Add"><arg type="s" direction="in"/><arg type="u" direction="out"/></method>
    <signal name="Changed"><arg type="u"/></signal>
  </interface>
</node>
"""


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


OBJECTS = {
    "audio": ("/org/macosglass/Agent/Audio", "org.macosglass.Agent.Audio1",
              {"Ready": "b", "State": "s", "LastError": "s"},
              {"Status": "", "SetVolume": "u", "ToggleMute": "", "ToggleMicMute": "", "SetSink": "s",
               "ToggleNightLight": ""}),
    "dock": ("/org/macosglass/Agent/Dock", "org.macosglass.Agent.Dock1",
             {"Ready": "b", "TrashCount": "u", "Program": "s", "LastError": "s"}, {}),
    "menu": ("/org/macosglass/Agent/Menu", "org.macosglass.Agent.Menu1", {"Ready": "b", "LastError": "s"},
             {"TopLevel": "ss", "SubMenu": "sss", "Trigger": "sss", "Search": "sssu", "FindSettings": "ss",
              "HoldView": "s", "ReleaseView": "s"}),
    "tools": ("/org/macosglass/Agent/Tools", "org.macosglass.Agent.Tools1",
              {"Ready": "b", "LastError": "s", "Program": "s"}, {}),
}
DEFAULTS = {"b": False, "s": "", "u": 0}
ALWAYS_READY = ("menu", "tools")
WITHOUT_ANSWER = ("HoldView", "ReleaseView")


class FakeObjects(FakeAgent):
    """Some objects, each with the properties and answers of the control file."""

    def register(self):
        for name, (path, iface, properties, methods) in OBJECTS.items():
            if name not in self.control:
                continue
            xml = "".join(f'<property name="{p}" type="{t}" access="read"/>' for p, t in properties.items())
            for method, arguments in methods.items():
                taken = "".join(f'<arg type="{argument}" direction="in"/>' for argument in arguments)
                given = "" if method in WITHOUT_ANSWER else '<arg type="s" direction="out"/>'
                xml += f'<method name="{method}">{taken}{given}</method>'
            node = Gio.DBusNodeInfo.new_for_xml(f'<node><interface name="{iface}">{xml}</interface></node>')
            self.bus.register_object(path, node.interfaces[0], self.on_call, None, None)

    def values(self):
        def default(name, p, t):
            return True if p == "Ready" and name in ALWAYS_READY else DEFAULTS[t]
        return {(name, p): GLib.Variant(t, self.control[name].get(p, default(name, p, t)))
                for name, (_, _, properties, _) in OBJECTS.items() if name in self.control
                for p, t in properties.items()}

    def reload(self):
        before = self.values()
        registration = self.control.get("registration", 0)
        self.load()
        for name, (path, iface, _, _) in OBJECTS.items():
            changed = {p: v for (n, p), v in self.values().items() if n == name and v != before[n, p]}
            if changed:
                self.bus.emit_signal(None, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                     GLib.Variant("(sa{sv}as)", (iface, changed, [])))
        if self.control.get("registration", 0) != registration:
            self.reregister()
        else:
            self.ack()
        return GLib.SOURCE_CONTINUE

    def on_call(self, _bus, _sender, path, _iface, method, args, invocation):
        if method == "GetAll":
            self.log("getall")
            name = next(n for n, o in OBJECTS.items() if o[0] == path)
            found = {p: v for (n, p), v in self.values().items() if n == name}
            reply = GLib.Variant("(a{sv})", (found,))
            GLib.timeout_add(int(self.control.get("get_delay_ms", 0)), lambda: invocation.return_value(reply))
            return
        words = list(args.unpack())
        self.log(json.dumps([method, words]))
        replies = self.control.get("replies", {})
        how = replies.get(" ".join([method] + [str(word) for word in words]), replies.get(method, {}))
        if how.get("die"):
            os._exit(1)
        if how.get("hang"):
            return

        def answer():
            if "error" in how:
                invocation.return_dbus_error(how["error"], "as told")
            elif method in WITHOUT_ANSWER:
                invocation.return_value(None)
            else:
                invocation.return_value(GLib.Variant("(s)", (how.get("value", "{}"),)))
            return GLib.SOURCE_REMOVE
        GLib.timeout_add(int(how.get("delay_ms", 0)), answer)


class Refused(Exception):
    pass


NOTIFICATIONS = "org.freedesktop.Notifications"
WARM_UP_MS = 30
BELL = "preferences-desktop-notification-bell"
TEXTS = ("appName", "desktopEntry", "notifyRc", "origin", "icon", "summary", "body")
FIELDS = {"plasmaId", "critical", "timeMs", "createdMs", *TEXTS}


def installed_entry(hint):
    """The desktop entry of the hint as the agent stores it, "" when no such one is installed."""
    name = hint[:-len(".desktop")] if hint.endswith(".desktop") else hint
    if not name or "/" in name:
        return ""
    dirs = [os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")]
    dirs += (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":")
    for entry in (name, name.lower()):
        for base in dirs:
            found = os.path.join(base, "applications")
            if os.path.isfile(os.path.join(found, entry + ".desktop")) or (
                    os.path.isdir(found) and any(
                        os.path.isfile(os.path.join(below.path, entry + ".desktop"))
                        for below in os.scandir(found) if below.is_dir())):
                return entry
    return ""


def cut(text, length=512):
    return text if len(text) <= length else text[:length - 1] + "\u2026"


def clean(text):
    return "".join(c for c in text if not (ord(c) < 32 or 127 <= ord(c) < 160))


def row_of(held, ident):
    """A message handed over, as the row the agent stores."""
    entry = installed_entry(held["desktopEntry"])
    name, origin = cut(held["appName"]), cut(held["origin"])
    return {"id": ident, "plasmaId": held["plasmaId"], "app": clean(entry or name) + "\n" + clean(origin),
            "appName": name, "desktopEntry": entry, "icon": held["icon"] or BELL, "summary": cut(held["summary"]),
            "body": held["body"], "critical": held["critical"], "timeMs": held["timeMs"],
            "createdMs": held["createdMs"]}


def handed(method, text, now_ms):
    """The list in the argument of Missing or Add, refused when it is not of the contract's form."""
    def number(value):
        return type(value) is int and 0 < value < 2 ** 32

    def moment(value):
        return type(value) is int and value <= now_ms + 60000

    try:
        found = json.loads(text)
    except ValueError:
        raise Refused("InvalidArgs") from None
    if not isinstance(found, list) or len(found) > 50:
        raise Refused("InvalidArgs")
    for each in found:
        if method == "Missing":
            good = isinstance(each, list) and len(each) == 2 and number(each[0]) and moment(each[1])
        else:
            good = (isinstance(each, dict) and set(each) == FIELDS and number(each.get("plasmaId"))
                    and all(isinstance(each.get(field), str) for field in TEXTS)
                    and isinstance(each.get("critical"), bool)
                    and moment(each.get("timeMs")) and moment(each.get("createdMs")))
        if not good:
            raise Refused("InvalidArgs")
    return found


class Store:
    """The messages, as the agent keeps them: newest first by (timeMs, id)."""

    def __init__(self):
        self.messages = []
        self.hidden = {}  # token -> messages
        self.tokens = 0

    def replace(self, messages):
        self.messages = sorted(messages, key=self.position, reverse=True)
        self.hidden = {}

    @staticmethod
    def position(message):
        return (message["timeMs"], message["id"])

    def groups(self, limit):
        found = {}
        for message in self.messages:
            group = found.setdefault(message["app"], {
                "app": message["app"], "name": message["appName"], "count": 0, "newest": message})
            group["count"] += 1
        ordered = sorted(found.values(),
                         key=lambda g: (-g["newest"]["timeMs"], g["name"], g["app"]))
        return {"groups": ordered[:min(limit, 500)], "total": len(ordered), "messages": len(self.messages)}

    def page(self, app, time_ms, ident, newer, inclusive, limit):
        rows = [m for m in self.messages if m["app"] == app]
        at = (time_ms, ident)
        limit = min(limit, 150)
        if at == (0, 0):
            chosen = rows[:limit]
        elif newer:
            above = [m for m in rows if self.position(m) > at or (inclusive and self.position(m) == at)]
            chosen = above[len(above) - min(limit, len(above)):]
        else:
            chosen = [m for m in rows if self.position(m) < at or (inclusive and self.position(m) == at)][:limit]
        if chosen:
            before = sum(1 for m in rows if self.position(m) > self.position(chosen[0]))
        elif newer:
            before = 0
        else:
            before = sum(1 for m in rows if self.position(m) > at or (not inclusive and self.position(m) == at))
        return {"messages": chosen, "newer": before, "older": len(rows) - before - len(chosen)}

    def count_newer(self, time_ms, ident):
        return sum(1 for m in self.messages if self.position(m) > (time_ms, ident))

    def delete(self, ident):
        before = len(self.messages)
        self.messages = [m for m in self.messages if m["id"] != ident]
        return len(self.messages) != before

    def hide(self, app):
        gone = [m for m in self.messages if app is None or m["app"] == app]
        if not gone:
            return 0
        self.messages = [m for m in self.messages if not (app is None or m["app"] == app)]
        self.tokens += 1
        self.hidden[self.tokens] = gone
        return self.tokens

    def times(self, number):
        rows = self.messages + [m for gone in self.hidden.values() for m in gone]
        return [m["timeMs"] for m in rows if m["plasmaId"] == number]

    def missing(self, pairs, oldest, lost):
        return [number for number, time_ms in pairs
                if time_ms > oldest and not lost(number)
                and time_ms > max(self.times(number), default=-10 ** 18) + 2000]

    def numbers_hidden(self):
        return sorted({m["plasmaId"] for gone in self.hidden.values() for m in gone})

    def add(self, messages, oldest, lost):
        """What is there by now is left; an older version keeps its row, a hidden one gives way."""
        count = 0
        for held in messages:
            number = held["plasmaId"]
            if not self.missing([(number, held["timeMs"])], oldest, lost):
                continue
            count += 1
            every = self.messages + [m for gone in self.hidden.values() for m in gone]
            ident = 1 + max([m["id"] for m in every], default=0)
            for token in self.hidden:
                self.hidden[token] = [m for m in self.hidden[token] if m["plasmaId"] != number]
            for at, old in enumerate(self.messages):
                if old["plasmaId"] == number:
                    self.messages[at] = dict(row_of(held, old["id"]), createdMs=old["createdMs"])
                    break
            else:
                self.messages.append(row_of(held, ident))
        self.messages.sort(key=self.position, reverse=True)
        return count

    def close(self, number):
        self.messages = [m for m in self.messages if m["plasmaId"] != number]
        for token in self.hidden:
            self.hidden[token] = [m for m in self.hidden[token] if m["plasmaId"] != number]

    def undo(self, token):
        back = self.hidden.pop(token, None)
        if back is None:
            return False
        self.messages = sorted(self.messages + back, key=self.position, reverse=True)
        return True


def generated(spec):
    start = int(spec.get("timeMs", 1797900000000))
    app = spec.get("app", "Many\n")
    name = spec.get("appName", app.split("\n")[0])
    return [{"id": 1000 + i, "plasmaId": 0, "app": app, "appName": name, "desktopEntry": "", "icon": "",
             "summary": f"s{i}", "body": f"b{i}", "critical": False, "timeMs": start + 1000 * i,
             "createdMs": start + 1000 * i} for i in range(int(spec["count"]))]


class FakeHistory(FakeAgent):
    def __init__(self, bus, control_dir):
        self.store = Store()
        self.data = None
        self.closed = {}          # Plasma's number -> when it was lost
        self.warming = False      # not ready yet, as the agent is when it takes its name
        super().__init__(bus, control_dir)
        # What was hidden when the agent last ended is deleted at its start, and known.
        self.kept = os.path.join(control_dir, "hidden.json")
        try:
            with open(self.kept, encoding="utf-8") as kept:
                self.lose(json.load(kept))
            os.remove(self.kept)
        except (OSError, ValueError):
            pass
        self.listen_to_notify()
        bus.signal_subscribe(NOTIFICATIONS, NOTIFICATIONS, "NotificationClosed", "/org/freedesktop/Notifications",
                             None, Gio.DBusSignalFlags.NONE, self.on_closed)

    def on_closed(self, _bus, _sender, _path, _iface, _signal, args):
        number, reason = args.unpack()
        before, ids = self.values(), [m["id"] for m in self.store.messages]
        if reason in (2, 3):
            self.store.close(number)
            self.lose([number])
            self.keep_hidden()
        self.log(f"Closed {json.dumps([number, reason])}")
        self.announce(before, ids != [m["id"] for m in self.store.messages])

    def lose(self, numbers):
        now = time.monotonic()
        self.closed.update({number: now for number in numbers if number > 0})

    def lost(self, number):
        kept = self.control.get("closed_kept_ms", 60000) / 1000
        return number in self.closed and time.monotonic() - self.closed[number] < kept

    def keep_hidden(self):
        numbers = self.store.numbers_hidden()
        if numbers:
            write(self.kept, json.dumps(numbers))
        elif os.path.exists(self.kept):
            os.remove(self.kept)

    def purge(self, token):
        if token in self.store.hidden:
            self.lose([m["plasmaId"] for m in self.store.hidden.pop(token)])
            self.keep_hidden()
            self.log("Purged")
        return GLib.SOURCE_REMOVE

    def listen_to_notify(self):
        """A new Notify with a number lifts what is remembered of it."""
        address = Gio.dbus_address_get_for_bus_sync(Gio.BusType.SESSION, None)
        self.monitor = Gio.DBusConnection.new_for_address_sync(
            address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)
        self.monitor.set_exit_on_close(False)
        rule = f"type='method_call',interface='{NOTIFICATIONS}',member='Notify'"
        call = Gio.DBusMessage.new_method_call("org.freedesktop.DBus", "/org/freedesktop/DBus",
                                               "org.freedesktop.DBus.Monitoring", "BecomeMonitor")
        call.set_body(GLib.Variant("(asu)", ([rule], 0)))
        self.monitor.send_message_with_reply_sync(call, Gio.DBusSendMessageFlags.NONE, 2000, None)
        self.monitor.add_filter(self.overheard)

    def overheard(self, _connection, message, _incoming, *_):
        if message.get_member() == "Notify" and message.get_body() is not None:
            replaces = message.get_body().unpack()[1]
            GLib.idle_add(self.lift, replaces)       # this runs on the bus's own thread
            return None                              # a monitor answers nothing
        return message

    def lift(self, number):
        self.closed.pop(number, None)
        return GLib.SOURCE_REMOVE

    def now_ms(self):
        return int(self.control.get("clock_ms", time.time() * 1000))

    def oldest(self):
        """What is as old as this or older is not stored; None when nothing is."""
        days = int(self.control.get("days", 7))
        return time.time() * 1000 - days * 86400000 if days > 0 else None

    def load(self):
        super().load()
        if self.control.get("data", 0) != self.data:
            self.data = self.control.get("data", 0)
            messages = list(self.control.get("messages", []))
            if "generate" in self.control:
                messages += generated(self.control["generate"])
            self.store.replace(messages)

    def values(self):
        ready = bool(self.control.get("ready", True)) and not self.warming
        return {
            "Ready": GLib.Variant("b", ready),
            "LastError": GLib.Variant("s", ""),
            # The agent says 0 until its store is open.
            "RetentionDays": GLib.Variant("u", int(self.control.get("days", 7)) if ready else 0),
            "Messages": GLib.Variant("u", len(self.store.messages) if ready else 0),
        }

    def announce(self, before, changed_messages):
        now = self.values()
        changed = {k: v for k, v in now.items() if v != before[k]}
        if changed:
            self.bus.emit_signal(None, HISTORY_PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                 GLib.Variant("(sa{sv}as)", (HISTORY_IFACE, changed, [])))
        if changed_messages:
            self.bus.emit_signal(None, HISTORY_PATH, HISTORY_IFACE, "Changed",
                                 GLib.Variant("(u)", (len(self.store.messages),)))

    def reload(self):
        before, data = self.values(), self.data
        self.load()
        self.announce(before, self.data != data)
        self.ack()
        return GLib.SOURCE_CONTINUE

    def perform(self, method, args, sender):
        """The answer of a method, as (signature, value) or None."""
        store = self.store
        if method == "Missing":
            pairs = handed(method, args[0], self.now_ms())
            found = [] if self.oldest() is None else store.missing(pairs, self.oldest(), self.lost)
            return ("(s)", (json.dumps(found),))
        if method == "Add":
            owned = call_bus(self.bus, "org.freedesktop.DBus", "NameHasOwner", GLib.Variant("(s)", (NOTIFICATIONS,)))
            if not owned or sender != call_bus(self.bus, "org.freedesktop.DBus", "GetNameOwner",
                                               GLib.Variant("(s)", (NOTIFICATIONS,))):
                raise Refused("InvalidArgs")
            messages = handed(method, args[0], self.now_ms())
            return ("(u)", (0 if self.oldest() is None else store.add(messages, self.oldest(), self.lost),))
        if method == "ListGroups":
            return ("(s)", (json.dumps(store.groups(args[0])),))
        if method == "ListMessages":
            return ("(s)", (json.dumps(store.page(*args)),))
        if method == "CountNewer":
            return ("(u)", (store.count_newer(*args),))
        if method == "Delete":
            self.lose([m["plasmaId"] for m in store.messages if m["id"] == args[0]])
            store.delete(args[0])
        elif method in ("DeleteGroup", "DeleteAll"):
            token = store.hide(args[0] if method == "DeleteGroup" else None)
            if token:
                self.keep_hidden()
                GLib.timeout_add(int(self.control.get("purge_ms", 6000)), self.purge, token)
            return ("(t)", (token,))
        elif method == "Undo":
            answer = self.control.get("undo", True) and store.undo(args[0])
            self.keep_hidden()
            return ("(b)", (bool(answer),))
        elif method == "SetRetentionDays":
            if args[0] > 30:
                raise Refused("InvalidArgs")
            self.control["days"] = args[0]
            if args[0] == 0:
                store.replace([])
                self.keep_hidden()
        return None

    def answer(self, method, args, invocation, sender):
        before = self.values()
        stored = json.dumps([m["id"] for m in self.store.messages])
        try:
            if not self.control.get("ready", True) or self.warming:
                raise Refused("NotReady")
            if method in self.control.get("fail", {}):
                raise Refused(self.control["fail"][method])
            value = self.perform(method, args, sender)
            if method in self.control.get("garbage", []):
                value = ("(s)", ("not JSON",))
        except Refused as refused:
            invocation.return_dbus_error(f"org.macosglass.Agent.Error.{refused}", "refused")
            self.answered(method)
            return GLib.SOURCE_REMOVE
        invocation.return_value(GLib.Variant(*value) if value else None)
        self.answered(method)
        added = method == "Add" and value[1][0] > 0
        self.announce(before, added or stored != json.dumps([m["id"] for m in self.store.messages]))
        return GLib.SOURCE_REMOVE

    def answered(self, method):
        if method in ("Missing", "Add"):
            self.log("Answered " + method)

    @staticmethod
    def told(method, args):
        """The line of a call. Not the texts of what is handed over."""
        if method in ("Missing", "Add"):
            try:
                found = json.loads(args[0])
                numbers = [each[0] if method == "Missing" else each["plasmaId"] for each in found]
                return f"{method} {json.dumps(numbers if method == 'Missing' else [numbers, len(args[0])])}"
            except (ValueError, TypeError, KeyError, IndexError):
                pass
        return " ".join([method] + [json.dumps(a) for a in args])

    def on_call(self, _bus, sender, _path, iface, method, args, invocation):
        if iface == HISTORY_IFACE:
            args = list(args.unpack())
            self.log(self.told(method, args))
            if method in ("Missing", "Add") and self.control.get("old", False):
                invocation.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "No such method")
                return
            if method in self.control.get("hang", []):
                return
            delay = int(self.control.get("delay_ms", {}).get(method, 0))
            if delay > 0:
                GLib.timeout_add(delay, self.answer, method, args, invocation, sender)
            else:
                self.answer(method, args, invocation, sender)
            return
        super().on_call(_bus, sender, _path, iface, method, args, invocation)


def main():
    bus = private_bus()
    if sys.argv[1] == "--match-rules":
        rules = call_bus(bus, "org.freedesktop.DBus.Debug.Stats", "GetAllMatchRules")
        print(sum(len(r) for name, r in rules.items() if name != bus.get_unique_name()))
        return 0

    history = sys.argv[1] == "--history"
    objects = sys.argv[1] == "--objects"
    control_dir = sys.argv[2 if history or objects else 1]
    agent = (FakeHistory if history else FakeObjects if objects else FakeAgent)(bus, control_dir)
    if history:
        agent.warming = "ready" not in agent.control
    path, xml = (HISTORY_PATH, HISTORY_XML) if history else (PATH, XML)
    if objects:
        agent.register()
    elif not history or agent.control.get("object", True):
        node = Gio.DBusNodeInfo.new_for_xml(xml)
        bus.register_object(path, node.interfaces[0], agent.on_call, None, None)

    loop = GLib.MainLoop()
    failed = []

    def started():
        agent.ack()
        write(os.path.join(control_dir, "agent.pid"), str(os.getpid()))
        return GLib.SOURCE_REMOVE

    def warmed():
        before = agent.values()
        agent.warming = False
        agent.announce(before, False)
        return started()

    def acquired(_bus, _name):
        if history and agent.warming:
            GLib.timeout_add(WARM_UP_MS, warmed)
        else:
            started()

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
