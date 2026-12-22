#!/usr/bin/env python3
"""Unit tests for judge_opens.py using synthetic logs (no plasma required)."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import judge_opens


def make_outputs(entries):
    lines = []
    for idx, (name, enabled, scale, x, y, w, h) in enumerate(entries, start=1):
        lines.append(f"Output: {idx} {name}")
        lines.append("\tenabled" if enabled else "\tdisabled")
        lines.append(f"\tScale: {scale}")
        lines.append(f"\tGeometry: {x},{y} {w}x{h}")
    return "\n".join(lines) + "\n"


STACKED = make_outputs([
    ("Virtual-1", True, 1, 0, 0, 1920, 1080),
    ("Virtual-0", True, 1.25, 0, 1080, 1536, 864),
])

NEGATIVE = make_outputs([
    ("Virtual-0", True, 1, -1920, -1080, 1920, 1080),
    ("Virtual-1", True, 1, 0, 0, 1920, 1080),
])


class JudgeOpensTest(unittest.TestCase):
    def run_judge(self, shell_log, win_log, outputs_txt=STACKED, expected=1, events_log=None, extra_outputs=None):
        with tempfile.TemporaryDirectory(prefix="island-judge-test-") as d:
            with open(os.path.join(d, "shell.log"), "w", encoding="utf-8") as f:
                f.write(shell_log)
            with open(os.path.join(d, "windows.log"), "w", encoding="utf-8") as f:
                f.write(win_log)
            with open(os.path.join(d, "outputs.txt"), "w", encoding="utf-8") as f:
                f.write(outputs_txt)
            if events_log is not None:
                with open(os.path.join(d, "events.log"), "w", encoding="utf-8") as f:
                    f.write(events_log)
            if extra_outputs:
                for fname, content in extra_outputs.items():
                    with open(os.path.join(d, fname), "w", encoding="utf-8") as f:
                        f.write(content)
            return judge_opens.judge(d, expected)

    def test_right_output_from_first_event_passes(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=0 y=1080 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertEqual(rc, 0, msg)

    def test_first_wrong_output_then_moved_right_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-1 x=0 y=0 w=68 h=24 layer=9",
                "t=1150 event=output id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("first shown on Virtual-1", msg)

    def test_right_first_then_moved_after_output_change_passes(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=0 y=1080 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
                "t=1800 event=output id=pop1 output=Virtual-1 x=0 y=0 w=400 h=200 layer=9",
            ]) + "\n",
            events_log="t=1700 OUTCHANGE disable-virtual-0\n",
        )
        self.assertEqual(rc, 0, msg)

    def test_two_layer9_windows_for_one_open_fails_with_both_ids(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=popA output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
                "t=1100 event=added id=popB output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("popA", msg)
        self.assertIn("popB", msg)

    def test_missing_popup_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2\n",
        )
        self.assertNotEqual(rc, 0, msg)

    def test_x_off_by_3px_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=571 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)

    def test_y_300px_too_low_on_right_output_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=0 y=1080 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=568 y=1380 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)

    def test_negative_virtual_origin_passes_when_right(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=960\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=-1920 y=-1080 w=1920 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=-1920 y=-1080 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=-1160 y=-1072 w=400 h=200 layer=9",
            ]) + "\n",
            outputs_txt=NEGATIVE,
        )
        self.assertEqual(rc, 0, msg)

    def test_ambiguous_panel_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panelA output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=110 event=added id=panelB output=Virtual-0 x=100 y=1080 w=600 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("panelA", msg)
        self.assertIn("panelB", msg)

    def test_wrong_panel_height_or_edge_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1100 w=1536 h=48 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)

    def test_settled_stops_at_close_command(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=0 y=1080 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
                "t=1700 event=geometry id=pop1 output=Virtual-0 x=700 y=1200 w=100 h=50 layer=9",
            ]) + "\n",
            events_log="t=1600 CLOSE Virtual-0\n",
        )
        self.assertEqual(rc, 0, msg)

    def test_first_shown_outside_output_bounds_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 pill=768\n",
            "\n".join([
                "t=100 event=added id=panel0 output=Virtual-0 x=0 y=1080 w=1536 h=32 layer=2",
                "t=1050 event=added id=pop1 output=Virtual-0 x=0 y=500 w=68 h=24 layer=9",
                "t=1150 event=geometry id=pop1 output=Virtual-0 x=568 y=1088 w=400 h=200 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("first shown", msg)


class JudgeOverlayTest(unittest.TestCase):
    def run_judge(self, shell_log, win_log, outputs_txt=STACKED, expected=1, events_log=None):
        with tempfile.TemporaryDirectory(prefix="overlay-judge-test-") as d:
            with open(os.path.join(d, "shell.log"), "w", encoding="utf-8") as f:
                f.write(shell_log)
            with open(os.path.join(d, "windows.log"), "w", encoding="utf-8") as f:
                f.write(win_log)
            with open(os.path.join(d, "outputs.txt"), "w", encoding="utf-8") as f:
                f.write(outputs_txt)
            if events_log is not None:
                with open(os.path.join(d, "events.log"), "w", encoding="utf-8") as f:
                    f.write(events_log)
            return judge_opens.judge_overlay(d, expected)

    def test_exact_match_first_and_settled_passes(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "t=1050 event=added id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9\n",
        )
        self.assertEqual(rc, 0, msg)
        self.assertIn("chosen=Virtual-0", msg)

    def test_within_1px_tolerance_passes(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-0 x=0.5 y=1079.2 w=1535.2 h=864.8 layer=9",
                "t=1150 event=geometry id=ov1 output=Virtual-0 x=-1.0 y=1081.0 w=1537.0 h=863.0 layer=9",
            ]) + "\n",
        )
        self.assertEqual(rc, 0, msg)

    def test_first_wrong_output_then_settled_right_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9",
                "t=1150 event=output id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("first=", msg)
        self.assertIn("Virtual-1@0.0,0.0", msg)

    def test_first_right_then_settled_wrong_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
                "t=1150 event=output id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("settled=Virtual-1", msg)

    def test_geometry_off_by_2px_on_first_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-0 x=0 y=1080 w=1534 h=864 layer=9",
                "t=1150 event=geometry id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("first=", msg)

    def test_geometry_off_by_2px_on_settled_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
                "t=1150 event=geometry id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=862 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("settled=", msg)

    def test_negative_origin_passes(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "t=1050 event=added id=ov1 output=Virtual-0 x=-1920 y=-1080 w=1920 h=1080 layer=9\n",
            outputs_txt=NEGATIVE,
        )
        self.assertEqual(rc, 0, msg)

    def test_missing_and_multiple_layer9_fail(self):
        rc0, msg0 = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "",
        )
        self.assertNotEqual(rc0, 0, msg0)
        rc2, msg2 = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            "\n".join([
                "t=1050 event=added id=ovA output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
                "t=1100 event=added id=ovB output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc2, 0, msg2)
        self.assertIn("ovA", msg2)
        self.assertIn("ovB", msg2)

    def test_reopen_first_fails_second_passes(self):
        rc, msg = self.run_judge(
            "\n".join([
                "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0",
                "t=2000 OPEN 2 screen=Virtual-0 mode=click chosen=Virtual-0",
            ]) + "\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9",
                "t=1150 event=output id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
                "t=1700 event=removed id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
                "t=2050 event=added id=ov2 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
            ]) + "\n",
            expected=2,
            events_log="t=1600 CLOSE Virtual-0\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("open1=FAIL(", msg)
        self.assertIn("open2=PASS(", msg)

    def test_chosen_undefined_preserved(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=undefined\n",
            "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("chosen=undefined", msg)

    def test_shortcut_covers_enabled_output_prints_name(self):
        for name, geom in (("Virtual-1", "x=0 y=0 w=1920 h=1080"), ("Virtual-0", "x=0 y=1080 w=1536 h=864")):
            with self.subTest(output=name):
                rc, msg = self.run_judge(
                    "t=1000 OPEN 1 screen=Virtual-0 mode=shortcut chosen=active\n",
                    f"t=1050 event=added id=ov1 output={name} {geom} layer=9\n",
                )
                self.assertEqual(rc, 0, msg)
                self.assertIn(f"shortcut_output={name}", msg)

    def test_shortcut_incomplete_geometry_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=shortcut chosen=active\n",
            "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1900 h=1080 layer=9\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("does not cover any enabled output", msg)

    def test_shortcut_first_and_settled_different_outputs_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=shortcut chosen=active\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9",
                "t=1150 event=output id=ov1 output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9",
            ]) + "\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("first covered Virtual-1 but settled covered Virtual-0", msg)

    def test_shortcut_stops_settling_at_close(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=shortcut chosen=active\n",
            "\n".join([
                "t=1050 event=added id=ov1 output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9",
                "t=1700 event=geometry id=ov1 output=Virtual-1 x=0 y=0 w=100 h=100 layer=9",
            ]) + "\n",
            events_log="t=1600 CLOSE Virtual-0\n",
        )
        self.assertEqual(rc, 0, msg)
        self.assertIn("shortcut_output=Virtual-1", msg)


    V0 = "output=Virtual-0 x=0 y=1080 w=1536 h=864 layer=9"
    V1 = "output=Virtual-1 x=0 y=0 w=1920 h=1080 layer=9"

    def test_right_output_but_widget_chose_none_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=undefined\n",
            f"t=1050 event=added id=ov1 {self.V0}\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("chose undefined", msg)

    def test_shortcut_must_follow_last_clicked_screen(self):
        shell = "\n".join([
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0",
            "t=2000 OPEN 2 screen=Virtual-1 mode=click chosen=Virtual-1",
            "t=3000 OPEN 3 screen=Virtual-0 mode=shortcut chosen=active",
        ]) + "\n"
        for geom, ok in ((self.V1, True), (self.V0, False)):
            with self.subTest(geom=geom):
                rc, msg = self.run_judge(
                    shell,
                    f"t=1050 event=added id=a {self.V0}\nt=2050 event=added id=b {self.V1}\n"
                    f"t=3050 event=added id=c {geom}\n",
                    expected=3,
                )
                self.assertEqual(rc == 0, ok, msg)

    def test_other_overlay_after_close_is_ignored(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            f"t=1050 event=added id=ov1 {self.V0}\nt=1800 event=added id=osd {self.V1}\n",
            events_log="t=1600 CLOSE Virtual-0\n",
        )
        self.assertEqual(rc, 0, msg)

    def test_overlay_that_vanishes_before_close_fails(self):
        rc, msg = self.run_judge(
            "t=1000 OPEN 1 screen=Virtual-0 mode=click chosen=Virtual-0\n",
            f"t=1050 event=added id=ov1 {self.V0}\nt=1100 event=removed id=ov1 {self.V0}\n",
            events_log="t=1600 CLOSE Virtual-0\n",
        )
        self.assertNotEqual(rc, 0, msg)
        self.assertIn("vanished", msg)


if __name__ == "__main__":
    unittest.main()
