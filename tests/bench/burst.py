#!/usr/bin/env python3
"""A burst of notifications against the Notification Center in a bench plasmashell.

  burst.py run CASE SHELL_PID BENCH_DIR [--agent]   inside the session; keeps BENCH_DIR/burst.json up to date
  burst.py judge CASE burst.json                    prints the PASS or FAIL line, exit code 0 or 1
"""
import json
import os
import re
import signal
import sys
import threading
import time

CASES = ("closed", "open", "expanded", "open-after", "twice")
SCREEN = "Virtual-0"

MESSAGES = 200
BURST_S = 10.0
SETTLE_S = 20          # wait after the burst, and after closing the panel
SHARE_S = 5            # window of the UI-thread share
CASE_LIMIT_S = 200     # the session itself is killed at 240 s
MEM_CAP_MB = 4000      # stop a runaway shell before it takes the machine with it

BLOCK_LIMIT_MS = 100
SHARE_LIMIT_PCT = 5.0
MEM_LIMIT_MB = 60
SECOND_LIMIT_MB = 10
CARDS = (3, 30)

QML_ERROR = re.compile(r"(\.qml|\.js)(:\d+)+:? .*(Error|Unable to|Cannot |is not defined|loop|non-existent)"
                       r"|[Bb]inding loop|polish\(\) loop")


class Stop(Exception):
    """The case cannot go on: hang, crash or a time limit."""


class Bench:
    def __init__(self, case, pid, directory, use_agent=False):
        self.case, self.pid, self.dir = case, pid, directory
        self.use_agent = use_agent
        self.seq = 0
        self.lock = threading.Lock()
        self.window = None      # which block number the sampler fills right now
        self.mem_checked = 0.0
        # All keys exist from the start: two threads use the dictionary.
        self.res = dict.fromkeys(("block_ms", "clear_block_ms", "ui_pct", "mem0", "mem1", "mem2", "mem3",
                                  "rows", "cards", "badge", "notif_count"))
        self.res.update(done=False, step="start", fails=[], agent=use_agent)

    # Results

    def save(self):
        with self.lock:
            tmp = f"{self.dir}/burst.json.tmp"
            with open(tmp, "w") as f:
                json.dump(self.res, f)
            os.replace(tmp, f"{self.dir}/burst.json")

    def set(self, **values):
        self.res.update(values)
        self.save()

    def fail(self, text):
        if text not in self.res["fails"]:
            self.res["fails"].append(text)
            self.save()

    def keep_max(self, key, value):
        self.set(**{key: max(value, self.res[key] or 0)})

    # The shell process

    def alive(self):
        try:
            with open(f"/proc/{self.pid}/stat") as f:
                return f.read().rsplit(")", 1)[1].split()[0] != "Z"
        except OSError:
            return False

    def mem(self):
        with open(f"/proc/{self.pid}/smaps_rollup") as f:
            return round(sum(int(line.split()[1]) for line in f
                             if line.startswith(("Private_Dirty", "Swap:"))) / 1024)

    def ui_times(self):
        """Running and waiting time of the UI thread in ns."""
        with open(f"/proc/{self.pid}/task/{self.pid}/schedstat") as f:
            fields = f.read().split()
        return int(fields[0]), int(fields[1])

    def check_shell(self):
        if not self.alive():
            raise Stop("plasmashell died")
        # Reading the memory locks the shell's memory map for a moment: not on every call.
        if time.monotonic() - self.mem_checked > 2:
            self.mem_checked = time.monotonic()
            if self.mem() > MEM_CAP_MB:
                raise Stop(f"plasmashell grew over {MEM_CAP_MB} MB")

    def pause(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.check_shell()
            time.sleep(max(0, min(0.5, end - time.monotonic())))

    def sample(self):
        """Longest time the UI thread was busy (or waiting for a CPU) without a pause."""
        last_t, last, block, saved = time.monotonic(), sum(self.ui_times()), 0.0, 0.0
        while True:
            time.sleep(0.005)
            try:
                now, busy = time.monotonic(), sum(self.ui_times())
            except (OSError, IndexError):
                return
            wall = (now - last_t) * 1000
            key = self.window
            block = block + wall if key and (busy - last) / 1e6 >= 0.75 * wall else 0.0
            last_t, last = now, busy
            if key and block > (self.res[key] or 0):
                self.res[key] = round(block)
                if now - saved > 0.5:
                    self.save()
                    saved = now

    def share(self):
        start, t0 = self.ui_times()[0], time.monotonic()
        time.sleep(SHARE_S)
        pct = (self.ui_times()[0] - start) / 1e9 / (time.monotonic() - t0) * 100
        self.keep_max("ui_pct", round(pct, 1))

    # The driver inside the widget

    def log(self, start=0):
        with open(f"{self.dir}/shell.log", errors="replace") as f:
            f.seek(start)
            return f.read()

    def log_size(self):
        return os.path.getsize(f"{self.dir}/shell.log")

    def command(self, action, limit=15):
        self.seq += 1
        start = self.log_size()
        with open(f"{self.dir}/cmd.tmp", "w") as f:
            f.write(f"{self.seq} {action} {SCREEN}\n")
        os.replace(f"{self.dir}/cmd.tmp", f"{self.dir}/cmd")
        end = time.monotonic() + limit
        while time.monotonic() < end:
            self.check_shell()
            found = re.search(rf"BENCH {self.seq} (\{{.*\}})", self.log(start))
            if found:
                return json.loads(found.group(1))
            time.sleep(0.1)
        raise Stop(f"no answer to '{action}' within {limit} s")

    def open_panel(self):
        start = self.log_size()
        self.command("open")
        end = time.monotonic() + 15
        while time.monotonic() < end:
            if self.command("report")["open"]:
                return start
            time.sleep(0.2)
        raise Stop("the panel did not open within 15 s")

    def close_panel(self):
        self.command("close")
        self.pause(1)

    def panel_closed_since(self, start):
        return f"BENCH-PANEL {SCREEN} closed" in self.log(start)

    # Messages

    def send(self, app, summary):
        from gi.repository import Gio, GLib
        msg = Gio.DBusMessage.new_method_call(
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "Notify")
        msg.set_body(GLib.Variant("(susssasa{sv}i)", (
            app, 0, "phone", summary, "Some text of a normal length for a chat message", [], {}, 5000)))
        # No reply: a frozen shell must not stop the sender.
        msg.set_flags(Gio.DBusMessageFlags.NO_REPLY_EXPECTED)
        self.bus.send_message(msg, Gio.DBusSendMessageFlags.NONE)

    def wait_ready(self):
        from gi.repository import Gio, GLib
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        end = time.monotonic() + 40
        while time.monotonic() < end:
            owned = self.bus.call_sync(
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                GLib.Variant("(s)", ("org.freedesktop.Notifications",)), None, 0, 5000, None).unpack()[0]
            if owned and f"DRIVER ready screen={SCREEN}" in self.log():
                if not self.use_agent:
                    return
                try:
                    ready = self.bus.call_sync(
                        "org.macosglass.Agent", "/org/macosglass/Agent/History",
                        "org.freedesktop.DBus.Properties", "Get",
                        GLib.Variant("(ss)", ("org.macosglass.Agent.History1", "Ready")),
                        None, 0, 2000, None).unpack()[0]
                except GLib.Error:
                    ready = False
                if ready and self.command("report").get("usesHistory") is True:
                    return
            self.pause(0.2)
        raise Stop("the driver or the notification server is not ready after 40 s")

    # The case

    def warm_up(self):
        self.set(step="warm-up")
        self.pause(8)
        for i in range(10):
            self.send(f"App {i}", f"Warm-up {i}")
        self.pause(1)
        self.open_panel()
        self.pause(1)
        self.close_panel()
        self.command("clear", 30)
        self.pause(8 if self.use_agent else 5)
        if self.command("report")["rows"] != 0:
            self.fail("'Clear All' left rows after the warm-up")
        self.set(mem0=self.mem())

    def burst(self):
        start = time.monotonic()
        for i in range(MESSAGES):
            app = "App 0" if self.case == "expanded" else f"App {i % 20}"
            self.send(app, f"Message {i}")
            if i % 20 == 0:
                self.check_shell()
            time.sleep(max(0, start + (i + 1) * BURST_S / MESSAGES - time.monotonic()))

    def cycle(self, number):
        name = f"burst {number}: " if self.case == "twice" else ""
        opened = None
        self.set(step=name + "prepare")
        if self.case == "expanded":
            self.send("App 0", "First")
            self.send("App 0", "Second")
            self.pause(1)
            opened = self.open_panel()
            self.command("expand")
            self.pause(1)
            if not self.command("report")["expanded"]:
                self.fail("the group did not expand")
        elif self.case in ("open", "twice"):
            opened = self.open_panel()
            self.pause(1)

        self.set(step=name + "burst")
        self.window = "block_ms"
        self.burst()
        sent = time.monotonic()
        if self.case == "open-after":
            self.pause(2)
            self.set(step=name + "open after the burst")
            opened = self.open_panel()
        self.set(step=name + "after the burst")
        self.pause(sent + SETTLE_S - time.monotonic())
        self.share()
        self.window = None
        self.set(mem1=self.mem())

        self.set(step=name + "report")
        state = self.command("report")
        self.set(rows=state["rows"], cards=state["cards"], badge=state["badge"],
                 notif_count=state.get("notifCount"))
        if self.case == "closed":
            if not state["badge"] > 0:
                self.fail(name + "no badge")
            if self.use_agent:
                if state["rows"] != 0:
                    self.fail(name + f"{state['rows']} rows held while closed, expected 0")
                if (state.get("notifCount") or 0) < MESSAGES:
                    self.fail(name + f"only {state.get('notifCount')} stored in history, expected {MESSAGES}")
            elif state["rows"] < 40:
                self.fail(name + f"only {state['rows']} rows, expected 40 or more")
            if state["cards"] != 0:
                self.fail(name + f"{state['cards']} cards while the panel is closed")
            opened = self.open_panel()
        else:
            if not state["open"] or self.panel_closed_since(opened):
                self.fail(name + "the panel closed during the burst")
            if self.case == "expanded":
                rows = 100 if self.use_agent else 200
            else:
                rows = 40
            if state["rows"] < rows:
                self.fail(name + f"only {state['rows']} rows, expected {rows} or more")
            if not CARDS[0] <= state["cards"] <= CARDS[1]:
                self.fail(name + f"{state['cards']} cards, expected {CARDS[0]} to {CARDS[1]}")
            if self.case == "expanded" and not state["expanded"]:
                self.fail("the group is not expanded any more")

        self.set(step=name + "Clear All")
        self.window = "clear_block_ms"
        self.command("clear", 30)
        self.pause(8 if self.use_agent else 2)
        after_clear = self.command("report")
        left = after_clear["rows"]
        self.window = None
        if left != 0:
            self.fail(name + f"'Clear All' left {left} rows")
        if self.use_agent:
            if (after_clear.get("notifCount") or 0) != 0:
                self.fail(name + f"'Clear All' left {after_clear.get('notifCount')} stored messages")
            if (after_clear.get("plasmaRows") or 0) != 0:
                self.fail(name + f"'Clear All' left {after_clear.get('plasmaRows')} Plasma rows")

        self.set(step=name + "memory after closing")
        self.close_panel()
        self.pause(SETTLE_S)
        self.set(**{"mem2" if number == 1 else "mem3": self.mem()})

    def check_limits(self):
        res = self.res
        if (res.get("block_ms") or 0) > BLOCK_LIMIT_MS:
            self.fail(f"UI blocked for more than {BLOCK_LIMIT_MS} ms")
        if (res.get("clear_block_ms") or 0) > BLOCK_LIMIT_MS:
            self.fail(f"'Clear All' blocked the UI for more than {BLOCK_LIMIT_MS} ms")
        if (res.get("ui_pct") or 0) > SHARE_LIMIT_PCT:
            self.fail(f"UI thread still over {SHARE_LIMIT_PCT:g} % after the burst")
        mem0, mem2, mem3 = res.get("mem0"), res.get("mem2"), res.get("mem3")
        if mem2 is not None and mem2 - mem0 > MEM_LIMIT_MB:
            self.fail(f"memory grew by more than {MEM_LIMIT_MB} MB")
        if mem3 is not None and mem3 - mem2 > SECOND_LIMIT_MB:
            self.fail(f"the second burst added more than {SECOND_LIMIT_MB} MB")

    def run(self):
        def too_long(*_):
            raise Stop(f"the case took longer than {CASE_LIMIT_S} s")

        signal.signal(signal.SIGALRM, too_long)
        signal.alarm(CASE_LIMIT_S)
        self.save()
        try:
            self.set(step="waiting for the widget")
            self.wait_ready()
            ready = self.log_size()
            threading.Thread(target=self.sample, daemon=True).start()
            self.warm_up()
            self.cycle(1)
            if self.case == "twice":
                self.cycle(2)
            self.check_shell()
            errors = [line for line in self.log(ready).splitlines()
                      if QML_ERROR.search(line) and "BENCH" not in line]
            if errors:
                with open(f"{self.dir}/qml-errors.txt", "w") as f:
                    f.write("\n".join(errors) + "\n")
                self.fail(f"{len(errors)} new QML error lines in shell.log")
            self.check_limits()
            self.set(done=True, step="end")
        except Stop as stop:
            signal.alarm(0)
            self.res["fails"].insert(0, str(stop))
            self.save()
            # Read what can still be read, then end the frozen shell.
            if self.alive():
                try:
                    if self.res.get("mem1") is None:
                        self.set(mem1=self.mem())
                    if self.res.get("ui_pct") is None:
                        self.share()
                    self.window = None
                    self.check_limits()
                finally:
                    os.kill(self.pid, signal.SIGKILL)


def judge(case, path):
    with open(path) as f:
        res = json.load(f)

    def get(key):
        value = res.get(key)
        return "?" if value is None else value

    mem = f"{get('mem0')} -> {get('mem1')} -> {get('mem2')}"
    if case == "twice":
        mem += f" -> {get('mem3')}"
    extra = f", notifCount {get('notif_count')}" if res.get("agent") else ""
    numbers = (f"longest block {get('block_ms')} ms, UI after {get('ui_pct')} %, "
               f"memory {mem} MB (start, after burst, after close), "
               f"rows {get('rows')}, cards {get('cards')}, badge {get('badge')}{extra}, "
               f"Clear All block {get('clear_block_ms')} ms")
    fails = list(res["fails"])
    if not res["done"]:
        fails.append(f"stopped at step '{res['step']}'")
    if fails:
        print(f"FAIL {case}: {'; '.join(fails)} | {numbers}")
        return 1
    print(f"PASS {case}: {numbers}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) in (5, 6) and sys.argv[1] == "run" and sys.argv[2] in CASES:
        use_agent = (len(sys.argv) == 6 and sys.argv[5] == "--agent")
        if len(sys.argv) == 6 and not use_agent:
            sys.exit(__doc__)
        Bench(sys.argv[2], int(sys.argv[3]), sys.argv[4], use_agent=use_agent).run()
    elif len(sys.argv) == 4 and sys.argv[1] == "judge":
        sys.exit(judge(sys.argv[2], sys.argv[3]))
    else:
        sys.exit(__doc__)
