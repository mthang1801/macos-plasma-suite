#!/usr/bin/env python3
"""Records what the Top Bar's Python bridge answers about menus, for the agent's tests.

Shows menus on a private session bus, asks `appmenu_bridge.py` about them and stores its answers
and the calls that arrived in `menu_golden/`. The agent's tests show the same menus from the same
files. Usage:

    menu_golden.py --write    store the answers
    menu_golden.py --check    compare them with the bridge of today

A menu is a tree of [id, properties, children]. A property is `true` (b), a number (i), a text (s),
or {"type": signature, "value": …}. How the application behaves:
    "update": ids whose AboutToShow says that the menu has changed
    "filled_by": [method, id]: the children of that id are there only after this call; for Event
        the id counts when the event is "opened"
    "no_full": a layout of every depth (-1) is refused
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

from gi.repository import Gio, GLib

HERE = Path(__file__).resolve().parent
STORE = HERE / "menu_golden"
BRIDGE = HERE.parents[1] / "plasmoids/topbar/contents/code/appmenu_bridge.py"
NAME = "org.example.App"
PATH = "/MenuBar/1"
XML = """
<node><interface name="com.canonical.dbusmenu">
  <method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
  <method name="Event"><arg type="i" direction="in"/><arg type="s" direction="in"/>
    <arg type="v" direction="in"/><arg type="u" direction="in"/></method>
  <method name="GetLayout"><arg type="i" direction="in"/><arg type="i" direction="in"/>
    <arg type="as" direction="in"/><arg type="u" direction="out"/>
    <arg type="(ia{sv}av)" direction="out"/></method>
</interface></node>
"""


def keys(*combinations):
    return {"type": "aas", "value": [list(c) for c in combinations]}


def item(number, label, *children, **properties):
    named = {name.replace("_", "-"): value for name, value in properties.items()}
    if children:
        named.setdefault("children-display", "submenu")
    return [number, {"label": label, **named}, list(children)]


def line(number, **properties):
    return [number, {"type": "separator", **properties}, []]


def root(*children):
    return [0, {"children-display": "submenu"}, list(children)]


EDITOR = root(
    item(1, "_File",
         line(10), line(11),
         item(12, "_New", shortcut=keys(["Control", "n"]), icon_name="document-new"),
         item(13, "Save __all_ _now ", shortcut=keys(["Control", "Shift", "s"], ["F2"])),
         line(14), line(15, visible=False), line(16),
         item(17, "Hidden", visible=False),
         item(18, "Off", enabled=False),
         [19, {}, []],
         item(20, "__"), item(21, "_"), item(22, "   "),
         item(23, "Open _Recent", item(231, "notes.txt"), item(232, "plan.md")),
         [24, {"label": "Later", "children-display": "submenu"}, []],
         item(25, "_Quit", shortcut=keys(["Control", "q"])),
         line(26), line(27)),
    item(2, "_Edit",
         item(30, "Undo", shortcut=keys(["Control", "z"]), enabled=False),
         item(31, "Find…", shortcut=keys(["Control", "f"])),
         item(32, "Preferences…", shortcut=keys(["Control", "comma"]))),
    item(3, "_View",
         item(40, "Show Toolbar", toggle_type="checkmark", toggle_state=1),
         item(41, "Show Files", toggle_type="checkmark", toggle_state=0),
         item(42, "List", toggle_type="radio", toggle_state=1),
         item(43, "Mixed", toggle_type="checkmark", toggle_state=-1),
         item(44, "Odd", toggle_type="other", toggle_state=1)),
    line(4),
    item(5, "Secret", item(50, "Find secrets"), visible=False),
    item(6, "Disabled", item(60, "Find disabled"), enabled=False),
    item(7, "_Settings",
         item(70, "Configure Toolbars…"),
         item(71, "Configure Editor…", shortcut=keys(["Control", "Shift", "comma"])),
         item(72, "Language Settings"),
         item(73, "More", item(730, "Deep", item(731, "Deeper", item(732, "Deepest", item(
             733, "Find at the bottom")))))),
    item(8, "_Help", item(80, "Find Action…"), item(81, "About the finder")),
    item(9, "Plain"),
)

SHORTCUTS = root(item(1, "Keys", *(
    item(100 + index, f"Key {name}", shortcut=keys(["Control", name]))
    for index, name in enumerate((
        "Control", "Return", "Delete", "Escape", "BackSpace", "Super_L", "Super_R", "Super", "plus",
        "minus", "equal", "underscore", "slash", "backslash", "comma", "period", "bracketleft",
        "bracketright", "space", "Backtab", "Left", "Right", "Up", "Down", "Prior", "Next", "Home",
        "End", "Insert", "F5", "a", "Å", ""))),
    item(200, "Empty list", shortcut=keys()),
    item(201, "Empty first", shortcut=keys([], ["Control", "a"])),
    item(202, "A text", shortcut="Ctrl+A"),
    item(203, "Texts", shortcut={"type": "as", "value": ["Control", "a"]}),
    item(204, "A number", shortcut=7)))

ODD = root(
    [1, {"label": 5, "children-display": "submenu"}, []],
    [2, {"label": "Odd", "children-display": 3, "enabled": 0, "visible": 0},
     [[20, {"label": "Texts", "enabled": "", "visible": "", "toggle-type": 1, "icon-name": 4}, []],
      [21, {"label": "Zero", "enabled": 0, "type": 3}, []],
      [22, {"label": "Unsigned", "toggle-type": "checkmark",
            "toggle-state": {"type": "u", "value": 1}, "icon-name": ""}, []],
      [23, {"label": "True", "toggle-type": "checkmark", "toggle-state": True}, []],
      [24, {"label": "Long", "toggle-type": "radio",
            "toggle-state": {"type": "x", "value": 1}}, []],
      [-7, {"label": "Negative"}, []]]],
    [3, {"label": "Standard", "type": "standard"}, [[30, {"label": "x"}, []]]],
)

VIETNAMESE = root(
    item(1, "_Tệp", item(10, "Mở tệp gần đây"), item(11, "ĐÓNG cửa sổ")),
    item(2, "_Tùy chỉnh", item(20, "Cài đặt…"), item(21, "Phím tắt")),
    item(3, "Trợ giúp", item(30, "Giới thiệu")),
)

LARGE = root(*(item(m, f"Menu {m}", *(item(m * 1000 + i, f"Entry {i} of {m}")
                                      for i in range(1, 121))) for m in range(1, 6)))

SETTINGS = {
    "settings-words": root(
        item(1, "File", item(10, "Presettings"), item(11, "Page setup")),
        item(2, "Tools", item(20, "Keyboard Settings"), item(21, "configure  spaces"),
             item(22, "Configure shortcuts"), item(23, "Configure Konsole…"),
             item(24, "Tool  Views settings"), item(25, "The preference, please"))),
    "settings-in-file": root(
        item(1, "Tools", item(10, "Settings")), item(2, "File", item(20, "App settings"))),
    "settings-off": root(
        item(1, "Edit", item(10, "Settings", enabled=False), item(11, "Settings", visible=False),
             item(12, "Settings", item(120, "Inner settings")), line(13)),
        item(2, "Hidden settings", item(20, "Settings"), visible=False)),
    "settings-below-off": root(
        item(1, "Edit", item(10, "Settings"), enabled=False), item(2, "View", item(20, "Settings"))),
    "settings-underscore": root(item(1, "Edit", item(10, "my__settings"), item(11, "settings2"))),
}

MENUS = {
    "editor": ({"tree": EDITOR}, [
        ["toplevel"], *(["submenu", str(n)] for n in (1, 2, 3, 7, 23, 24, 9, 999)),
        ["trigger", "12"], ["find-settings"],
        *(["search", q] for q in ("find", "FIND", "  find ", "o", "file", "act", "edit › find",
                                  "configure", "nothing like it", "", "all now", "off")),
        *(["search", "e", limit] for limit in ("0", "1", "-3", "99"))]),
    "changed": ({"tree": EDITOR, "update": [0, 2]}, [["toplevel"], ["submenu", "2"]]),
    "empty": ({"tree": root()}, [["toplevel"], ["submenu", "0"], ["search", "a"],
                                 ["find-settings"]]),
    "filled-when-opened": ({"tree": EDITOR, "filled_by": ["Event", 2]}, [["submenu", "2"]]),
    "filled-when-shown": ({"tree": EDITOR, "filled_by": ["AboutToShow", 2]}, [["submenu", "2"]]),
    "no-full-layout": ({"tree": EDITOR, "no_full": True}, [["search", "find"]]),
    "shortcuts": ({"tree": SHORTCUTS}, [["submenu", "1"], ["search", "key", "30"]]),
    "odd": ({"tree": ODD}, [["toplevel"], ["submenu", "2"], ["search", "e"], ["find-settings"]]),
    "vietnamese": ({"tree": VIETNAMESE}, [
        ["toplevel"], ["find-settings"], ["search", "đóng"], ["search", "TỆP"], ["search", "gi"]]),
    "large": ({"tree": LARGE}, [["search", "entry 119", "30"], ["search", "entry 21 "]]),
    **{name: ({"tree": tree}, [["find-settings"]]) for name, tree in SETTINGS.items()},
}


def variant(value):
    if isinstance(value, dict):
        return GLib.Variant(value["type"], value["value"])
    if isinstance(value, bool):
        return GLib.Variant("b", value)
    return GLib.Variant("i" if isinstance(value, int) else "s", value)


class Application:
    """Shows one menu after another and writes down the calls."""

    def __init__(self, connection):
        self.connection, self.menu, self.calls, self.filled = connection, {}, [], False
        info = Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0]
        connection.register_object(PATH, info, self.called, None, None)

    def show(self, menu):
        self.menu, self.calls, self.filled = menu, [], False

    def find(self, number, node=None):
        node = node or self.menu["tree"]
        if node[0] == number:
            return node
        found = (self.find(number, child) for child in node[2])
        return next((node for node in found if node), None)

    def layout(self, node, depth):
        number, properties, children = node
        filler = self.menu.get("filled_by")
        if depth == 0 or (filler and filler[1] == number and not self.filled):
            children = []
        return (number, {name: variant(value) for name, value in properties.items()},
                [GLib.Variant("(ia{sv}av)", self.layout(child, depth - 1)) for child in children])

    def called(self, _connection, _sender, _path, _interface, method, arguments, invocation):
        given = list(arguments.unpack())
        if method == "Event":
            given.pop()
        self.calls.append([method, *given])
        opened = method != "Event" or given[1] == "opened"
        if self.menu.get("filled_by") == [method, given[0]] and opened:
            self.filled = True
        if method == "Event":
            invocation.return_value(None)
        elif method == "AboutToShow":
            changed = given[0] in self.menu.get("update", [])
            invocation.return_value(GLib.Variant("(b)", (changed,)))
        else:
            node = self.find(given[0])
            if node is None or (given[1] == -1 and self.menu.get("no_full")):
                invocation.return_dbus_error("org.example.Error", "no such layout")
            else:
                layout = self.layout(node, given[1])
                invocation.return_value(GLib.Variant("(u(ia{sv}av))", (42, layout)))


def answers():
    with tempfile.TemporaryDirectory(prefix="mga-menu-") as directory:
        daemon = subprocess.Popen(
            ["dbus-daemon", "--session", "--nofork", "--print-address=1",
             f"--address=unix:path={directory}/bus"], stdout=subprocess.PIPE, text=True)
        loop = GLib.MainLoop()
        try:
            address = daemon.stdout.readline().strip()
            flags = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                     | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)
            connection = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
            application = Application(connection)
            Gio.bus_own_name_on_connection(connection, NAME, Gio.BusNameOwnerFlags.NONE, None, None)
            threading.Thread(target=loop.run, daemon=True).start()
            env = {**os.environ, "DBUS_SESSION_BUS_ADDRESS": address, "HOME": directory}
            for name, (menu, commands) in MENUS.items():
                cases = []
                for command, *rest in commands:
                    application.show(menu)
                    run = subprocess.run(
                        [sys.executable, "-B", str(BRIDGE), command, NAME, PATH, *rest], env=env,
                        capture_output=True, text=True, encoding="utf-8", timeout=30, check=True)
                    answer = json.loads(run.stdout)
                    if not answer["ok"]:
                        answer["error"] = "…"
                    cases.append({"arguments": [command, *rest], "answer": answer,
                                  "calls": application.calls})
                yield name, {"menu": menu, "cases": cases}
        finally:
            loop.quit()
            daemon.terminate()
            daemon.wait()


def dump(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True) + "\n"


def main():
    if sys.argv[1:] not in (["--write"], ["--check"]):
        sys.exit(__doc__)
    stale, count = [], 0
    for name, value in answers():
        path = STORE / f"{name}.json"
        count += len(value["cases"])
        if sys.argv[1] == "--write":
            path.write_text(dump(value), encoding="utf-8")
        elif not path.exists() or path.read_text(encoding="utf-8") != dump(value):
            stale.append(name)
    if stale:
        sys.exit(f"not current: {', '.join(stale)}")
    print(f"{count} answers")


if __name__ == "__main__":
    main()
