#!/usr/bin/env python3
"""Compares the stored history with what the Notification Center shows.

A real plasmashell with the Center and the agent run in the isolated session of
tests/bench/session.sh; nothing of the running desktop is touched. Messages of
many shapes are sent, then each stored one is held against the row that
NotificationsController.readRows() gives for it without the history, and the
order of the stored ones against the order in which they were sent. Usage:

    history_parity.py AGENT [--filled] [--fuzz N] [--seed N] [--out DIR] [--wrong]

--filled starts the agent only after all messages have arrived: the Center, with
the history in use, has to hand them over (Missing and Add). Each must be there
once, with Plasma's own times, and its fields equal by the same rules; a second
controller without a history reads Plasma's side.
--fuzz sends N further messages with well formed random markup, whose bodies
must be equal, and N with random pieces of markup, where all that the Center
shows of a body must be the beginning of the stored one, white space and tags with a
name of other than letters and digits aside.
--wrong adds one expectation that does not hold, to see the check fail.
--out keeps the logs of the session in DIR.
"""

import argparse
import base64
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# What differs on purpose: (shape, field) -> why. An entry that does not differ
# is stale and fails the run.
INTENDED = {
    ("long", "title"): "titles are cut at 512 characters",
    ("long", "body"): "texts are cut at 4,096 characters",
    ("mail", "body"): "Plasma cuts the text where its markup breaks",
    ("condition", "body"): "Plasma cuts the text where its markup breaks",
    ("single-quotes", "body"): "Plasma cuts the text where its markup breaks",
    ("given-icon", "icon"):
        "Plasma does not pass on the app_icon of the sender to a listener",
    ("critical", "icon"):
        "Plasma does not pass on the app_icon of the sender to a listener",
    # The plan has `.desktop` taken off the entry; the Center does not know an
    # entry with it, so it has neither the entry nor its icon.
    ("suffix", "group"): "the entry is taken without .desktop",
    ("suffix", "entry"): "the entry is taken without .desktop",
    ("suffix", "icon"): "the entry is taken without .desktop, and its icon found",
}
# The same for --filled, where the agent gets the messages from Plasma's model:
# what differs there although Plasma's model is its source. The agent cuts and
# keys them as it does what it hears.
INTENDED_FILLED = {key: INTENDED[key] for key in [
    ("long", "title"), ("long", "body"),
    ("suffix", "group"), ("suffix", "entry"), ("suffix", "icon"),
]}

# (shape, app name, icon, title, body, hints)
SHAPES = [
    ("plain", "Plain", "", "Hello", "World", {}),
    ("desktop", "Dolphin", "", "Copied", "3 files",
     {"desktop-entry": "org.kde.dolphin"}),
    ("given-icon", "Dolphin", "dialog-information", "Icon", "of its own",
     {"desktop-entry": "org.kde.dolphin"}),
    ("suffix", "Dolphin", "", "Suffix", "in the entry",
     {"desktop-entry": "org.kde.dolphin.desktop"}),
    ("unknown-entry", "Nothing", "", "Unknown", "entry",
     {"desktop-entry": "com.example.nothing"}),
    ("origin", "Chat", "", "From the web", "hi",
     {"x-kde-origin-name": "web.example"}),
    ("markup", "Markup", "", "<b>not bold</b> & <i>x</i>",
     '<b>bold</b> <i>it</i> <a href="https://x.example/?a=1&amp;b=2">link</a>'
     '<br>next <img src="/nonexistent.png" alt="picture"/> &lt;tag&gt; '
     "&quot;q&quot; &apos;a&apos;", {}),
    ("maths", "Maths", "", "a < b & c > d",
     "a < b & c > d\n1 <2 and 3> 4\nx &nbsp; y &copy; &#65; AT&T", {}),
    ("mail", "Mail", "", "Alice <alice@example.com>",
     "From: Alice <alice@example.com>\nMeet at 3", {}),
    ("condition", "Build", "", "a<b", "if (a<b && c>d)", {}),
    ("single-quotes", "Web", "", "Link", "<a href='https://x.example'>link</a>", {}),
    ("long", "Long", "", "s" * 600, "w" * 5000, {}),
    ("critical", "Alarm", "dialog-warning", "Fire", "now", {"urgency": 2}),
    ("image-path", "Picture", "", "Picture", "of an icon",
     {"image-path": "dialog-error"}),
    ("events", "Power", "", "Battery", "low", {"x-kde-appname": "powerdevil"}),
    ("nameless", "", "", "No name", "  line1  \n\n\n\nline2  ", {}),
    # Said nothing at all: Plasma's list holds "" or an empty document.
    ("title-only", "Quiet", "", "Only a title", "", {}),
    ("twice-1", "Twice", "", "first", "one", {}),
    ("twice-2", "Twice", "", "second", "two", {}),
]

# Pieces of markup, whole and broken, that random bodies are made of.
FUZZ_TOKENS = [
    "<", ">", "/", "b", "i", "u", "a", "br", "p", "img", "x", "html", "table",
    "tr", "td", " ", " ", " ", "\n", "\r\n", "\t", "\x0b", "\x01", "\u00a0",
    "\u200b", "\u2028", "\uffff", "&", "&amp;", "amp;", "&lt;", "lt;", "gt;",
    "quot;", "apos;", "&#", "#", "x41;", "X41;", "65;", "0;", "x0;", "xD800;",
    "#x10FFFF;", ";", "=", '"', "'", "href", "href=", 'href="', ' href="y"',
    "src", 'src="s"', "alt", 'alt="t"', ' x="1"', ' xml:lang="v"', ' a:b="1"',
    "é", "中", "_", "!", "-", "?", "1", ".", ":", "<a ", "<b ", "<b>", "</b>",
    "<B>", "</B>", "<i>", "</i>", "<BR>", "<BR/>", "<br/>", "<br />", "<br>",
    "</br>", "<p>", "</p>", "<a/>", '<a href="', '<a href="u">', '">', "</a>",
    "<table>", "<tr>", "<td>", "</td>", "</tr>", "</table>", "<img ", "<img/>",
    "/>", "<html>", "</html>", "</html", "<x-y>", "</x-y>", "<é>", "<<",
    "<!--", "-->", "<![CDATA[", "]]>", "<?xml?>", "text", "word ",
]

DRIVER = r"""
    Timer {
        id: parityDriver
        property string benchDir: "@BENCH_DIR@"
        readonly property bool filled: @FILLED@
        property var roles: null
        // Where Plasma's side is read: a controller without a history.
        property var plasmaSide: null
        property bool announced: false
        interval: 200
        repeat: true
        running: true

        function read(file) {
            const xhr = new XMLHttpRequest();
            xhr.open("GET", "file://" + benchDir + "/" + file, false);
            xhr.send();
            return String(xhr.responseText || "");
        }

        // Cannot be loaded: a controller that has it goes on without a history.
        function noHistory() {
            return Qt.createComponent("file:///nonexistent/NoHistory.qml");
        }

        function prepare() {
            if (!filled) {
                notificationController.historySourceComponent = noHistory();
                plasmaSide = notificationController;
                return;
            }
            // The Center's controller keeps the history and fills it.
            plasmaSide = Qt.createComponent(Qt.resolvedUrl("NotificationsController.qml"))
                .createObject(root, {
                    historySourceComponent: noHistory(), showWeatherWidget: false,
                    showDevicesWidget: false, showWorldClocksWidget: false
                });
            notificationController.fillingChanged.connect(function() {
                console.warn("PARITY-FILL " + notificationController.filling);
            });
        }

        onTriggered: {
            if (!plasmaSide) {
                prepare();
                return;
            }
            if (!plasmaSide.notificationsModel) {
                return;
            }
            if (!announced) {
                announced = true;
                console.warn("PARITY-READY");
            }
            if (read("cmd").trim() !== "dump") {
                return;
            }
            if (!roles) {
                roles = Qt.createQmlObject("import QtQuick\n"
                    + "import org.kde.notificationmanager as NM\n"
                    + "QtObject {\n"
                    + "    readonly property int group: NM.Notifications.IsGroupRole\n"
                    + "    readonly property int expanded: NM.Notifications.IsGroupExpandedRole\n"
                    + "    readonly property int origin: NM.Notifications.OriginNameRole\n"
                    + "    readonly property int body: NM.Notifications.BodyRole\n"
                    + "}", parityDriver);
            }
            // Every message gets a row of its own.
            const model = plasmaSide.notificationsModel;
            for (let row = 0; row < model.count; ++row) {
                const idx = model.index(row, 0);
                if (model.data(idx, roles.group) && !model.data(idx, roles.expanded)) {
                    model.setData(idx, true, roles.expanded);
                    return;
                }
            }
            running = false;
            const rows = plasmaSide.readRows().map(function(found, row) {
                const idx = model.index(row, 0);
                found.origin = String(model.data(idx, roles.origin) || "");
                return found;
            }).filter(function(found) { return !found.isGroup; });
            // As the Center will show what is stored.
            const agent = JSON.parse(read("agent.json")).map(function(stored) {
                stored.body = plasmaSide.cleanNotificationBody(stored.body);
                stored.appName = stored.appName || i18n("Notification");
                return stored;
            });
            const out = Qt.btoa(JSON.stringify({ rows: rows, agent: agent }));
            const size = 4000;
            const parts = Math.ceil(out.length / size);
            for (let n = 0; n < parts; ++n) {
                console.warn("PARITY " + n + "/" + parts + " " + out.substr(n * size, size));
            }
        }
    }
"""


# A tag to XML and to Plasma, which drops it, and text to the history, where a
# name is letters and digits: `<x-y>`.
OTHER_NAME = re.compile(r"</?[A-Za-z][A-Za-z0-9]*[-_.:][\w.:-]*(\s[^<>]*)?/?>")


def beginning_kept(stored, shown):
    """Whether all that is shown of a body stands at the start of the stored one."""
    def plain(body):
        return "".join(OTHER_NAME.sub("", body).split())
    return plain(stored).startswith(plain(shown))


# What well formed markup is made of: text, and elements around more of it.
# A name never ends in a digit and no space stands before a `>`: there Plasma
# gives up on well formed markup too. A `<` of the text has something behind it:
# one at the very end Plasma drops.
TEXTS = [
    "word", "text", " ", " ", "\n", "\t", "\u00a0", "é", "中", "😀", ".", "!",
    "?", "1", "-", "=", '"', "'", ";", "/", " < 2", " > ", " & ", "&amp;",
    "&lt;", "&gt;", "&quot;", "&apos;", "&#65;", "&#x41;", "&nbsp;", "AT&T",
]
ELEMENTS = [
    ("<b>", "</b>"), ("<i>", "</i>"), ("<u>", "</u>"), ("<p>", "</p>"),
    ('<span x="1">', "</span>"), ("<div>", "</div>"), ("<em>", "</em>"),
    ('<a href="https://x.example/?a=1&amp;b=2">', "</a>"),
    ('<a title="t" href="u>v">', "</a>"), ("<a>", "</a>"),
    ("<table><tr><td>", "</td></tr></table>"),
]
EMPTY = ["<br>", "<br/>", "<br />", '<img src="/n.png" alt="p"/>', "<b/>"]


def well_formed(chance, depth=0):
    parts = []
    for _ in range(chance.randint(1, 5)):
        kind = chance.random()
        if kind < 0.2 and depth < 3:
            start, end = chance.choice(ELEMENTS)
            parts.append(start + well_formed(chance, depth + 1) + end)
        elif kind < 0.3:
            parts.append(chance.choice(EMPTY))
        else:
            parts.append(chance.choice(TEXTS))
    return "".join(parts)


def fuzz_messages(count, seed):
    """(name, body) of the well formed messages and then of the others."""
    chance = random.Random(seed)
    formed = [(f"formed {n}", well_formed(chance)) for n in range(count)]
    others = [(f"any {n}", body) for n, body in enumerate(fuzz_bodies(count, seed))]
    return formed + others


def fuzz_bodies(count, seed):
    chance = random.Random(seed)
    return [
        "".join(chance.choice(FUZZ_TOKENS) for _ in range(chance.randint(1, 14)))
        for _ in range(count)
    ]


# ---- inside the isolated session ----

def inner(bench, options):
    from gi.repository import Gio, GLib

    bus = Gio.bus_get_sync(Gio.BusType.SESSION)

    def call(name, path, interface, member, parameters):
        return bus.call_sync(name, path, interface, member, parameters, None,
                             Gio.DBusCallFlags.NONE, 5000, None).unpack()

    def history(member, parameters):
        return call("org.macosglass.Agent", "/org/macosglass/Agent/History",
                    "org.macosglass.Agent.History1", member, parameters)

    def prop(name):
        return call("org.macosglass.Agent", "/org/macosglass/Agent/History",
                    "org.freedesktop.DBus.Properties", "Get",
                    GLib.Variant("(ss)", ("org.macosglass.Agent.History1", name)))[0]

    def wait(what, done, seconds=30, every=0.2):
        end = time.monotonic() + seconds
        while True:
            try:
                if done():
                    return
            except GLib.Error:
                pass
            if time.monotonic() > end:
                sys.exit(f"FAIL: no {what} after {seconds} s")
            time.sleep(every)

    def shell_log():
        return Path(bench, "shell.log").read_text(errors="replace")

    def notify(app, icon, title, body, hints):
        values = {
            key: GLib.Variant("y" if key == "urgency" else "s", value)
            for key, value in hints.items()
        }
        parameters = GLib.Variant(
            "(susssasa{sv}i)", (app, 0, icon, title, body, [], values, 0))
        return call("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                    "org.freedesktop.Notifications", "Notify", parameters)[0]

    wait("driver in the Center", lambda: "PARITY-READY" in shell_log())
    if not options.filled:
        wait("ready history", lambda: prop("Ready"))
    shapes = {}
    for shape, app, icon, title, body, hints in SHAPES:
        shapes[notify(app, icon, title, body, hints)] = shape
        time.sleep(0.05)
    for name, body in fuzz_messages(options.fuzz, options.seed):
        shapes[notify("Fuzz", "", name, body, {})] = name
    fill = None
    if options.filled:
        # Only now: all that it stores, the Center hands over.
        with open(Path(bench, "agent.log"), "ab") as log:
            started = time.monotonic()
            subprocess.Popen([options.late_agent], stdout=log, stderr=log)
        wait("ready history", lambda: prop("Ready"), every=0.02)
        ready = time.monotonic()
        wait("end of the filling", lambda: "PARITY-FILL false" in shell_log(), 90, 0.02)
        fill = {"ready": ready - started, "filled": time.monotonic() - ready}
    else:
        wait("stored messages", lambda: prop("Messages") == len(shapes))

    stored = []
    groups = json.loads(history("ListGroups", GLib.Variant("(u)", (500,)))[0])
    for group in groups["groups"]:
        time_ms, ident = 0, 0
        while True:
            parameters = GLib.Variant(
                "(sttbbu)", (group["app"], time_ms, ident, False, False, 150))
            messages = json.loads(history("ListMessages", parameters)[0])["messages"]
            if not messages:
                break
            stored += messages
            time_ms, ident = messages[-1]["timeMs"], messages[-1]["id"]
    Path(bench, "agent.json").write_text(json.dumps(stored))
    Path(bench, "cmd").write_text("dump")

    def dumped():
        found = {}
        total = None
        for line in shell_log().splitlines():
            _, mark, rest = line.partition("PARITY ")
            if mark:
                number, _, data = rest.partition(" ")
                number, _, count = number.partition("/")
                found[int(number)], total = data, int(count)
        if total is None or len(found) < total:
            return False
        text = "".join(found[n] for n in range(total))
        result = json.loads(base64.b64decode(text))
        result["shapes"] = shapes
        result["fill"] = fill
        # What the Center or the engine complained about.
        noise = re.compile(r"plasmoids/com\.macosglass\.notifications|History|TypeError|"
                           r"ReferenceError|Unable to assign|Binding loop")
        result["warnings"] = [line[:300] for line in shell_log().splitlines()
                              if noise.search(line) and "PARITY" not in line]
        Path(bench, "result.json").write_text(json.dumps(result))
        return True

    wait("rows of the Center", dumped, 60)


# ---- outside ----

def disorder(messages):
    """What is not in the order of sending, which Plasma's numbers count: the
    messages of each group, newest first, and the groups by their newest. Groups
    whose newest are of one millisecond are listed by name."""
    groups = {}
    for message in messages:
        groups.setdefault(message["app"], []).append(message)
    lists = [(f"order in {app!r}", held) for app, held in groups.items()]
    lists.append(("order of the groups", [held[0] for held in groups.values()]))
    found = []
    for position, (what, held) in enumerate(lists):
        of_groups = position == len(groups)
        wrong = [(a["plasmaId"], b["plasmaId"]) for a, b in zip(held, held[1:])
                 if a["plasmaId"] < b["plasmaId"]
                 and not (of_groups and a["timeMs"] == b["timeMs"])]
        if wrong:
            found.append(f"{what}: {len(wrong)} times, first {wrong[0][0]} before {wrong[0][1]}")
    return found


def compare(result, options):
    intended = dict(INTENDED_FILLED if options.filled else INTENDED)
    if options.wrong:
        intended[("plain", "title")] = "an expectation that does not hold"
    rows = {row["notificationId"]: row for row in result["rows"]}
    stored = {message["plasmaId"]: message for message in result["agent"]}
    shapes = {int(number): shape for number, shape in result["shapes"].items()}
    failures, seen, checked = [], set(), 0
    numbers = [message["plasmaId"] for message in result["agent"]]
    if sorted(numbers) != sorted(shapes):
        failures.append(f"stored {len(numbers)} messages with {len(set(numbers))} numbers, "
                        f"sent {len(shapes)}")
    failures += disorder(result["agent"])
    for number, shape in sorted(shapes.items()):
        row, message = rows.get(number), stored.get(number)
        if row is None or message is None:
            failures.append(f"{shape}: row {row is not None}, stored {message is not None}")
            continue
        checked += 1
        # What the Center hands over keeps Plasma's times.
        if options.filled:
            for field, ours, theirs in (("time", message["timeMs"], row["timeMs"]),
                                        ("created", message["createdMs"], row["createdMs"])):
                if ours != theirs:
                    failures.append(f"{shape} {field}: stored {ours}, Center {theirs}")
        if shape.startswith("any "):
            # The Center stops where the markup is broken; the history goes on.
            if not beginning_kept(message["body"], row["body"]):
                failures.append(f"{shape} body: stored {message['body'][:200]!r} "
                                f"does not begin with {row['body'][:200]!r}")
            continue
        entry = row["desktopEntry"] or row["appName"]
        # The Center has a word for a sender without a name; the key does not.
        if not row["desktopEntry"] and entry == "Notification" and not message["app"].strip():
            entry = ""
        fields = {
            "group": (message["app"], entry + "\n" + row["origin"]),
            "name": (message["appName"], row["appName"]),
            "icon": (message["icon"], row["iconName"]),
            "entry": (message["desktopEntry"], row["desktopEntry"]),
            "title": (message["summary"], row["summary"]),
            "body": (message["body"], row["body"]),
        }
        if shape.startswith("formed "):
            fields = {"body": fields["body"]}
        for field, (ours, theirs) in fields.items():
            if ours == theirs:
                continue
            if (shape, field) in intended:
                seen.add((shape, field))
                print(f"intended  {shape} {field}: {intended[shape, field]}")
            else:
                failures.append(
                    f"{shape} {field}: stored {ours[:200]!r}, Center {theirs[:200]!r}")
    for shape, field in sorted(set(intended) - seen):
        failures.append(f"{shape} {field}: expected to differ ({intended[shape, field]}), "
                        "but does not")
    bodies = dict(fuzz_messages(options.fuzz, options.seed))
    for i, failure in enumerate(failures):
        name = " ".join(failure.split()[:2])
        if name in bodies:
            failures[i] = f"{failure}\n    sent {bodies[name]!r}"
    if result["fill"]:
        print(f"ready {result['fill']['ready']:.2f} s after the agent started, "
              f"filled {result['fill']['filled']:.2f} s after that")
    print(f"{len(result['warnings'])} lines of the Center or with a script error in the log")
    for line in result["warnings"][:10]:
        print("LOG", line)
    print(f"compared {checked} of {len(shapes)} messages")
    for failure in failures[:40]:
        print("DIFFERENT", failure)
    print("FAIL" if failures else "PASS", f"{len(failures)} unintended differences")
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("agent", nargs="?")
    parser.add_argument("--fuzz", type=int, default=0)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--out")
    parser.add_argument("--wrong", action="store_true")
    parser.add_argument("--filled", action="store_true")
    parser.add_argument("--late-agent", help=argparse.SUPPRESS)
    parser.add_argument("--inner", help=argparse.SUPPRESS)
    options = parser.parse_args()
    if options.inner:
        inner(options.inner, options)
        return 0
    if not options.agent:
        parser.error("AGENT is missing")

    session = Path(__file__).resolve().parents[1] / "bench/session.sh"
    # Not under /tmp, which the session replaces with an empty one.
    work = Path(tempfile.mkdtemp(prefix="history-parity-", dir="/var/tmp"))
    out = Path(options.out).resolve() if options.out else work / "session"
    try:
        (work / "driver.qml").write_text(
            DRIVER.replace("@FILLED@", "true" if options.filled else "false"))
        agent = os.path.abspath(options.agent)
        # With --filled the run script starts it, late; else the session does.
        start = ["--agent", agent]
        mode = ""
        if options.filled:
            shutil.copy(agent, work / "late-agent")
            start = []
            mode = f"--filled --late-agent {work / 'late-agent'} "
        # The repository may be under the home, which the session hides.
        (work / "run.sh").write_text(
            "set -u\n"
            "cat > \"$BENCH_DIR/parity.py\" <<'HISTORY_PARITY'\n"
            f"{Path(__file__).read_text()}"
            "HISTORY_PARITY\n"
            "python3 -I \"$BENCH_DIR/parity.py\" --inner \"$BENCH_DIR\" "
            f"{mode}--fuzz {options.fuzz} --seed {options.seed}\n")
        done = subprocess.run(
            ["bash", str(session), "--out", str(out), "--widget", "notifications",
             "--layout", "single", "--driver", str(work / "driver.qml"),
             "--run", str(work / "run.sh"), *start, "--timeout", "240"],
            capture_output=True, text=True)
        result = out / "result.json"
        if done.returncode != 0 or not result.exists():
            print(done.stdout[-3000:], done.stderr[-3000:], sep="\n")
            log = out / "agent.log"
            if log.exists():
                print(log.read_text()[-2000:])
            print(f"FAIL: the session ended with {done.returncode}")
            return 1
        return compare(json.loads(result.read_text()), options)
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
