#!/usr/bin/env python3
"""Main asyncio entrypoint for KDE Plasma <-> iPhone Continuity user-space daemon."""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
from pathlib import Path
import secrets
import shutil
import signal
import socket
import sys

# Support launching directly (`python3 continuity/daemon.py`) as well as `-m continuity.daemon`
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from continuity.ancs_client import AncsClient  # noqa: E402
from continuity.clipboard_sync import ClipboardSync  # noqa: E402
from continuity.http_bridge import ContinuityState, HttpBridge  # noqa: E402
from continuity.kdeconnect_bridge import KdeConnectBridge  # noqa: E402
from continuity.qr_svg import render_terminal_utf8  # noqa: E402
from continuity.shown_messages import ShownMessages  # noqa: E402

LOG = logging.getLogger("continuity.daemon")

DEFAULT_CONFIG_PATH = Path(
    os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")
) / "macos-plasma-suite" / "continuity.json"


def detect_lan_ip() -> str:
    """Resolve primary private LAN or Tailscale IP without sending network packets."""
    candidates: list[str] = []
    for target in ("10.255.255.255", "192.168.255.255", "100.100.100.100", "1.1.1.1"):
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect((target, 80))
            ip = sock.getsockname()[0]
            if ip and not ip.startswith("127."):
                candidates.append(ip)
        except OSError:
            pass
        finally:
            sock.close()
    for ip in candidates:
        if ip.startswith(("192.168.", "10.", "172.")):
            return ip
    if candidates:
        return candidates[0]
    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    return "127.0.0.1"


def load_or_create_config(
    path: Path,
    *,
    local_port: int | None = None,
    lan_port: int | None = None,
) -> dict:
    path.parent.mkdir(parents=True, exist_ok=True)
    cfg: dict = {}
    if path.exists():
        try:
            cfg = json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            cfg = {}

    if not cfg.get("token"):
        cfg["token"] = secrets.token_urlsafe(32)
    if not cfg.get("pairCode"):
        cfg["pairCode"] = f"{secrets.randbelow(900000) + 100000}"
    if not cfg.get("deviceName"):
        cfg["deviceName"] = socket.gethostname() or "KDE Desktop"
    cfg["localPort"] = int(local_port or cfg.get("localPort") or 18765)
    cfg["lanPort"] = int(lan_port or cfg.get("lanPort") or 8765)
    if "forwardDesktopNotifications" not in cfg:
        cfg["forwardDesktopNotifications"] = True

    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    os.chmod(path, 0o600)
    return cfg


def build_setup_url(cfg: dict, lan_ip: str) -> str:
    return f"http://{lan_ip}:{cfg['lanPort']}/setup?code={cfg['pairCode']}"


async def run_daemon(args: argparse.Namespace) -> None:
    cfg_path = Path(args.config).expanduser()
    cfg = load_or_create_config(
        cfg_path,
        local_port=args.local_port,
        lan_port=args.lan_port,
    )

    lan_ip = detect_lan_ip()
    clip = ClipboardSync(mock_mode=args.mock)
    state = ContinuityState(clipboard_sync=clip)
    host_alias = str(cfg["deviceName"])
    local_host = socket.gethostname()
    state.setup.update(
        {
            "lanIp": lan_ip,
            "mdnsUrl": f"http://{local_host}.local:{cfg['lanPort']}",
            "pairCode": cfg["pairCode"],
            "token": cfg["token"],
            "deviceName": host_alias,
            "lanPort": cfg["lanPort"],
            "localPort": cfg["localPort"],
        }
    )

    state_home = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    shown_path = state_home / "macos-plasma-suite" / "continuity-shown.json"
    ancs = AncsClient(
        device_name=host_alias,
        enable_ble=(not args.mock and not args.no_ble),
        forward_desktop=(bool(cfg.get("forwardDesktopNotifications", True)) and not args.mock),
        on_status=state.update_iphone_status,
        on_notification=state.handle_ancs_event,
        on_removed=state.remove_uid,
        shown=ShownMessages(None if args.mock else shown_path),
    )

    kdeconnect = KdeConnectBridge(
        enabled=(not args.mock and not args.no_kdeconnect),
        on_status=state.update_kdeconnect_status,
        on_notification=state.record_kdeconnect_notification,
        on_notification_removed=state.remove_kdeconnect_notification,
        on_call=state.set_kdeconnect_call,
    )

    async def _rotate_credentials(rotate_token: bool) -> None:
        cfg["pairCode"] = f"{secrets.randbelow(900000) + 100000}"
        if rotate_token:
            cfg["token"] = secrets.token_urlsafe(32)
        tmp = cfg_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.chmod(tmp, 0o600)
        os.replace(tmp, cfg_path)
        state.setup["pairCode"] = cfg["pairCode"]
        state.setup["token"] = cfg["token"]

    bridge = HttpBridge(
        state=state,
        local_port=cfg["localPort"],
        lan_port=cfg["lanPort"],
        mock_mode=args.mock,
        perform_ancs_action=ancs.perform_action,
        toggle_ble_adv=ancs.set_advertising,
        rotate_credentials=_rotate_credentials,
        dismiss_kdeconnect_notification=kdeconnect.dismiss_notification,
        reply_kdeconnect_notification=kdeconnect.reply_notification,
        mute_kdeconnect_call=kdeconnect.mute_call,
        push_kdeconnect_clipboard=kdeconnect.push_clipboard,
        ring_kdeconnect_device=kdeconnect.ring_device,
    )

    await bridge.start()
    await ancs.start()
    await kdeconnect.start()

    avahi_proc: asyncio.subprocess.Process | None = None
    avahi_bin = shutil.which("avahi-publish")
    if avahi_bin and not args.mock and not args.no_mdns:
        try:
            avahi_proc = await asyncio.create_subprocess_exec(
                avahi_bin,
                "-s",
                f"Continuity-{host_alias}",
                "_macoscontinuity._tcp",
                str(bridge.lan_port),
                f"host={host_alias}",
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
        except Exception as exc:
            LOG.debug("avahi-publish skipped: %s", exc)

    LOG.info(
        "Continuity daemon ready (local=127.0.0.1:%d, lan=%s:%d, mock=%s)",
        bridge.local_port,
        lan_ip,
        bridge.lan_port,
        args.mock,
    )

    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    await stop_event.wait()
    LOG.info("Shutting down Continuity daemon...")

    if avahi_proc and avahi_proc.returncode is None:
        avahi_proc.terminate()
        try:
            await asyncio.wait_for(avahi_proc.wait(), timeout=1.5)
        except Exception:
            avahi_proc.kill()
    await kdeconnect.stop()
    await ancs.stop()
    await bridge.stop()


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="KDE Plasma <-> Phone Continuity daemon (iPhone ANCS + Android KDE Connect)")
    p.add_argument("--local-port", type=int, default=None, help="Loopback bridge port (default: 18765)")
    p.add_argument("--lan-port", type=int, default=None, help="LAN/Tailscale Shortcuts API port (default: 8765)")
    p.add_argument("--config", type=str, default=str(DEFAULT_CONFIG_PATH), help="Config JSON path")
    p.add_argument("--mock", action="store_true", help="Enable sandbox/mock endpoints and disable live BlueZ/KDE Connect/host clipboard")
    p.add_argument("--no-ble", action="store_true", help="Disable BlueZ BLE ANCS client")
    p.add_argument("--no-kdeconnect", action="store_true", help="Disable Android / KDE Connect D-Bus bridge")
    p.add_argument("--no-mdns", action="store_true", help="Disable avahi-publish mDNS announcement")
    p.add_argument("--print-qr", action="store_true", help="Print pairing QR & URL to stdout and exit")
    p.add_argument("--verbose", action="store_true", help="Enable debug logging")
    return p.parse_args()


def main() -> None:
    args = parse_args()
    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )
    if args.print_qr:
        cfg = load_or_create_config(
            Path(args.config).expanduser(),
            local_port=args.local_port,
            lan_port=args.lan_port,
        )
        lan_ip = detect_lan_ip()
        url = build_setup_url(cfg, lan_ip)
        print(f"Setup URL : {url}")
        print(f"LAN API   : http://{lan_ip}:{cfg['lanPort']}/api/v1/clipboard")
        print(f"Pair Code : {cfg['pairCode']}")
        print(f"Token     : {cfg['token']}")
        print()
        print(render_terminal_utf8(url))
        return

    try:
        asyncio.run(run_daemon(args))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()

