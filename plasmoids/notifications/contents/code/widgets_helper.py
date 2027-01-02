#!/usr/bin/env python3
"""Lightweight user-space data helper for macOS Notification & Widgets Center."""

from __future__ import annotations

import datetime
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from typing import Any
from zoneinfo import ZoneInfo

CACHE_TTL_SECONDS = 1200  # 20 minutes

WEATHER_ICON_MAP = {
    "113": "weather-clear",
    "116": "weather-few-clouds",
    "119": "weather-clouds",
    "122": "weather-clouds",
    "143": "weather-mist",
    "176": "weather-showers-scattered",
    "179": "weather-snow",
    "182": "weather-snow",
    "185": "weather-showers-scattered",
    "200": "weather-storm",
    "227": "weather-snow",
    "230": "weather-snow",
    "248": "weather-mist",
    "260": "weather-mist",
    "263": "weather-showers-scattered",
    "266": "weather-showers-scattered",
    "281": "weather-showers-scattered",
    "284": "weather-showers-scattered",
    "293": "weather-showers-scattered",
    "296": "weather-showers-scattered",
    "299": "weather-showers",
    "302": "weather-showers",
    "305": "weather-showers",
    "308": "weather-showers",
    "311": "weather-showers-scattered",
    "314": "weather-showers",
    "317": "weather-snow",
    "320": "weather-snow",
    "323": "weather-snow",
    "326": "weather-snow",
    "329": "weather-snow",
    "332": "weather-snow",
    "335": "weather-snow",
    "338": "weather-snow",
    "350": "weather-snow",
    "353": "weather-showers-scattered",
    "356": "weather-showers",
    "359": "weather-showers",
    "362": "weather-snow",
    "365": "weather-snow",
    "368": "weather-snow",
    "371": "weather-snow",
    "374": "weather-snow",
    "377": "weather-snow",
    "386": "weather-storm",
    "389": "weather-storm",
    "392": "weather-storm",
    "395": "weather-storm",
}


def c_to_f(val_c: int | float) -> int:
    return int(round((float(val_c) * 9.0 / 5.0) + 32.0))


def is_sandbox() -> bool:
    val = os.environ.get("MACOS_GLASS_SANDBOX", "").strip().lower()
    return val in ("1", "true", "yes")


def weather_cache_path() -> str:
    cache_home = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.path.join(cache_home, "macos-plasma-suite", "weather-cache.json")


def load_cache(cache_file: str) -> dict[str, Any]:
    try:
        with open(cache_file, "r", encoding="utf-8") as fh:
            data = json.load(fh)
            return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_cache(cache_file: str, data: dict[str, Any]) -> None:
    try:
        parent = os.path.dirname(cache_file)
        os.makedirs(parent, exist_ok=True)
        tmp_path = f"{cache_file}.tmp.{os.getpid()}"
        with open(tmp_path, "w", encoding="utf-8") as fh:
            json.dump(data, fh, separators=(",", ":"))
        os.replace(tmp_path, cache_file)
    except Exception:
        pass


def fetch_weather(location: str, unit: str, force: bool) -> dict[str, Any]:
    norm_unit = "F" if str(unit).strip().upper() == "F" else "C"
    clean_loc = str(location or "").strip()

    if is_sandbox():
        base_temp = 29
        feels_c = 32
        high_c = 33
        low_c = 25
        return {
            "ok": True,
            "sandbox": True,
            "location": clean_loc if clean_loc else "Ho Chi Minh City",
            "temp": c_to_f(base_temp) if norm_unit == "F" else base_temp,
            "feelsLike": c_to_f(feels_c) if norm_unit == "F" else feels_c,
            "high": c_to_f(high_c) if norm_unit == "F" else high_c,
            "low": c_to_f(low_c) if norm_unit == "F" else low_c,
            "humidity": 68,
            "condition": "Partly Cloudy",
            "icon": "weather-few-clouds",
            "unit": norm_unit,
        }

    cache_key = f"{clean_loc.lower()}|{norm_unit}"
    cache_file = weather_cache_path()
    cache_data = load_cache(cache_file)
    cached_entry = cache_data.get(cache_key)
    now = time.time()

    if (not force) and isinstance(cached_entry, dict):
        ts = float(cached_entry.get("_ts", 0))
        payload = cached_entry.get("payload")
        if isinstance(payload, dict) and (now - ts) < CACHE_TTL_SECONDS:
            out = dict(payload)
            out["cached"] = True
            return out

    encoded_loc = urllib.parse.quote(clean_loc)
    url = f"https://wttr.in/{encoded_loc}?format=j1"
    try:
        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": "macos-plasma-suite/1.0",
                "Accept": "application/json",
            },
        )
        with urllib.request.urlopen(req, timeout=3.5) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
        doc = json.loads(raw)
        cur_list = doc.get("current_condition") or []
        cur = cur_list[0] if cur_list else {}
        day_list = doc.get("weather") or []
        day = day_list[0] if day_list else {}
        area_list = doc.get("nearest_area") or []
        area = area_list[0] if area_list else {}

        area_names = area.get("areaName") or []
        area_city = str(area_names[0].get("value", "")).strip() if area_names else ""
        resolved_location = clean_loc or area_city or "Local Weather"

        desc_list = cur.get("weatherDesc") or []
        condition = str(desc_list[0].get("value", "Fair")).strip() if desc_list else "Fair"
        wcode = str(cur.get("weatherCode", "116")).strip()
        icon = WEATHER_ICON_MAP.get(wcode, "weather-few-clouds")

        if norm_unit == "F":
            temp = int(round(float(cur.get("temp_F", 72))))
            feels = int(round(float(cur.get("FeelsLikeF", temp))))
            high = int(round(float(day.get("maxtempF", temp + 4))))
            low = int(round(float(day.get("mintempF", temp - 4))))
        else:
            temp = int(round(float(cur.get("temp_C", 24))))
            feels = int(round(float(cur.get("FeelsLikeC", temp))))
            high = int(round(float(day.get("maxtempC", temp + 3))))
            low = int(round(float(day.get("mintempC", temp - 3))))

        humidity = max(0, min(100, int(round(float(cur.get("humidity", 60))))))

        payload = {
            "ok": True,
            "location": resolved_location,
            "temp": temp,
            "feelsLike": feels,
            "high": high,
            "low": low,
            "humidity": humidity,
            "condition": condition,
            "icon": icon,
            "unit": norm_unit,
        }
        cache_data[cache_key] = {"_ts": now, "payload": payload}
        save_cache(cache_file, cache_data)
        return payload
    except Exception:
        if isinstance(cached_entry, dict) and isinstance(cached_entry.get("payload"), dict):
            stale = dict(cached_entry["payload"])
            stale["stale"] = True
            return stale
        return {
            "ok": False,
            "offline": True,
            "location": clean_loc if clean_loc else "Local Weather",
            "condition": "Offline",
            "icon": "weather-none-available",
            "unit": norm_unit,
        }


def run_qdbus(qdbus_bin: str, *args: str) -> str | None:
    try:
        proc = subprocess.run(
            [qdbus_bin, *args],
            capture_output=True,
            text=True,
            timeout=1.5,
            check=False,
        )
        if proc.returncode != 0:
            return None
        return proc.stdout.strip()
    except Exception:
        return None


def fetch_kdeconnect() -> dict[str, Any]:
    if is_sandbox():
        return {"ok": True, "sandbox": True, "devices": []}

    qdbus_bin = shutil.which("qdbus-qt6") or shutil.which("qdbus6") or shutil.which("qdbus")
    if not qdbus_bin:
        return {"ok": True, "devices": []}

    raw_ids = run_qdbus(
        qdbus_bin,
        "org.kde.kdeconnect",
        "/modules/kdeconnect",
        "org.kde.kdeconnect.daemon.devices",
        "true",
        "true",
    )
    if not raw_ids:
        return {"ok": True, "devices": []}

    devices: list[dict[str, Any]] = []
    for line in raw_ids.splitlines():
        dev_id = line.strip()
        if not dev_id or len(devices) >= 6:
            continue
        base_path = f"/modules/kdeconnect/devices/{dev_id}"
        name = run_qdbus(qdbus_bin, "org.kde.kdeconnect", base_path, "org.kde.kdeconnect.device.name")
        if not name:
            continue
        dev_type = run_qdbus(qdbus_bin, "org.kde.kdeconnect", base_path, "org.kde.kdeconnect.device.type") or "phone"
        charge_str = run_qdbus(
            qdbus_bin,
            "org.kde.kdeconnect",
            f"{base_path}/battery",
            "org.kde.kdeconnect.device.battery.charge",
        )
        charging_str = run_qdbus(
            qdbus_bin,
            "org.kde.kdeconnect",
            f"{base_path}/battery",
            "org.kde.kdeconnect.device.battery.isCharging",
        )
        battery = -1
        if charge_str is not None:
            try:
                parsed_bat = int(round(float(charge_str)))
                if 0 <= parsed_bat <= 100:
                    battery = parsed_bat
            except Exception:
                battery = -1
        charging = str(charging_str or "").strip().lower() == "true"
        devices.append(
            {
                "id": dev_id,
                "name": name,
                "type": dev_type,
                "battery": battery,
                "charging": charging,
            }
        )

    return {"ok": True, "devices": devices}


def compute_tz_offsets(zones_arg: str) -> dict[str, Any]:
    raw = str(zones_arg or "").strip()
    offsets: dict[str, int] = {}
    utc_now = datetime.datetime.now(datetime.timezone.utc)
    for token in raw.split(","):
        item = token.strip()
        if not item:
            continue
        zone_id = item.split("=", 1)[1].strip() if "=" in item else item
        if not zone_id or zone_id in offsets:
            continue
        try:
            local_dt = utc_now.astimezone(ZoneInfo(zone_id))
            delta = local_dt.utcoffset()
            if delta is not None:
                offsets[zone_id] = int(round(delta.total_seconds() / 60.0))
        except Exception:
            continue
    return {"ok": True, "offsets": offsets}


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(json.dumps({"ok": False, "error": "Missing subcommand: weather | kdeconnect | tzoffsets"}))
        return 0

    cmd = argv[1].strip().lower()
    if cmd == "weather":
        force = "--force" in argv[2:]
        pos = [a for a in argv[2:] if a != "--force"]
        location = pos[0] if len(pos) >= 1 else ""
        unit = pos[1] if len(pos) >= 2 else "C"
        print(json.dumps(fetch_weather(location, unit, force), separators=(",", ":")))
        return 0

    if cmd == "kdeconnect":
        print(json.dumps(fetch_kdeconnect(), separators=(",", ":")))
        return 0

    if cmd == "tzoffsets":
        zones_arg = argv[2] if len(argv) >= 3 else ""
        print(json.dumps(compute_tz_offsets(zones_arg), separators=(",", ":")))
        return 0

    print(json.dumps({"ok": False, "error": f"Unknown subcommand: {cmd}"}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
