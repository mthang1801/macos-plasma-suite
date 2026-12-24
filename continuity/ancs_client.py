"""BlueZ D-Bus GATT client & LE Advertisement for Apple ANCS (zero iOS app required)."""

from __future__ import annotations

import asyncio
from dataclasses import replace
from html import escape
import logging
import shutil
from typing import Awaitable, Callable

from dbus_next import BusType, DBusError, Message, MessageType, Variant, introspection as intr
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
    FLAG_PRE_EXISTING,
    ParsedAncsAttributes,
    build_get_attributes_command,
    build_perform_action_command,
    expected_attribute_ids,
    parse_notification_source,
)
from .shown_messages import ShownMessages

LOG = logging.getLogger("continuity.ancs")

ADV_OBJ_PATH = "/org/macosglass/continuity/advertisement0"

# No D-Bus call may wait forever. StartNotify can start a pairing, which waits for the person.
START_NOTIFY_TIMEOUT = 45.0
CALL_TIMEOUT = 10.0
KEEPALIVE_INTERVAL = 10.0
RECONNECT_INTERVAL = 5.0
# How long stop() gives BlueZ to take the advertisement back.
STOP_TIMEOUT = 1.0


class _BoundedBus(MessageBus):
    """A bus on which every call ends: answered, refused, timed out or closed."""

    closed = False

    async def call(self, msg: Message) -> Message | None:
        if self.closed:
            raise ConnectionError("the bus connection is closed")
        timeout = START_NOTIFY_TIMEOUT if msg.member == "StartNotify" else CALL_TIMEOUT
        try:
            reply = await asyncio.wait_for(super().call(msg), timeout)
        except asyncio.TimeoutError:
            raise TimeoutError(f"no reply to {msg.member} within {timeout:g} s") from None
        finally:
            # dbus-next remembers a call until its reply comes; forget the ones given up.
            getattr(self, "_method_return_handlers", {}).pop(msg.serial, None)
        if reply is not None and reply.message_type == MessageType.ERROR:
            # dbus-next's own conversion fails on an error reply that carries no text.
            raise DBusError(reply.error_name, str(reply.body[0]) if reply.body else reply.error_name, reply)
        return reply

    async def introspect(self, bus_name: str, path: str) -> intr.Node:
        # The inherited one does not go through call().
        reply = await self.call(
            Message(
                destination=bus_name,
                path=path,
                interface="org.freedesktop.DBus.Introspectable",
                member="Introspect",
            )
        )
        return intr.Node.parse(reply.body[0])

    def close(self) -> None:
        """disconnect() only shuts the socket down: take the loop off it and close it."""
        if self.closed:
            return  # the descriptor may belong to someone else by now
        self.closed = True
        self._user_disconnect = True
        self._finalize(ConnectionError("the bus connection is closed"))
        try:
            self._stream.close()
        except OSError:
            pass  # it still had something to send
        self._sock.close()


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
        shown: ShownMessages | None = None,
    ) -> None:
        self.device_name = device_name
        self._shown = shown or ShownMessages()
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
        self._powered: bool | None = None  # unknown until BlueZ has been asked
        self._renew_adv = False
        self._adv_failed = False  # the keepalive tries again, not every signal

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
        self._batteries: dict[str, int] = {}  # by device, as BlueZ keeps them

        self._queue: asyncio.Queue[AncsEvent] = asyncio.Queue()
        self._assembler = AncsDataAssembler()
        self._attr_lock = asyncio.Lock()
        self._attr_future: asyncio.Future[ParsedAncsAttributes] | None = None
        self._worker_task: asyncio.Task | None = None
        self._watch_task: asyncio.Task | None = None
        self._keepalive_task: asyncio.Task | None = None
        self._retry_task: asyncio.Task | None = None
        self._signal_task: asyncio.Task | None = None
        self._subscribe_task: asyncio.Task | None = None
        self._tasks: set[asyncio.Task] = set()  # short side tasks
        self._rescan_wanted = False
        self._reread = False  # BlueZ's objects must be read again
        self._held: list[Message] | None = None  # signals waiting for that read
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
        # Cancel first: a call still waiting may hold a lock that the goodbye needs.
        tasks = [
            task
            for task in (
                self._retry_task,
                self._signal_task,
                self._keepalive_task,
                self._watch_task,
                self._worker_task,
                *self._tasks,
            )
            if task
        ]
        for task in tasks:
            task.cancel()
        try:
            for result in await asyncio.gather(*tasks, return_exceptions=True):
                if isinstance(result, Exception):
                    LOG.warning("ANCS task ended with an error: %s", result)
            try:
                await asyncio.wait_for(self.set_advertising(False, user_requested=False), STOP_TIMEOUT)
            except asyncio.TimeoutError:
                LOG.debug("BlueZ did not confirm the end of advertising")
        finally:
            self._close_bus()

    def _on_adv_released(self) -> None:
        self._advertising = False
        if not self._stopped and self._want_advertising and not self._ancs_ready:
            self._schedule_rescan(1.5)

    def _schedule_rescan(self, delay: float) -> None:
        if self._stopped:
            return
        if self._retry_task and not self._retry_task.done():
            return

        async def _runner() -> None:
            try:
                await asyncio.sleep(delay)
                if self._stopped:
                    return
                await self._rescan_ancs_device()
            except asyncio.CancelledError:
                pass
            except Exception as exc:
                LOG.debug("Scheduled ANCS rescan error: %s", exc)

        self._retry_task = asyncio.create_task(_runner(), name="ancs-delayed-rescan")

    def _request_rescan(self) -> None:
        """Look again after a change; many changes during one long step need one look."""
        self._rescan_wanted = True
        if self._stopped or (self._signal_task and not self._signal_task.done()):
            return
        self._signal_task = asyncio.create_task(self._run_wanted_rescans(), name="ancs-signal-rescan")

    async def _run_wanted_rescans(self) -> None:
        while self._rescan_wanted and not self._stopped:
            self._rescan_wanted = False
            try:
                await self._rescan_ancs_device(read_first=self._reread)
            except Exception as exc:
                LOG.debug("ANCS rescan error: %s", exc)

    def _spawn(self, coro: Awaitable[None]) -> None:
        """A short side task that stop() can find."""
        task = asyncio.create_task(coro)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    def _set_powered(self, powered: bool) -> None:
        """React once to each change of Bluetooth itself."""
        if powered == self._powered:
            return
        was, self._powered = self._powered, powered
        if not powered:
            self._advertising = False
            LOG.info("Bluetooth is off; BLE advertising waits for it")
        elif was is False:
            # BlueZ can still count an advertisement that the controller has dropped.
            self._renew_adv = True
            self._adv_failed = False
            self._last_error = ""
            LOG.info("Bluetooth is on again; renewing the BLE advertisement")
            self._request_rescan()
        else:
            return
        self._spawn(self._emit_status())

    def _on_gone(self, path: str) -> None:
        """A disconnected or removed object takes its subscription with it."""
        if path in (
            self._device_path,
            self._data_char_path,
            self._notif_char_path,
            self._ctrl_char_path,
            self._bat_char_path,
        ):
            self._ancs_ready = False
            if self._subscribe_task:
                self._subscribe_task.cancel()
            self._request_rescan()

    def _forget_device(self) -> None:
        self._device_path = None
        self._device_name = ""
        self._device_addr = ""
        self._battery_pct = -1
        self._notif_char_path = None
        self._ctrl_char_path = None
        self._data_char_path = None
        self._bat_char_path = None
        self._ancs_ready = False

    def _forget_bluez(self) -> None:
        """Drop all that was learnt from BlueZ: it is gone, or the connection to it is."""
        if self._subscribe_task:
            self._subscribe_task.cancel()
        self._devices.clear()
        self._services.clear()
        self._chars.clear()
        self._batteries.clear()
        self._adapter_path = None
        self._powered = None
        self._advertising = False
        self._renew_adv = False
        self._adv_failed = False
        self._reread = False
        self._forget_device()

    def _on_bluez_owner(self, old: str, new: str) -> None:
        """bluetoothd stopped or started while the system bus stayed up: nothing is reported as removed."""
        if old:
            self._forget_bluez()
            self._last_error = "Bluetooth service stopped"
            LOG.info("BlueZ is gone; waiting for it to return")
        if new:
            self._last_error = ""
            self._renew_adv = self._reread = True  # it knows nothing about us yet
            self._request_rescan()
        self._spawn(self._emit_status())

    def _close_bus(self) -> None:
        bus, self._bus = self._bus, None
        if bus:
            bus.close()
        self._adv = None  # it was exported on that connection
        self._forget_bluez()

    async def _ensure_advertising(self) -> None:
        """Advertise if allowed and possible; set_advertising() sees whether it is needed."""
        if self._want_advertising and self._adapter_path and self._powered is not False and not self._adv_failed:
            await self.set_advertising(True, user_requested=False)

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
            await asyncio.sleep(KEEPALIVE_INTERVAL)
            # No adapter path: nothing has been read yet, or there is nothing to read.
            if self._stopped or not self._bus or not (self._adapter_path or self._reread):
                continue
            try:
                self._adv_failed = False
                if not self._ancs_ready or (self._renew_adv and self._want_advertising):
                    await self._rescan_ancs_device(read_first=True)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                LOG.debug("BLE keepalive check error: %s", exc)

    async def set_advertising(self, enabled: bool, *, user_requested: bool = True) -> bool:
        if user_requested:
            self._want_advertising = bool(enabled)
        off = enabled and self._powered is False
        if not self.enable_ble or not self._bus or not self._adapter_path or off:
            self._advertising = False
            await self._emit_status()
            return False

        async with self._adv_lock:
            if enabled:
                # The user may have switched it off while this call waited.
                if not user_requested and not self._want_advertising:
                    return False
                if not self._renew_adv and self._advertising and await self._get_active_adv_instances() != 0:
                    return True
                # Taken now, so that a switch-on during this registration asks again.
                renew, self._renew_adv = self._renew_adv, False
                try:
                    if self._adv is None:
                        adv_name = self.device_name or self._adapter_alias or "KDE"
                        adv_cls = AncsAdvertisementWithTxPower if self._adapter_can_set_tx_power else AncsAdvertisement
                        self._adv = adv_cls(adv_name, on_released=self._on_adv_released)
                        self._bus.export(ADV_OBJ_PATH, self._adv)
                    intro = await self._bus.introspect("org.bluez", self._adapter_path)
                    proxy = self._bus.get_proxy_object("org.bluez", self._adapter_path, intro)
                    adv_mgr = proxy.get_interface("org.bluez.LEAdvertisingManager1")
                    if self._powered is False:
                        return False  # learnt while waiting for BlueZ
                    if renew:
                        # Only unregistering first puts it on the air again.
                        try:
                            await adv_mgr.call_unregister_advertisement(ADV_OBJ_PATH)
                        except DBusError as exc:
                            if exc.type != "org.bluez.Error.DoesNotExist":
                                raise
                    try:
                        await adv_mgr.call_register_advertisement(ADV_OBJ_PATH, {})
                    except Exception as reg_exc:
                        # While renewing, "already exists" means the silent one is still there.
                        if renew or "already exists" not in str(reg_exc).lower():
                            raise
                    self._advertising = True
                    self._adv_failed = False
                    renew = False
                    if not self._ancs_ready and "advertise" in self._last_error.lower():
                        self._last_error = ""
                    LOG.info("Registered BLE ANCS advertisement on %s", self._adapter_path)
                except Exception as exc:
                    self._advertising = False
                    self._adv_failed = True
                    error = f"BLE advertise unavailable: {exc}"
                    if error != self._last_error:
                        LOG.warning("Could not register BLE ANCS advertisement: %s", exc)
                    self._last_error = error
                finally:
                    if renew:
                        self._renew_adv = True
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
                    "bleAdvertising": self._advertising and self._powered is not False,
                    "lastError": "Bluetooth is off" if self._powered is False else self._last_error,
                }
            )

    async def _connect_and_watch(self) -> None:
        while not self._stopped:
            try:
                self._ancs_ready = False
                # Known before connecting, so that a failed attempt is closed too.
                self._bus = _BoundedBus(bus_type=BusType.SYSTEM)
                await asyncio.wait_for(self._bus.connect(), CALL_TIMEOUT)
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
                await dbus_iface.call_add_match(
                    "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.bluez'"
                )

                # Listen before the first read, so that no change falls between the two.
                self._bus.add_message_handler(self._on_dbus_message)
                async with self._rescan_lock:
                    await self._init_bluez_objects()
                await self.set_advertising(self._want_advertising, user_requested=False)
                await self._rescan_ancs_device()
                await self._bus.wait_for_disconnect()
                self._close_bus()
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                self._close_bus()
                self._last_error = str(exc)
                LOG.warning("BlueZ watch error: %s", exc)
                await self._emit_status()
            await asyncio.sleep(RECONNECT_INTERVAL)

    async def _init_bluez_objects(self) -> None:
        assert self._bus is not None
        intro = await self._bus.introspect("org.bluez", "/")
        proxy = self._bus.get_proxy_object("org.bluez", "/", intro)
        obj_mgr = proxy.get_interface("org.freedesktop.DBus.ObjectManager")
        # Signals that arrive while BlueZ answers are applied after the answer, not lost under it.
        self._held = []
        try:
            managed = await obj_mgr.call_get_managed_objects()

            self._adapter_path = None
            self._adapter_alias = ""
            self._adapter_can_set_tx_power = False
            self._devices.clear()
            self._services.clear()
            self._chars.clear()
            self._batteries.clear()

            for path, ifaces in managed.items():
                self._ingest_interfaces(path, ifaces)
            self._reread = False
            adapter = managed.get(self._adapter_path, {}).get("org.bluez.Adapter1", {})
            self._set_powered(bool(self._unwrap_props(adapter).get("Powered")))
        finally:
            held, self._held = self._held, None
            for msg in held:
                self._on_dbus_message(msg)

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
        if "org.bluez.Battery1" in ifaces:
            self._set_battery(path, self._unwrap_props(ifaces["org.bluez.Battery1"]))

    def _set_battery(self, path: str, props: dict) -> None:
        if "Percentage" not in props:
            return
        self._batteries[path] = max(0, min(100, int(props["Percentage"])))
        if path == self._device_path and self._battery_pct != self._batteries[path]:
            self._battery_pct = self._batteries[path]
            self._spawn(self._emit_status())

    @staticmethod
    def _unwrap_props(props: dict) -> dict:
        out = {}
        for k, v in props.items():
            out[k] = v.value if isinstance(v, Variant) else v
        return out

    def _on_dbus_message(self, msg) -> None:
        if msg.message_type != MessageType.SIGNAL or self._stopped:
            return
        if self._held is not None:
            self._held.append(msg)
            return
        try:
            iface = msg.interface
            member = msg.member
            path = msg.path or ""
            args = msg.body or []
            if iface == "org.freedesktop.DBus":
                if member == "NameOwnerChanged" and args[0] == "org.bluez":
                    self._on_bluez_owner(args[1], args[2])
            elif iface == "org.freedesktop.DBus.ObjectManager":
                if member == "InterfacesAdded" and len(args) >= 2:
                    obj_path, ifaces = args[0], args[1]
                    if "org.bluez.Adapter1" in ifaces and self._powered is False:
                        self._adapter_path = None  # an adapter that returns may have a new name
                    self._ingest_interfaces(obj_path, ifaces)
                    if "org.bluez.Adapter1" in ifaces and obj_path == self._adapter_path:
                        self._set_powered(bool(self._unwrap_props(ifaces["org.bluez.Adapter1"]).get("Powered")))
                    self._request_rescan()
                elif member == "InterfacesRemoved" and len(args) >= 2:
                    obj_path, removed_ifaces = args[0], args[1]
                    for rem in removed_ifaces:
                        if rem == "org.bluez.Device1":
                            self._devices.pop(obj_path, None)
                        elif rem == "org.bluez.GattService1":
                            self._services.pop(obj_path, None)
                        elif rem == "org.bluez.GattCharacteristic1":
                            self._chars.pop(obj_path, None)
                        elif rem == "org.bluez.Battery1":
                            self._batteries.pop(obj_path, None)
                        elif rem == "org.bluez.Adapter1" and obj_path == self._adapter_path:
                            # The path stays until the next look, which may find another adapter.
                            self._set_powered(False)
                    if "org.bluez.Device1" in removed_ifaces or "org.bluez.GattCharacteristic1" in removed_ifaces:
                        self._on_gone(obj_path)
            elif iface == "org.freedesktop.DBus.Properties" and member == "PropertiesChanged" and len(args) >= 2:
                changed_iface = args[0]
                changed = self._unwrap_props(args[1])
                if changed_iface == "org.bluez.Device1" and path in self._devices:
                    self._devices[path].update(changed)
                    if changed.get("Connected") is False:
                        self._on_gone(path)
                    if not changed.keys().isdisjoint(("Connected", "ServicesResolved", "Alias", "Address")):
                        self._request_rescan()
                elif changed_iface == "org.bluez.Adapter1" and "Powered" in changed:
                    if path == self._adapter_path:
                        self._set_powered(bool(changed["Powered"]))
                elif changed_iface == "org.bluez.Battery1":
                    self._set_battery(path, changed)
                elif changed_iface == "org.bluez.GattCharacteristic1":
                    if path in self._chars:
                        self._chars[path].update(changed)
                    if "Notifying" in changed and changed.get("Notifying") is False:
                        if path in (self._notif_char_path, self._data_char_path):
                            self._ancs_ready = False
                            self._schedule_rescan(1.0)
                    val = changed.get("Value")
                    if val is not None:
                        raw = bytes(val)
                        if path == self._notif_char_path:
                            self._handle_notification_source(raw)
                        elif path == self._data_char_path:
                            self._handle_data_source(raw)
        except Exception as exc:
            LOG.debug("DBus signal handler error: %s", exc)

    async def _rescan_ancs_device(self, *, read_first: bool = False) -> None:
        async with self._rescan_lock:
            if read_first:
                await self._init_bluez_objects()
            await self._rescan_ancs_device_locked()

    async def _rescan_ancs_device_locked(self) -> None:
        # After a switch-on or a restart the phone must be able to find us. First, because it takes a
        # while: a phone chosen before could be gone.
        if self._renew_adv:
            await self._ensure_advertising()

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
                self._forget_device()
                await self._emit_status()
            await self._ensure_advertising()
            return

        changed = not self._ancs_ready or (best_dev, best_data, best_notif) != (
            self._device_path, self._data_char_path, self._notif_char_path
        )
        self._device_path = best_dev
        dev_props = self._devices.get(best_dev, {})
        self._device_name = str(dev_props.get("Alias") or dev_props.get("Name") or "iPhone")
        self._device_addr = str(dev_props.get("Address") or "")
        self._notif_char_path = best_notif
        self._ctrl_char_path = best_ctrl
        self._data_char_path = best_data
        self._bat_char_path = best_bat

        if changed:
            self._ancs_ready = False
            if not await self._subscribe_while_present(best_data, best_notif, best_bat):
                return  # what ended it has asked for another look
            LOG.info("ANCS attached to %s (%s): ready=%s", self._device_name, self._device_addr, self._ancs_ready)
            if not self._ancs_ready:
                self._schedule_rescan(2.0)
        await self._emit_status()

    async def _subscribe_while_present(self, data: str, notif: str, bat: str | None) -> bool:
        """Subscribe in a task of its own, which _on_gone() can end at once."""
        self._subscribe_task = asyncio.create_task(self._subscribe(data, notif, bat), name="ancs-subscribe")
        try:
            await asyncio.wait([self._subscribe_task])
        finally:
            task, self._subscribe_task = self._subscribe_task, None
            if not task.done():  # this rescan is being cancelled
                task.cancel()
                await asyncio.wait([task])
        if task.cancelled():
            return False
        task.result()
        return True

    async def _subscribe(self, data: str, notif: str, bat: str | None) -> None:
        # Events may arrive immediately after subscribing to Notification Source.
        if await self._start_notify(data):
            self._ancs_ready = await self._start_notify(notif)
        if self._ancs_ready:
            self._last_error = ""
            # Never subscribe to the battery: BlueZ has done so. An iPhone leaves a second subscription
            # unanswered, which blocks every request after it until BlueZ gives the phone up after 30 s.
            if self._device_path in self._batteries:
                self._battery_pct = self._batteries[self._device_path]
            elif bat:
                await self._read_battery(bat)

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
        # BlueZ Notifying is shared and can remain true after a client exits.
        # Each new D-Bus connection needs its own StartNotify session.
        for attempt in range(3):
            try:
                intro = await self._bus.introspect("org.bluez", char_path)
                proxy = self._bus.get_proxy_object("org.bluez", char_path, intro)
                char_iface = proxy.get_interface("org.bluez.GattCharacteristic1")
                await char_iface.call_start_notify()
                return True
            except Exception as exc:
                if self._is_already_notifying_error(exc):
                    return True
                if self._is_in_progress_error(exc) and attempt < 2:
                    await asyncio.sleep(0.75 * (attempt + 1))
                    continue
                self._last_error = f"ANCS StartNotify failed: {exc}"
                LOG.warning("StartNotify failed on %s: %s", char_path, exc)
                return False
        return False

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

                if not ev.is_pre_existing and not ev.is_incoming_call and not self._shown.add(attrs):
                    ev = replace(ev, event_flags=ev.event_flags | FLAG_PRE_EXISTING)
                if self._queue.empty():  # once for a whole burst
                    self._shown.save()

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
        # KDE parses body markup. Preserve both ANCS fields as literal text.
        body = "\n".join(dict.fromkeys(part for part in (attrs.subtitle, attrs.message) if part))
        try:
            proc = await asyncio.create_subprocess_exec(
                self._notify_send,
                "-a",
                f"iPhone · {app_name}",
                "-i",
                icon,
                # Plasma passes a listener, like the notification history, this hint but not the icon.
                "-h",
                f"string:image-path:{icon}",
                "--",
                summary,
                escape(body, quote=False),
                stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.DEVNULL,
            )
            await asyncio.wait_for(proc.wait(), timeout=2.0)
        except Exception:
            pass

