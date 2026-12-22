#!/usr/bin/env python3
"""Judge popup first-appearance and settled placement from bench logs."""

import math
import os
import re
import sys

OPEN_RE = re.compile(r"t=(\d+)\s+OPEN\s+(\S+)\s+screen=(\S+)\s+pill=([0-9.+-]+)")
OVERLAY_OPEN_RE = re.compile(
    r"t=(\d+)\s+OPEN\s+(\S+)\s+screen=(\S+)\s+mode=(\S+)(?:\s+chosen=(\S+))?"
)
STOP_RE = re.compile(r"t=(\d+)\s+(?:CLOSE|OUTCHANGE)\b")


def parse_outputs(path):
    outputs = {}
    if not os.path.exists(path):
        return outputs
    cur = None
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            m = re.match(r"^Output:\s+\d+\s+(\S+)", line)
            if m:
                cur = m.group(1)
                outputs[cur] = {"enabled": False, "scale": 1.0, "x": None, "y": None, "w": None, "h": None}
                continue
            if not cur:
                continue
            if line == "enabled":
                outputs[cur]["enabled"] = True
            elif line == "disabled":
                outputs[cur]["enabled"] = False
            elif line.startswith("Scale:"):
                try:
                    outputs[cur]["scale"] = float(line.split(":", 1)[1].strip())
                except ValueError:
                    pass
            elif line.startswith("Geometry:"):
                mg = re.search(r"Geometry:\s+(-?\d+),(-?\d+)\s+(\d+)x(\d+)", line)
                if mg:
                    outputs[cur]["x"] = int(mg.group(1))
                    outputs[cur]["y"] = int(mg.group(2))
                    outputs[cur]["w"] = int(mg.group(3))
                    outputs[cur]["h"] = int(mg.group(4))
    return outputs


def parse_opens_and_stops(case_dir):
    opens = []
    stops = []
    for name in ("shell.log", "events.log"):
        path = os.path.join(case_dir, name)
        if not os.path.exists(path):
            continue
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                if name == "shell.log":
                    mo = OPEN_RE.search(line)
                    if mo:
                        opens.append({
                            "t": int(mo.group(1)),
                            "id": mo.group(2),
                            "screen": mo.group(3),
                            "pill": float(mo.group(4)),
                        })
                ms = STOP_RE.search(line)
                if ms:
                    stops.append(int(ms.group(1)))
    return opens, stops


def parse_window_events(win_log):
    events = []
    if not os.path.exists(win_log):
        return events
    with open(win_log, "r", encoding="utf-8", errors="replace") as f:
        for idx, line in enumerate(f):
            parts = dict(tok.split("=", 1) for tok in line.strip().split() if "=" in tok)
            if not parts or "t" not in parts or "event" not in parts or "id" not in parts:
                continue
            events.append({
                "idx": idx,
                "t": int(parts["t"]),
                "event": parts["event"],
                "wid": parts["id"],
                "output": parts.get("output", "none"),
                "x": float(parts.get("x", "0")),
                "y": float(parts.get("y", "0")),
                "w": float(parts.get("w", "0")),
                "h": float(parts.get("h", "0")),
                "layer": int(parts.get("layer", "-1")),
            })
    return events


def parse_overlay_opens_and_stops(case_dir):
    opens = []
    stops = []
    for name in ("shell.log", "events.log"):
        path = os.path.join(case_dir, name)
        if not os.path.exists(path):
            continue
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                if name == "shell.log":
                    mo = OVERLAY_OPEN_RE.search(line)
                    if mo:
                        opens.append({
                            "t": int(mo.group(1)),
                            "id": mo.group(2),
                            "screen": mo.group(3),
                            "mode": mo.group(4),
                            "chosen": mo.group(5) or "unknown",
                        })
                ms = STOP_RE.search(line)
                if ms:
                    stops.append(int(ms.group(1)))
    return opens, stops


def _find_settled(events, first, t_settle_end):
    wid = first["wid"]
    settled = first
    for ev in events:
        if ev["idx"] <= first["idx"] or ev["wid"] != wid:
            continue
        if t_settle_end is not None and ev["t"] >= t_settle_end:
            break
        if ev["event"] in ("removed", "added"):
            break
        if ev["event"] in ("output", "geometry"):
            settled = ev
    return settled


def _load_outputs_for_open(case_dir, open_id):
    out_snap = os.path.join(case_dir, f"outputs-{open_id}.txt")
    if not os.path.exists(out_snap):
        out_snap = os.path.join(case_dir, "outputs.txt")
    return out_snap, parse_outputs(out_snap)


def _geom_matches(ev, out_info, tol=1.0):
    return (
        abs(ev["x"] - out_info["x"]) <= tol
        and abs(ev["y"] - out_info["y"]) <= tol
        and abs(ev["w"] - out_info["w"]) <= tol
        and abs(ev["h"] - out_info["h"]) <= tol
    )


def _fmt_ev(ev):
    return f"{ev['output']}@{ev['x']:.1f},{ev['y']:.1f} {ev['w']:.1f}x{ev['h']:.1f}"


def _fmt_out(name, info):
    return f"{name}@{info['x']},{info['y']} {info['w']}x{info['h']}"


def _covered_output(ev, outputs, tol=1.0):
    for name, info in outputs.items():
        if not info["enabled"] or None in (info["x"], info["y"], info["w"], info["h"]):
            continue
        if ev["output"] == name and _geom_matches(ev, info, tol):
            return name
    return None


def _collect_layer9_added(events, t_start, t_next):
    return [
        ev for ev in events
        if ev["event"] == "added" and ev["layer"] == 9
        and ev["t"] >= t_start and (t_next is None or ev["t"] < t_next)
    ]


def judge_overlay(case_dir, expected_count):
    opens, stops = parse_overlay_opens_and_stops(case_dir)
    events = parse_window_events(os.path.join(case_dir, "windows.log"))

    if len(opens) != expected_count:
        return 1, f"expected {expected_count} OPEN events, saw {len(opens)}"

    results = []
    any_fail = False
    clicked = None  # a shortcut must open where the last click made the screen active

    for i, op in enumerate(opens):
        out_snap, outputs = _load_outputs_for_open(case_dir, op["id"])
        t_start = op["t"]
        t_next = opens[i + 1]["t"] if i + 1 < len(opens) else None

        bounds = [t for t in stops if t >= t_start]
        if t_next is not None:
            bounds.append(t_next)
        t_settle_end = min(bounds) if bounds else None
        if op["mode"] != "shortcut":
            clicked = op["screen"]

        added = _collect_layer9_added(events, t_start, t_settle_end)
        if not added:
            any_fail = True
            results.append(f"open{op['id']}=FAIL(no layer-9 added event after t={t_start})")
            continue
        if len(added) > 1:
            ids = ", ".join(ev["wid"] for ev in added)
            any_fail = True
            results.append(f"open{op['id']}=FAIL(multiple layer-9 windows: {ids})")
            continue

        first = added[0]
        wid = first["wid"]
        settled = _find_settled(events, first, t_settle_end)
        reasons = []
        if any(ev["event"] == "removed" and ev["wid"] == wid and ev["idx"] > first["idx"]
               and t_settle_end is not None and ev["t"] < t_settle_end for ev in events):
            reasons.append("overlay vanished before it was closed")

        if op["mode"] == "shortcut":
            first_out = _covered_output(first, outputs)
            settled_out = _covered_output(settled, outputs)
            shortcut_out = settled_out or first_out or "none"
            if first_out is None:
                reasons.append(f"first does not cover any enabled output: {_fmt_ev(first)}")
            if settled_out is None:
                reasons.append(f"settled does not cover any enabled output: {_fmt_ev(settled)}")
            if first_out is not None and settled_out is not None and first_out != settled_out:
                reasons.append(f"first covered {first_out} but settled covered {settled_out}")
            if clicked is not None and shortcut_out != clicked:
                reasons.append(f"shortcut opened on {shortcut_out}, active screen is {clicked}")
            detail = (
                f"id={wid} mode=shortcut shortcut_output={shortcut_out} "
                f"first={_fmt_ev(first)} settled={_fmt_ev(settled)}"
            )
        else:
            out_info = outputs.get(op["screen"])
            if not out_info or not out_info["enabled"]:
                any_fail = True
                results.append(
                    f"open{op['id']}=FAIL(output {op['screen']} missing/disabled in {os.path.basename(out_snap)})"
                )
                continue
            if None in (out_info["x"], out_info["y"], out_info["w"], out_info["h"]):
                any_fail = True
                results.append(
                    f"open{op['id']}=FAIL(output {op['screen']} missing geometry in {os.path.basename(out_snap)})"
                )
                continue
            want = _fmt_out(op["screen"], out_info)
            if op["chosen"] != op["screen"]:
                reasons.append(f"widget chose {op['chosen']} for {op['screen']}")
            if first["output"] != op["screen"] or not _geom_matches(first, out_info):
                reasons.append(f"first={_fmt_ev(first)} expected={want}")
            if settled["output"] != op["screen"] or not _geom_matches(settled, out_info):
                reasons.append(f"settled={_fmt_ev(settled)} expected={want}")
            detail = (
                f"id={wid} mode={op['mode']} chosen={op['chosen']} "
                f"first={_fmt_ev(first)} settled={_fmt_ev(settled)} expected={want}"
            )

        if reasons:
            any_fail = True
            results.append(f"open{op['id']}=FAIL({'; '.join(reasons)}; {detail})")
        else:
            results.append(f"open{op['id']}=PASS({detail})")

    if len(opens) == 1 and any_fail:
        return 1, results[0]
    return (1 if any_fail else 0), " ".join(results)


def judge(case_dir, expected_count):
    opens, stops = parse_opens_and_stops(case_dir)
    events = parse_window_events(os.path.join(case_dir, "windows.log"))

    if len(opens) != expected_count:
        return 1, f"expected {expected_count} OPEN events, saw {len(opens)}"

    results = []
    any_fail = False

    for i, op in enumerate(opens):
        out_snap, outputs = _load_outputs_for_open(case_dir, op["id"])
        out_info = outputs.get(op["screen"])
        if not out_info or not out_info["enabled"]:
            any_fail = True
            results.append(f"open{op['id']}=FAIL(output {op['screen']} missing/disabled in {os.path.basename(out_snap)})")
            continue
        ox, oy, ow, oh = out_info["x"], out_info["y"], out_info["w"], out_info["h"]
        if None in (ox, oy, ow, oh):
            any_fail = True
            results.append(f"open{op['id']}=FAIL(output {op['screen']} missing geometry in {os.path.basename(out_snap)})")
            continue

        t_start = op["t"]
        t_next = opens[i + 1]["t"] if i + 1 < len(opens) else None

        added = _collect_layer9_added(events, t_start, t_next)
        if not added:
            any_fail = True
            results.append(f"open{op['id']}=FAIL(no layer-9 added event after t={t_start})")
            continue
        if len(added) > 1:
            ids = ", ".join(ev["wid"] for ev in added)
            any_fail = True
            results.append(f"open{op['id']}=FAIL(multiple layer-9 windows: {ids})")
            continue

        first = added[0]
        wid = first["wid"]
        reasons = []

        if first["output"] != op["screen"]:
            reasons.append(f"first shown on {first['output']} (expected {op['screen']}) at {first['x']:.1f},{first['y']:.1f}")
        elif not (ox <= first["x"] < ox + ow and oy <= first["y"] < oy + oh):
            reasons.append(
                f"first shown outside {op['screen']} at {first['x']:.1f},{first['y']:.1f} "
                f"(bounds {ox},{oy} {ow}x{oh})"
            )

        bounds = [t for t in stops if t >= t_start]
        if t_next is not None:
            bounds.append(t_next)
        t_settle_end = min(bounds) if bounds else None

        settled = _find_settled(events, first, t_settle_end)

        active = {}
        for ev in events:
            if ev["idx"] > settled["idx"]:
                break
            if ev["wid"] == wid:
                continue
            if ev["event"] == "removed":
                active.pop(ev["wid"], None)
            elif ev["event"] in ("added", "output", "geometry"):
                active[ev["wid"]] = ev

        panels = [
            p for p in active.values()
            if p["layer"] > 0 and p["layer"] != 9
            and p["output"] == op["screen"]
            and abs(p["h"] - 32.0) <= 1.0
            and abs(p["y"] - oy) <= 1.0
        ]
        if len(panels) != 1:
            if not panels:
                reasons.append(f"no panel window on {op['screen']} (h=32±1, y={oy}±1)")
            else:
                pids = ", ".join(sorted(p["wid"] for p in panels))
                reasons.append(f"ambiguous panel on {op['screen']}: {pids}")
            any_fail = True
            results.append(f"open{op['id']}=FAIL({'; '.join(reasons)})")
            continue

        panel = panels[0]
        pill_on_screen = (panel["x"] - ox) + op["pill"]
        popup_w = settled["w"]
        raw_left = math.floor(pill_on_screen - popup_w / 2.0 + 0.5)
        expected_x = ox + max(0, min(ow - popup_w, raw_left))
        dy = settled["y"] - oy

        if settled["output"] != op["screen"]:
            reasons.append(f"settled on {settled['output']} (expected {op['screen']})")
        if not (0.0 <= dy <= 40.0):
            reasons.append(f"y={settled['y']:.1f} output_y={oy} dy={dy:.1f} (want 0..40)")
        if abs(settled["x"] - expected_x) > 1.0:
            reasons.append(f"x={settled['x']:.1f} expected_x={expected_x:.1f}")

        detail = (
            f"id={wid} output={settled['output']} expected_out={op['screen']} "
            f"x={settled['x']:.1f} y={settled['y']:.1f} w={settled['w']:.1f} "
            f"expected_x={expected_x:.1f} dy={dy:.1f}"
        )
        if reasons:
            any_fail = True
            results.append(f"open{op['id']}=FAIL({'; '.join(reasons)}; {detail})")
        else:
            results.append(f"open{op['id']}=PASS({detail})")

    if len(opens) == 1 and any_fail:
        return 1, results[0]
    return (1 if any_fail else 0), " ".join(results)


def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    overlay = False
    if args and args[0] == "--overlay":
        overlay = True
        args = args[1:]
    if len(args) != 2:
        print("Usage: judge_opens.py [--overlay] CASE_DIR EXPECTED_COUNT", file=sys.stderr)
        return 2
    fn = judge_overlay if overlay else judge
    rc, msg = fn(args[0], int(args[1]))
    print(msg)
    return rc


if __name__ == "__main__":
    sys.exit(main())
