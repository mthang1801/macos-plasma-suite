#!/usr/bin/env python3
"""Proves fake_agent.py on its own. Starts its own private dbus-daemon."""
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from gi.repository import Gio, GLib

HERE = os.path.dirname(os.path.abspath(__file__))
FAKE = os.path.join(HERE, "fake_agent.py")
NAME = "org.macosglass.Agent"
PATH = "/org/macosglass/Agent/Services"
IFACE = "org.macosglass.Agent.Services1"


def until(condition, what, seconds=5):
    deadline = time.monotonic() + seconds
    context = GLib.MainContext.default()
    while time.monotonic() < deadline:
        while context.iteration(False):
            pass
        if condition():
            return
        time.sleep(0.01)
    raise AssertionError("timed out: " + what)


class FakeAgentTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.daemon = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--print-address=1"],
                                      stdout=subprocess.PIPE, text=True)
        cls.address = cls.daemon.stdout.readline().strip()
        os.environ["DBUS_SESSION_BUS_ADDRESS"] = cls.address
        cls.bus = Gio.DBusConnection.new_for_address_sync(
            cls.address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
            | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        cls.bus.set_exit_on_close(False)

    @classmethod
    def tearDownClass(cls):
        cls.daemon.terminate()
        cls.daemon.wait(timeout=5)
        cls.daemon.stdout.close()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.proc = None

    def tearDown(self):
        if self.proc and self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait(timeout=5)
        self.tmp.cleanup()

    def put(self, **control):
        with open(os.path.join(self.dir, "agent.json"), "w", encoding="utf-8") as f:
            json.dump(control, f)

    def read(self, name):
        try:
            with open(os.path.join(self.dir, name), encoding="utf-8") as f:
                return f.read()
        except OSError:
            return ""

    def start(self, **control):
        self.put(**control)
        self.proc = subprocess.Popen([sys.executable, "-B", FAKE, self.dir])
        until(lambda: self.read("agent.pid") != "", "name owned")

    def call(self, method, args=None, iface="org.freedesktop.DBus.Properties", timeout=2000):
        return self.bus.call_sync(NAME, PATH, iface, method, args, None,
                                  Gio.DBusCallFlags.NO_AUTO_START, timeout, None).unpack()

    def get_all(self):
        return self.call("GetAll", GLib.Variant("(s)", (IFACE,)))[0]

    def test_properties_and_change_signal(self):
        self.start(seq=1, ready=False, state="one")
        self.assertEqual(self.get_all(), {"Ready": False, "State": "one", "LastError": ""})
        self.assertEqual(self.call("Get", GLib.Variant("(ss)", (IFACE, "State")))[0], "one")
        seen = []
        sub = self.bus.signal_subscribe(
            NAME, "org.freedesktop.DBus.Properties", "PropertiesChanged", PATH, None,
            Gio.DBusSignalFlags.NONE, lambda *a: seen.append(a[5].unpack()))
        self.get_all()  # the match rule is in place once a later call has returned
        self.put(seq=2, ready=True, state="two")
        self.proc.send_signal(signal.SIGHUP)
        until(lambda: seen, "PropertiesChanged")
        self.assertEqual(seen[0], (IFACE, {"Ready": True, "State": "two"}, []))
        self.assertEqual(self.read("agent.seq"), "2")
        self.bus.signal_unsubscribe(sub)

    def test_refresh_reply_and_hang(self):
        self.start(seq=1, refresh="reply")
        self.assertEqual(self.call("Refresh", iface=IFACE), ())
        self.put(seq=2, refresh="hang")
        self.proc.send_signal(signal.SIGHUP)
        until(lambda: self.read("agent.seq") == "2", "reload")
        with self.assertRaises(GLib.Error):
            self.call("Refresh", iface=IFACE, timeout=300)
        self.assertEqual(self.read("agent.log"), "refresh\nreplied\nrefresh\n")

    def test_refresh_error_and_late_answers(self):
        self.start(seq=1, refresh="error")
        with self.assertRaisesRegex(GLib.Error, "a source failed"):
            self.call("Refresh", iface=IFACE)
        for seq, how in ((2, "reply"), (3, "error")):
            self.put(seq=seq, refresh=how, refresh_delay_ms=500)
            self.proc.send_signal(signal.SIGHUP)
            until(lambda: self.read("agent.seq") == str(seq), "reload")
            began = time.monotonic()
            if how == "error":
                with self.assertRaises(GLib.Error):
                    self.call("Refresh", iface=IFACE)
            else:
                self.assertEqual(self.call("Refresh", iface=IFACE), ())
            self.assertGreaterEqual(time.monotonic() - began, 0.45)
        self.assertEqual(self.read("agent.log").count("replied"), 3)

    def test_reads_are_logged(self):
        self.start(seq=1, state="a")
        self.get_all()
        self.get_all()
        self.assertEqual(self.read("agent.log"), "getall\ngetall\n")

    def test_registers_the_name_again(self):
        self.start(seq=1, refresh="reply", refresh_delay_ms=800)
        owners, answers = [], []
        sub = self.bus.signal_subscribe(
            "org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus",
            NAME, Gio.DBusSignalFlags.NONE, lambda *a: owners.append(a[5].unpack()[2]))
        owner = self.bus.call_sync(
            "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner",
            GLib.Variant("(s)", (NAME,)), None, Gio.DBusCallFlags.NONE, 2000, None).unpack()[0]
        self.bus.call(NAME, PATH, IFACE, "Refresh", None, None, Gio.DBusCallFlags.NO_AUTO_START, 5000, None,
                      lambda bus, result: answers.append(bus.call_finish(result).unpack()))
        until(lambda: "refresh" in self.read("agent.log"), "the call arrived")
        self.put(seq=2, registration=1)
        self.proc.send_signal(signal.SIGHUP)
        until(lambda: self.read("agent.seq") == "2" and len(owners) == 2, "registered again")
        self.assertEqual(owners, ["", owner])  # the same process: gone, then back
        self.assertEqual(answers, [])
        until(lambda: answers, "the answer to the call made before")
        self.assertEqual(answers, [()])
        self.bus.signal_unsubscribe(sub)

    def test_delayed_read(self):
        self.start(seq=1, state="slow", get_delay_ms=600)
        began = time.monotonic()
        self.assertEqual(self.get_all()["State"], "slow")
        self.assertGreaterEqual(time.monotonic() - began, 0.55)

    def test_kill_releases_name_and_restart_takes_it(self):
        def owned():
            return self.bus.call_sync(
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "NameHasOwner", GLib.Variant("(s)", (NAME,)), None,
                Gio.DBusCallFlags.NONE, 2000, None).unpack()[0]
        self.start(seq=1, state="a")
        self.assertTrue(owned())
        self.proc.kill()
        self.proc.wait(timeout=5)
        until(lambda: not owned(), "name released")
        os.remove(os.path.join(self.dir, "agent.pid"))
        self.start(seq=1, state="b")
        self.assertEqual(self.get_all()["State"], "b")
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=5), 0)

    def test_match_rules_counter_follows_subscriptions(self):
        def count():
            return int(subprocess.run([sys.executable, "-B", FAKE, "--match-rules"],
                                      capture_output=True, text=True, check=True).stdout)
        before = count()
        sub = self.bus.signal_subscribe(None, "x.y", "Z", None, None, Gio.DBusSignalFlags.NONE,
                                        lambda *a: None)
        until(lambda: count() == before + 1, "one more rule")
        self.bus.signal_unsubscribe(sub)
        until(lambda: count() == before, "rule removed")

    # ---- --history ----

    def history(self, **control):
        self.put(**control)
        self.proc = subprocess.Popen([sys.executable, "-B", FAKE, "--history", self.dir],
                                     env=dict(os.environ, XDG_DATA_HOME=self.dir))
        until(lambda: self.read("agent.pid") != "", "name owned")

    def history_call(self, method, signature=None, *args, timeout=2000):
        return self.bus.call_sync(
            NAME, "/org/macosglass/Agent/History", "org.macosglass.Agent.History1", method,
            GLib.Variant(signature, args) if signature else None, None,
            Gio.DBusCallFlags.NO_AUTO_START, timeout, None).unpack()

    def messages(self, count):
        return [{"id": i, "plasmaId": i, "app": "A\n", "appName": "A", "desktopEntry": "", "icon": "",
                 "summary": f"s{i}", "body": "b", "critical": False, "timeMs": 1797977474000 + i,
                 "createdMs": 1797977474000 + i} for i in range(1, count + 1)]

    def test_history_pages_like_the_agent(self):
        self.history(seq=1, data=1, messages=self.messages(5),
                     generate={"app": "B\n", "count": 200, "timeMs": 1000})
        groups = json.loads(self.history_call("ListGroups", "(u)", 500)[0])
        self.assertEqual([(g["app"], g["count"], g["newest"]["id"]) for g in groups["groups"]],
                         [("A\n", 5, 5), ("B\n", 200, 1199)])
        self.assertEqual((groups["total"], groups["messages"]), (2, 205))

        def page(*args):
            found = json.loads(self.history_call("ListMessages", "(sttbbu)", "A\n", *args)[0])
            return [m["id"] for m in found["messages"]], found["newer"], found["older"]

        self.assertEqual(page(0, 0, False, False, 2), ([5, 4], 0, 3))
        self.assertEqual(page(1797977474004, 4, False, False, 2), ([3, 2], 2, 1))
        self.assertEqual(page(1797977474002, 2, True, False, 2), ([4, 3], 1, 2))
        self.assertEqual(page(1797977474003, 3, False, True, 9), ([3, 2, 1], 2, 0))
        self.assertEqual(self.history_call("CountNewer", "(tt)", 1797977474003, 3), (2,))
        properties = self.bus.call_sync(
            NAME, "/org/macosglass/Agent/History", "org.freedesktop.DBus.Properties", "GetAll",
            GLib.Variant("(s)", ("org.macosglass.Agent.History1",)), None, Gio.DBusCallFlags.NO_AUTO_START,
            2000, None).unpack()[0]
        self.assertEqual((properties["Ready"], properties["Messages"]), (True, 205))
        self.assertIn('ListMessages "A\\n" 0 0 false false 2\n', self.read("agent.log"))

    def test_history_deletes_and_signals(self):
        self.history(seq=1, data=1, messages=self.messages(3))
        seen = []
        sub = self.bus.signal_subscribe(NAME, None, None, "/org/macosglass/Agent/History", None,
                                        Gio.DBusSignalFlags.NONE, lambda *a: seen.append((a[4], a[5].unpack())))
        self.history_call("Delete", "(t)", 2)
        until(lambda: any(name == "Changed" for name, _ in seen), "Changed")
        self.assertIn(("Changed", (2,)), seen)
        self.assertEqual(self.history_call("DeleteGroup", "(s)", "nothing"), (0,))
        self.assertEqual(self.history_call("DeleteAll"), (1,))
        self.assertEqual(self.history_call("Undo", "(t)", 1), (True,))
        self.assertEqual(self.history_call("Undo", "(t)", 1), (False,))
        self.assertEqual(json.loads(self.history_call("ListGroups", "(u)", 5)[0])["messages"], 2)
        self.bus.signal_unsubscribe(sub)

    def test_history_refuses_hangs_and_is_missing(self):
        self.history(seq=1, ready=False, days=3)
        with self.assertRaisesRegex(GLib.Error, "Error.NotReady"):
            self.history_call("ListGroups", "(u)", 5)
        self.put(seq=2, ready=True, days=3, fail={"DeleteAll": "Busy"}, hang=["ListGroups"])
        self.proc.send_signal(signal.SIGHUP)
        until(lambda: self.read("agent.seq") == "2", "reload")
        with self.assertRaisesRegex(GLib.Error, "Error.Busy"):
            self.history_call("DeleteAll")
        with self.assertRaises(GLib.Error):
            self.history_call("ListGroups", "(u)", 5, timeout=300)
        self.proc.kill()
        self.proc.wait(timeout=5)
        os.remove(os.path.join(self.dir, "agent.pid"))
        self.history(seq=3, object=False)
        with self.assertRaisesRegex(GLib.Error, "Unknown|No such"):
            self.history_call("ListGroups", "(u)", 5)

    # ---- what the history missed ----

    def as_plasma(self):
        """This connection is Plasma: the owner of the notification service."""
        owner = Gio.bus_own_name_on_connection(self.bus, "org.freedesktop.Notifications",
                                               Gio.BusNameOwnerFlags.NONE, None, None)
        self.addCleanup(Gio.bus_unown_name, owner)

        def owned():
            return self.bus.call_sync(
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                GLib.Variant("(s)", ("org.freedesktop.Notifications",)), None, Gio.DBusCallFlags.NONE,
                2000, None).unpack()[0]

        until(owned, "Notifications owned")

    def held(self, number, time_ms, **fields):
        return dict({"plasmaId": number, "appName": "App", "desktopEntry": "", "notifyRc": "", "origin": "",
                     "icon": "", "summary": f"held {number}", "body": "text", "critical": False,
                     "timeMs": time_ms, "createdMs": time_ms}, **fields)

    def stored(self):
        groups = json.loads(self.history_call("ListGroups", "(u)", 500)[0])["groups"]
        found = []
        for group in groups:
            page = self.history_call("ListMessages", "(sttbbu)", group["app"], 0, 0, False, False, 150)
            found += json.loads(page[0])["messages"]
        return sorted(found, key=lambda m: m["plasmaId"])

    def missing(self, pairs):
        return json.loads(self.history_call("Missing", "(s)", json.dumps(pairs))[0])

    def add(self, messages):
        return self.history_call("Add", "(s)", json.dumps(messages))[0]

    def test_history_closed_notifications_are_deleted(self):
        self.history(seq=1, data=1, messages=self.messages(5))
        self.as_plasma()
        self.history_call("DeleteGroup", "(s)", "nothing")

        def close(number, reason):
            self.bus.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                                 "NotificationClosed", GLib.Variant("(uu)", (number, reason)))

        close(1, 1)
        close(2, 2)
        close(3, 3)
        close(9, 2)
        until(lambda: len(self.stored()) == 3, "closed ones deleted")
        self.assertEqual([m["plasmaId"] for m in self.stored()], [1, 4, 5])
        # A hidden one goes too: Undo cannot bring it back.
        self.assertEqual(self.history_call("DeleteAll"), (1,))
        close(4, 2)
        until(lambda: "Closed [4, 2]" in self.read("agent.log"), "heard")
        self.history_call("Undo", "(t)", 1)
        self.assertEqual([m["plasmaId"] for m in self.stored()], [1, 5])

    def test_history_missing(self):
        now = int(time.time() * 1000)
        rows = [dict(self.messages(1)[0], id=n, plasmaId=n, app=f"{n}\n", timeMs=now - 10000,
                     createdMs=now - 10000) for n in (1, 2, 3)]
        self.history(seq=1, data=1, messages=rows, days=7)
        self.history_call("DeleteGroup", "(s)", "3\n")
        old = now - 8 * 86400000
        self.assertEqual(self.missing([[1, now - 10000], [2, now - 8000], [3, now - 10000], [4, now - 10000],
                                       [5, old]]), [4])
        self.assertEqual(self.missing([[2, now - 7999]]), [2])
        self.assertIn("Missing [1, 2, 3, 4, 5]\n", self.read("agent.log"))
        self.assertIn("Answered Missing\n", self.read("agent.log"))
        for text in ("no", "{}", "[[1]]", "[[0, 5]]", json.dumps([[1, now + 120000]]),
                     json.dumps([[n, now] for n in range(1, 52)])):
            with self.assertRaisesRegex(GLib.Error, "Error.InvalidArgs"):
                self.history_call("Missing", "(s)", text)
        self.put(seq=2, data=1, messages=rows, days=0)
        self.proc.send_signal(signal.SIGHUP)
        until(lambda: self.read("agent.seq") == "2", "reload")
        self.assertEqual(self.missing([[4, now]]), [])
        self.as_plasma()
        self.assertEqual(self.add([self.held(4, now)]), 0)

    def test_history_add(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[])
        with self.assertRaisesRegex(GLib.Error, "Error.InvalidArgs"):
            self.add([self.held(1, now)])
        self.as_plasma()
        seen = []
        sub = self.bus.signal_subscribe(NAME, None, "Changed", "/org/macosglass/Agent/History", None,
                                        Gio.DBusSignalFlags.NONE, lambda *a: seen.append(a[5].unpack()))
        self.addCleanup(self.bus.signal_unsubscribe, sub)
        self.assertEqual(self.add([
            self.held(1, now - 5000, desktopEntry="org.kde.dolphin.desktop", appName="Dolphin"),
            self.held(2, now - 4000, desktopEntry="com.example.nothing", appName="Script", origin="web.example"),
        ]), 2)
        until(lambda: (2,) in seen, "Changed")
        rows = self.stored()
        self.assertEqual([(m["app"], m["desktopEntry"]) for m in rows],
                         [("org.kde.dolphin\n", "org.kde.dolphin"), ("Script\nweb.example", "")])
        ids = [m["id"] for m in rows]
        # The same again, and a little newer: there. Much newer: updated, the same row.
        self.assertEqual(self.add([self.held(1, now - 5000), self.held(2, now - 2000)]), 0)
        self.assertEqual(self.add([self.held(1, now, summary="newer", appName="Dolphin",
                                             desktopEntry="org.kde.dolphin")]), 1)
        rows = self.stored()
        self.assertEqual([(m["id"], m["summary"], m["timeMs"]) for m in rows],
                         [(ids[0], "newer", now), (ids[1], "held 2", now - 4000)])
        self.assertRegex(self.read("agent.log"), r"Add \[\[1, 2\], [0-9]+\]\n")
        for text in ("no", "{}", json.dumps([{"plasmaId": 3}]), json.dumps([self.held(0, now)]),
                     json.dumps([self.held(3, now + 120000)]), json.dumps([self.held(3, now, extra=1)]),
                     json.dumps([self.held(3, now, createdMs=now + 120000)]),
                     json.dumps([self.held(3, now, summary=None)]), json.dumps([self.held(3, now, critical=0)]),
                     json.dumps([self.held(n, now) for n in range(10, 61)])):
            with self.assertRaisesRegex(GLib.Error, "Error.InvalidArgs"):
                self.history_call("Add", "(s)", text)

    def test_history_a_newer_version_replaces_a_hidden_one(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[])
        self.as_plasma()
        self.assertEqual(self.add([self.held(1, now - 9000)]), 1)
        token = self.history_call("DeleteAll")[0]
        self.assertEqual(self.missing([[1, now - 9000]]), [])
        self.assertEqual(self.missing([[1, now]]), [1])
        self.assertEqual(self.add([self.held(1, now, summary="newer")]), 1)
        self.assertEqual([m["summary"] for m in self.stored()], ["newer"])
        self.history_call("Undo", "(t)", token)
        self.assertEqual([m["summary"] for m in self.stored()], ["newer"])

    def stop(self):
        self.proc.terminate()
        self.proc.wait(timeout=5)
        os.remove(os.path.join(self.dir, "agent.pid"))

    def notify(self, replaces):
        """A call of Notify, as a sender makes it; nobody has to answer it."""
        message = Gio.DBusMessage.new_method_call(
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
            "Notify")
        message.set_body(GLib.Variant("(susssasa{sv}i)", ("App", replaces, "", "s", "b", [], {}, 0)))
        self.bus.send_message(message, Gio.DBusSendMessageFlags.NONE)

    def test_history_what_was_deleted_stays_away_for_a_minute(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[], closed_kept_ms=1500)
        self.as_plasma()
        self.assertEqual(self.add([self.held(1, now - 9000), self.held(2, now - 9000)]), 2)
        self.history_call("Delete", "(t)", self.stored()[0]["id"])
        self.assertEqual(self.missing([[1, now - 9000], [2, now - 9000]]), [])
        self.assertEqual(self.missing([[1, now]]), [], "a newer version of a deleted one")
        self.assertEqual(self.add([self.held(1, now)]), 0)
        # Another message under that number, as the sender replaces it.
        self.notify(1)
        until(lambda: self.missing([[1, now]]) == [1], "a new Notify lifts it")
        self.history_call("Delete", "(t)", self.stored()[0]["id"])
        self.assertEqual(self.missing([[2, now - 9000]]), [])
        until(lambda: self.missing([[2, now - 9000]]) == [2], "forgotten in time")
        self.assertEqual(self.add([self.held(2, now - 9000)]), 1)

    def test_history_closed_numbers_stay_away_too(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[])
        self.as_plasma()
        self.bus.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
                             "NotificationClosed", GLib.Variant("(uu)", (7, 2)))
        until(lambda: "Closed [7, 2]" in self.read("agent.log"), "heard")
        self.assertEqual(self.missing([[7, now]]), [])
        self.assertEqual(self.add([self.held(7, now)]), 0)

    def test_history_purge_after_a_clear(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[], purge_ms=200)
        self.as_plasma()
        self.assertEqual(self.add([self.held(1, now - 9000)]), 1)
        token = self.history_call("DeleteAll")[0]
        until(lambda: "Purged\n" in self.read("agent.log"), "purged")
        self.assertEqual(self.history_call("Undo", "(t)", token), (False,))
        self.assertEqual(self.missing([[1, now]]), [])

    def test_history_hidden_rows_are_gone_and_known_after_a_restart(self):
        now = int(time.time() * 1000)
        self.history(seq=1, data=1, messages=[])
        self.as_plasma()
        self.assertEqual(self.add([self.held(1, now - 9000), self.held(2, now - 9000)]), 2)
        self.history_call("DeleteAll")
        self.stop()
        self.history(seq=2, data=2, messages=[])
        self.assertEqual(self.missing([[1, now], [2, now], [3, now]]), [3])

    def test_history_starts_not_ready_like_the_agent(self):
        ready = []
        sub = self.bus.signal_subscribe(
            None, "org.freedesktop.DBus.Properties", "PropertiesChanged", "/org/macosglass/Agent/History", None,
            Gio.DBusSignalFlags.NONE, lambda *a: ready.append(a[5].unpack()[1].get("Ready")))
        self.addCleanup(self.bus.signal_unsubscribe, sub)
        self.history(seq=1, data=1, messages=[])
        until(lambda: True in ready, "Ready said later")

    def test_history_older_agent_cannot_fill(self):
        self.history(seq=1, old=True)
        for method in ("Missing", "Add"):
            with self.assertRaisesRegex(GLib.Error, "UnknownMethod"):
                self.history_call(method, "(s)", "[]")
        self.assertIn('Missing []\n', self.read("agent.log"))

    def objects(self, **control):
        self.put(**control)
        self.proc = subprocess.Popen([sys.executable, "-B", FAKE, "--objects", self.dir])
        until(lambda: self.read("agent.pid") != "", "name owned")

    def menu(self, method, signature, *args):
        return self.bus.call_sync(
            "org.macosglass.Agent", "/org/macosglass/Agent/Menu", "org.macosglass.Agent.Menu1", method,
            GLib.Variant(signature, args), None, Gio.DBusCallFlags.NONE, 1000, None).unpack()

    def test_objects_menu(self):
        """Several arguments, answers by argument, and methods without an answer."""
        self.objects(seq=1, menu={}, tools={"Program": "/p"}, replies={
            "TopLevel": {"value": "any"}, "TopLevel :1.5 /a": {"value": "a"},
            "Search :1.5 /a x y 12": {"value": "found"},
            "Trigger": {"error": "org.freedesktop.DBus.Error.LimitsExceeded"}})
        self.assertEqual(self.menu("TopLevel", "(ss)", ":1.5", "/a"), ("a",))
        self.assertEqual(self.menu("TopLevel", "(ss)", ":1.6", "/a"), ("any",))
        self.assertEqual(self.menu("Search", "(sssu)", ":1.5", "/a", "x y", 12), ("found",))
        self.assertEqual(self.menu("HoldView", "(s)", "t-1"), ())
        self.assertEqual(self.menu("ReleaseView", "(s)", "t-1"), ())
        with self.assertRaisesRegex(GLib.Error, "LimitsExceeded"):
            self.menu("Trigger", "(sss)", ":1.5", "/a", "1")
        self.assertEqual([json.loads(line) for line in self.read("agent.log").splitlines()], [
            ["TopLevel", [":1.5", "/a"]], ["TopLevel", [":1.6", "/a"]], ["Search", [":1.5", "/a", "x y", 12]],
            ["HoldView", ["t-1"]], ["ReleaseView", ["t-1"]], ["Trigger", [":1.5", "/a", "1"]]])
        program = self.bus.call_sync(
            "org.macosglass.Agent", "/org/macosglass/Agent/Tools", "org.freedesktop.DBus.Properties", "GetAll",
            GLib.Variant("(s)", ("org.macosglass.Agent.Tools1",)), None, Gio.DBusCallFlags.NONE, 1000, None)
        self.assertEqual(program.unpack()[0], {"Ready": True, "Program": "/p", "LastError": ""})

    def test_refuses_the_user_bus(self):
        for address in ("", "unix:path=/run/user/1000/bus"):
            env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=address)
            done = subprocess.run([sys.executable, "-B", FAKE, "--history", self.dir], env=env,
                                  capture_output=True, text=True, timeout=5)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn("refusing", done.stderr)


if __name__ == "__main__":
    unittest.main()
