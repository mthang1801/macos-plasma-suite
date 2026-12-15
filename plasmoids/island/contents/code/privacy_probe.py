#!/usr/bin/env python3
"""User-space helper for Widget D (com.macosglass.island):
  - Default (no args): lightweight PipeWire + v4l2 privacy probe (Mic / Camera / Screen Recording)
  - --stat <uri...>: resolve file:// URIs / paths and return size + MIME icon metadata for File Drop Shelf
  - --copy <text>: copy text to Wayland/X11 clipboard without blocking
"""

import json
import os
import re
import shutil
import subprocess
import sys
from urllib.parse import unquote, urlparse

PRIVACY_COLORS = {
    "camera": "#30D158",
    "microphone": "#FF9F0A",
    "screen": "#FF453A",
    "audio_capture": "#BF5AF2",
    "none": "transparent",
}

CATEGORY_LABELS = {
    "camera": "Camera",
    "microphone": "Microphone",
    "screen": "Screen Recording",
    "audio_capture": "System Audio Capture",
}

PRIORITY_ORDER = ["camera", "microphone", "screen", "audio_capture"]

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

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp", ".svg", ".ico", ".avif"}
AUDIO_EXTS = {".mp3", ".flac", ".wav", ".ogg", ".opus", ".m4a", ".aac"}
VIDEO_EXTS = {".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v"}
ARCHIVE_EXTS = {".zip", ".tar", ".gz", ".xz", ".bz2", ".zst", ".7z", ".rar"}
CODE_EXTS = {
    ".py", ".qml", ".js", ".ts", ".tsx", ".jsx", ".go", ".rs",
    ".c", ".cpp", ".h", ".sh", ".bash", ".json", ".yaml", ".yml", ".toml", ".xml", ".html", ".css",
}
TEXT_EXTS = {".txt", ".md", ".log", ".csv", ".ini", ".conf"}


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
            clients[obj.get("id")] = obj.get("info", {}).get("props", {})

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
            if os.stat(pdir).st_uid != uid:
                continue
            with open(os.path.join(pdir, "comm"), "r", encoding="utf-8", errors="ignore") as f:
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


def run_privacy_probe():
    services = _probe_pipewire()
    if not any(s["category"] == "camera" for s in services):
        services.extend(_probe_proc_v4l2())

    present = {s["category"] for s in services}
    primary_cat = "none"
    for cat in PRIORITY_ORDER:
        if cat in present:
            primary_cat = cat
            break

    if len(services) == 1:
        summary = f"{services[0]['appName']} · {services[0]['categoryLabel']}"
    elif len(services) > 1:
        cats = [CATEGORY_LABELS[c] for c in PRIORITY_ORDER if c in present]
        summary = f"{len(services)} active · " + ", ".join(cats[:2])
    else:
        summary = "All Clear"

    out = {
        "ok": True,
        "primaryCategory": primary_cat,
        "primaryColor": PRIVACY_COLORS.get(primary_cat, "transparent"),
        "activeCount": len(services),
        "summary": summary,
        "services": services,
    }
    print(json.dumps(out, separators=(",", ":")))
    return 0


def _format_size(num_bytes):
    if num_bytes < 0:
        return ""
    units = ["B", "KB", "MB", "GB", "TB"]
    val = float(num_bytes)
    for unit in units:
        if val < 1024.0 or unit == units[-1]:
            if unit == "B":
                return f"{int(val)} B"
            return f"{val:.1f} {unit}"
        val /= 1024.0
    return f"{int(num_bytes)} B"


def _resolve_uri(raw):
    raw_str = str(raw or "").strip()
    if not raw_str:
        return "", ""
    if raw_str.startswith("file://"):
        parsed = urlparse(raw_str)
        path = unquote(parsed.path or "")
        return raw_str, path
    path = os.path.expanduser(raw_str)
    abs_path = os.path.abspath(path)
    return "file://" + abs_path, abs_path


def _icon_for_path(path, is_dir):
    if is_dir:
        return "folder", False
    ext = os.path.splitext(path)[1].lower()
    if ext in IMAGE_EXTS:
        return "image-x-generic", True
    if ext in AUDIO_EXTS:
        return "audio-x-generic", False
    if ext in VIDEO_EXTS:
        return "video-x-generic", False
    if ext == ".pdf":
        return "application-pdf", False
    if ext in ARCHIVE_EXTS:
        return "application-x-archive", False
    if ext in CODE_EXTS:
        return "text-x-script", False
    if ext in TEXT_EXTS:
        return "text-x-generic", False
    return "unknown", False


def run_stat(raw_uris):
    files = []
    for raw in raw_uris:
        uri, path = _resolve_uri(raw)
        if not path:
            continue
        exists = os.path.exists(path)
        is_dir = os.path.isdir(path) if exists else False
        name = os.path.basename(path.rstrip("/")) or path
        parent_name = os.path.basename(os.path.dirname(path.rstrip("/"))) or "/"
        icon_name, is_image = _icon_for_path(path, is_dir)

        size_text = ""
        if not exists:
            size_text = "Missing"
        elif is_dir:
            try:
                count = len(os.listdir(path))
                size_text = f"{count} items"
            except Exception:
                size_text = "Folder"
        else:
            try:
                size_text = _format_size(os.path.getsize(path))
            except Exception:
                size_text = ""

        files.append({
            "uri": uri,
            "path": path,
            "name": name,
            "parentName": parent_name,
            "sizeText": size_text,
            "isDir": is_dir,
            "isImage": is_image and exists,
            "iconName": icon_name,
            "exists": exists,
        })

    print(json.dumps({"ok": True, "files": files}, separators=(",", ":")))
    return 0


def run_copy(text):
    payload = text.encode("utf-8")
    candidates = [
        ["wl-copy"],
        ["xclip", "-selection", "clipboard"],
        ["xsel", "--clipboard", "--input"],
    ]
    for cmd in candidates:
        exe = shutil.which(cmd[0])
        if not exe:
            continue
        try:
            proc = subprocess.Popen(
                [exe, *cmd[1:]],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            if proc.stdin is not None:
                proc.stdin.write(payload)
                proc.stdin.close()
            print(json.dumps({"ok": True, "tool": cmd[0]}, separators=(",", ":")))
            return 0
        except Exception:
            continue
    print(json.dumps({"ok": False, "error": "no-clipboard-tool"}, separators=(",", ":")))
    return 1


def main():
    args = sys.argv[1:]
    if not args:
        return run_privacy_probe()
    if args[0] == "--stat":
        return run_stat(args[1:])
    if args[0] == "--copy":
        text = args[1] if len(args) > 1 else ""
        return run_copy(text)
    print(json.dumps({"ok": False, "error": "unknown-args"}, separators=(",", ":")))
    return 1


if __name__ == "__main__":
    sys.exit(main())

