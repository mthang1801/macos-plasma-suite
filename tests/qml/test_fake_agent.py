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

    def test_refuses_the_user_bus(self):
        for address in ("", "unix:path=/run/user/1000/bus"):
            env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=address)
            done = subprocess.run([sys.executable, "-B", FAKE, self.dir], env=env,
                                  capture_output=True, text=True, timeout=5)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn("refusing", done.stderr)


if __name__ == "__main__":
    unittest.main()
