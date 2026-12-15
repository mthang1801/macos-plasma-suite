#!/usr/bin/env python3
"""Read xesam:url and cleaned hostname from the matching MPRIS2 media player on D-Bus."""

import json
import re
import subprocess
import sys
from urllib.parse import urlparse

MPRIS_PREFIX = "org.mpris.MediaPlayer2."
MPRIS_PATH = "/org/mpris/MediaPlayer2"
SUBPROCESS_TIMEOUT = 1.5


def _empty_result():
    return {"url": "", "host": ""}


def _parse_int(raw):
    try:
        val = int(str(raw or "").strip())
        return val if val > 0 else 0
    except Exception:
        return 0


def _run_busctl(args):
    try:
        proc = subprocess.run(
            ["busctl", "--user"] + args,
            capture_output=True,
            text=True,
            timeout=SUBPROCESS_TIMEOUT,
            check=False,
        )
        if proc.returncode != 0:
            return ""
        return proc.stdout
    except Exception:
        return ""


def _get_property_json(service, iface, prop):
    raw = _run_busctl(["--json=short", "get-property", service, MPRIS_PATH, iface, prop])
    if not raw.strip():
        return None
    try:
        payload = json.loads(raw)
        return payload.get("data") if isinstance(payload, dict) else None
    except Exception:
        return None


def _list_active_mpris_services():
    out = _run_busctl(["--list", "--no-legend"])
    services = []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        name = parts[0].strip()
        if not name.startswith(MPRIS_PREFIX):
            continue
        if parts[1] == "-" or "(activatable)" in line:
            continue
        services.append((name, _parse_int(parts[1])))
    return services


def _extract_str_meta(metadata, key):
    if not isinstance(metadata, dict):
        return ""
    entry = metadata.get(key)
    if isinstance(entry, dict):
        val = entry.get("data", "")
        return val.strip() if isinstance(val, str) else ""
    if isinstance(entry, str):
        return entry.strip()
    return ""


def _resolve_target_url(desktop_entry, identity, instance_pid, kde_pid, track_title):
    services = _list_active_mpris_services()
    if not services:
        return _empty_result()

    target_de = desktop_entry.strip().lower()
    target_id = identity.strip().lower()
    target_title = track_title.strip().lower()

    best_url = ""
    best_score = -1

    need_identity_probe = len(services) > 1
    for svc_name, svc_pid in services:
        metadata = _get_property_json(svc_name, "org.mpris.MediaPlayer2.Player", "Metadata")
        if not isinstance(metadata, dict):
            continue

        url = _extract_str_meta(metadata, "xesam:url")
        if len(services) == 1:
            best_url = url
            break

        title = _extract_str_meta(metadata, "xesam:title").lower()
        score = 0
        if svc_pid > 0 and svc_pid in (kde_pid, instance_pid):
            score += 120
        if target_title and title and title == target_title:
            score += 60

        if need_identity_probe and (target_de or target_id):
            if target_de:
                de_val = _get_property_json(svc_name, "org.mpris.MediaPlayer2", "DesktopEntry")
                if isinstance(de_val, str) and de_val.strip().lower() == target_de:
                    score += 70
            if target_id:
                id_val = _get_property_json(svc_name, "org.mpris.MediaPlayer2", "Identity")
                if isinstance(id_val, str) and id_val.strip().lower() == target_id:
                    score += 50

        if score > best_score:
            best_score = score
            best_url = url

    if not best_url or not re.match(r"^https?://", best_url, re.IGNORECASE):
        return _empty_result()

    parsed = urlparse(best_url)
    raw_host = parsed.hostname or parsed.netloc.split("@")[-1].split(":")[0]
    host = re.sub(r"^www\.", "", raw_host.strip(), flags=re.IGNORECASE)
    return {"url": best_url, "host": host}


def main():
    args = sys.argv[1:]
    desktop_entry = args[0] if len(args) > 0 else ""
    identity = args[1] if len(args) > 1 else ""
    instance_pid = _parse_int(args[2] if len(args) > 2 else "")
    kde_pid = _parse_int(args[3] if len(args) > 3 else "")
    track_title = args[4] if len(args) > 4 else ""

    try:
        result = _resolve_target_url(desktop_entry, identity, instance_pid, kde_pid, track_title)
    except Exception:
        result = _empty_result()

    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()

