#!/usr/bin/env python3
"""User-space DBusMenu and freedesktop .desktop action bridge for com.macosglass.topbar."""

from __future__ import annotations

import configparser
import ctypes
import json
import os
import pathlib
import re
import shlex
import signal
import subprocess
import sys
import time
import urllib.parse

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
}

FIELD_CODE_RE = re.compile(r"%[uUfFickdDnNvm]")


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


def cmd_toplevel(service: str, path: str) -> dict:
    bus = get_session_bus()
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


def cmd_submenu(service: str, path: str, parent_id_str: str) -> dict:
    parent_id = int(parent_id_str)
    bus = get_session_bus()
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
        cid, props, subchildren = child[0], child[1], child[2]
        if props.get("visible") is False:
            continue
        if props.get("type") == "separator":
            if normalized and normalized[-1]["type"] != "separator":
                normalized.append({"id": int(cid), "type": "separator"})
            continue

        label = clean_mnemonic(props.get("label", ""))
        if not label:
            continue
        toggle_type = str(props.get("toggle-type", "") or "")
        toggle_state = props.get("toggle-state", 0)
        icon_name = str(props.get("icon-name", "") or "")
        has_sub = (props.get("children-display") == "submenu") or (len(subchildren) > 0)

        normalized.append(
            {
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
        )

    while normalized and normalized[-1]["type"] == "separator":
        normalized.pop()

    return {
        "ok": True,
        "revision": int(revision),
        "parentId": parent_id,
        "items": normalized,
    }


def cmd_trigger(service: str, path: str, item_id_str: str) -> dict:
    item_id = int(item_id_str)
    bus = get_session_bus()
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


def _prune_stale_view_pids(view_dir: pathlib.Path) -> None:
    """Remove leftover hold-view PID files whose processes no longer exist."""
    for pid_file in view_dir.glob("*.pid"):
        try:
            pid = int(pid_file.read_text(encoding="utf-8").strip())
            cmdline_path = pathlib.Path(f"/proc/{pid}/cmdline")
            if cmdline_path.is_file():
                cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
                if "appmenu_bridge.py" in cmdline and "hold-view" in cmdline:
                    continue
            pid_file.unlink()
        except Exception:
            try:
                pid_file.unlink()
            except Exception:
                pass


def cmd_hold_view(token: str) -> int:
    """Keep org.kde.kappmenuview owned on the session bus until signaled or parent exits."""
    _set_pdeathsig_term()
    safe_token = _sanitize_token(token)
    view_dir = _runtime_view_dir()
    _prune_stale_view_pids(view_dir)
    pid_path = view_dir / f"{safe_token}.pid"
    pid_str = str(os.getpid())
    pid_path.write_text(pid_str, encoding="utf-8")

    loop = GLib.MainLoop()

    def request_quit(*_args) -> bool:
        if loop.is_running():
            loop.quit()
        return False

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
            Gio.bus_unown_name(owner_id)
        except Exception:
            pass
        try:
            if pid_path.is_file() and pid_path.read_text(encoding="utf-8").strip() == pid_str:
                pid_path.unlink()
        except Exception:
            pass
    return 0


def cmd_release_view(token: str) -> dict:
    """Terminate the matching hold-view helper process recorded under token."""
    safe_token = _sanitize_token(token)
    pid_path = _runtime_view_dir() / f"{safe_token}.pid"
    if not pid_path.is_file():
        return {"ok": True, "released": False}

    released = False
    try:
        raw_pid = pid_path.read_text(encoding="utf-8").strip()
        pid = int(raw_pid)
        cmdline_path = pathlib.Path(f"/proc/{pid}/cmdline")
        if cmdline_path.is_file():
            cmdline = cmdline_path.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
            if "appmenu_bridge.py" in cmdline and safe_token in cmdline:
                os.kill(pid, signal.SIGTERM)
                released = True
    except ProcessLookupError:
        released = False
    except Exception:
        released = False
    finally:
        try:
            pid_path.unlink()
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

