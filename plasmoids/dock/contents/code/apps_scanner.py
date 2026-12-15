#!/usr/bin/env python3
"""User-space XDG .desktop application scanner & detached launcher for macOS Glass Dock."""

from __future__ import annotations

import json
import locale
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

CACHE_VERSION = 1
CATEGORIES = [
    "All",
    "Utilities",
    "Internet",
    "Productivity",
    "Development",
    "Media",
    "System",
]

FIELD_CODE_RE = re.compile(r"%[fFuUdDnNickvm]")


def get_lang_candidates() -> list[str]:
    lang = os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") or os.environ.get("LANG") or ""
    if not lang:
        try:
            loc, _ = locale.getlocale()
            lang = loc or ""
        except Exception:
            lang = ""
    lang = lang.split(".")[0].split("@")[0].strip()
    candidates: list[str] = []
    if lang and lang.lower() not in ("c", "posix"):
        candidates.append(lang)
        if "_" in lang:
            candidates.append(lang.split("_")[0])
    return candidates


def xdg_application_dirs() -> list[Path]:
    home = Path.home()
    data_home = Path(os.environ.get("XDG_DATA_HOME", home / ".local/share"))
    raw_dirs: list[Path] = [
        data_home / "applications",
        home / ".local/share/flatpak/exports/share/applications",
        Path("/var/lib/flatpak/exports/share/applications"),
        Path("/var/lib/snapd/desktop/applications"),
    ]
    data_dirs = os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share")
    for entry in data_dirs.split(":"):
        entry = entry.strip()
        if entry:
            raw_dirs.append(Path(entry) / "applications")

    unique_dirs: list[Path] = []
    seen: set[str] = set()
    for d in raw_dirs:
        key = os.path.normpath(str(d))
        if key not in seen:
            seen.add(key)
            unique_dirs.append(d)
    return unique_dirs


def collect_dir_mtimes(dirs: list[Path]) -> list[list[Any]]:
    stamps: list[list[Any]] = []
    for base in dirs:
        if not base.is_dir():
            continue
        try:
            stamps.append([str(base), base.stat().st_mtime_ns])
            for root_str, subdirs, _files in os.walk(base, followlinks=True):
                subdirs.sort()
                for sd in subdirs:
                    sub_path = Path(root_str) / sd
                    try:
                        stamps.append([str(sub_path), sub_path.stat().st_mtime_ns])
                    except OSError:
                        pass
        except OSError:
            continue
    return stamps


def parse_desktop_entry(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    in_entry = False
    try:
        with path.open("r", encoding="utf-8", errors="replace") as fh:
            for raw_line in fh:
                line = raw_line.strip()
                if not line or line.startswith("#"):
                    continue
                if line.startswith("[") and line.endswith("]"):
                    section = line[1:-1].strip()
                    if section == "Desktop Entry":
                        in_entry = True
                    elif in_entry:
                        break
                    else:
                        in_entry = False
                    continue
                if not in_entry or "=" not in line:
                    continue
                key, val = line.split("=", 1)
                key = key.strip()
                if key:
                    values[key] = val.strip()
    except OSError:
        return {}
    return values


def pick_localized(entry: dict[str, str], base_key: str, langs: list[str]) -> str:
    for lang in langs:
        loc_key = f"{base_key}[{lang}]"
        if loc_key in entry and entry[loc_key]:
            return entry[loc_key]
    return entry.get(base_key, "")


def is_bool_true(entry: dict[str, str], key: str) -> bool:
    return entry.get(key, "").strip().lower() == "true"


def try_exec_passes(entry: dict[str, str]) -> bool:
    try_exec = entry.get("TryExec", "").strip()
    if not try_exec:
        return True
    if os.path.isabs(try_exec):
        return os.path.isfile(try_exec) and os.access(try_exec, os.X_OK)
    return shutil.which(try_exec) is not None


def show_in_kde(entry: dict[str, str]) -> bool:
    only_raw = entry.get("OnlyShowIn", "").strip()
    if only_raw:
        tokens = {tok.strip().lower() for tok in only_raw.split(";") if tok.strip()}
        if "kde" not in tokens:
            return False
    not_raw = entry.get("NotShowIn", "").strip()
    if not_raw:
        tokens = {tok.strip().lower() for tok in not_raw.split(";") if tok.strip()}
        if "kde" in tokens:
            return False
    return True


def map_category(raw_cats: str) -> str:
    cats = {tok.strip() for tok in raw_cats.split(";") if tok.strip()}
    if cats & {
        "Development",
        "IDE",
        "RevisionControl",
        "Debugger",
        "Building",
        "WebDevelopment",
        "GUIDesigner",
        "Translation",
    }:
        return "Development"
    if cats & {
        "AudioVideo",
        "Audio",
        "Video",
        "Music",
        "Player",
        "Recorder",
        "Graphics",
        "Photography",
        "2DGraphics",
        "3DGraphics",
        "RasterGraphics",
        "VectorGraphics",
        "Game",
    }:
        return "Media"
    if cats & {
        "Network",
        "WebBrowser",
        "Email",
        "InstantMessaging",
        "Chat",
        "FileTransfer",
        "IRCClient",
        "News",
        "VideoConference",
    }:
        return "Internet"
    if cats & {
        "Office",
        "WordProcessor",
        "Spreadsheet",
        "Presentation",
        "Calendar",
        "ProjectManagement",
        "Finance",
        "Documentation",
        "Publishing",
        "Education",
        "Science",
    }:
        return "Productivity"
    if cats & {
        "System",
        "Settings",
        "PackageManager",
        "Monitor",
        "Security",
        "HardwareSettings",
        "DesktopSettings",
        "TerminalEmulator",
        "Filesystem",
    }:
        return "System"
    if cats & {
        "Utility",
        "Accessories",
        "Archiver",
        "Calculator",
        "TextEditor",
        "FileTools",
        "FileManager",
    }:
        return "Utilities"
    return "Utilities"


def scan_applications() -> list[dict[str, str]]:
    langs = get_lang_candidates()
    apps_by_id: dict[str, dict[str, str]] = {}

    for base_dir in xdg_application_dirs():
        if not base_dir.is_dir():
            continue
        for root_str, subdirs, files in os.walk(base_dir, followlinks=True):
            subdirs.sort()
            files.sort()
            root_path = Path(root_str)
            for fname in files:
                if not fname.endswith(".desktop"):
                    continue
                full_path = root_path / fname
                try:
                    rel = full_path.relative_to(base_dir)
                except ValueError:
                    continue
                desktop_id = rel.as_posix().replace("/", "-")
                if desktop_id in apps_by_id:
                    continue

                entry = parse_desktop_entry(full_path)
                if not entry:
                    continue
                if entry.get("Type", "").strip() != "Application":
                    apps_by_id[desktop_id] = {}  # mask overridden invalid entry
                    continue
                if is_bool_true(entry, "NoDisplay") or is_bool_true(entry, "Hidden"):
                    apps_by_id[desktop_id] = {}  # allow local override to hide system app
                    continue
                if not show_in_kde(entry) or not try_exec_passes(entry):
                    apps_by_id[desktop_id] = {}
                    continue

                name = pick_localized(entry, "Name", langs).strip()
                exec_cmd = entry.get("Exec", "").strip()
                if not name or not exec_cmd:
                    continue

                generic_name = pick_localized(entry, "GenericName", langs).strip()
                comment = pick_localized(entry, "Comment", langs).strip()
                keywords = pick_localized(entry, "Keywords", langs).replace(";", " ").strip()
                icon = entry.get("Icon", "").strip() or "application-x-executable"
                category = map_category(entry.get("Categories", ""))
                search_blob = " ".join(
                    part for part in (name, generic_name, comment, keywords, desktop_id, category) if part
                ).lower()

                apps_by_id[desktop_id] = {
                    "id": desktop_id,
                    "name": name,
                    "genericName": generic_name,
                    "comment": comment,
                    "icon": icon,
                    "category": category,
                    "desktopPath": str(full_path),
                    "launcherUrl": f"applications:{desktop_id}",
                    "exec": exec_cmd,
                    "searchText": search_blob,
                }

    results = [item for item in apps_by_id.values() if item]
    results.sort(key=lambda item: (item["name"].casefold(), item["id"].casefold()))
    return results


def cache_file_path() -> Path:
    cache_home = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
    return cache_home / "macos-plasma-suite" / "appgrid-cache.json"


def cmd_list(force_refresh: bool) -> dict[str, Any]:
    dirs = xdg_application_dirs()
    stamps = collect_dir_mtimes(dirs)
    lang_key = "|".join(get_lang_candidates()) or "default"
    cfile = cache_file_path()

    if not force_refresh and cfile.is_file():
        try:
            cached = json.loads(cfile.read_text(encoding="utf-8"))
            if (
                isinstance(cached, dict)
                and cached.get("version") == CACHE_VERSION
                and cached.get("lang") == lang_key
                and cached.get("stamps") == stamps
                and isinstance(cached.get("apps"), list)
            ):
                return {
                    "action": "list",
                    "cached": True,
                    "categories": CATEGORIES,
                    "apps": cached["apps"],
                }
        except Exception:
            pass

    apps = scan_applications()
    try:
        cfile.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "version": CACHE_VERSION,
            "lang": lang_key,
            "stamps": stamps,
            "apps": apps,
        }
        tmp_file = cfile.with_suffix(".tmp")
        tmp_file.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp_file, cfile)
    except OSError:
        pass

    return {
        "action": "list",
        "cached": False,
        "categories": CATEGORIES,
        "apps": apps,
    }


def resolve_desktop_file(target: str) -> tuple[str, Path | None]:
    raw = target.strip()
    if raw.startswith("applications:"):
        raw = raw[len("applications:"):]
    if raw.startswith("file://"):
        raw = raw[len("file://"):]

    p = Path(raw)
    if p.is_file():
        return p.name, p

    candidates = [raw] if raw.endswith(".desktop") else [f"{raw}.desktop", raw]
    for base in xdg_application_dirs():
        if not base.is_dir():
            continue
        for cand in candidates:
            direct = base / cand
            if direct.is_file():
                return cand, direct
            if "-" in cand:
                sub = base / cand.replace("-", "/")
                if sub.is_file():
                    return cand, sub
    return candidates[0], None


def clean_exec_tokens(exec_line: str) -> list[str]:
    sentinel = "__PCT_LIT__"
    escaped = exec_line.replace("%%", sentinel)
    cleaned = FIELD_CODE_RE.sub("", escaped).replace(sentinel, "%").strip()
    if not cleaned:
        return []
    try:
        return [tok for tok in shlex.split(cleaned) if tok]
    except ValueError:
        return cleaned.split()


def spawn_detached(argv: list[str]) -> bool:
    try:
        subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
        return True
    except OSError:
        return False


def cmd_launch(target: str) -> dict[str, Any]:
    desktop_id, desktop_path = resolve_desktop_file(target)

    kioclient = shutil.which("kioclient") or shutil.which("kioclient6") or shutil.which("kioclient5")
    if kioclient and desktop_path is not None:
        if spawn_detached([kioclient, "exec", str(desktop_path)]):
            return {"action": "launch", "ok": True, "id": desktop_id, "method": "kioclient"}

    gtk_launch = shutil.which("gtk-launch")
    if gtk_launch and desktop_id:
        if spawn_detached([gtk_launch, desktop_id]):
            return {"action": "launch", "ok": True, "id": desktop_id, "method": "gtk-launch"}

    if desktop_path is not None:
        entry = parse_desktop_entry(desktop_path)
        argv = clean_exec_tokens(entry.get("Exec", ""))
        if argv and spawn_detached(argv):
            return {"action": "launch", "ok": True, "id": desktop_id, "method": "exec"}

    return {"action": "launch", "ok": False, "id": desktop_id, "error": "Unable to launch target"}


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(json.dumps({"action": "error", "ok": False, "error": "Usage: apps_scanner.py <list|launch> ..."}))
        return 1

    subcmd = argv[1]
    if subcmd == "list":
        force_refresh = "--refresh" in argv[2:]
        print(json.dumps(cmd_list(force_refresh), ensure_ascii=False))
        return 0
    if subcmd == "launch":
        if len(argv) < 3 or not argv[2].strip():
            print(json.dumps({"action": "launch", "ok": False, "error": "Missing target desktop entry"}))
            return 1
        res = cmd_launch(argv[2])
        print(json.dumps(res, ensure_ascii=False))
        return 0 if res.get("ok") else 1

    print(json.dumps({"action": "error", "ok": False, "error": f"Unknown command: {subcmd}"}))
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
