#!/usr/bin/env python3
"""Notification history benchmark in a real plasmashell on two virtual screens.

  history.py run CASE SHELL_PID BENCH_DIR [SUBARG]   inside session.sh; writes BENCH_DIR/history.json
  history.py combine-memory OUT_DIR FILE...          combines 3x100 + 3x5000 memory JSONs into OUT_DIR
  history.py judge CASE FILE                         prints PASS/FAIL with numbers and limits; exit 0/1
"""
import json
import os
import re
import signal
import statistics
import subprocess
import sys
import threading
import time

CASES = ("memory", "scroll", "open", "burst-closed", "burst-open", "clear", "cycles", "kill", "restart")
SCREEN = "Virtual-0"

MEMORY_RUNS = 3
# Between two scrolls through every message in one session. Two sessions differ by up to 11 MB with the
# same content, so the difference between 5,000 messages and 100 is shown and not judged.
MEMORY_GROWTH_LIMIT_MB = 1.0
SCROLL_MAX_HELD_LIMIT = 150
SCROLL_FREEZE_LIMIT_MS = 50
SCROLL_SPEED_PX_S = 11500
OPEN_FIRST_LIMIT_MS = 50
OPEN_EXPAND_LIMIT_MS = 100
BURST_MESSAGES = 2000
BURST_STORED_EXPECTED = BURST_MESSAGES
BURST_ROWS_EXPECTED = 40          # 20 closed groups: a header and a card each
BURST_DURATION_S = 60.0
BURST_FREEZE_LIMIT_MS = 100
CLEAR_MESSAGES = 1000
CLEAR_INITIAL_EXPECTED = CLEAR_MESSAGES
CLEAR_DURATION_S = 12.0
CLEAR_FREEZE_LIMIT_MS = 100
CYCLES_COUNT = 100
# The plan specifies "no growth in the last 50" without a numeric MB noise tolerance.
CYCLES_GROWTH_LIMIT_MB = 1.0
KILL_INITIAL_EXPECTED = 5000
KILL_LIVE_EXPECTED = 3
RESTART_INITIAL_EXPECTED = 5000
REST_S = 5.0
MEM_CAP_MB = 4000

HISTORY_BUS = "org.macosglass.Agent"
HISTORY_PATH = "/org/macosglass/Agent/History"
HISTORY_IFACE = "org.macosglass.Agent.History1"

QML_ERROR = re.compile(
    r"(\.qml|\.js)(:\d+)+:? .*(Error|Unable to|Cannot |is not defined|loop|non-existent)"
    r"|[Bb]inding loop|polish\(\) loop"
)


class Stop(Exception):
    """The case cannot continue (crash, hang, or time limit)."""


def _proc_alive(pid):
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


def _read_mem_mb(pid):
    with open(f"/proc/{pid}/smaps_rollup", encoding="utf-8") as f:
        kb = sum(int(line.split()[1]) for line in f if line.startswith(("Private_Dirty", "Swap:")))
    return round(kb / 1024.0, 2)


def _ui_times_ns(pid):
    with open(f"/proc/{pid}/task/{pid}/schedstat", encoding="utf-8") as f:
        fields = f.read().split()
    return int(fields[0]), int(fields[1])


class HistoryBench:
    def __init__(self, case, pid, directory, subarg=""):
        self.case = case
        self.pid = pid
        self.dir = directory
        self.subarg = subarg
        self.seq = 0
        self.lock = threading.Lock()
        self.window = None
        self.sampler_stop = threading.Event()
        self.sampler_thread = None
        self.mem_checked = 0.0
        self.extra_agent_pid = None
        self.bus = None
        self.agent_expected = os.path.isfile(f"{directory}/macosglass-agent") and os.access(
            f"{directory}/macosglass-agent", os.X_OK
        )
        self.res = self._initial_res()

    def _initial_res(self):
        base = {"case": self.case, "done": False, "step": "start", "fails": [], "qml_errors": None}
        if self.case == "memory":
            base.update(expected=int(self.subarg or 0), notif_count=None, mem_mb=None, reached_end=None)
        elif self.case == "scroll":
            base.update(
                notif_count=None, max_held=None, max_list_count=None, freeze_ms=None,
                reached_end=None, returned_top=None, duplicate_key=None,
                min_older=None, max_newer=None, min_newer_return=None,
                scroll_px_per_s=None, max_step_px=None, page_changes=None,
                down_ms=None, up_ms=None,
            )
        elif self.case == "open":
            base.update(notif_count=None, open_ms=None, expand_ms=None, open_rows_ms=None, expand_rows_ms=None)
        elif self.case == "burst-closed":
            base.update(
                freeze_ms=None, stored=None, notif_count=None,
                panel_stayed_closed=None, rows_while_closed=None,
            )
        elif self.case == "burst-open":
            base.update(freeze_ms=None, stored=None, notif_count=None, panel_stayed_open=None)
        elif self.case == "clear":
            base.update(
                initial_count=None, initial_plasma=None, freeze_ms=None,
                remaining_rows=None, remaining_stored=None, remaining_plasma=None,
                clear_elapsed_ms=None,
            )
        elif self.case == "cycles":
            base.update(
                notif_count=None, cycles_done=0,
                mem_0=None, mem_50=None, mem_100=None, mem_series=[],
            )
        elif self.case == "kill":
            base.update(
                initial_count=None, shell_alive=None, fell_back=None,
                plasma_rows_seen=None, recovered=None, recovered_count=None,
                scrolled_newer_before_kill=None,
            )
        elif self.case == "restart":
            base.update(
                initial_count=None, before_had_button=None, restarted_new_pid=None,
                old_pid=self.pid, new_pid=None, after_count=None,
                old_card_present=None, old_card_no_buttons=None, new_card_has_button=None,
            )
        return base

    def save(self):
        with self.lock:
            tmp = f"{self.dir}/history.json.tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.res, f, indent=2)
            os.replace(tmp, f"{self.dir}/history.json")

    def set(self, **values):
        with self.lock:
            self.res.update(values)
        self.save()

    def fail(self, text):
        with self.lock:
            if text not in self.res["fails"]:
                self.res["fails"].append(text)
        self.save()

    def alive(self):
        return _proc_alive(self.pid)

    def mem(self):
        return _read_mem_mb(self.pid)

    def check_shell(self):
        if not self.alive():
            raise Stop("plasmashell died")
        now = time.monotonic()
        if now - self.mem_checked > 2.0:
            self.mem_checked = now
            if self.mem() > MEM_CAP_MB:
                raise Stop(f"plasmashell grew over {MEM_CAP_MB} MB")

    def pause(self, seconds):
        end = time.monotonic() + max(0.0, seconds)
        while time.monotonic() < end:
            self.check_shell()
            time.sleep(max(0.0, min(0.5, end - time.monotonic())))

    def start_sampler(self):
        if self.sampler_thread is not None:
            return
        self.sampler_stop.clear()
        self.sampler_thread = threading.Thread(target=self._sample_loop, daemon=True)
        self.sampler_thread.start()

    def stop_sampler(self):
        self.window = None
        if self.sampler_thread is not None:
            self.sampler_stop.set()
            self.sampler_thread.join(timeout=1.0)
            self.sampler_thread = None

    def _sample_loop(self):
        cur_pid = self.pid
        try:
            last_t, last = time.monotonic(), _ui_times_ns(cur_pid)
        except OSError:
            return
        block, ran, waited, saved = 0.0, 0.0, 0.0, 0.0
        while not self.sampler_stop.is_set():
            time.sleep(0.005)
            if self.pid != cur_pid:
                cur_pid = self.pid
                try:
                    last_t, last = time.monotonic(), _ui_times_ns(cur_pid)
                except OSError:
                    return
                block = ran = waited = 0.0
                continue
            try:
                now, times = time.monotonic(), _ui_times_ns(cur_pid)
            except (OSError, IndexError):
                return
            wall = (now - last_t) * 1000.0
            key = self.window
            if key and (sum(times) - sum(last)) / 1e6 >= 0.75 * wall:
                block += wall
                ran += (times[0] - last[0]) / 1e6
                waited += (times[1] - last[1]) / 1e6
            else:
                block = ran = waited = 0.0
            last_t, last = now, times
            if key:
                with self.lock:
                    prev = self.res.get(key)
                    if prev is None or block > prev:
                        self.res[key] = round(block)
                        # Not judged: tells the widget's own work from a busy machine.
                        self.res[key.replace("_ms", "_run_ms")] = round(ran)
                        self.res[key.replace("_ms", "_wait_ms")] = round(waited)
                        should_save = (now - saved > 0.5)
                    else:
                        should_save = False
                if should_save:
                    self.save()
                    saved = now

    # ---- logging & driver ----

    def log(self, start=0):
        with open(f"{self.dir}/shell.log", encoding="utf-8", errors="replace") as f:
            f.seek(start)
            return f.read()

    def log_size(self):
        try:
            return os.path.getsize(f"{self.dir}/shell.log")
        except OSError:
            return 0

    def command(self, action, args="", limit=15):
        self.seq += 1
        start = self.log_size()
        suffix = f" {args}" if args else ""
        with open(f"{self.dir}/cmd.tmp", "w", encoding="utf-8") as f:
            f.write(f"{self.seq} {action} {SCREEN}{suffix}\n")
        os.replace(f"{self.dir}/cmd.tmp", f"{self.dir}/cmd")
        end = time.monotonic() + limit
        while time.monotonic() < end:
            self.check_shell()
            found = re.search(rf"BENCH {self.seq} (\{{.*\}})", self.log(start))
            if found:
                return json.loads(found.group(1))
            time.sleep(0.05)
        raise Stop(f"no answer to '{action}' within {limit} s")

    def open_panel(self):
        start = self.log_size()
        self.command("open")
        end = time.monotonic() + 15
        while time.monotonic() < end:
            st = self.command("report")
            if st["open"] and not st.get("loading", False):
                return start, st
            time.sleep(0.1)
        raise Stop("the panel did not open within 15 s")

    def close_panel(self):
        self.command("close")
        end = time.monotonic() + 10
        while time.monotonic() < end:
            if not self.command("report")["open"]:
                self.pause(0.15)
                return
            time.sleep(0.05)
        raise Stop("the panel did not close within 10 s")

    def expand_group(self):
        self.command("expand")
        end = time.monotonic() + 15
        while time.monotonic() < end:
            st = self.command("report")
            if st.get("expanded") and st.get("rows", 0) >= 2:
                return st
            time.sleep(0.1)
        raise Stop("the group did not expand within 15 s")

    def panel_closed_since(self, start):
        return f"BENCH-PANEL {SCREEN} closed" in self.log(start)

    def wait_scroll_done(self, direction, start_offset, timeout_s=90):
        self.command("scroll_start", f"{direction} {SCROLL_SPEED_PX_S}")
        end = time.monotonic() + timeout_s
        while time.monotonic() < end:
            self.check_shell()
            text = self.log(start_offset)
            for match in re.finditer(r"BENCH-SCROLL (\{.*\})", text):
                data = json.loads(match.group(1))
                if data.get("dir") == direction and data.get("done"):
                    return data
            time.sleep(0.2)
        try:
            self.command("scroll_stop")
        except Stop:
            pass
        raise Stop(f"scrolling {direction} did not finish within {timeout_s} s")

    def wait_timed(self, kind, start_offset, timeout_s=15):
        end = time.monotonic() + timeout_s
        while time.monotonic() < end:
            self.check_shell()
            text = self.log(start_offset)
            for match in re.finditer(r"BENCH-OPEN (\{.*\})", text):
                data = json.loads(match.group(1))
                if data.get("kind") == kind and data.get("done"):
                    return data
            time.sleep(0.05)
        raise Stop(f"no BENCH-OPEN result for '{kind}' within {timeout_s} s")

    # ---- D-Bus ----

    def connect_bus(self):
        from gi.repository import Gio
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)

    def history_prop(self, name):
        from gi.repository import GLib
        try:
            val = self.bus.call_sync(
                HISTORY_BUS, HISTORY_PATH, "org.freedesktop.DBus.Properties", "Get",
                GLib.Variant("(ss)", (HISTORY_IFACE, name)), None, 0, 2000, None
            ).unpack()[0]
            return val
        except GLib.Error:
            return None

    def wait_driver(self, start_offset=0, timeout_s=40):
        from gi.repository import GLib
        end = time.monotonic() + timeout_s
        while time.monotonic() < end:
            owned = self.bus.call_sync(
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                GLib.Variant("(s)", ("org.freedesktop.Notifications",)), None, 0, 5000, None
            ).unpack()[0]
            if owned and f"DRIVER ready screen={SCREEN}" in self.log(start_offset):
                return
            self.pause(0.2)
        raise Stop(f"driver or notification server not ready after {timeout_s} s")

    def wait_agent_ready(self, timeout_s=30):
        end = time.monotonic() + timeout_s
        while time.monotonic() < end:
            if self.history_prop("Ready") is True:
                return True
            self.pause(0.2)
        return False

    def send_notify(self, app, summary, body="Some text of a normal length for a chat message",
                    actions=None, timeout_ms=1500, no_reply=True):
        from gi.repository import Gio, GLib
        msg = Gio.DBusMessage.new_method_call(
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "Notify",
        )
        msg.set_body(GLib.Variant("(susssasa{sv}i)", (
            app, 0, "dialog-information", summary, body, actions or [], {}, timeout_ms
        )))
        if no_reply:
            msg.set_flags(Gio.DBusMessageFlags.NO_REPLY_EXPECTED)
            self.bus.send_message(msg, Gio.DBusSendMessageFlags.NONE)
            return None
        reply = self.bus.send_message_with_reply_sync(msg, Gio.DBusSendMessageFlags.NONE, 5000, None)
        return reply.get_body().unpack()[0]

    def wait_notif_count(self, expected, timeout_s=15):
        end = time.monotonic() + timeout_s
        last = None
        while time.monotonic() < end:
            st = self.command("report")
            last = st.get("notifCount")
            if last == expected:
                return last
            time.sleep(0.2)
        return last

    def collect_qml_errors(self, ready_offset):
        lines = [
            line for line in self.log(ready_offset).splitlines()
            if QML_ERROR.search(line) and "BENCH" not in line
        ]
        if lines:
            with open(f"{self.dir}/qml-errors.txt", "w", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
        self.set(qml_errors=len(lines))
        return len(lines)

    # ---- case helpers ----

    def prepare_agent(self):
        if self.agent_expected:
            if not self.wait_agent_ready(30):
                raise Stop("agent history did not become ready within 30 s")

    def require_seeded(self, expected):
        self.prepare_agent()
        got = self.wait_notif_count(expected, timeout_s=15 if self.agent_expected else 3)
        self.set(notif_count=got)
        if got != expected:
            self.fail(f"expected {expected} notifications in Center, got {got}")
            return False
        return True

    def count_stored(self, wait_for=None, timeout_s=10):
        end = time.monotonic() + timeout_s
        last = None
        if self.agent_expected:
            while time.monotonic() < end:
                val = self.history_prop("Messages")
                if val is not None:
                    last = int(val)
                    if wait_for is None or last == wait_for:
                        return last
                time.sleep(0.2)
            return last
        while time.monotonic() < end:
            val = self.command("report").get("notifCount")
            last = int(val) if val is not None else 0
            if wait_for is None or last == wait_for:
                return last
            time.sleep(0.2)
        return last

    # ---- cases ----

    def case_memory(self):
        expected = int(self.subarg)
        self.set(step="wait history")
        if not self.require_seeded(expected):
            self.set(mem_mb=self.mem())
            return
        self.set(step="open and expand")
        self.open_panel()
        self.expand_group()
        self.set(step="scroll to end")
        off = self.log_size()
        scroll_res = self.wait_scroll_done("down", off, timeout_s=95)
        self.set(reached_end=(scroll_res.get("reason") == "end"),
                 max_newer=scroll_res.get("maxNewer"), page_changes=scroll_res.get("pageChanges"))
        if scroll_res.get("reason") != "end":
            self.fail(f"scroll did not reach end: {scroll_res.get('reason')}")
        # A list that fits into the memory whole has no pages to go through again.
        if expected > SCROLL_MAX_HELD_LIMIT:
            passes = []
            for turn in (1, 2):
                self.set(step=f"scroll pass {turn}")
                if turn > 1:
                    self.wait_scroll_done("down", self.log_size(), timeout_s=95)
                self.wait_scroll_done("up", self.log_size(), timeout_s=95)
                self.pause(REST_S)
                passes.append(self.mem())
            self.set(passes_mb=passes)
        self.set(step="close and rest")
        self.close_panel()
        self.pause(REST_S)
        self.set(mem_mb=self.mem())

    def case_scroll(self):
        self.set(step="wait history")
        if not self.require_seeded(5000):
            return
        self.set(step="open and expand")
        self.open_panel()
        self.expand_group()
        self.start_sampler()
        self.set(freeze_ms=0)
        self.window = "freeze_ms"

        self.set(step="scroll down")
        off_down = self.log_size()
        down = self.wait_scroll_done("down", off_down, timeout_s=75)
        self.set(step="scroll up")
        off_up = self.log_size()
        up = self.wait_scroll_done("up", off_up, timeout_s=75)
        self.stop_sampler()

        max_held = max(int(down.get("maxHeld", 0)), int(up.get("maxHeld", 0)))
        max_list = max(int(down.get("maxListCount", 0)), int(up.get("maxListCount", 0)))
        dup = bool(down.get("duplicateKey") or up.get("duplicateKey"))
        total_px = float(down.get("totalPx", 0)) + float(up.get("totalPx", 0))
        total_ms = max(1, int(down.get("elapsedMs", 1)) + int(up.get("elapsedMs", 1)))
        self.set(
            max_held=max_held,
            max_list_count=max_list,
            reached_end=(down.get("reason") == "end"),
            returned_top=(up.get("reason") == "top"),
            duplicate_key=dup,
            min_older=int(down.get("minOlder", -1)),
            max_newer=max(int(down.get("maxNewer", 0)), int(up.get("maxNewer", 0))),
            min_newer_return=int(up.get("minNewer", -1)),
            scroll_px_per_s=round(total_px * 1000.0 / total_ms),
            max_step_px=round(max(float(down.get("maxStepPx", 0)), float(up.get("maxStepPx", 0))), 1),
            page_changes=int(down.get("pageChanges", 0)) + int(up.get("pageChanges", 0)),
            down_ms=int(down.get("elapsedMs", 0)),
            up_ms=int(up.get("elapsedMs", 0)),
        )

    def case_open(self):
        self.set(step="wait history")
        if not self.require_seeded(5000):
            return
        self.pause(1.0)
        self.set(step="timed first open")
        off_open = self.log_size()
        self.command("open_timed")
        t_open = self.wait_timed("open", off_open, timeout_s=15)
        self.set(open_ms=int(t_open["frameMs"]), open_rows_ms=int(t_open["rowsMs"]))
        self.pause(1.0)
        self.set(step="timed group expand")
        off_exp = self.log_size()
        self.command("expand_timed")
        t_exp = self.wait_timed("expand", off_exp, timeout_s=15)
        self.set(expand_ms=int(t_exp["frameMs"]), expand_rows_ms=int(t_exp["rowsMs"]))

    def _run_burst(self, keep_open):
        self.set(step="wait ready")
        self.prepare_agent()
        opened_off = None
        if keep_open:
            opened_off, _ = self.open_panel()
            self.pause(0.5)
        self.start_sampler()
        self.set(freeze_ms=0)
        self.window = "freeze_ms"

        self.set(step="burst")
        t0 = time.monotonic()
        for i in range(BURST_MESSAGES):
            self.send_notify(f"App {i % 20}", f"Message {i}")
            if i % 50 == 0:
                self.check_shell()
            target = t0 + (i + 1) * BURST_DURATION_S / BURST_MESSAGES
            sleep_s = target - time.monotonic()
            if sleep_s > 0:
                time.sleep(sleep_s)

        self.set(step="settle")
        self.pause(5.0)
        self.stop_sampler()

        stored = self.count_stored(wait_for=BURST_MESSAGES, timeout_s=10)
        st = self.command("report")
        self.set(stored=stored, notif_count=st.get("notifCount"))
        if keep_open:
            stayed = bool(st.get("open")) and not self.panel_closed_since(opened_off)
            self.set(panel_stayed_open=stayed, uses_history=st.get("usesHistory"),
                     rows_open=st.get("rows"), cards_open=st.get("cards"))
        else:
            self.set(panel_stayed_closed=(not st.get("open")), rows_while_closed=st.get("rows"))

    def case_burst_closed(self):
        self._run_burst(keep_open=False)

    def case_burst_open(self):
        self._run_burst(keep_open=True)

    def case_clear(self):
        self.set(step="send 1000")
        self.prepare_agent()
        t0 = time.monotonic()
        for i in range(CLEAR_MESSAGES):
            self.send_notify(f"ClearApp {i % 20}", f"Clear {i}", timeout_ms=1500)
            if i % 50 == 0:
                self.check_shell()
            target = t0 + (i + 1) * CLEAR_DURATION_S / CLEAR_MESSAGES
            sleep_s = target - time.monotonic()
            if sleep_s > 0:
                time.sleep(sleep_s)
        self.pause(2.0)

        self.set(step="open and check count")
        self.open_panel()
        init_st = self.command("report")
        init_count = init_st.get("notifCount")
        init_plasma = init_st.get("plasmaRows")
        self.set(initial_count=init_count, initial_plasma=init_plasma)
        if init_count != CLEAR_MESSAGES:
            # Also try waiting briefly in case agent batches are still flushing.
            got = self.wait_notif_count(CLEAR_MESSAGES, timeout_s=8)
            init_st = self.command("report")
            self.set(initial_count=got, initial_plasma=init_st.get("plasmaRows"))
            if got != CLEAR_MESSAGES:
                self.fail(f"expected {CLEAR_MESSAGES} messages before Clear All, got {got}")
                return

        self.set(step="clear and wait undo")
        self.start_sampler()
        self.set(freeze_ms=0)
        self.window = "freeze_ms"
        clear_t0 = time.monotonic()
        self.command("clear", limit=30)

        deadline = clear_t0 + 20.0
        min_end = clear_t0 + 8.5
        st = self.command("report")
        while time.monotonic() < deadline:
            self.pause(0.3)
            st = self.command("report")
            if time.monotonic() >= min_end:
                if st.get("closingLeft", 0) == 0 and st.get("plasmaRows", 0) == 0:
                    break
        self.stop_sampler()
        rem_stored = self.count_stored(wait_for=0, timeout_s=5)
        self.set(
            clear_elapsed_ms=round((time.monotonic() - clear_t0) * 1000),
            remaining_rows=st.get("rows"),
            remaining_stored=rem_stored,
            remaining_plasma=st.get("plasmaRows"),
        )

    def case_cycles(self):
        self.set(step="wait history")
        if not self.require_seeded(5000):
            return
        self.set(step="warm-up cycle")
        self.open_panel()
        self.expand_group()
        self.close_panel()
        self.pause(REST_S)
        mem0 = self.mem()
        self.set(mem_0=mem0)
        series = [{"cycle": 0, "mem_mb": mem0}]

        for i in range(1, CYCLES_COUNT + 1):
            self.set(step=f"cycle {i}")
            self.open_panel()
            self.expand_group()
            self.close_panel()
            self.set(cycles_done=i)
            if i % 10 == 0:
                if i in (50, 100):
                    self.pause(REST_S)
                m = self.mem()
                series.append({"cycle": i, "mem_mb": m})
                updates = {"mem_series": series}
                if i == 50:
                    updates["mem_50"] = m
                elif i == 100:
                    updates["mem_100"] = m
                self.set(**updates)

    def case_kill(self):
        self.set(step="wait history")
        if not self.require_seeded(KILL_INITIAL_EXPECTED):
            return
        self.set(initial_count=KILL_INITIAL_EXPECTED)

        agent_pid_str = os.environ.get("BENCH_AGENT_PID", "").strip()
        if not agent_pid_str.isdigit():
            raise Stop("BENCH_AGENT_PID is missing")
        agent_pid = int(agent_pid_str)

        self.set(step="send live messages")
        for i in range(KILL_LIVE_EXPECTED):
            self.send_notify(f"LiveApp {i}", f"Live {i}", timeout_ms=5000)
        end_live = time.monotonic() + 15
        plasma_ok = False
        while time.monotonic() < end_live:
            st = self.command("report")
            if st.get("plasmaRows", 0) == KILL_LIVE_EXPECTED and st.get("notifCount") == KILL_INITIAL_EXPECTED:
                plasma_ok = True
                break
            time.sleep(0.2)
        if not plasma_ok:
            st = self.command("report")
            self.fail(
                f"expected {KILL_LIVE_EXPECTED} live Plasma rows and {KILL_INITIAL_EXPECTED} stored, "
                f"got plasmaRows={st.get('plasmaRows')} notifCount={st.get('notifCount')}"
            )

        self.set(step="open and scroll")
        self.open_panel()
        self.expand_group()
        self.command("scroll_start", f"down {SCROLL_SPEED_PX_S}")
        scrolled = False
        end = time.monotonic() + 20
        while time.monotonic() < end:
            st = self.command("report")
            if st.get("newer", 0) > 0:
                scrolled = True
                break
            time.sleep(0.15)
        self.set(scrolled_newer_before_kill=scrolled)

        self.set(step="kill agent while scrolling")
        try:
            os.kill(agent_pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        self.pause(1.0)
        try:
            self.command("scroll_stop")
        except Stop:
            pass
        alive = self.alive()
        self.set(shell_alive=alive)
        if not alive:
            raise Stop("plasmashell died when agent was killed")

        self.set(step="verify fallback to Plasma list")
        self.close_panel()
        self.pause(0.5)
        _, fb = self.open_panel()
        fell_back = (fb.get("usesHistory") is False)
        plasma_seen = int(fb.get("rows", 0))
        self.set(fell_back=fell_back, plasma_rows_seen=plasma_seen)

        self.set(step="restart agent")
        with open(f"{self.dir}/agent.log", "ab") as log_f:
            proc = subprocess.Popen([f"{self.dir}/macosglass-agent"], stdout=log_f, stderr=log_f)
            self.extra_agent_pid = proc.pid
        if not self.wait_agent_ready(30):
            raise Stop("restarted agent did not become ready within 30 s")

        self.set(step="verify history recovery")
        self.close_panel()
        self.pause(0.5)
        _, rec = self.open_panel()
        rec_end = time.monotonic() + 15
        while time.monotonic() < rec_end:
            if rec.get("usesHistory") is True and rec.get("notifCount", 0) >= KILL_INITIAL_EXPECTED:
                break
            time.sleep(0.2)
            rec = self.command("report")
        self.set(
            recovered=(rec.get("usesHistory") is True),
            recovered_count=rec.get("notifCount"),
            shell_alive=self.alive(),
        )

    def _kill_pid_wait(self, pid, timeout_s=5.0):
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            return
        end = time.monotonic() + timeout_s
        while time.monotonic() < end:
            if not _proc_alive(pid):
                return
            time.sleep(0.1)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        end = time.monotonic() + 2.0
        while time.monotonic() < end and _proc_alive(pid):
            time.sleep(0.05)

    def case_restart(self):
        self.set(step="wait history")
        if not self.require_seeded(RESTART_INITIAL_EXPECTED):
            return
        self.set(initial_count=RESTART_INITIAL_EXPECTED)

        self.set(step="send action notification")
        self.send_notify("RestartBefore", "BeforeRestart", actions=["open", "Open"], timeout_ms=5000)
        end_before = time.monotonic() + 15
        while time.monotonic() < end_before:
            st = self.command("report")
            if st.get("plasmaRows", 0) >= 1 and st.get("notifCount") == RESTART_INITIAL_EXPECTED:
                break
            time.sleep(0.2)

        self.open_panel()
        before = []
        end_insp = time.monotonic() + 10
        while time.monotonic() < end_insp:
            before = self.command("inspect", "BeforeRestart").get("matches", [])
            if any(not m["isGroup"] for m in before):
                break
            time.sleep(0.2)
        before_btn = any(
            not m["isGroup"] and m["notificationId"] > 0 and (m["actionsCount"] > 0 or m["hasDefaultAction"])
            for m in before
        )
        self.set(before_had_button=before_btn)
        self.close_panel()

        self.set(step="restart plasmashell")
        old_pid = self.pid
        log_off = self.log_size()
        self._kill_pid_wait(old_pid)

        env = os.environ.copy()
        env["QML_XHR_ALLOW_FILE_READ"] = "1"
        with open(f"{self.dir}/shell.log", "ab") as log_f:
            proc = subprocess.Popen(
                ["plasmashell", "--no-respawn"], stdout=log_f, stderr=log_f, env=env
            )
        self.pid = proc.pid
        with open(f"{self.dir}/shell.pid", "w", encoding="utf-8") as f:
            f.write(f"{self.pid}\n")
        self.set(new_pid=self.pid, restarted_new_pid=(self.pid != old_pid))

        self.wait_driver(start_offset=log_off, timeout_s=45)
        self.prepare_agent()
        after_count = self.wait_notif_count(RESTART_INITIAL_EXPECTED, timeout_s=15)
        self.set(after_count=after_count)

        self.set(step="verify old card has no buttons")
        self.open_panel()
        # The same application and Plasma's number again as before the restart: an old message
        # that kept its number would take the new one's buttons.
        self.send_notify("RestartBefore", "AfterRestart", actions=["open", "Open"], timeout_ms=5000)
        end_after = time.monotonic() + 15
        while time.monotonic() < end_after:
            if self.command("inspect", "AfterRestart").get("matches"):
                break
            time.sleep(0.2)
        # The two are a group now: the old card shows in the open one.
        self.command("expand")
        while time.monotonic() < end_after:
            if all(any(not m["isGroup"] for m in self.command("inspect", needle).get("matches", []))
                   for needle in ("BeforeRestart", "AfterRestart")):
                break
            time.sleep(0.2)
        self.pause(0.5)

        old_matches = [m for m in self.command("inspect", "BeforeRestart").get("matches", []) if not m["isGroup"]]
        new_matches = [m for m in self.command("inspect", "AfterRestart").get("matches", []) if not m["isGroup"]]
        old_present = len(old_matches) == 1
        old_no_btn = old_present and all(
            m["notificationId"] == 0 and m["actionsCount"] == 0 and not m["hasDefaultAction"]
            for m in old_matches
        )
        new_has_btn = any(
            m["notificationId"] > 0 and (m["actionsCount"] > 0 or m["hasDefaultAction"])
            for m in new_matches
        )
        self.set(
            old_card_present=old_present,
            old_card_no_buttons=old_no_btn,
            new_card_has_button=new_has_btn,
        )

    def run(self):
        limit_s = 220 if self.case in ("burst-closed", "burst-open", "clear", "cycles") else 110
        if self.case == "memory":
            limit_s = 320

        def too_long(*_):
            raise Stop(f"case took longer than {limit_s} s")

        signal.signal(signal.SIGALRM, too_long)
        signal.alarm(limit_s)
        t_start = time.monotonic()
        self.save()
        ready_off = 0
        try:
            self.set(step="waiting for driver")
            self.connect_bus()
            self.wait_driver(0, timeout_s=45)
            ready_off = self.log_size()
            method = getattr(self, "case_" + self.case.replace("-", "_"))
            method()
            self.check_shell()
            self.collect_qml_errors(ready_off)
            self.set(done=True, step="end", elapsed_s=round(time.monotonic() - t_start, 2))
        except Stop as stop:
            signal.alarm(0)
            self.fail(str(stop))
            self.set(elapsed_s=round(time.monotonic() - t_start, 2))
            try:
                self.collect_qml_errors(ready_off)
            except OSError:
                pass
            if self.alive():
                os.kill(self.pid, signal.SIGKILL)
        finally:
            signal.alarm(0)
            self.stop_sampler()
            if self.extra_agent_pid is not None:
                self._kill_pid_wait(self.extra_agent_pid, timeout_s=3.0)


# ---- combining & judging ----

def combine_memory(out_path, paths_100, paths_5000):
    def load_runs(paths):
        runs = []
        for p in paths:
            try:
                with open(p, encoding="utf-8") as f:
                    runs.append(json.load(f))
            except (OSError, json.JSONDecodeError) as e:
                runs.append({"done": False, "step": f"missing ({e})", "fails": [], "notif_count": None, "mem_mb": None})
        return runs

    runs_100 = load_runs(paths_100)
    runs_5000 = load_runs(paths_5000)
    data = {
        "case": "memory",
        "done": all(r.get("done") for r in runs_100 + runs_5000) and len(runs_100) == MEMORY_RUNS and len(runs_5000) == MEMORY_RUNS,
        "step": "end",
        "fails": [],
        "runs_100": runs_100,
        "runs_5000": runs_5000,
    }
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)


def _missing(res, keys, fails):
    bad = False
    for k in keys:
        if res.get(k) is None:
            fails.append(f"missing {k}")
            bad = True
    return bad


def _check_qml_errors(res, fails):
    q = res.get("qml_errors")
    if q is None:
        fails.append("missing qml_errors")
    elif q > 0:
        fails.append(f"{q} QML error line(s)")


def _split(res):
    if res.get("freeze_run_ms") is None:
        return ""
    return f", running {res['freeze_run_ms']} ms, waiting for a CPU {res.get('freeze_wait_ms', '?')} ms"


def judge_data(case, res):
    fails = list(res.get("fails") or [])
    if case == "memory":
        runs_100 = res.get("runs_100")
        runs_5000 = res.get("runs_5000")
        if not isinstance(runs_100, list) or not isinstance(runs_5000, list):
            return 1, f"FAIL memory: missing runs lists"
        if len(runs_100) != MEMORY_RUNS or len(runs_5000) != MEMORY_RUNS:
            fails.append(f"expected {MEMORY_RUNS}+{MEMORY_RUNS} runs, got {len(runs_100)}+{len(runs_5000)}")
        vals = {100: [], 5000: []}
        growths = []
        for expected, runs in ((100, runs_100), (5000, runs_5000)):
            for i, r in enumerate(runs, 1):
                tag = f"{expected}#{i}"
                for rf in r.get("fails") or []:
                    fails.append(f"{tag}: {rf}")
                if not r.get("done"):
                    fails.append(f"{tag} stopped at step '{r.get('step', '?')}'")
                if r.get("notif_count") != expected:
                    fails.append(f"{tag} notif_count {r.get('notif_count')} != {expected}")
                errors = []
                _check_qml_errors(r, errors)
                fails.extend(f"{tag}: {e}" for e in errors)
                # A run that the list cannot hold whole has to have gone through its pages.
                if expected > SCROLL_MAX_HELD_LIMIT:
                    newer, pages = r.get("max_newer"), r.get("page_changes")
                    if newer is None or newer < expected - SCROLL_MAX_HELD_LIMIT:
                        fails.append(f"{tag} max_newer {newer} < {expected - SCROLL_MAX_HELD_LIMIT}")
                    if pages is None or pages < 1:
                        fails.append(f"{tag} page_changes {pages} < 1")
                    passes = r.get("passes_mb")
                    if not isinstance(passes, list) or len(passes) != 2 or None in passes:
                        fails.append(f"{tag} missing passes_mb")
                    else:
                        growth = round(passes[1] - passes[0], 2)
                        growths.append(growth)
                        if growth > MEMORY_GROWTH_LIMIT_MB:
                            fails.append(f"{tag} grew by {growth:.1f} MB > {MEMORY_GROWTH_LIMIT_MB:g} MB in the second pass")
                m = r.get("mem_mb")
                if m is None:
                    fails.append(f"{tag} missing mem_mb")
                else:
                    vals[expected].append(float(m))
        med_100 = statistics.median(vals[100]) if len(vals[100]) == MEMORY_RUNS else None
        med_5000 = statistics.median(vals[5000]) if len(vals[5000]) == MEMORY_RUNS else None
        diff = round(med_5000 - med_100, 2) if (med_100 is not None and med_5000 is not None) else None
        s100 = ",".join(f"{v:.1f}" for v in vals[100]) if vals[100] else "?"
        s5000 = ",".join(f"{v:.1f}" for v in vals[5000]) if vals[5000] else "?"
        m100 = f"{med_100:.1f}" if med_100 is not None else "?"
        m5000 = f"{med_5000:.1f}" if med_5000 is not None else "?"
        ds = f"{diff:.1f}" if diff is not None else "?"
        numbers = (
            f"100=[{s100}] med {m100} MB, 5000=[{s5000}] med {m5000} MB, "
            f"diff {ds} MB (not judged), second pass grew by [{','.join(f'{g:.1f}' for g in growths) or '?'}] MB "
            f"(limit <= {MEMORY_GROWTH_LIMIT_MB:g} MB)"
        )
        if fails:
            return 1, f"FAIL memory: {'; '.join(fails)} | {numbers}"
        return 0, f"PASS memory: {numbers}"

    if not res.get("done"):
        fails.append(f"stopped at step '{res.get('step', '?')}'")
    _check_qml_errors(res, fails)

    if case == "scroll":
        _missing(res, ("notif_count", "max_held", "freeze_ms", "reached_end", "returned_top",
                       "min_older", "min_newer_return", "max_newer", "page_changes"), fails)
        # An end reached without the pages between says nothing about 5000 messages.
        for key, low, high in (("max_held", 100, None), ("min_older", 0, 0), ("min_newer_return", 0, 0),
                               ("max_newer", 5000 - SCROLL_MAX_HELD_LIMIT, None), ("page_changes", 1, None)):
            value = res.get(key)
            if value is not None and (value < low or high is not None and value > high):
                fails.append(f"{key} {value}, expected {low}" + ("" if high == low else " or more"))
        if res.get("notif_count") is not None and res["notif_count"] != 5000:
            fails.append(f"notif_count {res['notif_count']} != 5000")
        if res.get("reached_end") is False:
            fails.append("did not reach end")
        if res.get("returned_top") is False:
            fails.append("did not return to top")
        if res.get("duplicate_key") is True:
            fails.append("duplicate row key seen")
        if res.get("max_held") is not None and res["max_held"] > SCROLL_MAX_HELD_LIMIT:
            fails.append(f"max_held {res['max_held']} > {SCROLL_MAX_HELD_LIMIT}")
        if res.get("freeze_ms") is not None and res["freeze_ms"] > SCROLL_FREEZE_LIMIT_MS:
            fails.append(f"freeze {res['freeze_ms']} ms > {SCROLL_FREEZE_LIMIT_MS} ms")
        numbers = (
            f"notif_count {res.get('notif_count', '?')}, max_held {res.get('max_held', '?')} "
            f"(limit <= {SCROLL_MAX_HELD_LIMIT}), freeze {res.get('freeze_ms', '?')} ms "
            f"(limit <= {SCROLL_FREEZE_LIMIT_MS} ms{_split(res)}), end={res.get('reached_end')}, top={res.get('returned_top')}, "
            f"speed {res.get('scroll_px_per_s', '?')} px/s, pages {res.get('page_changes', '?')}"
        )

    elif case == "open":
        _missing(res, ("notif_count", "open_ms", "expand_ms"), fails)
        if res.get("notif_count") is not None and res["notif_count"] != 5000:
            fails.append(f"notif_count {res['notif_count']} != 5000")
        if res.get("open_ms") is not None and res["open_ms"] > OPEN_FIRST_LIMIT_MS:
            fails.append(f"open {res['open_ms']} ms > {OPEN_FIRST_LIMIT_MS} ms")
        if res.get("expand_ms") is not None and res["expand_ms"] > OPEN_EXPAND_LIMIT_MS:
            fails.append(f"expand {res['expand_ms']} ms > {OPEN_EXPAND_LIMIT_MS} ms")
        numbers = (
            f"notif_count {res.get('notif_count', '?')}, open {res.get('open_ms', '?')} ms "
            f"(limit <= {OPEN_FIRST_LIMIT_MS} ms, rows {res.get('open_rows_ms', '?')} ms), "
            f"expand {res.get('expand_ms', '?')} ms (limit <= {OPEN_EXPAND_LIMIT_MS} ms, "
            f"rows {res.get('expand_rows_ms', '?')} ms)"
        )

    elif case in ("burst-closed", "burst-open"):
        _missing(res, ("freeze_ms", "stored", "notif_count"), fails)
        if res.get("notif_count") is not None and res["notif_count"] != BURST_STORED_EXPECTED:
            fails.append(f"notif_count {res['notif_count']} != {BURST_STORED_EXPECTED}")
        if case == "burst-closed":
            _missing(res, ("rows_while_closed",), fails)
            if res.get("rows_while_closed"):
                fails.append(f"rows_while_closed {res['rows_while_closed']} != 0")
        else:
            _missing(res, ("uses_history", "rows_open", "cards_open"), fails)
            if res.get("uses_history") is False:
                fails.append("uses_history is false: the history was not in use")
            if res.get("rows_open") is not None and res["rows_open"] < BURST_ROWS_EXPECTED:
                fails.append(f"rows_open {res['rows_open']} < {BURST_ROWS_EXPECTED}")
            if res.get("cards_open") == 0:
                fails.append("cards_open 0: nothing was shown")
        if res.get("freeze_ms") is not None and res["freeze_ms"] > BURST_FREEZE_LIMIT_MS:
            fails.append(f"freeze {res['freeze_ms']} ms > {BURST_FREEZE_LIMIT_MS} ms")
        if res.get("stored") is not None and res["stored"] != BURST_STORED_EXPECTED:
            fails.append(f"stored {res['stored']} != {BURST_STORED_EXPECTED}")
        if case == "burst-closed" and res.get("panel_stayed_closed") is False:
            fails.append("panel opened during burst")
        if case == "burst-open" and res.get("panel_stayed_open") is False:
            fails.append("panel closed during burst")
        numbers = (
            f"freeze {res.get('freeze_ms', '?')} ms (limit <= {BURST_FREEZE_LIMIT_MS} ms{_split(res)}), "
            f"stored {res.get('stored', '?')} (limit == {BURST_STORED_EXPECTED}), "
            f"notif_count {res.get('notif_count', '?')}"
        )

    elif case == "clear":
        _missing(res, ("initial_count", "initial_plasma", "freeze_ms", "remaining_rows", "remaining_stored",
                       "remaining_plasma"), fails)
        if res.get("initial_plasma") is not None and res["initial_plasma"] != CLEAR_INITIAL_EXPECTED:
            fails.append(f"initial_plasma {res['initial_plasma']} != {CLEAR_INITIAL_EXPECTED}")
        if res.get("initial_count") is not None and res["initial_count"] != CLEAR_INITIAL_EXPECTED:
            fails.append(f"initial_count {res['initial_count']} != {CLEAR_INITIAL_EXPECTED}")
        if res.get("freeze_ms") is not None and res["freeze_ms"] > CLEAR_FREEZE_LIMIT_MS:
            fails.append(f"freeze {res['freeze_ms']} ms > {CLEAR_FREEZE_LIMIT_MS} ms")
        for key in ("remaining_rows", "remaining_stored", "remaining_plasma"):
            if res.get(key) is not None and res[key] != 0:
                fails.append(f"{key} {res[key]} != 0")
        numbers = (
            f"initial {res.get('initial_count', '?')} (limit == {CLEAR_INITIAL_EXPECTED}), "
            f"freeze {res.get('freeze_ms', '?')} ms (limit <= {CLEAR_FREEZE_LIMIT_MS} ms{_split(res)}), "
            f"left rows={res.get('remaining_rows', '?')} stored={res.get('remaining_stored', '?')} "
            f"plasma={res.get('remaining_plasma', '?')}"
        )

    elif case == "cycles":
        _missing(res, ("notif_count", "cycles_done", "mem_50", "mem_100"), fails)
        if res.get("notif_count") is not None and res["notif_count"] != 5000:
            fails.append(f"notif_count {res['notif_count']} != 5000")
        if res.get("cycles_done") is not None and res["cycles_done"] != CYCLES_COUNT:
            fails.append(f"cycles_done {res['cycles_done']} != {CYCLES_COUNT}")
        growth = None
        if res.get("mem_50") is not None and res.get("mem_100") is not None:
            growth = round(float(res["mem_100"]) - float(res["mem_50"]), 2)
            if growth > CYCLES_GROWTH_LIMIT_MB:
                fails.append(f"growth {growth:.1f} MB > {CYCLES_GROWTH_LIMIT_MB:g} MB")
        gs = f"{growth:.1f}" if growth is not None else "?"
        numbers = (
            f"notif_count {res.get('notif_count', '?')}, cycles {res.get('cycles_done', '?')}/{CYCLES_COUNT}, "
            f"mem 0/50/100={res.get('mem_0', '?')}/{res.get('mem_50', '?')}/{res.get('mem_100', '?')} MB, "
            f"last50 growth {gs} MB (limit <= {CYCLES_GROWTH_LIMIT_MB:g} MB)"
        )

    elif case == "kill":
        _missing(res, ("initial_count", "shell_alive", "fell_back", "plasma_rows_seen", "recovered", "recovered_count",
                       "scrolled_newer_before_kill"), fails)
        if res.get("scrolled_newer_before_kill") is False:
            fails.append("scrolled_newer_before_kill is false: no page before the kill")
        if res.get("initial_count") is not None and res["initial_count"] != KILL_INITIAL_EXPECTED:
            fails.append(f"initial_count {res['initial_count']} != {KILL_INITIAL_EXPECTED}")
        if res.get("shell_alive") is False:
            fails.append("plasmashell crashed")
        if res.get("fell_back") is False:
            fails.append("did not fall back to Plasma list")
        if res.get("plasma_rows_seen") is not None and res["plasma_rows_seen"] < KILL_LIVE_EXPECTED:
            fails.append(f"plasma_rows_seen {res['plasma_rows_seen']} < {KILL_LIVE_EXPECTED}")
        if res.get("recovered") is False:
            fails.append("did not recover history")
        if res.get("recovered_count") is not None and res["recovered_count"] < KILL_INITIAL_EXPECTED:
            fails.append(f"recovered_count {res['recovered_count']} < {KILL_INITIAL_EXPECTED}")
        numbers = (
            f"initial {res.get('initial_count', '?')}, alive={res.get('shell_alive')}, "
            f"fell_back={res.get('fell_back')}, plasma_rows={res.get('plasma_rows_seen', '?')} "
            f"(>= {KILL_LIVE_EXPECTED}), recovered={res.get('recovered')}, "
            f"recovered_count={res.get('recovered_count', '?')} (>= {KILL_INITIAL_EXPECTED}), "
            f"qml_errors={res.get('qml_errors', '?')}"
        )

    elif case == "restart":
        _missing(res, (
            "initial_count", "before_had_button", "restarted_new_pid", "after_count",
            "old_card_present", "old_card_no_buttons", "new_card_has_button",
        ), fails)
        if res.get("initial_count") is not None and res["initial_count"] != RESTART_INITIAL_EXPECTED:
            fails.append(f"initial_count {res['initial_count']} != {RESTART_INITIAL_EXPECTED}")
        if res.get("before_had_button") is False:
            fails.append("old card had no button before restart")
        if res.get("restarted_new_pid") is False:
            fails.append("plasmashell pid did not change")
        if res.get("after_count") is not None and res["after_count"] < RESTART_INITIAL_EXPECTED:
            fails.append(f"after_count {res['after_count']} < {RESTART_INITIAL_EXPECTED}")
        if res.get("old_card_present") is False:
            fails.append("old card missing after restart")
        if res.get("old_card_no_buttons") is False:
            fails.append("old card still has buttons or plasma id")
        if res.get("new_card_has_button") is False:
            fails.append("new card lost its button after restart")
        numbers = (
            f"initial {res.get('initial_count', '?')}, before_btn={res.get('before_had_button')}, "
            f"new_pid={res.get('restarted_new_pid')}, after_count={res.get('after_count', '?')}, "
            f"old_present={res.get('old_card_present')}, old_no_btn={res.get('old_card_no_buttons')}, "
            f"new_btn={res.get('new_card_has_button')}, qml_errors={res.get('qml_errors', '?')}"
        )
    else:
        return 2, f"FAIL {case}: unknown case"

    if fails:
        return 1, f"FAIL {case}: {'; '.join(fails)} | {numbers}"
    return 0, f"PASS {case}: {numbers}"


def judge(case, path):
    with open(path, encoding="utf-8") as f:
        res = json.load(f)
    return judge_data(case, res)


if __name__ == "__main__":
    if len(sys.argv) in (5, 6) and sys.argv[1] == "run" and sys.argv[2] in CASES:
        sub = sys.argv[5] if len(sys.argv) == 6 else ""
        HistoryBench(sys.argv[2], int(sys.argv[3]), sys.argv[4], sub).run()
    elif len(sys.argv) == 4 and sys.argv[1] == "judge":
        rc, line = judge(sys.argv[2], sys.argv[3])
        print(line)
        sys.exit(rc)
    elif len(sys.argv) >= 5 and sys.argv[1] == "combine-memory":
        out_p = sys.argv[2]
        half = (len(sys.argv) - 3) // 2
        combine_memory(out_p, sys.argv[3:3 + half], sys.argv[3 + half:])
    else:
        sys.exit(__doc__)
