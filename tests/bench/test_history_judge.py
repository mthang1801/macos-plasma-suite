#!/usr/bin/env python3
"""Unit tests for history.py judging logic (no plasmashell required)."""

import json
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import history


def memory_data(**overrides):
    data = {
        "done": True,
        "step": "end",
        "fails": [],
        "runs_100": [
            {"done": True, "step": "end", "fails": [], "notif_count": 100, "mem_mb": 200.0, "qml_errors": 0},
            {"done": True, "step": "end", "fails": [], "notif_count": 100, "mem_mb": 201.0, "qml_errors": 0},
            {"done": True, "step": "end", "fails": [], "notif_count": 100, "mem_mb": 199.0, "qml_errors": 0},
        ],
        "runs_5000": [
            {"done": True, "step": "end", "fails": [], "notif_count": 5000, "mem_mb": 204.0, "qml_errors": 0,
             "max_newer": 4850, "page_changes": 95, "passes_mb": [210.0, 211.0]},
            {"done": True, "step": "end", "fails": [], "notif_count": 5000, "mem_mb": 205.0, "qml_errors": 0,
             "max_newer": 4850, "page_changes": 95, "passes_mb": [210.0, 211.0]},
            {"done": True, "step": "end", "fails": [], "notif_count": 5000, "mem_mb": 206.0, "qml_errors": 0,
             "max_newer": 4850, "page_changes": 95, "passes_mb": [210.0, 211.0]},
        ],
    }
    data.update(overrides)
    return data


def base_case(case):
    defaults = {
        "scroll": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "notif_count": 5000, "max_held": 150, "freeze_ms": 50,
            "reached_end": True, "returned_top": True, "duplicate_key": False,
            "min_older": 0, "max_newer": 4850, "min_newer_return": 0,
            "scroll_px_per_s": 10500, "page_changes": 190,
        },
        "open": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "notif_count": 5000, "open_ms": 50, "expand_ms": 100,
            "open_rows_ms": 20, "expand_rows_ms": 40,
        },
        "burst-closed": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "freeze_ms": 100, "stored": 2000, "notif_count": 2000,
            "panel_stayed_closed": True, "rows_while_closed": 0,
        },
        "burst-open": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "freeze_ms": 100, "stored": 2000, "notif_count": 2000,
            "panel_stayed_open": True, "uses_history": True, "rows_open": 40, "cards_open": 9,
        },
        "clear": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "initial_count": 1000, "initial_plasma": 1000, "freeze_ms": 100,
            "remaining_rows": 0, "remaining_stored": 0, "remaining_plasma": 0,
        },
        "cycles": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "notif_count": 5000, "cycles_done": 100,
            "mem_0": 200.0, "mem_50": 210.0, "mem_100": 211.0,
        },
        "kill": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "initial_count": 5000, "shell_alive": True,
            "fell_back": True, "plasma_rows_seen": 3,
            "recovered": True, "recovered_count": 5003, "scrolled_newer_before_kill": True,
        },
        "restart": {
            "done": True, "step": "end", "fails": [], "qml_errors": 0,
            "initial_count": 5000, "before_had_button": True,
            "restarted_new_pid": True, "after_count": 5000,
            "old_card_present": True, "old_card_no_buttons": True,
            "new_card_has_button": True,
        },
    }
    return dict(defaults[case])


class Desktop:
    """The list as the widget shows it: an application with more than one message is a group,
    and a copy of Plasma belongs to the message of its application with its number. A broken
    agent keeps the numbers of before a restart of plasmashell."""

    def __init__(self, broken):
        self.broken = broken
        self.messages = []
        self.restart()

    def send(self, app, summary):
        self.messages.append({"app": app, "summary": summary, "number": self.next_number, "live": True})
        self.next_number += 1

    def close(self):
        self.open_group = None

    def restart(self):
        self.next_number = 1
        self.open_group = None
        for message in self.messages:
            message["live"] = False
            if not self.broken:
                message["number"] = 0

    def rows(self):
        newest = self.messages[::-1]
        for app in dict.fromkeys(m["app"] for m in newest):
            own = [m for m in newest if m["app"] == app]
            if len(own) == 1:
                yield own[0], False
                continue
            yield own[0], True
            for message in own if app == self.open_group else own[:1]:
                yield message, False

    def command(self, action, args):
        if action == "expand":
            self.open_group = next((m["app"] for m, is_group in self.rows() if is_group), None)
        matches = []
        for message, is_group in self.rows() if action == "inspect" else ():
            if args not in message["summary"] and args not in message["app"]:
                continue
            copy = any(c["live"] and c["app"] == message["app"] and c["number"] == message["number"]
                       for c in self.messages)
            matches.append({"isGroup": is_group, "notificationId": message["number"] if copy else 0,
                            "actionsCount": 1 if copy else 0, "hasDefaultAction": False})
        return {"matches": matches, "plasmaRows": sum(m["live"] for m in self.messages), "notifCount": 5000}


class HistoryJudgeTest(unittest.TestCase):
    def judge(self, case, data):
        with tempfile.TemporaryDirectory(prefix="history-judge-test-") as d:
            path = os.path.join(d, f"{case}.json")
            with open(path, "w", encoding="utf-8") as f:
                json.dump(data, f)
            return history.judge(case, path)

    # ---- memory ----

    def test_memory_growth_limit_just_met(self):
        rc, line = self.judge("memory", memory_data())
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS memory:"), line)
        self.assertIn("<= 1", line)

    def test_memory_growth_limit_just_missed(self):
        d = memory_data()
        d["runs_5000"][1]["passes_mb"] = [210.0, 211.1]
        self.fails_with("memory", d, "5000#2", "1.1")

    def test_memory_passes_missing(self):
        for value in (None, [], [210.0], [210.0, None]):
            d = memory_data()
            d["runs_5000"][2]["passes_mb"] = value
            self.fails_with("memory", d, "5000#3", "passes_mb")

    # Two sessions differ by more than what is looked for, so this figure is shown and not judged.
    def test_memory_difference_is_shown(self):
        d = memory_data()
        for run in d["runs_5000"]:
            run["mem_mb"] = 211.0
        rc, line = self.judge("memory", d)
        self.assertEqual(rc, 0, line)
        self.assertIn("diff 11.0 MB", line)

    def test_memory_missing_number(self):
        d = memory_data()
        d["runs_5000"][0]["mem_mb"] = None
        rc, line = self.judge("memory", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("missing", line.lower())

    def test_memory_wrong_notif_count(self):
        d = memory_data()
        d["runs_5000"][2]["notif_count"] = 0
        rc, line = self.judge("memory", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("5000", line)

    def test_memory_session_ended_early(self):
        d = memory_data()
        d["runs_100"][0]["done"] = False
        d["runs_100"][0]["step"] = "scroll"
        rc, line = self.judge("memory", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("scroll", line)

    def test_memory_fewer_than_three_runs(self):
        d = memory_data()
        d["runs_100"] = d["runs_100"][:2]
        rc, line = self.judge("memory", d)
        self.assertEqual(rc, 1, line)

    # ---- scroll ----

    def test_scroll_limit_just_met(self):
        rc, line = self.judge("scroll", base_case("scroll"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS scroll:"), line)
        self.assertIn("<= 150", line)
        self.assertIn("<= 50", line)

    def test_scroll_held_just_missed(self):
        d = base_case("scroll")
        d["max_held"] = 151
        rc, line = self.judge("scroll", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("151", line)

    def test_scroll_freeze_just_missed(self):
        d = base_case("scroll")
        d["freeze_ms"] = 51
        rc, line = self.judge("scroll", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("51", line)

    def test_scroll_missing_numbers(self):
        for key in ("notif_count", "max_held", "freeze_ms", "reached_end", "returned_top"):
            d = base_case("scroll")
            d[key] = None
            rc, line = self.judge("scroll", d)
            self.assertEqual(rc, 1, f"{key}: {line}")

    def test_scroll_ended_early(self):
        d = base_case("scroll")
        d["done"] = False
        d["step"] = "scroll down"
        rc, line = self.judge("scroll", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("scroll down", line)

    def test_scroll_wrong_count_and_duplicate(self):
        d = base_case("scroll")
        d["notif_count"] = 0
        rc, line = self.judge("scroll", d)
        self.assertEqual(rc, 1, line)

        d2 = base_case("scroll")
        d2["duplicate_key"] = True
        rc, line = self.judge("scroll", d2)
        self.assertEqual(rc, 1, line)

    def test_scroll_did_not_reach_end_or_top(self):
        for key in ("reached_end", "returned_top"):
            d = base_case("scroll")
            d[key] = False
            rc, line = self.judge("scroll", d)
            self.assertEqual(rc, 1, f"{key}: {line}")

    # ---- the longest stretch: running and waiting for a CPU ----

    def test_freeze_line_splits_running_from_waiting(self):
        for case in ("scroll", "burst-closed", "burst-open", "clear"):
            d = base_case(case)
            d.update(freeze_run_ms=31, freeze_wait_ms=7)
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 0, f"{case}: {line}")
            self.assertIn("ms, running 31 ms, waiting for a CPU 7 ms)", line)

    def test_split_is_not_judged(self):
        d = base_case("scroll")
        d.update(freeze_ms=50, freeze_run_ms=90, freeze_wait_ms=90)
        self.assertEqual(self.judge("scroll", d)[0], 0)
        d.update(freeze_ms=51, freeze_run_ms=1, freeze_wait_ms=1)
        self.assertEqual(self.judge("scroll", d)[0], 1)

    def test_sampler_splits_the_longest_stretch(self):
        # (running, waiting) ms in each 5 ms slice: stretches of 15, 20 and 10 ms, the
        # slices between them busy for less than 75 %.
        slices = [(0, 0)] + [(5, 0)] * 3 + [(3, 0)] + [(4, 1)] * 4 + [(0, 0)] + [(1, 4)] * 2 + [(0, 0)]
        now, spent = [0.0], [0, 0]
        with tempfile.TemporaryDirectory(prefix="history-judge-test-") as d:
            bench = history.HistoryBench("scroll", 1, d)
            bench.window = "freeze_ms"

            def sleep(_):
                run, wait = slices.pop(0)
                now[0] += 0.005
                spent[0] += run * 1000000
                spent[1] += wait * 1000000
                if not slices:
                    bench.sampler_stop.set()

            fake_time = types.SimpleNamespace(sleep=sleep, monotonic=lambda: now[0])
            with mock.patch.object(history, "time", fake_time), \
                    mock.patch.object(history, "_ui_times_ns", lambda pid: tuple(spent)):
                bench._sample_loop()
        self.assertEqual(
            [bench.res.get(k) for k in ("freeze_ms", "freeze_run_ms", "freeze_wait_ms")], [20, 16, 4])

    # ---- open ----

    def test_open_limit_just_met(self):
        rc, line = self.judge("open", base_case("open"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS open:"), line)
        self.assertIn("<= 50", line)
        self.assertIn("<= 100", line)

    def test_open_first_just_missed(self):
        d = base_case("open")
        d["open_ms"] = 51
        rc, line = self.judge("open", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("51", line)

    def test_open_expand_just_missed(self):
        d = base_case("open")
        d["expand_ms"] = 101
        rc, line = self.judge("open", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("101", line)

    def test_open_missing_number_and_early(self):
        for key in ("notif_count", "open_ms", "expand_ms"):
            d = base_case("open")
            d[key] = None
            rc, line = self.judge("open", d)
            self.assertEqual(rc, 1, f"{key}: {line}")
        d = base_case("open")
        d["done"] = False
        d["step"] = "expand"
        rc, line = self.judge("open", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("expand", line)

    # ---- burst-closed & burst-open ----

    def test_burst_limits_just_met(self):
        for case in ("burst-closed", "burst-open"):
            rc, line = self.judge(case, base_case(case))
            self.assertEqual(rc, 0, line)
            self.assertTrue(line.startswith(f"PASS {case}:"), line)
            self.assertIn("<= 100", line)
            self.assertIn("2000", line)

    def test_burst_freeze_just_missed(self):
        for case in ("burst-closed", "burst-open"):
            d = base_case(case)
            d["freeze_ms"] = 101
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 1, line)
            self.assertIn("101", line)

    def test_burst_stored_just_missed(self):
        for case in ("burst-closed", "burst-open"):
            d = base_case(case)
            d["stored"] = 1999
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 1, line)
            self.assertIn("1999", line)

    def test_burst_missing_number_and_early(self):
        for case in ("burst-closed", "burst-open"):
            for key in ("freeze_ms", "stored"):
                d = base_case(case)
                d[key] = None
                rc, line = self.judge(case, d)
                self.assertEqual(rc, 1, f"{case} {key}: {line}")
            d = base_case(case)
            d["done"] = False
            d["step"] = "burst"
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 1, line)

    def test_burst_panel_state_wrong(self):
        d = base_case("burst-closed")
        d["panel_stayed_closed"] = False
        self.assertEqual(self.judge("burst-closed", d)[0], 1)
        d2 = base_case("burst-open")
        d2["panel_stayed_open"] = False
        self.assertEqual(self.judge("burst-open", d2)[0], 1)

    # ---- clear ----

    def test_clear_limit_just_met(self):
        rc, line = self.judge("clear", base_case("clear"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS clear:"), line)
        self.assertIn("<= 100", line)

    def test_clear_freeze_just_missed(self):
        d = base_case("clear")
        d["freeze_ms"] = 101
        rc, line = self.judge("clear", d)
        self.assertEqual(rc, 1, line)
        self.assertIn("101", line)

    def test_clear_missing_and_leftovers(self):
        for key in ("initial_count", "freeze_ms", "remaining_rows", "remaining_stored", "remaining_plasma"):
            d = base_case("clear")
            d[key] = None
            self.assertEqual(self.judge("clear", d)[0], 1, key)
        for key in ("remaining_rows", "remaining_stored", "remaining_plasma"):
            d = base_case("clear")
            d[key] = 1
            self.assertEqual(self.judge("clear", d)[0], 1, key)
        d = base_case("clear")
        d["initial_count"] = 999
        self.assertEqual(self.judge("clear", d)[0], 1)
        d2 = base_case("clear")
        d2["done"] = False
        d2["step"] = "wait undo"
        self.assertEqual(self.judge("clear", d2)[0], 1)

    # ---- cycles ----

    def test_cycles_limit_just_met(self):
        rc, line = self.judge("cycles", base_case("cycles"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS cycles:"), line)

    def test_cycles_growth_just_missed(self):
        d = base_case("cycles")
        d["mem_100"] = 211.1
        rc, line = self.judge("cycles", d)
        self.assertEqual(rc, 1, line)

    def test_cycles_missing_and_early(self):
        for key in ("notif_count", "cycles_done", "mem_50", "mem_100"):
            d = base_case("cycles")
            d[key] = None
            self.assertEqual(self.judge("cycles", d)[0], 1, key)
        d = base_case("cycles")
        d["cycles_done"] = 99
        self.assertEqual(self.judge("cycles", d)[0], 1)
        d2 = base_case("cycles")
        d2["done"] = False
        d2["step"] = "cycle 42"
        self.assertEqual(self.judge("cycles", d2)[0], 1)

    # ---- kill ----

    def test_kill_pass(self):
        rc, line = self.judge("kill", base_case("kill"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS kill:"), line)

    def test_kill_failures_and_missing(self):
        for key in ("shell_alive", "fell_back", "recovered"):
            d = base_case("kill")
            d[key] = False
            self.assertEqual(self.judge("kill", d)[0], 1, key)
            d[key] = None
            self.assertEqual(self.judge("kill", d)[0], 1, f"{key}=None")
        for key, bad in (("initial_count", 0), ("plasma_rows_seen", 2), ("recovered_count", 4999), ("qml_errors", 1)):
            d = base_case("kill")
            d[key] = bad
            self.assertEqual(self.judge("kill", d)[0], 1, key)
        d = base_case("kill")
        d["done"] = False
        d["step"] = "restart agent"
        self.assertEqual(self.judge("kill", d)[0], 1)

    # ---- restart ----

    def test_restart_pass(self):
        rc, line = self.judge("restart", base_case("restart"))
        self.assertEqual(rc, 0, line)
        self.assertTrue(line.startswith("PASS restart:"), line)

    def test_restart_failures_and_missing(self):
        for key in ("before_had_button", "restarted_new_pid", "old_card_present", "old_card_no_buttons", "new_card_has_button"):
            d = base_case("restart")
            d[key] = False
            self.assertEqual(self.judge("restart", d)[0], 1, key)
            d[key] = None
            self.assertEqual(self.judge("restart", d)[0], 1, f"{key}=None")
        for key, bad in (("initial_count", 0), ("after_count", 4999), ("qml_errors", 1)):
            d = base_case("restart")
            d[key] = bad
            self.assertEqual(self.judge("restart", d)[0], 1, key)
        d = base_case("restart")
        d["done"] = False
        d["step"] = "restart shell"
        self.assertEqual(self.judge("restart", d)[0], 1)

    # ---- a pass has to mean that the history was in use ----

    def fails_with(self, case, data, *words):
        rc, line = self.judge(case, data)
        self.assertEqual(rc, 1, line)
        for word in words:
            self.assertIn(word, line)

    def test_scroll_that_did_not_page_fails(self):
        for key, bad in (("max_held", 99), ("min_older", 1), ("min_newer_return", 1),
                         ("max_newer", 4849), ("page_changes", 0)):
            for value in (bad, None):
                d = base_case("scroll")
                d[key] = value
                self.fails_with("scroll", d, key)

    def test_memory_run_that_did_not_page_fails(self):
        for key, bad in (("max_newer", 4849), ("page_changes", 0)):
            for value in (bad, None):
                d = memory_data()
                d["runs_5000"][1][key] = value
                self.fails_with("memory", d, "5000#2", key)

    def test_memory_qml_errors_fail(self):
        for size in ("runs_100", "runs_5000"):
            for value in (1, None):
                d = memory_data()
                d[size][2]["qml_errors"] = value
                self.fails_with("memory", d, "qml_errors" if value is None else "QML error")

    def test_burst_with_a_broken_center_fails(self):
        for case in ("burst-closed", "burst-open"):
            for value in (1999, None):
                d = base_case(case)
                d["notif_count"] = value
                self.fails_with(case, d, "notif_count")
        for value in (3, None):
            d = base_case("burst-closed")
            d["rows_while_closed"] = value
            self.fails_with("burst-closed", d, "rows_while_closed")
        for key, bad in (("uses_history", False), ("rows_open", 39), ("cards_open", 0)):
            for value in (bad, None):
                d = base_case("burst-open")
                d[key] = value
                self.fails_with("burst-open", d, key)

    def test_clear_of_an_empty_plasma_list_fails(self):
        for value in (0, None):
            d = base_case("clear")
            d["initial_plasma"] = value
            self.fails_with("clear", d, "initial_plasma")

    def test_kill_before_any_page_fails(self):
        for value in (False, None):
            d = base_case("kill")
            d["scrolled_newer_before_kill"] = value
            self.fails_with("kill", d, "scrolled_newer_before_kill")

    def test_restart_sees_a_number_that_the_agent_kept(self):
        rc, line = self.restart_on(Desktop(broken=False))
        self.assertEqual(rc, 0, line)
        rc, line = self.restart_on(Desktop(broken=True))
        self.assertEqual(rc, 1, line)
        self.assertIn("old card still has buttons", line)

    def restart_on(self, desktop):
        """case_restart against `desktop` instead of a session."""
        with tempfile.TemporaryDirectory(prefix="history-judge-test-") as d:
            bench = history.HistoryBench("restart", 1, d)
            bench.agent_expected = False
            bench.pid = 1
            bench.command = lambda action, args="", **_: desktop.command(action, args)
            bench.send_notify = lambda app, summary, **_: desktop.send(app, summary)
            bench.open_panel = lambda: (0, desktop.command("report", ""))
            bench.close_panel = desktop.close
            bench._kill_pid_wait = lambda pid, **_: desktop.restart()
            bench.wait_driver = lambda **_: None
            bench.log_size = lambda: 0
            bench.pause = lambda _: None
            popen = lambda *a, **k: types.SimpleNamespace(pid=2)
            with mock.patch.object(history.subprocess, "Popen", popen):
                bench.case_restart()
            bench.res.update(done=True, qml_errors=0)
            return history.judge_data("restart", bench.res)

    # ---- common: qml errors ----

    def test_qml_errors_fail_every_single_session_case(self):
        # "memory" is made of six sessions: test_memory_qml_errors_fail.
        for case in ("scroll", "open", "burst-closed", "burst-open", "clear", "cycles", "kill", "restart"):
            d = base_case(case)
            d["qml_errors"] = 1
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 1, f"{case}: {line}")
            d["qml_errors"] = None
            rc, line = self.judge(case, d)
            self.assertEqual(rc, 1, f"{case} None: {line}")


if __name__ == "__main__":
    unittest.main()
