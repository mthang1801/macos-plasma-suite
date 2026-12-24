"""Fake PowerDevil, KWin Night Light, GeoClue and Plasma's notification server on
a private bus. The role `agent` has the agent's own properties, to check the
test client.

    services.py <role> <bus address> <options as JSON>

One process plays one role. Options: `values` (the properties), `hang` (never
answer a read), `delay` (seconds before a read is answered; everything behind it
waits too), `lag` (the same without holding anything up), `fail` (answer reads
with an error) and `export_after` (own the name that many seconds before the
object is there). The role `plasma` also takes `no_watcher` (a notification
server that does not know `RegisterWatcher`).

It takes one JSON command per line on stdin and answers each with one JSON line:
    {"do": "set", "values": {...}}         change and signal the changed values
    {"do": "quiet", "values": {...}}       change without a signal
    {"do": "invalidate", "values": {...}}  change and signal only the names
    {"do": "burst", "name": n, "values": [...], "seconds": s}
    {"do": "reads"}                        number and times of Get/GetAll calls so
                                           far, and the most that waited at once
    {"do": "race", "values": {...}}        answer the next read, and right behind
                                           the reply change and signal the values
                                           (only their names with `invalidate`)
    {"do": "reown"} / "release" / "own"    give up the name, take it (again)
    {"do": "storm", "seconds": s}          count `currentTemperature` up and
                                           invalidate it every 10 ms
    {"do": "chatter", "count": n, "seconds": s}
                                           n signals: changed values, names only,
                                           and a property nobody reads
    {"do": "heal"}                         answer reads again after `fail`
The role `plasma` does what Plasma 6.7 was seen to do towards a watcher:
    {"do": "watchers"}                     who has registered
    {"do": "notify", "messages": [...], "seconds": s}
                                           one `Notify` for each to every watcher,
                                           spread over s seconds. A message has
                                           `id` and may have `replaces`, `app`,
                                           `icon`, `summary`, `body`, `hints` and
                                           `close` (the app closes it at once)
    {"do": "close", "id": n}               the app closes it: `CloseNotification`
                                           and the signal with reason 3
    {"do": "closed", "id": n, "reason": r} only the signal
    {"do": "call", "member": m, "text": t, "notify": [...]}
                                           sends the `notify` messages, then calls
                                           `Missing` or `Add` of the agent's history
                                           with t, as the Center inside Plasma does
    {"do": "steps", "texts": [...], "between": [...]}
                                           one `Add` for each text without a pause,
                                           with one of the `between` messages
                                           before each; how long each call took
Each answers once the bus has taken all of it.
It ends when stdin ends, so it never outlives its test.
"""

import json
import sys
import threading
import time

from gi.repository import Gio, GLib

ROLES = {
    "powerdevil": (
        "org.kde.Solid.PowerManagement.PolicyAgent",
        "/org/kde/Solid/PowerManagement/PolicyAgent",
        "org.kde.Solid.PowerManagement.PolicyAgent",
        {"ActiveInhibitions": "a(ssssu)"},
    ),
    "nightlight": (
        "org.kde.KWin.NightLight",
        "/org/kde/KWin/NightLight",
        "org.kde.KWin.NightLight",
        {"available": "b", "enabled": "b", "running": "b", "inhibited": "b",
         "currentTemperature": "u"},
    ),
    "agent": (
        "org.macosglass.Agent",
        "/org/macosglass/Agent/Services",
        "org.macosglass.Agent.Services1",
        {"Ready": "b", "State": "s"},
    ),
    "plasma": (
        "org.freedesktop.Notifications",
        "/org/freedesktop/Notifications",
        "org.kde.NotificationManager",
        {},
    ),
    "geoclue": (
        "org.freedesktop.GeoClue2",
        "/org/freedesktop/GeoClue2/Manager",
        "org.freedesktop.GeoClue2.Manager",
        {"InUse": "b"},
    ),
}

role, address, options = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
name, path, interface, types = ROLES[role]
values = dict(options.get("values", {}))
times = []
armed = None
pending = most = 0
lock = threading.Lock()


def variant(key):
    value = values[key]
    if types[key] == "a(ssssu)":
        value = [tuple(row) for row in value]
    return GLib.Variant(types[key], value)


def emit(changed, invalidated):
    connection.emit_signal(
        None, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
        GLib.Variant("(sa{sv}as)", (interface, changed, invalidated)))


def answer(message):
    """Replies to a GetAll with what the values are now."""
    reply = message.new_method_reply()
    reply.set_body(GLib.Variant("(a{sv})", ({key: variant(key) for key in types},)))
    connection.send_message(reply, Gio.DBusSendMessageFlags.NONE)


def answer_later(message):
    global pending
    answer(message)
    with lock:
        pending -= 1


def on_message(connection, message, incoming, *_):
    global armed, pending, most
    if (incoming and message.get_message_type() == Gio.DBusMessageType.METHOD_CALL
            and message.get_interface() == "org.freedesktop.DBus.Properties"
            and message.get_member() in ("Get", "GetAll")):
        times.append(time.monotonic())
        if options.get("hang"):
            return None  # dropped: the caller never gets an answer
        if options.get("fail"):
            connection.send_message(
                message.new_method_error_literal("org.freedesktop.DBus.Error.Failed", "not now"),
                Gio.DBusSendMessageFlags.NONE)
            return None
        if armed is not None and message.get_member() == "GetAll":
            answer(message)
            changes, invalidate = armed
            values.update(changes)
            if invalidate:
                emit({}, list(changes))
            else:
                emit({key: variant(key) for key in changes}, [])
            armed = None
            return None
        if "lag" in options and message.get_member() == "GetAll":
            with lock:
                pending += 1
                most = max(most, pending)
            threading.Timer(options["lag"], answer_later, [message]).start()
            return None
        time.sleep(options.get("delay", 0))
    return message


def signal(changed, invalidated):
    emit(changed, invalidated)
    connection.flush_sync(None)


def own():
    reply = connection.call_sync(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
        GLib.Variant("(su)", (name, 4)), GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE,
        5000, None)
    assert reply.unpack()[0] == 1, f"{name} is taken"


def release():
    connection.call_sync(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName",
        GLib.Variant("(s)", (name,)), GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE,
        5000, None)


# Who has registered, in the order of registering.
watchers = []


def to_watcher(watcher, member, body):
    """As Plasma does it: a call that wants no answer."""
    message = Gio.DBusMessage.new_method_call(
        watcher, "/NotificationWatcher", "org.kde.NotificationWatcher", member)
    message.set_body(body)
    message.set_flags(Gio.DBusMessageFlags.NO_REPLY_EXPECTED)
    connection.send_message(message, Gio.DBusSendMessageFlags.NONE)


def closed(ident, reason):
    connection.emit_signal(
        None, path, name, "NotificationClosed", GLib.Variant("(uu)", (ident, reason)))


def close(ident):
    for watcher in watchers:
        to_watcher(watcher, "CloseNotification", GLib.Variant("(u)", (ident,)))
    closed(ident, 3)


def hint(key, value):
    if key == "urgency":
        return GLib.Variant("y", value)
    return GLib.Variant("b" if isinstance(value, bool) else "s", value)


def notify(message):
    hints = {key: hint(key, value) for key, value in message.get("hints", {}).items()}
    body = GLib.Variant("(ususssasa{sv}i)", (
        message["id"], message.get("app", "App"), message.get("replaces", 0),
        message.get("icon", ""), message.get("summary", ""), message.get("body", ""),
        message.get("actions", []), hints, message.get("timeout", 0)))
    for watcher in watchers:
        to_watcher(watcher, "Notify", body)
    if message.get("close"):
        close(message["id"])


def taken():
    """Waits until the bus has everything sent so far."""
    connection.call_sync(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId",
        None, GLib.VariantType("(s)"), Gio.DBusCallFlags.NONE, 5000, None)


def call_agent(member, text):
    answer = {"Missing": "(s)", "Add": "(u)"}[member]
    try:
        reply = connection.call_sync(
            "org.macosglass.Agent", "/org/macosglass/Agent/History",
            "org.macosglass.Agent.History1", member, GLib.Variant("(s)", (text,)),
            GLib.VariantType(answer), Gio.DBusCallFlags.NONE, 5000, None)
    except GLib.Error as error:
        return {"error": Gio.DBusError.get_remote_error(error)}
    return {"value": reply.unpack()[0]}


def apply_plasma(command):
    action = command["do"]
    if action == "call":
        for message in command.get("notify", []):
            notify(message)
        return call_agent(command["member"], command["text"])
    if action == "steps":
        between, answers, seconds = command["between"], [], []
        for i, text in enumerate(command["texts"]):
            for message in between[i:i + 1]:
                notify(message)
            start = time.monotonic()
            answers.append(call_agent("Add", text))
            seconds.append(time.monotonic() - start)
        return {"answers": answers, "seconds": seconds}
    if action == "watchers":
        return {"watchers": watchers}
    if action == "notify":
        messages, seconds = command["messages"], command.get("seconds", 0)
        start = time.monotonic()
        for i, message in enumerate(messages):
            time.sleep(max(0.0, start + seconds * i / len(messages) - time.monotonic()))
            notify(message)
    elif action == "close":
        close(command["id"])
    elif action == "closed":
        closed(command["id"], command["reason"])
    else:
        raise ValueError(action)
    taken()
    return {"watchers": len(watchers)}


def on_watcher_call(connection, sender, path, interface, method, parameters, invocation):
    if method == "RegisterWatcher" and sender not in watchers:
        watchers.append(sender)
    if method == "UnRegisterWatcher" and sender in watchers:
        watchers.remove(sender)
    invocation.return_value(None)


def apply(command):
    global armed
    action = command["do"]
    if role == "plasma" and action not in ("reown", "release", "own"):
        return apply_plasma(command)
    if action == "reads":
        return {"reads": len(times), "times": times, "most": most}
    if action == "race":
        armed = (command["values"], command.get("invalidate", False))
        return {}
    if action in ("reown", "release"):
        release()
    if action in ("reown", "own"):
        own()
    if action in ("reown", "release", "own"):
        return {}
    if action == "heal":
        options.pop("fail", None)
        return {}
    if action == "chatter":
        for i in range(command["count"]):
            key = next(iter(types))
            if i % 3 == 0:
                signal({key: variant(key)}, [])
            elif i % 3 == 1:
                signal({}, [key])
            else:
                signal({"Unread": GLib.Variant("u", i)}, [])
            time.sleep(command["seconds"] / command["count"])
        return {}
    if action == "storm":
        end = time.monotonic() + command["seconds"]
        while time.monotonic() < end:
            values["currentTemperature"] += 1
            signal({}, ["currentTemperature"])
            time.sleep(0.01)
        return {"last": values["currentTemperature"]}
    if action == "burst":
        items, seconds = command["values"], command["seconds"]
        start = time.monotonic()
        for i, value in enumerate(items):
            due = start + seconds * i / len(items)
            time.sleep(max(0.0, due - time.monotonic()))
            values[command["name"]] = value
            signal({command["name"]: variant(command["name"])}, [])
        return {"elapsed": time.monotonic() - start}
    values.update(command["values"])
    if action == "set":
        signal({key: variant(key) for key in command["values"]}, [])
    elif action == "invalidate":
        signal({}, list(command["values"]))
    elif action != "quiet":
        raise ValueError(action)
    return {}


def on_command(line):
    if line is None:
        loop.quit()
    else:
        print(json.dumps(apply(json.loads(line))), flush=True)
    return False


def read_stdin():
    for line in sys.stdin:
        GLib.idle_add(on_command, line)
    GLib.idle_add(on_command, None)


connection = Gio.DBusConnection.new_for_address_sync(
    address,
    Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
    | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
    None, None)
connection.add_filter(on_message)

xml = f"<node><interface name='{interface}'>" + "".join(
    f"<property name='{key}' type='{signature}' access='read'/>"
    for key, signature in types.items())
if role == "plasma" and not options.get("no_watcher"):
    xml += "<method name='RegisterWatcher'/><method name='UnRegisterWatcher'/>"
xml += "</interface></node>"


def export():
    connection.register_object(
        path, Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0],
        on_watcher_call if role == "plasma" else None,
        lambda connection, sender, path, interface, key: variant(key), None)
    return False


if "export_after" in options:
    GLib.timeout_add(int(options["export_after"] * 1000), export)
else:
    export()
own()

loop = GLib.MainLoop()
threading.Thread(target=read_stdin, daemon=True).start()
print(json.dumps({"ready": True}), flush=True)
loop.run()
