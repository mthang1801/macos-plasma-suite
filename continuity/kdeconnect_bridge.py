"""Session D-Bus bridge for Android / KDE Connect integration into Dynamic Island.

Listens to `org.kde.kdeconnect` on the user's D-Bus session bus using `dbus-next`
(zero extra dependencies, 100% user-space) and feeds unified device status, battery,
notifications (with OTP extraction & remote dismiss/reply), incoming calls (mute),
and 2-way clipboard push into `ContinuityState`.
"""

from __future__ import annotations

import asyncio
import logging
import zlib
from typing import Any, Awaitable, Callable

try:
    from dbus_next import BusType, Message, MessageType, Variant
    from dbus_next.aio import MessageBus
except ImportError:  # pragma: no cover - optional in pure-unit environments
    BusType = None  # type: ignore[assignment]
    Message = None  # type: ignore[assignment]
    MessageType = None  # type: ignore[assignment]
    Variant = None  # type: ignore[assignment]
    MessageBus = None  # type: ignore[assignment]

LOG = logging.getLogger("continuity.kdeconnect")

KDECONNECT_BUS = "org.kde.kdeconnect"
DAEMON_PATH = "/modules/kdeconnect"
DAEMON_IFACE = "org.kde.kdeconnect.daemon"
DEVICE_IFACE = "org.kde.kdeconnect.device"
BATTERY_IFACE = "org.kde.kdeconnect.device.battery"
NOTIFS_IFACE = "org.kde.kdeconnect.device.notifications"
NOTIF_ITEM_IFACE = "org.kde.kdeconnect.device.notifications.notification"
CLIPBOARD_IFACE = "org.kde.kdeconnect.device.clipboard"
TELEPHONY_IFACE = "org.kde.kdeconnect.device.telephony"
FINDMYPHONE_IFACE = "org.kde.kdeconnect.device.findmyphone"
PROPS_IFACE = "org.freedesktop.DBus.Properties"

# Synthetic numeric UID base so KDE Connect notifications never collide with 32-bit ANCS UIDs.
KDECONNECT_UID_BASE = 0x1_0000_0000


def make_kdeconnect_uid(device_id: str, notif_id: str) -> int:
    """Compute a deterministic positive integer UID outside 32-bit ANCS range."""
    digest = zlib.crc32(f"{device_id}:{notif_id}".encode("utf-8")) & 0xFFFF_FFFF
    return KDECONNECT_UID_BASE + digest


def resolve_android_app_icon(app_name: str) -> str:
    """Map common Android app names to Freedesktop / Kirigami symbolic icons."""
    low = (app_name or "").strip().lower()
    if any(k in low for k in ("zalo", "messenger", "telegram", "whatsapp", "viber", "signal", "slack", "discord", "message", "tin nhắn", "sms")):
        return "dialog-messages-symbolic"
    if any(k in low for k in ("gmail", "mail", "outlook", "inbox")):
        return "mail-unread-symbolic"
    if any(k in low for k in ("phone", "điện thoại", "call", "cuộc gọi", "dialer")):
        return "call-start-symbolic"
    if any(k in low for k in ("calendar", "lịch")):
        return "office-calendar-symbolic"
    if any(k in low for k in ("spotify", "youtube", "music", "nhạc")):
        return "multimedia-player-symbolic"
    if any(k in low for k in ("bank", "vcb", "techcombank", "mb ", "acb", "tpbank", "momo", "zalopay", "vnpay", "otp", "auth")):
        return "dialog-password-symbolic"
    return "preferences-desktop-notification-symbolic"


def _unwrap(val: Any) -> Any:
    if Variant is not None and isinstance(val, Variant):
        return _unwrap(val.value)
    if isinstance(val, dict):
        return {k: _unwrap(v) for k, v in val.items()}
    if isinstance(val, list):
        return [_unwrap(v) for v in val]
    return val


class KdeConnectBridge:
    """Async session D-Bus client for Android / KDE Connect devices."""

    def __init__(
        self,
        *,
        enabled: bool = True,
        on_status: Callable[[dict[str, Any]], Awaitable[None]],
        on_notification: Callable[[dict[str, Any]], Awaitable[None]],
        on_notification_removed: Callable[[str, str, int], Awaitable[None]],
        on_call: Callable[[dict[str, Any] | None], Awaitable[None]],
    ) -> None:
        self.enabled = enabled
        self._on_status = on_status
        self._on_notification = on_notification
        self._on_notification_removed = on_notification_removed
        self._on_call = on_call

        self._bus: Any = None
        self._stopped = False
        self._available = False
        self._last_error = ""
        self._refresh_lock = asyncio.Lock()
        self._watch_task: asyncio.Task | None = None

        # device_id -> normalized device metadata
        self._devices: dict[str, dict[str, Any]] = {}
        # (device_id, notif_id) -> synthetic uid
        self._active_notifs: dict[tuple[str, str], int] = {}

    async def start(self) -> None:
        self._stopped = False
        if not self.enabled or MessageBus is None:
            await self._emit_status()
            return
        self._watch_task = asyncio.create_task(self._connect_and_watch(), name="kdeconnect-dbus-watch")

    async def stop(self) -> None:
        self._stopped = True
        if self._watch_task and not self._watch_task.done():
            self._watch_task.cancel()
            try:
                await self._watch_task
            except asyncio.CancelledError:
                pass
        if self._bus is not None:
            try:
                self._bus.disconnect()
            except Exception:
                pass
            self._bus = None

    async def _dbus_call(
        self,
        path: str,
        interface: str,
        member: str,
        signature: str = "",
        body: list[Any] | None = None,
        *,
        destination: str = KDECONNECT_BUS,
    ) -> list[Any] | None:
        if self._bus is None or Message is None:
            return None
        msg = Message(
            destination=destination,
            path=path,
            interface=interface,
            member=member,
            signature=signature,
            body=body or [],
        )
        reply = await self._bus.call(msg)
        if reply is None or reply.message_type == MessageType.ERROR:
            return None
        return [_unwrap(item) for item in (reply.body or [])]

    async def _get_all_props(self, path: str, interface: str) -> dict[str, Any]:
        res = await self._dbus_call(path, PROPS_IFACE, "GetAll", "s", [interface])
        if res and isinstance(res[0], dict):
            return res[0]
        return {}

    async def _connect_and_watch(self) -> None:
        try:
            self._bus = await MessageBus(bus_type=BusType.SESSION).connect()
            self._bus.add_message_handler(self._on_dbus_message)

            match_rules = [
                "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.kde.kdeconnect'",
                f"type='signal',interface='{DAEMON_IFACE}'",
                f"type='signal',interface='{DEVICE_IFACE}'",
                f"type='signal',interface='{BATTERY_IFACE}'",
                f"type='signal',interface='{NOTIFS_IFACE}'",
                f"type='signal',interface='{TELEPHONY_IFACE}'",
            ]
            for rule in match_rules:
                await self._dbus_call(
                    "/org/freedesktop/DBus",
                    "org.freedesktop.DBus",
                    "AddMatch",
                    "s",
                    [rule],
                    destination="org.freedesktop.DBus",
                )

            await self.refresh_devices()

            # Light reconciliation loop in case kdeconnectd restarts or misses a property signal
            while not self._stopped:
                await asyncio.sleep(20.0)
                if self._stopped:
                    break
                await self.refresh_devices()
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            self._available = False
            self._last_error = f"KDE Connect D-Bus unavailable: {exc}"
            LOG.debug("KDE Connect session bus watch error: %s", exc)
            await self._emit_status()

    def _on_dbus_message(self, msg: Any) -> None:
        try:
            if msg.message_type != MessageType.SIGNAL:
                return
            iface = msg.interface or ""
            member = msg.member or ""
            path = msg.path or ""
            args = [_unwrap(a) for a in (msg.body or [])]

            if iface == "org.freedesktop.DBus" and member == "NameOwnerChanged":
                if args and args[0] == KDECONNECT_BUS:
                    asyncio.create_task(self.refresh_devices())
                return

            if iface == DAEMON_IFACE and member in (
                "deviceAdded",
                "deviceRemoved",
                "deviceVisibilityChanged",
                "deviceListChanged",
            ):
                asyncio.create_task(self.refresh_devices())
                return

            if iface == DEVICE_IFACE and member in (
                "reachableChanged",
                "pairStateChanged",
                "pluginsChanged",
                "nameChanged",
            ):
                asyncio.create_task(self.refresh_devices())
                return

            dev_id = self._parse_device_id(path)
            if not dev_id:
                return

            if iface == BATTERY_IFACE and member == "refreshed" and len(args) >= 2:
                is_charging = bool(args[0])
                charge = int(args[1])
                dev = self._devices.get(dev_id)
                if dev is not None:
                    dev["charging"] = is_charging
                    dev["battery"] = max(-1, min(100, charge))
                    asyncio.create_task(self._emit_status())
                return

            if iface == NOTIFS_IFACE and args:
                public_id = str(args[0])
                if member in ("notificationPosted", "notificationUpdated"):
                    asyncio.create_task(self._fetch_and_emit_notification(dev_id, public_id, pre_existing=False))
                elif member == "notificationRemoved":
                    asyncio.create_task(self._handle_notification_removed(dev_id, public_id))
                return

            if iface == TELEPHONY_IFACE and member == "callReceived" and len(args) >= 3:
                event = str(args[0] or "").strip().lower()
                number = str(args[1] or "").strip()
                contact = str(args[2] or "").strip()
                asyncio.create_task(self._handle_telephony_event(dev_id, event, number, contact))
        except Exception as exc:
            LOG.debug("KDE Connect signal handler error: %s", exc)

    @staticmethod
    def _parse_device_id(path: str) -> str:
        prefix = "/modules/kdeconnect/devices/"
        if not path.startswith(prefix):
            return ""
        rest = path[len(prefix) :]
        return rest.split("/", 1)[0]

    async def refresh_devices(self) -> None:
        async with self._refresh_lock:
            await self._refresh_devices_locked()

    async def _refresh_devices_locked(self) -> None:
        res = await self._dbus_call(DAEMON_PATH, DAEMON_IFACE, "devices", "bb", [False, True])
        if res is None:
            # Daemon not running on session bus
            self._available = False
            self._devices.clear()
            await self._emit_status()
            return

        self._available = True
        self._last_error = ""
        paired_ids = [str(d) for d in (res[0] if res and isinstance(res[0], list) else [])]

        new_devices: dict[str, dict[str, Any]] = {}
        newly_reachable: list[str] = []

        for dev_id in paired_ids:
            dev_path = f"{DAEMON_PATH}/devices/{dev_id}"
            props = await self._get_all_props(dev_path, DEVICE_IFACE)
            if not props:
                continue
            name = str(props.get("name") or dev_id)
            dev_type = str(props.get("type") or "phone")
            reachable = bool(props.get("isReachable", False))
            paired = bool(props.get("isPaired", True))
            if not paired:
                continue

            prev = self._devices.get(dev_id)
            was_reachable = bool(prev and prev.get("connected"))
            battery = -1
            charging = False
            clipboard_auto = True
            has_clipboard = False
            has_notifications = False
            has_telephony = False
            has_findmyphone = False

            if reachable:
                loaded_res = await self._dbus_call(dev_path, DEVICE_IFACE, "loadedPlugins")
                loaded = set(loaded_res[0]) if (loaded_res and isinstance(loaded_res[0], list)) else set()
                has_clipboard = "kdeconnect_clipboard" in loaded
                has_notifications = "kdeconnect_notifications" in loaded
                has_telephony = "kdeconnect_telephony" in loaded
                has_findmyphone = "kdeconnect_findmyphone" in loaded

                if "kdeconnect_battery" in loaded:
                    bprops = await self._get_all_props(f"{dev_path}/battery", BATTERY_IFACE)
                    if "charge" in bprops:
                        try:
                            battery = max(-1, min(100, int(bprops["charge"])))
                        except (TypeError, ValueError):
                            battery = -1
                    charging = bool(bprops.get("isCharging", False))

                if has_clipboard:
                    cprops = await self._get_all_props(f"{dev_path}/clipboard", CLIPBOARD_IFACE)
                    clipboard_auto = not bool(cprops.get("isAutoShareDisabled", False))

                if not was_reachable and has_notifications:
                    newly_reachable.append(dev_id)

            new_devices[dev_id] = {
                "id": dev_id,
                "name": name,
                "type": dev_type,
                "connected": reachable,
                "battery": battery,
                "charging": charging,
                "clipboardAutoSync": clipboard_auto and has_clipboard,
                "hasClipboard": has_clipboard,
                "hasNotifications": has_notifications,
                "hasTelephony": has_telephony,
                "hasFindMyPhone": has_findmyphone,
            }

        # Clear notifications belonging to devices that disconnected
        removed_pairs = [
            pair for pair in list(self._active_notifs.keys())
            if pair[0] not in new_devices or not new_devices[pair[0]].get("connected")
        ]
        for dev_id, nid in removed_pairs:
            uid = self._active_notifs.pop((dev_id, nid), 0)
            if uid:
                await self._on_notification_removed(dev_id, nid, uid)

        self._devices = new_devices
        await self._emit_status()

        for dev_id in newly_reachable:
            await self._sync_active_notifications(dev_id)

    async def _sync_active_notifications(self, dev_id: str) -> None:
        notif_root = f"{DAEMON_PATH}/devices/{dev_id}/notifications"
        res = await self._dbus_call(notif_root, NOTIFS_IFACE, "activeNotifications")
        if not res or not isinstance(res[0], list):
            return
        for public_id in res[0][:10]:
            await self._fetch_and_emit_notification(dev_id, str(public_id), pre_existing=True)

    async def _fetch_and_emit_notification(self, dev_id: str, public_id: str, *, pre_existing: bool) -> None:
        dev = self._devices.get(dev_id)
        if not dev or not dev.get("connected"):
            return
        item_path = f"{DAEMON_PATH}/devices/{dev_id}/notifications/{public_id}"
        props = await self._get_all_props(item_path, NOTIF_ITEM_IFACE)
        if not props:
            return

        app_name = str(props.get("appName") or dev.get("name") or "Android")
        title = str(props.get("title") or "").strip()
        text = str(props.get("text") or "").strip()
        ticker = str(props.get("ticker") or "").strip()
        if not title and not text and ticker:
            if ":" in ticker:
                left, right = ticker.split(":", 1)
                title = left.strip()
                text = right.strip()
            else:
                text = ticker

        uid = make_kdeconnect_uid(dev_id, public_id)
        self._active_notifs[(dev_id, public_id)] = uid

        await self._on_notification(
            {
                "uid": uid,
                "source": "kdeconnect",
                "deviceId": dev_id,
                "deviceName": str(dev.get("name") or "Android"),
                "externalId": public_id,
                "appName": app_name,
                "icon": resolve_android_app_icon(app_name),
                "title": title or app_name,
                "message": text,
                "silent": bool(props.get("isSilent", False)),
                "dismissable": bool(props.get("dismissable", True)),
                "replyId": str(props.get("replyId") or ""),
                "preExisting": pre_existing,
            }
        )

    async def _handle_notification_removed(self, dev_id: str, public_id: str) -> None:
        uid = self._active_notifs.pop((dev_id, public_id), make_kdeconnect_uid(dev_id, public_id))
        await self._on_notification_removed(dev_id, public_id, uid)

    async def _handle_telephony_event(self, dev_id: str, event: str, number: str, contact: str) -> None:
        dev = self._devices.get(dev_id)
        dev_name = str(dev.get("name") or "Android") if dev else "Android"
        if event == "ringing":
            caller = contact or number or f"{dev_name} Caller"
            subtitle = f"{number} · {dev_name}" if (contact and number and contact != number) else f"{dev_name} Call"
            await self._on_call(
                {
                    "uid": make_kdeconnect_uid(dev_id, f"call:{number or caller}"),
                    "source": "kdeconnect",
                    "deviceId": dev_id,
                    "deviceName": dev_name,
                    "caller": caller,
                    "subtitle": subtitle,
                    "hasPositive": False,
                    "hasNegative": True,
                    "positiveLabel": "",
                    "negativeLabel": "Mute",
                }
            )
        elif event in ("talking", "missedcall", "missed_call", "ended", "cancel", ""):
            await self._on_call(None)

    def _primary_device(self) -> dict[str, Any] | None:
        connected = [d for d in self._devices.values() if d.get("connected")]
        if not connected:
            return None
        # Prefer phones over tablets/desktops
        for d in connected:
            if d.get("type") == "phone":
                return d
        return connected[0]

    def status_snapshot(self) -> dict[str, Any]:
        primary = self._primary_device()
        connected_list = [d for d in self._devices.values() if d.get("connected")]
        return {
            "available": self._available,
            "connected": primary is not None,
            "name": str(primary["name"]) if primary else "",
            "deviceId": str(primary["id"]) if primary else "",
            "battery": int(primary["battery"]) if primary else -1,
            "charging": bool(primary["charging"]) if primary else False,
            "clipboardAutoSync": bool(primary["clipboardAutoSync"]) if primary else False,
            "hasFindMyPhone": bool(primary["hasFindMyPhone"]) if primary else False,
            "connectedCount": len(connected_list),
            "pairedCount": len(self._devices),
            "devices": [
                {
                    "id": d["id"],
                    "name": d["name"],
                    "type": d["type"],
                    "connected": d["connected"],
                    "battery": d["battery"],
                    "charging": d["charging"],
                    "clipboardAutoSync": d["clipboardAutoSync"],
                    "hasFindMyPhone": d["hasFindMyPhone"],
                }
                for d in self._devices.values()
            ],
            "lastError": self._last_error,
        }

    async def _emit_status(self) -> None:
        await self._on_status(self.status_snapshot())

    # --- Remote Actions ---

    async def dismiss_notification(self, device_id: str, public_id: str) -> bool:
        if not device_id or not public_id:
            return False
        path = f"{DAEMON_PATH}/devices/{device_id}/notifications/{public_id}"
        res = await self._dbus_call(path, NOTIF_ITEM_IFACE, "dismiss")
        self._active_notifs.pop((device_id, public_id), None)
        return res is not None

    async def reply_notification(self, device_id: str, reply_id: str, message: str) -> bool:
        if not device_id or not reply_id or not message.strip():
            return False
        path = f"{DAEMON_PATH}/devices/{device_id}/notifications"
        res = await self._dbus_call(path, NOTIFS_IFACE, "sendReply", "ss", [reply_id, message.strip()])
        return res is not None

    async def mute_call(self, device_id: str = "") -> bool:
        target_id = device_id
        if not target_id:
            primary = self._primary_device()
            target_id = str(primary["id"]) if primary else ""
        if not target_id:
            return False
        path = f"{DAEMON_PATH}/devices/{target_id}/telephony"
        res = await self._dbus_call(path, TELEPHONY_IFACE, "sendMutePacket")
        return res is not None

    async def push_clipboard(self, text: str | None = None) -> int:
        """Push clipboard to all reachable KDE Connect devices with clipboard plugin loaded."""
        pushed = 0
        for dev_id, dev in list(self._devices.items()):
            if not dev.get("connected") or not dev.get("hasClipboard"):
                continue
            path = f"{DAEMON_PATH}/devices/{dev_id}/clipboard"
            # Try explicit content overload first if text provided, else standard sendClipboard()
            res = None
            if text:
                res = await self._dbus_call(path, CLIPBOARD_IFACE, "sendClipboard", "s", [text])
            if res is None:
                res = await self._dbus_call(path, CLIPBOARD_IFACE, "sendClipboard")
            if res is not None:
                pushed += 1
        return pushed

    async def ring_device(self, device_id: str = "") -> bool:
        target_id = device_id
        if not target_id:
            primary = self._primary_device()
            target_id = str(primary["id"]) if primary else ""
        if not target_id:
            return False
        path = f"{DAEMON_PATH}/devices/{target_id}/findmyphone"
        res = await self._dbus_call(path, FINDMYPHONE_IFACE, "ring")
        return res is not None
