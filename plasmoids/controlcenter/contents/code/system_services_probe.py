#!/usr/bin/env python3
"""Read-only user-space probe for active privacy & system services on KDE Plasma 6 / PipeWire."""

import json
import os
import re
import subprocess
import sys

PRIVACY_COLORS = {
    "camera": "#30D158",
    "microphone": "#FF9F0A",
    "screen": "#BF5AF2",
    "audio_capture": "#BF5AF2",
    "location": "#0A84FF",
    "inhibition": "#0A84FF",
    "nightlight": "#0A84FF",
    "none": "transparent",
}

CATEGORY_LABELS = {
    "camera": "Camera",
    "microphone": "Microphone",
    "screen": "Screen Recording",
    "audio_capture": "System Audio Capture",
    "location": "Location Services",
    "inhibition": "Preventing Sleep",
    "nightlight": "Night Light",
}

DOT_PRIORITY = ["camera", "microphone", "screen", "audio_capture", "location", "inhibition"]

IGNORED_MONITOR_APPS = {
    "plasmashell",
    "pavucontrol",
    "pavucontrol-qt",
    "pw-top",
    "pw-dump",
    "systemsettings",
}

IGNORED_VIDEO_DAEMONS = {
    "pipewire",
    "wireplumber",
    "kwin_wayland",
    "xdg-desktop-portal",
    "xdg-desktop-portal-kde",
    "xdg-desktop-portal-gtk",
}


def _parse_bool(val):
    if isinstance(val, bool):
        return val
    return str(val).strip().lower() in ("1", "true", "yes")


def _probe_pipewire():
    services = []
    seen = set()
    try:
        proc = subprocess.run(
            ["pw-dump"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout.strip():
            return services
        objs = json.loads(proc.stdout)
    except Exception:
        return services

    clients = {}
    for obj in objs:
        if obj.get("type") == "PipeWire:Interface:Client":
            props = obj.get("info", {}).get("props", {})
            clients[obj.get("id")] = props

    has_mic_stream = False
    has_cam_stream = False
    running_audio_sources = []
    running_video_sources = []

    for obj in objs:
        if obj.get("type") != "PipeWire:Interface:Node":
            continue
        info = obj.get("info", {})
        if info.get("state") != "running":
            continue
        props = info.get("props", {})
        mc = str(props.get("media.class", ""))
        node_name = str(props.get("node.name", "") or "")
        media_name = str(props.get("media.name", "") or "")
        client_props = clients.get(props.get("client.id"), {})
        app_name = str(
            props.get("application.name")
            or client_props.get("application.name")
            or props.get("application.process.binary")
            or node_name
            or "Unknown App"
        ).strip()
        app_lower = app_name.lower()

        if mc == "Stream/Input/Audio":
            if app_lower in IGNORED_MONITOR_APPS:
                continue
            if "peak" in node_name.lower() and app_lower in ("", "plasmashell", "pipewire-pulse"):
                continue
            is_loopback = _parse_bool(props.get("stream.capture.sink"))
            cat = "audio_capture" if is_loopback else "microphone"
            if cat == "microphone":
                has_mic_stream = True
            key = (cat, app_name)
            if key not in seen:
                seen.add(key)
                services.append({
                    "id": f"pw:{cat}:{app_name}",
                    "category": cat,
                    "categoryLabel": CATEGORY_LABELS[cat],
                    "appName": app_name,
                    "detail": media_name or CATEGORY_LABELS[cat],
                    "color": PRIVACY_COLORS[cat],
                    "active": True,
                })
        elif mc in ("Stream/Output/Video", "Stream/Input/Video"):
            if app_lower == "plasmashell" and "plasma-screencast" in node_name.lower():
                continue
            low_node = node_name.lower()
            low_media = media_name.lower()
            is_screen = (
                "screencast" in low_node
                or "kwin_wayland" in app_lower
                or "spectacle" in app_lower
                or "screen" in low_media
                or "desktop" in low_media
            )
            cat = "screen" if is_screen else "camera"
            if cat == "camera":
                has_cam_stream = True
            display_app = "Screen Cast" if app_lower == "kwin_wayland" else app_name
            key = (cat, display_app)
            if key not in seen:
                seen.add(key)
                services.append({
                    "id": f"pw:{cat}:{display_app}",
                    "category": cat,
                    "categoryLabel": CATEGORY_LABELS[cat],
                    "appName": display_app,
                    "detail": media_name or CATEGORY_LABELS[cat],
                    "color": PRIVACY_COLORS[cat],
                    "active": True,
                })
        elif mc == "Audio/Source":
            desc = str(props.get("node.description") or node_name or "Microphone")
            running_audio_sources.append(desc)
        elif mc == "Video/Source":
            desc = str(props.get("node.description") or node_name or "Camera")
            running_video_sources.append(desc)

    if not has_mic_stream and running_audio_sources:
        for desc in running_audio_sources[:2]:
            key = ("microphone", desc)
            if key not in seen:
                seen.add(key)
                services.append({
                    "id": f"pw:mic-hw:{desc}",
                    "category": "microphone",
                    "categoryLabel": CATEGORY_LABELS["microphone"],
                    "appName": "Audio Input",
                    "detail": desc,
                    "color": PRIVACY_COLORS["microphone"],
                    "active": True,
                })

    if not has_cam_stream and running_video_sources:
        for desc in running_video_sources[:2]:
            key = ("camera", desc)
            if key not in seen:
                seen.add(key)
                services.append({
                    "id": f"pw:cam-hw:{desc}",
                    "category": "camera",
                    "categoryLabel": CATEGORY_LABELS["camera"],
                    "appName": "Video Device",
                    "detail": desc,
                    "color": PRIVACY_COLORS["camera"],
                    "active": True,
                })

    return services


def _probe_proc_v4l2():
    services = []
    seen = set()
    uid = os.getuid()
    try:
        entries = os.listdir("/proc")
    except Exception:
        return services

    for entry in entries:
        if not entry.isdigit():
            continue
        pdir = os.path.join("/proc", entry)
        try:
            st = os.stat(pdir)
            if st.st_uid != uid:
                continue
            comm_path = os.path.join(pdir, "comm")
            with open(comm_path, "r", encoding="utf-8", errors="ignore") as f:
                comm = f.read().strip()
            if not comm or comm.lower() in IGNORED_VIDEO_DAEMONS:
                continue
            fddir = os.path.join(pdir, "fd")
            for fdname in os.listdir(fddir):
                target = os.readlink(os.path.join(fddir, fdname))
                if re.match(r"^/dev/video\d+$", target):
                    if comm not in seen:
                        seen.add(comm)
                        services.append({
                            "id": f"v4l2:{comm}",
                            "category": "camera",
                            "categoryLabel": CATEGORY_LABELS["camera"],
                            "appName": comm,
                            "detail": target,
                            "color": PRIVACY_COLORS["camera"],
                            "active": True,
                        })
                    break
        except (PermissionError, FileNotFoundError, ProcessLookupError, OSError):
            continue
    return services


def _pretty_app(raw):
    text = str(raw or "").strip()
    if "/" in text:
        text = os.path.basename(text)
    if "." in text and not text.startswith("."):
        parts = [p for p in text.split(".") if p]
        if len(parts) >= 2 and parts[0].lower() in ("org", "com", "net", "io", "dev"):
            text = parts[-1].capitalize()
    return text or "System Service"


def _probe_dbus():
    services = []
    night_light = {
        "available": False,
        "enabled": False,
        "running": False,
        "inhibited": False,
        "temperature": 6500,
    }
    try:
        from gi.repository import Gio, GLib
    except Exception:
        return services, night_light

    # 1) Power / Sleep Inhibitions: (what, app, reason, mode, cookie)
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        res = bus.call_sync(
            "org.kde.Solid.PowerManagement.PolicyAgent",
            "/org/kde/Solid/PowerManagement/PolicyAgent",
            "org.freedesktop.DBus.Properties",
            "Get",
            GLib.Variant("(ss)", ("org.kde.Solid.PowerManagement.PolicyAgent", "ActiveInhibitions")),
            GLib.VariantType("(v)"),
            Gio.DBusCallFlags.NONE,
            800,
            None,
        )
        items = res.get_child_value(0).get_variant().unpack()
        seen_inh = set()
        for entry in items:
            if not entry:
                continue
            if len(entry) >= 3:
                what = str(entry[0] or "sleep").strip()
                raw_app = str(entry[1] or "Power Management").strip()
                reason = str(entry[2] or "").strip()
            else:
                what = "sleep"
                raw_app = str(entry[0] or "Power Management").strip()
                reason = str(entry[1] if len(entry) > 1 else "").strip()
            app_label = _pretty_app(raw_app)
            detail = f"{reason} ({what})" if reason else f"Blocking {what}"
            key = (app_label, what)
            if key in seen_inh:
                continue
            seen_inh.add(key)
            services.append({
                "id": f"inh:{what}:{app_label}",
                "category": "inhibition",
                "categoryLabel": CATEGORY_LABELS["inhibition"],
                "appName": app_label,
                "detail": detail,
                "color": PRIVACY_COLORS["inhibition"],
                "active": True,
            })
    except Exception:
        pass

    # 2) KWin Night Light status
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        res = bus.call_sync(
            "org.kde.KWin.NightLight",
            "/org/kde/KWin/NightLight",
            "org.freedesktop.DBus.Properties",
            "GetAll",
            GLib.Variant("(s)", ("org.kde.KWin.NightLight",)),
            GLib.VariantType("(a{sv})"),
            Gio.DBusCallFlags.NONE,
            800,
            None,
        )
        props = res.unpack()[0]
        night_light["available"] = bool(props.get("available", False))
        night_light["enabled"] = bool(props.get("enabled", False))
        night_light["running"] = bool(props.get("running", False))
        night_light["inhibited"] = bool(props.get("inhibited", False))
        night_light["temperature"] = int(props.get("currentTemperature", 6500))
    except Exception:
        pass

    # 3) GeoClue2 Location (read-only system bus check)
    try:
        sys_bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        res = sys_bus.call_sync(
            "org.freedesktop.GeoClue2",
            "/org/freedesktop/GeoClue2/Manager",
            "org.freedesktop.DBus.Properties",
            "Get",
            GLib.Variant("(ss)", ("org.freedesktop.GeoClue2.Manager", "InUse")),
            GLib.VariantType("(v)"),
            Gio.DBusCallFlags.NONE,
            600,
            None,
        )
        in_use = bool(res.get_child_value(0).get_variant().unpack())
        if in_use:
            services.append({
                "id": "geoclue:inuse",
                "category": "location",
                "categoryLabel": CATEGORY_LABELS["location"],
                "appName": "Location Services",
                "detail": "GeoClue2 active",
                "color": PRIVACY_COLORS["location"],
                "active": True,
            })
    except Exception:
        pass

    return services, night_light


def main():
    services = _probe_pipewire()
    if not any(s["category"] == "camera" for s in services):
        services.extend(_probe_proc_v4l2())
    dbus_services, night_light = _probe_dbus()
    services.extend(dbus_services)

    present_cats = {s["category"] for s in services}
    dot_cat = "none"
    for cat in DOT_PRIORITY:
        if cat in present_cats:
            dot_cat = cat
            break

    if len(services) == 1:
        pill_label = f"{services[0]['appName']} · {services[0]['categoryLabel']}"
    elif len(services) > 1:
        pill_label = f"System Services ({len(services)})"
    else:
        pill_label = "System Services"

    out = {
        "ok": True,
        "dotCategory": dot_cat,
        "dotColor": PRIVACY_COLORS.get(dot_cat, "transparent"),
        "pillLabel": pill_label,
        "activeCount": len(services),
        "nightLight": night_light,
        "services": services,
    }
    print(json.dumps(out, separators=(",", ":")))


if __name__ == "__main__":
    sys.exit(main())
