#!/usr/bin/env python3
"""User-space Trash, Downloads, and default launcher helper for com.macosglass.dock."""

import argparse
import json
import os
import shutil
import subprocess
import sys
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


def spawn_detached(cmd: list[str]) -> bool:
    try:
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return True
    except OSError:
        return False


def open_target(uri_or_path: str) -> bool:
    for tool, args in (
        ("kioclient", ["exec", uri_or_path]),
        ("kioclient6", ["exec", uri_or_path]),
        ("dolphin", [uri_or_path]),
        ("gio", ["open", uri_or_path]),
        ("xdg-open", [uri_or_path]),
    ):
        exe = shutil.which(tool)
        if exe and spawn_detached([exe, *args]):
            return True
    return False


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
        ok = open_target("trash:/")
        print(json.dumps({"ok": ok, "action": "open"}))
        return 0
    if args.open_folder:
        target = str(resolve_user_folder(args.open_folder))
        ok = open_target(target)
        print(json.dumps({"ok": ok, "action": "open-folder", "path": target}))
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

