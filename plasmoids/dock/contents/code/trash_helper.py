#!/usr/bin/env python3
"""User-space Trash, Downloads, and default launcher helper for com.macosglass.dock."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

DEFAULT_DESKTOP_CANDIDATES = [
    "org.kde.dolphin.desktop",
    "org.mozilla.firefox.desktop",
    "org.kde.konsole.desktop",
    "org.kde.spectacle.desktop",
    "org.kde.kcalc.desktop",
    "systemsettings.desktop",
]


def get_trash_files_dir() -> Path:
    xdg_data = os.environ.get("XDG_DATA_HOME", "").strip()
    base = Path(xdg_data) if xdg_data else (Path.home() / ".local" / "share")
    return base / "Trash" / "files"


def get_trash_status() -> dict:
    trash_dir = get_trash_files_dir()
    count = 0
    if trash_dir.is_dir():
        try:
            with os.scandir(trash_dir) as entries:
                for _ in entries:
                    count += 1
        except OSError:
            count = 0
    return {
        "ok": True,
        "action": "status",
        "count": count,
        "empty": count == 0,
    }


def spawn_detached_pid(cmd: list[str]) -> int | None:
    try:
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return proc.pid
    except OSError:
        return None


def spawn_detached(cmd: list[str]) -> bool:
    return spawn_detached_pid(cmd) is not None


def normalize_file_manager_url(uri_or_path: str) -> str:
    if uri_or_path.startswith("trash:") or "://" in uri_or_path:
        return uri_or_path
    return Path(uri_or_path).expanduser().absolute().as_uri()


def get_default_file_manager_desktop() -> str:
    xdg_mime = shutil.which("xdg-mime")
    if not xdg_mime:
        return ""
    try:
        out = subprocess.check_output(
            [xdg_mime, "query", "default", "inode/directory"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=2,
        )
        return out.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def dolphin_prefers_tabs() -> bool:
    xdg_config = os.environ.get("XDG_CONFIG_HOME", "").strip()
    cfg_path = (Path(xdg_config) if xdg_config else (Path.home() / ".config")) / "dolphinrc"
    try:
        lines = cfg_path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return True

    in_general = False
    for raw_line in lines:
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if line.startswith("[") and line.endswith("]"):
            section_name = line[1:-1].strip().split("[", 1)[0].strip()
            in_general = section_name == "General"
            continue
        if not in_general or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key_name = key.strip().split("[", 1)[0].strip()
        if key_name == "OpenExternallyCalledFolderInNewTab":
            return val.strip().lower() not in ("false", "0", "no")
    return True


def _list_dolphin_dbus_windows(bus) -> list[tuple[str, int, str]]:
    try:
        import dbus
    except ImportError:
        return []

    windows: list[tuple[str, int, str]] = []
    try:
        names = [str(n) for n in bus.list_names()]
    except Exception:
        return windows

    for svc in names:
        if not svc.startswith("org.kde.dolphin-"):
            continue
        suffix = svc[len("org.kde.dolphin-") :]
        if not suffix.isdigit():
            continue
        pid = int(suffix)
        paths: list[str] = []
        try:
            obj = bus.get_object(svc, "/dolphin")
            intro = dbus.Interface(obj, "org.freedesktop.DBus.Introspectable")
            xml_text = str(intro.Introspect(timeout=2) or "")
            root = ET.fromstring(xml_text)
            for child in root:
                if child.tag == "node":
                    node_name = child.attrib.get("name", "")
                    if node_name.startswith("Dolphin_"):
                        paths.append(f"/dolphin/{node_name}")
        except Exception:
            paths = []

        if not paths:
            fallback_path = "/dolphin/Dolphin_1"
            try:
                obj = bus.get_object(svc, fallback_path)
                dbus.Interface(obj, "org.freedesktop.DBus.Peer").Ping(timeout=2)
                paths = [fallback_path]
            except Exception:
                paths = []

        for obj_path in paths:
            windows.append((svc, pid, obj_path))

    return windows


def try_open_in_existing_dolphin(uri_or_path: str) -> dict | None:
    try:
        import dbus
    except ImportError:
        return None

    try:
        bus = dbus.SessionBus()
    except Exception:
        return None

    windows = _list_dolphin_dbus_windows(bus)
    if not windows:
        return None

    url = normalize_file_manager_url(uri_or_path)
    candidates: list[tuple[tuple[int, int, int], str, int, str, object, object]] = []

    for svc, pid, obj_path in windows:
        try:
            win_obj = bus.get_object(svc, obj_path)
            mw = dbus.Interface(win_obj, "org.kde.dolphin.MainWindow")
            props = dbus.Interface(win_obj, "org.freedesktop.DBus.Properties")
            is_open = bool(mw.isUrlOpen(url, timeout=2))
            if not is_open and uri_or_path != url:
                is_open = bool(mw.isUrlOpen(uri_or_path, timeout=2))
        except Exception:
            continue

        try:
            is_active = bool(mw.isActiveWindow(timeout=2))
        except Exception:
            is_active = False
        try:
            minimized = bool(props.Get("org.qtproject.Qt.QWidget", "minimized", timeout=2))
        except Exception:
            minimized = False

        rank = (1 if is_open else 0, 1 if is_active else 0, 0 if minimized else 1)
        candidates.append((rank, svc, pid, obj_path, mw, props))

    if not candidates:
        return None

    candidates.sort(key=lambda item: item[0], reverse=True)
    for _, _svc, pid, _obj_path, mw, props in candidates:
        try:
            mw.openDirectories(dbus.Array([url], signature="s"), False, timeout=3)
        except Exception:
            continue
        window_title = ""
        try:
            window_title = str(props.Get("org.qtproject.Qt.QWidget", "windowTitle", timeout=2) or "")
        except Exception:
            window_title = ""
        return {
            "ok": True,
            "appId": "org.kde.dolphin",
            "pid": pid,
            "windowTitle": window_title,
            "openedInExisting": True,
        }

    return None


def open_target(uri_or_path: str) -> dict:
    default_desktop = get_default_file_manager_desktop()
    app_id = default_desktop[:-8] if default_desktop.endswith(".desktop") else default_desktop
    is_dolphin_default = default_desktop in ("", "org.kde.dolphin.desktop")

    if is_dolphin_default and dolphin_prefers_tabs():
        existing = try_open_in_existing_dolphin(uri_or_path)
        if existing:
            return existing

    if is_dolphin_default and not dolphin_prefers_tabs():
        dolphin_exe = shutil.which("dolphin")
        if dolphin_exe:
            pid = spawn_detached_pid(
                [dolphin_exe, "--new-window", normalize_file_manager_url(uri_or_path)]
            )
            if pid is not None:
                return {
                    "ok": True,
                    "appId": "org.kde.dolphin",
                    "pid": pid,
                    "windowTitle": "",
                    "openedInExisting": False,
                }

    for tool, args in (
        ("kioclient", ["exec", uri_or_path]),
        ("kioclient6", ["exec", uri_or_path]),
        ("dolphin", [uri_or_path]),
        ("gio", ["open", uri_or_path]),
        ("xdg-open", [uri_or_path]),
    ):
        exe = shutil.which(tool)
        if exe:
            pid = spawn_detached_pid([exe, *args])
            if pid is not None:
                return {
                    "ok": True,
                    "appId": app_id or ("org.kde.dolphin" if tool == "dolphin" else ""),
                    "pid": pid if tool == "dolphin" else 0,
                    "windowTitle": "",
                    "openedInExisting": False,
                }

    return {
        "ok": False,
        "appId": app_id,
        "pid": 0,
        "windowTitle": "",
        "openedInExisting": False,
    }


def empty_trash() -> dict:
    ran = False
    for tool, args in (
        ("kioclient", ["emptytrash"]),
        ("kioclient6", ["emptytrash"]),
        ("gio", ["trash", "--empty"]),
    ):
        exe = shutil.which(tool)
        if exe:
            try:
                res = subprocess.run(
                    [exe, *args],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=8,
                    check=False,
                )
                if res.returncode == 0:
                    ran = True
                    break
            except (OSError, subprocess.SubprocessError):
                continue

    status = get_trash_status()
    status["action"] = "empty"
    status["ok"] = ran or status["empty"]
    return status


def resolve_user_folder(kind: str) -> Path:
    if kind == "home":
        return Path.home()

    xdg_key = "DOWNLOAD" if kind == "downloads" else "DOCUMENTS"
    fallback_name = "Downloads" if kind == "downloads" else "Documents"
    xdg_user_dir = shutil.which("xdg-user-dir")
    if xdg_user_dir:
        try:
            out = subprocess.check_output(
                [xdg_user_dir, xdg_key],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=2,
            ).strip()
            if out:
                cand = Path(out)
                if cand.exists():
                    return cand
        except (OSError, subprocess.SubprocessError):
            pass

    fallback = Path.home() / fallback_name
    return fallback if fallback.exists() else Path.home()


def detect_default_launchers() -> list[str]:
    search_dirs: list[Path] = []
    xdg_data = os.environ.get("XDG_DATA_HOME", "").strip()
    if xdg_data:
        search_dirs.append(Path(xdg_data) / "applications")
    search_dirs.append(Path.home() / ".local" / "share" / "applications")
    search_dirs.extend([
        Path("/usr/local/share/applications"),
        Path("/usr/share/applications"),
        Path("/var/lib/flatpak/exports/share/applications"),
    ])

    found: list[str] = []
    for desktop_id in DEFAULT_DESKTOP_CANDIDATES:
        if any((d / desktop_id).is_file() for d in search_dirs):
            found.append(f"applications:{desktop_id}")
    return found


def main() -> int:
    parser = argparse.ArgumentParser(description="Dock utility helper")
    parser.add_argument(
        "mode",
        nargs="?",
        default="status",
        choices=["status"],
        help="Default status action",
    )
    parser.add_argument("--open", action="store_true", help="Open trash:/")
    parser.add_argument("--empty", action="store_true", help="Empty trash")
    parser.add_argument(
        "--open-folder",
        choices=["downloads", "home", "documents"],
        help="Open standard user folder",
    )
    parser.add_argument(
        "--default-launchers",
        action="store_true",
        help="Detect installed default pinned launchers",
    )
    args = parser.parse_args()

    if args.empty:
        print(json.dumps(empty_trash()))
        return 0
    if args.open:
        result = open_target("trash:/")
        result["action"] = "open"
        print(json.dumps(result))
        return 0
    if args.open_folder:
        target = str(resolve_user_folder(args.open_folder))
        result = open_target(target)
        result["action"] = "open-folder"
        result["path"] = target
        print(json.dumps(result))
        return 0
    if args.default_launchers:
        print(json.dumps({
            "ok": True,
            "action": "default-launchers",
            "launchers": detect_default_launchers(),
        }))
        return 0

    print(json.dumps(get_trash_status()))
    return 0


if __name__ == "__main__":
    sys.exit(main())

