#!/usr/bin/env python3
"""User-space DBusMenu and freedesktop .desktop action bridge for com.macosglass.topbar."""

from __future__ import annotations

import configparser
import ctypes
import http.server
import json
import os
import pathlib
import re
import secrets
import shlex
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import xml.etree.ElementTree as ET

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib


SHORTCUT_KEY_MAP = {
    "Control": "Ctrl",
    "Return": "Enter",
    "Delete": "Del",
    "Escape": "Esc",
    "BackSpace": "Backspace",
    "Super_L": "Meta",
    "Super_R": "Meta",
    "Super": "Meta",
    "plus": "+",
    "minus": "−",
    "equal": "=",
    "underscore": "_",
    "slash": "/",
    "backslash": "\\",
    "comma": ",",
    "period": ".",
    "bracketleft": "[",
    "bracketright": "]",
    "space": "Space",
    "Backtab": "Tab",
    "Left": "←",
    "Right": "→",
    "Up": "↑",
    "Down": "↓",
    "Prior": "PgUp",
    "Next": "PgDn",
    "Home": "Home",
    "End": "End",
    "Insert": "Ins",
}

FIELD_CODE_RE = re.compile(r"%[uUfFickdDnNvm]")
SETTINGS_WORD_RE = re.compile(r"\b(preferences?|settings|cài đặt|tùy chỉnh)\b", re.IGNORECASE)
CONFIGURE_SECONDARY_RE = re.compile(
    r"\b(toolbars?|shortcuts?|notifications?|languages?|keyboards?|tabs?|profiles?|tool\s*views?|panels?)\b",
    re.IGNORECASE,
)

_DESKTOP_CACHE_LOCK = threading.Lock()
_DESKTOP_CACHE: dict[str, dict] = {}
_RECENT_CACHE_LOCK = threading.Lock()
_RECENT_CACHE: dict[str, object] = {"path": "", "mtime_ns": -1, "items": []}


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")


def clean_mnemonic(label: object) -> str:
    if not isinstance(label, str):
        return ""
    placeholder = "\x00"
    cleaned = label.replace("__", placeholder).replace("_", "").replace(placeholder, "_")
    return cleaned.strip()


def format_shortcut(raw_shortcut: object) -> str:
    if not isinstance(raw_shortcut, (list, tuple)) or len(raw_shortcut) == 0:
        return ""
    combo = raw_shortcut[0]
    if not isinstance(combo, (list, tuple)) or len(combo) == 0:
        return ""
    parts = [SHORTCUT_KEY_MAP.get(str(tok), str(tok)) for tok in combo if str(tok)]
    return "+".join(parts)


def get_session_bus() -> Gio.DBusConnection:
    return Gio.bus_get_sync(Gio.BusType.SESSION, None)


def dbus_about_to_show(bus: Gio.DBusConnection, service: str, path: str, item_id: int) -> bool:
    try:
        res = bus.call_sync(
            service,
            path,
            "com.canonical.dbusmenu",
            "AboutToShow",
            GLib.Variant("(i)", (item_id,)),
            None,
            Gio.DBusCallFlags.NONE,
            500,
            None,
        )
        unpacked = res.unpack()
        if isinstance(unpacked, tuple) and len(unpacked) > 0:
            return bool(unpacked[0])
        return bool(unpacked)
    except Exception:
        return False


def dbus_send_event(
    bus: Gio.DBusConnection,
    service: str,
    path: str,
    item_id: int,
    event_id: str,
    timeout_ms: int = 500,
) -> bool:
    try:
        bus.call_sync(
            service,
            path,
            "com.canonical.dbusmenu",
            "Event",
            GLib.Variant("(isvu)", (item_id, event_id, GLib.Variant("s", ""), int(time.time()))),
            None,
            Gio.DBusCallFlags.NONE,
            timeout_ms,
            None,
        )
        return True
    except Exception:
        return False


def dbus_get_layout(
    bus: Gio.DBusConnection,
    service: str,
    path: str,
    parent_id: int,
    recursion_depth: int,
    timeout_ms: int,
):
    res = bus.call_sync(
        service,
        path,
        "com.canonical.dbusmenu",
        "GetLayout",
        GLib.Variant("(iias)", (parent_id, recursion_depth, [])),
        None,
        Gio.DBusCallFlags.NONE,
        timeout_ms,
        None,
    )
    return res.unpack()


def cmd_toplevel(service: str, path: str, bus: Gio.DBusConnection | None = None) -> dict:
    bus = bus or get_session_bus()
    need_update = dbus_about_to_show(bus, service, path, 0)
    revision, layout = dbus_get_layout(bus, service, path, 0, 1, 700)
    children = layout[2] if len(layout) > 2 else []

    if need_update or len(children) == 0:
        time.sleep(0.04)
        revision, layout = dbus_get_layout(bus, service, path, 0, 1, 700)
        children = layout[2] if len(layout) > 2 else []

    items = []
    for child in children:
        cid, props, subchildren = child[0], child[1], child[2]
        if props.get("visible") is False:
            continue
        if props.get("type") == "separator":
            continue
        label = clean_mnemonic(props.get("label", ""))
        if not label:
            continue
        has_sub = (props.get("children-display") == "submenu") or (len(subchildren) > 0)
        items.append(
            {
                "id": int(cid),
                "label": label,
                "enabled": bool(props.get("enabled", True)),
                "hasSubmenu": bool(has_sub),
            }
        )
    return {"ok": True, "revision": int(revision), "items": items}


def _normalize_dbus_item(child: tuple) -> dict | None:
    cid, props, subchildren = child[0], child[1], child[2]
    if props.get("visible") is False:
        return None
    if props.get("type") == "separator":
        return {"id": int(cid), "type": "separator"}

    label = clean_mnemonic(props.get("label", ""))
    if not label:
        return None
    toggle_type = str(props.get("toggle-type", "") or "")
    toggle_state = props.get("toggle-state", 0)
    icon_name = str(props.get("icon-name", "") or "")
    has_sub = (props.get("children-display") == "submenu") or (len(subchildren) > 0)

    return {
        "id": int(cid),
        "type": "item",
        "label": label,
        "iconName": icon_name,
        "shortcut": format_shortcut(props.get("shortcut")),
        "enabled": bool(props.get("enabled", True)),
        "checkable": toggle_type in ("checkmark", "radio"),
        "checked": int(toggle_state or 0) == 1,
        "hasSubmenu": bool(has_sub),
    }


def cmd_submenu(
    service: str,
    path: str,
    parent_id_str: str,
    bus: Gio.DBusConnection | None = None,
) -> dict:
    parent_id = int(parent_id_str)
    bus = bus or get_session_bus()
    need_update = dbus_about_to_show(bus, service, path, parent_id)
    revision, layout = dbus_get_layout(bus, service, path, parent_id, 2, 700)
    children = layout[2] if len(layout) > 2 else []

    if need_update or len(children) == 0:
        time.sleep(0.04)
        revision, layout = dbus_get_layout(bus, service, path, parent_id, 2, 700)
        children = layout[2] if len(layout) > 2 else []

    if len(children) == 0:
        if dbus_send_event(bus, service, path, parent_id, "opened", 400):
            time.sleep(0.04)
            revision, layout = dbus_get_layout(bus, service, path, parent_id, 2, 700)
            children = layout[2] if len(layout) > 2 else []

    normalized = []
    for child in children:
        entry = _normalize_dbus_item(child)
        if entry is None:
            continue
        if entry["type"] == "separator":
            if normalized and normalized[-1]["type"] != "separator":
                normalized.append(entry)
            continue
        normalized.append(entry)

    while normalized and normalized[-1]["type"] == "separator":
        normalized.pop()

    return {
        "ok": True,
        "revision": int(revision),
        "parentId": parent_id,
        "items": normalized,
    }


def cmd_trigger(
    service: str,
    path: str,
    item_id_str: str,
    bus: Gio.DBusConnection | None = None,
) -> dict:
    item_id = int(item_id_str)
    bus = bus or get_session_bus()
    bus.call_sync(
        service,
        path,
        "com.canonical.dbusmenu",
        "Event",
        GLib.Variant("(isvu)", (item_id, "clicked", GLib.Variant("s", ""), int(time.time()))),
        None,
        Gio.DBusCallFlags.NONE,
        700,
        None,
    )
    return {"ok": True, "triggered": item_id}


def _fetch_full_layout(bus: Gio.DBusConnection, service: str, path: str, max_depth: int = 4):
    try:
        return dbus_get_layout(bus, service, path, 0, -1, 900)
    except Exception:
        return dbus_get_layout(bus, service, path, 0, max_depth, 900)


def cmd_search(
    service: str,
    path: str,
    query: str,
    limit: int = 12,
    bus: Gio.DBusConnection | None = None,
) -> dict:
    q = (query or "").strip().lower()
    if not q or not service or not path:
        return {"ok": True, "items": []}

    bus = bus or get_session_bus()
    _revision, layout = _fetch_full_layout(bus, service, path)
    top_children = layout[2] if len(layout) > 2 else []

    matches: list[tuple[int, int, int, dict]] = []
    visited = 0
    order = 0

    def walk(nodes: list, parents: list[str], depth: int) -> None:
        nonlocal visited, order
        if depth > 4 or visited >= 500:
            return
        for node in nodes:
            if visited >= 500:
                return
            visited += 1
            cid, props, subchildren = node[0], node[1], node[2]
            if props.get("visible") is False or props.get("enabled") is False:
                continue
            if props.get("type") == "separator":
                continue

            label = clean_mnemonic(props.get("label", ""))
            if not label:
                continue
            is_submenu = (props.get("children-display") == "submenu") or (len(subchildren) > 0)
            if is_submenu:
                if len(subchildren) > 0:
                    walk(subchildren, parents + [label], depth + 1)
                continue

            label_low = label.lower()
            crumb = " › ".join(parents)
            crumb_low = crumb.lower()
            score = -1
            if label_low.startswith(q):
                score = 0
            elif any(part.startswith(q) for part in label_low.split()):
                score = 1
            elif q in label_low:
                score = 2
            elif q in crumb_low:
                score = 3

            if score >= 0:
                toggle_type = str(props.get("toggle-type", "") or "")
                toggle_state = props.get("toggle-state", 0)
                matches.append(
                    (
                        score,
                        len(crumb),
                        order,
                        {
                            "id": int(cid),
                            "type": "item",
                            "label": label,
                            "breadcrumb": crumb,
                            "iconName": str(props.get("icon-name", "") or ""),
                            "shortcut": format_shortcut(props.get("shortcut")),
                            "enabled": True,
                            "checkable": toggle_type in ("checkmark", "radio"),
                            "checked": int(toggle_state or 0) == 1,
                            "hasSubmenu": False,
                        },
                    )
                )
                order += 1

    walk(top_children, [], 0)
    matches.sort(key=lambda row: (row[0], row[1], row[2]))
    return {"ok": True, "items": [row[3] for row in matches[: max(1, min(30, limit))]]}


def cmd_find_settings(
    service: str,
    path: str,
    bus: Gio.DBusConnection | None = None,
) -> dict:
    if not service or not path:
        return {"ok": True, "item": None}

    bus = bus or get_session_bus()
    _revision, layout = dbus_get_layout(bus, service, path, 0, 2, 600)
    top_children = layout[2] if len(layout) > 2 else []

    candidates: list[tuple[int, int, dict]] = []
    for top_node in top_children:
        _tid, tprops, tsub = top_node[0], top_node[1], top_node[2]
        if tprops.get("visible") is False:
            continue
        top_label = clean_mnemonic(tprops.get("label", "")).lower()
        if any(k in top_label for k in ("setting", "prefer", "cài đặt", "tùy chỉnh")):
            top_bonus = 0
        elif any(k in top_label for k in ("edit", "file")):
            top_bonus = 3
        else:
            top_bonus = 5

        for child in tsub:
            cid, props, subchildren = child[0], child[1], child[2]
            if props.get("visible") is False or props.get("enabled") is False:
                continue
            if props.get("type") == "separator":
                continue
            has_sub = (props.get("children-display") == "submenu") or (len(subchildren) > 0)
            if has_sub:
                continue
            label = clean_mnemonic(props.get("label", ""))
            if not label:
                continue
            low = label.lower()

            score = -1
            if SETTINGS_WORD_RE.search(low) and not CONFIGURE_SECONDARY_RE.search(low):
                score = 0 + top_bonus
            elif low.startswith("configure ") and not CONFIGURE_SECONDARY_RE.search(low):
                score = 1 + top_bonus
            elif SETTINGS_WORD_RE.search(low):
                score = 6 + top_bonus

            if score >= 0:
                candidates.append(
                    (
                        score,
                        len(candidates),
                        {
                            "id": int(cid),
                            "label": label,
                            "shortcut": format_shortcut(props.get("shortcut")),
                        },
                    )
                )

    candidates.sort(key=lambda row: (row[0], row[1]))
    return {"ok": True, "item": candidates[0][2] if candidates else None}


def _infer_recent_icon(local_path: str, mime_type: str, is_dir: bool) -> str:
    if is_dir:
        return "folder-symbolic"
    mime = (mime_type or "").lower()
    if mime.startswith("image/"):
        return "image-x-generic-symbolic"
    if mime.startswith("audio/"):
        return "audio-x-generic-symbolic"
    if mime.startswith("video/"):
        return "video-x-generic-symbolic"
    if "pdf" in mime or local_path.lower().endswith(".pdf"):
        return "application-pdf-symbolic"
    if mime.startswith("text/") or local_path.lower().endswith(
        (".md", ".txt", ".py", ".qml", ".js", ".ts", ".json", ".sh", ".xml", ".yaml", ".yml")
    ):
        return "text-x-generic-symbolic"
    return "document-open-recent-symbolic"


def _shorten_home(path_str: str) -> str:
    home = os.path.expanduser("~")
    if path_str == home:
        return "~"
    if path_str.startswith(home + os.sep):
        return "~" + path_str[len(home) :]
    return path_str


def cmd_recent_items(limit: int = 10, xbel_path: str | None = None) -> dict:
    resolved_xbel = os.path.expanduser(xbel_path or "~/.local/share/recently-used.xbel")
    if not os.path.isfile(resolved_xbel):
        return {"ok": True, "items": []}

    limit_clamped = max(1, min(25, int(limit)))
    try:
        st = os.stat(resolved_xbel)
        mtime_ns = int(st.st_mtime_ns)
    except OSError:
        return {"ok": True, "items": []}

    with _RECENT_CACHE_LOCK:
        if _RECENT_CACHE["path"] == resolved_xbel and _RECENT_CACHE["mtime_ns"] == mtime_ns:
            cached = _RECENT_CACHE["items"]
            if isinstance(cached, list):
                return {"ok": True, "items": cached[:limit_clamped]}

    try:
        tree = ET.parse(resolved_xbel)
        root = tree.getroot()
    except Exception:
        return {"ok": True, "items": []}

    collected: list[tuple[str, str, str, str]] = []
    for elem in root.iter():
        if not elem.tag.endswith("bookmark"):
            continue
        href = elem.attrib.get("href", "")
        if not href.startswith("file://"):
            continue
        ts = elem.attrib.get("visited") or elem.attrib.get("modified") or elem.attrib.get("added") or ""
        mime_type = ""
        for sub in elem.iter():
            if sub.tag.endswith("mime-type"):
                mime_type = sub.attrib.get("type", "")
                break
        collected.append((ts, href, mime_type, elem.attrib.get("added", "")))

    collected.sort(key=lambda row: (row[0], row[3]), reverse=True)

    seen_paths: set[str] = set()
    items: list[dict] = []
    for _ts, href, mime_type, _added in collected:
        local_path = urllib.parse.unquote(urllib.parse.urlparse(href).path)
        if not local_path:
            continue
        norm_path = os.path.normpath(local_path)
        if norm_path in seen_paths or not os.path.exists(norm_path):
            continue
        seen_paths.add(norm_path)
        is_dir = os.path.isdir(norm_path)
        label = os.path.basename(norm_path) or norm_path
        parent = _shorten_home(os.path.dirname(norm_path))
        items.append(
            {
                "label": label,
                "path": norm_path,
                "subtitle": parent,
                "iconName": _infer_recent_icon(norm_path, mime_type, is_dir),
                "isDir": is_dir,
            }
        )
        if len(items) >= 25:
            break

    with _RECENT_CACHE_LOCK:
        _RECENT_CACHE["path"] = resolved_xbel
        _RECENT_CACHE["mtime_ns"] = mtime_ns
        _RECENT_CACHE["items"] = items

    return {"ok": True, "items": items[:limit_clamped]}


def cmd_open_path(target_path: str) -> dict:
    raw = os.path.expanduser((target_path or "").strip())
    if not raw or not os.path.exists(raw):
        return {"ok": False, "error": "Path does not exist"}
    subprocess.Popen(
        ["xdg-open", raw],
        start_new_session=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return {"ok": True, "opened": raw}


def cmd_bridge_endpoint(token: str) -> dict:
    safe_token = _sanitize_token(token)
    info_path = _runtime_view_dir() / f"{safe_token}.json"
    if not info_path.is_file():
        return {"ok": False, "error": "Daemon endpoint not ready"}
    try:
        data = json.loads(info_path.read_text(encoding="utf-8"))
        pid = int(data.get("pid", 0))
        port = int(data.get("port", 0))
        secret = str(data.get("token", ""))
        if pid <= 0 or port <= 0 or not secret:
            return {"ok": False, "error": "Invalid daemon metadata"}
        cmdline_path = pathlib.Path(f"/proc/{pid}/cmdline")
        if not cmdline_path.is_file():
            return {"ok": False, "error": "Daemon process not running"}
        cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
        if "appmenu_bridge.py" not in cmdline or "hold-view" not in cmdline:
            return {"ok": False, "error": "Daemon PID mismatch"}
        return {"ok": True, "pid": pid, "port": port, "token": secret}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def _runtime_view_dir() -> pathlib.Path:
    base = os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/runtime-{os.getuid()}"
    view_dir = pathlib.Path(base) / "macosglass-appmenu-view"
    view_dir.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(view_dir, 0o700)
    except Exception:
        pass
    return view_dir


def _sanitize_token(token: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]", "", token or "")
    return cleaned or "default"


def _set_pdeathsig_term() -> None:
    try:
        libc = ctypes.CDLL("libc.so.6", use_errno=True)
        # PR_SET_PDEATHSIG = 1
        libc.prctl(1, signal.SIGTERM, 0, 0, 0)
    except Exception:
        pass


def _ensure_kde_registrar_active(connection: Gio.DBusConnection) -> None:
    has_registrar = False
    try:
        res = connection.call_sync(
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameHasOwner",
            GLib.Variant("(s)", ("com.canonical.AppMenu.Registrar",)),
            None,
            Gio.DBusCallFlags.NONE,
            400,
            None,
        )
        unpacked = res.unpack()
        has_registrar = bool(unpacked[0]) if isinstance(unpacked, tuple) and unpacked else False
    except Exception:
        has_registrar = False

    if not has_registrar:
        try:
            connection.call_sync(
                "org.kde.kded6",
                "/kded",
                "org.kde.kded6",
                "loadModule",
                GLib.Variant("(s)", ("appmenu",)),
                None,
                Gio.DBusCallFlags.NONE,
                500,
                None,
            )
        except Exception:
            pass

    try:
        connection.call_sync(
            "org.kde.kappmenu",
            "/KAppMenu",
            "org.kde.kappmenu",
            "reconfigure",
            None,
            None,
            Gio.DBusCallFlags.NONE,
            500,
            None,
        )
    except Exception:
        pass


def _is_bridge_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    cmdline_path = pathlib.Path(f"/proc/{pid}/cmdline")
    if not cmdline_path.is_file():
        return False
    try:
        cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
        return "appmenu_bridge.py" in cmdline and "hold-view" in cmdline
    except Exception:
        return False


def _prune_stale_view_pids(view_dir: pathlib.Path) -> None:
    """Remove leftover hold-view PID/JSON metadata whose processes no longer exist."""
    for pid_file in view_dir.glob("*.pid"):
        try:
            pid = int(pid_file.read_text(encoding="utf-8").strip())
            if _is_bridge_pid_alive(pid):
                continue
            pid_file.unlink()
        except Exception:
            try:
                pid_file.unlink()
            except Exception:
                pass

    for json_file in view_dir.glob("*.json"):
        try:
            data = json.loads(json_file.read_text(encoding="utf-8"))
            pid = int(data.get("pid", 0))
            if _is_bridge_pid_alive(pid):
                continue
            json_file.unlink()
        except Exception:
            try:
                json_file.unlink()
            except Exception:
                pass


def _write_private_json(target_path: pathlib.Path, payload: dict) -> None:
    tmp_path = target_path.with_suffix(".json.tmp")
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, raw)
    finally:
        os.close(fd)
    os.replace(tmp_path, target_path)


class _BridgeHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def cmd_hold_view(token: str) -> int:
    """Own org.kde.kappmenuview on D-Bus and serve low-latency loopback HTTP requests."""
    _set_pdeathsig_term()
    safe_token = _sanitize_token(token)
    view_dir = _runtime_view_dir()
    _prune_stale_view_pids(view_dir)
    pid_path = view_dir / f"{safe_token}.pid"
    info_path = view_dir / f"{safe_token}.json"
    pid_str = str(os.getpid())
    pid_path.write_text(pid_str, encoding="utf-8")

    loop = GLib.MainLoop()
    shared_bus = get_session_bus()
    bridge_secret = secrets.token_hex(24)

    def request_quit(*_args) -> bool:
        if loop.is_running():
            loop.quit()
        return False

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:
            return

        def _send_json(self, status: int, body: dict) -> None:
            encoded = json.dumps(body, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(encoded)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(encoded)

        def do_POST(self) -> None:
            hdr_token = str(self.headers.get("X-Bridge-Token", "") or "")
            if not secrets.compare_digest(hdr_token, bridge_secret):
                self._send_json(403, {"ok": False, "error": "Forbidden"})
                return

            try:
                content_len = int(self.headers.get("Content-Length", "0") or "0")
            except ValueError:
                self._send_json(400, {"ok": False, "error": "Invalid Content-Length"})
                return
            if content_len < 0 or content_len > 65536:
                self._send_json(400, {"ok": False, "error": "Payload out of range"})
                return

            try:
                raw_body = self.rfile.read(content_len) if content_len > 0 else b"{}"
                req = json.loads(raw_body.decode("utf-8")) if raw_body else {}
                if not isinstance(req, dict):
                    req = {}
            except Exception:
                self._send_json(400, {"ok": False, "error": "Invalid JSON"})
                return

            endpoint = urllib.parse.urlparse(self.path).path.lstrip("/")
            try:
                if endpoint == "toplevel":
                    res = cmd_toplevel(str(req.get("service", "")), str(req.get("path", "")), bus=shared_bus)
                elif endpoint == "submenu":
                    res = cmd_submenu(
                        str(req.get("service", "")),
                        str(req.get("path", "")),
                        str(req.get("parentId", "0")),
                        bus=shared_bus,
                    )
                elif endpoint == "trigger":
                    res = cmd_trigger(
                        str(req.get("service", "")),
                        str(req.get("path", "")),
                        str(req.get("itemId", "0")),
                        bus=shared_bus,
                    )
                elif endpoint == "search":
                    res = cmd_search(
                        str(req.get("service", "")),
                        str(req.get("path", "")),
                        str(req.get("query", "")),
                        int(req.get("limit", 12) or 12),
                        bus=shared_bus,
                    )
                elif endpoint == "find-settings":
                    res = cmd_find_settings(str(req.get("service", "")), str(req.get("path", "")), bus=shared_bus)
                elif endpoint == "recent-items":
                    res = cmd_recent_items(
                        int(req.get("limit", 10) or 10),
                        str(req.get("xbelPath", "")) or None,
                    )
                elif endpoint == "desktop-actions":
                    ref = str(req.get("ref", ""))
                    with _DESKTOP_CACHE_LOCK:
                        cached = _DESKTOP_CACHE.get(ref)
                    if cached is None:
                        cached = cmd_desktop_actions(ref)
                        with _DESKTOP_CACHE_LOCK:
                            _DESKTOP_CACHE[ref] = cached
                    res = cached
                elif endpoint == "launch-action":
                    res = cmd_launch_action(str(req.get("desktopFile", "")), str(req.get("actionId", "")))
                elif endpoint == "open-path":
                    res = cmd_open_path(str(req.get("path", "")))
                elif endpoint == "shutdown":
                    res = {"ok": True}
                    GLib.idle_add(request_quit)
                else:
                    res = {"ok": False, "error": f"Unknown endpoint '{endpoint}'"}
                self._send_json(200, res)
            except Exception as exc:
                self._send_json(200, {"ok": False, "error": str(exc)})

    server = _BridgeHTTPServer(("127.0.0.1", 0), Handler)
    port = int(server.server_address[1])
    _write_private_json(info_path, {"pid": os.getpid(), "port": port, "token": bridge_secret})
    http_thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.25}, daemon=True)
    http_thread.start()

    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, sig, request_quit)
        except Exception:
            signal.signal(sig, lambda _s, _f: request_quit())

    def on_bus_acquired(connection: Gio.DBusConnection, _name: str) -> None:
        connection.connect("closed", lambda *_args: request_quit())

    def on_name_acquired(connection: Gio.DBusConnection, _name: str) -> None:
        _ensure_kde_registrar_active(connection)

    owner_id = Gio.bus_own_name(
        Gio.BusType.SESSION,
        "org.kde.kappmenuview",
        Gio.BusNameOwnerFlags.NONE,
        on_bus_acquired,
        on_name_acquired,
        None,
    )

    try:
        loop.run()
    finally:
        try:
            server.shutdown()
            server.server_close()
        except Exception:
            pass
        try:
            Gio.bus_unown_name(owner_id)
        except Exception:
            pass
        for path_obj in (pid_path, info_path):
            try:
                if path_obj.is_file():
                    if path_obj.suffix == ".pid" and path_obj.read_text(encoding="utf-8").strip() != pid_str:
                        continue
                    path_obj.unlink()
            except Exception:
                pass
    return 0


def cmd_release_view(token: str) -> dict:
    """Terminate the matching hold-view helper process recorded under token."""
    safe_token = _sanitize_token(token)
    view_dir = _runtime_view_dir()
    pid_path = view_dir / f"{safe_token}.pid"
    info_path = view_dir / f"{safe_token}.json"
    if not pid_path.is_file() and not info_path.is_file():
        return {"ok": True, "released": False}

    released = False
    try:
        pid = 0
        if pid_path.is_file():
            pid = int(pid_path.read_text(encoding="utf-8").strip())
        elif info_path.is_file():
            pid = int(json.loads(info_path.read_text(encoding="utf-8")).get("pid", 0))
        cmdline_path = pathlib.Path(f"/proc/{pid}/cmdline") if pid > 0 else None
        if cmdline_path and cmdline_path.is_file():
            cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
            if "appmenu_bridge.py" in cmdline and safe_token in cmdline:
                os.kill(pid, signal.SIGTERM)
                released = True
    except ProcessLookupError:
        released = False
    except Exception:
        released = False
    finally:
        for path_obj in (pid_path, info_path):
            try:
                path_obj.unlink()
            except Exception:
                pass

    return {"ok": True, "released": released}


def resolve_desktop_file(ref: str) -> str:
    raw = (ref or "").strip()
    if not raw:
        return ""

    if "?" in raw:
        raw = raw.split("?", 1)[0]
    if "#" in raw:
        raw = raw.split("#", 1)[0]

    if raw.startswith("file://"):
        local_path = urllib.parse.unquote(raw[7:])
        if local_path.endswith(".desktop") and os.path.isfile(local_path):
            return local_path
        raw = os.path.basename(local_path)
    elif raw.startswith("applications:"):
        raw = raw[len("applications:") :].lstrip("/")

    if os.path.isabs(raw) and raw.endswith(".desktop") and os.path.isfile(raw):
        return raw

    base = os.path.basename(raw)
    candidates = []
    if base.endswith(".desktop"):
        candidates.append(base)
        candidates.append(base.lower())
    else:
        candidates.append(base + ".desktop")
        candidates.append(base.lower() + ".desktop")

    search_dirs = [
        os.path.expanduser("~/.local/share/applications"),
        os.path.expanduser("~/.local/share/flatpak/exports/share/applications"),
        "/var/lib/flatpak/exports/share/applications",
        "/usr/local/share/applications",
        "/usr/share/applications",
    ]
    for data_dir in os.environ.get("XDG_DATA_DIRS", "").split(":"):
        if data_dir:
            app_dir = os.path.join(data_dir, "applications")
            if app_dir not in search_dirs:
                search_dirs.append(app_dir)

    for directory in search_dirs:
        if not os.path.isdir(directory):
            continue
        for cand in candidates:
            full = os.path.join(directory, cand)
            if os.path.isfile(full):
                return full
    return ""


def load_desktop_parser(path: str) -> configparser.RawConfigParser:
    parser = configparser.RawConfigParser(strict=False, interpolation=None)
    parser.optionxform = str
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        parser.read_file(fh)
    return parser


def cmd_desktop_actions(ref: str) -> dict:
    desktop_path = resolve_desktop_file(ref)
    if not desktop_path:
        return {"ok": True, "desktopFile": "", "appName": "", "comment": "", "actions": []}

    parser = load_desktop_parser(desktop_path)
    if not parser.has_section("Desktop Entry"):
        return {"ok": True, "desktopFile": "", "appName": "", "comment": "", "actions": []}

    entry = parser["Desktop Entry"]
    app_name = str(entry.get("Name", "") or "")
    comment = str(entry.get("Comment", "") or entry.get("GenericName", "") or "")
    actions_raw = str(entry.get("Actions", "") or "")

    actions = []
    for aid in [a.strip() for a in actions_raw.split(";") if a.strip()]:
        sec = f"Desktop Action {aid}"
        if not parser.has_section(sec):
            continue
        sec_map = parser[sec]
        action_name = str(sec_map.get("Name", "") or "").strip()
        exec_cmd = str(sec_map.get("Exec", "") or "").strip()
        if not action_name or not exec_cmd:
            continue
        actions.append(
            {
                "id": aid,
                "label": action_name,
                "iconName": str(sec_map.get("Icon", "") or "").strip(),
            }
        )

    return {
        "ok": True,
        "desktopFile": desktop_path,
        "appName": app_name,
        "comment": comment,
        "actions": actions,
    }


def strip_exec_field_codes(exec_line: str) -> list[str]:
    tokens = shlex.split(exec_line)
    cleaned = []
    for tok in tokens:
        if FIELD_CODE_RE.fullmatch(tok):
            continue
        sub = FIELD_CODE_RE.sub("", tok).replace("%%", "%").strip()
        if sub:
            cleaned.append(sub)
    return cleaned


def cmd_launch_action(desktop_file: str, action_id: str) -> dict:
    if not desktop_file or not desktop_file.endswith(".desktop") or not os.path.isfile(desktop_file):
        return {"ok": False, "error": "Desktop file not found"}

    parser = load_desktop_parser(desktop_file)
    sec = f"Desktop Action {action_id}"
    if not parser.has_section(sec):
        return {"ok": False, "error": f"Action '{action_id}' not found"}

    exec_line = str(parser[sec].get("Exec", "") or "").strip()
    if not exec_line:
        return {"ok": False, "error": f"Empty Exec for action '{action_id}'"}

    argv = strip_exec_field_codes(exec_line)
    if not argv:
        return {"ok": False, "error": f"No executable tokens for action '{action_id}'"}

    subprocess.Popen(
        argv,
        start_new_session=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return {"ok": True, "launched": action_id}


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        emit({"ok": False, "error": "Missing subcommand"})
        return 0

    subcmd = argv[1]
    try:
        if subcmd == "toplevel" and len(argv) >= 4:
            emit(cmd_toplevel(argv[2], argv[3]))
        elif subcmd == "submenu" and len(argv) >= 5:
            emit(cmd_submenu(argv[2], argv[3], argv[4]))
        elif subcmd == "trigger" and len(argv) >= 5:
            emit(cmd_trigger(argv[2], argv[3], argv[4]))
        elif subcmd == "desktop-actions" and len(argv) >= 3:
            emit(cmd_desktop_actions(argv[2]))
        elif subcmd == "launch-action" and len(argv) >= 4:
            emit(cmd_launch_action(argv[2], argv[3]))
        elif subcmd == "search" and len(argv) >= 5:
            lim = int(argv[5]) if len(argv) >= 6 else 12
            emit(cmd_search(argv[2], argv[3], argv[4], lim))
        elif subcmd == "find-settings" and len(argv) >= 4:
            emit(cmd_find_settings(argv[2], argv[3]))
        elif subcmd == "recent-items":
            lim = int(argv[2]) if len(argv) >= 3 else 10
            xbel = argv[3] if len(argv) >= 4 else None
            emit(cmd_recent_items(lim, xbel))
        elif subcmd == "open-path" and len(argv) >= 3:
            emit(cmd_open_path(argv[2]))
        elif subcmd == "bridge-endpoint":
            emit(cmd_bridge_endpoint(argv[2] if len(argv) >= 3 else "default"))
        elif subcmd == "hold-view":
            return cmd_hold_view(argv[2] if len(argv) >= 3 else "default")
        elif subcmd == "release-view":
            emit(cmd_release_view(argv[2] if len(argv) >= 3 else "default"))
        else:
            emit({"ok": False, "error": f"Invalid arguments for '{subcmd}'"})
    except Exception as exc:
        emit({"ok": False, "error": str(exc)})
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

