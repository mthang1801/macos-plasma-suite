"""Recovery of the ANCS client: a fake BlueZ on a private dbus-daemon.

The real system bus and Bluetooth adapter are never touched.
"""

from __future__ import annotations

import asyncio
import gc
import logging
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import warnings
from unittest.mock import AsyncMock, Mock, patch

from dbus_next import Message, MessageType, Variant
from dbus_next.aio import MessageBus

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(REPO_ROOT))

from continuity import ancs_client, ancs_protocol  # noqa: E402

DBUS_DAEMON = shutil.which("dbus-daemon")

ADAPTER = "/org/bluez/hci0"
SECOND_ADAPTER = "/org/bluez/hci1"
PHONE = ADAPTER + "/dev_AA"
OTHER_PHONE = ADAPTER + "/dev_BB"

ADAPTER_IFACE = "org.bluez.Adapter1"
ADV_IFACE = "org.bluez.LEAdvertisingManager1"
DEVICE_IFACE = "org.bluez.Device1"
SERVICE_IFACE = "org.bluez.GattService1"
CHAR_IFACE = "org.bluez.GattCharacteristic1"
BATTERY_IFACE = "org.bluez.Battery1"

_XML = {
    "org.freedesktop.DBus.ObjectManager": (
        '<method name="GetManagedObjects"><arg direction="out" type="a{oa{sa{sv}}}"/></method>'
    ),
    ADV_IFACE: (
        '<method name="RegisterAdvertisement"><arg direction="in" type="o"/>'
        '<arg direction="in" type="a{sv}"/></method>'
        '<method name="UnregisterAdvertisement"><arg direction="in" type="o"/></method>'
    ),
    CHAR_IFACE: (
        '<method name="StartNotify"/>'
        '<method name="ReadValue"><arg direction="in" type="a{sv}"/><arg direction="out" type="ay"/></method>'
        '<method name="WriteValue"><arg direction="in" type="ay"/><arg direction="in" type="a{sv}"/></method>'
    ),
}

_BUS_CONFIG = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path={socket}</listen>
  <!-- The fake leaves calls unanswered on purpose; the default allows only 128 of those. -->
  <limit name="max_replies_per_connection">10000</limit>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
"""


class FakeBlueZ:
    """Just enough of org.bluez, with the ways it failed on real hardware."""

    def __init__(self, address: str) -> None:
        self.address = address
        self.bus: MessageBus | None = None
        self.objects: dict[str, dict[str, dict[str, Variant]]] = {}
        self.calls: list[tuple[str, str]] = []
        self.hang: set[str] = set()
        self.unanswered: list[Message] = []
        # Per adapter: what BlueZ believes, and what is really on the air.
        self.registered: set[str] = set()
        self.on_air: set[str] = set()
        # BlueZ keeps counting an advertisement the controller has dropped.
        self.stale_instances = False
        # Errors for the next calls, by "Member" or "Member:object": (name, text or None).
        self.failures: dict[str, list[tuple[str, str | None]]] = {}
        self.slow_get = 0.0
        self.after_snapshot = None

    async def start(self) -> None:
        self.bus = await MessageBus(bus_address=self.address).connect()
        self.bus.add_message_handler(self._handle)
        await self.bus.request_name("org.bluez")

    def stop(self) -> None:
        """Leave at once, so that nothing queued is written to the closed socket."""
        if self.bus:
            self.bus.disconnect()
            self.bus._finalize()

    def _send(self, msg: Message) -> None:
        if self.bus.connected:  # a delayed reply may come after stop()
            self.bus.send(msg)

    async def restart_down(self) -> None:
        """bluetoothd stops: the name is lost and nothing is reported as removed."""
        self.stop()
        self.objects.clear()
        self.registered.clear()
        self.on_air.clear()

    async def restart_up(self, *, phone: bool = False, connected: bool = False) -> None:
        """The new bluetoothd exports its objects before it takes the name."""
        self.bus = await MessageBus(bus_address=self.address).connect()
        self.bus.add_message_handler(self._handle)
        self.add_adapter()
        if phone:
            self.add_phone(connected=connected)
        await self.bus.request_name("org.bluez")

    def count(self, member: str, path: str | None = None) -> int:
        return sum(1 for m, p in self.calls if m == member and path in (None, p))

    # -- object tree -----------------------------------------------------

    def _emit(self, path: str, interface: str, member: str, signature: str, body: list) -> None:
        self._send(Message.new_signal(path, interface, member, signature, body))

    def add(self, path: str, ifaces: dict) -> None:
        self.objects[path] = ifaces
        self._emit("/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded", "oa{sa{sv}}", [path, ifaces])

    def remove(self, path: str) -> None:
        ifaces = self.objects.pop(path)
        self._emit("/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved", "oas", [path, list(ifaces)])

    def change(self, path: str, iface: str, **props: Variant) -> None:
        self.objects[path][iface].update(props)
        self._emit(path, "org.freedesktop.DBus.Properties", "PropertiesChanged", "sa{sv}as", [iface, props, []])

    def add_adapter(self, path: str = ADAPTER, *, powered: bool = True) -> None:
        self.add(
            path,
            {
                ADAPTER_IFACE: {"Powered": Variant("b", powered), "Alias": Variant("s", "desk")},
                ADV_IFACE: {"SupportedFeatures": Variant("as", [])},
            },
        )

    def remove_adapter(self, adapter: str = ADAPTER) -> None:
        for path in sorted((p for p in self.objects if p == adapter or p.startswith(adapter + "/")), reverse=True):
            self.remove(path)
        self._dropped(adapter)

    def _dropped(self, adapter: str) -> None:
        self.on_air.discard(adapter)
        if not self.stale_instances:
            self.registered.discard(adapter)

    def power(self, on: bool) -> None:
        if not on:
            for path, ifaces in list(self.objects.items()):
                if DEVICE_IFACE in ifaces and ifaces[DEVICE_IFACE]["Connected"].value:
                    self.disconnect(path)
            self._dropped(ADAPTER)
        self.change(ADAPTER, ADAPTER_IFACE, Powered=Variant("b", on))

    def add_phone(self, dev: str = PHONE, *, connected: bool = False, battery: bool = False) -> None:
        self.add(
            dev,
            {
                DEVICE_IFACE: {
                    "Connected": Variant("b", connected),
                    "ServicesResolved": Variant("b", connected),
                    "Paired": Variant("b", True),
                    "Alias": Variant("s", "iPhone"),
                    "Address": Variant("s", dev.rsplit("_", 1)[1]),
                }
            },
        )
        service = dev + "/service0010"
        self.add(service, {SERVICE_IFACE: {"UUID": Variant("s", ancs_protocol.ANCS_SERVICE_UUID)}})
        for name, uuid in (
            ("events", ancs_protocol.ANCS_NOTIFICATION_SOURCE_UUID),
            ("control", ancs_protocol.ANCS_CONTROL_POINT_UUID),
            ("data", ancs_protocol.ANCS_DATA_SOURCE_UUID),
        ):
            self.add(f"{service}/{name}", {CHAR_IFACE: {"UUID": Variant("s", uuid)}})
        if battery:
            self.add_battery(dev)

    def add_battery(self, dev: str = PHONE) -> None:
        uuid = Variant("s", ancs_protocol.BATTERY_LEVEL_UUID)
        self.add(dev + "/service0010/battery", {CHAR_IFACE: {"UUID": uuid}})

    def remove_phone(self, dev: str = PHONE) -> None:
        for path in sorted((p for p in self.objects if p == dev or p.startswith(dev + "/")), reverse=True):
            self.remove(path)

    def connect(self, dev: str = PHONE) -> None:
        self.change(dev, DEVICE_IFACE, Connected=Variant("b", True), ServicesResolved=Variant("b", True))

    def disconnect(self, dev: str = PHONE) -> None:
        self.change(dev, DEVICE_IFACE, Connected=Variant("b", False), ServicesResolved=Variant("b", False))

    def notify(self, uid: int, dev: str = PHONE) -> None:
        raw = struct.pack("<BBBBI", 0, 0, ancs_protocol.CATEGORY_SOCIAL, 1, uid)
        self.change(dev + "/service0010/events", CHAR_IFACE, Value=Variant("ay", raw))

    # -- method calls ----------------------------------------------------

    def answer(self, msg: Message, signature: str = "", body: list | None = None) -> None:
        self._send(Message.new_method_return(msg, signature, body or []))

    def fail(self, msg: Message, name: str, text: str | None) -> None:
        if text is None:  # an error reply with an empty body
            reply = Message(
                message_type=MessageType.ERROR,
                reply_serial=msg.serial,
                destination=msg.sender,
                error_name=f"org.bluez.Error.{name}",
            )
        else:
            reply = Message.new_error(msg, f"org.bluez.Error.{name}", text)
        self._send(reply)

    def _handle(self, msg: Message):
        if msg.message_type != MessageType.METHOD_CALL:
            return False
        member, path = msg.member, msg.path
        keys = (f"{member}:{path.rsplit('/', 1)[1]}", member)
        if self.hang.intersection(keys):
            self.calls.append((member, path))
            self.unanswered.append(msg)
            return True
        if path != "/" and path not in self.objects:
            self.fail(msg, "DoesNotExist", "No such object")
            return True
        for key in keys:
            if self.failures.get(key):
                self.calls.append((member, path))
                self.fail(msg, *self.failures[key].pop(0))
                return True
        if member == "Introspect":
            ifaces = ["org.freedesktop.DBus.ObjectManager"] if path == "/" else self.objects[path]
            xml = "".join(f'<interface name="{i}">{_XML[i]}</interface>' for i in ifaces if i in _XML)
            self.answer(msg, "s", [f"<node>{xml}</node>"])
        elif member == "GetManagedObjects":
            self.calls.append((member, path))
            self.answer(msg, "a{oa{sa{sv}}}", [self.objects])  # marshalled now: a snapshot
            if self.after_snapshot:
                change, self.after_snapshot = self.after_snapshot, None
                change()
        elif member == "Get":
            iface, name = msg.body
            if name == "ActiveInstances":
                self.calls.append((name, path))
                value = Variant("y", int(path in self.registered))  # as of the request
                asyncio.get_running_loop().call_later(self.slow_get, self.answer, msg, "v", [value])
            else:
                self.answer(msg, "v", [self.objects[path][iface][name]])
        else:
            self.calls.append((member, path))
            if member == "StartNotify" and path.endswith("/battery"):
                # BlueZ has subscribed already. An iPhone leaves the second subscription unanswered, and
                # as one request at a time is allowed, nothing after it is answered either.
                self.unanswered.append(msg)
                self.hang.update(("ReadValue", "WriteValue"))
            elif member == "StartNotify":
                self.answer(msg)
            elif member == "ReadValue":
                self.answer(msg, "ay", [bytes([80])])
            elif member == "WriteValue":
                self.answer(msg)
                self._send_attributes(path, bytes(msg.body[0]))
            elif member == "RegisterAdvertisement":
                self._register(msg)
            elif member == "UnregisterAdvertisement":
                if path in self.registered:
                    self.registered.discard(path)
                    self.on_air.discard(path)
                    self.answer(msg)
                else:
                    self.fail(msg, "DoesNotExist", "Does Not Exist")
            else:
                self.fail(msg, "NotSupported", "Not Supported")
        return True

    def _register(self, msg: Message) -> None:
        if not self.objects[msg.path][ADAPTER_IFACE]["Powered"].value:
            self.fail(msg, "Failed", "Failed to register advertisement")
        elif msg.path in self.registered:
            self.fail(msg, "AlreadyExists", "Already Exists")
        else:
            self.registered.add(msg.path)
            self.on_air.add(msg.path)
            self.answer(msg)

    def _send_attributes(self, control_path: str, command: bytes) -> None:
        uid = struct.unpack_from("<BI", command)[1]
        payload = bytearray(struct.pack("<BI", 0, uid))
        for attr_id in ancs_protocol.expected_attribute_ids(0):
            value = f"value {attr_id} of {uid}".encode()
            payload.extend(struct.pack("<BH", attr_id, len(value)) + value)
        data_path = control_path.rsplit("/", 1)[0] + "/data"
        self.change(data_path, CHAR_IFACE, Value=Variant("ay", bytes(payload)))


class _Errors(logging.Handler):
    """Errors that asyncio or dbus-next would only print."""

    def __init__(self) -> None:
        super().__init__(logging.ERROR)
        self.messages: list[str] = []

    def emit(self, record: logging.LogRecord) -> None:
        self.messages.append(record.getMessage())


@unittest.skipUnless(DBUS_DAEMON, "dbus-daemon is not installed: no private bus for the fake BlueZ")
class AncsRecoveryTests(unittest.IsolatedAsyncioTestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._dir = tempfile.mkdtemp(prefix="ancs-bus-")
        cls._socket = os.path.join(cls._dir, "bus")
        cls._config = os.path.join(cls._dir, "bus.conf")
        Path(cls._config).write_text(_BUS_CONFIG.format(socket=cls._socket), encoding="utf-8")
        cls._daemon = subprocess.Popen(
            [DBUS_DAEMON, f"--config-file={cls._config}", "--nofork", "--print-address"],
            stdout=subprocess.PIPE,
            text=True,
        )
        cls.address = cls._daemon.stdout.readline().strip()

    @classmethod
    def tearDownClass(cls) -> None:
        cls._daemon.terminate()
        cls._daemon.wait(timeout=5)
        cls._daemon.stdout.close()
        for path in (cls._socket, cls._config):
            if os.path.exists(path):
                os.unlink(path)
        os.rmdir(cls._dir)

    async def asyncSetUp(self) -> None:
        self.assertTrue(self.address.startswith("unix:"), "private dbus-daemon did not start")
        env = patch.dict(os.environ, {"DBUS_SYSTEM_BUS_ADDRESS": self.address})
        env.start()
        self.addCleanup(env.stop)
        # dbus-next shuts its sockets down but never closes them.
        warnings.filterwarnings("ignore", "unclosed <socket", ResourceWarning)

        self.errors = _Errors()
        logging.getLogger().addHandler(self.errors)
        self.addCleanup(logging.getLogger().removeHandler, self.errors)
        asyncio.get_running_loop().set_exception_handler(
            lambda _loop, context: self.errors.messages.append(
                f"{context.get('message')}: {context.get('exception')!r} {context.get('future')!r}"
            )
        )

        self.fake = FakeBlueZ(self.address)
        await self.fake.start()
        self.fake.add_adapter()

        self.status: dict = {}
        self.statuses: list[dict] = []
        # Make one status call hang, and fail when it is cancelled.
        self.status_break = False
        self.status_broken = False
        self.notifications: list[int] = []
        self.client: ancs_client.AncsClient | None = None

    async def asyncTearDown(self) -> None:
        try:
            if self.client:
                await asyncio.wait_for(self.client.stop(), 3.0)
        finally:
            self.fake.stop()
        await asyncio.sleep(0.05)
        gc.collect()
        self.assertEqual(self.errors.messages, [])

    def shorten(self, **constants: float) -> None:
        for name, value in constants.items():
            patcher = patch.object(ancs_client, name, value, create=True)
            patcher.start()
            self.addCleanup(patcher.stop)

    async def start_client(self, *, wait: bool = True) -> None:
        async def on_status(status: dict) -> None:
            if self.status_break:
                self.status_break, self.status_broken = False, True
                try:
                    await asyncio.sleep(30)
                except asyncio.CancelledError:
                    raise RuntimeError("status consumer failed") from None
            self.status = status
            self.statuses.append(status)

        async def on_notification(event, _attrs) -> None:
            self.notifications.append(event.uid)

        self.client = ancs_client.AncsClient(
            device_name="Test",
            forward_desktop=False,
            on_status=on_status,
            on_notification=on_notification,
        )
        await self.client.start()
        if wait:
            # The client's own report: the fake has the request before the client has the reply.
            await self.until(lambda: self.status.get("bleAdvertising"), "the first advertisement")

    async def connections(self) -> int:
        reply = await self.fake.bus.call(
            Message(
                destination="org.freedesktop.DBus",
                path="/org/freedesktop/DBus",
                interface="org.freedesktop.DBus",
                member="ListNames",
            )
        )
        return sum(name.startswith(":") for name in reply.body[0])

    async def keepalive_rounds(self, rounds: int) -> None:
        """Without a ready phone every keepalive round reads BlueZ's objects."""
        seen = self.fake.count("GetManagedObjects")
        await self.until(lambda: self.fake.count("GetManagedObjects") >= seen + rounds, "keepalive rounds")

    async def until(self, condition, what: str, timeout: float = 5.0) -> None:
        deadline = asyncio.get_running_loop().time() + timeout
        while not condition():
            if asyncio.get_running_loop().time() > deadline:
                self.fail(f"no {what} within {timeout:g} s (status {self.status}, last calls {self.fake.calls[-4:]})")
            await asyncio.sleep(0.01)

    def ready(self) -> bool:
        return bool(self.status.get("ancsReady"))

    async def connected_phone(self) -> None:
        self.fake.add_phone(connected=True)
        await self.start_client()
        await self.until(self.ready, "ready phone")

    # 1
    async def test_unanswered_subscription_ends_when_the_iphone_is_gone(self) -> None:
        self.fake.add_phone()
        await self.start_client()

        # Same path: it disconnects while StartNotify is unanswered, then returns.
        self.fake.hang.add("StartNotify")
        self.fake.connect()
        await self.until(lambda: self.fake.count("StartNotify") == 1, "first StartNotify")
        self.fake.disconnect()
        self.fake.hang.clear()
        self.fake.connect()
        await self.until(self.ready, "ready phone after reconnecting", 2.0)

        # New path: the old device object is removed, without "Connected: false" first.
        self.fake.disconnect()
        await self.until(lambda: not self.ready(), "lost phone")
        self.fake.hang.add("StartNotify")
        before = self.fake.count("StartNotify")
        self.fake.connect()
        await self.until(lambda: self.fake.count("StartNotify") > before, "hanging StartNotify")
        self.fake.remove_phone()
        self.fake.hang.clear()
        self.fake.add_phone(OTHER_PHONE, connected=True)
        await self.until(lambda: self.ready() and self.status["address"] == "BB", "ready phone under its new path", 2.0)

    # 2
    async def test_unanswered_subscription_is_given_up_and_tried_again(self) -> None:
        self.shorten(START_NOTIFY_TIMEOUT=0.4, KEEPALIVE_INTERVAL=0.2)
        self.fake.hang.add("StartNotify")
        self.fake.add_phone(connected=True)
        with self.assertLogs("continuity.ancs", "WARNING"):
            await self.start_client()
            await self.until(lambda: len(self.fake.unanswered) >= 2, "second StartNotify", 4.0)
            self.fake.hang.clear()
            await self.until(self.ready, "ready phone", 4.0)

        # BlueZ answers the abandoned calls after all, one well and one badly.
        self.fake.answer(self.fake.unanswered[0])
        self.fake.fail(self.fake.unanswered[1], "Failed", "Operation failed")
        self.fake.notify(5)  # by the time it arrives, so have the late replies
        await self.until(lambda: self.notifications == [5], "notification")
        self.assertTrue(self.ready())
        self.assertEqual(self.status["lastError"], "")

    # 3
    async def test_unanswered_write_does_not_block_the_next_notification(self) -> None:
        self.shorten(CALL_TIMEOUT=0.4)
        await self.connected_phone()
        with self.assertLogs("continuity.ancs", "WARNING"):
            self.fake.hang.add("WriteValue")
            self.fake.notify(1)
            await self.until(lambda: self.fake.count("WriteValue") == 1, "WriteValue")
            self.fake.hang.clear()
            self.fake.notify(2)
            await self.until(lambda: self.notifications == [2], "second notification", 3.0)

    # 4
    async def test_switching_bluetooth_on_renews_the_advertisement_once(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.2)
        self.fake.stale_instances = True
        await self.connected_phone()
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 1)

        self.fake.power(False)
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        self.fake.power(True)
        await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement on the air")
        await self.keepalive_rounds(3)

        self.assertEqual(self.fake.count("UnregisterAdvertisement"), 1)
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 2)
        self.assertTrue(self.status["bleAdvertising"])

    # 5
    async def test_an_adapter_that_returns_gets_the_advertisement_again(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.2)
        self.fake.stale_instances = True
        await self.start_client()

        async def remove_adapter() -> None:
            self.fake.remove_adapter()
            await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")

        await remove_adapter()
        self.fake.add_adapter()
        await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement on the new adapter")

        # An adapter that is not ready at once: the renewal is not forgotten.
        with self.assertLogs("continuity.ancs", "WARNING"):
            await remove_adapter()
            self.fake.failures["RegisterAdvertisement"] = [("Failed", "Failed to register advertisement")]
            self.fake.add_adapter()
            await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement after a failed registration")

        # It may return under another name, and not powered yet.
        await remove_adapter()
        self.fake.add_adapter(SECOND_ADAPTER, powered=False)
        self.fake.change(SECOND_ADAPTER, ADAPTER_IFACE, Powered=Variant("b", True))
        await self.until(lambda: SECOND_ADAPTER in self.fake.on_air, "advertisement under the new name")

        # With two adapters, losing the one in use falls back to the other.
        self.fake.stale_instances = False
        self.fake.add_adapter()
        before = self.fake.count("RegisterAdvertisement", SECOND_ADAPTER)
        self.fake.remove_adapter()
        await self.until(
            lambda: self.fake.count("RegisterAdvertisement", SECOND_ADAPTER) > before,
            "advertisement on the remaining adapter",
        )
        await self.until(lambda: self.status["bleAdvertising"], "advertising status")

    # 6
    async def test_bluetooth_off_is_quiet_and_says_so(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.1)
        await self.connected_phone()
        registrations = self.fake.count("RegisterAdvertisement")

        with self.assertLogs("continuity.ancs", "INFO") as logs:
            self.fake.power(False)
            await self.keepalive_rounds(5)

        self.assertEqual(self.fake.count("RegisterAdvertisement"), registrations)
        self.assertEqual([r.getMessage() for r in logs.records if r.levelno >= logging.WARNING], [])
        self.assertEqual(sum("Bluetooth is off" in r.getMessage() for r in logs.records), 1, logs.output)
        self.assertEqual(self.status["lastError"], "Bluetooth is off")
        self.assertFalse(self.status["bleAdvertising"])
        self.assertFalse(self.status["connected"])

        self.fake.power(True)
        await self.until(
            lambda: self.status["bleAdvertising"] and self.status["lastError"] == "", "clean status"
        )

    async def test_no_registration_once_bluetooth_is_known_to_be_off(self) -> None:
        await self.connected_phone()
        registrations = self.fake.count("RegisterAdvertisement")
        self.fake.slow_get = 0.3
        # BlueZ drops the phone and the advertisement a moment before it says that it is off.
        self.fake._dropped(ADAPTER)
        self.fake.disconnect()
        await self.until(lambda: self.fake.count("ActiveInstances") == 1, "look at the advertisement")
        self.fake.power(False)
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        await asyncio.sleep(0.6)
        self.assertEqual(self.fake.count("RegisterAdvertisement"), registrations)

    # 7
    async def test_advertising_switched_off_by_the_user_stays_off(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.2)
        await self.start_client()
        await self.client.set_advertising(False)

        self.fake.power(False)
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        self.fake.power(True)
        await self.keepalive_rounds(3)

        self.assertEqual(self.fake.count("RegisterAdvertisement"), 1)
        self.assertFalse(self.fake.on_air)
        self.assertFalse(self.status["bleAdvertising"])
        self.assertEqual(self.status["lastError"], "")

    async def test_a_renewal_nobody_wants_does_not_make_the_keepalive_read(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.1)
        await self.connected_phone()
        await self.client.set_advertising(False)
        self.fake.power(False)
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        self.fake.power(True)
        self.fake.connect()
        await self.until(self.ready, "ready phone")
        await asyncio.sleep(0.2)
        reads = self.fake.count("GetManagedObjects")
        await asyncio.sleep(0.5)
        self.assertEqual(self.fake.count("GetManagedObjects"), reads)

    # 8
    async def test_stop_does_not_wait_for_unanswered_calls(self) -> None:
        before = asyncio.all_tasks()
        self.fake.hang.update({"StartNotify", "UnregisterAdvertisement"})
        self.fake.add_phone(connected=True)
        await self.start_client()
        await self.until(lambda: self.fake.count("StartNotify") == 1, "StartNotify")
        # A change that arrives while the subscription is still waiting.
        self.fake.change(PHONE, DEVICE_IFACE, ServicesResolved=Variant("b", True))
        await self.until(lambda: self.client._signal_task is not None, "queued rescan")

        client, self.client = self.client, None
        started = asyncio.get_running_loop().time()
        try:
            await asyncio.wait_for(client.stop(), 4.0)
        except asyncio.TimeoutError:
            self.fail("stop() did not finish within 4 s")
        self.assertLess(asyncio.get_running_loop().time() - started, 2.0)
        await asyncio.sleep(0.05)
        self.assertEqual([t.get_coro().__qualname__ for t in asyncio.all_tasks() - before], [])

        for msg in self.fake.unanswered:
            self.fake.answer(msg)

    # 9
    async def test_normal_connection_and_reconnection(self) -> None:
        await self.connected_phone()
        chars = [p.rsplit("/", 1)[1] for m, p in self.fake.calls if m == "StartNotify"]
        self.assertEqual(chars, ["data", "events"])

        self.fake.notify(7)
        await self.until(lambda: self.notifications == [7], "notification")

        # BlueZ drops side interfaces such as Battery1 from a phone that is still there.
        self.fake._emit("/", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved", "oas", [PHONE, ["org.bluez.Battery1"]])
        # Signals keep their order: once the new name shows, the removal has been handled.
        self.fake.change(PHONE, DEVICE_IFACE, Alias=Variant("s", "Renamed"))
        await self.until(lambda: self.status["name"] == "Renamed", "new name")
        self.assertEqual(self.fake.count("StartNotify"), 2)

        self.fake.disconnect()
        await self.until(lambda: not self.status["connected"], "disconnected status")
        self.fake.connect()
        await self.until(self.ready, "ready phone again")
        self.assertEqual(self.fake.count("StartNotify"), 4)

    # 10
    async def test_failed_connections_do_not_pile_up(self) -> None:
        self.fake.hang.add("StartNotify")
        self.fake.add_phone()
        await self.start_client()

        async def failed_connection() -> None:
            seen = self.fake.count("StartNotify")
            self.fake.connect()
            await self.until(lambda: self.fake.count("StartNotify") > seen, "StartNotify for a connection")
            self.fake.disconnect()

        def held() -> tuple[int, int]:
            return len(asyncio.all_tasks()), len(self.client._bus._method_return_handlers)

        await failed_connection()
        await asyncio.sleep(0.3)
        tasks, calls = held()
        for _ in range(200):
            await failed_connection()

        await self.until(lambda: held()[0] <= tasks + 2 and held()[1] <= calls + 2, f"return to {(tasks, calls)}")

    # A consequence of the limits: a setup call that is given up must not leave its connection open.
    async def test_unanswered_setup_is_retried_on_a_single_connection(self) -> None:
        self.shorten(CALL_TIMEOUT=0.3, RECONNECT_INTERVAL=0.1)

        before = await self.connections()
        self.fake.hang.add("GetManagedObjects")
        self.fake.add_phone(connected=True)
        with self.assertLogs("continuity.ancs", "WARNING"):
            starting = asyncio.ensure_future(self.start_client())
            await self.until(lambda: self.fake.count("GetManagedObjects") == 1, "GetManagedObjects")
            self.fake.hang.clear()
            await starting
        await self.until(self.ready, "ready phone")
        self.assertEqual(await self.connections(), before + 1)

    # Review 1
    async def test_a_renewal_that_did_not_happen_is_tried_again(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.2, CALL_TIMEOUT=0.4)
        self.fake.stale_instances = True
        await self.connected_phone()
        for failure in ("refused", "unanswered"):
            with self.subTest(unregister=failure), self.assertLogs("continuity.ancs", "WARNING"):
                self.fake.power(False)
                await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
                seen = len(self.fake.unanswered)
                if failure == "refused":
                    self.fake.failures["UnregisterAdvertisement"] = [("Failed", "Operation failed")]
                else:
                    self.fake.hang.add("UnregisterAdvertisement")
                self.fake.power(True)
                if failure == "unanswered":
                    await self.until(lambda: len(self.fake.unanswered) > seen, "UnregisterAdvertisement")
                    self.fake.hang.clear()
                await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement on the air")
                await self.until(lambda: self.status["bleAdvertising"], "advertising status")

    # Review 2
    async def test_restart_of_bluetoothd_with_a_phone(self) -> None:
        await self.connected_phone()

        for round_, connected in enumerate((False, True), start=1):
            with self.subTest(connected_at_start=connected):
                seen = len(self.statuses)
                await self.fake.restart_down()
                await self.until(lambda: not self.status["connected"], "lost phone")
                self.assertFalse(self.status["ancsReady"])
                self.assertFalse(self.status["bleAdvertising"])
                self.assertEqual(self.status["lastError"], "Bluetooth service stopped")
                await asyncio.sleep(0.2)
                self.assertEqual(len(self.statuses), seen + 1, self.statuses[seen:])

                await self.fake.restart_up(phone=True, connected=connected)
                if not connected:
                    await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement again")
                    self.fake.connect()
                await self.until(self.ready, "ready phone again")
                await self.until(lambda: self.status["bleAdvertising"], "advertising status")
                self.assertEqual(self.status["lastError"], "")
                self.assertEqual(self.fake.count("RegisterAdvertisement"), 1 + round_)

    async def test_restart_of_bluetoothd_without_a_phone(self) -> None:
        await self.start_client()

        async def restart() -> None:
            await self.fake.restart_down()
            await self.until(lambda: self.status["lastError"] == "Bluetooth service stopped", "lost status")
            await self.fake.restart_up()
            await self.until(lambda: self.status["lastError"] == "", "clean status")

        await restart()
        await self.until(lambda: self.status["bleAdvertising"], "advertising status")
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 2)

        await self.client.set_advertising(False)
        reads = self.fake.count("GetManagedObjects")
        await restart()
        await self.until(lambda: self.fake.count("GetManagedObjects") > reads, "look at the new BlueZ")
        await asyncio.sleep(0.2)
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 2)
        self.assertFalse(self.status["bleAdvertising"])

    async def test_bluez_changing_owner_ends_the_subscription(self) -> None:
        self.fake.hang.add("StartNotify")
        self.fake.add_phone(connected=True)
        await self.start_client()
        await self.until(lambda: self.fake.count("StartNotify") == 1, "StartNotify")
        # The old owner stays around and never answers.
        await self.fake.bus.release_name("org.bluez")
        self.fake.hang.clear()
        self.fake.registered.clear()
        await self.fake.bus.request_name("org.bluez")
        await self.until(self.ready, "ready phone", 2.0)

    async def test_a_new_bluez_that_cannot_be_read_yet_is_read_again(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.2)
        await self.start_client()
        await self.fake.restart_down()
        await self.until(lambda: self.status["lastError"] == "Bluetooth service stopped", "lost status")
        self.fake.failures["GetManagedObjects"] = [("Failed", "Not ready yet")]
        await self.fake.restart_up(phone=True, connected=True)
        await self.until(self.ready, "ready phone")

    # Review 3
    async def test_hung_connection_attempts_are_closed(self) -> None:
        self.shorten(CALL_TIMEOUT=0.2, RECONNECT_INTERVAL=0.05)
        opened: list = []
        closed: list = []

        async def silent_bus(reader, writer) -> None:
            opened.append(writer)
            try:
                await reader.readline()
                writer.write(b"OK 0123456789abcdef0123456789abcdef\r\n")
                while await reader.read(1024):  # BEGIN and Hello, never answered
                    pass
            except ConnectionError:
                pass  # closed with the OK still unread: a reset instead of an end of file
            closed.append(writer)
            writer.close()

        path = os.path.join(self._dir, "silent")
        server = await asyncio.start_unix_server(silent_bus, path=path)
        try:
            with patch.dict(os.environ, {"DBUS_SYSTEM_BUS_ADDRESS": f"unix:path={path}"}):
                with self.assertLogs("continuity.ancs", "WARNING"):
                    await self.start_client(wait=False)
                    await self.until(lambda: len(opened) >= 3, "third attempt")
                    await self.until(lambda: len(closed) >= len(opened) - 1, "closing of failed attempts", 2.0)
                await self.client.stop()
                await self.until(lambda: len(closed) == len(opened), "closing of the last attempt", 2.0)
        finally:
            for writer in opened:
                writer.close()
            server.close()

    # Review 4
    async def test_signals_during_stop_start_no_tasks(self) -> None:
        self.fake.add_phone(connected=True, battery=True)
        self.fake.objects[PHONE][BATTERY_IFACE] = {"Percentage": Variant("y", 64)}
        await self.start_client()
        await self.until(self.ready, "ready phone")
        self.fake.hang.add("UnregisterAdvertisement")
        client, self.client = self.client, None
        stopping = asyncio.ensure_future(client.stop())
        await self.until(lambda: self.fake.count("UnregisterAdvertisement") == 1, "goodbye")

        created: list[str] = []
        loop = asyncio.get_running_loop()
        previous = loop.get_task_factory()

        def factory(loop, coro, **kwargs):
            created.append(coro.__qualname__)
            return asyncio.Task(coro, loop=loop, **kwargs)

        loop.set_task_factory(factory)
        try:
            self.fake.change(PHONE, BATTERY_IFACE, Percentage=Variant("y", 50))
            self.fake.power(False)
            await stopping
        finally:
            loop.set_task_factory(previous)
        self.assertEqual([name for name in created if name.startswith("AncsClient.")], [])

    async def test_stop_disconnects_although_a_task_fails(self) -> None:
        before = await self.connections()
        await self.connected_phone()
        self.status_break = True
        self.fake.change(ADAPTER, ADAPTER_IFACE, Powered=Variant("b", False))
        await self.until(lambda: self.status_broken, "hanging status call")
        client, self.client = self.client, None
        await client.stop()
        for _ in range(100):
            if await self.connections() == before:
                break
            await asyncio.sleep(0.01)
        self.assertEqual(await self.connections(), before)

    async def test_a_connection_that_cannot_be_flushed_is_closed_all_the_same(self) -> None:
        bus = ancs_client._BoundedBus(bus_address=self.address)
        await bus.connect()
        stream = bus._stream

        def close() -> None:
            stream.close()  # Python closes it, then reports what it could not send
            raise BrokenPipeError

        with patch.object(bus, "_stream", Mock(close=close)):
            bus.close()
        self.assertEqual(bus._sock.fileno(), -1)

    # Second review
    async def test_a_failing_registration_is_not_repeated_by_every_signal(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=30.0)
        self.fake.failures["RegisterAdvertisement"] = [("Failed", "Failed to register advertisement")] * 1000
        self.fake.add_phone()
        with self.assertLogs("continuity.ancs", "WARNING") as logs:
            await self.start_client(wait=False)
            await self.until(lambda: "advertise" in self.status.get("lastError", ""), "failed registration")
            for number in range(20):
                self.fake.change(PHONE, DEVICE_IFACE, Alias=Variant("s", f"iPhone {number}"))
                await asyncio.sleep(0.01)
            self.assertEqual(self.fake.count("RegisterAdvertisement"), 1)
        self.assertEqual(len(logs.output), 1, logs.output)

    async def test_the_keepalive_repeats_a_failing_registration_and_logs_it_once(self) -> None:
        self.shorten(KEEPALIVE_INTERVAL=0.1)
        self.fake.failures["RegisterAdvertisement"] = [("Failed", "Failed to register advertisement")] * 5
        with self.assertLogs("continuity.ancs", "WARNING") as logs:
            await self.start_client()
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 6)
        self.assertEqual(len(logs.output), 1, logs.output)
        self.assertEqual(self.status["lastError"], "")

    async def test_a_phone_that_leaves_during_a_renewal_is_not_subscribed(self) -> None:
        await self.connected_phone()
        self.fake.power(False)
        self.fake.disconnect()
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        seen = self.fake.count("StartNotify")
        self.fake.hang.add("UnregisterAdvertisement")
        self.fake.power(True)
        self.fake.connect()  # both known before the client looks
        await self.until(lambda: self.fake.unanswered, "UnregisterAdvertisement")
        self.fake.disconnect()
        await asyncio.sleep(0.05)
        self.fake.registered.clear()
        self.fake.hang.clear()
        self.fake.fail(self.fake.unanswered[-1], "DoesNotExist", "Does Not Exist")
        await self.until(lambda: self.status["bleAdvertising"], "advertising status")
        await asyncio.sleep(0.1)
        self.assertEqual(self.fake.count("StartNotify"), seen)

    # Review 5
    async def test_a_returning_adapter_is_registered_once(self) -> None:
        await self.start_client()
        self.fake.remove_adapter()
        await self.until(lambda: self.status["lastError"] == "Bluetooth is off", "Bluetooth-off status")
        self.fake.slow_get = 0.2  # a second look that is still under way when the first one ends
        self.fake.add_adapter()
        await self.until(lambda: ADAPTER in self.fake.on_air, "advertisement on the new adapter")
        await asyncio.sleep(1.0)
        self.assertEqual(self.fake.count("RegisterAdvertisement"), 2)

    # Review 6
    async def test_a_change_right_after_the_first_read_is_not_lost(self) -> None:
        self.fake.add_phone()
        self.fake.after_snapshot = self.fake.connect
        await self.start_client()
        await self.until(self.ready, "ready phone", 2.0)

    # Review 7
    async def test_the_battery_is_left_alone_when_ancs_is_not_ready(self) -> None:
        self.fake.failures["StartNotify:events"] = [("NotPermitted", "Not Permitted")] * 20
        self.fake.add_phone(connected=True, battery=True)
        with self.assertLogs("continuity.ancs", "WARNING"):
            await self.start_client()
            await self.until(lambda: "StartNotify failed" in self.status.get("lastError", ""), "failed status")
        self.assertEqual(self.fake.count("ReadValue"), 0)
        self.assertEqual(self.fake.count("StartNotify", PHONE + "/service0010/battery"), 0)

    async def test_a_phone_with_a_battery_still_answers_for_its_notifications(self) -> None:
        self.shorten(CALL_TIMEOUT=0.4)
        self.fake.add_phone(connected=True, battery=True)
        await self.start_client()
        await self.until(self.ready, "ready phone")
        await self.until(lambda: self.status["battery"] == 80, "battery level")
        self.fake.notify(1)
        self.fake.notify(2)
        await self.until(lambda: self.notifications == [1, 2], "both notifications")
        self.assertEqual(self.fake.count("StartNotify", PHONE + "/service0010/battery"), 0)

    async def test_the_battery_level_follows_the_one_bluez_keeps(self) -> None:
        self.fake.add_phone(connected=True, battery=True)
        self.fake.objects[PHONE][BATTERY_IFACE] = {"Percentage": Variant("y", 64)}
        await self.start_client()
        await self.until(self.ready, "ready phone")
        await self.until(lambda: self.status["battery"] == 64, "known level")
        self.assertEqual(self.fake.count("ReadValue"), 0)

        self.fake.change(PHONE, BATTERY_IFACE, Percentage=Variant("y", 63))
        await self.until(lambda: self.status["battery"] == 63, "changed level")

    async def test_a_battery_level_that_bluez_learns_later_is_shown(self) -> None:
        await self.connected_phone()
        self.assertEqual(self.status["battery"], -1)
        ifaces = {BATTERY_IFACE: {"Percentage": Variant("y", 41)}}
        self.fake._emit("/", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded", "oa{sa{sv}}", [PHONE, ifaces])
        await self.until(lambda: self.status["battery"] == 41, "later level")

    async def test_the_battery_level_of_another_device_is_not_the_phones(self) -> None:
        await self.connected_phone()
        self.fake.add(OTHER_PHONE, {BATTERY_IFACE: {"Percentage": Variant("y", 12)}})
        self.fake.change(OTHER_PHONE, BATTERY_IFACE, Percentage=Variant("y", 11))
        # Signals keep their order: once the new name shows, the other level has been handled.
        self.fake.change(PHONE, DEVICE_IFACE, Alias=Variant("s", "Renamed"))
        await self.until(lambda: self.status["name"] == "Renamed", "new name")
        self.assertEqual(self.status["battery"], -1)

    async def test_a_removed_battery_characteristic_ends_the_subscription(self) -> None:
        self.fake.hang.add("ReadValue:battery")
        self.fake.add_phone(connected=True, battery=True)
        await self.start_client()
        await self.until(lambda: self.fake.count("ReadValue") == 1, "battery read")
        self.fake.remove(PHONE + "/service0010/battery")
        await self.until(self.ready, "ready phone without a battery", 2.0)

    async def test_a_removed_control_point_ends_the_subscription(self) -> None:
        self.fake.hang.add("StartNotify:events")
        self.fake.add_phone(connected=True)
        await self.start_client()
        await self.until(lambda: self.fake.count("StartNotify") == 2, "hanging StartNotify")
        control = PHONE + "/service0010/control"
        self.fake.remove(control)
        self.fake.hang.clear()
        self.fake.add(control, {CHAR_IFACE: {"UUID": Variant("s", ancs_protocol.ANCS_CONTROL_POINT_UUID)}})
        await self.until(self.ready, "ready phone", 2.0)

    # Review 8
    async def test_an_error_reply_without_text_keeps_its_name(self) -> None:
        self.fake.add_phone()
        await self.start_client()
        for member in ("StartNotify:data", "Introspect:data"):
            with self.subTest(member=member), self.assertLogs("continuity.ancs", "WARNING"):
                self.fake.disconnect()
                await self.until(lambda: not self.status.get("connected"), "disconnected status")
                self.client._last_error = ""
                self.status = dict(self.status, lastError="")
                self.fake.failures[member] = [("NotPermitted", None)]
                self.fake.connect()
                await self.until(
                    lambda: "org.bluez.Error.NotPermitted" in self.status.get("lastError", ""), "named error", 2.0
                )

    async def test_calls_work_without_the_private_table_of_dbus_next(self) -> None:
        bus = ancs_client._BoundedBus.__new__(ancs_client._BoundedBus)
        reply = Message(message_type=MessageType.METHOD_RETURN, reply_serial=1)
        with patch.object(MessageBus, "call", AsyncMock(return_value=reply)):
            sent = Message(destination="org.bluez", path="/", interface="org.bluez.Adapter1", member="Ping")
            self.assertIs(await bus.call(sent), reply)

    # Review 9
    async def test_a_new_address_of_the_attached_phone_is_shown(self) -> None:
        await self.connected_phone()
        self.fake.change(PHONE, DEVICE_IFACE, Address=Variant("s", "CC"))
        await self.until(lambda: self.status["address"] == "CC", "new address", 2.0)
        self.assertEqual(self.fake.count("StartNotify"), 2)


if __name__ == "__main__":
    unittest.main()
