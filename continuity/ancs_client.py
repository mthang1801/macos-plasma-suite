"""BlueZ D-Bus GATT client & LE Advertisement for Apple ANCS (zero iOS app required)."""

from __future__ import annotations

import asyncio
import logging
import shutil
from typing import Awaitable, Callable

from dbus_next import BusType, Message, MessageType, Variant
from dbus_next.aio import MessageBus
from dbus_next.service import PropertyAccess, ServiceInterface, dbus_property, method

from .ancs_protocol import (
    ACTION_NEGATIVE,
    ACTION_POSITIVE,
    ANCS_CONTROL_POINT_UUID,
    ANCS_DATA_SOURCE_UUID,
    ANCS_NOTIFICATION_SOURCE_UUID,
    ANCS_SERVICE_UUID,
    AncsDataAssembler,
    AncsEvent,
    BATTERY_LEVEL_UUID,
    ParsedAncsAttributes,
    build_get_attributes_command,
    build_perform_action_command,
    expected_attribute_ids,
    parse_notification_source,
)

LOG = logging.getLogger("continuity.ancs")

ADV_OBJ_PATH = "/org/macosglass/continuity/advertisement0"


class AncsAdvertisement(ServiceInterface):
    """BLE Peripheral Advertisement soliciting the Apple ANCS primary service.

    Legacy BLE advertising packets are limited to 31 bytes:
      Flags (3B) + 128-bit SolicitUUID (18B) = 21B, leaving at most 10B (2B header + 8B name)
      so LocalName is capped to 8 UTF-8 bytes to guarantee legacy 31-byte advertising compatibility with iOS.
    """

    MAX_LEGACY_NAME_BYTES = 8

    def __init__(self, local_name: str, on_released: Callable[[], None] | None = None) -> None:
        super().__init__("org.bluez.LEAdvertisement1")
        raw_name = (local_name or "KDE").strip() or "KDE"
        encoded = raw_name.encode("utf-8")[: self.MAX_LEGACY_NAME_BYTES]
        self._local_name = encoded.decode("utf-8", errors="ignore").strip() or "KDE"
        self._on_released = on_released
        self._tx_power = 0

    @dbus_property(PropertyAccess.READ, name="Type")
    def adv_type(self) -> "s":  # type: ignore[name-defined]
        return "peripheral"

    @dbus_property(PropertyAccess.READ, name="SolicitUUIDs")
    def solicit_uuids(self) -> "as":  # type: ignore[name-defined]
        return [ANCS_SERVICE_UUID]

    @dbus_property(PropertyAccess.READ, name="LocalName")
    def local_name(self) -> "s":  # type: ignore[name-defined]
        return self._local_name

    @dbus_property(PropertyAccess.READ, name="Discoverable")
    def discoverable(self) -> "b":  # type: ignore[name-defined]
        # Keep LE General Discoverable flag set even when Classic Adapter1.Discoverable is False.
        return True

    @dbus_property(PropertyAccess.READ, name="Includes")
    def includes(self) -> "as":  # type: ignore[name-defined]
        # Omit "tx-power" from Includes so the legacy 31-byte BLE adv packet never overflows.
        return []

    @method()
    def Release(self) -> "":  # type: ignore[name-defined]
        LOG.info("BLE ANCS advertisement released by BlueZ")
        if self._on_released:
            self._on_released()


class AncsAdvertisementWithTxPower(AncsAdvertisement):
    """Variant exposing READWRITE TxPower for BlueZ 5.8x controllers with CanSetTxPower."""

    @dbus_property(PropertyAccess.READWRITE, name="TxPower")
    def tx_power(self) -> "n":  # type: ignore[name-defined]
        return self._tx_power

    @tx_power.setter
    def tx_power(self, val: "n") -> None:  # type: ignore[name-defined]
        self._tx_power = int(val)


class AncsClient:
    """Watches BlueZ for paired iOS devices exposing ANCS and streams notifications."""

    def __init__(
        self,
        *,
        device_name: str,
        enable_ble: bool = True,
        forward_desktop: bool = True,
        on_status: Callable[[dict], Awaitable[None]] | None = None,
        on_notification: Callable[[AncsEvent, ParsedAncsAttributes], Awaitable[None]] | None = None,
        on_removed: Callable[[int], Awaitable[None]] | None = None,
    ) -> None:
        self.device_name = device_name
        self.enable_ble = enable_ble
        self.forward_desktop = forward_desktop
        self._on_status = on_status
        self._on_notification = on_notification
        self._on_removed = on_removed

        self._bus: MessageBus | None = None
        self._adapter_path: str | None = None
        self._adapter_alias: str = ""
        self._adapter_can_set_tx_power: bool = False
        self._adv: AncsAdvertisement | None = None
        self._advertising = False
        self._want_advertising = bool(enable_ble)
        self._adv_lock = asyncio.Lock()
        self._last_error = ""

        self._device_path: str | None = None
        self._device_name = ""
        self._device_addr = ""
        self._battery_pct = -1

        self._notif_char_path: str | None = None
        self._ctrl_char_path: str | None = None
        self._data_char_path: str | None = None
        self._bat_char_path: str | None = None
        self._ancs_ready = False

        self._devices: dict[str, dict] = {}
        self._services: dict[str, dict] = {}
        self._chars: dict[str, dict] = {}

        self._queue: asyncio.Queue[AncsEvent] = asyncio.Queue()
        self._assembler = AncsDataAssembler()
        self._attr_lock = asyncio.Lock()
        self._attr_future: asyncio.Future[ParsedAncsAttributes] | None = None
        self._worker_task: asyncio.Task | None = None
        self._watch_task: asyncio.Task | None = None
        self._keepalive_task: asyncio.Task | None = None
        self._retry_task: asyncio.Task | None = None
        self._rescan_lock = asyncio.Lock()
        self._stopped = False
        self._notify_send = shutil.which("notify-send")

    async def start(self) -> None:
        self._stopped = False
        if not self.enable_ble:
            await self._emit_status()
            return

        self._worker_task = asyncio.create_task(self._attr_worker(), name="ancs-attr-worker")
        self._watch_task = asyncio.create_task(self._connect_and_watch(), name="ancs-bluez-watch")
        self._keepalive_task = asyncio.create_task(self._keepalive_loop(), name="ancs-ble-keepalive")

    async def stop(self) -> None:
        self._stopped = True
        self._want_advertising = False
        await self.set_advertising(False, user_requested=False)
        for task in (self._retry_task, self._keepalive_task, self._watch_task, self._worker_task):
            if task and not task.done():
                task.cancel()
                try:
                    await task
                except asyncio.CancelledError:
                    pass
        if self._bus:
            self._bus.disconnect()
            self._bus = None

    def _on_adv_released(self) -> None:
        self._advertising = False
        if not self._stopped and self._want_advertising and not self._ancs_ready:
            self._schedule_rescan(1.5, ensure_adv=True)

    def _schedule_rescan(self, delay: float = 1.5, *, ensure_adv: bool = False) -> None:
        if self._stopped:
            return
        if self._retry_task and not self._retry_task.done():
            return

        async def _runner() -> None:
            try:
                await asyncio.sleep(delay)
                if self._stopped:
                    return
                if ensure_adv and self._want_advertising and not self._ancs_ready:
                    await self.set_advertising(True, user_requested=False)
                await self._rescan_ancs_device()
            except asyncio.CancelledError:
                pass
            except Exception as exc:
                LOG.debug("Scheduled ANCS rescan error: %s", exc)

        self._retry_task = asyncio.create_task(_runner(), name="ancs-delayed-rescan")

    async def _get_active_adv_instances(self) -> int:
        if not self._bus or not self._adapter_path:
            return -1
        try:
            reply = await self._bus.call(
                Message(
                    destination="org.bluez",
                    path=self._adapter_path,
                    interface="org.freedesktop.DBus.Properties",
                    member="Get",
                    signature="ss",
                    body=["org.bluez.LEAdvertisingManager1", "ActiveInstances"],
                )
            )
            if reply and reply.message_type != MessageType.ERROR and reply.body:
                val = reply.body[0]
                return int(val.value if isinstance(val, Variant) else val)
        except Exception:
            pass
        return -1

    async def _keepalive_loop(self) -> None:
        """Ensure BLE ANCS advertising auto-restores after BlueZ releases it or iPhone disconnects."""
        while not self._stopped:
            await asyncio.sleep(10.0)
            if self._stopped or not self._bus or not self._adapter_path:
                continue
            try:
                if self._want_advertising and not self._ancs_ready:
                    active = await self._get_active_adv_instances()
                    if active == 0:
                        self._advertising = False
                        await self.set_advertising(True, user_requested=False)
                if not self._ancs_ready:
                    async with self._rescan_lock:
                        await self._init_bluez_objects()
                        await self._rescan_ancs_device_locked()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                LOG.debug("BLE keepalive check error: %s", exc)

    async def set_advertising(self, enabled: bool, *, user_requested: bool = True) -> bool:
        if user_requested:
            self._want_advertising = bool(enabled)
        if not self.enable_ble or not self._bus or not self._adapter_path:
            self._advertising = False
            await self._emit_status()
            return False

        async with self._adv_lock:
            if enabled:
                active = await self._get_active_adv_instances()
                if self._advertising and active > 0:
                    return True
                try:
                    if self._adv is None:
                        adv_name = self.device_name or self._adapter_alias or "KDE"
                        adv_cls = AncsAdvertisementWithTxPower if self._adapter_can_set_tx_power else AncsAdvertisement
                        self._adv = adv_cls(adv_name, on_released=self._on_adv_released)
                        self._bus.export(ADV_OBJ_PATH, self._adv)
                    intro = await self._bus.introspect("org.bluez", self._adapter_path)
                    proxy = self._bus.get_proxy_object("org.bluez", self._adapter_path, intro)
                    adv_mgr = proxy.get_interface("org.bluez.LEAdvertisingManager1")
                    try:
                        await adv_mgr.call_register_advertisement(ADV_OBJ_PATH, {})
                    except Exception as reg_exc:
                        if "already exists" not in str(reg_exc).lower():
                            raise
                    self._advertising = True
                    if not self._ancs_ready and "advertise" in self._last_error.lower():
                        self._last_error = ""
                    LOG.info("Registered BLE ANCS advertisement on %s", self._adapter_path)
                except Exception as exc:
                    self._advertising = False
                    self._last_error = f"BLE advertise unavailable: {exc}"
                    LOG.warning("Could not register BLE ANCS advertisement: %s", exc)
                await self._emit_status()
                return self._advertising

            if not enabled:
                try:
                    intro = await self._bus.introspect("org.bluez", self._adapter_path)
                    proxy = self._bus.get_proxy_object("org.bluez", self._adapter_path, intro)
                    adv_mgr = proxy.get_interface("org.bluez.LEAdvertisingManager1")
                    await adv_mgr.call_unregister_advertisement(ADV_OBJ_PATH)
                except Exception:
                    pass
                self._advertising = False
                await self._emit_status()
            return self._advertising

    async def perform_action(self, uid: int, positive: bool) -> bool:
        if not self._bus or not self._ctrl_char_path or not self._ancs_ready:
            return False
        cmd = build_perform_action_command(uid, ACTION_POSITIVE if positive else ACTION_NEGATIVE)
        async with self._attr_lock:
            return await self._write_control_point(cmd)

    async def _emit_status(self) -> None:
        if self._on_status:
            await self._on_status(
                {
                    "connected": bool(self._device_path and self._ancs_ready),
                    "name": self._device_name,
                    "address": self._device_addr,
                    "battery": self._battery_pct,
                    "ancsReady": self._ancs_ready,
                    "bleAdvertising": self._advertising,
                    "lastError": self._last_error,
                }
            )

    async def _connect_and_watch(self) -> None:
        while not self._stopped:
            try:
                self._bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
                await self._init_bluez_objects()
                self._bus.add_message_handler(self._on_dbus_message)
                # Subscribe to ObjectManager + PropertiesChanged signals from org.bluez
                dbus_intro = await self._bus.introspect("org.freedesktop.DBus", "/org/freedesktop/DBus")
                dbus_proxy = self._bus.get_proxy_object("org.freedesktop.DBus", "/org/freedesktop/DBus", dbus_intro)
                dbus_iface = dbus_proxy.get_interface("org.freedesktop.DBus")
                await dbus_iface.call_add_match(
                    "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager'"
                )
                await dbus_iface.call_add_match(
                    "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'"
                )

                await self.set_advertising(self._want_advertising, user_requested=False)
                await self._rescan_ancs_device()
                await self._bus.wait_for_disconnect()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                self._last_error = str(exc)
                LOG.warning("BlueZ watch error: %s", exc)
                await self._emit_status()
            await asyncio.sleep(5.0)

    async def _init_bluez_objects(self) -> None:
        assert self._bus is not None
        intro = await self._bus.introspect("org.bluez", "/")
        proxy = self._bus.get_proxy_object("org.bluez", "/", intro)
        obj_mgr = proxy.get_interface("org.freedesktop.DBus.ObjectManager")
        managed = await obj_mgr.call_get_managed_objects()

        self._adapter_path = None
        self._adapter_alias = ""
        self._adapter_can_set_tx_power = False
        self._devices.clear()
        self._services.clear()
        self._chars.clear()

        for path, ifaces in managed.items():
            self._ingest_interfaces(path, ifaces)

    def _ingest_interfaces(self, path: str, ifaces: dict) -> None:
        if "org.bluez.Adapter1" in ifaces:
            props = self._unwrap_props(ifaces["org.bluez.Adapter1"])
            if self._adapter_path is None or props.get("Powered"):
                self._adapter_path = path
                alias = str(props.get("Alias") or props.get("Name") or "").strip()
                if alias:
                    self._adapter_alias = alias
        if "org.bluez.LEAdvertisingManager1" in ifaces and (self._adapter_path is None or path == self._adapter_path):
            adv_props = self._unwrap_props(ifaces["org.bluez.LEAdvertisingManager1"])
            feats = adv_props.get("SupportedFeatures") or []
            self._adapter_can_set_tx_power = "CanSetTxPower" in feats
        if "org.bluez.Device1" in ifaces:
            self._devices[path] = self._unwrap_props(ifaces["org.bluez.Device1"])
        if "org.bluez.GattService1" in ifaces:
            self._services[path] = self._unwrap_props(ifaces["org.bluez.GattService1"])
        if "org.bluez.GattCharacteristic1" in ifaces:
            self._chars[path] = self._unwrap_props(ifaces["org.bluez.GattCharacteristic1"])

    @staticmethod
    def _unwrap_props(props: dict) -> dict:
        out = {}
        for k, v in props.items():
            out[k] = v.value if isinstance(v, Variant) else v
        return out

    def _on_dbus_message(self, msg) -> None:
        try:
            iface = msg.interface
            member = msg.member
            path = msg.path or ""
            args = msg.body or []
            if iface == "org.freedesktop.DBus.ObjectManager":
                if member == "InterfacesAdded" and len(args) >= 2:
                    obj_path, ifaces = args[0], args[1]
                    self._ingest_interfaces(obj_path, ifaces)
                    asyncio.create_task(self._rescan_ancs_device())
                elif member == "InterfacesRemoved" and len(args) >= 2:
                    obj_path, removed_ifaces = args[0], args[1]
                    for rem in removed_ifaces:
                        if rem == "org.bluez.Device1":
                            self._devices.pop(obj_path, None)
                        elif rem == "org.bluez.GattService1":
                            self._services.pop(obj_path, None)
                        elif rem == "org.bluez.GattCharacteristic1":
                            self._chars.pop(obj_path, None)
                    if obj_path == self._device_path or obj_path in (
                        self._notif_char_path,
                        self._ctrl_char_path,
                        self._data_char_path,
                    ):
                        asyncio.create_task(self._rescan_ancs_device())
            elif iface == "org.freedesktop.DBus.Properties" and member == "PropertiesChanged" and len(args) >= 2:
                changed_iface = args[0]
                changed = self._unwrap_props(args[1])
                if changed_iface == "org.bluez.Device1" and path in self._devices:
                    self._devices[path].update(changed)
                    if "Connected" in changed or "ServicesResolved" in changed or "Alias" in changed:
                        asyncio.create_task(self._rescan_ancs_device())
                elif changed_iface == "org.bluez.GattCharacteristic1":
                    if path in self._chars:
                        self._chars[path].update(changed)
                    if "Notifying" in changed and changed.get("Notifying") is False:
                        if path in (self._notif_char_path, self._data_char_path):
                            self._ancs_ready = False
                            self._schedule_rescan(1.0, ensure_adv=True)
                    val = changed.get("Value")
                    if val is not None:
                        raw = bytes(val)
                        if path == self._notif_char_path:
                            self._handle_notification_source(raw)
                        elif path == self._data_char_path:
                            self._handle_data_source(raw)
                        elif path == self._bat_char_path and raw:
                            self._battery_pct = max(0, min(100, raw[0]))
                            asyncio.create_task(self._emit_status())
        except Exception as exc:
            LOG.debug("DBus signal handler error: %s", exc)

    async def _rescan_ancs_device(self) -> None:
        async with self._rescan_lock:
            await self._rescan_ancs_device_locked()

    async def _rescan_ancs_device_locked(self) -> None:
        best_dev: str | None = None
        best_notif: str | None = None
        best_ctrl: str | None = None
        best_data: str | None = None
        best_bat: str | None = None

        # Prefer paired/bonded devices with resolved services over transient unresolved BLE RPAs
        ordered_devs = sorted(
            self._devices.items(),
            key=lambda kv: (bool(kv[1].get("Paired")), bool(kv[1].get("ServicesResolved"))),
            reverse=True,
        )

        for dev_path, dev_props in ordered_devs:
            if not dev_props.get("Connected"):
                continue
            ancs_svc_paths = [
                sp
                for sp, sprops in self._services.items()
                if sp.startswith(dev_path + "/")
                and str(sprops.get("UUID", "")).lower() == ANCS_SERVICE_UUID
            ]
            if not ancs_svc_paths:
                continue

            notif = ctrl = data = bat = None
            for cp, cprops in self._chars.items():
                if not cp.startswith(dev_path + "/"):
                    continue
                cuuid = str(cprops.get("UUID", "")).lower()
                if cuuid == ANCS_NOTIFICATION_SOURCE_UUID:
                    notif = cp
                elif cuuid == ANCS_CONTROL_POINT_UUID:
                    ctrl = cp
                elif cuuid == ANCS_DATA_SOURCE_UUID:
                    data = cp
                elif cuuid == BATTERY_LEVEL_UUID:
                    bat = cp

            if notif and ctrl and data:
                best_dev = dev_path
                best_notif, best_ctrl, best_data, best_bat = notif, ctrl, data, bat
                break

        if best_dev is None:
            had_device = self._device_path is not None or self._ancs_ready
            if had_device:
                self._device_path = None
                self._device_name = ""
                self._device_addr = ""
                self._battery_pct = -1
                self._notif_char_path = None
                self._ctrl_char_path = None
                self._data_char_path = None
                self._bat_char_path = None
                self._ancs_ready = False
                await self._emit_status()
            if self._want_advertising:
                active = await self._get_active_adv_instances()
                if active == 0:
                    self._advertising = False
                    await self.set_advertising(True, user_requested=False)
            return

        changed = (best_dev != self._device_path) or not self._ancs_ready
        self._device_path = best_dev
        dev_props = self._devices.get(best_dev, {})
        self._device_name = str(dev_props.get("Alias") or dev_props.get("Name") or "iPhone")
        self._device_addr = str(dev_props.get("Address") or "")
        self._notif_char_path = best_notif
        self._ctrl_char_path = best_ctrl
        self._data_char_path = best_data
        self._bat_char_path = best_bat

        if changed:
            ok_data = await self._start_notify(best_data)
            ok_notif = await self._start_notify(best_notif)
            self._ancs_ready = ok_data and ok_notif
            if self._ancs_ready:
                self._last_error = ""
            if best_bat:
                await self._read_battery(best_bat)
                await self._start_notify(best_bat)
            LOG.info("ANCS attached to %s (%s): ready=%s", self._device_name, self._device_addr, self._ancs_ready)
            if not self._ancs_ready:
                self._schedule_rescan(2.0, ensure_adv=False)
        await self._emit_status()

    async def _is_char_notifying(self, char_path: str) -> bool:
        if not self._bus or not char_path:
            return False
        try:
            reply = await self._bus.call(
                Message(
                    destination="org.bluez",
                    path=char_path,
                    interface="org.freedesktop.DBus.Properties",
                    member="Get",
                    signature="ss",
                    body=["org.bluez.GattCharacteristic1", "Notifying"],
                )
            )
            if reply and reply.message_type != MessageType.ERROR and reply.body:
                val = reply.body[0]
                return bool(val.value if isinstance(val, Variant) else val)
        except Exception:
            pass
        return False

    @staticmethod
    def _is_in_progress_error(exc: Exception) -> bool:
        low = str(exc).lower()
        return "in progress" in low or "inprogress" in low

    @staticmethod
    def _is_already_notifying_error(exc: Exception) -> bool:
        return "already notifying" in str(exc).lower()

    async def _start_notify(self, char_path: str | None) -> bool:
        if not self._bus or not char_path:
            return False
        if await self._is_char_notifying(char_path):
            return True

        for attempt in range(3):
            try:
                intro = await self._bus.introspect("org.bluez", char_path)
                proxy = self._bus.get_proxy_object("org.bluez", char_path, intro)
                char_iface = proxy.get_interface("org.bluez.GattCharacteristic1")
                await char_iface.call_start_notify()
                return True
            except Exception as exc:
                if self._is_already_notifying_error(exc) or await self._is_char_notifying(char_path):
                    return True
                if self._is_in_progress_error(exc) and attempt < 2:
                    await asyncio.sleep(0.75 * (attempt + 1))
                    if await self._is_char_notifying(char_path):
                        return True
                    continue
                self._last_error = f"ANCS StartNotify failed: {exc}"
                LOG.warning("StartNotify failed on %s: %s", char_path, exc)
                return False
        return await self._is_char_notifying(char_path)

    async def _read_battery(self, char_path: str) -> None:
        if not self._bus:
            return
        try:
            intro = await self._bus.introspect("org.bluez", char_path)
            proxy = self._bus.get_proxy_object("org.bluez", char_path, intro)
            char_iface = proxy.get_interface("org.bluez.GattCharacteristic1")
            raw = await char_iface.call_read_value({})
            if raw:
                self._battery_pct = max(0, min(100, bytes(raw)[0]))
        except Exception:
            pass

    async def _write_control_point(self, payload: bytes) -> bool:
        if not self._bus or not self._ctrl_char_path:
            return False
        try:
            intro = await self._bus.introspect("org.bluez", self._ctrl_char_path)
            proxy = self._bus.get_proxy_object("org.bluez", self._ctrl_char_path, intro)
            char_iface = proxy.get_interface("org.bluez.GattCharacteristic1")
            await char_iface.call_write_value(bytes(payload), {"type": Variant("s", "request")})
            return True
        except Exception as exc:
            self._last_error = f"ANCS WriteValue error: {exc}"
            LOG.warning("ControlPoint WriteValue failed: %s", exc)
            return False

    def _handle_notification_source(self, raw: bytes) -> None:
        try:
            ev = parse_notification_source(raw)
        except ValueError as exc:
            LOG.debug("Ignoring malformed NotificationSource: %s", exc)
            return
        self._queue.put_nowait(ev)

    def _handle_data_source(self, raw: bytes) -> None:
        parsed = self._assembler.feed(raw)
        if parsed and self._attr_future and not self._attr_future.done():
            self._attr_future.set_result(parsed)

    async def _attr_worker(self) -> None:
        while not self._stopped:
            ev = await self._queue.get()
            try:
                if ev.is_removed:
                    if self._on_removed:
                        await self._on_removed(ev.uid)
                    continue

                async with self._attr_lock:
                    loop = asyncio.get_running_loop()
                    self._assembler.begin_request(ev.uid, expected_attribute_ids(ev.event_flags))
                    self._attr_future = loop.create_future()
                    cmd = build_get_attributes_command(ev.uid, ev.event_flags)
                    sent = await self._write_control_point(cmd)
                    if not sent:
                        self._assembler.reset()
                        continue
                    try:
                        attrs = await asyncio.wait_for(self._attr_future, timeout=4.0)
                    except asyncio.TimeoutError:
                        LOG.debug("Timed out waiting for ANCS attributes uid=%s", ev.uid)
                        self._assembler.reset()
                        continue
                    finally:
                        self._attr_future = None

                if self._on_notification:
                    await self._on_notification(ev, attrs)
                if self.forward_desktop and not ev.is_pre_existing:
                    await self._forward_desktop_notification(ev, attrs)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                LOG.warning("ANCS worker error: %s", exc)

    async def _forward_desktop_notification(self, ev: AncsEvent, attrs: ParsedAncsAttributes) -> None:
        if not self._notify_send:
            return
        from .ancs_protocol import resolve_ios_app

        app_name, icon = resolve_ios_app(attrs.app_identifier, ev.category_id)
        summary = f"{app_name}: {attrs.title}" if attrs.title else app_name
        body = attrs.message or attrs.subtitle or ""
        try:
            proc = await asyncio.create_subprocess_exec(
                self._notify_send,
                "-a",
                f"iPhone · {app_name}",
                "-i",
                icon,
                summary,
                body,
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            await asyncio.wait_for(proc.wait(), timeout=2.0)
        except Exception:
            pass

