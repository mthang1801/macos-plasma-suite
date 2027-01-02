#!/usr/bin/env python3
"""User-space PipeWire audio & KWin Night Light control helper for com.macosglass.controlcenter."""

import json
import os
import re
import shutil
import subprocess
import sys


def _run(cmd, timeout=2.0):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)


def _get_wpctl_vol(target):
    proc = _run(["wpctl", "get-volume", target])
    if proc.returncode != 0:
        return None, False
    txt = proc.stdout.strip()
    m = re.search(r"Volume:\s*([0-9]+(?:\.[0-9]+)?)", txt)
    vol = int(round(float(m.group(1)) * 100)) if m else 0
    muted = "[MUTED]" in txt
    return max(0, min(150, vol)), muted


def get_status():
    vol, muted = _get_wpctl_vol("@DEFAULT_AUDIO_SINK@")
    mic_vol, mic_muted = _get_wpctl_vol("@DEFAULT_AUDIO_SOURCE@")

    default_sink = ""
    sinks_out = []
    default_label = "Audio Output"

    info_proc = _run(["pactl", "--format=json", "info"])
    if info_proc.returncode == 0 and info_proc.stdout.strip():
        try:
            info_json = json.loads(info_proc.stdout)
            default_sink = str(info_json.get("default_sink_name", "") or "")
        except Exception:
            pass

    list_proc = _run(["pactl", "--format=json", "list", "sinks"])
    if list_proc.returncode == 0 and list_proc.stdout.strip():
        try:
            sinks_json = json.loads(list_proc.stdout)
            for s in sinks_json:
                name = str(s.get("name", "") or "")
                desc = str(s.get("description") or name)
                is_active = bool(name and name == default_sink)
                if is_active:
                    default_label = desc
                sinks_out.append({
                    "name": name,
                    "label": desc,
                    "active": is_active,
                })
        except Exception:
            pass

    if not default_label and sinks_out:
        default_label = sinks_out[0]["label"]

    return {
        "ok": vol is not None,
        "volume": 0 if vol is None else vol,
        "muted": muted,
        "micAvailable": mic_vol is not None,
        "micMuted": mic_muted,
        "defaultSink": default_sink,
        "defaultSinkLabel": default_label,
        "sinks": sinks_out,
    }


def toggle_nightlight():
    enabled = False
    try:
        from gi.repository import Gio, GLib
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        res = bus.call_sync(
            "org.kde.KWin.NightLight",
            "/org/kde/KWin/NightLight",
            "org.freedesktop.DBus.Properties",
            "Get",
            GLib.Variant("(ss)", ("org.kde.KWin.NightLight", "enabled")),
            GLib.VariantType("(v)"),
            Gio.DBusCallFlags.NONE,
            1000,
            None,
        )
        enabled = bool(res.get_child_value(0).get_variant().unpack())
    except Exception:
        pass

    next_val = "false" if enabled else "true"
    _run(["kwriteconfig6", "--file", "kwinrc", "--group", "NightColor", "--key", "Active", next_val])
    try:
        from gi.repository import Gio
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        bus.call_sync(
            "org.kde.KWin",
            "/KWin",
            "org.kde.KWin",
            "reconfigure",
            None,
            None,
            Gio.DBusCallFlags.NONE,
            1000,
            None,
        )
    except Exception:
        qdbus_bin = shutil.which("qdbus-qt6") or shutil.which("qdbus6") or shutil.which("qdbus")
        if qdbus_bin:
            _run([qdbus_bin, "org.kde.KWin", "/KWin", "reconfigure"])

    return {"ok": True, "enabled": not enabled}


def main():
    args = sys.argv[1:]
    cmd = args[0] if args else "status"

    if cmd == "status":
        print(json.dumps(get_status(), separators=(",", ":")))
        return 0

    if cmd == "set-volume":
        if len(args) < 2:
            print(json.dumps({"ok": False, "error": "missing volume value"}))
            return 1
        try:
            pct = int(round(float(args[1])))
        except ValueError:
            print(json.dumps({"ok": False, "error": "invalid volume"}))
            return 1
        max_pct = 150 if "--allow-boost" in args else 100
        pct = max(0, min(max_pct, pct))
        _run(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{pct}%"])
        print(json.dumps(get_status(), separators=(",", ":")))
        return 0

    if cmd == "toggle-mute":
        _run(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"])
        print(json.dumps(get_status(), separators=(",", ":")))
        return 0

    if cmd == "toggle-mic":
        _run(["wpctl", "set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle"])
        print(json.dumps(get_status(), separators=(",", ":")))
        return 0

    if cmd == "set-sink":
        if len(args) < 2:
            print(json.dumps({"ok": False, "error": "missing sink name"}))
            return 1
        _run(["pactl", "set-default-sink", args[1]])
        print(json.dumps(get_status(), separators=(",", ":")))
        return 0

    if cmd == "toggle-nightlight":
        print(json.dumps(toggle_nightlight(), separators=(",", ":")))
        return 0

    print(json.dumps({"ok": False, "error": f"unknown command: {cmd}"}))
    return 1


if __name__ == "__main__":
    sys.exit(main())

