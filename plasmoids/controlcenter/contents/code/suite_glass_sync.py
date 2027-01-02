#!/usr/bin/env python3
"""Synchronize macOS 27 Liquid Glass appearance profile across all 6 macosglass widgets."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
from typing import Any

TINT_NAMES = {
    -1: "keep",
    0: "auto",
    1: "clear",
    2: "dark",
    3: "light",
}


def build_profile(level: int, tint_mode: int) -> dict[str, Any]:
    lvl = max(0, min(100, int(level)))
    intensity = 2 if lvl < 35 else (1 if lvl < 75 else 0)
    profile: dict[str, Any] = {
        "level": lvl,
        "intensity": intensity,
        "tintMode": tint_mode,
        "topbar": {
            "panelOpacity": round(8 + lvl * 0.42),
            "menuOpacity": round(22 + lvl * 0.46),
            "glassIntensity": intensity,
        },
        "controlcenter": {
            "tileOpacity": round(18 + lvl * 0.50),
            "sheetOpacity": round(6 + lvl * 0.36),
            "glassIntensity": intensity,
            "suiteGlassLevel": lvl,
        },
        "dock": {
            "glassOpacity": round(4 + lvl * 0.44),
            "glassIntensity": intensity,
        },
        "island": {
            "popupOpacity": round(22 + lvl * 0.48),
            "glassIntensity": intensity,
        },
        "notifications": {
            "popupOpacity": round(38 + lvl * 0.44),
            "glassIntensity": intensity,
        },
        "visualintelligence": {
            "popupOpacity": round(36 + lvl * 0.44),
            "glassIntensity": intensity,
        },
    }
    if tint_mode in (0, 1, 2, 3):
        for target in ("topbar", "controlcenter", "dock", "island", "notifications", "visualintelligence"):
            profile[target]["glassTintMode"] = tint_mode
    return profile


def find_qdbus() -> str | None:
    return shutil.which("qdbus-qt6") or shutil.which("qdbus6") or shutil.which("qdbus")


def run_plasma_sync(profile: dict[str, Any], dry_run: bool) -> tuple[bool, int, list[str], str]:
    qdbus_bin = find_qdbus()
    if not qdbus_bin:
        return False, 0, [], "qdbus/qdbus-qt6 not found"

    profile_json = json.dumps(profile, separators=(",", ":"))
    dry_flag = "true" if dry_run else "false"
    js = f"""
const PROFILE = {profile_json};
const DRY_RUN = {dry_flag};
const MAP = {{
    "com.macosglass.topbar": PROFILE.topbar,
    "com.macosglass.controlcenter": PROFILE.controlcenter,
    "com.macosglass.dock": PROFILE.dock,
    "com.macosglass.island": PROFILE.island,
    "com.macosglass.notifications": PROFILE.notifications,
    "com.macosglass.visualintelligence": PROFILE.visualintelligence
}};
let updated = 0;
const touched = [];

function applyToWidgets(list) {{
    if (!list) return;
    for (let i = 0; i < list.length; ++i) {{
        const w = list[i];
        const cfg = MAP[String(w.type)];
        if (!cfg) continue;
        if (!DRY_RUN) {{
            w.currentConfigGroup = ["General"];
            for (const k in cfg) {{
                w.writeConfig(k, cfg[k]);
            }}
            try {{ w.reloadConfig(); }} catch (e) {{}}
        }}
        updated += 1;
        touched.push(String(w.type) + "#" + String(w.id));
    }}
}}

const allPanels = panels();
for (let p = 0; p < allPanels.length; ++p) {{
    applyToWidgets(allPanels[p].widgets());
}}
const allDesktops = desktops();
for (let d = 0; d < allDesktops.length; ++d) {{
    applyToWidgets(allDesktops[d].widgets());
}}
print("__SYNC_RESULT__|" + updated + "|" + touched.join(","));
"""
    proc = subprocess.run(
        [qdbus_bin, "org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell.evaluateScript", js],
        capture_output=True,
        text=True,
        timeout=5.0,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or "evaluateScript failed"
        return False, 0, [], err

    updated = 0
    widgets: list[str] = []
    for line in proc.stdout.splitlines():
        if line.startswith("__SYNC_RESULT__|"):
            parts = line.split("|", 2)
            try:
                updated = int(parts[1])
            except Exception:
                updated = 0
            if len(parts) > 2 and parts[2].strip():
                widgets = [item for item in parts[2].split(",") if item]
    return True, updated, widgets, ""


def main(argv: list[str]) -> int:
    args = argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print("Usage: suite_glass_sync.py apply <level 0..100> [tintMode -1..3] [--dry-run]")
        return 0

    cmd = args[0]
    if cmd != "apply" or len(args) < 2:
        print(json.dumps({"ok": False, "error": "Expected: apply <level 0..100> [tintMode -1..3] [--dry-run]"}))
        return 1

    dry_run = "--dry-run" in args
    pos_args = [a for a in args[1:] if a != "--dry-run"]
    try:
        level = max(0, min(100, int(round(float(pos_args[0])))))
    except (ValueError, IndexError):
        print(json.dumps({"ok": False, "error": "Invalid level"}))
        return 1

    tint_mode = -1
    if len(pos_args) >= 2:
        try:
            tint_mode = int(pos_args[1])
        except ValueError:
            tint_mode = -1
    if tint_mode not in (-1, 0, 1, 2, 3):
        tint_mode = -1

    profile = build_profile(level, tint_mode)
    ok, updated, widgets, err = run_plasma_sync(profile, dry_run)

    if dry_run and not ok:
        # Offline dry-run still outputs the exact computed profile cleanly
        print(
            json.dumps(
                {
                    "ok": True,
                    "dryRun": True,
                    "plasmaReachable": False,
                    "note": err,
                    "updated": 0,
                    "level": level,
                    "tintMode": tint_mode,
                    "tintName": TINT_NAMES.get(tint_mode, "keep"),
                    "profile": profile,
                },
                separators=(",", ":"),
            )
        )
        return 0

    out: dict[str, Any] = {
        "ok": ok,
        "dryRun": dry_run,
        "updated": updated,
        "widgets": widgets,
        "level": level,
        "tintMode": tint_mode,
        "tintName": TINT_NAMES.get(tint_mode, "keep"),
        "profile": profile,
    }
    if err:
        out["error"] = err
    print(json.dumps(out, separators=(",", ":")))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))

