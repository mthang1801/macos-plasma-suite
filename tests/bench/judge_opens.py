#!/usr/bin/env python3
"""Judge popup first-appearance and settled placement from bench logs."""

import math
import os
import re
import sys

OPEN_RE = re.compile(r"t=(\d+)\s+OPEN\s+(\S+)\s+screen=(\S+)\s+pill=([0-9.+-]+)")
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


def judge(case_dir, expected_count):
    opens, stops = parse_opens_and_stops(case_dir)
    events = parse_window_events(os.path.join(case_dir, "windows.log"))

    if len(opens) != expected_count:
        return 1, f"expected {expected_count} OPEN events, saw {len(opens)}"

    results = []
    any_fail = False

    for i, op in enumerate(opens):
        out_snap = os.path.join(case_dir, f"outputs-{op['id']}.txt")
        if not os.path.exists(out_snap):
            out_snap = os.path.join(case_dir, "outputs.txt")
        outputs = parse_outputs(out_snap)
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

        added = [
            ev for ev in events
            if ev["event"] == "added" and ev["layer"] == 9
            and ev["t"] >= t_start and (t_next is None or ev["t"] < t_next)
        ]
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
    args = argv if argv is not None else sys.argv[1:]
    if len(args) != 2:
        print("Usage: judge_opens.py CASE_DIR EXPECTED_COUNT", file=sys.stderr)
        return 2
    rc, msg = judge(args[0], int(args[1]))
    print(msg)
    return rc


if __name__ == "__main__":
    sys.exit(main())
